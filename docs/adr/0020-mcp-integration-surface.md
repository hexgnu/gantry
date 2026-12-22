# ADR-0020: MCP Tool Server as Gantry's Primary Integration Surface

## Status
Accepted

## Context
[ADR-0011](0011-ocaml-as-primary-language.md) cited "Gantry is not
statically linked into an LLM inference runtime" as part of its
reasoning for dropping Rust, pointing to
[spec 001](../../specs/001-fact-grounding-log/contracts/mcp-tools.md)'s
MCP tool-server design as evidence. That's a real architecture
commitment being treated as settled fact by a different ADR, but it was
never itself decided at the ADR level — it exists only inside one
feature's contract document. Per this session's ADR audit (gap analysis,
Part 2 #3): anyone reading only `docs/adr/` would not know this
commitment exists, and a future feature could silently assume a
different integration model (an embedded library call, a REST API)
without contradicting anything in `docs/adr/`.

## Decision
Gantry's primary integration surface, for every stage a customer or
agent framework calls directly, is an **MCP (Model Context Protocol)
tool server**: an out-of-process server exposing a small set of
single-purpose tools (e.g. `assert_fact`, `get_current` — see spec 001),
called by an LLM agent framework (Claude, LangGraph, or similar) over a
local transport (stdio for v1; see spec 001's research.md). Gantry is not
embedded as a statically-linked library inside an LLM inference runtime,
and does not assume co-location with one.

This is a deliberate choice, not a default: out-of-process, protocol-
mediated integration means (a) Gantry's language/runtime choice (OCaml,
ADR-0011) is decoupled from whatever language/runtime hosts the calling
agent, (b) the typed grounding gate (ADR-0011/0019) sits behind a stable
protocol boundary rather than an in-process API that would leak
OCaml-specific types to callers, and (c) it matches how MCP clients
already expect to work (a developer points their agent framework at a
local tool server, no custom integration code per host language).

Each pipeline stage that needs to be externally callable (Infer's
`assert_fact`/`get_*` tools today; a future Decide-stage "evaluate" tool)
follows this same MCP-server pattern rather than each stage inventing its
own integration mechanism.

## Consequences
- Every stage's external contract is an MCP tool schema, not a library
  API — `gantry-core`'s OCaml types (ADR-0019) are internal; nothing
  outside the OCaml codebase depends on them directly.
- Latency/throughput characteristics are bounded by process-boundary
  call overhead (stdio round-trip), not in-process function-call speed —
  acceptable per spec 001's own performance goals (~50ms round-trips),
  revisit if a future stage's latency needs turn out to be tighter.
- A future HTTP/SSE transport (MCP supports it; spec 001's research.md
  explicitly deferred it) extends this same model to a remote/hosted
  deployment without changing the integration pattern itself, only the
  transport.
- This ADR formalizes what ADR-0011 already assumed — no change to
  ADR-0011's reasoning, just giving it a citable architecture decision
  instead of a feature-spec contract.
