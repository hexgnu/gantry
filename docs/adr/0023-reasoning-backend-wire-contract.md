# ADR-0023: Reasoning-Backend Wire/Process Contract

## Status
Proposed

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
  "facts": [ /* serialized Term[Grounded], ADR-0019 shapes */ ],
  "program": "<backend-native source: ASP program for clingo, SMT-LIB2 for z3>",
  "timeout_ms": "integer, required — no default; caller must set one explicitly"
}
```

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
