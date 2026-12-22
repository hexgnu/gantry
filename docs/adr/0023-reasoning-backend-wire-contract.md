# ADR-0023: Reasoning-Backend Wire/Process Contract

## Status
Accepted

Implementation status (2026-12-21): `lib/reasoning_backend` implements
this contract's envelope (`request`/`solve`/the full status taxonomy)
against real Clingo. **Clingo is the working v1 backend; Z3 is
enum-reserved only** — `backend = z3` returns `backend_error "z3 adapter
not implemented"` until a real adapter is built (honest error over a
fake adapter). Request facts are lowered from `Core.current_fact`
evidence (grounded + currency-checked, ADR-0018) and carry per-fact
`provenance_class`/`asof`/`valid_until` annotations; solver output is
returned as plain ungrounded candidates that callers must re-enter
through `Core.ground` — the library never mints grounded terms from
backend output. There is still no `Term[ReasoningCandidate]` phase
(ADR-0019); `result` is candidate atoms, see the amendment below.

Adapter notes (same date): the solver binary is resolved from
`GANTRY_CLINGO_PATH` (if set) or PATH lookup — a documented trust
assumption, not a verified identity; deployments that don't control
PATH/env must pin the path. Solver stdout is capped at 16 MiB
(`output_cap_bytes`; exceeding it is `malformed_response` naming the
cap, and the process is killed). `timeout_ms` is enforced in-process
(read-loop deadline + SIGKILL) rather than by wrapping in coreutils
`timeout` — the output cap already needs the read loop, so this is less
code and one fewer trusted external binary. `unsat_core` is reserved:
`clingo --outf=2` emits no core for plain programs, so the clingo
adapter returns `unsat` with an empty core.

## Context
[ADR-0013](0013-reasoning-agent-pluggable-backend.md) defined the
reasoning-backend boundary at the type level only: it receives
`Term[Grounded]`s and must return a candidate whose result re-enters the
typed gate. [ADR-0019](0019-gadt-phase-lattice.md) gave this a concrete
function signature (`invoke_backend`) but left `BackendConfig` and the
actual wire protocol unspecified. Per this session's ADR audit (gap
analysis, Part 2 #6), nobody can implement `lib/reasoning_backend/`
(ADR-0021) without this. Three concrete backends need to fit the same
contract: Clingo (ASP), Z3 (SMT), and — later, not v1 — an LLM-based
reasoning agent.

## Decision
`gantry-reasoning-backend` (the one library permitted to cross a
subprocess/FFI boundary, per ADR-0021) exposes one backend-agnostic
contract to the rest of the OCaml codebase, and internally adapts each
concrete backend to it:

**Transport**: subprocess over stdio, one request per process
invocation (not a long-lived daemon for v1 — simpler failure semantics:
a crashed process is a failed call, not a corrupted shared session).
Consistent with ADR-0020's MCP stdio pattern, for the same reason: no
network-service surface to secure for a local/CLI-first deployment.

