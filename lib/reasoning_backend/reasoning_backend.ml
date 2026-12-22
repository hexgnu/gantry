(* ADR-0023 envelope + clingo adapter. See reasoning_backend.mli for the
   two load-bearing notes: solver output is UNGROUNDED BY CONSTRUCTION
   (callers re-enter through Core.ground; this module never mints
   grounded terms or current_facts from backend output), and the solver
   binary is a documented trust assumption (GANTRY_CLINGO_PATH or PATH).

   Timeout is enforced in-process (select deadline + SIGKILL) rather
   than by wrapping in coreutils `timeout`: the output cap already
   requires a chunked read loop, so the deadline is a select argument on
   that same loop: one fewer trusted external binary and millisecond
   precision for free. *)

type backend = Clingo | Z3
type query_kind = Satisfiability | Optimization | Assignment

type request_fact = {
  entity : string;
  attribute : string;
  value : Core.value;
  provenance_class : Core.provenance_class;
  asof : float;
  valid_until : float option;
}

type request = {
  backend : backend;
  query_kind : query_kind;
  facts : request_fact list;
  program : string;
  timeout_ms : int;
}

type status =
  | Ok_result of { atoms : string list; cost : int option }
  | Unsat
  | Timeout
  | Backend_error of string
  | Malformed_response of string

let output_cap_bytes = 16 * 1024 * 1024

let fact_of_current (cf : Core.current_fact) : request_fact =
  let term = Core.current_fact_term cf in
  let provenance = Core.fact_provenance term in
  let validity = Core.fact_validity term in
  {
    entity = Core.fact_entity term;
    attribute = Core.fact_attribute term;
    value = Core.fact_value term;
    provenance_class = provenance.Core.provenance_class;
    asof = validity.Core.asof;
    valid_until = validity.Core.valid_until;
  }

(* --- lowering to clingo fact syntax --- *)

let asp_quote (s : string) : string =
  let b = Buffer.create (String.length s + 2) in
  Buffer.add_char b '"';
  String.iter
    (fun c ->
      match c with
      | '"' -> Buffer.add_string b "\\\""
      | '\\' -> Buffer.add_string b "\\\\"
      | '\n' -> Buffer.add_string b "\\n"
      | c -> Buffer.add_char b c)
    s;
  Buffer.add_char b '"';
  Buffer.contents b

let lower_fact (f : request_fact) : string =
  Printf.sprintf "gantry_fact(%s,%s,%s,%s)." (asp_quote f.entity)
    (asp_quote f.attribute)
    (asp_quote (Core.string_of_value f.value))
    (Core.provenance_class_to_string f.provenance_class)

(* --- wire forms (ADR-0023 exact field names) --- *)

let backend_to_string = function Clingo -> "clingo" | Z3 -> "z3"

let query_kind_to_string = function
  | Satisfiability -> "satisfiability"
  | Optimization -> "optimization"
  | Assignment -> "assignment"

