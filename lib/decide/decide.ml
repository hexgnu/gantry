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
   evaluate fails to compile. [requirement_kind] (below) is the
   exhaustive-checked source of truth for the kind-string every caller
   (e.g. bin/decide's JSON decoder) should use rather than re-typing the
   literal -- it only protects the encode direction, since a JSON
   decoder's string -> variant dispatch has no way to be compiler-
   checked for exhaustiveness without codegen; that's a real, named
   limit, not assumed solved. *)

type requirement =
  | Min_clearance of { clause : string; entity : string; measured_attribute : string; min_feet : Core.decimal }
  | Required_evidence_present of { clause : string; entity : string; evidence_kind : string }

let requirement_kind = function
  | Min_clearance _ -> "min_clearance"
  | Required_evidence_present _ -> "required_evidence_present"

(* One outcome per requirement, wrapped in one envelope -- not three
   verdict constructors each repeating clause/rule_set_version/
   evaluated_at verbatim. *)
type outcome =
  | Compliant
  | Non_compliant of { reason : string }
  | Cannot_evaluate of { reason : string }
      (* Required grounded fact is simply absent, conflicting, or the
         wrong shape -- not a violation, a gap in what's known. Distinct
         from Non_compliant: an unproven requirement isn't the same
         claim as a proven violation. *)

type verdict = {
  clause : string;
  rule_set_version : string;
  evaluated_at : float;
  outcome : outcome;
}

type evidence = (Core.grounded Core.term * Core.proof_of_currency) list

type lookup_failure =
  | Absent
  | Conflicting of Core.value list

(* Entity- AND attribute-scoped: a prior revision matched on attribute
   alone, so evidence asserted about an unrelated entity silently
   satisfied a requirement it had nothing to do with. Two or more
   distinct values for the same (entity, attribute) is ambiguous input,
   not "first one wins" -- the fact log's own supersession semantics
   (spec 001) are what should have already resolved this to one current
   value before it ever reaches Decide; if it hasn't, Decide refuses to
   guess which one is current rather than picking arbitrarily. *)
let find_value (facts : evidence) ~(entity : string) ~(attribute : string) :
    (Core.value, lookup_failure) result =
  let matches =
    List.filter_map
      (fun (fact, (_ : Core.proof_of_currency)) ->
        if Core.fact_entity fact = entity && Core.fact_attribute fact = attribute then
          Some (Core.fact_value fact)
        else None)
      facts
  in
  match matches with [] -> Error Absent | [ v ] -> Ok v | vs -> Error (Conflicting vs)

let evaluate ~(rule_set_version : string) ~(evaluated_at : float) (req : requirement)
    (facts : evidence) : verdict =
  let envelope ~clause outcome = { clause; rule_set_version; evaluated_at; outcome } in
  let cannot_evaluate ~clause reason = envelope ~clause (Cannot_evaluate { reason }) in
  let absent_or_conflicting ~clause ~kind ~entity = function
    | Absent -> cannot_evaluate ~clause (Printf.sprintf "no %s fact was captured for %s" kind entity)
    | Conflicting _ ->
        cannot_evaluate ~clause (Printf.sprintf "conflicting %s facts were captured for %s" kind entity)
  in
  match req with
  | Min_clearance { clause; entity; measured_attribute; min_feet } -> (
      match find_value facts ~entity ~attribute:measured_attribute with
      | Error failure -> absent_or_conflicting ~clause ~kind:measured_attribute ~entity failure
      | Ok (Core.Num measured) ->
          if Core.decimal_compare measured min_feet >= 0 then envelope ~clause Compliant
          else
            envelope ~clause
              (Non_compliant
                 {
                   reason =
                     Printf.sprintf "measured clearance %sft is below the required %sft"
                       (Core.string_of_decimal measured) (Core.string_of_decimal min_feet);
                 })
      | Ok other ->
          cannot_evaluate ~clause (Printf.sprintf "captured value %S is not a number" (Core.string_of_value other)))
  | Required_evidence_present { clause; entity; evidence_kind } -> (
      match find_value facts ~entity ~attribute:evidence_kind with
      | Error failure -> absent_or_conflicting ~clause ~kind:evidence_kind ~entity failure
      | Ok (Core.Bool true) -> envelope ~clause Compliant
      | Ok (Core.Bool false) ->
          envelope ~clause
            (Non_compliant { reason = Printf.sprintf "%s was captured as false for %s" evidence_kind entity })
      | Ok other ->
          cannot_evaluate ~clause
            (Printf.sprintf "%s has unrecognized value %S for %s, expected a boolean" evidence_kind
               (Core.string_of_value other) entity))

(* FR-009: a diff between two evaluations of the same requirement must
   be classified as fact-driven, rule-set-version-driven, or
   expiry-driven -- never conflated. A pure comparison over two already-
   produced calls' inputs/outputs: it needs neither persistence nor
   spec 001, since the caller already holds both evidence lists. *)
type diff_cause =
  | Rule_set_version_driven
  | Expiry_driven
  | Fact_driven

let evidence_content (ev : evidence) : (string * string * Core.value) list =
  List.map (fun (fact, _) -> (Core.fact_entity fact, Core.fact_attribute fact, Core.fact_value fact)) ev
  |> List.sort compare

let classify_diff ~(first : verdict * evidence) ~(second : verdict * evidence) : diff_cause =
  let v1, ev1 = first and v2, ev2 = second in
  if v1.rule_set_version <> v2.rule_set_version then Rule_set_version_driven
  else if evidence_content ev1 = evidence_content ev2 then
    let any_expired_between =
      List.exists
        (fun (fact, _) ->
          match Core.is_current fact v1.evaluated_at, Core.is_current fact v2.evaluated_at with
          | Ok _, Error (Core.Stale_since _) -> true
          | _ -> false)
        ev1
    in
    if any_expired_between then Expiry_driven else Fact_driven
  else Fact_driven

let describe (v : verdict) : string =
  match v.outcome with
  | Compliant -> Printf.sprintf "COMPLIANT (%s, rule-set %s)" v.clause v.rule_set_version
  | Non_compliant { reason } ->
      Printf.sprintf "NON-COMPLIANT (%s, rule-set %s): %s" v.clause v.rule_set_version reason
  | Cannot_evaluate { reason } ->
      Printf.sprintf "CANNOT EVALUATE (%s, rule-set %s): %s" v.clause v.rule_set_version reason
