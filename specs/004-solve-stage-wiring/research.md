# Phase 0 Research: Solve-Stage Wiring

## Decision 1: What does "structural soundness" check, given today's match-exhaustive kernel?

**Decision**: Check soundness over a **declared rule set** — a caller-supplied list of `Decide.requirement` values said to constitute one `rule_set_version` — not over `decide.ml`'s own pattern-match branches.

**Rationale**: `decide.ml`'s `evaluate` match is already exhaustive and non-overlapping by construction (`-warn-error +8` proves it at compile time for every value of `requirement`/`lookup_failure`/`Core.value`). A Solve-stage query re-deriving "is this match exhaustive/non-overlapping" at runtime could never find a counterexample — the compiler already forbids one from existing. The actual, non-vacuous authoring mistake ADR-0017 is written to catch is at the *data* level, not the *code* level: given a list of requirement declarations someone assembled to be "the rule set for version 2026.1," did they (a) declare the same clause ID twice with different parameters (e.g. `"1.1 HVAC clearance"` with `min_feet=5.0` in one entry and `min_feet=6.0` in another), or (b) declare two different clauses whose attribute scope overlaps (same `measured_attribute`/`evidence_kind` on the same `entity`) with incompatible logic? Both are real mistakes a human assembling a rule set can make, and both are exactly the shape of thing ASP/clingo already does well (finite-domain contradiction detection over a small fact base).

**Alternatives considered**:
- Check the match branches themselves (spec.md's literal FR-001 pre-this-finding) — rejected: provably vacuous, as above.
- Build the generic decision-table/hit-policy representation first (option B from the `/speckit-specify` clarification) — rejected there already, for sequencing reasons; this finding doesn't change that answer, since the declared-rule-set-level check doesn't need rows/hit-policies at all, just a list of requirement values.
- Defer the soundness check entirely until real data-driven rule-set content exists (003's plan named this as a known blocker) — rejected: a *declared* rule set (a caller-assembled list, not necessarily backed by a persisted format yet) is enough to make the check real today, without waiting on a rule-authoring pipeline that doesn't exist.

## Decision 2: Fact translation and the combined facts+program file

**Decision**: Add pure translation functions in `lib/decide/solve.ml` that turn a declared rule set / open-requirement set into ASP fact strings (e.g. `requirement("1.1 HVAC clearance", min_clearance, "job_2", "measured_clearance_ft", "5.0").`), write those facts concatenated with the relevant static `.lp` rules file to a temp file, and call `Reasoning_backend.run_clingo ~program_file:<temp file> ~timeout_s` unchanged.

**Rationale**: `run_clingo` already works, is already tested against real NP-hard instances, and takes exactly one `program_file` argument — the simplest integration is "assemble the full program as one file," not modifying `run_clingo`'s signature or subprocess logic. This mirrors `lib/mcp`'s own established pattern: translation logic lives in a thin, separately-testable layer outside the thing being translated to/from.

**Alternatives considered**:
- Add a `~facts` parameter to `run_clingo` itself, writing facts to clingo's stdin separately from the program file — rejected for this feature: clingo's CLI reads its logic program from argv file arguments, not stdin, so this would need `run_clingo` to write a second temp file internally anyway; simpler to assemble one complete program before calling the existing function, with zero changes to a function that's already proven against real solver calls.
- Pass facts as additional `clingo` CLI arguments (`clingo factfile.lp rulesfile.lp --outf=2`, clingo supports multiple file arguments) — a reasonable alternative to single-file concatenation; left as an implementation-time choice in tasks.md, not load-bearing for this spec.

## Decision 3: Decimal values as exact ASP terms

**Decision**: Encode `Core.decimal` values in generated ASP facts as their exact string form (`Core.string_of_decimal`), never a converted OCaml `float`.

**Rationale**: ADR-0022's no-float-in-replay-sensitive-arithmetic rule applies here exactly as it does to `bin/decide`'s/`bin/mcp`'s wire contracts — clingo's own arithmetic over the fact base (where it does any, e.g. comparing thresholds for overlap-with-incompatible-outcome detection) stays over symbolic/string-compared terms in the ASP program's own rules, not a `float` round-trip through OCaml. Where a rule genuinely needs numeric comparison (e.g. "do two declared thresholds for the same scope disagree"), the comparison is written as an ASP rule over the decimal's own exact representation, matching how `Core.decimal_compare` already avoids floats.

**Alternatives considered**: Convert to float for clingo's native arithmetic support — rejected, same reasoning ADR-0022 already settled for every other Gantry wire boundary.

## Decision 4: Evidence-capture equivalence is real identity, not fuzzy matching

**Decision**: Two open requirements settle together in a capture plan only when they resolve to the identical `(entity, attribute)` pair already in the grounded fact model — confirmed already as an Assumption in spec.md (FR-006); restated here because it's the thing that makes this capability simpler to implement than kb_asp_ia's/golden_standards' embedding-based cross-card matching, not harder: no semantic-similarity model, no confidence threshold, no new provenance class for "probably the same thing" is needed for this feature.

**Rationale / Alternatives considered**: see spec.md's Assumptions section — unchanged by Phase 0 research, confirmed still correct after reviewing `lib/factlog`'s actual entity/attribute addressing (no change needed there either; this feature reads the same `(entity, attribute)` identity `Decide.find_value` already keys on).
