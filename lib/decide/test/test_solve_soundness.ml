(* Solve.check_soundness against real clingo: a declared rule set's
   soundness, never decide.ml's own pattern-match branches (see
   solve.mli's load-bearing scope note). Covers sound, empty,
   duplicate-clause, overlapping-scope, and backend-unavailable cases. *)

open Testkit

let min_clearance clause entity min_feet =
  Decide.Min_clearance
    {
      clause;
      entity;
      measured_attribute = "measured_clearance_ft";
      min_feet = decimal min_feet;
    }

let () =
  (* A declared set of two non-conflicting requirements is Sound. *)
  check "sound: two independent requirements"
    (match
       Solve.check_soundness ~rule_set_version:"test"
         [
           min_clearance "1.1 HVAC clearance" "job_1" "5.0";
           min_clearance "2.1 HVAC clearance" "job_2" "6.0";
         ]
         ~timeout_s:10
     with
    | Ok Sound -> true
    | _ -> false);

  (* An empty declared set has no reachable inputs at all:
     still a definite Sound, never vacuous/undefined. *)
  check "sound: empty declared set is still a definite Sound"
    (match Solve.check_soundness ~rule_set_version:"test" [] ~timeout_s:10 with
    | Ok Sound -> true
    | _ -> false);

  (* Same clause id declared twice with different thresholds. *)
  check "unsound: duplicate clause id with conflicting parameters"
    (match
       Solve.check_soundness ~rule_set_version:"test"
         [
           min_clearance "1.1 HVAC clearance" "job_1" "5.0";
           min_clearance "1.1 HVAC clearance" "job_1" "6.0";
         ]
         ~timeout_s:10
     with
    | Ok (Unsound (Duplicate_clause { clause; conflicting_params })) ->
        clause = "1.1 HVAC clearance"
        && List.mem ("min_feet", "5.0") conflicting_params
        && List.mem ("min_feet", "6.0") conflicting_params
    | _ -> false);

  (* Two different clauses, same (entity, attribute) scope, different thresholds. *)
  check "unsound: overlapping scope with incompatible logic"
    (match
       Solve.check_soundness ~rule_set_version:"test"
         [
           min_clearance "1.1 HVAC clearance" "job_1" "5.0";
           min_clearance "9.9 Some other clause" "job_1" "6.0";
         ]
         ~timeout_s:10
     with
    | Ok (Unsound (Overlapping_scope { clause_a; clause_b; entity; attribute }))
      ->
        List.sort compare [ clause_a; clause_b ]
        = [ "1.1 HVAC clearance"; "9.9 Some other clause" ]
        && entity = "job_1"
        && attribute = "measured_clearance_ft"
    | _ -> false);

  (* Solve backend unreachable: never a silent Ok Sound. clingo
     specifically is made unreachable by restricting PATH to a directory
     without it and clearing GANTRY_CLINGO_PATH (reasoning_backend.ml's
     own documented override, checked before PATH; clearing both is
     required, restricting PATH alone is insufficient whenever the
     ambient environment happens to set the override). The resulting
     ENOENT is exactly what run_clingo's exit-code dispatch classifies as
     Backend_error. *)
  Unix.putenv "PATH" "/usr/bin:/bin";
  Unix.putenv "GANTRY_CLINGO_PATH" "";
  check "backend unavailable: never a silent Ok Sound"
    (match
       Solve.check_soundness ~rule_set_version:"test"
         [ min_clearance "1.1 HVAC clearance" "job_1" "5.0" ]
         ~timeout_s:10
     with
    | Error (Reasoning_backend.Backend_error _ | Reasoning_backend.Timeout) ->
        true
    | _ -> false);

  print_endline "OK: all lib/decide Solve.check_soundness assertions passed"
