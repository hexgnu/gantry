# ADR-0017: Decide Stage v2 — Native Policy Engine + Mandatory Structural-Soundness Check

## Status
Accepted — Supersedes [ADR-0006](0006-decide-stage-native-policy-engine.md);
Amended by [ADR-0022](0022-ruleset-versioning-deterministic-replay.md)
(closes this ADR's own open question below: the check is cached per
rule-set-version hash, not re-run on every deploy)

Implementation status (2026-12-21): unimplemented. `lib/decide` today is
two hardcoded requirement kinds with exhaustive variant matching
(`-warn-error`), not a decision-table engine; no structural-soundness
check (exhaustiveness/non-overlap/non-contradiction) runs anywhere, and
`Decide.evaluate` takes a free-form `rule_set_version` string label, not
a checked version (see ADR-0022's own implementation-status note).

## Context
[ADR-0006](0006-decide-stage-native-policy-engine.md) committed to a
native decision-table engine (DMN semantics, GSL syntax) with per-decision
execution traces as its whole trust story — reasonable at the time, but
written before [ADR-0012](0012-drop-prove-lean4-stage.md) dropped the
Prove stage and specifically reassigned Decide a new, load-bearing job:
since there's no longer a per-decision Lean4 certificate, "grounded and
provable" for v1 depends on Decide's rule set being checked for
**exhaustiveness, non-overlap, and non-contradiction** as a structural
property of the table itself, verified once per rule-set version via a
SAT/SMT query through the Solve boundary ([ADR-0013](0013-reasoning-agent-pluggable-backend.md)).
ADR-0006 as written has no Solve dependency at all and doesn't mention
this check — it's not a detail that can be added as a note; it's the
thing that makes a `Term[DecideApproved]` result ([ADR-0011](0011-ocaml-as-primary-language.md))
trustworthy in the absence of a prover. That's a core-decision change,
not an amendment, so per [ADR-0015](0015-amended-by-status-value.md) it
gets a full supersession.

Separately, ADR-0006 also predates the OCaml switch ("Build a native Rust
decision-table engine," citing the now-superseded ADR-0002) — folded into
this rewrite rather than given a separate language note, since the
structural-soundness addition touches the same Decision section anyway.

## Decision
Build a native OCaml decision-table engine implementing DMN's core
semantics (decision tables, standard hit policies: Unique, First,
Priority, Collect) as the execution model for GSL's `policy`/`decision`
blocks (per [ADR-0016](0016-unified-pipeline-dsl-v2.md)), authored in
GSL's own concrete syntax. Unchanged from ADR-0006: the engine consumes
Infer-stage facts and Solve-stage/reasoning-backend results as its
evaluation context, and must produce, for every decision, a full
execution trace (which rows/rules fired, in what order, against what
input values) — now in service of deterministic replay (ADR-0012) rather
than Prove-stage proof-obligation construction.

**New, non-negotiable per ADR-0012/0013**: a rule set's own structural
soundness is checked once per version, not once per decision, via a
SAT/SMT query through the Solve boundary:
- **Exhaustiveness** — every reachable combination of input values hits
  at least one row (or the table's declared `default`).
- **Non-overlap** — for hit policies that require a single winner
  (`Unique`), no two rows can both fire on the same input.
- **Non-contradiction** — no two rows that can both fire (under
  `Priority`/`Collect`) produce outputs that violate a stated property of
  the rule set (e.g. the kind of invariant the dropped Prove stage used
  to certify per-decision — see `docs/spec/pipeline-spec.md` §2 for the
  worked example of this check replacing a Lean4 obligation).

This check's result — which version of the rule set, pass/fail, and the
counterexample input if it fails — is part of the mandatory trace output,
required for *every* evaluation under that rule-set version, not just at
authoring time. A `Term[DecideApproved]` result cannot be constructed
under a rule-set version that hasn't passed this check.

We do not adopt DMN's FEEL expression language verbatim; GSL's own
expression syntax is used inside decision-table cells, kept close to FEEL
semantics where there's no reason to diverge — unchanged from ADR-0006.

## Consequences
- This is a from-scratch build, same cost profile as ADR-0006 described,
  plus a new dependency on the Solve boundary (ADR-0013) that ADR-0006
  didn't have — Decide can no longer ship or be tested fully standalone;
  it needs at least a minimal SAT/SMT check path available.
- Picking DMN semantics still buys faster trust with compliance-side
  buyers (unchanged from ADR-0006).
- Full execution traces remain mandatory, non-negotiable output, now
  explicitly including the structural-soundness check result — test
  coverage for trace completeness must include this, not just row-firing
  traces.
- When does the structural-soundness check run? Compile-time (every
  `gantry-lang` build of a changed rule set) at minimum; resolved by
  ADR-0022, not deploy-time re-running — the check is cached per
  rule-set-version content hash and looked up, not recomputed, on
  subsequent use of the same version.
- ADR-0006 remains on disk, unedited, as historical record — see its own
  Status line pointing here.
