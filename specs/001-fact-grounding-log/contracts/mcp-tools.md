# Contract: MCP Tool Surface

Focused tools rather than one overloaded `query` tool with a mode switch:
LLM agents select tools more reliably when each has a single clear purpose and
a narrow, unambiguous argument set than when one tool's behavior branches on a
"kind" parameter. Served by a TypeScript MCP shim over stdio to the agent
(research.md's re-decided MCP SDK choice), which speaks its own stdin/stdout
JSON contract to the real `bin/mcp` OCaml binary underneath it. This
document describes the tool surface the agent sees, which the shim is
responsible for presenting faithfully.

Every tool below MUST carry a natural-language `description` on the tool
itself and on every argument in its actual MCP registration: this is the
text a model conditions on when choosing a tool and filling in arguments,
not optional metadata. Descriptions are omitted from the JSON shapes below
for brevity; they are not optional in the real registration.

## Caller identity is transport configuration, not an argument

`caller_identity` selects the caller channel, and with it the channel's
`max_provenance_class` ceiling (FR-013) and the `llm_extracted`
source-span gate (FR-014). A prior revision of this contract made it an
ordinary model-supplied argument on `assert_fact`, `assert_facts`, and
`describe_schema`, which let any agent name a privileged channel
("trusted-metering-device"), inherit its ceiling, and write
measured-grade facts with no source span: a trust upgrade chosen by the
very party the ceiling exists to constrain. So no tool below takes
`caller_identity` as an argument. Instead:

- The operator sets `GANTRY_CALLER_IDENTITY` in the MCP client config's
  `env` (alongside `GANTRY_BIN_MCP_PATH`) to the session's registered
  caller-channel identity. The shim reads it once at startup and refuses
  to start if it is missing or empty: fail-closed, no default identity,
  the same doctrine as `bin/mcp` rejecting an empty `caller_identity`
  (FR-008).
- The shim injects that identity into every identity-carrying call
  (`assert_fact`, `assert_facts`, `describe_schema`) before forwarding to
  `bin/mcp`. A client that sends `caller_identity` in arguments anyway is
  overridden: the injected value always wins; a model-chosen identity is
  never forwarded.

**Threat-model note**: the wire contract to `bin/mcp` (`mcp-wire.md`)
still carries `caller_identity` per request, and `bin/mcp` trusts its
stdin unchanged. The trust boundary is the shim: `bin/mcp`'s stdin is
reachable only by whoever spawned the process, and anyone with direct
stdin access is already the operator, who could equally well edit the
transaction log or the channel registry. What this change removes is the
*model's* ability to pick its identity through the tool surface.

## `assert_fact`

Record a single new fact. For asserting more than one fact from the same
observation, prefer `assert_facts` (below) so they commit as one
transaction. Maps to FR-001, FR-002, FR-003, FR-008, FR-012, FR-013.

**Input**:
```json
{
  "entity": "string, required: caller-defined entity id, e.g. \"job_42\"",
  "attribute": "string, required: MUST be a name declared in the Attribute Schema (FR-012); see Errors",
  "value": "string | number | boolean, required: MUST match that attribute's declared value_kind. For a number-kinded attribute, send a JSON integer or a decimal STRING (e.g. \"3.5\"): a JSON float is rejected outright with error `invalid_value` (ADR-0022: binary float cannot carry an exact decimal), and a decimal string is coerced to the exact number at validation time, so the stored value is a typed number, not a string. A decimal-looking string against a string-kinded attribute stays a string: coercion is schema-driven, never guessed from the value's shape. An EMPTY string is never a valid value, for any attribute kind: it is rejected with `empty_string_value` (per-fact shape, retry_instruction: empty strings are never valid fact values) before kind checks run. Stored, it was the one row shape the read-side grounding gate could only ever stop-work on.",
  "provenance_class": "enum: measured | attested | derived | llm_extracted, required: a declaration, not a grant: the effective class recorded is min(this value, the caller channel's max_provenance_class, the attribute's max_provenance_class if set), per FR-013. A caller's declaration can only downgrade trust, never upgrade it.",
  "asof": "Unix epoch seconds (JSON number), optional: when the fact was true in the world; defaults to assertion time if omitted (ADR-0012). asof is deliberately NOT required to be ≤ now: backdating (or forward-dating) a fact's effective time is legitimate; the server-assigned transaction `timestamp` stays honest regardless, so the audit trail records when the assertion happened even when asof says when it was true. Epoch numbers are the ONE wire form for every timestamp field on this surface: an ISO-8601 string is rejected at decode time with \"timestamps are Unix epoch seconds (JSON number); got a string\", never silently dropped and defaulted (the old silent drop backdated facts to assertion time without telling the caller). Non-finite numbers (Infinity/NaN spellings) are likewise decode errors.",
  "valid_until": "Unix epoch seconds (JSON number), optional: added per ADR-0012; same wire form and same string-rejection rule as asof. When BOTH asof and valid_until are given, valid_until MUST be strictly greater than asof: an empty or inverted validity window is rejected with `valid_until_not_after_asof` (echoing both ends, in the per-fact error shape). valid_until alone is never checked against a defaulted asof: 'valid until tomorrow' must not fail on commit-time jitter.",
  "idempotency_key": "string, optional, at most 256 bytes (over-length is rejected with `idempotency_key_too_long`: the key is an opaque id, not a payload, and it persists in every keyed log line), scoped to (caller_identity, key) and covering one exact raw payload for a 7-DAY WINDOW after the original commit. Within the window, a byte-identical retry with the same key from the same caller returns the original transaction_id instead of creating a new transaction, INCLUDING after a server restart (the key, a payload digest, and the transaction's commit timestamp are persisted in the transaction's log line; keys still within the window are rebuilt on replay), and the same key with a DIFFERENT payload is rejected with `idempotency_key_reuse`, never answered with the cached ack. PAST the window the key is evicted and any retry (identical or not) is a NEW request that commits a new transaction: the window is the promise, not a cache hint, so a caller that needs replay must retry within 7 days. A different caller using the same key string is simply a different key. Absent means every call creates a new transaction, including an exact repeat (spec.md's edge case: re-confirming an unchanged value is itself audit-worthy). The server additionally holds at most 1000000 keys as a memory backstop: a NEW key is refused with `idempotency_table_full` only when the table is at that cap AND every held key is still within the 7-day window (more keyed transactions than the cap in ONE window is an overload, not a lifetime ceiling; within-window keys are never evicted, since that would silently break their replay promise). Replaying an existing key never counts against the cap.",
  "source_span": "{ quote: string, source_text: string }, required if the effective provenance_class (after FR-013's downgrade) resolves to llm_extracted, ignored otherwise (sending it on a non-llm_extracted fact is harmless, not an error), per FR-014. quote MUST be a literal substring of source_text, AND quote must itself support the value: for a NUMBER-kinded attribute the quote must contain the value as a STANDALONE number: a maximal digit run (optional leading '-', one decimal point between digits) not flanked by a digit, a letter, or a decimal point, compared as an exact decimal, so decimal-equal spellings count in both directions (quote \"3.50 ft\" supports value \"3.5\" and quote \"3.5 ft\" supports value \"3.50\") while digit-infix hits do not (quote \"13.57\" does NOT support value \"3.5\", nor do \"3.57\", \"13.5\", or the letter-glued \"a3.5b\"; a prior revision used plain substring matching here, which accepted exactly those); for boolean/enum-kinded attributes the value rendered as a string must appear as a plain substring of quote; string-kinded values are exempt. A quote that doesn't mention the asserted value at all never satisfies this field; the rejection is `value_not_supported_by_quote` (second error shape below). Size caps (DoS guard on the substring scan): source_text at most 65536 bytes, quote at most 8192 bytes; see the third error shape below."
}
```
`caller_identity` is not in this schema: the shim injects it from
`GANTRY_CALLER_IDENTITY` before forwarding (see "Caller identity is
transport configuration" above). On the wire to `bin/mcp` it remains a
required string, rejected if missing/empty (FR-008), a check the shim
always satisfies.

`provenance_class` is a closed enum in the advertised schema itself
(here and in `assert_facts`' per-fact entries), so a value outside the
four classes is rejected at the MCP protocol layer (with the allowed
set named in the rejection) and never reaches `bin/mcp`. Unlike
attribute/value validation, this is not duplicated truth in the shim:
the closed set IS this argument's published type.

**Output**:
```json
{
  "transaction_id": "integer",
  "timestamp": "Unix epoch seconds (JSON number), assigned by the server, strictly increasing across transactions: if the wall clock steps backwards (NTP, operator), the server clamps the new timestamp to just after the previous commit's rather than record time running backwards, so get_as_of's time ordering is total. A replayed log whose timestamps run backwards (written by a pre-clamp build under a stepping clock, or edited) is treated as corrupt at startup.",
  "effective_provenance_class": "enum: the recorded class after FR-013's downgrade-only rule, which may differ from the input if the caller/attribute ceiling capped it"
}
```

**Errors**: `caller_identity` missing/empty on the wire → rejected, no transaction created (FR-008; `bin/mcp`'s check, unreachable through a correctly configured shim, which always injects it). `entity`, `attribute`, or `provenance_class` missing/empty → rejected. `attribute` not declared in the Attribute Schema (FR-012), or `value`'s shape doesn't match that attribute's `value_kind` → rejected with:
```json
{
  "error": "unknown_attribute | value_kind_mismatch",
  "attribute": "the rejected attribute name",
  "allowed_attributes": ["the full closed vocabulary, or the nearest candidates by edit distance if the vocabulary is large"],
  "expected_value_kind": "present only for value_kind_mismatch",
  "retry_instruction": "a plain-language instruction telling the caller exactly how to retry, e.g. \"retry with one of allowed_attributes, or omit this fact if none apply\"; for a value_kind_mismatch against a number-kinded attribute it is \"resubmit value as a JSON integer or a decimal string (e.g. \\\"3.5\\\") that parses as an exact decimal\", and that retry actually works, because decimal strings coerce (see value above)"
}
```
A JSON float in `value` is a distinct, earlier failure: `{ "error": "invalid_value", "message": "numeric value arrived as a JSON float, ... send it as a decimal string instead" }`, rejected at decode time, before schema validation, so it carries no `attribute`/`expected_value_kind` fields.
This is the only repair signal a model gets for this failure, so the error body IS the fix, not just a diagnostic (closes the gap the corpus-callosum spike (bin/spike/llm_ground.ml) exposed with its `equipped_type`/`equipment_type` case: a plausible-sounding but wrong attribute name must come back with the real vocabulary attached, not a bare rejection).

Enum MEMBERSHIP failure is its own error, NOT a `value_kind_mismatch`: a string sent against an enum-kinded attribute is the right kind, so when the specific value is outside the closed set, `value_kind_mismatch`'s retry_instruction ("resubmit value in the expected_value_kind shape") cannot be followed: the shape was already right. The distinct shape carries the real fix:
```json
{
  "error": "enum_value_not_allowed",
  "entity": "the rejected entity id",
  "attribute": "the rejected attribute name",
  "given": "the rejected value, echoed",
  "allowed_values": ["the attribute's full closed value set"],
  "retry_instruction": "e.g. \"\\\"open\\\" is not in this enum attribute's allowed_values; resubmit with value set to one of allowed_values\""
}
```
(`value_kind_mismatch` still fires on an enum attribute when the value isn't a string at all, e.g. a boolean against an enum.)

Every other wrong-typed field is also a decode-time rejection, never a silent default: a non-string `idempotency_key`, a non-integer `max_attributes`/`max_entries`/`transaction_id`, a non-object `source_span`, a non-string entry in `get_current`'s `attributes` array, and any non-number timestamp all return `{ "error": "invalid_field", "message": "<field> must be <expected shape>" }` with nothing committed. "Optional" in the shapes above means the field may be ABSENT; it never means a malformed value is ignored.

A second error shape applies when the effective `provenance_class` is `llm_extracted` (FR-014):
```json
{
  "error": "missing_source_span | quote_not_in_source | value_not_supported_by_quote",
  "attribute": "the rejected attribute name",
  "declared_provenance_class": "enum: what the caller sent",
  "effective_provenance_class": "enum: what it was downgraded to by FR-013's ceiling rule, which is what actually triggered this requirement",
  "retry_instruction": "e.g. \"resubmit with source_span.quote set to the exact substring of source_span.source_text that supports this value\""
}
```
`declared_provenance_class`/`effective_provenance_class` matter specifically because this error can fire on a fact the caller declared as `measured` in good faith: FR-013's downgrade happened silently from the caller's point of view, so without both fields here the caller has no way to understand why a `measured` fact needed a `source_span` at all ("the error body IS the fix" applies here exactly as much as it does to the unknown-attribute error above).

A third group of call-level errors (shared verbatim with `assert_facts`; in every case nothing is committed):
```json
{
  "error": "source_text_too_long | quote_too_long | idempotency_key_too_long | idempotency_table_full | idempotency_key_reuse | commit_io_failure",
  "limit_bytes": "integer, present for the *_too_long errors (source_text cap 65536, quote cap 8192, idempotency_key cap 256; a measured 1MB source_text with a 500KB quote pinned the server for ~9s of substring scanning, so oversized inputs are rejected before the scan runs)",
  "length_bytes": "integer, present for the *_too_long errors: what the caller actually sent",
  "message": "present for idempotency_key_reuse (same caller reused a key with a different payload within the window; see idempotency_key above), idempotency_table_full (the message names both the 1000000-key backstop and the 7-day window: the table only fills when more keys than the cap were committed within one window), and commit_io_failure (the transaction-log write/fsync failed; nothing was committed and in-memory state is unchanged)",
  "retry_instruction": "truthful per error: *_too_long → resubmit within the stated limit_bytes (send only the relevant excerpt / minimal supporting span / an opaque key); idempotency_table_full → resubmit without a key, or retry later: keys older than the 7-day window are evicted automatically; idempotency_key_reuse → use a fresh key for a new payload, or resend the original payload byte-identically to replay its result; commit_io_failure → retry the same request with the same idempotency_key once the server's storage is healthy"
}
```
`quote_too_long`, `valid_until_not_after_asof`, `empty_string_value`, and `duplicate_in_batch` are per-fact errors and arrive in the per-fact shape (with `entity`/`attribute`, and inside `rejected_facts` for `assert_facts`); the others reject the call as a whole. `valid_until_not_after_asof` echoes both `asof` and `valid_until` so the caller can see which end of the window is wrong. `duplicate_in_batch` can only arise on `assert_facts` (a single-fact call has nothing to duplicate); see its Errors section.

## `assert_facts`

Record multiple facts from one observation as a single atomic transaction, e.g. a technician's report yielding several facts at once. Maps to FR-001, FR-002, FR-003, FR-008, FR-012, FR-013, FR-014; closes the gap where `data-model.md`'s own "a Transaction groups one or more facts" was previously unreachable via the tool surface (every `assert_fact` call minted its own transaction).

**Input**:
```json
{
  "idempotency_key": "string, optional: shared across the whole batch; same semantics and caps as assert_fact's (scoped to the caller, at most 256 bytes, persisted across restart, byte-identical payload or `idempotency_key_reuse`, and the same 7-day replay window: a retry past the window commits a new transaction)",
  "source_text": "string, optional: the single unstructured observation (e.g. a technician's natural-language report) this whole batch was extracted from, shared by every fact in facts[] rather than repeated per fact. Required if any fact's effective provenance_class resolves to llm_extracted (FR-014); see facts[].quote below.",
  "facts": [
    {
      "entity": "string, required",
      "attribute": "string, required",
      "value": "string | number | boolean, required: same rules as assert_fact's value, including the decimal-string form for fractional numbers (JSON floats rejected)",
      "provenance_class": "enum, required",
      "asof": "Unix epoch seconds (JSON number), optional: same wire form and string-rejection rule as assert_fact's asof",
      "valid_until": "Unix epoch seconds (JSON number), optional",
      "quote": "string, required if this fact's effective provenance_class resolves to llm_extracted, ignored otherwise: the substring of the batch's shared source_text that supports this fact's value (FR-014), under the same value-support rule as assert_fact's source_span (a number must appear as a standalone decimal-equal token, never a digit-infix hit). A prior revision of this contract had no field here at all: assert_facts was the tool explicitly recommended for extraction batches, and the extraction provenance requirement (FR-014) had nowhere to attach, so an llm_extracted batch call could never satisfy its own source-span requirement. One shared source_text plus a per-fact quote (rather than repeating the whole report per fact) also avoids multiplying a long report's token cost by the fact count for no information gain."
    }
  ]
}
```
As with `assert_fact`, `caller_identity` is injected by the shim (shared
across every fact in the call) rather than taken as an argument; on the
wire to `bin/mcp` it remains required.

**Output**: `{ "transaction_id": "integer: one transaction_id for the whole batch", "timestamp": "...", "facts": [ { "entity": ..., "attribute": ..., "effective_provenance_class": ... } ] }`

**Errors**: atomic. If any fact in the batch fails `assert_fact`'s validation (unknown attribute, value/kind mismatch, missing identity, missing/unsupported `quote` for an `llm_extracted` fact when `source_text` is present, or `source_text` itself missing while any fact resolves to `llm_extracted`), the WHOLE batch is rejected and zero facts are recorded, with a `rejected_facts` array (same per-fact error shape as `assert_fact`, including `declared_provenance_class`/`effective_provenance_class` where relevant) identifying every failing entry so the caller can fix all of them before retrying, not just the first. The call-level errors (`source_text_too_long`, `idempotency_key_too_long`, `idempotency_table_full`, `idempotency_key_reuse`, `commit_io_failure`) are shared verbatim with `assert_fact`; see its third error shape.

**One row per `(entity, attribute)` per transaction**: a batch that names the same key twice is rejected whole at validation with `duplicate_in_batch`, whether the two values are distinct or identical (comparison is key-based; "9.0" vs "9.00" is just as rejected as "9.0" vs "3.5"). Distinct values would commit a conflict the `evaluate` tool can only ever stop-work on; identical values would record two rows for one assertion, a caller bug (double extraction) either way. The error arrives in the per-fact shape on the LATER entry, with `other_index` (integer) naming the earlier entry's position in `facts[]`, so both indices are identified; `retry_instruction` says to merge the two entries into one, or assert the correction in a separate call. Before this rule, a same-key batch committed both rows and every subsequent `evaluate` over that key was `cannot_evaluate` (conflicting values); the rejection moves the failure to assert time, where the caller can still fix it.

One batch-level exception to "same per-fact error shape": `unknown_attribute` entries inside `rejected_facts` do NOT each carry `allowed_attributes`. The full vocabulary appears ONCE, as a top-level `allowed_attributes` field on the `batch_rejected` error body (present only when at least one entry is `unknown_attribute`), and each entry's `retry_instruction` points at it. Repeating the vocabulary per rejected fact made the response O(schema × rejected count), a measured 121x amplification (37KB for a 40-fact rejection against a 60-attribute schema, vs 8.5KB with the single envelope copy), with zero added information, since the list is identical for every fact.

## `get_current`

Current value of an entity's attributes. Maps to FR-004, FR-009.

**Input**: `{ "entity": "string, required", "attributes": "list of string, optional: restrict the response to just these attributes; omitted means all", "max_attributes": "integer ≥ 0, optional: caps response size; omitted means the server default of 1000, never unbounded; if the entity has more attributes than the cap, the response is truncated and says so explicitly (see Output) rather than silently returning a partial view the caller mistakes for complete. A NEGATIVE value is an `invalid_field` error, not an empty-but-truncated answer (same rule for `max_entries` on get_history)" }`

**Output**: `{ "entity": "string", "attributes": { "<attribute>": { "value": ..., "transaction_id": int, "timestamp": ..., "provenance_class": "string", "asof": "...", "valid_until": "... | null", "stale": "boolean, true if valid_until has passed (ADR-0012)" } }, "as_of_transaction": int, "truncated": "boolean, true if max_attributes cut the response short", "untrusted_content": "boolean, see below" }`.
If the entity has no recorded facts, `attributes` is `{}` and the response explicitly notes `"facts_found": false` rather than being ambiguous with "entity has all-empty attributes." `facts_found` is bounded by the view's transaction horizon: on `get_as_of` it says whether the entity had any fact at or before the queried transaction/time, never whether it exists in the store now (a time-travel view must not leak the future).

Number-kinded `value`s come back as JSON STRINGS (e.g. `"3.5"`), not JSON numbers: the same ADR-0022 rule that rejects JSON floats on input forbids emitting them on output, and that string is directly re-assertable (read→assert round-trips). This holds even for values that were asserted as JSON integers: the one wire asymmetry is that a whole number may be SENT as a JSON integer, but every numeric read-back is a decimal string. Applies to every read surface that carries a `value`: `get_current`, `get_as_of`, `get_history`, and `get_provenance`'s `supersedes`/`superseded_by`.

**`untrusted_content` (consumer hint, on every read tool)**: `get_current`, `get_as_of`, `get_history`, and `get_provenance` responses all carry a top-level boolean `untrusted_content`. It is `true` when the payload contains any caller-supplied STRING value whose provenance class is `llm_extracted` or `attested` (text that originated in a document or an unverified attestation, not an operator-vetted measurement), or, for `get_provenance`, when a persisted `quote`/`source_text` (raw document text by definition) is present. Every value in a read response already sits adjacent to its own `provenance_class`; this flag is the mechanical roll-up so a consumer that renders the payload as one text block (the shim does exactly this) knows it must delimit the content before showing it to a model. The determination is mechanical (provenance class plus value shape, no content inspection) and the flag is a hint for safe rendering, not a judgment that the data is wrong.

## `get_as_of`

State of an entity as of a prior point: by transaction or, now, by wall-clock time. Maps to FR-005.

**Input**: `{ "entity": "string, required", "transaction_id": "integer, exactly one of this or as_of_time required", "as_of_time": "Unix epoch seconds (JSON number), exactly one of this or transaction_id required: resolved to the latest transaction committed at or before this time; an ISO-8601 string is a decode error, same rule as assert_fact's asof" }`
The original design required `transaction_id` alone, which no agent can supply without first calling `get_history` to look one up, but the question an agent actually has is almost always phrased in time ("what did we know as of last Tuesday"), not in transaction-id space. `as_of_time` is the form that question actually takes.

**Output**: same shape as `get_current`, computed with facts filtered to `transaction_id ≤` the resolved one.

**Errors**: requested `transaction_id` greater than the log's latest committed transaction → explicit `out_of_range` error, message "requested transaction_id is beyond the log's latest committed transaction" (not a silently-empty or silently-current result), per the spec's edge case for out-of-range time-travel queries. `as_of_time` in the future gets its own message, "as_of_time is in the future; time-travel queries can only look backward from now", because its repair differs (the old shared message talked about transactions, which is not what a future-time caller got wrong). Both `transaction_id` and `as_of_time` supplied, or neither → explicit error (ambiguous/underspecified request, not a silent default).

## `get_history`

Full chronological history of one entity (optionally scoped to one attribute). Maps to FR-006, FR-009.

**Input**: `{ "entity": "string, required", "attribute": "string, optional", "max_entries": "integer ≥ 0, optional: caps response size; omitted means the server default of 1000, never unbounded (negative → `invalid_field`, same rule as max_attributes); if the history is longer than the cap, the response is truncated (newest first) and says so explicitly, rather than silently returning every historical value regardless of how large the log has grown" }`
Added per FR-009 ("query results scale with what was asked for, not with the total size of the log"). Unlike `get_current`/`get_as_of`, this tool had no size cap at all in the original design, which is exactly the unbounded-response shape FR-009 exists to prevent for an entity/attribute with a long correction history.

**Output**: `{ "entity": "string", "history": [ { "attribute": "string", "value": ..., "transaction_id": int, "timestamp": ..., "caller_identity": "string", "provenance_class": "string", "asof": "...", "valid_until": "... | null" }, ... ], "truncated": "boolean, true if max_entries cut the response short", "untrusted_content": "boolean, see get_current" }`, newest first.

## `get_provenance`

Full provenance of one specific fact. Maps to FR-007.

**Input**: `{ "entity": "string, required", "attribute": "string, required", "transaction_id": "integer, optional: defaults to the current value's transaction if omitted" }`

**Output**:
```json
{
  "caller_identity": "string",
  "timestamp": "Unix epoch seconds (JSON number)",
  "transaction_id": "integer",
  "provenance_class": "string",
  "asof": "Unix epoch seconds (JSON number)",
  "valid_until": "Unix epoch seconds (JSON number) | null",
  "untrusted_content": "boolean: see get_current; true whenever quote/source_text are present, or a supersedes/superseded_by value is an llm_extracted/attested string",
  "quote": "string: the exact source span that was validated to support this value at assertion time (FR-014); present only when one was recorded. This is the reviewer's evidence: before it was persisted, the quote was checked and then discarded, so no one could ever see WHY an llm_extracted fact says what it says.",
  "source_text": "string: the transaction's shared observation text the quote was grounded against; present only when one was recorded. Absent on facts asserted before span persistence (old log lines replay unchanged) and on facts asserted without a span.",
  "supersedes": { "value": ..., "transaction_id": int, "provenance_class": "string, so this neighboring value is never an unlabeled caller string" } ,
  "superseded_by": { "value": ..., "transaction_id": int, "provenance_class": "string" }
}
```
`supersedes`/`superseded_by` are omitted (not null-filled) when there is no prior/later fact for that `(entity, attribute)`; `quote`/`source_text` are likewise omitted when not recorded.

## `find_entities`

Discover entities the caller doesn't already have an exact id for. Maps to the gap where every other tool requires an exact caller-supplied entity id, and an agent with a slightly-wrong id gets `facts_found: false` and has no path to the right one except inventing it.

**Input**: `{ "entity_prefix": "string, optional", "attribute": "string, optional: filter to entities that have this attribute", "attribute_value": "string | number | boolean, optional: filter to entities where that attribute currently equals this value; requires attribute" }`
At least one filter is required: an unfiltered call would be a full-log scan, which FR-009 says this surface shouldn't offer.

**Output**: `{ "entities": ["string", ...], "truncated": "boolean" }`

## `describe_schema`

Discover the legal attribute vocabulary before asserting, rather than finding out only after a rejection. Maps to FR-012; directly closes the gap the corpus-callosum spike exposed (a one-character attribute-name hallucination had nothing to check itself against before `assert_fact`).

**Input**: `{ "attribute": "string, optional: describe just this one; omitted returns the full schema" }`. `caller_identity` is injected by the shim here too; it is what `caller_channel_max_provenance_class` is looked up for, so the ceiling reported is always the session's own.

**Output**: `{ "attributes": [ { "attribute": "string", "value_kind": "string | number | boolean | enum", "allowed_values": ["..."] | null, "unit": "string | null", "max_provenance_class": "enum | null: this attribute's own ceiling (data-model.md's Attribute Schema), null if unset", "schema_version": "string" } ], "caller_channel_max_provenance_class": "enum: the calling identity's own registered ceiling (data-model.md's Caller Channel)" }`
Without both ceilings exposed here, an agent has no way to predict FR-014's conditional `source_span` requirement before attempting the call: it's conditioned on the *effective* class (`min(declared, channel ceiling, attribute ceiling)`), and the agent can only see its own declared class. `caller_channel_max_provenance_class` is the session's own ceiling, equivalent to a lightweight `whoami` folded into this tool rather than a separate one. A prior revision took `caller_identity` as an argument here, which made this tool a free oracle for any guessed identity's ceiling: exactly the reconnaissance an agent needed to pick a privileged channel name before the identity hole (see "Caller identity is transport configuration" above) was closed. With identity fixed per session by `GANTRY_CALLER_IDENTITY`, this tool can only ever report your own channel's ceiling.

## `evaluate`

The Decide-stage tool ADR-0020 promised: a spec-003 requirement evaluated against **the fact store**, over `Factlog.evidence_for`, the read-side grounding bridge. Evidence is typed (`Core.current_fact`), currency-checked at `evaluated_at`, and carries the provenance the store recorded at assert time (declared class min'd with the channel and attribute ceilings), **never a class the caller declares at read time**. This is the store-backed counterpart to `bin/decide`'s CLI (specs/003 `decide-cli-contract.md`), which remains the explicitly-labeled caller-supplied-evidence mode for the benchmark kernel; both run the same shared stop-work gate (`lib/decide`'s `Gate.evaluate_gated`), so what blocks a verdict cannot drift between the two surfaces.

**Input**:
```json
{
  "rule_set_version": "string, required: free-form label echoed into the verdict, e.g. \"2026.1\" (content-hash identity is ADR-0022's unimplemented future)",
  "evaluated_at": "Unix epoch seconds (JSON number; strings rejected), optional: defaults to server wall-clock now. Currency of the store's facts is checked at this time, so a historical evaluated_at sees the facts that were valid THEN.",
  "transaction_id": "integer, optional: pin evidence to the store state AS OF this committed transaction (the same max_tx-bounded lookup get_as_of uses), so a verdict can be re-derived against the exact store state that produced it; see the replay walkthrough below. A pin beyond the latest committed transaction is `out_of_range`, same wording as get_as_of's. Omitted means the current state (head).",
  "requirement": "object, required: same shape as decide-cli-contract.md's requirement, kind ∈ min_clearance | required_evidence_present, with the same per-kind fields and decimal-string numbers, e.g. { \"kind\": \"min_clearance\", \"clause\": \"1.1 HVAC clearance\", \"entity\": \"job_1\", \"measured_attribute\": \"measured_clearance_ft\", \"min_feet\": \"5.0\" }",
  "evidence": "FORBIDDEN: there is deliberately no evidence parameter; sending one is an `invalid_field` error. Caller-supplied evidence is bin/decide's CLI mode."
}
```

**Output**: the CLI's verdict shape (`verdict`/`clause`/`reason`/`rule_set_version`/`evaluated_at`/`dropped_facts`) plus `cited_evidence` (the audit citation for what the verdict was computed from) plus `as_of_transaction`:

```json
{
  "verdict": "non_compliant",
  "clause": "1.1 HVAC clearance",
  "reason": "measured clearance 3.5ft is below the required 5.0ft",
  "rule_set_version": "2026.1",
  "evaluated_at": 2000000000.0,
  "dropped_facts": [],
  "cited_evidence": [
    { "entity": "job_1", "attribute": "measured_clearance_ft", "value": "3.5",
      "provenance_class": "measured", "asserted_by": "tech",
      "transaction_id": 1, "asof": 1797910000.2, "valid_until": null }
  ],
  "as_of_transaction": 1
}
```

`cited_evidence[].provenance_class` is the stored **effective** class and `asserted_by` the committing caller, e.g. a fact asserted as `measured` through an `llm_extracted`-capped channel is cited as `llm_extracted`.

`as_of_transaction` is on **every** response (verdicts and `cannot_evaluate` alike): the transaction the evidence was actually read from, meaning the pin when `transaction_id` was given, otherwise the head at evaluation time. Record it (with `evaluated_at`) and the verdict is replayable later, whatever gets asserted in between.

`transaction_id` and `evaluated_at` are independent replay axes. The pin decides **which** facts exist (the store state as of that transaction, supersession-aware); `evaluated_at` decides **when** currency is judged (the `asof`/`valid_until` window check). A pinned historical re-evaluation typically passes both, taken from the original response's `as_of_transaction` and `evaluated_at`. Worked through: an `assert_fact` of `job_1.measured_clearance_ft = "6.0"` commits as transaction 1, and an `evaluate` of the min-5.0ft requirement returns `verdict: "compliant"`, `as_of_transaction: 1`, `evaluated_at: 2000000000.0`. A correction then arrives, `assert_fact` `job_1.measured_clearance_ft = "3.5"`, and transaction 2 supersedes. Evaluating again (unpinned) returns `verdict: "non_compliant"`, `as_of_transaction: 2`, because the head moved. Evaluating with `"transaction_id": 1, "evaluated_at": 2000000000` returns `verdict: "compliant"` again, identical on every semantic field (`verdict`/`clause`/`reason`/`dropped_facts`/`cited_evidence`): the original verdict re-derived from the exact store state that produced it, with the audit trail (`get_provenance` at transaction 1) explaining why it said so.

**Store gaps are stop-work, through the shared gate** (so the `reason` phrasing matches the CLI's): a missing fact (`no committed <attribute> fact for <entity>`), a fact expired at `evaluated_at` (`valid_until <t> is before evaluated_at <t>`), a forward-dated fact not yet effective at `evaluated_at` (`takes effect at <t>, evaluated at <t>`; the window is inclusive: `asof` exactly equal to `evaluated_at` IS effective, consistent with `valid_until = evaluated_at` being current), conflicting values committed by one transaction, or a stored-but-ungroundable value (empty string, pending human review) each produce `verdict: "cannot_evaluate"` with the gap named in `reason` and reported in `dropped_facts`; `cited_evidence` is then empty. The verdict is never computed from a partial or silently-chosen subset of the store. The last two gaps are defensive: `assert_facts` now rejects same-key batches (`duplicate_in_batch`) and every assert rejects empty strings (`empty_string_value`), so conflicting/ungroundable rows are reachable only from transaction logs written before those rules.

**Errors**: the standard decode errors (`missing_field`/`invalid_field`/`invalid_requirement_kind`…), each with the offending field named.
