(* Minimal Decide stage (ADR-0017). [find_value]/[lookup_failure] are
   intentionally not exposed: they're [evaluate]'s internal evidence
   lookup, not a public utility; keeping them out of this signature is
   what stops a future caller from reimplementing the same lookup
   elsewhere instead of going through [evaluate]. *)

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

val requirement_kind : requirement -> string

type outcome =
  | Compliant
  | Non_compliant of { reason : string }
  | Cannot_evaluate of { reason : string }

type verdict = {
  clause : string;
  rule_set_version : string;
  evaluated_at : float;
  outcome : outcome;
}

(* Each witness binds a grounded fact to the time it was verified
   current at ([Core.is_current] is its only constructor). [evaluate]
   rejects, as Cannot_evaluate, any witness whose check-time is not its
   own [evaluated_at]: a currency check minted for one time cannot be
   replayed at another. *)
type evidence = Core.current_fact list

val evaluate :
  rule_set_version:string ->
  evaluated_at:float ->
  requirement ->
  evidence ->
  verdict

val describe : verdict -> string

(* Classify what changed between two evaluations of the same
   requirement. Fact_driven names the changed facts: a flipped
   verdict is traceable to the specific fact that flipped it. *)
type fact_change = {
  entity : string;
  attribute : string;
  old_value : Core.value option;
  new_value : Core.value option;
}

type diff_cause =
  | No_diff
  | Rule_set_version_driven
  | Expiry_driven
  | Fact_driven of fact_change list
  | Unexplained

val classify_diff :
  first:verdict * evidence -> second:verdict * evidence -> diff_cause
