(* EAVT fact store (spec 001-fact-grounding-log). [t] is abstract and a
   [fact] is obtainable only through a successful [assert_fact]/
   [assert_facts] call -- same interface-boundary discipline
   core.mli/decide.mli already established: no raw constructor escapes
   this module, so "every stored fact passed validation" is a compiler
   fact about callers of this module, not a convention. *)

type value_kind = Str_kind | Num_kind | Bool_kind | Enum_kind

type attribute_schema_entry = {
  attribute : string;
  value_kind : value_kind;
  allowed_values : string list option; (* required (Some) iff value_kind = Enum_kind *)
  unit_ : string option;
  max_provenance_class : Core.provenance_class option;
}

(* Declarative config this store is opened with -- loaded by the
   caller (bin/mcp) from versioned files at startup, per data-model.md;
   this library doesn't know or care where the bytes came from. *)
type config = {
  schema_version : string;
  attributes : attribute_schema_entry list;
  caller_channels : (string * Core.provenance_class) list;
  (* caller_identity -> max_provenance_class *)
}

type t

(* [log_path] is the append-only durability file: replayed on [open_]
   if it already exists, appended to on every successful commit. *)
val open_ : log_path:string -> config -> t

type assert_input = {
  entity : string;
  attribute : string;
  value : Core.value;
  declared_provenance_class : Core.provenance_class;
  asof : float option;
  valid_until : float option;
  quote : string option;
  (* [quote] is per-fact; [source_text] is shared across the whole call
     (assert_fact passes a single-element batch, so the two tools never
     diverge in shape -- mcp-tools.md's assert_facts already shares one
     source_text across facts[], and assert_fact's own source_span is
     just the N=1 case of that same shape). *)
}

type assert_error =
  | Missing_entity
  | Missing_attribute
  | Unknown_attribute of { allowed_attributes : string list }
  | Value_kind_mismatch of { expected_value_kind : value_kind }
  | Missing_source_span of { declared : Core.provenance_class; effective : Core.provenance_class }
  | Quote_not_in_source of { declared : Core.provenance_class; effective : Core.provenance_class }
  | Value_not_supported_by_quote of { declared : Core.provenance_class; effective : Core.provenance_class }

type asserted_fact = { af_entity : string; af_attribute : string; af_effective_provenance_class : Core.provenance_class }

type assert_ok = { transaction_id : int; timestamp : float; facts : asserted_fact list }

(* A single-fact convenience over [assert_facts] -- not a separate code
   path, so the two tools can never silently diverge in behavior. *)
val assert_fact :
  t ->
  caller_identity:string ->
  idempotency_key:string option ->
  source_text:string option ->
  assert_input ->
  (assert_ok, [ `Missing_caller_identity | `Fact of assert_error ]) result

(* Atomic: either every input grounds and validates, and one
   Transaction is committed covering all of them, or none are
   committed and every failing entry is reported (data-model.md
   Transaction; mcp-tools.md's assert_facts Errors). *)
val assert_facts :
  t ->
  caller_identity:string ->
  idempotency_key:string option ->
  source_text:string option ->
  assert_input list ->
  (assert_ok, [ `Missing_caller_identity | `Empty_batch | `Facts of (int * assert_error) list ]) result

type fact_view = {
  value : Core.value;
  transaction_id : int;
  timestamp : float;
  provenance_class : Core.provenance_class;
  asof : float;
  valid_until : float option;
  stale : bool;
}

type current_state = {
  entity : string;
  attributes : (string * fact_view) list;
  as_of_transaction : int;
  truncated : bool;
  facts_found : bool;
}

val get_current :
  t -> entity:string -> attributes:string list option -> max_attributes:int option -> now:float -> current_state

type as_of_error = [ `Both_or_neither_time_and_transaction | `Out_of_range ]

val get_as_of :
  t ->
  entity:string ->
  transaction_id:int option ->
  as_of_time:float option ->
  now:float ->
  (current_state, as_of_error) result

type history_entry = {
  h_attribute : string;
  h_value : Core.value;
  h_transaction_id : int;
  h_timestamp : float;
  h_caller_identity : string;
  h_provenance_class : Core.provenance_class;
  h_asof : float;
  h_valid_until : float option;
}

val get_history :
  t -> entity:string -> attribute:string option -> max_entries:int option -> history_entry list * bool (* truncated *)

type provenance_fact = { p_value : Core.value; p_transaction_id : int }

type provenance = {
  caller_identity : string;
  timestamp : float;
  transaction_id : int;
  provenance_class : Core.provenance_class;
  asof : float;
  valid_until : float option;
  supersedes : provenance_fact option;
  superseded_by : provenance_fact option;
}

val get_provenance : t -> entity:string -> attribute:string -> transaction_id:int option -> provenance option

val find_entities :
  t ->
  entity_prefix:string option ->
  attribute:string option ->
  attribute_value:Core.value option ->
  max_results:int ->
  string list * bool (* truncated *)

type schema_view_entry = {
  sv_attribute : string;
  sv_value_kind : value_kind;
  sv_allowed_values : string list option;
  sv_unit : string option;
  sv_max_provenance_class : Core.provenance_class option;
}

val describe_schema :
  t -> attribute:string option -> caller_identity:string -> schema_view_entry list * string * Core.provenance_class option
(* (entries, schema_version, caller_channel_max_provenance_class) *)
