# Phase 0 Research: Telecom Field Compliance — Grounded Evidence Evaluation

Unlike 001/002, most of this feature's hard technology decisions were already made and implemented before this planning pass — this file documents them as decisions (with rationale and alternatives), the same as any other Phase 0 research, rather than treating them as settled facts needing no justification.

## Language and dependency footprint

**Decision**: Pure OCaml, zero dependencies in `lib/core`/`lib/decide`; `unix`+`yojson` only in `bin/decide`.

**Rationale**: `lib/core`/`lib/decide` are exactly ADR-0011's GADT-grounding-gate use case — no FFI, no subprocess, nothing that needs isolating per ADR-0021. Keeping the kernel dependency-free means it stays fast to iterate on and easy to reason about; the JSON/timestamp concerns belong only to the process boundary (`bin/decide`), which is the one place ADR-0021 expects wire-format concerns to live.

**Alternatives considered**: Giving `lib/decide` its own JSON (de)serialization — rejected; that would pull `yojson` into a library that has no other reason to depend on anything, purely to serve one caller (`bin/decide`) that already owns the wire format correctly.

## Grounding gate abstraction mechanism

**Decision**: `core.mli` hides `Fact`'s GADT constructor and `proof_of_currency`'s representation; `ground`/`is_current` are the only functions that can produce either.

**Rationale**: Without an `.mli`, OCaml exposes every constructor and field by default — "the only way to get a grounded term is `ground`" was, until this session's second review pass, a comment, not a compiler fact. A caller could `Fact {...}` directly or hand-construct a `proof_of_currency` record with an arbitrary `checked_at`, defeating the entire point of the grounding gate. Hiding both in the `.mli` and exposing only smart constructors (`ground`, `is_current`) plus accessors (`fact_entity`/`fact_attribute`/`fact_value`) closes that gap for real, verified this session by grepping for `Fact {`/`Obj.magic` outside `core.ml` (none found).

**Alternatives considered**: A runtime assertion/convention documented in a comment — this was the prior state, and it's exactly the failure mode ADR-0014's whole philosophy (fail at the type level, not by discipline) argues against.

## Decimal representation for exact arithmetic

**Decision**: `Core.decimal = { mantissa : int; scale : int }` (value = mantissa × 10⁻ˢᶜᵃˡᵉ), built on plain `int`, with `decimal_of_string`/`decimal_compare`/`string_of_decimal` as the only operations — no addition, no multiplication, no rounding modes.

**Rationale**: ADR-0022 requires replay-sensitive arithmetic to use exact sorts, never float, because float comparison/rounding isn't guaranteed identical across toolchains. `Decide.evaluate`'s one real numeric use case (comparing a measured clearance against a threshold) needs exactly one operation — comparison — so the type only implements that, rather than building a general arbitrary-precision decimal library speculatively. A cross-spec review this session confirmed this scope is correct ("leave it as is; don't add general arithmetic until a second real use case needs it").

**Alternatives considered**: `float` — rejected per ADR-0022. A general-purpose decimal/bignum library dependency — rejected as solving a more general problem than the one real use case needs; revisit if a second numeric requirement kind needs actual arithmetic (not just comparison).

## Requirement representation: compiled OCaml vs. data-driven rules

**Decision**: For v1, `Decide.requirement`'s two kinds (`Min_clearance`, `Required_evidence_present`) are OCaml variant constructors, compiled directly into `decide.ml` — not rows loaded from an external rule-set file/table at runtime.

**Rationale**: No real compliance rule-set content exists yet to load (spec.md's own Assumptions: that content arrives from the design partner's pipeline, and the integration contract for it isn't defined yet because the content hasn't arrived). Building a generic rule-loading/decision-table engine now, against zero real rows, would be exactly the kind of speculative infrastructure this session's own standing principle argues against (per spec 003's User Story 3 reasoning: don't build formal-methods infrastructure before a validated need). The two hardcoded kinds are "structurally representative of a facility-inspection standard... NOT any specific partner's confidential document content" (per `decide.ml`'s own header comment) — a stand-in proving the kernel's shape works, not a commitment to this being the final content model.

