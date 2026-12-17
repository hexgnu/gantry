# Quickstart: Validating the Fact Grounding Log

Proves the three user stories in [spec.md](./spec.md) end-to-end once `gantry-factlog`/`gantry-mcp` exist. This is a validation script, not an implementation guide — see [data-model.md](./data-model.md) and [contracts/mcp-tools.md](./contracts/mcp-tools.md) for the shapes referenced below.

## Prerequisites

**Note**: the build command below is stale (Rust/Cargo, superseded by ADR-0011/OCaml — see plan.md's superseded-tooling note); update once the dune-workspace conversion (ADR-0021) happens.

- Workspace builds (`cargo build --workspace` pre-ADR-0011; OCaml/dune equivalent once ADR-0021's conversion is carried out).
- `gantry-mcp` binary built and runnable as a local MCP stdio server.
- Any MCP-capable client (Claude Code, Claude Desktop, or a minimal test harness calling the five tools in `contracts/mcp-tools.md` directly) pointed at the `gantry-mcp` process.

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

## Pass/fail

All six expectations above must hold exactly as stated — any approximation, silent drop, or ambiguity between "no facts" and "facts with empty values" is a failure per SC-002/SC-003 in the spec. This script, run successfully, is the bar for calling this feature done; `SC-005` (external developer adoption) is validated separately, after release, not by this script.
