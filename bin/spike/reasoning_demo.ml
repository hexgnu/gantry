(* ADR-0023 spike: shell out to a real Clingo solver on a genuinely
   NP-hard instance (technician assignment + travel-adjacency routing),
   parse its JSON response through the wire contract's status taxonomy,
   and confirm the optimal, proven result round-trips into OCaml. *)

let () =
  let program_file = "lib/reasoning_backend/spike/technician_assignment.lp" in
  match Reasoning_backend.run_clingo ~program_file ~timeout_s:10 with
  | Ok_result { atoms; cost } ->
      Printf.printf "SOLVER RESULT: proven optimal, jobs covered = %s\n"
        (match cost with Some c -> string_of_int (-c) | None -> "?");
      Printf.printf "ASSIGNMENTS:\n";
      List.iter (fun a -> Printf.printf "  %s\n" a) atoms
  | other -> Printf.printf "UNEXPECTED: %s\n" (Reasoning_backend.describe other)
