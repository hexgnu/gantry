# Phase 0 Research: Fact Grounding Log

**Superseded-tooling note:** every decision below was originally made
under ADR-0002 (Rust) and its FFI-isolation reasoning (ADR-0008).
[ADR-0011](../../docs/adr/0011-ocaml-as-primary-language.md) supersedes
ADR-0002; the Rust-specific library choices (`rmcp`, `redb`) below are
historical record, not current direction. The **Storage engine choice**
and **MCP SDK choice** sections have since been re-researched for OCaml
(2026-12-21, cross-spec consistency review) and are no longer open
questions — see the re-decided versions immediately below. The
*reasoning* in every other section (EAVT indexing model, concurrency,
caller identity, transport) is language-agnostic and still holds as
written; only the concrete library names in the two storage/SDK sections
changed.

## Storage engine choice (re-decided for OCaml)

**Decision**: No embedded database library, literal or otherwise. An in-memory two-table structure (the same EAVT-ordered fact index + transaction log the original `redb` design used), durable via a flat append-only log file replayed on startup.

**Rationale**: This feature's own stated scope (10k–100k facts, a single developer's local workload, FR-011) means the entire working set fits in memory — a new dependency would buy nothing none of FR-004–FR-009 need. The options that look more "real" were each rejected for a concrete reason, not generically: **Datomic** (the literal product) reopens the FFI/subprocess isolation ADR-0008/0021 protect, is a second (JVM) runtime, and its full four-index model was already rejected below as premature for this spec's four actual read requirements — adopting the literal product would be a much bigger version of that same rejected idea. **`ocaml-lmdb`/`sqlite3-ocaml`** are both C-library FFI bindings — the same reason the original Rust plan rejected `rusqlite` over `redb` transfers unchanged. **Irmin/`index`** (the pure-OCaml, zero-FFI candidates) are real zero-FFI options, but Irmin's actual value — git-like branching/merge/content-addressing — answers questions this spec has zero requirements for (no multi-site sync, no branches, no merge); bending an EAVT index onto that model is real integration risk for a feature whose explicit job (SC-005) is validating demand in 60 days, not adopting infrastructure.

**Alternatives considered**: Datomic, `ocaml-lmdb`, `sqlite3-ocaml`, Irmin/`index` — all rejected for the reasons above. Revisit only if SC-005 validates demand and real usage outgrows memory-resident scale — not before.

## MCP SDK choice (re-decided for OCaml)

**Decision**: A thin shim process using the official TypeScript MCP SDK (`@modelcontextprotocol/sdk`) owns the MCP protocol/transport/framing and speaks a small, stable stdin/stdout JSON contract to the real `gantry-mcp` OCaml binary, which does the actual fact-log work.

**Rationale**: No mature, officially-maintained OCaml MCP SDK exists as of this research pass — hand-rolling JSON-RPC-over-stdio directly in OCaml risks exactly the silent protocol-spec-drift the original Rust research already rejected hand-rolling for, and that risk doesn't go away just because the core engine's language changed. This mirrors the shape ADR-0023 already established for the reasoning backend (an OCaml process isolated behind a narrow JSON wire contract to a non-OCaml boundary) — just inverted: here a non-OCaml shim fronts the OCaml binary instead of OCaml shelling out to a non-OCaml solver. The core-engine language mandate (ADR-0002/0011) scopes the engine itself, not a protocol-framing shim with no business logic in it — consistent with how `specs/002`'s benchmark harness already uses Python for tooling outside that scope.

**Alternatives considered**: Hand-rolling JSON-RPC-over-stdio directly in OCaml — rejected for the same spec-drift risk the original research flagged for Rust. Waiting for a mature OCaml SDK to appear — rejected; no committed timeline exists and this feature doesn't need to block on one.

## EAVT indexing model

**Decision**: Two `redb` tables for v1 — an EAVT-ordered fact index (keyed by entity, then attribute, then transaction ID) for current-state and history queries, and a transaction log table (keyed by transaction ID) holding the timestamp and caller identity for that transaction. An "as of" query filters facts with transaction ID ≤ the requested one and takes the latest remaining value per (entity, attribute).

**Rationale**: Mirrors Datomic's multi-index design in spirit but scoped to exactly what the spec's four read requirements (FR-004 current, FR-005 as-of, FR-006 history, FR-007 provenance) need. Datomic's additional indices (AEVT, AVET, VAET) answer query shapes — "all entities with attribute X," "all entities with value V," reverse-reference lookups — that no functional requirement in this spec calls for yet.

**Alternatives considered**: The full four-index Datomic model — rejected as premature optimization/indexing for an MVP whose explicit purpose is validating developer demand, not serving query patterns nobody has asked for yet. A single flat, unindexed table scanned per query — rejected as it would violate FR-009 (query cost shouldn't scale with total log size) even at modest (10k–100k fact) v1 volumes.

## Concurrency and ordering

**Decision (re-decided for OCaml)**: `gantry-mcp` is a single OCaml process with no internal concurrency for writes — every `assert_fact`/`assert_facts` call runs to completion (append to the log file, update the in-memory tables, assign the next `transaction_id`) before the next one starts, on one domain. A total, deterministic order over transaction IDs falls out of that by construction, with no separate lock to write or reason about.

**Rationale**: The original `redb`-based decision leaned on the storage engine's own write-transaction lock for this guarantee; since the re-decided storage engine (see Storage engine choice above) is just in-memory tables plus an append-only file, the equivalent guarantee comes from not introducing concurrent writers in the first place, which is simpler, not a regression — `gantry-mcp`'s single stdio client per local agent session (FR-011's "single-node" scope) means there's no real concurrent-writer scenario to serialize in v1.

**Alternatives considered**: An explicit mutex/lock around the write path — rejected as unneeded ceremony while the process model is single-writer-by-construction; add one only if a future multi-client scenario actually introduces concurrent callers.

## Caller identity

**Decision**: `assert_fact` takes an explicit `caller_identity` string parameter supplied by the integrating agent/application (e.g., whatever session ID or API key that application already uses) rather than Gantry inferring identity from the MCP transport or building its own auth system.

**Rationale**: MCP's stdio transport has no inherent notion of caller identity to piggyback on, and the spec (FR-002, FR-008, Assumptions) explicitly scopes authentication/identity systems out of v1. An explicit parameter is the smallest thing that satisfies "every fact has a traceable source" without adding infrastructure.

**Alternatives considered**: Building a lightweight API-key/session system into `gantry-mcp` itself — rejected as out of scope per the spec's explicit v1 descoping; revisit only if real integrations show the caller-supplied string is insufficient.

## Transport

**Decision (re-decided for OCaml)**: the TypeScript shim (see MCP SDK choice above) speaks stdio to the actual MCP client (Claude Desktop, Claude Code, etc.); the shim speaks its own small stdin/stdout JSON contract to the `gantry-mcp` OCaml binary underneath it. Two stdio hops, not one — both local-process, no network service either way.

**Rationale**: Matches the "local-first, single-node" framing (FR-011) and how MCP clients typically launch local tool servers — a developer points their agent framework at the shim process, which is the thing that looks like an MCP server from the outside; the OCaml binary never speaks MCP directly.

**Alternatives considered**: The SDK's HTTP/SSE transport for the outward-facing hop — rejected, same reason as the original Rust research: adds network-service surface area (ports, remote access, auth-over-the-wire) this feature's explicit scope (no horizontal scaling/distribution) doesn't call for yet.
