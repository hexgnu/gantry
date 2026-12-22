# Implementation Plan: Telecom Field Compliance — Grounded Evidence Evaluation

**Branch**: `003-telecom-field-compliance` | **Date**: 2026-12-21 | **Spec**: [spec.md](./spec.md)

**Input**: Feature specification from `/specs/003-telecom-field-compliance/spec.md`

**Note on sequencing**: unusually for this repo, real code already exists for this feature — `lib/core/core.ml`, `lib/decide/decide.ml`, and `bin/decide/main.ml` were built by hand earlier in this session, before any speckit planning happened. This plan describes and formalizes what's already built and running, not a different architecture; it also names, explicitly, every place the real code falls short of what the ADRs this feature depends on actually require. Those gaps are not silently assumed solved — see Constitution Check and Known Gaps below.

## Summary

A minimal Decide-stage kernel — `Decide.evaluate : requirement -> evidence -> verdict` — that takes one compliance requirement (a citable clause, either a numeric-threshold check or an evidence-presence check) plus a set of grounded, currency-checked facts for one entity, and returns `Compliant`, `Non_compliant` (with clause + reason), or `Cannot_evaluate` (with reason), every verdict carrying the rule-set version and evaluation timestamp it was computed under. The grounding gate it consumes from (`Core.ground`/`Core.is_current`) is a real GADT phantom-typed state machine, not a runtime convention: `grounded term` and `proof_of_currency` are abstract types (`core.mli`) that only `ground`/`is_current` can produce, so `Decide.evaluate` cannot be called with an ungrounded or stale fact — that's a compile error. A real stdin/stdout-JSON CLI (`bin/decide`) exposes the kernel to non-OCaml callers (today: specs/002's benchmark harness; eventually: an MCP shim per ADR-0020).

## Technical Context

**Language/Version**: OCaml (ADR-0011), dune workspace per ADR-0021. No exception needed — this is exactly the GADT grounding-gate use case ADR-0011 was adopted for.

**Primary Dependencies**: `lib/core` and `lib/decide` have zero dependencies beyond the OCaml stdlib — the kernel itself is pure. `bin/decide` depends on `unix` (timestamps) and `yojson` (the wire format), consistent with ADR-0021's isolation goal (FFI/subprocess concerns stay out of the core libraries).

**Storage**: None. `Decide.evaluate` is stateless — every call takes a complete evidence list from the caller and returns a verdict; nothing is persisted. This is a real, present-tense gap, not a design choice: spec.md's own Assumptions require "a computed verdict MUST persist the exact fact-set snapshot... it was computed from" (replayability under ADR-0022), and User Story 2's re-evaluation story implicitly assumes a job's facts accumulate somewhere a caller can re-fetch from — today that "somewhere" is whatever the caller (e.g. `bin/spike/decide_demo.ml`, or specs/002's benchmark) happens to hold in memory for one process invocation. Both depend on `specs/001-fact-grounding-log` (the fact log), which doesn't exist as running code yet. See Known Gaps.

**Testing**: `dune build` plus two hand-written spike executables (`bin/spike/main.ml`, `bin/spike/decide_demo.ml`) that exercise `ground`/`is_current`/`evaluate` against a fixed set of cases, including two adversarial regression cases (wrong-entity evidence, conflicting evidence for one entity/attribute) added this session. No formal test framework (no `dune runtest`, no property-based testing) exists yet — informal spike demos are the only regression check. This falls short of this project's own testing doctrine (a real pyramid: units at the base, fuzzing where cheap) and is named as a gap, not treated as sufficient long-term.

**Target Platform**: Local developer workstation / CI runner. `bin/decide` is a short-lived subprocess invoked once per evaluation (no daemon), matching ADR-0023's stated rationale for the reasoning-backend's own subprocess-per-call model ("simpler failure semantics... no network-service surface to secure").

**Project Type**: Library (`lib/core`, `lib/decide`) + CLI (`bin/decide`), already scaffolded per ADR-0021's dune workspace layout. No new top-level project type needed.

