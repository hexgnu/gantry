(* Property-based tests over Decide.evaluate's boundary cases,
   via qcheck: a handful of well-chosen properties, not an attempt to
   replace test_decide.ml's example-based regression cases. *)

let now = 1000.0
let decimal_of_int n = Option.get (Core.decimal_of_string (string_of_int n))

let ground_fact entity attribute value =
  let raw = Core.raw ~entity ~attribute ~value:(Some value) in
  let provenance =
    Core.
      { asserted_by = "qcheck"; asserted_at = now; provenance_class = Measured }
  in
  let validity = Core.{ asof = now; valid_until = None } in
  match Core.ground raw provenance validity with
  | Error _ -> []
  | Ok fact -> (
      match Core.is_current fact now with
      | Ok current -> [ current ]
      | Error _ -> [])

let min_clearance ~entity ~min_feet =
  Decide.Min_clearance
    {
      clause = "c";
      entity;
      measured_attribute = "measured_clearance_ft";
      min_feet;
    }

(* The verdict must exactly track decimal_compare for any integer
   measured/min_feet pair: no off-by-one, no inversion. *)
let prop_threshold_matches_decimal_compare =
  QCheck.Test.make ~name:"min_clearance verdict tracks decimal_compare"
    ~count:500
    QCheck.(pair int_small int_small)
    (fun (measured_i, min_i) ->
      let measured = decimal_of_int measured_i
      and min_feet = decimal_of_int min_i in
      let req = min_clearance ~entity:"e" ~min_feet in
      let evidence =
        ground_fact "e" "measured_clearance_ft" (Core.Num measured)
      in
      let verdict =
        Decide.evaluate ~rule_set_version:"t" ~evaluated_at:now req evidence
      in
      let should_be_compliant = Core.decimal_compare measured min_feet >= 0 in
      match (verdict.outcome, should_be_compliant) with
      | Decide.Compliant, true -> true
      | Decide.Non_compliant _, false -> true
      | _ -> false)

(* Evidence filed against any entity other than the requirement's own
   never satisfies it: the entity-blind-lookup regression pin. *)
let prop_wrong_entity_never_satisfies =
  QCheck.Test.make
    ~name:"evidence for a different entity never satisfies the requirement"
    ~count:200
    QCheck.(
      triple int_small (string_size (Gen.return 6)) (string_size (Gen.return 6)))
    (fun (min_i, entity_a, entity_b) ->
      QCheck.assume (entity_a <> entity_b);
      let req =
        min_clearance ~entity:entity_a ~min_feet:(decimal_of_int min_i)
      in
      let evidence =
        ground_fact entity_b "measured_clearance_ft"
          (Core.Num (decimal_of_int (min_i + 1)))
      in
      match
        (Decide.evaluate ~rule_set_version:"t" ~evaluated_at:now req evidence)
          .outcome
      with
      | Decide.Cannot_evaluate _ -> true
      | _ -> false)

(* Two distinct measurements for the same (entity, attribute) is always
   Cannot_evaluate, never "first one wins": the other regression pin. *)
let prop_conflicting_evidence_never_resolves_silently =
  QCheck.Test.make
    ~name:
      "conflicting evidence for the same entity+attribute is always \
       cannot_evaluate"
    ~count:200
    QCheck.(pair int_small int_small)
    (fun (a, b) ->
      QCheck.assume (a <> b);
      let req = min_clearance ~entity:"e" ~min_feet:(decimal_of_int 0) in
      let evidence =
        ground_fact "e" "measured_clearance_ft" (Core.Num (decimal_of_int a))
        @ ground_fact "e" "measured_clearance_ft" (Core.Num (decimal_of_int b))
      in
      match
        (Decide.evaluate ~rule_set_version:"t" ~evaluated_at:now req evidence)
          .outcome
      with
      | Decide.Cannot_evaluate _ -> true
      | _ -> false)

(* A non-numeric value for a numeric requirement is always
   Cannot_evaluate, never silently coerced or crashing. *)
let prop_non_numeric_value_is_cannot_evaluate =
  QCheck.Test.make
    ~name:"a string value for a numeric requirement is cannot_evaluate"
    ~count:100
    QCheck.(string_size (Gen.return 8))
    (fun s ->
      let req = min_clearance ~entity:"e" ~min_feet:(decimal_of_int 5) in
      let evidence = ground_fact "e" "measured_clearance_ft" (Core.Str s) in
      match
        (Decide.evaluate ~rule_set_version:"t" ~evaluated_at:now req evidence)
          .outcome
      with
      | Decide.Cannot_evaluate _ -> true
      | _ -> false)

(* The time gate: a witness minted at [now] never satisfies an
   evaluation at any other time, however satisfying its value is. *)
let prop_mistimed_witness_is_always_rejected =
  QCheck.Test.make
    ~name:
      "evidence currency-checked at a different time is always cannot_evaluate"
    ~count:200
    QCheck.(pair int_small int_small)
    (fun (measured_i, dt) ->
      QCheck.assume (dt <> 0);
      let req = min_clearance ~entity:"e" ~min_feet:(decimal_of_int 0) in
      let evidence =
        ground_fact "e" "measured_clearance_ft"
          (Core.Num (decimal_of_int measured_i))
      in
      let verdict =
        Decide.evaluate ~rule_set_version:"t"
          ~evaluated_at:(now +. float_of_int dt)
          req evidence
      in
      match verdict.outcome with Decide.Cannot_evaluate _ -> true | _ -> false)

let () =
  let suite =
    [
      prop_threshold_matches_decimal_compare;
      prop_wrong_entity_never_satisfies;
      prop_conflicting_evidence_never_resolves_silently;
      prop_non_numeric_value_is_cannot_evaluate;
      prop_mistimed_witness_is_always_rejected;
    ]
  in
  exit (QCheck_runner.run_tests ~verbose:true suite)
