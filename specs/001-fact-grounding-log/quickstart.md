# Quickstart: Validating the Fact Grounding Log

Proves the three user stories in [spec.md](./spec.md) end-to-end once `gantry-factlog`/`gantry-mcp` exist. This is a validation script, not an implementation guide — see [data-model.md](./data-model.md) and [contracts/mcp-tools.md](./contracts/mcp-tools.md) for the shapes referenced below.

## Prerequisites

- OCaml workspace builds clean: `dune build` from the repo root (`lib/factlog`, `lib/mcp`, `bin/mcp`).
- The shim builds and is runnable: `npm install && npm run build` in `shim/gantry-mcp/`.
- Any MCP-capable client (Claude Code, Claude Desktop, or a minimal test harness calling the eight tools in `contracts/mcp-tools.md` directly) pointed at the `shim/gantry-mcp/` process — the shim is what speaks MCP to the client; it spawns `bin/mcp` itself as a child process (`contracts/mcp-wire.md`), the client never talks to `bin/mcp` directly.

### Environment variables

Set in the MCP client config's `env` for the shim process:

- `GANTRY_CALLER_IDENTITY` (required) — the registered caller-channel
  identity for this session. The shim refuses to start without it, and
  injects it into every identity-carrying call, overriding any
  `caller_identity` the model supplies — identity is operator
  configuration, never model input. (The `caller_identity` values shown
  in the scenarios below are what gets recorded; when running through
  the shim they come from this variable, not from the tool call.)
- `GANTRY_BIN_MCP_PATH` (optional) — path to the `bin/mcp` executable;
  defaults to `../../_build/default/bin/mcp/main.exe` relative to the
  shim.
- `GANTRY_CALL_TIMEOUT_MS` (optional) — per-call timeout for the shim's
  calls into `bin/mcp`; default 30000.

Read by `bin/mcp` itself:

- `GANTRY_FACTLOG_SCHEMA` — path to the schema JSON (alternatively
  passed as `bin/mcp`'s first CLI argument, which takes precedence).
- `GANTRY_FACTLOG_LOG` — path to the append-only log file; defaults to
  `factlog.jsonl` in the working directory (gitignored at the repo
  root).

## Scenario A — reconstruct what was known at decision time (User Story 1, P1)

1. Call `assert_fact(entity="claim_42", attribute="amount", value=62000, caller_identity="agent-session-1", provenance_class="attested")`. Note the returned `transaction_id` as `T1`.
2. Call `assert_fact(entity="claim_42", attribute="status", value="pending", caller_identity="agent-session-1", provenance_class="attested")`. Note `transaction_id` as `T2`.
3. Call `assert_fact(entity="claim_42", attribute="status", value="approved", caller_identity="agent-session-1", provenance_class="attested")`. Note `transaction_id` as `T3`.
4. Call `get_current(entity="claim_42")`. **Expect**: `amount = 62000` (from T1), `status = "approved"` (from T3) — the superseded `"pending"` does not appear.
5. Call `get_as_of(entity="claim_42", transaction_id=T2)`. **Expect**: `amount = 62000`, `status = "pending"` — exactly what was true immediately after T2, before the approval.
6. Call `get_current(entity="claim_999")` (never asserted). **Expect**: `facts_found: false`, not an error and not a silently-empty-looking success.

## Scenario B — trace a fact's provenance (User Story 2, P2)

1. Using the facts from Scenario A, call `get_provenance(entity="claim_42", attribute="status", transaction_id=T2)`. **Expect**: `caller_identity = "agent-session-1"`, correct timestamp, `superseded_by` pointing at the `T3` approval value.
2. Call `get_provenance(entity="claim_42", attribute="status")` with no `transaction_id` (defaults to current). **Expect**: the `T3` record, with `supersedes` pointing back at the `T2` `"pending"` value.

## Scenario C — correct a fact without losing history (User Story 3, P3)

1. Call `assert_fact(entity="claim_42", attribute="amount", value=64000, caller_identity="agent-session-2", provenance_class="attested")`. Note `transaction_id` as `T4`.
2. Call `get_current(entity="claim_42")`. **Expect**: `amount = 64000`.
3. Call `get_history(entity="claim_42", attribute="amount")`. **Expect**: two entries — `64000` (T4) and `62000` (T1), newest first, both independently present.
4. Call `get_as_of(entity="claim_42", transaction_id=T1)`. **Expect**: `amount = 62000` — the original value, unaffected by the later correction.

## Scenario D — schema/provenance guardrails (FR-012/FR-013/FR-014)

1. Call `assert_fact(entity="claim_42", attribute="amont", value=100, caller_identity="agent-session-1", provenance_class="attested")` (typo'd attribute). **Expect**: rejected with `error: "unknown_attribute"`, `allowed_attributes` listing the real vocabulary including `amount`, and a `retry_instruction` — never silently coerced to the nearest-looking name.
2. Call `assert_fact(entity="claim_42", attribute="amount", value=100, caller_identity="agent-session-1", provenance_class="measured")`, where `agent-session-1`'s registered Caller Channel ceiling is `attested`. **Expect**: success, with `effective_provenance_class: "attested"` in the output — the declared `measured` was downgraded, not granted (FR-013's declaration-can-only-downgrade rule), and the caller can see that it happened.
3. Call `assert_fact(entity="claim_42", attribute="status", value="approved", caller_identity="agent-session-1", provenance_class="llm_extracted")` with no `source_span`. **Expect**: rejected with `error: "missing_source_span"`, `declared_provenance_class`/`effective_provenance_class` both `"llm_extracted"`, and a `retry_instruction`.
4. Retry step 3 with `source_span: {quote: "manager signed off this morning", source_text: "Technician note: manager signed off this morning; the job is now approved for closeout."}`. **Expect**: rejected with `error: "value_not_supported_by_quote"` — the quote is a real substring of `source_text`, but the asserted value `"approved"` doesn't appear within the quote itself, which is what FR-014's value-linkage check (not just quote-in-source) exists to catch.
5. Retry once more with the same `source_text` but `quote: "the job is now approved for closeout"` (which does contain `"approved"`). **Expect**: success.

## Pass/fail

All eleven expectations above (Scenarios A-D) must hold exactly as stated — any approximation, silent drop, silent default, or ambiguity between "no facts" and "facts with empty values" is a failure per SC-002/SC-003/FR-012/FR-013/FR-014 in the spec. This script, run successfully, is the bar for calling this feature done; `SC-005` (external developer adoption) is validated separately, after release, not by this script.
