(* Solve-stage wiring: see solve.mli for the load-bearing scope
   note on what "structural soundness" checks here (a declared rule set,
   never decide.ml's own match branches, which are already exhaustive by
   construction). *)

(* The two static .lp programs are checked-in files read at runtime, not
   embedded source. A path relative to the repo root (right for
   `dune exec`, which inherits the invoker's real cwd) is not the same
   path relative to a test's cwd (`dune runtest` runs each test inside
   its own mirrored _build/default/... directory, at a depth that varies
   per executable). Baking a dune-computed workspace-root string in at
   build time doesn't fix this either: %{workspace_root} is itself
   resolved relative to the rule's own directory, for build
   reproducibility, not as a portable absolute path.

   Search upward for the known repo-relative suffix from the directory
   containing THIS RUNNING EXECUTABLE ([Sys.executable_name], which
   OCaml resolves via /proc/self/exe on Linux and is therefore absolute
   and correct even when invoked via a bare PATH lookup or a relative
   "./"), never from [Sys.getcwd ()]. An earlier revision searched from
   the caller's cwd: a caller who runs this binary from an
   attacker-writable directory containing its own
   lib/reasoning_backend/decide/{soundness,evidence_plan}.lp could make
   it load a different program than the checked-in one, confirmed by
   constructing exactly that (a planted evidence_plan.lp with the
   #minimize removed produced a silently-wrong, non-minimum plan, exit
   0, structurally indistinguishable from a legitimate one). Anchoring
   on the executable's own real location closes that: dune always
   mirrors the full source tree under one common build root, so
   climbing enough parents from wherever the compiled binary actually
   sits reaches the genuine checked-in file, regardless of the
   caller's cwd. *)
let find_repo_relative (suffix : string) : string =
  let rec search dir =
    let candidate = Filename.concat dir suffix in
    if Sys.file_exists candidate then candidate
    else
      let parent = Filename.dirname dir in
      if parent = dir then
        failwith
          (Printf.sprintf
             "could not locate %s by searching upward from the running \
              executable's directory (%s)"
             suffix dir)
      else search parent
  in
  search (Filename.dirname Sys.executable_name)

(* Lazy, not resolved at module-init time: a binary that links this
   module only to call [plan_evidence_capture] (bin/decide-solve, which
   deliberately never exposes [check_soundness]) must not pay the cost
   of resolving, or risk failing on, a program file it will never read. *)
let soundness_program_path =
  lazy (find_repo_relative "lib/reasoning_backend/decide/soundness.lp")

let evidence_plan_program_path =
  lazy (find_repo_relative "lib/reasoning_backend/decide/evidence_plan.lp")

(* --- shared plumbing --- *)

let decimal_to_asp_term (d : Core.decimal) : string = Core.string_of_decimal d
(* Never through float: decimal strings reach ASP verbatim (ADR-0022). *)

(* Writes [facts] concatenated with the static program at [program_path]
   to a fresh temp file, calls Reasoning_backend.run_clingo unchanged on
   it, and always cleans the temp file up afterward. This is the one
   place either capability talks to run_clingo, no second copy. *)
let run_with_facts ~(program_path : string) ~(facts : string list)
    ~(timeout_s : int) : Reasoning_backend.status =
  (* open_temp_file is mkstemp-shaped (O_CREAT|O_EXCL, 0600): matches
     reasoning_backend.ml's own sibling temp-file call. An earlier
     revision used Filename.temp_file (path only) followed by a
     separate open_out, a create-then-reopen-by-path window this
     avoids. *)
  let temp_path, oc = Filename.open_temp_file "gantry_solve_" ".lp" in
  Fun.protect
    ~finally:(fun () -> try Sys.remove temp_path with Sys_error _ -> ())
    (fun () ->
      List.iter
        (fun f ->
          output_string oc f;
          output_char oc '\n')
        facts;
      let program_text =
        let ic = open_in program_path in
        let n = in_channel_length ic in
        let s = really_input_string ic n in
        close_in ic;
        s
      in
      output_string oc program_text;
      close_out oc;
      (* Defending this boundary explicitly: when the clingo binary
         genuinely can't be found/exec'd, Unix.create_process raises
         Unix.Unix_error as an uncaught exception. There is no process
         and therefore no exit code for run_clingo's own WEXITED
         dispatch to classify, so that dispatch (correctly) never sees
         this case at all. Caught here rather than fixed inside
         reasoning_backend.ml itself, which this module reuses
         unchanged: never letting an exception from
         a dependency cross into this library's result-typed API is this
         module's own responsibility, not something to assume the
         dependency already guarantees. *)
      try Reasoning_backend.run_clingo ~program_file:temp_path ~timeout_s
      with Unix.Unix_error (err, fn, arg) ->
        Reasoning_backend.Backend_error
          (Printf.sprintf "%s: %s(%s)" fn arg (Unix.error_message err)))

(* The shared result-unwrapping convention from contracts/solve-module-
   contract.md: never collapsed into a success case for either
   capability. Unsat/Timeout/Backend_error/Malformed_response all stay
   distinct Error values, never silently treated as "nothing found". *)
let require_ok_result (status : Reasoning_backend.status) :
    (string list * int option, Reasoning_backend.status) result =
  match status with
  | Reasoning_backend.Ok_result { atoms; cost } -> Ok (atoms, cost)
  | (Unsat | Timeout | Backend_error _ | Malformed_response _) as failure ->
      Error failure

(* Manual parsing of our own shown atoms (`name(1,2)`, `name(3)`):
   avoids adding a regex-library dependency for a format this module
   fully controls on both ends. *)
let parse_args (prefix : string) (atom : string) : string list option =
  let plen = String.length prefix in
  let alen = String.length atom in
  if
    alen > plen + 1
    && String.sub atom 0 plen = prefix
    && atom.[plen] = '('
    && atom.[alen - 1] = ')'
  then
    Some
      (String.split_on_char ',' (String.sub atom (plen + 1) (alen - plen - 2))
      |> List.map String.trim)
  else None

let parse_int_pairs (prefix : string) (atoms : string list) : (int * int) list =
  List.filter_map
    (fun atom ->
      match parse_args prefix atom with
      | Some [ a; b ] -> Some (int_of_string a, int_of_string b)
      | _ -> None)
    atoms

let parse_int_singles (prefix : string) (atoms : string list) : int list =
  List.filter_map
    (fun atom ->
      match parse_args prefix atom with
      | Some [ a ] -> Some (int_of_string a)
      | _ -> None)
    atoms

(* --- rule-set structural soundness --- *)

type contradiction =
  | Duplicate_clause of {
      clause : string;
      conflicting_params : (string * string) list;
    }
  | Overlapping_scope of {
      clause_a : string;
      clause_b : string;
      entity : string;
      attribute : string;
    }

type soundness_result = Sound | Unsound of contradiction

(* A requirement's kind-specific scope: (kind, entity, attribute, param).
   [param] is the decimal string for Min_clearance, "min_feet:max_feet"
   (both decimal strings, joined) for Range_clearance, a fixed placeholder
   for Required_evidence_present (which has no numeric parameter at all).
   Driven entirely by [Decide.requirement]'s existing fields, no new
   fields invented on [requirement] itself. *)
let scope_of (req : Decide.requirement) : string * string * string * string =
  let kind = Decide.requirement_kind req in
  match req with
  | Decide.Min_clearance { entity; measured_attribute; min_feet; _ } ->
      (kind, entity, measured_attribute, decimal_to_asp_term min_feet)
  | Decide.Range_clearance { entity; measured_attribute; min_feet; max_feet; _ }
    ->
      ( kind,
        entity,
        measured_attribute,
        Printf.sprintf "%s:%s"
          (decimal_to_asp_term min_feet)
          (decimal_to_asp_term max_feet) )
  | Decide.Required_evidence_present { entity; evidence_kind; _ } ->
      (kind, entity, evidence_kind, "n/a")

let clause_of (req : Decide.requirement) : string =
  match req with
  | Decide.Min_clearance { clause; _ }
  | Decide.Required_evidence_present { clause; _ }
  | Decide.Range_clearance { clause; _ } ->
      clause

let param_name_of_kind (kind : string) : string =
  if kind = "min_clearance" then "min_feet"
  else if kind = "range_clearance" then "min_feet:max_feet"
  else "n/a"

(* Clingo string literals: quote, and double any embedded quote. Clause/
   entity/attribute text here is controlled vocabulary (clause ids,
   attribute names) from requirement.ml's own existing fields, never
   arbitrary user prose. This is a defensive escape, not an expected
   real case. *)
let asp_string (s : string) : string =
  "\"" ^ String.concat "\\\"" (String.split_on_char '"' s) ^ "\""

let soundness_facts (declared : Decide.requirement list) : string list =
  List.mapi
    (fun i req ->
      let kind, entity, attribute, param = scope_of req in
      Printf.sprintf "requirement(%d, %s, %s, %s, %s, %s)." i kind
        (asp_string (clause_of req))
        (asp_string entity) (asp_string attribute) (asp_string param))
    declared

let check_soundness ~(rule_set_version : string)
    (declared : Decide.requirement list) ~(timeout_s : int) :
    (soundness_result, Reasoning_backend.status) result =
  ignore rule_set_version;
  (* The caller, not this function, keys any cache by
     rule_set_version; this module stays stateless, matching
     Decide.evaluate's own shape. *)
  let facts = soundness_facts declared in
  let status =
    run_with_facts
      ~program_path:(Lazy.force soundness_program_path)
      ~facts ~timeout_s
  in
  Result.map
    (fun (atoms, _cost) ->
      match parse_int_pairs "duplicate_clause" atoms with
      | (i1, i2) :: _ ->
          let req1 = List.nth declared i1 and req2 = List.nth declared i2 in
          let k1, _, _, p1 = scope_of req1 and k2, _, _, p2 = scope_of req2 in
          Unsound
            (Duplicate_clause
               {
                 clause = clause_of req1;
                 conflicting_params =
                   [ (param_name_of_kind k1, p1); (param_name_of_kind k2, p2) ];
               })
      | [] -> (
          match parse_int_pairs "overlapping_scope" atoms with
          | (i1, i2) :: _ ->
              let req1 = List.nth declared i1 and req2 = List.nth declared i2 in
              let _, entity, attribute, _ = scope_of req1 in
              Unsound
                (Overlapping_scope
                   {
                     clause_a = clause_of req1;
                     clause_b = clause_of req2;
                     entity;
                     attribute;
                   })
          | [] -> Sound))
    (require_ok_result status)

(* --- minimum-cost evidence-capture planning --- *)

type valid_window = { asof : float; valid_until : float option }

type open_requirement = {
  requirement : Decide.requirement;
  entity : string;
  attribute : string;
  valid_window : valid_window;
}

type plan = {
  captures : (string * string) list;
  settled_by : (open_requirement * (string * string)) list;
  total_captures : int;
}

(* Two Open Requirements settle together only when their (entity,
   attribute) matches AND their validity windows overlap: real identity
   plus a real time check, computed here in plain OCaml float
   comparison, never a fuzzy similarity judgment and never encoded as
   ASP arithmetic. The solver only ever sees the already-decided boolean
   result; the exact half trusts nothing it didn't compute itself. *)
let windows_overlap (a : valid_window) (b : valid_window) : bool =
  let end_of (w : valid_window) =
    match w.valid_until with Some v -> v | None -> Float.infinity
  in
  a.asof <= end_of b && b.asof <= end_of a

let same_fact (a : open_requirement) (b : open_requirement) : bool =
  a.entity = b.entity && a.attribute = b.attribute
  && windows_overlap a.valid_window b.valid_window

let evidence_facts (open_reqs : open_requirement array) : string list =
  let n = Array.length open_reqs in
  let open_req_facts =
    List.init n (fun i -> Printf.sprintf "open_req(%d)." i)
  in
  let same_fact_facts = ref [] in
  for i = 0 to n - 1 do
    for j = i + 1 to n - 1 do
      if same_fact open_reqs.(i) open_reqs.(j) then
        same_fact_facts :=
          Printf.sprintf "same_fact(%d, %d)." i j :: !same_fact_facts
    done
  done;
  open_req_facts @ !same_fact_facts

let plan_evidence_capture (open_reqs : open_requirement list) ~(timeout_s : int)
    : (plan, Reasoning_backend.status) result =
  let arr = Array.of_list open_reqs in
  let facts = evidence_facts arr in
  let status =
    run_with_facts
      ~program_path:(Lazy.force evidence_plan_program_path)
      ~facts ~timeout_s
  in
  Result.map
    (fun (atoms, _cost) ->
      let captured_ids = parse_int_singles "captured" atoms in
      let entity_attr_of i = (arr.(i).entity, arr.(i).attribute) in
      let captures = List.map entity_attr_of captured_ids in
      (* evidence_plan.lp's own integrity constraint (`:- open_req(I), not
         settled(I).`) guarantees every open requirement is settled by
         some captured id in a valid answer set. If this ever raises,
         that constraint didn't hold, which is a bug in evidence_plan.lp
         itself, not a normal runtime outcome; failing loudly here is the
         correct response, not a silently-wrong plan. *)
      let settles i =
        List.find (fun j -> i = j || same_fact arr.(i) arr.(j)) captured_ids
      in
      let settled_by =
        List.mapi (fun i req -> (req, entity_attr_of (settles i))) open_reqs
      in
      { captures; settled_by; total_captures = List.length captures })
    (require_ok_result status)
