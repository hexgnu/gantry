(* Minimal Decide stage (ADR-0017): requirement + grounded evidence ->
   verdict + cited reason. Generic clearance/evidence-presence example,
   structurally representative of a facility-inspection standard
   (numeric clearance bound + required-evidence check), NOT any
   specific partner's confidential document content.

   [evaluate] only accepts [Core.current_fact] values, not
   [Core.grounded Core.term] alone. [Core.current_fact] is abstract
   (core.mli), minted only by a successful [Core.is_current] call, and
   binds the fact to the timestamp it was checked at: a caller cannot
   pass an ungrounded or not-yet-currency-checked fact (compile error),
   cannot pair one fact's currency check with a different fact (there
   is no pair value to forge), and cannot reuse a check minted
   for one time at another: [evaluate] rejects, as Cannot_evaluate,
   any witness whose check-time is not this evaluation's [evaluated_at]
   (ADR-0018: a stale term that reaches Decide without a fresh check
   fails, it is never silently used). The
   requirement match is exhaustive (-warn-error +8, same discipline as
   bin/spike/rule_check.ml): adding a new requirement kind without updating
   evaluate fails to compile. [requirement_kind] (below) is the
   exhaustive-checked source of truth for the kind-string on the ENCODE
   direction (Solve.scope_of reads it instead of re-typing the literal);
   the decode direction (Wire.requirement_of_json's string -> variant
   dispatch) has no way to be compiler-checked for exhaustiveness
   without codegen. That's a real, named limit, not assumed solved. *)

type requirement =
  | Min_clearance of {
      clause : string;
      entity : string;
      measured_attribute : string;
      min_feet : Core.decimal;
    }
  | Required_evidence_present of {
      clause : string;
      entity : string;
      evidence_kind : string;
    }
  | Range_clearance of {
      clause : string;
      entity : string;
      measured_attribute : string;
      min_feet : Core.decimal;
      max_feet : Core.decimal;
    }

let requirement_kind = function
  | Min_clearance _ -> "min_clearance"
  | Required_evidence_present _ -> "required_evidence_present"
  | Range_clearance _ -> "range_clearance"

(* One outcome per requirement, wrapped in one envelope, not three
   verdict constructors each repeating clause/rule_set_version/
   evaluated_at verbatim. *)
type outcome =
  | Compliant
  | Non_compliant of { reason : string }
  | Cannot_evaluate of { reason : string }
(* Required grounded fact is simply absent, conflicting, or the
         wrong shape: not a violation, a gap in what's known. Distinct
         from Non_compliant: an unproven requirement isn't the same
         claim as a proven violation. *)

type verdict = {
  clause : string;
  rule_set_version : string;
  evaluated_at : float;
  outcome : outcome;
}

type evidence = Core.current_fact list
type lookup_failure = Absent | Conflicting of Core.value list

(* Entity- AND attribute-scoped: matching on attribute alone lets
   evidence asserted about an unrelated entity silently satisfy a
   requirement it has nothing to do with. Two or more
   distinct values for the same (entity, attribute) is ambiguous input,
   not "first one wins": the fact log's own supersession semantics
   are what should have already resolved this to one current
   value before it ever reaches Decide; if it hasn't, Decide refuses to
   guess which one is current rather than picking arbitrarily. *)
let find_value (facts : evidence) ~(entity : string) ~(attribute : string) :
    (Core.value, lookup_failure) result =
  let matches =
    List.filter_map
      (fun cf ->
        let fact = Core.current_fact_term cf in
        if
          Core.fact_entity fact = entity && Core.fact_attribute fact = attribute
        then Some (Core.fact_value fact)
        else None)
      facts
  in
  match matches with
  | [] -> Error Absent
  | [ v ] -> Ok v
  | vs -> Error (Conflicting vs)

let clause_of = function
  | Min_clearance { clause; _ }
  | Required_evidence_present { clause; _ }
  | Range_clearance { clause; _ } ->
      clause

