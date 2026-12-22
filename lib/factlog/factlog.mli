(* EAVT fact store (spec 001-fact-grounding-log). [t] is abstract: the
   only way a fact enters the store is a successful [assert_fact]/
   [assert_facts] call, the same interface-boundary discipline
   core.mli/decide.mli already established: no raw constructor escapes
   this module, so "every stored fact passed validation" is a compiler
   fact about callers of this module, not a convention. *)

type value_kind = Str_kind | Num_kind | Bool_kind | Enum_kind

type attribute_schema_entry = {
  attribute : string;
  value_kind : value_kind;
  allowed_values : string list option;
      (* required (Some) iff value_kind = Enum_kind *)
  unit_ : string option;
  max_provenance_class : Core.provenance_class option;
}

(* Declarative config this store is opened with, loaded by the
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
   if it already exists, appended to on every successful commit. Replay
   tolerates exactly one kind of damage: a corrupt FINAL line (a torn
   tail from an interrupted append, never acknowledged to its caller)
   is truncated away with a stderr report; a corrupt line anywhere
   before the end is acked data gone bad and fails the open.
   Idempotency entries whose transaction is older than the window at
   open time are not rebuilt (their facts still replay), so the table
   stays bounded by one window of keyed traffic after any downtime.
   The two optional arguments override the window/cap constants below;
   they exist so tests can exercise expiry and the cap without a week
   of uptime or a million commits. Production callers omit them (the
   error messages name the default constants). *)
val open_ :
  ?idempotency_window_seconds:float ->
  ?max_idempotency_entries:int ->
  log_path:string ->
  config ->
  t

(* Releases the log channel and file lock so the same log can be
   reopened in-process (tests, graceful restart). Durability never
   depends on close: every commit fsyncs. *)
val close : t -> unit

(* Substring-scan DoS caps (a measured 1MB source_text x 500KB quote
   request pinned the serial server for ~9s): enforced at validation so
   every caller gets them. Oversized inputs are typed rejections:
   [`Source_text_too_long] at call level, [Quote_too_long] per fact. *)
val max_source_text_bytes : int
val max_quote_bytes : int

(* The idempotency promise is WINDOWED: a key protects its exact payload
   for [idempotency_window_days] after the original commit (retries
   within the window replay the original ack byte-identically, or reject
   on payload mismatch); past the window the key is evicted and a retry
   is a NEW request that commits again. Keys age by their transaction's
   commit timestamp, which is persisted on every keyed log line, so the
   window survives restarts. [max_idempotency_entries] is a memory
   backstop, not the working limit: a NEW key is refused with
   [`Idempotency_table_full] only when the table is at the cap AND every
   held key is still within the window (a real overload, never a
   lifetime ceiling; within-window keys are never evicted, because that
   would silently break their replay promise). Eviction is amortized:
   an O(table) sweep runs when a new key finds the table at the cap,
   and every [idempotency_sweep_every_n_commits] commits; never per
   commit. Key length stays capped (keys persist in every keyed log
   line). *)
val max_idempotency_key_bytes : int
val idempotency_window_days : int
val idempotency_window_seconds : float
val max_idempotency_entries : int
val idempotency_sweep_every_n_commits : int

(* How many idempotency keys are currently held: operational
   observability for the windowed table, and the handle the eviction
   tests assert on. *)
val idempotency_entries : t -> int

(* Response caps applied when the caller omits max_attributes (get_current/
   get_as_of) or max_entries (get_history): an omitted cap means these
   defaults, never "unbounded"; truncation is reported as usual. *)
val default_max_attributes : int
val default_max_entries : int

type length_violation = { limit_bytes : int; length_bytes : int }

(* Allocation-free needle-in-haystack scan used by the grounding gate.
   Exposed so the property tests can pin it against a reference
   implementation; not otherwise part of the fact-store contract. *)
val contains_substring : needle:string -> string -> bool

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
     diverge in shape: mcp-tools.md's assert_facts already shares one
     source_text across facts[], and assert_fact's own source_span is
     just the N=1 case of that same shape). *)
}

