# ADR-0019: Full GADT Phase Lattice and Inter-Phase Checking Contracts

## Status
Accepted

Implementation status (2026-12-21): 2 of 4 phases implemented —
`ungrounded`/`grounded` plus `ground`/`is_current` exist in `lib/core`;
`ReasoningCandidate`/`DecideApproved` and `invoke_backend`/`decide` as
specified here do not exist as types/functions yet.

## Context
[ADR-0011](0011-ocaml-as-primary-language.md) sketched three phases
(`Ungrounded`, `Grounded`, `DecideApproved`) to illustrate the grounding-
gate idea. That sketch is incomplete in a way that blocks actually
building `gantry-core`: it has no phase for a reasoning backend's
candidate output (ADR-0013 says that output "must re-enter through the
typed gate" but never named what it re-enters *as*), and no stated
contract for what each checking function requires and produces. Without
this, `gantry-core`'s module signature can't be written.

## Decision
Four phases, not three:

```
Phase ::= Ungrounded | Grounded | ReasoningCandidate | DecideApproved
```

- **`Ungrounded`** — a raw extraction candidate (human input, LLM-decoder
  output per ADR-0014, or a raw upstream API response). No `Provenance`
  or `Validity` attached. Cannot be used as input to anything else.
- **`Grounded`** — has a real `Provenance` and `Validity` (ADR-0018)
  attached. Constructible only via `ground`, below.
- **`ReasoningCandidate`** — the untrusted output of whatever reasoning
  backend is plugged in behind ADR-0013/[ADR-0023](0023-reasoning-backend-wire-contract.md)
  (Clingo, Z3, or an LLM agent). Deliberately a distinct phase from
  `Grounded`: a backend's output is a *candidate*, not a fact — it hasn't
  been checked against the rule set yet, and per ai-engineer's session
  finding, an LLM-based backend's successful-looking output is only as
  trustworthy as the backend itself. Keeping it a separate type prevents
  a reasoning-backend result from being mistaken for a grounded fact
  anywhere in the type system.
- **`DecideApproved`** — passed the Decide-stage's row-evaluation *and*
  the rule-set version's structural-soundness check (ADR-0017). The only
  phase anything downstream (a human-facing answer, an action taken) is
  allowed to act on.

Checking-function contracts between phases:

```
ground : Term[Ungrounded] -> Provenance -> Validity -> Result<Term[Grounded], GroundingFailure>
  // GroundingFailure routes to human review (ADR-0014), never a silent
  // coercion. A human-resolved failure re-enters as a fresh `ground` call
  // with provenance_class = Attested (ADR-0018) — the review resolution
  // IS the new fact, not a bypass of one.

is_current : Term[Grounded] -> Timestamp -> Result<ProofOfCurrency, Stale>
  // Required before a Grounded term is used by either function below.
  // `Stale` routes back through `ground` for re-assertion, not a reuse
  // of the expired value (ADR-0018).

invoke_backend : List<(Term[Grounded], ProofOfCurrency)> -> BackendConfig -> Result<Term[ReasoningCandidate], BackendError>
  // Shells out per ADR-0023's wire contract, whose response envelope's
  // non-"ok" status values (timeout, backend_error, malformed_response)
  // ARE BackendError's variants — an unconditional return would make
  // those failures unrepresentable, silently violating this project's
  // standing refusal (ADR-0012, ADR-0014) to let a failure disappear.
  // Backend-agnostic signature otherwise — Clingo, Z3, and a future
  // LLM-based backend all implement this same contract (ADR-0013).

decide : List<(Term[Grounded], ProofOfCurrency)> -> List<Term[ReasoningCandidate]> -> RuleSetVersion
         -> Result<Term[DecideApproved], DecideRejection>
  // Accepts a mix of direct Grounded facts (pure table lookups need no
  // reasoning backend at all) and ReasoningCandidate results. Requires
  // RuleSetVersion to have a passing structural-soundness check
  // (ADR-0017/0022) already on record — decide() does not re-run that
  // check per call, it looks up the cached result for that version.
```

A term can only reach `DecideApproved` by passing through `decide`. There
is no constructor that skips `ground`, `is_current`, or `decide` —
`gantry-core`'s module signature exposes these functions and nothing
else that produces a `Term[Grounded]` or `Term[DecideApproved]` value,
which is what makes the gate a compiler fact rather than a code-review
convention.

## Consequences
- `gantry-core`'s OCaml module signature is now fully specified at the
  type level: four phases, four checking functions, two failure/rejection
  types. This unblocks starting the implementation.
- `ReasoningCandidate` as a distinct phase means `decide` must explicitly
  handle the "pure fact, no reasoning backend involved" case (empty
  `ReasoningCandidate` list) as a first-class path, not a degenerate one —
  most Decide-only pilots (per this session's MVP-scoping conclusion)
  will exercise exactly this path and never touch `invoke_backend` at
  all.
- `GroundingFailure` and `DecideRejection` need their own concrete
  variant sets before implementation (what specifically can go wrong at
  each step) — not specified here; tracked as implementation-detail work,
  not a further ADR, since neither changes the phase lattice itself.
- This ADR is downstream of ADR-0018 (`Provenance`/`Validity` shapes) and
  upstream of ADR-0023 (what `BackendConfig` and the wire protocol behind
  `invoke_backend` actually are).
