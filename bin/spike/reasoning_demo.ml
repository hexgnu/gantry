(* ADR-0023 spike: shell out to a real Clingo solver on a genuinely
   NP-hard instance (technician assignment + travel-adjacency routing),
   parse its JSON response through the wire contract's status taxonomy,
   and confirm the optimal, proven result round-trips into OCaml. *)

let run_and_report label program_file =
  Printf.printf "=== %s ===\n" label;
  (match Reasoning_backend.run_clingo ~program_file ~timeout_s:10 with
  | Ok_result { atoms; cost } ->
      Printf.printf "SOLVER RESULT: %s\n"
        (match cost with
        | Some c -> Printf.sprintf "proven optimal, jobs covered = %d" (-c)
        | None -> "satisfiable");
      List.iter (fun a -> Printf.printf "  %s\n" a) atoms
  | Unsat -> Printf.printf "SOLVER RESULT: proven UNSATISFIABLE -- no valid schedule exists\n"
  | other -> Printf.printf "UNEXPECTED: %s\n" (Reasoning_backend.describe other));
  print_newline ()

let () =
  run_and_report "synthetic technician assignment (ADR-0023 wire contract)"
    "lib/reasoning_backend/spike/technician_assignment.lp";
  run_and_report "real NPHardEval MSP instance, complexity_level 1 (feasible)"
    "lib/reasoning_backend/spike/nphardeval_msp_feasible.lp";
  run_and_report "real NPHardEval MSP instance, complexity_level 5 (infeasible)"
    "lib/reasoning_backend/spike/nphardeval_msp.lp"
