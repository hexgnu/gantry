# Gantry Pipeline Specification (v0 draft)

Status: draft, partially implemented. `lib/core` implements the
grounding gate (2 of 4 lattice phases, see §3 note), `lib/decide` a
minimal Decide kernel ([specs/003](../../specs/003-telecom-field-compliance/spec.md)), `lib/factlog`/`lib/mcp` the fact log
([specs/001](../../specs/001-fact-grounding-log/spec.md)); the GSL frontend and Solve wiring do not exist yet. This is
the ground-truth document for
the Fact/Term IR and the stage lowerings, governed by
[ADR-0016](../adr/0016-unified-pipeline-dsl-v2.md) (supersedes ADR-0003),
[ADR-0017](../adr/0017-decide-stage-v2-structural-soundness.md)
(supersedes ADR-0006), ADR-0004/0005 (Infer/Solve technology choices,
amended per ADR-0013), [ADR-0011](../adr/0011-ocaml-as-primary-language.md)
(OCaml, GADT-indexed grounding gate), [ADR-0012](../adr/0012-drop-prove-lean4-stage.md)
(Prove/Lean4 dropped from v1, see §1 and §3 below for what replaced it),
[ADR-0013](../adr/0013-reasoning-agent-pluggable-backend.md) (Solve/
reasoning backend is a pluggable, shelled-out boundary, not a fixed owned
engine), [ADR-0018](../adr/0018-provenance-class-validity-window.md)
(provenance-class/validity-window representation),
[ADR-0019](../adr/0019-gadt-phase-lattice.md) (the full 4-phase lattice,
authoritative over this document's §3 sketch where they differ), and
[ADR-0022](../adr/0022-ruleset-versioning-deterministic-replay.md)
(rule-set versioning and the precise "deterministic replay" guarantee).
Keep it current as the design evolves: code should follow this spec,
and when code and spec disagree, that disagreement is a bug in one of
them, not a tiebreak to resolve silently.

## 1. Goal

One declarative specification (GSL, Gantry Specification Language)
compiles to three owned pipeline stages plus a pluggable reasoning
boundary:

```
   GSL source
       |
   [gantry-lang: parse + typecheck]
       |
   Fact/Term IR  (§3): GADT-indexed grounding gate (ADR-0011)
       |
   +---------+---------------------------+---------+
   |  INFER  |   SOLVE / reason           | DECIDE  |
   | typed   |   (pluggable, shelled out  | Policy  |
   | ground- |   per ADR-0013: Clingo/Z3  | table + |
   | ing gate|   today, maybe an LLM      | struct. |
   |         |   agent later)             | checks  |
   +---------+---------------------------+---------+
       |                |                     |
    grounded        candidate result,      decision +
    facts           re-gated on re-entry   execution trace,
                                           replayable (ADR-0012)
```

Each stage consumes the prior stage's output as additional context. A
pipeline run can stop early (Infer-only, Infer+Solve, ...); the flagship
v1 experience runs Infer+Decide (optionally +Solve) and emits a
deterministic, replayable decision trace, not a proof certificate. A
prior fourth stage (Prove, via Lean 4) was dropped from v1 entirely; see
ADR-0012 for why a machine-checked proof didn't deliver the trust claim it
was meant to, and what replaced it (deterministic replay + structural
soundness of the rule set, both described in §3-§4 below).

## 2. GSL surface syntax sketch

Three block kinds for v1 (`fact`/`rule`, `constraint`/`optimize`,
`policy`/`decision`). A fourth kind (`invariant`/`theorem`, lowering to
Lean 4 propositions) is deferred to v1.1+/v2 per ADR-0012 and not part of
v1's grammar, shown struck through below for continuity with the
pre-ADR-0012 sketch, not as something to implement now. This is
illustrative syntax, not finalized grammar: expect this section to churn
fastest as real example programs are written.

```gsl
// --- INFER: facts + Horn-clause rules -> derived facts ---
fact Claim(claim_id: Str, policy_id: Str, amount: Decimal, loss_type: Str)
fact Policy(policy_id: Str, state: Str, coverage_limit: Decimal, status: Str)

rule HighValueClaim(claim_id) :-
    Claim(claim_id, _, amount, _),
    amount > 50000.

rule ActivePolicyClaim(claim_id, policy_id) :-
    Claim(claim_id, policy_id, _, _),
    Policy(policy_id, _, _, "active").

// --- SOLVE: constraints/optimization over derived facts ---
constraint WithinCoverageLimit(claim_id) :-
    Claim(claim_id, policy_id, amount, _),
    Policy(policy_id, _, limit, _),
    amount <= limit.                      // SMT: arithmetic bound -> Z3

optimize AssignAdjuster(claim_id, adjuster_id) :-
    choice adjuster_id in licensed_adjusters(claim_id),
    prefer specialty_match(claim_id, adjuster_id).  // ASP: discrete choice+preference -> Clingo

// --- DECIDE: policy/decision table -> routing decision ---
policy ClaimRouting {
  hit_policy: Priority
  input:  HighValueClaim, WithinCoverageLimit, ActivePolicyClaim
  output: route

  row 1: HighValueClaim=true,  WithinCoverageLimit=false            -> route = "deny"
  row 2: HighValueClaim=true,  WithinCoverageLimit=true             -> route = "manual_review"
  row 3: HighValueClaim=false, WithinCoverageLimit=true,
         ActivePolicyClaim=true                                     -> route = "auto_approve"
  row 4: default                                                    -> route = "manual_review"
}
```

A deferred v1.1+/v2 block kind would express the same invariant this
example's dropped Prove stage used to certify: not implemented, not part
of v1's grammar, kept here only as a pointer to what ADR-0012 replaced:

```gsl
// --- DEFERRED (v1.1+): invariant, previously certified via Lean4/Prove ---
invariant NoApprovalWithoutActivePolicy:
    forall claim_id.
      ClaimRouting(claim_id).route == "auto_approve"
      -> ActivePolicyClaim(claim_id).
```

In v1, this same property is instead checked as a structural-soundness
SAT/SMT query over the `ClaimRouting` table itself (non-overlap/non-
contradiction of its rows), once per rule-set version via the Solve
boundary (see ADR-0012 §"Decision" and §4 below) rather than proved per
decision via Lean4.

## 3. Fact/Term IR

The shared IR is the single riskiest bet in the architecture (ADR-0003):
it must round-trip losslessly (or with explicit, surfaced loss) between:

- **Horn-clause facts/rules** (Infer): `Relation(args...) :- Body.`
- **ASP programs** (Solve/discrete): facts + rules + choice rules + weak
  constraints (preferences), stable-model semantics.
- **SMT-LIB2 terms** (Solve/theory): sorted first-order terms over
  arithmetic/array/bitvector theories.
- **Decision tables** (Decide): ordered rows over typed input columns with
  a hit policy (Unique/First/Priority/Collect), per ADR-0017 (supersedes
  ADR-0006).

A Lean 4 proposition target previously existed here for the dropped Prove
stage; removed per ADR-0012. The IR's trust-bearing job for v1 is the
grounding gate below, not a proof target.

v0 IR shape (sketch, not final: GADT-indexed per ADR-0011; this sketch
shows the logical shape of the three phases, not OCaml syntax):

```
Term[phase]  ::= Var(name, Sort)
               | Const(value, Sort)
               | App(FnSymbol, Term[phase]*)

Sort    ::= Bool | Int | Decimal | Str | Enum(name) | Relation(Sort*)

Atom    ::= Relation(name, Term[phase]*)

Rule    ::= Head: Atom  <-  Body: Atom*           // Horn clause, stratified negation only (ADR-0004)

ChoiceRule ::= Head: {Atom..}  <-  Body: Atom*,  Prefer: Term[phase]?   // ASP-only extension

// Phases, per ADR-0011/ADR-0019 (4 phases, not 3: ReasoningCandidate is
// a required distinct phase for a reasoning backend's untrusted output,
// see ADR-0019). A term can only become `Grounded` by passing through
// `ground()`, and only become `DecideApproved` by passing through the
// Decide-stage's checking function. Not a convention; a type.
Phase       ::= Ungrounded | Grounded | ReasoningCandidate | DecideApproved
// Implementation status (2026-12-21): 2 of 4 implemented: lib/core has
// `ungrounded`/`grounded` (with `ground`/`is_current` as the only
// constructors); ReasoningCandidate/DecideApproved are not types yet.

Provenance  ::= { asserted_by: CallerId, asserted_at: Timestamp,
                   provenance_class: Measured | Attested | Derived | LlmExtracted,
                   supersedes: FactId? }

// Required per ADR-0012: grounding is not just "has a value," it's
// "has a value AND is still fresh enough to trust." Full representation
// and staleness-check semantics are owned by ADR-0018, formalized further
// by ADR-0019.
Validity    ::= { asof: Timestamp, valid_until: Timestamp? }

// Per ADR-0019: ground() can fail (GroundingFailure, routed to human
// review per ADR-0014): this is not an unconditional constructor.
ground      : Term[Ungrounded] -> Provenance -> Validity -> Result<Term[Grounded], GroundingFailure>
```

Translation notes:
- **Infer -> IR**: raw/LLM-extracted input produces `Term[Ungrounded]`;
  facts/rules ARE Horn clauses over Atoms. A candidate only becomes
  `Term[Grounded]` by passing through `Ground()` with a real `Provenance`
  and `Validity` attached: a failure to do so (missing field, value
  outside an `Enum`'s declared set, unresolved conflict between two
  candidate facts) is routed to human review per ADR-0014, never silently
  coerced or retried-until-parseable.
- **IR -> Solve/ASP**: Horn clauses + `ChoiceRule` extension map directly
  to Clingo's input language; `optimize` blocks become weak constraints.
  Per ADR-0013, this (and any future reasoning backend) is a shelled-out
  boundary: it receives `Term[Grounded]` and its candidate result must
  re-enter through `Term[DecideApproved]`'s checking function before
  anything downstream trusts it.
- **IR -> Solve/SMT**: `constraint` blocks with arithmetic/theory Terms
  lower to SMT-LIB2 assertions; dispatch per ADR-0005 (finite/discrete
  choice -> ASP, theory-laden arithmetic -> SMT; explicit hints override).
- **IR -> Decide**: `policy` blocks are *not* further lowered through
  Horn-clause semantics: they're interpreted directly by the native
  decision-table engine (ADR-0006, superseded by ADR-0017) against the fact context Infer/Solve
  produced, because hit-policy semantics (Priority, Collect) don't have a
  clean Horn-clause encoding without losing the "which row fired" trace
  requirement. Per ADR-0012, the table itself is additionally checked once
  per version for exhaustiveness/non-overlap/non-contradiction via the
  Solve boundary: this check, not a per-decision proof, is what makes a
  `Term[DecideApproved]` result trustworthy.

## 4. Execution trace requirement

Every stage must emit, alongside its primary output, a structured trace
sufficient to answer "why did this happen":
- Infer: which base facts + rule firings derived each fact (provenance),
  plus `Validity`/`provenance_class` per ADR-0012/ADR-0018, and any
  grounding failure routed to human review per ADR-0014, never a silent
  coercion or retry-until-parseable.
- Solve/reason: the model/assignment found, or the unsat core if
  infeasible, from whatever backend is plugged in behind ADR-0013's
  boundary.
- Decide: which row(s) fired, in what order, against what input values,
  plus the rule-set version's structural-soundness check result
  (exhaustive/non-overlapping/non-contradictory, per ADR-0012): this,
  not a proof certificate, is what a reviewer checks for trust.

A fourth bullet (Prove: proof term/certificate or `unresolved` status) was
dropped along with the Prove stage itself: see ADR-0012. "Deterministic
replay" (re-execute against the same facts and rule-set version, get the
same row firing(s) and output value(s): see ADR-0022 for why this is a
decision-output-level guarantee, not a literal byte-level "bit-identical"
one) is the v1 replacement for what a proof certificate was meant to
guarantee; the rule-set versioning scheme this depends on is specified in
ADR-0022.

