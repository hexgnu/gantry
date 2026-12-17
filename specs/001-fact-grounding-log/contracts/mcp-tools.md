# Contract: MCP Tool Surface

Five focused tools rather than one overloaded `query` tool with a mode switch —
LLM agents select tools more reliably when each has a single clear purpose and
a narrow, unambiguous argument set than when one tool's behavior branches on a
"kind" parameter. All tools are synchronous request/response, served by
`gantry-mcp` over stdio (per research.md).

## `assert_fact`

Record a new fact. Maps to FR-001, FR-002, FR-003, FR-008.

**Input**:
```json
{
  "entity": "string, required — caller-defined entity id, e.g. \"claim_42\"",
  "attribute": "string, required — e.g. \"amount\"",
  "value": "string | number | boolean, required",
  "caller_identity": "string, required — rejected if empty (FR-008)",
  "provenance_class": "enum: measured | attested | derived | llm_extracted, required — added per ADR-0012",
  "asof": "ISO-8601 datetime, optional — when the fact was true in the world; defaults to assertion time if omitted (ADR-0012)",
  "valid_until": "ISO-8601 datetime, optional — added per ADR-0012"
}
```

**Output**:
```json
{
  "transaction_id": "integer",
  "timestamp": "ISO-8601 datetime, assigned by the server"
}
```

**Errors**: `caller_identity` missing/empty → rejected, no transaction created (FR-008). `entity`, `attribute`, or `provenance_class` missing/empty → rejected.

## `get_current`

Current value of every known attribute for an entity. Maps to FR-004.

**Input**: `{ "entity": "string, required" }`

**Output**: `{ "entity": "string", "attributes": { "<attribute>": { "value": ..., "transaction_id": int, "timestamp": ..., "provenance_class": "string", "asof": "...", "valid_until": "... | null", "stale": "boolean — true if valid_until has passed (ADR-0012)" } }, "as_of_transaction": int }`
— if the entity has no recorded facts, `attributes` is `{}` and the response explicitly notes `"facts_found": false` rather than being ambiguous with "entity has all-empty attributes."

## `get_as_of`

State of an entity as of a prior point. Maps to FR-005.

**Input**: `{ "entity": "string, required", "transaction_id": "integer, required" }`

**Output**: same shape as `get_current`, computed with facts filtered to `transaction_id ≤` the requested one.

**Errors**: requested `transaction_id` greater than the log's latest committed transaction → explicit error (not a silently-empty or silently-current result) — per the spec's edge case for out-of-range time-travel queries.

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
