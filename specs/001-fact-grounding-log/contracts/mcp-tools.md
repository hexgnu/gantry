# Contract: MCP Tool Surface

Focused tools rather than one overloaded `query` tool with a mode switch —
LLM agents select tools more reliably when each has a single clear purpose and
a narrow, unambiguous argument set than when one tool's behavior branches on a
"kind" parameter. Served by a TypeScript MCP shim over stdio to the agent
(research.md's re-decided MCP SDK choice), which speaks its own stdin/stdout
JSON contract to the real `gantry-mcp` OCaml binary underneath it — this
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
  "source_span": "{ quote: string, source_text: string }, required if the effective provenance_class (after FR-013's downgrade) resolves to llm_extracted, forbidden/ignored otherwise — FR-014. quote MUST be a literal substring of source_text."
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
  "error": "missing_source_span | quote_not_in_source",
  "attribute": "the rejected attribute name",
  "retry_instruction": "e.g. \"resubmit with source_span.quote set to the exact substring of source_span.source_text that supports this value\""
}
```

## `assert_facts`

Record multiple facts from one observation as a single atomic transaction — e.g. a technician's report yielding several facts at once. Maps to FR-001, FR-002, FR-003, FR-008, FR-012, FR-013; closes the gap where `data-model.md`'s own "a Transaction groups one or more facts" was previously unreachable via the tool surface (every `assert_fact` call minted its own transaction).

**Input**:
```json
{
  "caller_identity": "string, required — shared across every fact in this call",
  "idempotency_key": "string, optional — shared across the whole batch",
  "facts": [
    {
      "entity": "string, required",
      "attribute": "string, required",
      "value": "string | number | boolean, required",
      "provenance_class": "enum, required",
      "asof": "ISO-8601 datetime, optional",
      "valid_until": "ISO-8601 datetime, optional"
    }
  ]
}
```

**Output**: `{ "transaction_id": "integer — one transaction_id for the whole batch", "timestamp": "...", "facts": [ { "entity": ..., "attribute": ..., "effective_provenance_class": ... } ] }`

**Errors**: atomic — if any fact in the batch fails `assert_fact`'s validation (unknown attribute, value/kind mismatch, missing identity), the WHOLE batch is rejected and zero facts are recorded, with a `rejected_facts` array (same per-fact error shape as `assert_fact`) identifying every failing entry so the caller can fix all of them before retrying, not just the first.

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

Full chronological history of one entity (optionally scoped to one attribute). Maps to FR-006.

**Input**: `{ "entity": "string, required", "attribute": "string, optional" }`

**Output**: `{ "entity": "string", "history": [ { "attribute": "string", "value": ..., "transaction_id": int, "timestamp": ..., "caller_identity": "string", "provenance_class": "string", "asof": "...", "valid_until": "... | null" }, ... ] }`, newest first.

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

**Input**: `{ "attribute": "string, optional — describe just this one; omitted returns the full schema" }`

**Output**: `{ "attributes": [ { "attribute": "string", "value_kind": "string | number | boolean | enum", "allowed_values": ["..."] | null, "unit": "string | null", "schema_version": "string" } ] }`