type assert_error =
  | Missing_entity
  | Missing_attribute
  (* Str "" is never a valid fact value, whatever the attribute kind:
     stored, it is the one row shape Core.ground rejects, so the
     read bridge could only stop-work on it. Rejected uniformly before
     kind checks. *)
  | Empty_string_value
  | Unknown_attribute of { allowed_attributes : string list }
  | Value_kind_mismatch of { expected_value_kind : value_kind }
  (* Enum MEMBERSHIP failure is distinct from a kind mismatch: the value
     was a string (the right kind for an enum), it just isn't in the
     attribute's closed set, so the repair is "pick from
     allowed_values", not "change the value's shape". [given] is the
     rejected string, echoed so the error body is self-contained. *)
  | Enum_value_not_allowed of { given : string; allowed_values : string list }
  | Missing_source_span of {
      declared : Core.provenance_class;
      effective : Core.provenance_class;
    }
  | Quote_not_in_source of {
      declared : Core.provenance_class;
      effective : Core.provenance_class;
    }
  (* For Num-kinded values the quote must contain a STANDALONE numeric
     token decimal-equal to the value (not flanked by digits, letters,
     or a decimal point), so "3.5 ft"/"3.50 ft" support 3.5 but
     "13.57"/"a3.5b" do not. Bool/Enum values use plain substring. *)
  | Value_not_supported_by_quote of {
      declared : Core.provenance_class;
      effective : Core.provenance_class;
    }
  | Quote_too_long of length_violation
  (* Fired only when BOTH ends of the validity window were given and the
     window is empty/inverted. [asof] alone is deliberately NOT bounded
     by "now": backdating (or forward-dating) a fact's effective time is
     legitimate; the transaction timestamp stays server-assigned. *)
  | Valid_until_not_after_asof of { asof : float; valid_until : float }
  (* One row per (entity, attribute) per transaction: a batch that
     names the same key twice is rejected whole; distinct values would
     commit a conflict the read bridge can only stop-work on, identical
     values would record two rows for one assertion. Key-based, so no
     value comparison is involved; the error lands on the later entry
     and [other_index] names the earlier one. *)
  | Duplicate_in_batch of { other_index : int }

type asserted_fact = {
  af_entity : string;
  af_attribute : string;
  af_effective_provenance_class : Core.provenance_class;
}

type assert_ok = {
  transaction_id : int;
  timestamp : float;
  facts : asserted_fact list;
}

(* Idempotency semantics (both assert functions): the key is scoped to
   (caller_identity, idempotency_key) and covers one exact raw payload
   (the inputs as sent, plus source_text) for [idempotency_window_days]
   after the original commit. Within the window a byte-identical retry
   (including after a restart: the key and a payload digest are persisted
   in the log line) replays the original [assert_ok], and the same key
   with a different payload is [`Idempotency_key_reuse], never a cached
   ack for facts that were not committed. PAST the window the key is
   evicted and a retry is a NEW request: it commits again. A different
   caller using the same key string is simply a different key.
   [`Commit_io_failure]: the log write/fsync failed; nothing was
   committed, in-memory state is unchanged, and the message carries the
   underlying I/O error. *)

(* A single-fact convenience over [assert_facts], not a separate code
   path, so the two tools can never silently diverge in behavior. *)
