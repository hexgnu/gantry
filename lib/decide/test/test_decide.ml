(* The six cases bin/spike/decide_demo.ml demonstrates by hand,
   wired into dune runtest as real assertions, notably the regression
   pins for two adversarial bugs (entity-blind lookup, first-wins
   conflict resolution). Also covers diff classification between two
   evaluations of the same requirement. *)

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

let min_clearance entity =
  Decide.Min_clearance
    {
      clause = "1.1 HVAC clearance";
      entity;
      measured_attribute = "measured_clearance_ft";
      min_feet = decimal "5.0";
    }

let eval req facts =
  Decide.evaluate ~rule_set_version:"test" ~evaluated_at:now req
    (evidence_of facts)

let () =
  check "compliant: measured clearance meets the minimum"
    (match
       (eval (min_clearance "job_1")
          [ ("job_1", "measured_clearance_ft", Core.Num (decimal "6.0")) ])
         .outcome
     with
    | Decide.Compliant -> true
    | _ -> false);

  check "non-compliant: measured clearance is short"
    (match
       (eval (min_clearance "job_2")
          [ ("job_2", "measured_clearance_ft", Core.Num (decimal "3.5")) ])
         .outcome
     with
    | Decide.Non_compliant _ -> true
    | _ -> false);

  check "cannot evaluate: no clearance measurement captured at all"
    (match
       (eval (min_clearance "job_3")
          [ ("job_3", "status", Core.Str "in_progress") ])
         .outcome
     with
    | Decide.Cannot_evaluate _ -> true
    | _ -> false);

  check "grounding failure: malformed fact never reaches Decide at all"
    (match
       (eval (min_clearance "job_4")
          [ ("job_4", "", Core.Num (decimal "6.0")) ])
         .outcome
     with
    | Decide.Cannot_evaluate _ -> true
    | _ -> false);

  (* REGRESSION: evidence for a different entity must never satisfy the
     requirement, even when the attribute matches. *)
  check
    "regression: matching attribute, wrong entity -> cannot_evaluate, not \
     compliant"
    (match
       (eval (min_clearance "job_5")
          [ ("job_6", "measured_clearance_ft", Core.Num (decimal "9.0")) ])
         .outcome
     with
    | Decide.Cannot_evaluate _ -> true
    | _ -> false);

  (* REGRESSION: two conflicting measurements for the same (entity,
     attribute) must not silently resolve to "whichever came first". *)
  check
    "regression: conflicting measurements -> cannot_evaluate, never first-wins"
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

  (* Time gate: a currency witness minted at one time is rejected at
     another. A separable (fact * proof_of_currency) pair lets a proof
     minted from any always-valid fact validate ANY fact at ANY time;
     the pairing forgery is a compile error (there is no pair value to
     forge), and the time-reuse forgery is this deterministic rejection.
     If evaluate ever discards the binding, this check fails. *)
  let req = min_clearance "job_1" in
  let ev_checked_at_now =
    evidence_of [ ("job_1", "measured_clearance_ft", Core.Num (decimal "6.0")) ]
  in
  check
    "time gate: evidence checked at t1 is rejected by an evaluation at t2, \
     never trusted"
    (match
       (Decide.evaluate ~rule_set_version:"test" ~evaluated_at:(now +. 100.0)
          req ev_checked_at_now)
         .outcome
     with
    | Decide.Cannot_evaluate { reason } ->
        (* The rejection must name the mismatch, not just refuse. *)
        let contains s sub =
          let n = String.length sub in
          let rec go i =
            i + n <= String.length s && (String.sub s i n = sub || go (i + 1))
          in
          go 0
        in
        contains reason "currency-checked at"
    | _ -> false);

  (* Diff classification. *)
  let v1 =
    eval req [ ("job_1", "measured_clearance_ft", Core.Num (decimal "6.0")) ]
  in
  check
    "classify_diff: identical runs are No_diff, never Fact_driven by \
     fallthrough"
    (Decide.classify_diff ~first:(v1, ev_checked_at_now)
       ~second:(v1, ev_checked_at_now)
    = Decide.No_diff);

  (* A scale-only rewrite (6.0 -> 6.00) is the same number, hence the
     same outcome, hence No_diff. *)
  let ev_rescaled =
    evidence_of
      [ ("job_1", "measured_clearance_ft", Core.Num (decimal "6.00")) ]
  in
  let v_rescaled =
    eval req [ ("job_1", "measured_clearance_ft", Core.Num (decimal "6.00")) ]
  in
  check "classify_diff: scale-only value change (6.0 -> 6.00) is No_diff"
    (Decide.classify_diff ~first:(v1, ev_checked_at_now)
       ~second:(v_rescaled, ev_rescaled)
    = Decide.No_diff);

  (* And when outcomes DO differ but the only evidence difference is
     scale, that difference must not be blamed: decimal-aware comparison
     finds no fact change, so the answer is Unexplained, not
     Fact_driven. (Outcomes made to differ by evaluating against a
     different min_feet under the same rule_set_version, exactly the
     inconsistent-input shape Unexplained exists to name.) *)
  let stricter =
    Decide.Min_clearance
      {
        clause = "1.1 HVAC clearance";
        entity = "job_1";
        measured_attribute = "measured_clearance_ft";
        min_feet = decimal "7.0";
      }
  in
  let v_stricter =
    Decide.evaluate ~rule_set_version:"test" ~evaluated_at:now stricter
      ev_rescaled
  in
  check "classify_diff: scale-only evidence difference is never Fact_driven"
    (Decide.classify_diff ~first:(v1, ev_checked_at_now)
       ~second:(v_stricter, ev_rescaled)
    = Decide.Unexplained);

  let v2 =
    Decide.evaluate ~rule_set_version:"v2" ~evaluated_at:now req
      (evidence_of
         [ ("job_1", "measured_clearance_ft", Core.Num (decimal "6.0")) ])
  in
  check "classify_diff: differing rule_set_version is Rule_set_version_driven"
    (Decide.classify_diff
       ~first:
         ( v1,
           evidence_of
             [ ("job_1", "measured_clearance_ft", Core.Num (decimal "6.0")) ] )
       ~second:
         ( {
             v2 with
             outcome = Decide.Cannot_evaluate { reason = "forced difference" };
           },
           evidence_of
             [ ("job_1", "measured_clearance_ft", Core.Num (decimal "6.0")) ] )
    = Decide.Rule_set_version_driven);

  let ev_initial =
    evidence_of [ ("job_1", "measured_clearance_ft", Core.Num (decimal "6.0")) ]
  in
  let v_initial =
    Decide.evaluate ~rule_set_version:"test" ~evaluated_at:now req ev_initial
  in
  let ev_changed =
    evidence_of [ ("job_1", "measured_clearance_ft", Core.Num (decimal "3.0")) ]
  in
  let v_changed =
    Decide.evaluate ~rule_set_version:"test" ~evaluated_at:now req ev_changed
  in
  check
    "classify_diff: a genuinely different fact value is Fact_driven and NAMES \
     the fact"
    (match
       Decide.classify_diff ~first:(v_initial, ev_initial)
         ~second:(v_changed, ev_changed)
     with
    | Decide.Fact_driven
        [
          {
            entity = "job_1";
            attribute = "measured_clearance_ft";
            old_value = Some (Core.Num old_v);
            new_value = Some (Core.Num new_v);
          };
        ] ->
        Core.decimal_compare old_v (decimal "6.0") = 0
        && Core.decimal_compare new_v (decimal "3.0") = 0
    | _ -> false);

  (* Expiry: a fact current at t=now but stale by t=now+10. Re-minting
     the evidence at the later time (the only honest way to evaluate at
     it) drops the expired fact, so the second run has no measurement:
     "we no longer know that's true", not "it changed". *)
  let raw =
    Core.raw ~entity:"job_1" ~attribute:"measured_clearance_ft"
      ~value:(Some (Core.Num (decimal "6.0")))
  in
  let provenance =
    Core.
      { asserted_by = "test"; asserted_at = now; provenance_class = Measured }
  in
  let validity = Core.{ asof = now; valid_until = Some (now +. 5.0) } in
  let expiring_fact =
    match Core.ground raw provenance validity with
    | Ok f -> f
    | Error _ -> failwith "setup"
  in
  let current_at_now =
    match Core.is_current expiring_fact now with
    | Ok c -> c
    | Error _ -> failwith "setup"
  in
  let ev_before_expiry = [ current_at_now ] in
  let v_before_expiry =
    Decide.evaluate ~rule_set_version:"test" ~evaluated_at:now req
      ev_before_expiry
  in
  let later = now +. 10.0 in
  (match Core.is_current expiring_fact later with
  | Ok _ -> failwith "setup: fact should be stale at the later time"
  | Error (Core.Stale_since _) -> ()
  | Error (Core.Not_yet_effective_until _) ->
      failwith "setup: fact is past its asof, not before it");
  let ev_after_expiry = [] in
  let v_after_expiry =
    Decide.evaluate ~rule_set_version:"test" ~evaluated_at:later req
      ev_after_expiry
  in
  check
    "classify_diff: a fact dropping out because it went stale is \
     Expiry_driven, not Fact_driven"
    (Decide.classify_diff
       ~first:(v_before_expiry, ev_before_expiry)
       ~second:(v_after_expiry, ev_after_expiry)
    = Decide.Expiry_driven);

  print_endline
    "OK: all lib/decide regression + diff-classification assertions passed"
