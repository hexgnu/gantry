(* Minimal Decide stage (ADR-0017): requirement + grounded evidence ->
   verdict + cited reason. Generic clearance/evidence-presence example,
   structurally representative of a facility-inspection standard
   (numeric clearance bound + required-evidence check) -- NOT any
   specific partner's confidential document content.

   [evaluate] only accepts [(Core.grounded Core.term * Core.proof_of_currency)]
   pairs -- not [Core.grounded Core.term] alone. Since [Core.proof_of_currency]
   is abstract (core.mli) and the only way to get one is a successful
   [Core.is_current] call, a caller cannot pass an ungrounded or
   not-yet-currency-checked fact to this function; it's a compile error,
   not a convention this module has to uphold by discipline. The
   requirement match is exhaustive (-warn-error +8, same discipline as
   rule_check.ml): adding a new requirement kind without updating
   evaluate fails to compile. *)

type requirement =
  | Min_clearance of { clause : string; min_feet : Core.decimal }
  | Required_evidence_present of { clause : string; evidence_kind : string }

type verdict =
  | Compliant of { clause : string; rule_set_version : string; evaluated_at : float }
  | Non_compliant of {
      clause : string;
      reason : string;
      rule_set_version : string;
      evaluated_at : float;
    }
  | Cannot_evaluate of {
      clause : string;
      reason : string;
      rule_set_version : string;
      evaluated_at : float;
    }
      (* Required grounded fact is simply absent (or present but not the
         shape this check needs) -- not a violation, a gap in what's
         known. Distinct from Non_compliant: an unproven requirement
         isn't the same claim as a proven violation. *)

type evidence = (Core.grounded Core.term * Core.proof_of_currency) list

let find_value (facts : evidence) (attribute : string) : Core.value option =
  List.find_map
    (fun (fact, (_ : Core.proof_of_currency)) ->
      if Core.fact_attribute fact = attribute then Some (Core.fact_value fact) else None)
    facts

let evaluate ~(rule_set_version : string) ~(evaluated_at : float) (req : requirement)
    (facts : evidence) : verdict =
  match req with
  | Min_clearance { clause; min_feet } -> (
      match find_value facts "measured_clearance_ft" with
      | None ->
          Cannot_evaluate
            { clause; reason = "no clearance measurement was captured"; rule_set_version; evaluated_at }
      | Some (Core.Num measured) ->
          if Core.decimal_compare measured min_feet >= 0 then
            Compliant { clause; rule_set_version; evaluated_at }
          else
            Non_compliant
              {
                clause;
                reason =
                  Printf.sprintf "measured clearance %sft is below the required %sft"
                    (Core.string_of_decimal measured) (Core.string_of_decimal min_feet);
                rule_set_version;
                evaluated_at;
              }
      | Some other ->
          Cannot_evaluate
            {
              clause;
              reason = Printf.sprintf "captured value %S is not a number" (Core.string_of_value other);
              rule_set_version;
              evaluated_at;
            })
  | Required_evidence_present { clause; evidence_kind } -> (
      match find_value facts evidence_kind with
      | Some (Core.Bool true) -> Compliant { clause; rule_set_version; evaluated_at }
      | Some (Core.Bool false) ->
          Non_compliant
            {
              clause;
              reason = Printf.sprintf "%s was captured as false" evidence_kind;
              rule_set_version;
              evaluated_at;
            }
      | None ->
          Cannot_evaluate
            {
              clause;
              reason = Printf.sprintf "no %s fact present" evidence_kind;
              rule_set_version;
              evaluated_at;
            }
      | Some other ->
          Cannot_evaluate
            {
              clause;
              reason =
                Printf.sprintf "%s has unrecognized value %S, expected a boolean" evidence_kind
                  (Core.string_of_value other);
              rule_set_version;
              evaluated_at;
            })

let describe = function
  | Compliant { clause; rule_set_version; _ } ->
      Printf.sprintf "COMPLIANT (%s, rule-set %s)" clause rule_set_version
  | Non_compliant { clause; reason; rule_set_version; _ } ->
      Printf.sprintf "NON-COMPLIANT (%s, rule-set %s): %s" clause rule_set_version reason
  | Cannot_evaluate { clause; reason; rule_set_version; _ } ->
      Printf.sprintf "CANNOT EVALUATE (%s, rule-set %s): %s" clause rule_set_version reason