let evaluate ~(rule_set_version : string) ~(evaluated_at : float)
    (req : requirement) (facts : evidence) : verdict =
  let envelope ~clause outcome =
    { clause; rule_set_version; evaluated_at; outcome }
  in
  let cannot_evaluate ~clause reason =
    envelope ~clause (Cannot_evaluate { reason })
  in
  let absent_or_conflicting ~clause ~kind ~entity = function
    | Absent ->
        cannot_evaluate ~clause
          (Printf.sprintf "no %s fact was captured for %s" kind entity)
    | Conflicting _ ->
        cannot_evaluate ~clause
          (Printf.sprintf "conflicting %s facts were captured for %s" kind
             entity)
  in
  (* The time gate: a [Core.current_fact] proves validity at its own
     [checked_at] and nothing else. Exact float equality is the
     contract: both numbers must be the caller's single evaluation
     timestamp, not two reads of a clock, so any mismatch is a caller
     bug and the whole evaluation fails closed rather than trusting a
     check made for a different time. *)
  let mistimed =
    List.filter
      (fun cf -> Core.current_fact_checked_at cf <> evaluated_at)
      facts
  in
  match mistimed with
  | _ :: _ ->
      let describe cf =
        let fact = Core.current_fact_term cf in
        Printf.sprintf
          "%s.%s was currency-checked at %f, not at this evaluation's %f"
          (Core.fact_entity fact) (Core.fact_attribute fact)
          (Core.current_fact_checked_at cf)
          evaluated_at
      in
      cannot_evaluate ~clause:(clause_of req)
        (Printf.sprintf "%s; re-run Core.is_current at the evaluation time"
           (String.concat "; " (List.map describe mistimed)))
  | [] -> (
      match req with
      | Min_clearance { clause; entity; measured_attribute; min_feet } -> (
          match find_value facts ~entity ~attribute:measured_attribute with
          | Error failure ->
              absent_or_conflicting ~clause ~kind:measured_attribute ~entity
                failure
          | Ok (Core.Num measured) ->
              if Core.decimal_compare measured min_feet >= 0 then
                envelope ~clause Compliant
              else
                envelope ~clause
                  (Non_compliant
                     {
                       reason =
                         Printf.sprintf
                           "measured clearance %sft is below the required %sft"
                           (Core.string_of_decimal measured)
                           (Core.string_of_decimal min_feet);
                     })
          | Ok other ->
              cannot_evaluate ~clause
                (Printf.sprintf "captured value %S is not a number"
                   (Core.string_of_value other)))
      | Range_clearance
          { clause; entity; measured_attribute; min_feet; max_feet } -> (
          match find_value facts ~entity ~attribute:measured_attribute with
          | Error failure ->
              absent_or_conflicting ~clause ~kind:measured_attribute ~entity
                failure
          | Ok (Core.Num measured) ->
              if
                Core.decimal_compare measured min_feet >= 0
                && Core.decimal_compare measured max_feet <= 0
              then envelope ~clause Compliant
              else
                envelope ~clause
                  (Non_compliant
                     {
                       reason =
                         Printf.sprintf
                           "measured clearance %sft is outside the required \
                            %sft-%sft range"
                           (Core.string_of_decimal measured)
                           (Core.string_of_decimal min_feet)
                           (Core.string_of_decimal max_feet);
                     })
          | Ok other ->
              cannot_evaluate ~clause
                (Printf.sprintf "captured value %S is not a number"
                   (Core.string_of_value other)))
      | Required_evidence_present { clause; entity; evidence_kind } -> (
          match find_value facts ~entity ~attribute:evidence_kind with
          | Error failure ->
              absent_or_conflicting ~clause ~kind:evidence_kind ~entity failure
          | Ok (Core.Bool true) -> envelope ~clause Compliant
          | Ok (Core.Bool false) ->
              envelope ~clause
                (Non_compliant
                   {
                     reason =
                       Printf.sprintf "%s was captured as false for %s"
                         evidence_kind entity;
                   })
          | Ok other ->
              cannot_evaluate ~clause
                (Printf.sprintf
                   "%s has unrecognized value %S for %s, expected a boolean"
                   evidence_kind
                   (Core.string_of_value other)
                   entity)))

(* A diff between two evaluations of the same requirement must
   be classified as fact-driven, rule-set-version-driven, or
   expiry-driven, never conflated. A pure comparison over two already-
   produced calls' inputs/outputs: it needs neither persistence nor
   the fact log, since the caller already holds both evidence lists.

   The ordering guards against misclassification by fallthrough:
   identical outcomes are No_diff before any cause is
   guessed at; any *_driven answer requires verdict inequality;
   Fact_driven is only returned when a decimal-aware comparison (never
   polymorphic (=), under which "6.0" vs "6.00", the same number at a
   different scale, reads as a fact change) finds a
   concrete change, and it NAMES the changed facts (a flipped verdict
   is traceable to the specific fact that flipped it) instead of being
   a bare tag. *)