**Alternatives considered**: Building a GSL-authored decision-table loader now (per ADR-0016/0017's long-term vision) — rejected; premature without real rule content. A generic key-value rule config format as a middle ground — rejected as solving an unvalidated problem (nobody has specified what real rule content actually needs to express yet beyond the two kinds already built).

## Structural-soundness check (ADR-0017) — deferred, not stubbed

**Decision**: Do not implement, fake, or stub a structural-soundness result. Leave it absent and named as a gap (see plan.md's Constitution Check / Known Gaps) until both (a) real multi-row rule content exists to check (today's two independent requirement kinds have no rows that can overlap or contradict, so the check is close to vacuous against them) and (b) `lib/reasoning_backend` is wired into `Core.invoke_backend` (ADR-0019/0023) to actually run a SAT/SMT query through.

**Rationale**: FR-006 states this check is mandatory, unconditionally, regardless of whether the Solve-integration gate (for requirement-scoped choice queries) is met — so this is not a feature this spec is allowed to treat as a nice-to-have. But building it against content with no real rows to check would produce a check that always trivially passes, which is worse than not having one: it would look like a trust guarantee exists when it doesn't. `rule_check.ml`'s earlier, independent spike ("can OCaml's own exhaustiveness checker do ADR-0017's job instead of hand-rolling it as a SAT/SMT query?") answers a related but narrower question — `-warn-error +8` exhaustiveness over `requirement`'s *kinds* is real and already enforced, but ADR-0017's exhaustiveness is over a rule table's *value domain* (numeric ranges, row coverage), a different property that compiler exhaustiveness doesn't substitute for once real multi-row content exists.

**Alternatives considered**: A placeholder check that always returns "sound" — rejected; this is precisely the "grounded and provable" claim ADR-0017 exists to make honest, and faking it would be worse than the current honest absence.

## Process boundary / future MCP integration

**Decision**: `bin/decide` is a short-lived stdin-JSON → stdout-JSON subprocess, one invocation per evaluation — no daemon. When ADR-0020's MCP surface is eventually built, front this same binary with the thin TypeScript MCP shim `specs/001-fact-grounding-log/research.md` already specified for the fact log, rather than inventing a second integration pattern.

**Rationale**: Matches ADR-0023's stated rationale for the reasoning-backend's own subprocess-per-call shape (simpler failure semantics, no network-service surface). Reusing 001's already-decided shim pattern means one piece of non-OCaml integration infrastructure serves both MCP-exposed surfaces (fact log, decide evaluate) instead of two independently-built ones.

**Alternatives considered**: A long-lived OCaml daemon speaking MCP directly — rejected for the same reason 001's research rejected hand-rolling MCP in OCaml: no mature OCaml MCP SDK exists, and a daemon reintroduces process-lifecycle/crash-recovery concerns a stateless per-call subprocess avoids entirely.

## Testing strategy

**Decision**: For now, the two `bin/spike/*.ml` executables remain the only regression check (manually run, output eyeballed). Recommended next step, not yet built: wire them (or their underlying cases) into `dune runtest`, and add property-based tests (e.g. `qcheck`) over `Decide.evaluate`'s boundary cases (exact-equality clearance, conflicting evidence, wrong entity) once a real test framework is adopted.

**Rationale**: This matches the project's own testing doctrine ("real pyramid: units at the base, fuzzing where it's cheap") only partially today — named as a gap rather than claimed as satisfied. The two adversarial regression cases added this session (wrong-entity evidence, conflicting evidence) are real and valuable, but living only in a hand-run demo means nothing currently stops them from silently rotting if `decide.ml` regresses.

**Alternatives considered**: Building a full test suite now — deferred; not blocking for this plan's purpose (documenting what exists), but should be an early `tasks.md` item once that command runs, especially before real historical validation data (SC-001/002/005) arrives and needs a repeatable harness rather than a hand-run demo.
