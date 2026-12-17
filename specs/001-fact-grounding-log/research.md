# Phase 0 Research: Fact Grounding Log

**Superseded-tooling note (added, not yet re-researched):** every decision
below was made under ADR-0002 (Rust) and its FFI-isolation reasoning
(ADR-0008). [ADR-0011](../../docs/adr/0011-ocaml-as-primary-language.md)
supersedes ADR-0002; these specific library choices (`rmcp`, `redb`) are
Rust-only and don't carry over. This file's *decisions* (two-table EAVT
index, `redb`-style ACID single-writer serialization, stdio transport,
explicit `caller_identity` param) are still right — only the concrete
Rust crates need OCaml-ecosystem replacements, which deserves its own
real Phase-0 research pass (alternatives considered, rationale), not a
guess substituted here. Candidates worth starting that research from, not
yet evaluated with the rigor the original decisions below got:
- **Storage**: `irmin` (OCaml-native, Git-like immutable/branching store —
  notably close in spirit to this feature's append-only, never-mutate
  design) or `ocaml-lmdb` (FFI, breaks the zero-FFI property `redb` gave
  for the reason stated below).
- **MCP SDK**: no confirmed mature official OCaml MCP SDK as of this
  writing — needs its own check before assuming one exists; hand-rolled
  JSON-RPC-over-stdio (rejected below for Rust, for a reason that still
  holds) may be forced rather than chosen if no SDK exists.

## MCP SDK choice

**Decision**: Use the official Rust MCP SDK, `rmcp` (`modelcontextprotocol/rust-sdk`), currently v3.6.0 (released 2026-10-20), tokio-based, implementing the stable MCP 2026-07-28 spec while remaining compatible with 2025-11-25 and earlier.

**Rationale**: It's the upstream, officially maintained implementation — using it means Gantry doesn't own protocol/transport/framing correctness or have to track spec revisions itself. The handful of other GitHub repos surfaced in search (`gocamille/rust-sdk`, `rozgo/rust-sdk`, `sednalabs/rust-sdk`, `branben/rust-sdk`) all appear to be mirrors/forks of the same upstream project, not independent alternatives worth evaluating separately.

**Alternatives considered**: Hand-rolling JSON-RPC-over-stdio directly — rejected, since it re-solves a problem the official SDK already solves and risks silent spec drift as MCP evolves out from under a hand-rolled implementation.

## Storage engine choice

**Decision**: `redb` — a pure-Rust, ACID-transactional, single-file embedded key-value store with typed tables and zero-copy reads.

**Rationale**: Pure Rust means `gantry-factlog` introduces zero FFI dependencies, which matters specifically here: ADR-0002's whole justification for choosing Rust was to host FFI cleanly to the C-ABI libraries (Clingo, Z3/cvc5, Lean) that genuinely require it, and ADR-0008 deliberately isolates that FFI surface to `gantry-solve`/`gantry-prove`. Using `rusqlite` (which links `libsqlite3-sys`, a C dependency) for the fact log would quietly reopen an FFI boundary in a crate that doesn't need one. `redb`'s transaction primitive also maps directly onto this feature's domain concept of a "transaction" (FR-002), and it's reported (as of Aug 2026 model/community comparisons) as the leading pure-Rust embedded KV option with real ACID guarantees and no beta-stage caveats.

**Alternatives considered**:
- `rusqlite`/SQLite — more storage-efficient and more battle-tested in the wild, but pulls in a C dependency for a crate that otherwise has none; rejected for the FFI-isolation reason above, not for a capability gap.
- Hand-rolled append-only file (e.g., length-prefixed `serde_json` records with a `crc32fast` checksum, the approach one comparable project took in 2026) — maximum control and zero dependency surface, but re-implements crash-safety and atomic multi-record transactions that `redb` already provides correctly; not justified when the goal of this feature is validating demand quickly, not owning a storage engine.

## EAVT indexing model

**Decision**: Two `redb` tables for v1 — an EAVT-ordered fact index (keyed by entity, then attribute, then transaction ID) for current-state and history queries, and a transaction log table (keyed by transaction ID) holding the timestamp and caller identity for that transaction. An "as of" query filters facts with transaction ID ≤ the requested one and takes the latest remaining value per (entity, attribute).

**Rationale**: Mirrors Datomic's multi-index design in spirit but scoped to exactly what the spec's four read requirements (FR-004 current, FR-005 as-of, FR-006 history, FR-007 provenance) need. Datomic's additional indices (AEVT, AVET, VAET) answer query shapes — "all entities with attribute X," "all entities with value V," reverse-reference lookups — that no functional requirement in this spec calls for yet.

**Alternatives considered**: The full four-index Datomic model — rejected as premature optimization/indexing for an MVP whose explicit purpose is validating developer demand, not serving query patterns nobody has asked for yet. A single flat, unindexed table scanned per query — rejected as it would violate FR-009 (query cost shouldn't scale with total log size) even at modest (10k–100k fact) v1 volumes.

## Concurrency and ordering

**Decision**: Rely on `redb`'s single-writer ACID transactions to provide a total, deterministic order over transaction IDs. Concurrent `assert_fact` calls serialize through `redb`'s write-transaction lock; whichever commits first gets the lower transaction ID and is superseded by the next, by construction.

**Rationale**: This resolves the "two callers assert conflicting facts near-simultaneously" edge case for free — the storage engine already provides the serialization this feature needs, so no bespoke locking, queueing, or conflict-resolution logic has to be written or reasoned about separately.

**Alternatives considered**: Application-level locking or a write queue in front of `redb` — rejected as redundant; `redb` already serializes writes at the transaction boundary.

## Caller identity

**Decision**: `assert_fact` takes an explicit `caller_identity` string parameter supplied by the integrating agent/application (e.g., whatever session ID or API key that application already uses) rather than Gantry inferring identity from the MCP transport or building its own auth system.

**Rationale**: MCP's stdio transport has no inherent notion of caller identity to piggyback on, and the spec (FR-002, FR-008, Assumptions) explicitly scopes authentication/identity systems out of v1. An explicit parameter is the smallest thing that satisfies "every fact has a traceable source" without adding infrastructure.

**Alternatives considered**: Building a lightweight API-key/session system into `gantry-mcp` itself — rejected as out of scope per the spec's explicit v1 descoping; revisit only if real integrations show the caller-supplied string is insufficient.

## Transport

**Decision**: `rmcp` over stdio (local process transport).

**Rationale**: Matches the "local-first, single-node" framing (FR-011) and how MCP clients (Claude Desktop, Claude Code, etc.) typically launch local tool servers — a developer points their agent framework at a local process, no network service to stand up or secure.

**Alternatives considered**: `rmcp`'s HTTP/SSE transport — also supported by the SDK, but adds network-service surface area (ports, remote access, auth-over-the-wire) that this feature's explicit scope (no horizontal scaling/distribution) doesn't call for yet.