type fact_change = {
  entity : string;
  attribute : string;
  old_value : Core.value option;
      (* [None] = absent in that run, or ambiguous (conflicting
         duplicates); either way there is no single value to cite. *)
  new_value : Core.value option;
}

type diff_cause =
  | No_diff
  | Rule_set_version_driven
  | Expiry_driven
  | Fact_driven of fact_change list
  | Unexplained
(* Verdicts differ but neither rule-set version, fact content, nor
         expiry explains it. Reachable only on inconsistent input (e.g.
         evidence whose check-time mismatched one run's evaluated_at, so
         that run was rejected wholesale). Named rather than guessed
         at: a fallthrough here would misreport Fact_driven. *)

(* Decimal-aware value ordering: Num compares by Core.decimal_compare,
   never polymorphic compare, so 6.0 and 6.00 are the same value. *)
let value_compare (a : Core.value) (b : Core.value) : int =
  match (a, b) with
  | Core.Num x, Core.Num y -> Core.decimal_compare x y
  | _ -> compare a b

let value_equal a b = value_compare a b = 0

let fact_key cf =
  let fact = Core.current_fact_term cf in
  (Core.fact_entity fact, Core.fact_attribute fact)

(* Values asserted for one (entity, attribute) key, in decimal-aware
   sorted order so two runs' lists compare positionally. *)
let values_for_key (ev : evidence) (key : string * string) : Core.value list =
  List.filter_map
    (fun cf ->
      if fact_key cf = key then
        Some (Core.fact_value (Core.current_fact_term cf))
      else None)
    ev
  |> List.sort value_compare

let fact_changes (ev1 : evidence) (ev2 : evidence) : fact_change list =
  let keys =
    List.sort_uniq compare (List.map fact_key ev1 @ List.map fact_key ev2)
  in
  List.filter_map
    (fun ((entity, attribute) as key) ->
      let old_values = values_for_key ev1 key
      and new_values = values_for_key ev2 key in
      let unchanged =
        List.length old_values = List.length new_values
        && List.for_all2 value_equal old_values new_values
      in
      if unchanged then None
      else
        let citable = function [ v ] -> Some v | _ -> None in
        Some
          {
            entity;
            attribute;
            old_value = citable old_values;
            new_value = citable new_values;
          })
    keys

let classify_diff ~(first : verdict * evidence) ~(second : verdict * evidence) :
    diff_cause =
  let v1, ev1 = first and v2, ev2 = second in
  let current_then_stale fact =
    match
      ( Core.is_current fact v1.evaluated_at,
        Core.is_current fact v2.evaluated_at )
    with
    | Ok _, Error (Core.Stale_since _) -> true
    | _ -> false
  in
  (* A removal is expiry, not a fact change, when every first-run fact
     under that key was current at the first evaluation and stale by the
     second: "we no longer know that's true", not "it changed". *)
  let expiry_explains (c : fact_change) =
    let old_facts =
      List.filter (fun cf -> fact_key cf = (c.entity, c.attribute)) ev1
    in
    values_for_key ev2 (c.entity, c.attribute) = []
    && old_facts <> []
    && List.for_all
         (fun cf -> current_then_stale (Core.current_fact_term cf))
         old_facts
  in
  if v1.outcome = v2.outcome then No_diff
  else if v1.rule_set_version <> v2.rule_set_version then
    Rule_set_version_driven
  else
    match fact_changes ev1 ev2 with
    | [] ->
        (* Same facts, same rules, different outcome: the reused-list
           case, where the caller passed first-run witnesses to the
           second evaluation. If something expired between the two
           times that is the expiry story; otherwise it is unexplained. *)
        if
          List.exists
            (fun cf -> current_then_stale (Core.current_fact_term cf))
            ev1
        then Expiry_driven
        else Unexplained
    | changes ->
        if List.for_all expiry_explains changes then Expiry_driven
        else Fact_driven changes

let describe (v : verdict) : string =
  match v.outcome with
  | Compliant ->
      Printf.sprintf "COMPLIANT (%s, rule-set %s)" v.clause v.rule_set_version
  | Non_compliant { reason } ->
      Printf.sprintf "NON-COMPLIANT (%s, rule-set %s): %s" v.clause
        v.rule_set_version reason
  | Cannot_evaluate { reason } ->
      Printf.sprintf "CANNOT EVALUATE (%s, rule-set %s): %s" v.clause
        v.rule_set_version reason
