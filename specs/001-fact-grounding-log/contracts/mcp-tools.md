# Contract: MCP Tool Surface

Focused tools rather than one overloaded `query` tool with a mode switch —
LLM agents select tools more reliably when each has a single clear purpose and
a narrow, unambiguous argument set than when one tool's behavior branches on a
"kind" parameter. Served by a TypeScript MCP shim over stdio to the agent
(research.md's re-decided MCP SDK choice), which speaks its own stdin/stdout
JSON contract to the real `bin/mcp` OCaml binary underneath it — this
document describes the tool surface the agent sees, which the shim is
responsible for presenting faithfully.

Every tool below MUST carry a natural-language `description` on the tool
itself and on every argument in its actual MCP registration — this is the
text a model conditions on when choosing a tool and filling in arguments,
not optional metadata. Descriptions are omitted from the JSON shapes below
for brevity; they are not optional in the real registration.

## `assert_fact`

Record a single new fact. For asserting more than one fact from the same
observation, prefer `assert_facts` (below) so they commit as one
transaction. Maps to FR-001, FR-002, FR-003, FR-008, FR-012, FR-013.

**Input**:
```json
{
  "entity": "string, required — caller-defined entity id, e.g. \"job_42\"",
  "attribute": "string, required — MUST be a name declared in the Attribute Schema (FR-012); see Errors",
  "value": "string | number | boolean, required — MUST match that attribute's declared value_kind",
  "caller_identity": "string, required — rejected if empty (FR-008)",
  "provenance_class": "enum: measured | attested | derived | llm_extracted, required — a declaration, not a grant: the effective class recorded is min(this value, the caller channel's max_provenance_class, the attribute's max_provenance_class if set) — FR-013. A caller's declaration can only downgrade trust, never upgrade it.",
  "asof": "ISO-8601 datetime, optional — when the fact was true in the world; defaults to assertion time if omitted (ADR-0012)",
  "valid_until": "ISO-8601 datetime, optional — added per ADR-0012",
  "idempotency_key": "string, optional — a retried call with the same key returns the original transaction_id instead of creating a new transaction; absent means every call creates a new transaction, including an exact repeat (spec.md's edge case: re-confirming an unchanged value is itself audit-worthy)",
  "source_span": "{ quote: string, source_text: string }, required if the effective provenance_class (after FR-013's downgrade) resolves to llm_extracted, ignored otherwise (sending it on a non-llm_extracted fact is harmless, not an error) — FR-014. quote MUST be a literal substring of source_text, AND value (rendered as a string) MUST appear within quote for number/boolean/enum-kinded attributes — a quote that doesn't mention the asserted value at all does not satisfy this field."
}
```

**Output**:
```json
{
  "transaction_id": "integer",
  "timestamp": "ISO-8601 datetime, assigned by the server",
  "effective_provenance_class": "enum — the recorded class after FR-013's downgrade-only rule, which may differ from the input if the caller/attribute ceiling capped it"
}
```

**Errors**: `caller_identity` missing/empty → rejected, no transaction created (FR-008). `entity`, `attribute`, or `provenance_class` missing/empty → rejected. `attribute` not declared in the Attribute Schema (FR-012), or `value`'s shape doesn't match that attribute's `value_kind` → rejected with:
```json
{
  "error": "unknown_attribute | value_kind_mismatch",
  "attribute": "the rejected attribute name",
  "allowed_attributes": ["the full closed vocabulary, or the nearest candidates by edit distance if the vocabulary is large"],
  "expected_value_kind": "present only for value_kind_mismatch",
  "retry_instruction": "a plain-language instruction telling the caller exactly how to retry, e.g. \"retry with one of allowed_attributes, or omit this fact if none apply\""
}
```
This is the only repair signal a model gets for this failure, so the error body IS the fix, not just a diagnostic (closes the gap the corpus-callosum spike's `equipped_type`/`equipment_type` case exposed: a plausible-sounding but wrong attribute name must come back with the real vocabulary attached, not a bare rejection).

A second error shape applies when the effective `provenance_class` is `llm_extracted` (FR-014):
```json
{
  "error": "missing_source_span | quote_not_in_source | value_not_supported_by_quote",
  "attribute": "the rejected attribute name",
  "declared_provenance_class": "enum — what the caller sent",
  "effective_provenance_class": "enum — what it was downgraded to by FR-013's ceiling rule, which is what actually triggered this requirement",
  "retry_instruction": "e.g. \"resubmit with source_span.quote set to the exact substring of source_span.source_text that supports this value\""
}
```
`declared_provenance_class`/`effective_provenance_class` matter specifically because this error can fire on a fact the caller declared as `measured` in good faith — FR-013's downgrade happened silently from the caller's point of view, so without both fields here the caller has no way to understand why a `measured` fact needed a `source_span` at all ("the error body IS the fix" applies here exactly as much as it does to the unknown-attribute error above).

## `assert_facts`

Record multiple facts from one observation as a single atomic transaction — e.g. a technician's report yielding several facts at once. Maps to FR-001, FR-002, FR-003, FR-008, FR-012, FR-013, FR-014; closes the gap where `data-model.md`'s own "a Transaction groups one or more facts" was previously unreachable via the tool surface (every `assert_fact` call minted its own transaction).

**Input**:
```json
{
  "caller_identity": "string, required — shared across every fact in this call",
  "idempotency_key": "string, optional — shared across the whole batch",
  "source_text": "string, optional — the single unstructured observation (e.g. a technician's natural-language report) this whole batch was extracted from, shared by every fact in facts[] rather than repeated per fact. Required if any fact's effective provenance_class resolves to llm_extracted (FR-014) — see facts[].quote below.",
  "facts": [
    {
      "entity": "string, required",
      "attribute": "string, required",
      "value": "string | number | boolean, required",
      "provenance_class": "enum, required",
      "asof": "ISO-8601 datetime, optional",
      "valid_until": "ISO-8601 datetime, optional",
      "quote": "string, required if this fact's effective provenance_class resolves to llm_extracted, ignored otherwise — the substring of the batch's shared source_text that supports this fact's value (FR-014). A prior revision of this contract had no field here at all: assert_facts was the tool explicitly recommended for extraction batches, and the extraction provenance requirement (FR-014) had nowhere to attach, so an llm_extracted batch call could never satisfy its own source-span requirement. One shared source_text plus a per-fact quote (rather than repeating the whole report per fact) also avoids multiplying a long report's token cost by the fact count for no information gain."
    }
  ]
}
```

**Output**: `{ "transaction_id": "integer — one transaction_id for the whole batch", "timestamp": "...", "facts": [ { "entity": ..., "attribute": ..., "effective_provenance_class": ... } ] }`

**Errors**: atomic — if any fact in the batch fails `assert_fact`'s validation (unknown attribute, value/kind mismatch, missing identity, missing/unsupported `quote` for an `llm_extracted` fact when `source_text` is present, or `source_text` itself missing while any fact resolves to `llm_extracted`), the WHOLE batch is rejected and zero facts are recorded, with a `rejected_facts` array (same per-fact error shape as `assert_fact`, including `declared_provenance_class`/`effective_provenance_class` where relevant) identifying every failing entry so the caller can fix all of them before retrying, not just the first.

## `get_current`

Current value of an entity's attributes. Maps to FR-004, FR-009.

**Input**: `{ "entity": "string, required", "attributes": "list of string, optional — restrict the response to just these attributes; omitted means all", "max_attributes": "integer, optional — caps response size; if the entity has more attributes than this, the response is truncated and says so explicitly (see Output) rather than silently returning a partial view the caller mistakes for complete" }`

**Output**: `{ "entity": "string", "attributes": { "<attribute>": { "value": ..., "transaction_id": int, "timestamp": ..., "provenance_class": "string", "asof": "...", "valid_until": "... | null", "stale": "boolean — true if valid_until has passed (ADR-0012)" } }, "as_of_transaction": int, "truncated": "boolean — true if max_attributes cut the response short" }`
— if the entity has no recorded facts, `attributes` is `{}` and the response explicitly notes `"facts_found": false` rather than being ambiguous with "entity has all-empty attributes."

## `get_as_of`

State of an entity as of a prior point — by transaction or, now, by wall-clock time. Maps to FR-005.

**Input**: `{ "entity": "string, required", "transaction_id": "integer, exactly one of this or as_of_time required", "as_of_time": "ISO-8601 datetime, exactly one of this or transaction_id required — resolved to the latest transaction committed at or before this time" }`
The original design required `transaction_id` alone, which no agent can supply without first calling `get_history` to look one up — but the question an agent actually has is almost always phrased in time ("what did we know as of last Tuesday"), not in transaction-id space. `as_of_time` is the form that question actually takes.

**Output**: same shape as `get_current`, computed with facts filtered to `transaction_id ≤` the resolved one.

**Errors**: requested `transaction_id` (or the transaction `as_of_time` resolves to) greater than the log's latest committed transaction → explicit error (not a silently-empty or silently-current result) — per the spec's edge case for out-of-range time-travel queries. Both `transaction_id` and `as_of_time` supplied, or neither → explicit error (ambiguous/underspecified request, not a silent default).

## `get_history`

Full chronological history of one entity (optionally scoped to one attribute). Maps to FR-006, FR-009.

**Input**: `{ "entity": "string, required", "attribute": "string, optional", "max_entries": "integer, optional — caps response size; if the history is longer than this, the response is truncated (newest first) and says so explicitly, rather than silently returning every historical value regardless of how large the log has grown" }`
Added per FR-009 ("query results scale with what was asked for, not with the total size of the log") — unlike `get_current`/`get_as_of`, this tool had no size cap at all in the original design, which is exactly the unbounded-response shape FR-009 exists to prevent for an entity/attribute with a long correction history.

**Output**: `{ "entity": "string", "history": [ { "attribute": "string", "value": ..., "transaction_id": int, "timestamp": ..., "caller_identity": "string", "provenance_class": "string", "asof": "...", "valid_until": "... | null" }, ... ], "truncated": "boolean — true if max_entries cut the response short" }`, newest first.

## `get_provenance`

Full provenance of one specific fact. Maps to FR-007.

**Input**: `{ "entity": "string, required", "attribute": "string, required", "transaction_id": "integer, optional — defaults to the current value's transaction if omitted" }`

**Output**:
```json
{
  "caller_identity": "string",
  "timestamp": "ISO-8601 datetime",
  "transaction_id": "integer",
  "provenance_class": "string",
  "asof": "ISO-8601 datetime",
  "valid_until": "ISO-8601 datetime | null",
  "supersedes": { "value": ..., "transaction_id": int } ,
  "superseded_by": { "value": ..., "transaction_id": int }
}
```
`supersedes`/`superseded_by` are omitted (not null-filled) when there is no prior/later fact for that `(entity, attribute)`.

## `find_entities`

Discover entities the caller doesn't already have an exact id for. Maps to the gap where every other tool requires an exact caller-supplied entity id, and an agent with a slightly-wrong id gets `facts_found: false` and has no path to the right one except inventing it.

**Input**: `{ "entity_prefix": "string, optional", "attribute": "string, optional — filter to entities that have this attribute", "attribute_value": "string | number | boolean, optional — filter to entities where that attribute currently equals this value; requires attribute" }`
At least one filter is required — an unfiltered call would be a full-log scan, which FR-009 says this surface shouldn't offer.

**Output**: `{ "entities": ["string", ...], "truncated": "boolean" }`

## `describe_schema`

Discover the legal attribute vocabulary before asserting, rather than finding out only after a rejection. Maps to FR-012; directly closes the gap the corpus-callosum spike exposed (a one-character attribute-name hallucination had nothing to check itself against before `assert_fact`).

**Input**: `{ "attribute": "string, optional — describe just this one; omitted returns the full schema", "caller_identity": "string, required — rejected if missing/empty; this is what caller_channel_max_provenance_class is looked up for" }`

**Output**: `{ "attributes": [ { "attribute": "string", "value_kind": "string | number | boolean | enum", "allowed_values": ["..."] | null, "unit": "string | null", "max_provenance_class": "enum | null — this attribute's own ceiling (data-model.md's Attribute Schema), null if unset", "schema_version": "string" } ], "caller_channel_max_provenance_class": "enum — the calling identity's own registered ceiling (data-model.md's Caller Channel)" }`
Without both ceilings exposed here, an agent has no way to predict FR-014's conditional `source_span` requirement before attempting the call — it's conditioned on the *effective* class (`min(declared, channel ceiling, attribute ceiling)`), and the agent can only see its own declared class. `caller_channel_max_provenance_class` is the calling identity's own ceiling, equivalent to a lightweight `whoami` folded into this tool rather than a separate one, which is why `caller_identity` is required here even though this tool asserts nothing: silently defaulting an absent identity to the lowest-trust channel would answer the `whoami` with a wrong, unrequested identity instead of rejecting the call.
