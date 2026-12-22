(* ADR-0023 envelope tests: request serialization from Core-grounded
   evidence, response parsing from canned clingo --outf=2 fixtures (no
   live solver needed), the output-cap and timeout guards against fake
   binaries (GANTRY_CLINGO_PATH), the z3 enum-reservation, and, when
   clingo is on PATH, live SAT/UNSAT round-trips. *)

open Testkit

let contains ~needle haystack =
  let n = String.length needle in
  let rec go i =
    i + n <= String.length haystack
    && (String.sub haystack i n = needle || go (i + 1))
  in
  go 0

let assoc_exn name fields k =
  match List.assoc_opt k fields with
  | Some v -> v
  | None -> failwith (Printf.sprintf "FAILED: %s: missing field %s" name k)

let current_fact () =
  let raw =
    Core.raw ~entity:"job_1" ~attribute:"measured_clearance_ft"
      ~value:(Some (Core.Num (decimal "6.5")))
  in
  let provenance =
    {
      Core.asserted_by = "field_tech_7";
      asserted_at = 1700000000.0;
      provenance_class = Core.Measured;
    }
  in
  let validity =
    { Core.asof = 1700000000.0; valid_until = Some 1800000000.0 }
  in
  match Core.ground raw provenance validity with
  | Error _ -> failwith "FAILED: test fact did not ground"
  | Ok grounded -> (
      match Core.is_current grounded 1700000001.0 with
      | Error _ -> failwith "FAILED: test fact stale"
      | Ok cf -> cf)

(* --- request envelope: exact ADR-0023 field names, annotations carried --- *)

