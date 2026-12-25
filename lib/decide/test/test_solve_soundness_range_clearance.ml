(* Solve.check_soundness's overlapping-scope detection, extended to
   Range_clearance (spec 005: "supported everywhere Min_clearance
   already is"). This feature's own Case never calls check_soundness
   at runtime, so this is the only place the range_clearance branch of
   solve.ml's scope_of / soundness.lp's overlap rule is exercised
   against real clingo. *)

open Testkit

let range_clearance clause entity min_feet max_feet =
  Decide.Range_clearance
    {
      clause;
      entity;
      measured_attribute = "measured_clearance_ft";
      min_feet = decimal min_feet;
      max_feet = decimal max_feet;
    }

let min_clearance clause entity min_feet =
  Decide.Min_clearance
    {
      clause;
      entity;
      measured_attribute = "measured_clearance_ft";
      min_feet = decimal min_feet;
    }

let () =
  (* Two different clauses, same (entity, attribute) scope, different
     ranges: ambiguous which range actually applies to a measurement,
     the two-sided analog of min_clearance's overlapping-scope case. *)
  check "unsound: overlapping range_clearance scope with incompatible ranges"
    (match
       Solve.check_soundness ~rule_set_version:"test"
         [
           range_clearance "HVAC.2 vent clearance" "vent_1" "2.5" "3.0";
           range_clearance "9.9 Some other clause" "vent_1" "2.0" "2.4";
         ]
         ~timeout_s:10
     with
    | Ok (Unsound (Overlapping_scope { clause_a; clause_b; entity; attribute }))
      ->
        List.sort compare [ clause_a; clause_b ]
        = [ "9.9 Some other clause"; "HVAC.2 vent clearance" ]
        && entity = "vent_1"
        && attribute = "measured_clearance_ft"
    | _ -> false);

  (* Cross-kind: a min_clearance floor and a range_clearance window
     over the SAME (entity, attribute), different clauses: always
     ambiguous regardless of the specific thresholds. Before the
     cross-kind overlapping_scope rules existed, this case reported
     Sound against real clingo (a genuine gap: range_clearance
     was not "supported everywhere Min_clearance already is" for
     declarations of mixed kind). *)
  check "unsound: min_clearance and range_clearance overlapping the same scope"
    (match
       Solve.check_soundness ~rule_set_version:"test"
         [
           min_clearance "1.1 HVAC clearance" "vent_1" "5.0";
           range_clearance "HVAC.2 vent clearance" "vent_1" "2.0" "3.0";
         ]
         ~timeout_s:10
     with
    | Ok (Unsound (Overlapping_scope { clause_a; clause_b; entity; attribute }))
      ->
        List.sort compare [ clause_a; clause_b ]
        = [ "1.1 HVAC clearance"; "HVAC.2 vent clearance" ]
        && entity = "vent_1"
        && attribute = "measured_clearance_ft"
    | _ -> false);

  (* Two range_clearance requirements over disjoint entities: no
     overlap, still Sound. *)
  check "sound: two range_clearance requirements, disjoint entities"
    (match
       Solve.check_soundness ~rule_set_version:"test"
         [
           range_clearance "HVAC.2 vent clearance" "vent_1" "2.5" "3.0";
           range_clearance "HVAC.2 vent clearance" "vent_2" "2.5" "3.0";
         ]
         ~timeout_s:10
     with
    | Ok Sound -> true
    | _ -> false);

  print_endline
    "OK: all lib/decide Solve.check_soundness range_clearance assertions passed"
