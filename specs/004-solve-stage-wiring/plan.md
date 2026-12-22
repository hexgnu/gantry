# Implementation Plan: Solve-Stage Wiring — Rule-Set Soundness + Evidence-Capture Planning

**Branch**: `004-solve-stage-wiring` | **Date**: 2026-12-21 | **Spec**: [spec.md](./spec.md)

**Input**: Feature specification from `/specs/004-solve-stage-wiring/spec.md`

**Note on sequencing**: this plan follows the same discipline 003's did — name every gap between what the referenced ADRs (0005/0017/0023) actually require and what Phase 0 research found is honestly buildable today, rather than asserting a clean pass. Phase 0 surfaced one load-bearing finding that reshapes FR-001's real scope; see Constitution Check below before reading the rest of this plan.

## Summary

Two new, real capabilities wired through the existing-but-unused `lib/reasoning_backend` (ADR-0023) Clingo adapter: (1) a structural-soundness check over a caller-declared set of `Decide.requirement` instances for one `rule_set_version` — catching duplicate clause IDs with inconsistent parameters and two requirements whose attribute scopes overlap with incompatible logic — gating whether that version may ever produce a verdict (ADR-0017); and (2) a minimum-cost evidence-capture plan over a caller-supplied set of currently-open (fact-missing) requirements, recognizing when two open requirements resolve to the identical `(entity, attribute)` and therefore settle together. Both are real ASP programs solved by the real `clingo` binary via `Reasoning_backend.run_clingo`, not a new synthetic benchmark — the existing subprocess/JSON-parsing plumbing from `bin/spike/reasoning_demo.ml` is reused unchanged; what's new is the fact-translation layer feeding it and the two `.lp` rule programs themselves.

## Technical Context

**Language/Version**: OCaml, same dune workspace (ADR-0021). No new language.

**Primary Dependencies**: `lib/decide` gains a dependency on `lib/reasoning_backend` (currently zero dependency beyond `core`) for the new `lib/decide/solve.ml` module. `lib/reasoning_backend` itself gains no new external dependency — `Reasoning_backend.run_clingo` is reused exactly as it exists today (`program_file:string -> timeout_s:int -> status`); this feature does not change its signature or subprocess logic.

**Storage**: None new. Both capabilities are pure, stateless computations over caller-supplied data (a declared rule set for soundness-checking; a declared open-requirement set for planning) — nothing is persisted by this feature. Caching a rule-set version's soundness result (FR-002) is a caller/caching-layer concern above this library, not something `lib/decide`/`lib/reasoning_backend` implement themselves (see Known Gaps — this feature provides the checkable result, not the cache).

