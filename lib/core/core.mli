(* Grounding gate per ADR-0011/0018/0019. [term]'s constructors and
   [current_fact]'s representation are hidden here on purpose: without
   this file, [Fact] was exposed to every caller, so "the only way to
   get a grounded term is [ground]" was a comment, not a compiler fact.
   With this signature, [ground] is the only way to produce a
   [grounded term] and [is_current] is the only way to produce a
   [current_fact] -- a caller outside this module cannot fabricate
   either. [current_fact] binds the fact AND the timestamp it was
   verified current at: the predecessor type ([proof_of_currency]) was
   a bare witness carrying neither, so one minted from any always-valid
   fact could be paired with ANY fact at ANY time (ADR-0018 violation,
   finding #24). *)

type ungrounded
type grounded

type provenance_class =
  | Measured
  | Attested
  | Derived
  | Llm_extracted

type provenance = {
  asserted_by : string;
  asserted_at : float;
  provenance_class : provenance_class;
}

type validity = {
  asof : float;
  valid_until : float option;
}

(* Exact decimal (value = mantissa * 10^(-scale)) per ADR-0022 -- never a
   float in replay-sensitive arithmetic. *)
type decimal

val decimal_of_string : string -> decimal option
val decimal_compare : decimal -> decimal -> int
val string_of_decimal : decimal -> string

type value =
  | Str of string
  | Num of decimal
  | Bool of bool

val string_of_value : value -> string

val provenance_class_to_string : provenance_class -> string
val provenance_class_of_string : string -> provenance_class option

type _ term

(* [value] is optional: [None] means the caller/decoder had no honest
   value to supply, and [ground] rejects it uniformly for every kind,
   not just an empty string. *)
val raw : entity:string -> attribute:string -> value:value option -> ungrounded term

type grounding_failure = Missing_field of string

(* Why a fact is not current at a given time: expired ([Stale_since
   valid_until]) or forward-dated ([Not_yet_effective_until asof], #64a).
   Distinct because their repairs differ -- re-measure vs wait. *)
type not_current =
  | Stale_since of float
  | Not_yet_effective_until of float

(* A grounded fact together with the one timestamp it was verified
   current at. Abstract: [is_current] is the only constructor, so a
   caller can neither attach an unverified fact nor claim a check-time
   it never passed through [is_current]. *)
type current_fact

val ground :
  ungrounded term -> provenance -> validity -> (grounded term, grounding_failure) result

(* Inclusive on both ends: asof = at is effective, valid_until = at is
   still current. *)
val is_current : grounded term -> float -> (current_fact, not_current) result

val current_fact_term : current_fact -> grounded term
val current_fact_checked_at : current_fact -> float

val describe_grounded : grounded term -> string

val fact_entity : grounded term -> string
val fact_attribute : grounded term -> string
val fact_value : grounded term -> value

(* Read-only: lets a boundary (e.g. lib/reasoning_backend's ADR-0023
   envelope) carry a fact's provenance/validity annotations without the
   caller re-stating them -- re-stating is exactly the fabrication risk
   hiding [Fact] was meant to kill. *)
val fact_provenance : grounded term -> provenance
val fact_validity : grounded term -> validity
