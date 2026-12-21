(* specs/003 end to end, for real: ground evidence facts (left brain),
   currency-check them, then run a Decide-stage requirement evaluation
   against them, getting a verdict with a cited, traceable reason -- not
   a checklist item rendered, a compliance judgment grounded and
   explained. *)

let ground_fact entity attribute value =
  let raw = Core.raw ~entity ~attribute ~value in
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
  | Ok fact -> (
      match Core.is_current fact now with
      | Ok proof -> Some (fact, proof)
      | Error (Core.Stale_since t) ->
          Printf.printf "  (currency failure on %s.%s: stale since %f -- routed to review)\n" entity
            attribute t;
          None)
  | Error (Core.Missing_field f) ->
      Printf.printf "  (grounding failure on %s.%s: missing %s -- routed to review)\n" entity
        attribute f;
      None

let run_case label requirement facts_raw =
  Printf.printf "=== %s ===\n" label;
  let evidence = List.filter_map (fun (e, a, v) -> ground_fact e a v) facts_raw in
  List.iter
    (fun (fact, _) -> Printf.printf "  grounded: %s\n" (Core.describe_grounded fact))
    evidence;
  let verdict =
    Decide.evaluate ~rule_set_version:"2026.1" ~evaluated_at:(Unix.gettimeofday ()) requirement
      evidence
  in
  Printf.printf "  VERDICT: %s\n\n" (Decide.describe verdict)

let decimal_exn s = Option.get (Core.decimal_of_string s)

let () =
  let clearance_req =
    Decide.Min_clearance { clause = "1.1 HVAC clearance"; min_feet = decimal_exn "5.0" }
  in
  run_case "compliant: measured clearance meets the minimum" clearance_req
    [ ("job_1", "measured_clearance_ft", Core.Num (decimal_exn "6.0")) ];

  run_case "non-compliant: measured clearance is short" clearance_req
    [ ("job_2", "measured_clearance_ft", Core.Num (decimal_exn "3.5")) ];

  run_case "cannot evaluate: no clearance measurement captured at all" clearance_req
    [ ("job_3", "status", Core.Str "in_progress") ];

  run_case "grounding failure: malformed fact never reaches Decide at all" clearance_req
    [ ("job_4", "", Core.Num (decimal_exn "6.0")) ]