This is a correctness/product requirement, not optional telemetry: see
ADR-0016, ADR-0017, and ADR-0012 consequences.

## 5. Worked example: insurance claim routing (ADR-0010 beachhead)

The GSL sketch in §2 *is* the worked example: a P&C claims-routing
decision that (a) derives `HighValueClaim`/`ActivePolicyClaim` facts from
raw claim/policy data (Infer), (b) checks the claim amount against the
policy's coverage limit via SMT and assigns an adjuster via ASP
choice+preference (Solve), and (c) routes the claim to
auto-approve/manual-review/deny via a priority decision table (Decide),
whose rule set is itself checked, once per version, for the property "no
claim is auto-approved against an inactive policy" via the §4
structural-soundness check, in place of the dropped per-decision Lean4
certificate (ADR-0012), directly answering the kind of question a
NAIC-bulletin-driven state insurance regulator would ask of an insurer's
AI-assisted claims process. (The insurance framing is inherited from
ADR-0010, which has since been superseded: the beachhead is telecom field
compliance per ADR-0024, and the first shipped Decide kernel
([specs/003](../../specs/003-telecom-field-compliance/spec.md)) is telecom-shaped. This worked example is kept as the GSL
illustration it always was, not current vertical targeting.)

The sketch exists on disk as `examples/insurance_claim_routing.gsl`,
still illustrative only: `gantry-lang`'s grammar is unimplemented, so
no `.gsl` file is parseable yet (tracked as implementation work, not a
spec question).
