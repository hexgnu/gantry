(* ADR-0023 end-to-end: grounded evidence (Core.ground + is_current)
   lowered into the request envelope, a real Clingo solve over the spike
   .lp programs, and the response envelope back out. The solver's atoms
   are printed as what they are: ungrounded candidates a real caller
   would pass back through Core.ground before trusting. *)

let read_file path =
  let ic = open_in path in
  let s = really_input_string ic (in_channel_length ic) in
  close_in ic;
  s

(* One grounded, currency-checked fact per run: the spike programs do
   not consume gantry_fact/4, so it is inert for solving; what it
   demonstrates is the Infer->Solve handoff shape (lowered facts and the
   program share one request). *)
let demo_fact () =
  let raw =
    Core.raw ~entity:"spike_run" ~attribute:"source"
      ~value:(Some (Core.Str "reasoning_demo"))
  in
  let now = Unix.gettimeofday () in
  let provenance =
    {
      Core.asserted_by = "reasoning_demo";
      asserted_at = now;
      provenance_class = Core.Attested;
    }
  in
  let validity = { Core.asof = now; valid_until = None } in
  match Core.ground raw provenance validity with
  | Error (Core.Missing_field f) -> failwith ("demo fact failed to ground: " ^ f)
  | Ok grounded -> (
      match Core.is_current grounded now with
      | Error (Core.Stale_since _ | Core.Not_yet_effective_until _) ->
          failwith "demo fact not current at its own asof"
      | Ok current -> Reasoning_backend.fact_of_current current)

let run_and_report label program_file =
  Printf.printf "=== %s ===\n" label;
  let request =
    {
      Reasoning_backend.backend = Reasoning_backend.Clingo;
      query_kind = Reasoning_backend.Optimization;
      facts = [ demo_fact () ];
      program = read_file program_file;
      timeout_ms = 10_000;
    }
  in
  Printf.printf "request envelope: %s\n"
    (Yojson.Safe.to_string
       (Reasoning_backend.request_to_json
          { request with program = "<" ^ program_file ^ ">" }));
  let response = Reasoning_backend.solve request in
  (match response with
  | Ok_result { atoms; cost } ->
      Printf.printf "SOLVER RESULT: %s\n"
        (match cost with
        | Some c -> Printf.sprintf "proven optimal, jobs covered = %d" (-c)
        | None -> "satisfiable");
      List.iter (fun a -> Printf.printf "  (ungrounded candidate) %s\n" a) atoms
  | Unsat ->
      Printf.printf
        "SOLVER RESULT: proven UNSATISFIABLE, no valid schedule exists\n"
  | other -> Printf.printf "UNEXPECTED: %s\n" (Reasoning_backend.describe other));
  Printf.printf "response envelope: %s\n"
    (Yojson.Safe.to_string (Reasoning_backend.response_to_json response));
  print_newline ()

let () =
  run_and_report "synthetic technician assignment (ADR-0023 wire contract)"
    "lib/reasoning_backend/spike/technician_assignment.lp";
  run_and_report "real NPHardEval MSP instance, complexity_level 1 (feasible)"
    "lib/reasoning_backend/spike/nphardeval_msp_feasible.lp";
  run_and_report "real NPHardEval MSP instance, complexity_level 5 (infeasible)"
    "lib/reasoning_backend/spike/nphardeval_msp.lp"
