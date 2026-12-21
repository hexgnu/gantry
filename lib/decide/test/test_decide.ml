(* T013: the six cases bin/spike/decide_demo.ml demonstrates by hand,
   wired into dune runtest as real assertions -- notably the two
   adversarial regressions this session found and fixed (entity-blind
   lookup, first-wins conflict resolution), which previously only lived
   in a manually-invoked executable nobody re-ran on every decide.ml
   change. T013b: FR-009's diff-classification function. *)

let now = 1000.0

let decimal s = Option.get (Core.decimal_of_string s)

let ground_fact entity attribute value =
  let raw = Core.raw ~entity ~attribute ~value:(Some value) in
  let provenance = Core.{ asserted_by = "test"; asserted_at = now; provenance_class = Measured } in
  let validity = Core.{ asof = now; valid_until = None } in
  match Core.ground raw provenance validity with
  | Error _ -> None
  | Ok fact -> ( match Core.is_current fact now with Ok proof -> Some (fact, proof) | Error _ -> None)

let evidence_of facts = List.filter_map (fun (e, a, v) -> ground_fact e a v) facts

let min_clearance entity =
  Decide.Min_clearance
    { clause = "1.1 HVAC clearance"; entity; measured_attribute = "measured_clearance_ft"; min_feet = decimal "5.0" }

let eval req facts = Decide.evaluate ~rule_set_version:"test" ~evaluated_at:now req (evidence_of facts)

let check name cond = if not cond then failwith (Printf.sprintf "FAILED: %s" name)

let () =
  check "compliant: measured clearance meets the minimum"
    (match (eval (min_clearance "job_1") [ ("job_1", "measured_clearance_ft", Core.Num (decimal "6.0")) ]).outcome with
    | Decide.Compliant -> true
    | _ -> false);

  check "non-compliant: measured clearance is short"
    (match (eval (min_clearance "job_2") [ ("job_2", "measured_clearance_ft", Core.Num (decimal "3.5")) ]).outcome with
    | Decide.Non_compliant _ -> true
    | _ -> false);

  check "cannot evaluate: no clearance measurement captured at all"
    (match (eval (min_clearance "job_3") [ ("job_3", "status", Core.Str "in_progress") ]).outcome with
    | Decide.Cannot_evaluate _ -> true
    | _ -> false);

  check "grounding failure: malformed fact never reaches Decide at all"
    (match (eval (min_clearance "job_4") [ ("job_4", "", Core.Num (decimal "6.0")) ]).outcome with
    | Decide.Cannot_evaluate _ -> true
    | _ -> false);

  (* REGRESSION: evidence for a different entity must never satisfy the
     requirement, even when the attribute matches. *)
  check "regression: matching attribute, wrong entity -> cannot_evaluate, not compliant"
    (match (eval (min_clearance "job_5") [ ("job_6", "measured_clearance_ft", Core.Num (decimal "9.0")) ]).outcome with
    | Decide.Cannot_evaluate _ -> true
    | _ -> false);

  (* REGRESSION: two conflicting measurements for the same (entity,
     attribute) must not silently resolve to "whichever came first". *)
  check "regression: conflicting measurements -> cannot_evaluate, never first-wins"
    (match
       (eval (min_clearance "job_7")
          [
            ("job_7", "measured_clearance_ft", Core.Num (decimal "9.0"));
            ("job_7", "measured_clearance_ft", Core.Num (decimal "3.5"));
          ])
         .outcome
     with
    | Decide.Cannot_evaluate _ -> true
    | _ -> false);

  (* T013b: FR-009 diff classification. *)
  let req = min_clearance "job_1" in
  let v1 = eval req [ ("job_1", "measured_clearance_ft", Core.Num (decimal "6.0")) ] in
  let v2 =
    Decide.evaluate ~rule_set_version:"v2" ~evaluated_at:now req
      (evidence_of [ ("job_1", "measured_clearance_ft", Core.Num (decimal "6.0")) ])
  in
  check "classify_diff: differing rule_set_version is Rule_set_version_driven"
    (Decide.classify_diff
       ~first:(v1, evidence_of [ ("job_1", "measured_clearance_ft", Core.Num (decimal "6.0")) ])
       ~second:(v2, evidence_of [ ("job_1", "measured_clearance_ft", Core.Num (decimal "6.0")) ])
    = Decide.Rule_set_version_driven);

  let ev_initial = evidence_of [ ("job_1", "measured_clearance_ft", Core.Num (decimal "6.0")) ] in
  let v_initial = Decide.evaluate ~rule_set_version:"test" ~evaluated_at:now req ev_initial in
  let ev_changed = evidence_of [ ("job_1", "measured_clearance_ft", Core.Num (decimal "3.0")) ] in
  let v_changed = Decide.evaluate ~rule_set_version:"test" ~evaluated_at:now req ev_changed in
  check "classify_diff: a genuinely different fact value is Fact_driven"
    (Decide.classify_diff ~first:(v_initial, ev_initial) ~second:(v_changed, ev_changed) = Decide.Fact_driven);

  (* Build a fact that's current at t=now but stale by t=now+10, by
     constructing it directly with a valid_until between the two. *)
  let raw = Core.raw ~entity:"job_1" ~attribute:"measured_clearance_ft" ~value:(Some (Core.Num (decimal "6.0"))) in
  let provenance = Core.{ asserted_by = "test"; asserted_at = now; provenance_class = Measured } in
  let validity = Core.{ asof = now; valid_until = Some (now +. 5.0) } in
  let expiring_fact = match Core.ground raw provenance validity with Ok f -> f | Error _ -> failwith "setup" in
  let proof_at_now = match Core.is_current expiring_fact now with Ok p -> p | Error _ -> failwith "setup" in
  let ev_before_expiry = [ (expiring_fact, proof_at_now) ] in
  let v_before_expiry = Decide.evaluate ~rule_set_version:"test" ~evaluated_at:now req ev_before_expiry in
  let later = now +. 10.0 in
  let v_after_expiry = Decide.evaluate ~rule_set_version:"test" ~evaluated_at:later req ev_before_expiry in
  check "classify_diff: same fact content, now stale, is Expiry_driven"
    (Decide.classify_diff ~first:(v_before_expiry, ev_before_expiry) ~second:(v_after_expiry, ev_before_expiry)
    = Decide.Expiry_driven);

  print_endline "OK: all lib/decide regression + FR-009 diff-classification assertions passed"