**Request envelope** (JSON, written to the subprocess's stdin):
```json
{
  "backend": "clingo | z3 | <future: llm_agent>",
  "query_kind": "satisfiability | optimization | assignment",
  "facts": [
    {
      "entity": "job_1",
      "attribute": "measured_clearance_ft",
      "value": "6.5",
      "provenance_class": "measured | attested | derived | llm_extracted",
      "asof": 1700000000.0,
      "valid_until": 1800000000.0
    }
  ],
  "program": "<backend-native source: ASP program for clingo, SMT-LIB2 for z3>",
  "timeout_ms": "integer, required — no default; caller must set one explicitly"
}
```

Amended 2026-12-21: fact objects replace the earlier "serialized
Term[Grounded], ADR-0019 shapes" placeholder. Each fact carries its
ADR-0018 provenance/validity annotations (`provenance_class`, `asof`,
`valid_until` — omitted when the fact has no expiry) in the envelope
NOW, even though the clingo lowering only consumes
entity/attribute/value/provenance_class: an annotation-aware future
backend (see Future backends below) then needs a new adapter, not a
contract change. `value` is always a string on the wire — decimals stay
exact decimal strings per ADR-0022, never floats; the clingo adapter
lowers every value as a quoted ASP string literal
(`gantry_fact("entity","attribute","value",provenance_class).`), since
ASP has no decimal type and uniform quoting beats a per-kind lowering
nobody consumes yet.

**Response envelope** (JSON, read from the subprocess's stdout):
```json
{
  "status": "ok | unsat | timeout | backend_error | malformed_response",
  "result": "/* serialized Term[ReasoningCandidate] if status=ok */",
  "unsat_core": "/* if status=unsat */",
  "diagnostic": "string — raw backend stderr/exit-code info if status=backend_error|malformed_response"
}
```

**Per-backend adapters**, internal to `gantry-reasoning-backend`, never
exposed past this contract:
- **Clingo**: `program` is ASP source; invoke `clingo --outf=2` (Clingo's
  native JSON output mode) and translate its JSON into the response
  envelope above — no hand-rolled ASP output parsing.
- **Z3**: `program` is SMT-LIB2; invoke `z3 -in` and parse its
  model/unsat-core output into the response envelope.
- **Future LLM-agent backend**: `program` would be a prompt/task
  description rather than ASP/SMT source; this ADR doesn't design that
  adapter (not v1), but the envelope shape (facts in, timeout mandatory,
  explicit status taxonomy) is written to accommodate it without a
  contract change — "ok" vs. "backend_error" vs. "malformed_response"
  apply just as well to a misbehaving LLM call as to a crashed solver
  process.

**Future backends** (noted 2026-12-21, not adopted for v1): PyReason is
the strongest candidate for a third adapter. Fit: its open-world
semantics express `cannot_evaluate`/stop-work natively, where Clingo's
closed-world negation forces us to encode "unknown" as explicit atoms;
its annotation bounds `[l, u]` map onto ADR-0018 provenance classes, so
derived facts could carry provenance-aware confidence instead of
flattening everything to boolean truth; and its native temporal
intervals match `asof`/`valid_until` directly — which is why the
request's fact objects carry those annotations today. Frictions: Numba
JIT cold-start per invocation pushes toward a persistent worker, which
conflicts with this ADR's stateless one-request-per-process model; and
annotated/temporal output needs richer re-entry validation than a flat
atom list before `Core.ground` can accept it.

**Timeout and error semantics**: `timeout_ms` is mandatory on every
request — there is no "wait indefinitely" option, because an unbounded
wait on an external process is exactly the kind of silent-hang failure
mode this project has repeatedly rejected elsewhere (ADR-0014's honest-
degradation principle applies here too). A timeout, a non-zero exit, and
unparseable stdout are three distinct `status` values, not folded into
one generic "failed" — this preserves the debugging signal `gantry-cli`
needs, and prevents `decide()` (ADR-0019) from being handed an ambiguous
failure it can't route correctly.

## Consequences
- `gantry-reasoning-backend` owns exactly two adapters for v1 (Clingo,
  Z3) and one documented extension point (LLM-agent, not built now).
- Every reasoning-backend call is one subprocess spawn — acceptable per
  this session's conclusion that Solve-stage calls are not expected to be
  as latency-sensitive as Infer's live agent-loop calls; revisit to a
  long-lived daemon only if that assumption breaks under real load.
- `invoke_backend`'s `Result<Term[ReasoningCandidate], BackendError>`
  (ADR-0019) now has a concrete `BackendError` shape: it's exactly this
  envelope's non-`ok` `status` values.
- A malformed or timed-out backend response never becomes a silent empty
  `ReasoningCandidate` — it's a distinct error `decide()` must handle
  explicitly, consistent with this project's standing refusal to let a
  failure disappear quietly (ADR-0012, ADR-0014).