let test_request_serialization () =
  let fact = Reasoning_backend.fact_of_current (current_fact ()) in
  let request =
    {
      Reasoning_backend.backend = Reasoning_backend.Clingo;
      query_kind = Reasoning_backend.Optimization;
      facts = [ fact ];
      program = "p.";
      timeout_ms = 5000;
    }
  in
  match Reasoning_backend.request_to_json request with
  | `Assoc fields -> (
      check "request: backend"
        (assoc_exn "request" fields "backend" = `String "clingo");
      check "request: query_kind"
        (assoc_exn "request" fields "query_kind" = `String "optimization");
      check "request: program"
        (assoc_exn "request" fields "program" = `String "p.");
      check "request: timeout_ms"
        (assoc_exn "request" fields "timeout_ms" = `Int 5000);
      match assoc_exn "request" fields "facts" with
      | `List [ `Assoc f ] ->
          check "fact: entity" (assoc_exn "fact" f "entity" = `String "job_1");
          check "fact: attribute"
            (assoc_exn "fact" f "attribute" = `String "measured_clearance_ft");
          check "fact: value is the exact decimal string"
            (assoc_exn "fact" f "value" = `String "6.5");
          check "fact: provenance_class"
            (assoc_exn "fact" f "provenance_class" = `String "measured");
          check "fact: asof" (assoc_exn "fact" f "asof" = `Float 1700000000.0);
          check "fact: valid_until"
            (assoc_exn "fact" f "valid_until" = `Float 1800000000.0)
      | _ -> failwith "FAILED: request: facts is not a one-fact list")
  | _ -> failwith "FAILED: request_to_json is not an object"

let test_fact_lowering () =
  let fact = Reasoning_backend.fact_of_current (current_fact ()) in
  check "lowering: clingo fact syntax with provenance class"
    (Reasoning_backend.lower_fact fact
    = {|gantry_fact("job_1","measured_clearance_ft","6.5",measured).|});
  let hostile =
    { fact with Reasoning_backend.entity = {|evil").
:- fact_injection. %|} }
  in
  (* Quote/backslash/newline escaping keeps a hostile entity inside the
     ASP string literal instead of letting it close the quote and inject
     a rule. *)
  check "lowering: hostile entity stays one quoted literal"
    (Reasoning_backend.lower_fact hostile
    = {|gantry_fact("evil\").\n:- fact_injection. %","measured_clearance_ft","6.5",measured).|}
    )

(* --- response parsing: canned clingo --outf=2 fixtures --- *)

let sat_fixture =
  {|{"Solver": "clingo version 5.6.2",
     "Call": [{"Witnesses": [
        {"Value": ["assign(t1,j1)"], "Costs": [-1]},
        {"Value": ["assign(t1,j1)", "assign(t2,j2)"], "Costs": [-2]}]}],
     "Result": "OPTIMUM FOUND",
     "Models": {"Number": 2, "More": "no"}}|}

let unsat_fixture =
  {|{"Solver": "clingo version 5.6.2", "Call": [{}], "Result": "UNSATISFIABLE"}|}

let test_response_parsing () =
  (match Reasoning_backend.response_of_clingo_json sat_fixture with
  | Reasoning_backend.Ok_result { atoms; cost } ->
      check "parse: last witness wins"
        (atoms = [ "assign(t1,j1)"; "assign(t2,j2)" ]);
      check "parse: cost" (cost = Some (-2))
  | other ->
      failwith ("FAILED: sat fixture: " ^ Reasoning_backend.describe other));
  check "parse: unsat"
    (Reasoning_backend.response_of_clingo_json unsat_fixture
    = Reasoning_backend.Unsat);
  (match Reasoning_backend.response_of_clingo_json "not json at all" with
  | Reasoning_backend.Malformed_response _ -> ()
  | other ->
      failwith ("FAILED: garbage input: " ^ Reasoning_backend.describe other));
  (* Fail-closed: a Result field of the wrong type is malformed, never a
     guessed status. *)
  match Reasoning_backend.response_of_clingo_json {|{"Result": 42}|} with
  | Reasoning_backend.Malformed_response _ -> ()
  | other ->
      failwith ("FAILED: mistyped Result: " ^ Reasoning_backend.describe other)

let test_response_serialization () =
  check "response json: ok carries result"
    (Yojson.Safe.to_string
       (Reasoning_backend.response_to_json
          (Reasoning_backend.Ok_result { atoms = [ "a" ]; cost = None }))
    = {|{"status":"ok","result":{"atoms":["a"],"cost":null}}|});
  check "response json: unsat carries reserved unsat_core"
    (Yojson.Safe.to_string
       (Reasoning_backend.response_to_json Reasoning_backend.Unsat)
    = {|{"status":"unsat","unsat_core":[]}|});
  check "response json: backend_error carries diagnostic"
    (Yojson.Safe.to_string
       (Reasoning_backend.response_to_json
          (Reasoning_backend.Backend_error "boom"))
    = {|{"status":"backend_error","diagnostic":"boom"}|})

(* --- fake backends via GANTRY_CLINGO_PATH --- *)

let write_fake_binary ~(name : string) ~(body : string) : string =
  let dir = Filename.temp_file "gantry_fake_" "" in
  Sys.remove dir;
  Unix.mkdir dir 0o700;
  let path = Filename.concat dir name in
  let oc = open_out path in
  output_string oc ("#!/bin/sh\n" ^ body ^ "\n");
  close_out oc;
  Unix.chmod path 0o700;
  path

let trivial_request ~timeout_ms =
  {
    Reasoning_backend.backend = Reasoning_backend.Clingo;
    query_kind = Reasoning_backend.Satisfiability;
    facts = [];
    program = "a.";
    timeout_ms;
  }

let with_fake_clingo path f =
  Unix.putenv "GANTRY_CLINGO_PATH" path;
  Fun.protect ~finally:(fun () -> Unix.putenv "GANTRY_CLINGO_PATH" "") f

let test_output_cap () =
  let over_cap = Reasoning_backend.output_cap_bytes + 1 in
  let fake =
    write_fake_binary ~name:"clingo_flood"
      ~body:(Printf.sprintf "exec head -c %d /dev/zero" over_cap)
  in
  with_fake_clingo fake (fun () ->
      match Reasoning_backend.solve (trivial_request ~timeout_ms:30_000) with
      | Reasoning_backend.Malformed_response msg ->
          check "cap: message names the cap"
            (contains
               ~needle:(string_of_int Reasoning_backend.output_cap_bytes)
               msg)
      | other ->
          failwith ("FAILED: output cap: " ^ Reasoning_backend.describe other))

let test_timeout () =
  let fake = write_fake_binary ~name:"clingo_hang" ~body:"exec sleep 30" in
  let started = Unix.gettimeofday () in
  with_fake_clingo fake (fun () ->
      match Reasoning_backend.solve (trivial_request ~timeout_ms:200) with
      | Reasoning_backend.Timeout ->
          check "timeout: enforced near the deadline, not the fake's sleep"
            (Unix.gettimeofday () -. started < 5.0)
      | other ->
          failwith ("FAILED: timeout: " ^ Reasoning_backend.describe other))

let test_nonpositive_timeout_rejected () =
  match Reasoning_backend.solve (trivial_request ~timeout_ms:0) with
  | Reasoning_backend.Backend_error msg ->
      check "timeout_ms=0: message demands a positive timeout"
        (contains
           ~needle:"unbounded waits are not allowed; pass a positive timeout_ms"
           msg)
  | other ->
      failwith ("FAILED: timeout_ms=0: " ^ Reasoning_backend.describe other)

(* create_process can raise ENOENT in the PARENT (posix_spawn
   semantics): a missing binary must come back as Backend_error naming
   the attempted path, never crash solve. *)
let test_nonexistent_binary () =
  with_fake_clingo "/nonexistent/gantry_clingo_missing" (fun () ->
      match Reasoning_backend.solve (trivial_request ~timeout_ms:1000) with
      | Reasoning_backend.Backend_error msg ->
          check "missing binary: message names the attempted path"
            (contains ~needle:"/nonexistent/gantry_clingo_missing" msg)
      | other ->
          failwith
            ("FAILED: missing binary: " ^ Reasoning_backend.describe other))

let test_z3_enum_reserved () =
  match
    Reasoning_backend.solve
      { (trivial_request ~timeout_ms:1000) with backend = Reasoning_backend.Z3 }
  with
  | Reasoning_backend.Backend_error msg ->
      check "z3: message is explicit about not-implemented"
        (String.length msg >= 26
        && String.sub msg 0 26 = "z3 adapter not implemented")
  | other -> failwith ("FAILED: z3: " ^ Reasoning_backend.describe other)

(* --- live clingo (loud skip when absent) --- *)

let clingo_on_path () =
  Sys.getenv_opt "PATH" |> Option.value ~default:"" |> String.split_on_char ':'
  |> List.exists (fun dir ->
      dir <> "" && Sys.file_exists (Filename.concat dir "clingo"))

let test_live_clingo () =
  if not (clingo_on_path ()) then
    prerr_endline
      "\n\
       *** SKIPPED live clingo tests: no `clingo` on PATH (mise.toml pins one; \
       run under `mise exec`). Fixture/fake-binary tests above still ran. ***\n"
  else begin
    (match Reasoning_backend.solve (trivial_request ~timeout_ms:10_000) with
    | Reasoning_backend.Ok_result { atoms; _ } ->
        check "live: sat atoms" (atoms = [ "a" ])
    | other -> failwith ("FAILED: live sat: " ^ Reasoning_backend.describe other));
    (match
       Reasoning_backend.solve
         { (trivial_request ~timeout_ms:10_000) with program = "a. :- a." }
     with
    | Reasoning_backend.Unsat -> ()
    | other ->
        failwith ("FAILED: live unsat: " ^ Reasoning_backend.describe other));
    (* clingo writes a warning to stderr for #show of an atom in no rule
       head. With stdout/stderr on one shared pipe this prepended
       non-JSON and turned a successful solve into Malformed_response;
       split pipes must keep it Ok_result. *)
    match
      Reasoning_backend.solve
        {
          (trivial_request ~timeout_ms:10_000) with
          program = "a. #show undefined_atom/1.";
        }
    with
    | Reasoning_backend.Ok_result _ -> ()
    | other ->
        failwith
          ("FAILED: live warning-emitting program: "
          ^ Reasoning_backend.describe other)
  end

let () =
  test_request_serialization ();
  test_fact_lowering ();
  test_response_parsing ();
  test_response_serialization ();
  test_output_cap ();
  test_timeout ();
  test_nonpositive_timeout_rejected ();
  test_nonexistent_binary ();
  test_z3_enum_reserved ();
  test_live_clingo ();
  print_endline "test_reasoning_backend: all checks passed"
