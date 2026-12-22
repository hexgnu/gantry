(* specs/003 end to end, for real: ground evidence facts (left brain),
   currency-check them, then run a Decide-stage requirement evaluation
   against them, getting a verdict with a cited, traceable reason: not
   a checklist item rendered, a compliance judgment grounded and
   explained. *)

(* One timestamp for the whole run: Decide.evaluate rejects any currency
   witness not checked at its own evaluated_at, so minting witnesses at
   one gettimeofday and evaluating at a second would be refused. *)
let now = Unix.gettimeofday ()

let ground_fact entity attribute value =
  let raw = Core.raw ~entity ~attribute ~value:(Some value) in
  let provenance =
    Core.
      {
        asserted_by = "technician_42";
        asserted_at = now;
        provenance_class = Measured;
      }
  in
  let validity = Core.{ asof = now; valid_until = None } in
  match Core.ground raw provenance validity with
  | Ok fact -> (
      match Core.is_current fact now with
      | Ok current -> Some current
      | Error (Core.Stale_since t) ->
          Printf.printf
            "  (currency failure on %s.%s: stale since %f, routed to review)\n"
            entity attribute t;
          None
      | Error (Core.Not_yet_effective_until t) ->
          Printf.printf
            "  (currency failure on %s.%s: takes effect at %f, routed to review)\n"
            entity attribute t;
          None)
  | Error (Core.Missing_field f) ->
      Printf.printf
        "  (grounding failure on %s.%s: missing %s, routed to review)\n" entity
        attribute f;
      None

let run_case label requirement facts_raw =
  Printf.printf "=== %s ===\n" label;
  let evidence =
    List.filter_map (fun (e, a, v) -> ground_fact e a v) facts_raw
  in
  List.iter
    (fun cf ->
      Printf.printf "  grounded: %s\n"
        (Core.describe_grounded (Core.current_fact_term cf)))
    evidence;
  let verdict =
    Decide.evaluate ~rule_set_version:"2026.1" ~evaluated_at:now requirement
      evidence
  in
  Printf.printf "  VERDICT: %s\n\n" (Decide.describe verdict)

open Testkit

let min_clearance entity =
  Decide.Min_clearance
    {
      clause = "1.1 HVAC clearance";
      entity;
      measured_attribute = "measured_clearance_ft";
      min_feet = decimal "5.0";
    }

let () =
  run_case "compliant: measured clearance meets the minimum"
    (min_clearance "job_1")
    [ ("job_1", "measured_clearance_ft", Core.Num (decimal "6.0")) ];

  run_case "non-compliant: measured clearance is short" (min_clearance "job_2")
    [ ("job_2", "measured_clearance_ft", Core.Num (decimal "3.5")) ];

  run_case "cannot evaluate: no clearance measurement captured at all"
    (min_clearance "job_3")
    [ ("job_3", "status", Core.Str "in_progress") ];

  run_case "grounding failure: malformed fact never reaches Decide at all"
    (min_clearance "job_4")
    [ ("job_4", "", Core.Num (decimal "6.0")) ];

  (* Regression demo: evidence for a different entity must never satisfy
     this requirement, even if the attribute name matches. *)
  run_case "cannot evaluate: matching attribute, wrong entity"
    (min_clearance "job_5")
    [ ("job_6", "measured_clearance_ft", Core.Num (decimal "9.0")) ];

  (* Regression demo: two conflicting measurements for the same entity
     must not silently resolve to "whichever came first." *)
  run_case "cannot evaluate: conflicting measurements for the same entity"
    (min_clearance "job_7")
    [
      ("job_7", "measured_clearance_ft", Core.Num (decimal "9.0"));
      ("job_7", "measured_clearance_ft", Core.Num (decimal "3.5"));
    ]