val assert_fact :
  t ->
  caller_identity:string ->
  idempotency_key:string option ->
  source_text:string option ->
  assert_input ->
  ( assert_ok,
    [ `Missing_caller_identity
    | `Source_text_too_long of length_violation
    | `Idempotency_key_too_long of length_violation
    | `Idempotency_table_full
    | `Idempotency_key_reuse
    | `Commit_io_failure of string
    | `Fact of assert_error ] )
  result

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
  ( assert_ok,
    [ `Missing_caller_identity
    | `Empty_batch
    | `Source_text_too_long of length_violation
    | `Idempotency_key_too_long of length_violation
    | `Idempotency_table_full
    | `Idempotency_key_reuse
    | `Commit_io_failure of string
    | `Facts of (int * assert_error) list ] )
  result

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

(* [facts_found] is bounded by the view's transaction horizon: it says
   whether the entity had ANY fact at or before the queried point, never
   whether it exists in the store now (a time-travel view must not leak
   the future). [max_attributes] omitted means [default_max_attributes],
   not unbounded. *)
val get_current :
  t ->
  entity:string ->
  attributes:string list option ->
  max_attributes:int option ->
  now:float ->
  current_state

type as_of_error =
  [ `Both_or_neither_time_and_transaction
  | `Transaction_out_of_range
  | `Time_in_future ]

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

(* [max_entries] omitted means [default_max_entries], not unbounded. *)
val get_history :
  t ->
  entity:string ->
  attribute:string option ->
  max_entries:int option ->
  history_entry list * bool (* truncated *)

type provenance_fact = {
  p_value : Core.value;
  p_transaction_id : int;
  p_provenance_class : Core.provenance_class;
}

(* The query-view record get_provenance returns (sibling of [fact_view];
   named _view so it cannot be confused with Core.provenance, the
   per-fact provenance term). [quote]/[source_text] are the persisted
   source span that justified an llm_extracted value (the reviewer's
   evidence); [None] on facts recorded before span persistence, or when
   the caller sent none. *)
type provenance_view = {
  caller_identity : string;
  timestamp : float;
  transaction_id : int;
  provenance_class : Core.provenance_class;
  asof : float;
  valid_until : float option;
  quote : string option;
  source_text : string option;
  supersedes : provenance_fact option;
  superseded_by : provenance_fact option;
}

val get_provenance :
  t ->
  entity:string ->
  attribute:string ->
  transaction_id:int option ->
  provenance_view option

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
  t ->
  attribute:string option ->
  caller_identity:string ->
  schema_view_entry list * string * Core.provenance_class option
(* (entries, schema_version, caller_channel_max_provenance_class) *)

(* Read-side grounding bridge: the stored row (with its
   EFFECTIVE provenance class, the committing caller, and the commit
   timestamp) is re-presented through Core.ground/Core.is_current, so
   the evidence Decide sees is typed, currency-checked at [at], and
   carries the provenance the STORE recorded, never what a read-time
   caller declares. *)

type gap =
  | Gap_absent  (** no committed fact for (entity, attribute) *)
  | Gap_stale of { valid_until : float }
      (** latest fact's validity window closed before [at] *)
  | Gap_not_yet_effective of { asof : float }
      (** latest fact is forward-dated: its asof is after [at], so it is not yet
          evidence, stop-work *)
  | Gap_conflicting of { transaction_id : int; values : Core.value list }
      (** the winning transaction committed 2+ distinct values for this key.
          Defensive (assert_facts rejects same-key batches): reachable only from
          logs written before that rule. *)
  | Gap_ungroundable of { reason : string }
      (** stored row Core.ground rejects (only an empty Str value); treated as
          "stuck pending review": stop-work. Defensive (assert rejects Str ""):
          reachable only from logs written before that rule. Unparseable stored
          values are unrepresentable here: replay refuses the whole log on one,
          and live commits store an already-typed value. *)

type cited_fact = {
  cf_fact : Core.current_fact;  (** checked_at = [at], by construction *)
  cf_transaction_id : int;  (** audit citation for the verdict *)
}

(* Highest committed transaction id; 0 on an empty store. The head
   [evidence_for] reads from when no pin is given; exposed so the
   evaluate surface can validate a pin and report the tx actually used. *)
val latest_transaction_id : t -> int

val evidence_for :
  ?as_of_transaction:int ->
  t ->
  entity:string ->
  attribute:string ->
  at:float ->
  (cited_fact list, gap) result
(** [Ok] is non-empty (exactly one element today); absent is [Gap_absent], never
    [Ok []].

    [?as_of_transaction] pins the lookup to the store state as of that committed
    transaction (the same max_tx bound get_as_of uses): supersession-aware, so a
    pin mid-chain returns the value current AT that transaction with its
    provenance. Default is head. Callers validate the pin against
    [latest_transaction_id] (an over-head pin here just behaves like head),
    mirroring get_as_of's [`Transaction_out_of_range]. Independent of [at]: the
    pin decides WHICH facts exist, [at] decides WHEN currency is judged. *)
