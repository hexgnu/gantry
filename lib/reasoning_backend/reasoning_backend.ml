(* Clingo adapter per ADR-0023's wire contract. Spike scope: invoke
   clingo as a subprocess, parse its --outf=2 JSON, map to the response
   envelope's status taxonomy. Not wired to Core.invoke_backend's
   Term[Grounded]/Term[ReasoningCandidate] types yet -- this proves the
   subprocess/JSON half of the contract against a real solver call. *)

type status =
  | Ok_result of { atoms : string list; cost : int option }
  | Unsat
  | Timeout
  | Backend_error of string
  | Malformed_response of string

let run_clingo ~program_file ~timeout_s : status =
  (* No shell: program_file reaches argv directly, never a string a shell
     re-interprets. stdout and stderr are both pointed at the same pipe
     to preserve the old `2>&1` behavior (Backend_error messages still
     see clingo's own error text). Both pipe ends are cloexec: dup2
     (inside create_process) gives the child fresh fd 1/2 copies that
     are never cloexec regardless of the source's flag, so marking the
     source fds cloexec just ensures neither original fd number leaks
     into the child past the exec, with no separate clear-on-dup step
     needed. *)
  let argv = [| "timeout"; Printf.sprintf "%ds" timeout_s; "clingo"; program_file; "--outf=2" |] in
  let read_fd, write_fd = Unix.pipe ~cloexec:true () in
  let pid = Unix.create_process "timeout" argv Unix.stdin write_fd write_fd in
  Unix.close write_fd;
  let ic = Unix.in_channel_of_descr read_fd in
  let buf = Buffer.create 4096 in
  (try
     while true do
       Buffer.add_channel buf ic 4096
     done
   with End_of_file -> ());
  close_in ic;
  let _, status = Unix.waitpid [] pid in
  let output = Buffer.contents buf in
  match status with
  | Unix.WEXITED 124 -> Timeout (* `timeout`'s own exit code for "killed" *)
  | Unix.WEXITED code when code <> 0 && code <> 30 && code <> 10 && code <> 20 ->
      (* clingo's own exit codes (10/20/30 range) encode SAT/UNSAT/OPTIMUM
         combinations -- not failures. Anything else is a real crash. *)
      Backend_error (Printf.sprintf "exit %d: %s" code output)
  | _ -> (
      try
        let json = Yojson.Safe.from_string output in
        let result_str =
          match json with
          | `Assoc fields -> (
              match List.assoc_opt "Result" fields with
              | Some (`String s) -> s
              | _ -> "")
          | _ -> ""
        in
        if result_str = "UNSATISFIABLE" then Unsat
        else
          match json with
          | `Assoc fields -> (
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
              | _ -> Malformed_response "no Call field")
          | _ -> Malformed_response "top-level JSON is not an object"
      with Yojson.Json_error msg -> Malformed_response msg)

let describe = function
  | Ok_result { atoms; cost } ->
      Printf.sprintf "OK (cost=%s): %s"
        (match cost with Some c -> string_of_int c | None -> "n/a")
        (String.concat ", " atoms)
  | Unsat -> "UNSAT"
  | Timeout -> "TIMEOUT"
  | Backend_error msg -> Printf.sprintf "BACKEND_ERROR: %s" msg
  | Malformed_response msg -> Printf.sprintf "MALFORMED_RESPONSE: %s" msg
