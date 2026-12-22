(* spec 004 end to end, for real: Decide.Solve.check_soundness and
   Decide.Solve.plan_evidence_capture against the real clingo binary:
   quickstart.md's scenarios A/B/E/F/G, run by hand before any CLI/MCP
   surface wraps either capability (no real caller needs that yet). *)

open Testkit

let min_clearance clause entity min_feet =
  Decide.Min_clearance
    {
      clause;
      entity;
      measured_attribute = "measured_clearance_ft";
      min_feet = decimal min_feet;
    }

let describe_soundness = function
  | Solve.Sound -> "Sound"
  | Solve.Unsound (Duplicate_clause { clause; conflicting_params }) ->
      Printf.sprintf
        "Unsound: Duplicate_clause { clause = %S; conflicting_params = [%s] }"
        clause
        (String.concat "; "
           (List.map
              (fun (k, v) -> Printf.sprintf "(%S,%S)" k v)
              conflicting_params))
  | Solve.Unsound (Overlapping_scope { clause_a; clause_b; entity; attribute })
    ->
      Printf.sprintf
        "Unsound: Overlapping_scope { clause_a = %S; clause_b = %S; entity = \
         %S; attribute = %S }"
        clause_a clause_b entity attribute

let describe_plan (plan : Solve.plan) =
  Printf.sprintf "total_captures = %d\n  captures: [%s]\n  settled_by:\n%s"
    plan.total_captures
    (String.concat "; "
       (List.map (fun (e, a) -> Printf.sprintf "(%S,%S)" e a) plan.captures))
    (String.concat "\n"
       (List.map
          (fun (req, (e, a)) ->
            Printf.sprintf "    %s.%s -> (%S,%S)" req.Solve.entity
              req.Solve.attribute e a)
          plan.settled_by))

let open_req ?(asof = 1000.0) ?valid_until entity attribute :
    Solve.open_requirement =
  {
    requirement =
      Decide.Min_clearance
        {
          clause = "x";
          entity;
          measured_attribute = attribute;
          min_feet = decimal "5.0";
        };
    entity;
    attribute;
    valid_window = { asof; valid_until };
  }

let run_soundness label declared =
  Printf.printf "=== soundness: %s ===\n" label;
  (match
     Solve.check_soundness ~rule_set_version:"2026.1" declared ~timeout_s:10
   with
  | Ok result ->
      Printf.printf "SOUNDNESS RESULT: %s\n" (describe_soundness result)
  | Error status ->
      Printf.printf "SOLVE FAILURE: %s\n" (Reasoning_backend.describe status));
  print_newline ()

let run_plan label open_reqs ~timeout_s =
  Printf.printf "=== plan: %s ===\n" label;
  (match Solve.plan_evidence_capture open_reqs ~timeout_s with
  | Ok plan -> Printf.printf "PLAN: %s\n" (describe_plan plan)
  | Error status ->
      Printf.printf "SOLVE FAILURE: %s\n" (Reasoning_backend.describe status));
  print_newline ()

let () =
  match Sys.argv with
  | [| _; "soundness-sound" |] ->
      run_soundness "sound rule set"
        [
          min_clearance "1.1 HVAC clearance" "job_1" "5.0";
          min_clearance "2.1 HVAC clearance" "job_2" "6.0";
        ]
  | [| _; "soundness-unsound" |] ->
      run_soundness
        "unsound rule set (duplicate clause, conflicting thresholds)"
        [
          min_clearance "1.1 HVAC clearance" "job_1" "5.0";
          min_clearance "1.1 HVAC clearance" "job_1" "6.0";
        ]
  | [| _; "plan-independent" |] ->
      run_plan "three independent requirements"
        [
          open_req "job_1" "measured_clearance_ft";
          open_req "job_2" "measured_clearance_ft";
          open_req "job_3" "measured_clearance_ft";
        ]
        ~timeout_s:10
  | [| _; "plan-shared-fact" |] ->
      run_plan "two requirements sharing one fact"
        [
          open_req "job_7" "measured_clearance_ft";
          open_req "job_7" "measured_clearance_ft";
        ]
        ~timeout_s:10
  | [| _; "plan-timeout" |] ->
      (* A real, deterministic timeout needs a genuinely slow clingo (see
         test_solve_plan.ml's fake-binary technique); this one-
         requirement case against a real, fast clingo will normally
         return Ok quickly; it's here to demonstrate the call shape, not
         to reliably exercise the timeout path by hand. *)
      run_plan
        "single requirement, tiny timeout (usually still Ok against a fast \
         real clingo)"
        [ open_req "job_1" "measured_clearance_ft" ]
        ~timeout_s:1
  | _ ->
      prerr_endline
        "usage: decide_solve_demo.exe \
         <soundness-sound|soundness-unsound|plan-independent|plan-shared-fact|plan-timeout>";
      exit 1
