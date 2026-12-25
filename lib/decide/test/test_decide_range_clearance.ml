(* Range_clearance (spec 005): compliant iff
   min_feet <= measured <= max_feet. Boundary cases on both sides of
   both thresholds, the two-sided analog of test_decide.ml's
   Min_clearance coverage. *)

let now = 1000.0

open Testkit

let ground_fact entity attribute value =
  let raw = Core.raw ~entity ~attribute ~value:(Some value) in
  let provenance =
    Core.
      { asserted_by = "test"; asserted_at = now; provenance_class = Measured }
  in
  let validity = Core.{ asof = now; valid_until = None } in
  match Core.ground raw provenance validity with
  | Error _ -> None
  | Ok fact -> (
      match Core.is_current fact now with
      | Ok current -> Some current
      | Error _ -> None)

let evidence_of facts =
  List.filter_map (fun (e, a, v) -> ground_fact e a v) facts

(* 2.5ft-3.0ft standing in for HVAC.2's real 30-36 inch range: the
   kernel operates on whatever unit the caller's min_feet/max_feet
   represents, same genericity as test_decide.ml's own clearance tests. *)
let range_clearance entity =
  Decide.Range_clearance
    {
      clause = "HVAC.2 vent clearance";
      entity;
      measured_attribute = "measured_clearance_ft";
      min_feet = decimal "2.5";
      max_feet = decimal "3.0";
    }

let eval req facts =
  Decide.evaluate ~rule_set_version:"test" ~evaluated_at:now req
    (evidence_of facts)

let () =
  check "non-compliant: just below the minimum"
    (match
       (eval (range_clearance "vent_1")
          [ ("vent_1", "measured_clearance_ft", Core.Num (decimal "2.49")) ])
         .outcome
     with
    | Decide.Non_compliant _ -> true
    | _ -> false);

  check "compliant: exactly at the minimum"
    (match
       (eval (range_clearance "vent_2")
          [ ("vent_2", "measured_clearance_ft", Core.Num (decimal "2.5")) ])
         .outcome
     with
    | Decide.Compliant -> true
    | _ -> false);

  check "compliant: exactly at the maximum"
    (match
       (eval (range_clearance "vent_3")
          [ ("vent_3", "measured_clearance_ft", Core.Num (decimal "3.0")) ])
         .outcome
     with
    | Decide.Compliant -> true
    | _ -> false);

  check "non-compliant: just above the maximum"
    (match
       (eval (range_clearance "vent_4")
          [ ("vent_4", "measured_clearance_ft", Core.Num (decimal "3.01")) ])
         .outcome
     with
    | Decide.Non_compliant _ -> true
    | _ -> false);

  check "cannot evaluate: no clearance measurement captured at all"
    (match (eval (range_clearance "vent_5") []).outcome with
    | Decide.Cannot_evaluate _ -> true
    | _ -> false);

  print_endline "OK: all lib/decide Range_clearance assertions passed"
