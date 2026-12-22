(* Grounding gate per ADR-0011/0018/0019. [term]'s constructors and
   [proof_of_currency]'s representation are hidden here on purpose:
   without this file, [Fact] and [proof_of_currency]'s field were
   exposed to every caller, so "the only way to get a grounded term is
   [ground]" was a comment, not a compiler fact. With this signature,
   [ground] is the only way to produce a [grounded term] and [is_current]
   is the only way to produce a [proof_of_currency] -- a caller outside
   this module cannot fabricate either. *)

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
type stale = Stale_since of float
type proof_of_currency

val ground :
  ungrounded term -> provenance -> validity -> (grounded term, grounding_failure) result

val is_current : grounded term -> float -> (proof_of_currency, stale) result

val describe_grounded : grounded term -> string

val fact_entity : grounded term -> string
val fact_attribute : grounded term -> string
val fact_value : grounded term -> value