**Performance Goals**: Not measured; no SLA. A single `evaluate` call is a handful of list lookups and string comparisons over a small (single-digit to low-hundreds) evidence set — not a performance-sensitive path at today's scale.

**Constraints**: The grounding gate's type-level guarantee (an ungrounded/stale/unentitled fact is a compile error, not a runtime check — `core.mli`) MUST hold for any code that calls into `Decide.evaluate`; `-warn-error +8` exhaustiveness discipline applies to every match over `requirement`/`value`/`outcome`; no float in replay-sensitive arithmetic (`Core.decimal`, ADR-0022); never silently coerce or default malformed input (ADR-0014) — `bin/decide`'s entire design is built around failing closed on every field.

**Scale/Scope**: Exactly two requirement kinds exist today (`Min_clearance`, `Required_evidence_present`), compiled directly into `decide.ml` as OCaml variant constructors — there is no data-driven "Compliance Rule Set" loading mechanism yet, because no real rule-set content exists to load (per spec.md's own Assumptions: that content arrives from the design partner's pipeline, "via whatever integration contract gets defined when this feature is planned" — this plan is that point, and the honest answer is the contract isn't defined yet because the content hasn't arrived). See Known Gaps.

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

No project constitution has been ratified yet (same situation as `001-fact-grounding-log`'s and `002-grounding-benchmark`'s plans). Checked against existing ADRs — **this check has real, named gaps, not a clean pass**, because unlike 001/002 (which were planned before any code existed), this feature's code was written first and some of it falls short of ADRs it's supposed to implement:

- **[ADR-0011](../../docs/adr/0011-ocaml-as-primary-language.md) (OCaml, GADT grounding gate)** — satisfied, and for real: `core.mli` makes the gate's invariant a compiler fact, verified by this session's review (grepped for `Fact {`/`Core.Fact`/`Obj.magic` outside `core.ml` — none found; the abstraction has no backdoor).
- **[ADR-0018](../../docs/adr/0018-provenance-class-validity-window.md) (provenance class + validity window)** — satisfied: `Core.provenance`/`Core.validity` exist with exactly the fields this ADR specifies, and `is_current` is the only way to get a `proof_of_currency`.
- **[ADR-0017](../../docs/adr/0017-decide-stage-v2-structural-soundness.md) (mandatory per-rule-set-version structural-soundness check)** — **NOT implemented.** This is the one gate failure that matters most: spec.md's own FR-006 says this check "is mandatory for every rule-set version regardless of [the Solve-integration] gate, since ADR-0017 already requires it unconditionally" — it is not something this feature is allowed to treat as deferred. Today, `rule_set_version` is a free-form string the caller supplies (`bin/decide/main.ml`'s `require_string fields "rule_set_version"`); nothing checks the rule set's own exhaustiveness/non-overlap/non-contradiction, because there is no SAT/SMT query wired through the Solve boundary (that boundary itself — `Core.invoke_backend`, ADR-0019 — doesn't exist). One partial mitigation already holds for free: `decide.ml`'s `evaluate` match over `requirement`'s two constructors is `-warn-error +8`-exhaustive, so OCaml's own compiler already proves "every `requirement` kind is handled" — but that is exhaustiveness over *kinds*, not ADR-0017's exhaustiveness over a rule table's *value domain* (e.g. "every reachable numeric range hits a row"). With only two independent, non-interacting requirement kinds and no multi-row decision table yet, ADR-0017's check is close to vacuous for today's actual content — but it stops being vacuous the moment real multi-row compliance rules are loaded, which is exactly when this gap will bite. See Known Gaps for the plan to close it.
- **[ADR-0019](../../docs/adr/0019-gadt-phase-lattice.md) (four-phase lattice: Ungrounded/Grounded/ReasoningCandidate/DecideApproved)** — **partially implemented.** Only two of four phases exist (`ungrounded`, `grounded`); `ReasoningCandidate` and `DecideApproved` don't exist anywhere in the tree, and neither does `invoke_backend`. `Decide.verdict` is a plain record, not phantom-typed as `DecideApproved` — nothing currently stops a hand-constructed `verdict` record from looking identical to one that went through `evaluate` (OCaml's structural record typing doesn't distinguish them). This is consistent with spec.md's own scope (FR-006/Assumptions explicitly descope the Solve/reasoning-backend integration that `ReasoningCandidate` exists for), so it's not a defect in *this* feature's v1 — but it means `DecideApproved`'s intended guarantee ("Decide's own output is gate-checked the same way grounding is") doesn't yet exist at the type level for `verdict`, only by convention (the same gap `core.mli` just closed for `Fact`, not yet closed here).
- **[ADR-0020](../../docs/adr/0020-mcp-integration-surface.md) (MCP as the primary integration surface)** — **NOT implemented.** `lib/mcp` is an empty stub (per ADR-0021's scaffolding). `bin/decide` is a plain stdin/stdout-JSON CLI, not an MCP tool server. The spec's own framing ("called via the MCP integration surface... from an existing field-compliance application") is not yet realized; today the only real caller is a benchmark harness (specs/002) driving the CLI directly as a subprocess.
- **[ADR-0022](../../docs/adr/0022-ruleset-versioning-deterministic-replay.md) (rule-set version = content hash, deterministic replay)** — **partially implemented.** `rule_set_version`/`evaluated_at` are recorded on every verdict (FR-004/FR-009 are satisfied structurally), but `rule_set_version` is caller-supplied free text, not the SHA-256 hash of compiled rule content this ADR specifies — because there's no compiled rule content to hash yet (see Scale/Scope). The "given the same facts and rule-set version, the decision is identical" guarantee holds today only because there's exactly one hardcoded rule implementation, not because versioning is real.
- **[ADR-0024](../../docs/adr/0024-beachhead-vertical-telecom.md) (telecom beachhead)** — satisfied; this is literally that work.

**Gate decision**: proceed to Phase 0/1 despite the ADR-0017/0020 gaps and ADR-0019/0022 partial gaps, for the same reason spec.md's own User Story priority ordering gives: a correct `evaluate()` is the prerequisite everything else (including the soundness check meaning anything) depends on, and that part is real and verified. The gaps are tracked explicitly below and in Complexity Tracking, not silently treated as closed.

**Post-Phase-1 re-check**: design artifacts (data-model.md, contracts/, quickstart.md) introduce no new dependency or FFI surface — they describe the existing two-library, zero-new-dependency shape and name the same gaps. Gate still passes on the same conditional basis.

## Known Gaps (carried into tasks.md, not re-litigated per-task here)

1. **ADR-0017's structural-soundness check does not exist.** Closing it for real requires real multi-row rule content to check (today's two independent requirement kinds don't have rows that can overlap or contradict) AND a wired `lib/reasoning_backend` boundary (`Core.invoke_backend`, ADR-0019/0023) to run the SAT/SMT query through. Both are prerequisites, not just this feature's work.
2. **No data-driven Compliance Rule Set.** Requirements are OCaml source, not loaded content. Blocked on real partner rule-set content arriving (spec.md's Assumptions).
3. **`rule_set_version` is not a content hash (ADR-0022).** Trivial to fix once #2 exists (hash the loaded content); not worth building the hashing machinery before there's real content to hash.
4. **No MCP surface for Decide (ADR-0020).** `lib/mcp` has since shipped for spec 001's fact-log tools (fronted by `shim/gantry-mcp`), but exposes factlog only — `decide` still has no MCP surface. The right fix, per `specs/001-fact-grounding-log/research.md`'s already-made decision, is a thin TypeScript MCP shim speaking stdio to the agent and a narrow JSON contract to the OCaml binary underneath — the same pattern `bin/decide` already uses for specs/002's benchmark, just fronted by the shim instead of called directly. Shared infrastructure with 001, not duplicated per-feature.
5. **No persistence / no real fact-log integration.** `Decide.evaluate` is stateless; User Story 2's "re-evaluate as new evidence arrives" story is currently proven only by the caller re-assembling and re-passing a full evidence list by hand (`bin/spike/decide_demo.ml`'s regression cases). Real "a job's facts accumulate and a requirement is re-derivable against the latest set" depends on `specs/001-fact-grounding-log` existing.
6. **~~No formal test framework.~~ Closed (2026-12-21).** `dune runtest` now runs real suites: `lib/decide/test` (unit + qcheck property tests over `Decide.evaluate`), `lib/core/test` (decimal unit + qcheck), and cram tests on `bin/decide` (including the stop-work gate). `bin/spike/*.ml` remain hand-run demos, but are no longer the only regression check.
7. **No real historical validation data yet** (SC-001/002/005) — explicitly named as still-open in spec.md's own Assumptions; unchanged by this plan.

## Project Structure

### Documentation (this feature)

```text
specs/003-telecom-field-compliance/
├── plan.md              # This file
├── research.md          # Phase 0 output
├── data-model.md        # Phase 1 output
├── quickstart.md        # Phase 1 output
├── contracts/           # Phase 1 output
└── tasks.md             # Phase 2 output (/speckit-tasks — not yet run)
```

### Source Code (repository root) — already built, described here not re-architected

```text
lib/
├── core/
│   ├── core.ml / core.mli   # Grounding gate: ungrounded/grounded phantom types,
│   │                         # Core.value (Str/Num/Bool tagged, zero-float decimal),
│   │                         # ground/is_current as the only constructors of
│   │                         # grounded term/proof_of_currency (abstract in .mli).
│   └── rule_check.ml         # Earlier, separate spike: can OCaml's own match-
│                              # exhaustiveness substitute for part of ADR-0017's
│                              # job? (See Constitution Check — only partially.)
└── decide/
    ├── decide.ml / decide.mli  # Decide.evaluate: requirement -> evidence -> verdict.
    │                            # evidence = (grounded term * proof_of_currency) list,
    │                            # so an ungrounded/stale fact can't type-check as input.
    │                            # find_value is entity- AND attribute-scoped; conflicting
    │                            # evidence for one (entity, attribute) is Cannot_evaluate,
    │                            # never "first one wins".

bin/
├── decide/
│   └── main.ml      # stdin-JSON -> Decide.evaluate -> stdout-JSON. Fail-closed:
│                      # every required field is validated explicitly; a missing/
│                      # malformed one is a decode error, never a fabricated verdict.
└── spike/
    ├── main.ml          # ground/is_current correctness check against a real compiler.
    └── decide_demo.ml   # End-to-end ground -> is_current -> evaluate demo, including
                           # two adversarial regression cases (wrong entity, conflicting
                           # evidence).
```

**Structure Decision**: No new structure. What's built already matches ADR-0021's dune workspace layout exactly (`lib/core`, `lib/decide`, `bin/decide`, `bin/spike`). Future work this plan names but does not scope into tasks.md yet — `lib/mcp` (ADR-0020), a rule-set-loading module (once real content exists), `lib/reasoning_backend` wiring into `Core.invoke_backend` (ADR-0019/0023) for the structural-soundness check — belongs to those gaps closing, not to a restructuring of what exists now.

## Complexity Tracking

| Violation | Why Needed (proceeding anyway) | Simpler Alternative Rejected Because |
|-----------|------|------|
| ADR-0017's structural-soundness check not implemented | A correct `evaluate()` kernel is the prerequisite for the check to mean anything; building the check now, against two independent requirement kinds with no rows to overlap/contradict, would be checking a near-vacuous property | Stubbing a fake "pass" result — rejected; that's exactly the "silently assumed solved" failure mode this project's whole discipline exists to avoid |
| ADR-0020's MCP surface not implemented | `bin/decide`'s stdin/stdout-JSON CLI already gives every real caller (specs/002's benchmark today) a working integration point; building the MCP shim now, before a second real caller exists, is infrastructure ahead of validated need | Building `lib/mcp` speculatively now — rejected per this session's own standing principle (named explicitly in specs/003's User Story 3: don't build formal-methods/integration infrastructure before a validated need surfaces) |