let fact_to_json (f : request_fact) : Yojson.Safe.t =
  `Assoc
    ([
       ("entity", `String f.entity);
       ("attribute", `String f.attribute);
       ("value", `String (Core.string_of_value f.value));
       ( "provenance_class",
         `String (Core.provenance_class_to_string f.provenance_class) );
       ("asof", `Float f.asof);
     ]
    @
    match f.valid_until with
    | Some v -> [ ("valid_until", `Float v) ]
    | None -> [])

let request_to_json (r : request) : Yojson.Safe.t =
  `Assoc
    [
      ("backend", `String (backend_to_string r.backend));
      ("query_kind", `String (query_kind_to_string r.query_kind));
      ("facts", `List (List.map fact_to_json r.facts));
      ("program", `String r.program);
      ("timeout_ms", `Int r.timeout_ms);
    ]

let response_to_json (s : status) : Yojson.Safe.t =
  match s with
  | Ok_result { atoms; cost } ->
      `Assoc
        [
          ("status", `String "ok");
          ( "result",
            `Assoc
              [
                ("atoms", `List (List.map (fun a -> `String a) atoms));
                ("cost", match cost with Some c -> `Int c | None -> `Null);
              ] );
        ]
  | Unsat ->
      (* unsat_core reserved: clingo --outf=2 emits no core for plain
         programs (see mli). *)
      `Assoc [ ("status", `String "unsat"); ("unsat_core", `List []) ]
  | Timeout -> `Assoc [ ("status", `String "timeout") ]
  | Backend_error d ->
      `Assoc [ ("status", `String "backend_error"); ("diagnostic", `String d) ]
  | Malformed_response d ->
      `Assoc
        [ ("status", `String "malformed_response"); ("diagnostic", `String d) ]

(* --- clingo --outf=2 output parsing --- *)

let decode_error_text (e : Jsondec.decode_error) : string =
  match e.Jsondec.message with
  | Some m -> Printf.sprintf "%s: %s" e.Jsondec.error m
  | None -> e.Jsondec.error

let parse_last_witness (fields : (string * Yojson.Safe.t) list) : status =
  match List.assoc_opt "Call" fields with
  | Some (`List (`Assoc call_fields :: _)) -> (
      match List.assoc_opt "Witnesses" call_fields with
      | Some (`List witnesses) when witnesses <> [] -> (
          match List.nth witnesses (List.length witnesses - 1) with
          | `Assoc w ->
              let atoms =
                match List.assoc_opt "Value" w with
                | Some (`List vs) ->
                    List.filter_map
                      (function `String s -> Some s | _ -> None)
                      vs
                | _ -> []
              in
              let cost =
                match List.assoc_opt "Costs" w with
                | Some (`List (`Int c :: _)) -> Some c
                | _ -> None
              in
              Ok_result { atoms; cost }
          | _ -> Malformed_response "witness not an object")
      | _ -> Malformed_response "no witnesses found")
  | _ -> Malformed_response "no Call field"

let response_of_clingo_json (output : string) : status =
  match Yojson.Safe.from_string output with
  | exception Yojson.Json_error msg -> Malformed_response msg
  | `Assoc fields -> (
      match Jsondec.require_string fields "Result" with
      | Error e -> Malformed_response (decode_error_text e)
      | Ok "UNSATISFIABLE" -> Unsat
      | Ok _ -> parse_last_witness fields)
  | _ -> Malformed_response "top-level JSON is not an object"

(* --- subprocess invocation: deadline + output cap in one read loop --- *)

let clingo_binary () : string =
  (* Empty counts as unset so a test can "unset" via putenv "" (OCaml's
     Unix has no unsetenv). *)
  match Sys.getenv_opt "GANTRY_CLINGO_PATH" with
  | Some p when p <> "" -> p
  | _ -> "clingo"

let rec waitpid_retry (pid : int) : Unix.process_status =
  match Unix.waitpid [] pid with
  | _, s -> s
  | exception Unix.Unix_error (Unix.EINTR, _, _) -> waitpid_retry pid

let invoke_clingo ~(program_file : string) ~(timeout_ms : int) : status =
  if timeout_ms <= 0 then
    Backend_error
      (Printf.sprintf
         "timeout_ms is %d: unbounded waits are not allowed; pass a positive \
          timeout_ms"
         timeout_ms)
  else
    (* No shell: argv reaches execvp directly. stdout and stderr get
       SEPARATE pipes: clingo prepends warnings (e.g. #show of an atom
       in no rule head) to stderr, and a shared pipe turned such a
       successful solve into Malformed_response. All pipe ends cloexec:
       the child's dup2'd fd 1/2 copies are never cloexec, so only the
       parent's originals are protected from leaking past the exec. *)
    let binary = clingo_binary () in
    let argv = [| binary; program_file; "--outf=2" |] in
    let out_read, out_write = Unix.pipe ~cloexec:true () in
    let err_read, err_write = Unix.pipe ~cloexec:true () in
    (* create_process can raise in the PARENT (posix_spawn semantics)
       when the binary doesn't exist; it is not guaranteed to surface
       as a child exit 127. A missing solver must be a Backend_error
       naming the attempted path, never an escaped exception. *)
    match Unix.create_process binary argv Unix.stdin out_write err_write with
    | exception Unix.Unix_error (err, _, _) ->
        List.iter Unix.close [ out_read; out_write; err_read; err_write ];
        Backend_error
          (Printf.sprintf "failed to spawn solver binary %S: %s" binary
             (Unix.error_message err))
    | pid -> (
        Unix.close out_write;
        Unix.close err_write;
        let deadline =
          Unix.gettimeofday () +. (float_of_int timeout_ms /. 1000.)
        in
        let out_buf = Buffer.create 4096 in
        let err_buf = Buffer.create 1024 in
        let chunk = Bytes.create 65536 in
        (* Both pipes are drained in one select loop until both hit EOF:
           reading only stdout could deadlock a solver blocked writing a
           warning-filled stderr. The cap applies to the combined total. *)
        let open_fds = ref [ out_read; err_read ] in
        let rec read_until_eof () : (unit, status) result =
          if !open_fds = [] then Ok ()
          else
            let remaining = deadline -. Unix.gettimeofday () in
            if remaining <= 0. then Error Timeout
            else
              match Unix.select !open_fds [] [] remaining with
              | exception Unix.Unix_error (Unix.EINTR, _, _) ->
                  read_until_eof ()
              | [], _, _ -> Error Timeout
              | ready, _, _ ->
                  let over_cap =
                    List.exists
                      (fun fd ->
                        match Unix.read fd chunk 0 (Bytes.length chunk) with
                        | exception Unix.Unix_error (Unix.EINTR, _, _) -> false
                        | 0 ->
                            open_fds := List.filter (fun f -> f <> fd) !open_fds;
                            false
                        | n ->
                            Buffer.add_subbytes
                              (if fd = out_read then out_buf else err_buf)
                              chunk 0 n;
                            Buffer.length out_buf + Buffer.length err_buf
                            > output_cap_bytes)
                      ready
                  in
                  if over_cap then
                    Error
                      (Malformed_response
                         (Printf.sprintf
                            "solver output exceeded the %d-byte cap \
                             (output_cap_bytes)"
                            output_cap_bytes))
                  else read_until_eof ()
        in
        let close_reads () = List.iter Unix.close [ out_read; err_read ] in
        match read_until_eof () with
        | Error failure ->
            (* SIGKILL to the direct child only; see the mli's
               single-process-solver note. *)
            (try Unix.kill pid Sys.sigkill with Unix.Unix_error _ -> ());
            ignore (waitpid_retry pid);
            close_reads ();
            failure
        | Ok () -> (
            close_reads ();
            let output = Buffer.contents out_buf in
            let stderr_text = Buffer.contents err_buf in
            match waitpid_retry pid with
            | Unix.WEXITED code
              when code <> 0 && code <> 30 && code <> 10 && code <> 20 ->
                (* clingo's own exit codes (10/20/30 range) encode
                   SAT/UNSAT/OPTIMUM combinations, not failures.
                   Anything else is a real crash; stderr is the
                   diagnostic that explains it, stdout the fallback. *)
                Backend_error
                  (Printf.sprintf "exit %d: %s" code
                     (if stderr_text <> "" then stderr_text else output))
            | Unix.WSIGNALED sg ->
                Backend_error (Printf.sprintf "killed by signal %d" sg)
            | _ -> response_of_clingo_json output))

let run_clingo ~(program_file : string) ~(timeout_s : int) : status =
  invoke_clingo ~program_file ~timeout_ms:(timeout_s * 1000)

let solve (req : request) : status =
  match req.backend with
  | Z3 ->
      Backend_error
        "z3 adapter not implemented: clingo is the working v1 backend; z3 is \
         enum-reserved (ADR-0023 implementation status)"
  | Clingo ->
      (* open_temp_file is mkstemp-shaped: O_CREAT|O_EXCL, 0600, under
         the TMPDIR-respecting temp dir. Always removed afterward. *)
      let temp_path, oc = Filename.open_temp_file "gantry_reasoning_" ".lp" in
      Fun.protect
        ~finally:(fun () -> try Sys.remove temp_path with Sys_error _ -> ())
        (fun () ->
          List.iter
            (fun f ->
              output_string oc (lower_fact f);
              output_char oc '\n')
            req.facts;
          output_string oc req.program;
          output_char oc '\n';
          close_out oc;
          invoke_clingo ~program_file:temp_path ~timeout_ms:req.timeout_ms)

let describe = function
  | Ok_result { atoms; cost } ->
      Printf.sprintf "OK (cost=%s): %s"
        (match cost with Some c -> string_of_int c | None -> "n/a")
        (String.concat ", " atoms)
  | Unsat -> "UNSAT"
  | Timeout -> "TIMEOUT"
  | Backend_error msg -> Printf.sprintf "BACKEND_ERROR: %s" msg
  | Malformed_response msg -> Printf.sprintf "MALFORMED_RESPONSE: %s" msg
