(* specs/003 end to end, for real: ground evidence facts (left brain),
   then run a Decide-stage requirement evaluation against them, getting
   a verdict with a cited, traceable reason -- not a checklist item
   rendered, a compliance judgment grounded and explained. *)

let ground_fact entity attribute value =
  let raw = Core.Raw { entity; attribute; value } in
  let now = Unix.gettimeofday () in
  let provenance =
    Core.
      {
        asserted_by = "technician_42";
        asserted_at = now;
        provenance_class = Measured;
        supersedes = None;
      }
  in
  let validity = Core.{ asof = now; valid_until = None } in
  match Core.ground raw provenance validity with
  | Ok fact -> Some (attribute, value, fact)
  | Error (Core.Missing_field f) ->
      Printf.printf "  (grounding failure on %s.%s: missing %s -- routed to review)\n" entity
        attribute f;
      None

let run_case label requirement facts_raw =
  Printf.printf "=== %s ===\n" label;
  let grounded =
    List.filter_map (fun (e, a, v) -> ground_fact e a v) facts_raw
  in
  List.iter
    (fun (_, _, fact) -> Printf.printf "  grounded: %s\n" (Core.describe_grounded fact))
    grounded;
  let facts_assoc = List.map (fun (a, v, _) -> (a, v)) grounded in
  let verdict = Decide.evaluate requirement facts_assoc in
  Printf.printf "  VERDICT: %s\n\n" (Decide.describe verdict)

let () =
  let clearance_req =
    Decide.Min_clearance { clause = "1.1 HVAC clearance"; min_feet = 5.0 }
  in
  run_case "compliant: measured clearance meets the minimum" clearance_req
    [ ("job_1", "measured_clearance_ft", "6.0") ];

  run_case "non-compliant: measured clearance is short" clearance_req
    [ ("job_2", "measured_clearance_ft", "3.5") ];

  run_case "cannot evaluate: no clearance measurement captured at all" clearance_req
    [ ("job_3", "status", "in_progress") ];

  run_case "grounding failure: malformed fact never reaches Decide at all" clearance_req
    [ ("job_4", "", "6.0") ]
