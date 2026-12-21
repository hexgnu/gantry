---

description: "Task list for 001-fact-grounding-log"
---

# Tasks: Fact Grounding Log

**Input**: Design documents from `/specs/001-fact-grounding-log/`

**Prerequisites**: plan.md (re-planned 2026-12-21 for OCaml), spec.md, research.md, data-model.md, contracts/{mcp-tools.md,mcp-wire.md}, quickstart.md (all present; quickstart.md's Prerequisites section is stale — see T026)

**Tests**: Not explicitly requested in spec.md; plan.md's Testing section (`dune test`, contract tests, `node --test`) is included as Polish-phase tasks per that section, not as TDD gates ahead of each implementation task.

**Organization**: Tasks are grouped by user story (spec.md: US1 = reconstruct past state, P1; US2 = trace provenance, P2; US3 = correct a fact, P3).

## Format: `[ID] [P?] [Story] Description`

- **[P]**: Can run in parallel (different files, no dependencies)
- **[Story]**: Which user story this task belongs to

## Path Conventions

OCaml paths relative to repo root (`lib/factlog/`, `lib/mcp/`, `bin/mcp/` — all currently one-line stubs per ADR-0021, this feature fills them in). TypeScript paths relative to `shim/gantry-mcp/` (a new top-level project, sibling to `benchmarks/grounding/`).

---

## Phase 1: Setup

- [ ] T001 Scaffold `lib/factlog/{dune,factlog.ml,factlog.mli}`, `lib/mcp/{dune,mcp.ml}`, `bin/mcp/{dune,main.ml}` (filling in the existing ADR-0021 stub libraries/new executable), and `shim/gantry-mcp/{package.json,src/index.ts,tests/}` (new TypeScript project), per plan.md's Project Structure.
- [ ] T002 Add `@modelcontextprotocol/sdk` to `shim/gantry-mcp/package.json` — the only new dependency this feature introduces anywhere (research.md's MCP SDK choice); `lib/factlog`/`lib/mcp`/`bin/mcp` add zero new OCaml dependencies (research.md's Storage engine choice — no embedded KV library).
- [ ] T003 [P] Add `-warn-error +8` to `lib/factlog/dune`, `lib/mcp/dune`, `bin/mcp/dune`, matching every other dune file in the workspace. Configure basic TS lint/test tooling for `shim/gantry-mcp/`.

**Checkpoint**: Project scaffold exists; `dune build` succeeds with the new stub-filled libraries; `npm install` succeeds in `shim/gantry-mcp/`.

---

## Phase 2: Foundational (Blocking Prerequisites)

**⚠️ CRITICAL**: No user-story work can begin until this phase is complete.

- [ ] T004 In `lib/factlog/factlog.ml`, implement the Fact index and Transaction log as in-memory two-table structures (data-model.md's Storage shape: Fact index keyed `(entity, attribute, transaction_id)` -> `(value, provenance_class, asof, valid_until)`; Transaction log keyed `transaction_id` -> `(timestamp, caller_identity)`), reusing `Core.value`/`Core.decimal` from `lib/core` rather than inventing a parallel value type, durable via a flat append-only log file replayed at startup (research.md's Storage engine choice — no embedded KV library, zero new dependency).
- [ ] T005 [P] In `lib/factlog/factlog.ml`, implement the Attribute Schema table (`attribute -> (value_kind, allowed_values, unit, max_provenance_class)`), loaded from a versioned config file at startup, per data-model.md's Attribute Schema entity.
- [ ] T006 [P] In `lib/factlog/factlog.ml`, implement the Caller Channel table (`caller_identity -> max_provenance_class`), loaded from a versioned config file at startup, per data-model.md's Caller Channel entity.
- [ ] T007 Implement FR-013's effective-provenance-class computation in `lib/factlog/factlog.ml`: `min(caller's declared class, caller channel's max_provenance_class, attribute's max_provenance_class if set)` — the caller's declaration can only downgrade, never upgrade.
- [ ] T008 Implement FR-014's Source Span mechanical checks in `lib/factlog/factlog.ml`: `quote` must be a literal substring of `source_text`; for `number`/`boolean`/`enum`-kinded attributes, the asserted `value` (rendered as a string) must itself appear within `quote` — both checks are deterministic string containment, never a model call. Required only when the *effective* (post-FR-013) `provenance_class` is `llm_extracted`.
- [ ] T009 Write `lib/factlog/factlog.mli`: expose an abstract fact-log handle plus assert/query functions only — a `Fact` is obtainable only via a successful assert call, never by direct construction, matching the interface-boundary discipline `core.mli`/`decide.mli` already established this session (no raw constructor escapes the module).
- [ ] T010 Implement `lib/mcp/mcp.ml`: translate `lib/factlog`'s OCaml API to/from the stdin/stdout JSON envelope `contracts/mcp-wire.md` defines, covering all 8 tools' `Input`/`Output`/`Errors` shapes from `contracts/mcp-tools.md` (`assert_fact`, `assert_facts`, `get_current`, `get_as_of`, `get_history`, `get_provenance`, `find_entities`, `describe_schema`). Per `mcp-wire.md`'s validation rule: never reshape a tool's own `Output`/error body, only wrap/unwrap the `tool`/`params`/`ok`/`result`/`error` envelope.
- [ ] T011 Implement `bin/mcp/main.ml`: a stdin/stdout JSON loop (one line in, one line out) wiring `lib/mcp`, same fail-closed decoding shape as `bin/decide/main.ml` (specs/003) — a malformed request envelope or an unknown `tool` value is a decode error, never a silently-guessed default.
- [ ] T012 Implement `shim/gantry-mcp/src/index.ts`: real MCP protocol/transport/framing toward the agent (via `@modelcontextprotocol/sdk`) on one stdio pair; `mcp-wire.md`'s envelope over its own stdio to a spawned `bin/mcp` child process on the other. Pure pass-through — no payload transformation, no business logic, per `mcp-wire.md`'s validation rule.

**Checkpoint**: `bin/mcp` accepts a request envelope and returns a response envelope for at least one tool without crashing; the shim starts, spawns `bin/mcp`, and round-trips a request through both processes.

---

## Phase 3: User Story 1 - Reconstruct what the agent knew at decision time (Priority: P1) 🎯 MVP

**Goal**: Assert facts; retrieve current and point-in-time state.

**Independent Test**: quickstart.md Scenario A, run through the real two-process stack (shim + `bin/mcp`), not a unit-test stand-in.

- [ ] T013 [US1] Implement `assert_fact` across `lib/mcp/mcp.ml`/`lib/factlog/factlog.ml`: validate `caller_identity`/`provenance_class`/attribute-against-schema/value-kind (FR-001/002/008/012, rejecting with the schema's allowed vocabulary + retry instruction per `mcp-tools.md`'s error shape), compute `effective_provenance_class` (T007), require and check `source_span` when the effective class is `llm_extracted` (T008), append to the Fact index + Transaction log (never mutating a prior row, FR-003), return `transaction_id`/`timestamp`/`effective_provenance_class`.
- [ ] T014 [US1] Implement `get_current` (FR-004): latest value per attribute for an entity, `attributes` filter + `max_attributes` truncation (with `truncated: true` signaled, per `mcp-tools.md`), `facts_found: false` (not an error, not an empty-looking success) for an entity with zero recorded facts.
- [ ] T015 [US1] Implement `get_as_of` (FR-005): by `transaction_id` or `as_of_time` (exactly one required), rejecting a request with both/neither, and rejecting a transaction/time beyond the log's latest committed transaction with an explicit error (never silently-empty or silently-current).
- [ ] T016 [US1] Wire `assert_fact`/`get_current`/`get_as_of` through `bin/mcp` and `shim/gantry-mcp/`; confirm quickstart.md Scenario A's six expectations end to end.

**Checkpoint**: Scenario A passes for real, through the actual shim + binary.

---

## Phase 4: User Story 2 - Trace where a fact came from (Priority: P2)

**Goal**: Retrieve full history and provenance for any fact.

**Independent Test**: quickstart.md Scenario B.

- [ ] T017 [P] [US2] Implement `get_history` (FR-006, FR-009): newest-first, optionally scoped to one attribute, with `max_entries` truncation (`truncated: true` when it cuts the response short) — this tool had no size cap in the original contract, which `contracts/mcp-tools.md` has since corrected.
- [ ] T018 [US2] Implement `get_provenance` (FR-007): `caller_identity`/`timestamp`/`transaction_id`/`provenance_class`/`asof`/`valid_until` plus `supersedes`/`superseded_by` — omitted (not null-filled) when there is no prior/later fact for that `(entity, attribute)`.
- [ ] T019 [US2] Wire `get_history`/`get_provenance` through `bin/mcp` and the shim; confirm quickstart.md Scenario B.

**Checkpoint**: Scenario B passes.

---

## Phase 5: User Story 3 - Correct a previously asserted fact (Priority: P3)

**Goal**: Confirm correction-without-loss falls out of the append-only design for free.

**Independent Test**: quickstart.md Scenario C.

- [ ] T020 [US3] Per spec.md's own "Why this priority" note, this should require no new logic beyond T013/T014/T017 — confirm asserting a new value for an existing `(entity, attribute)` correctly supersedes without deleting, and that `get_as_of`/`get_history` calls from before the correction still show the original value. Add a regression test if this isn't already exercised by T016/T019.
- [ ] T021 [US3] Run quickstart.md Scenario C end to end as a real validation.

**Checkpoint**: Scenario C passes. All three user stories are real.

---

## Phase 6: Polish & Cross-Cutting Concerns

- [ ] T022 [P] Implement `assert_facts` (FR-001/FR-012/FR-013/FR-014, atomic batch transaction) across `lib/mcp/mcp.ml`/`lib/factlog/factlog.ml`: one shared `source_text` plus a per-fact `quote` (not a `source_text` repeated per fact) — this is FR-014's Source Span requirement applied at the batch level, reusing T008's mechanical checks per fact, not a separate mechanism — atomic rejection with a `rejected_facts` array identifying every failing entry, never partial-commit.
- [ ] T023 [P] Implement `find_entities` (prefix/attribute/attribute-value filters, at least one filter required per FR-009 — an unfiltered call would be a full-log scan).
- [ ] T024 [P] Implement `describe_schema`, including `max_provenance_class` per attribute and `caller_channel_max_provenance_class` for the calling identity — both added so an agent can predict FR-014's conditional `source_span` requirement before attempting a call, not discover it only via rejection.
- [ ] T025 [P] Implement `idempotency_key` handling on `assert_fact`/`assert_facts`: a retried call with the same key returns the original `transaction_id` instead of creating a new transaction.
- [ ] T026 Fix quickstart.md's stale Prerequisites section: it still says `cargo build --workspace` and carries a note to "update once the dune-workspace conversion (ADR-0021) happens" — that conversion already happened and plan.md was already re-planned for OCaml this session, so this note is now overdue, not forward-looking. Replace with the real build/run steps (`dune build`; `npm install && npm run build` in `shim/gantry-mcp/`; point an MCP client at the shim, which spawns `bin/mcp` itself) and update the example calls to reflect FR-012/013/014 (attribute-schema rejection, provenance-class downgrade, `source_span`) added after quickstart.md was last written.
- [ ] T027 [P] `dune test` property tests in `lib/factlog` for the append-only/time-travel invariants (never-mutate; `get_as_of` correctness) per plan.md's Testing section.
- [ ] T028 [P] Contract tests in `lib/mcp` against `contracts/mcp-wire.md`'s envelope and `contracts/mcp-tools.md`'s per-tool shapes, for all 8 tools.
- [ ] T029 [P] `node --test` tests in `shim/gantry-mcp/tests/` confirming pure envelope pass-through (no payload transformation), per `mcp-wire.md`'s validation rule.
- [ ] T030 Run quickstart.md end to end (Scenarios A, B, C) as final acceptance validation through the real shim + `bin/mcp` stack.

---

## Dependencies & Execution Order

### Phase Dependencies

- **Setup → Foundational**: blocks all user stories.
- **US1 (P1)**: depends on Foundational only.
- **US2 (P2)**: depends on Foundational only — independent of US1, but naturally sequenced after it since quickstart.md Scenario B reuses Scenario A's asserted facts.
- **US3 (P3)**: depends on Foundational (and, per T020, implicitly on US1/US2's implementations already existing, since it's explicitly "no new plumbing" per spec.md).
- **Polish**: depends on US1-US3 for the acceptance run (T030); T022-T029 are otherwise independent of each other and of US1-US3's completion, gated only on Foundational.

### Parallel Opportunities

- T005/T006 in parallel with each other (Foundational) — both depend only on T004's table shapes existing conceptually, not on each other.
- T017 (US2) can start as soon as Foundational completes, in parallel with US1's T013-T015 — different read path, same dependency root.
- T022-T025, T027-T029 (Polish) in parallel with each other and with US1-US3 — all touch different tools/files, gated only on Foundational (T010/T011/T012 existing).

---

## Implementation Strategy

### MVP First

1. Setup → Foundational → **Phase 3 (US1)**.
2. **STOP and run quickstart.md Scenario A for real** — assert/current/as-of through the actual shim + `bin/mcp` stack, not a mocked path. This is the entire grounding promise (spec.md's own "why this priority" for US1); everything else builds on it.

### Incremental Delivery

1. Setup + Foundational → both processes exist and round-trip an envelope.
2. + US1 → real assert/current/as-of (MVP).
3. + US2 → history/provenance, reusing US1's facts.
4. + US3 → confirms the append-only design already delivers correction-without-loss.
5. + Polish → batch assert, discovery tools, idempotency, and the stale quickstart.md fix — none of which block the core grounding promise, all of which make the tool surface actually usable by an agent day one.