**Testing**: `dune build` + `dune runtest` against real `clingo` invocations (same pattern 002's benchmark now uses against real Ollama models and the real `bin/decide` binary — no mocked solver). Deliberately adversarial test cases mirror spec.md's acceptance scenarios: a rule set with a genuine duplicate-clause contradiction, an open-requirement set with a real shared-fact pair, and a forced timeout/backend-unavailable case (e.g. pointing at a nonexistent clingo binary) to prove FR-009/FR-010's fail-closed behavior isn't just asserted but actually exercised.

**Target Platform**: Same as 003/`reasoning_demo` — local developer workstation / CI runner with `clingo` on `PATH` (already provisioned via `mise`'s GitHub-release backend per the Clingo spike commit).

**Project Type**: Library — extends `lib/decide` (new `solve.ml`/`solve.mli`) and `lib/reasoning_backend` (two new checked-in `.lp` programs). No new top-level library; adding one would be the premature "new library for one new concern" move this project's own stated taste rejects.

**Performance Goals**: Not measured; no SLA. Both are offline/pre-verdict checks (soundness runs once per rule-set version, cached above this layer; planning runs once per caller request for however many open requirements a real job has — low tens, not thousands). `timeout_ms`/`timeout_s` remains mandatory on every Solve call per ADR-0023 — no default, no unbounded wait.

**Constraints**: ADR-0023's wire-contract status taxonomy (`ok | unsat | timeout | backend_error | malformed_response`) is reused as-is — `Reasoning_backend.status`'s five constructors already map onto it 1:1. No float in replay-sensitive arithmetic (ADR-0022) — ASP facts encode `Core.decimal` values as their exact mantissa/scale pair or as the already-exact decimal string, never a converted float. Fail-closed throughout (ADR-0014): a malformed clingo response, a timeout, or a missing `clingo` binary must be a distinct, explicit outcome to the caller, never silently treated as "sound" or "nothing to capture."

**Scale/Scope**: Exactly the two existing `requirement` kinds (`Min_clearance`, `Required_evidence_present`) — this feature adds no new requirement kind. It does add one new concept `lib/decide` does not have today: a **declared rule set** (a caller-supplied list of `requirement` values said to constitute one `rule_set_version`) and a **declared open-requirement set** (a caller-supplied list of requirements known to be currently unsatisfied). Neither is a new DSL or a persisted entity — both are plain lists passed into the two new functions per call, matching `evaluate`'s own existing "caller supplies everything, nothing persisted" shape.

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

No project constitution has been ratified yet (same situation as 001/002/003's plans). Checked against the ADRs this feature exists to implement — **this check has one real, load-bearing finding from Phase 0 research, surfaced here rather than discovered mid-implementation**:

- **[ADR-0017](../../docs/adr/0017-decide-stage-v2-structural-soundness.md) (structural-soundness check)** — **partially achievable as scoped, with a finding that reshapes it.** `decide.ml`'s `evaluate` is a plain OCaml pattern match: for either requirement kind, its branches (`Absent`/`Conflicting`/`Found`-wrong-type/`Found`-numeric-above/`Found`-numeric-below, or the boolean equivalent) are *already* exhaustive and non-overlapping by construction — OCaml's own `-warn-error +8` compiler check proves this today, for free, and a runtime Solve-stage query re-checking the same thing would be provably vacuous: there is no reachable input for which it could ever report a counterexample, because the match itself cannot produce one. Building "the real soundness check" against that surface, as spec.md's clarification literally resolved FR-001 to mean, would ship code that passes by construction and can never catch anything — which this project's own standing practice (don't ship a check with a known-vacuous result; be honest about gaps rather than asserting false conformance) does not allow treating as done. Phase 0 research (below) resolves this by checking soundness over the thing that actually *can* contain an authoring mistake: the **declared rule set** itself — e.g. two requirement declarations sharing a clause ID with different parameters, or two declarations whose attribute scopes overlap with incompatible outcomes for the same reachable evidence. This stays faithful to the spec's own resolved answer (checking against the existing kernel's real constructors, not a new decision-table language) while giving the check something genuinely checkable to do. Flagging this explicitly rather than silently narrowing scope: **you should know this finding before Phase 1 design proceeds on this basis.**
- **[ADR-0023](../../docs/adr/0023-reasoning-backend-wire-contract.md) (reasoning-backend wire contract)** — **partially implemented, named precisely.** The ADR describes a generic JSON *request* envelope written to a backend subprocess's stdin (`{backend, query_kind, facts, program, timeout_ms}`). What exists today (`Reasoning_backend.run_clingo`) does not construct that envelope at all — it invokes `clingo <program_file> --outf=2` directly via argv, with the program read from a file path, not assembled from a generic envelope. The *response* side is faithful: `run_clingo`'s five-constructor `status` type maps 1:1 onto the ADR's `ok | unsat | timeout | backend_error | malformed_response` taxonomy. This feature does not fix the request-envelope gap (that's a separable concern — introducing a real envelope layer for a single in-process OCaml caller, with no actual subprocess boundary between `lib/decide` and `lib/reasoning_backend`, would be ceremony with no caller that needs it yet) — it adds a fact-translation step that writes a combined facts+program temp file for `run_clingo` to read, consistent with how `run_clingo` already works, not a reinterpretation of the ADR's envelope.
- **[ADR-0005](../../docs/adr/0005-solve-stage-asp-smt-dual-backend.md) (ASP for combinatorial choice)** — satisfied: both new checks are finite-domain combinatorial problems (duplicate/overlap detection; minimum-cost set cover) squarely in ASP's stated home turf, dispatched to Clingo per this ADR's own heuristic. No SMT need arises for either capability as scoped.
- **[ADR-0022](../../docs/adr/0022-ruleset-versioning-deterministic-replay.md) (cache soundness result per version, not per evaluation)** — the *result* this feature produces is cacheable per rule-set-version exactly as ADR-0022 (via ADR-0017) requires; the cache itself is explicitly out of scope for this library (see Known Gaps) — `lib/decide`/`lib/reasoning_backend` stay stateless, matching `evaluate`'s own existing shape.

**Gate decision**: proceed to Phase 0/1 on the reshaped-but-faithful reading of FR-001 above. The alternative — building the check against the match-exhaustive kernel as literally as possible — was rejected during Phase 0, not silently, because it would be real code with no real job.

**Post-Phase-1 re-check**: design artifacts (data-model.md, contracts/, quickstart.md) introduce one new dependency edge (`decide` → `reasoning_backend`) and zero new external dependencies. No FFI surface changes. Gate still passes on the same reasoned basis as above.

## Project Structure

### Documentation (this feature)

```text
specs/004-solve-stage-wiring/
├── plan.md              # This file
├── research.md          # Phase 0 output
├── data-model.md        # Phase 1 output
├── quickstart.md        # Phase 1 output
├── contracts/           # Phase 1 output
└── tasks.md             # Phase 2 output (/speckit-tasks — not yet run)
```

### Source Code (repository root) — extends existing libraries, no new top-level project

```text
lib/
├── decide/
│   ├── decide.ml / decide.mli     # Unchanged: evaluate/find_value/classify_diff.
│   ├── solve.ml / solve.mli       # NEW: translates a declared rule set / open-
│   │                                # requirement set into ASP facts, writes the
│   │                                # combined facts+program file, calls
│   │                                # Reasoning_backend.run_clingo, translates the
│   │                                # result back into a soundness/plan result type.
│   └── dune                       # Gains `reasoning_backend` as a library dependency.
└── reasoning_backend/
    ├── reasoning_backend.ml        # Unchanged: run_clingo/status/describe.
    └── decide/
        ├── soundness.lp            # NEW: static ASP rules for duplicate-clause-ID
        │                            # and overlapping-scope contradiction detection.
        └── evidence_plan.lp        # NEW: static ASP rules for minimum-cost
                                     # evidence-capture set-cover planning.

bin/
└── spike/
    └── decide_solve_demo.ml        # NEW: hand-run demo analogous to decide_demo.ml,
                                     # exercising both new lib/decide/solve.ml entry
                                     # points against real clingo, before any CLI/MCP
                                     # surface wraps them (no caller needs that yet).
```

**Structure Decision**: extend the two existing libraries (`decide`, `reasoning_backend`) in place; no new library, no new binary beyond one spike demo matching the project's established "prove it against something real before wrapping a CLI/MCP surface around it" sequencing (`reasoning_demo.ml`, `decide_demo.ml`). A `bin/decide`/MCP-facing surface for these two capabilities is deliberately not part of this feature — see Known Gaps.

## Known Gaps (carried into tasks.md, not re-litigated per-task here)

1. **No cache for the soundness result (ADR-0022).** This feature returns a soundness result for a given declared rule set; persisting it keyed by `rule_set_version` so it's genuinely checked once, not once per call, is a caller-side concern (`bin/decide` or whatever eventually calls this) — not built here, because there's no real caller yet to size the cache's actual shape against (in-memory table? a file? `lib/factlog`?). Named, not deferred silently.
2. **No `bin/decide`/MCP surface exposes either capability yet.** Both ship as library functions exercised by a spike demo and `dune runtest`, consistent with how `decide.ml`/`reasoning_backend.ml` themselves shipped before any CLI wrapped them. Wiring a real caller (fieldos's Navigator, or `bin/decide` itself) is explicitly the next piece of work this spec does not do — see the conversation that scoped this spec: that step is sequenced after this one, and after resolving which org/repo boundary it crosses.
3. **The declared-rule-set/open-requirement-set representations are new, minimal, and only as general as this feature's two use cases need.** They are not GSL, not a decision-table authoring format, and not meant to be — building a general rule-authoring language before 2-3 real rule sets have been hand-ported through the existing kernel (this feature is the second rule-set-shaped workload after 003's telecom clearance checks, not the third) remains deliberately out of scope.
4. **Weighted evidence-capture cost is deferred** (spec.md's own Assumptions) — this feature minimizes capture *count*, not a cost-weighted objective. Revisit only if a real workload shows uniform cost insufficient.

## Complexity Tracking

*No Constitution Check violations require justification — the one real finding above is a scope correction to FR-001's resolved reading, surfaced and reasoned through, not a deviation requiring a tracked exception.*
