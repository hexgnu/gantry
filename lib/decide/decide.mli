(* Minimal Decide stage (ADR-0017). [find_value]/[lookup_failure] are
   intentionally not exposed -- they're [evaluate]'s internal evidence
   lookup, not a public utility; keeping them out of this signature is
   what stops a future caller from reimplementing the same lookup
   elsewhere instead of going through [evaluate]. *)

type requirement =
  | Min_clearance of { clause : string; entity : string; measured_attribute : string; min_feet : Core.decimal }
  | Required_evidence_present of { clause : string; entity : string; evidence_kind : string }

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

type evidence = (Core.grounded Core.term * Core.proof_of_currency) list

val evaluate : rule_set_version:string -> evaluated_at:float -> requirement -> evidence -> verdict

val describe : verdict -> string

(* FR-009: classify what changed between two evaluations of the same
   requirement. *)
type diff_cause =
  | Rule_set_version_driven
  | Expiry_driven
  | Fact_driven

val classify_diff : first:(verdict * evidence) -> second:(verdict * evidence) -> diff_cause
