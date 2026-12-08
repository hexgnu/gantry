# Gantry Pipeline Specification (v0 draft)

Status: draft, pre-implementation. This is the ground-truth document for
the Fact/Term IR and the four stage lowerings referenced by ADR-0003
through ADR-0007. Keep it current as the design evolves — code should
follow this spec, and when code and spec disagree, that disagreement is a
bug in one of them, not a tiebreak to resolve silently.

## 1. Goal

One declarative specification (GSL — Gantry Specification Language)
compiles to four pipeline stages:

```
   GSL source
       |
   [gantry-lang: parse + typecheck]
       |
   Fact/Term IR  (§3)
       |
   +---------+---------+---------+---------+
   |  INFER  |  SOLVE  | DECIDE  |  PROVE  |
   | Datalog | ASP/SMT | Policy  |  Lean4  |
   +---------+---------+---------+---------+
       |         |          |         |
    facts    model/      decision + proof
             assignment  trace      certificate
```

Each stage consumes the prior stage's output as additional context. A
pipeline run can stop early (Infer-only, Infer+Solve, ...); the flagship
experience runs all four and emits a certificate.

## 2. GSL surface syntax sketch

Four block kinds. This is illustrative syntax, not finalized grammar —
expect this section to churn fastest as real example programs are written.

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

// --- PROVE: invariant the decision must certifiably satisfy ---
invariant NoApprovalWithoutActivePolicy:
    forall claim_id.
      ClaimRouting(claim_id).route == "auto_approve"
      -> ActivePolicyClaim(claim_id).
```

## 3. Fact/Term IR

The shared IR is the single riskiest bet in the architecture (ADR-0003) —
it must round-trip losslessly (or with explicit, surfaced loss) between:

- **Horn-clause facts/rules** (Infer): `Relation(args...) :- Body.`
- **ASP programs** (Solve/discrete): facts + rules + choice rules + weak
  constraints (preferences), stable-model semantics.
- **SMT-LIB2 terms** (Solve/theory): sorted first-order terms over
  arithmetic/array/bitvector theories.
- **Decision tables** (Decide): ordered rows over typed input columns with
  a hit policy (Unique/First/Priority/Collect), per ADR-0006.
- **Lean 4 propositions** (Prove): dependently-typed terms suitable for
  elaboration and tactic-based proof search.

v0 IR shape (sketch, not final):

```
Term    ::= Var(name, Sort)
          | Const(value, Sort)
          | App(FnSymbol, Term*)

Sort    ::= Bool | Int | Decimal | Str | Enum(name) | Relation(Sort*)

Atom    ::= Relation(name, Term*)

Rule    ::= Head: Atom  <-  Body: Atom*           // Horn clause, stratified negation only (ADR-0004)

ChoiceRule ::= Head: {Atom..}  <-  Body: Atom*,  Prefer: Term?   // ASP-only extension

Obligation ::= Prove(Proposition, Context: Fact*, Decision: DecideResult)
```

Translation notes:
- **Infer -> IR**: direct; facts/rules ARE Horn clauses over Atoms.
- **IR -> Solve/ASP**: Horn clauses + `ChoiceRule` extension map directly
  to Clingo's input language; `optimize` blocks become weak constraints.
- **IR -> Solve/SMT**: `constraint` blocks with arithmetic/theory Terms
  lower to SMT-LIB2 assertions; dispatch per ADR-0005 (finite/discrete
  choice -> ASP, theory-laden arithmetic -> SMT; explicit hints override).
- **IR -> Decide**: `policy` blocks are *not* further lowered through
  Horn-clause semantics — they're interpreted directly by the native
  decision-table engine (ADR-0006) against the fact context Infer/Solve
  produced, because hit-policy semantics (Priority, Collect) don't have a
  clean Horn-clause encoding without losing the "which row fired" trace
  requirement.
- **IR -> Prove**: `invariant`/`theorem` blocks plus the Decide-stage
  decision + firing trace become a Lean 4 proposition; the trace is passed
  as proof context (hypotheses), not just metadata, so tactics can use it.

## 4. Execution trace requirement

Every stage must emit, alongside its primary output, a structured trace
sufficient to answer "why did this happen":
- Infer: which base facts + rule firings derived each fact (provenance).
- Solve: the model/assignment found, or the unsat core if infeasible.
- Decide: which row(s) fired, in what order, against what input values.
- Prove: the proof term/certificate, or an explicit `unresolved` status
  with the obligation that couldn't be discharged (ADR-0007) — never a
  silent skip.

This is a correctness/product requirement, not optional telemetry — see
ADR-0003 and ADR-0006 consequences.

## 5. Worked example — insurance claim routing (ADR-0010 beachhead)

The GSL sketch in §2 *is* the worked example: a P&C claims-routing
decision that (a) derives `HighValueClaim`/`ActivePolicyClaim` facts from
raw claim/policy data (Infer), (b) checks the claim amount against the
policy's coverage limit via SMT and assigns an adjuster via ASP
choice+preference (Solve), (c) routes the claim to
auto-approve/manual-review/deny via a priority decision table (Decide),
and (d) certifies the invariant "no claim is auto-approved against an
inactive policy" (Prove) — directly answering the kind of question a
NAIC-bulletin-driven state insurance regulator would ask of an insurer's
AI-assisted claims process.

Next concrete step: turn this sketch into a parseable example under
`/examples/insurance_claim_routing.gsl` once `gantry-lang`'s grammar is
implemented enough to accept it (tracked as implementation work, not a
spec question).
