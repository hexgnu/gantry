# ADR-0021: Dune Workspace Layout

## Status
Accepted, Supersedes [ADR-0008](0008-repo-workspace-structure.md)

Shipped-layout amendment (2026-12-21): deltas between the tree below
and what actually exists, none of which changes the core decision (one
dune workspace, `lib/` + `bin/`, subprocess isolation in
`reasoning_backend`):

- `bin/` holds four executables, not one: `bin/decide` (specs/003's
  Decide kernel over stdin/stdout JSON), `bin/mcp` (specs/001's fact-log
  process, same shape), `bin/cli` (still the future full-pipeline
  binary, today a stub), and `bin/spike` (throwaway ADR-validation
  spikes).
- `lib/jsondec` was added: a small fail-closed JSON decoding library
  (yojson only), shared by `bin/decide` and `lib/mcp`.
- `lib/mcp` binds `factlog` and `decide` (its `Gate`/`Wire` modules,
  for the `evaluate` tool); deps: `core`, `factlog`, `decide`,
  `jsondec`, `yojson`. Not yet the full "thin binding layer over
  infer/decide/factlog" sketched below: `infer` still isn't exposed
  over MCP.
- `lib/decide`'s modules are `Decide`, `Solve`, `Gate`, and `Wire`, not
  just the decision-table engine sketched below. `Gate` is the
  stop-work gate shared by the `bin/decide` CLI and the MCP `evaluate`
  tool; `Wire` is the shared JSON codec for `Decide`'s wire types.
- `lib/infer` is still a doc-comment stub: the grounding gate's
  `ground`/`is_current` remain prototyped in `lib/core`, not yet moved
  here.
- `shim/gantry-mcp/` (TypeScript) is the non-OCaml MCP protocol shim
  fronting `bin/mcp`: a top-level sibling project, per this ADR's own
  rule that non-OCaml components live outside `lib`/`bin` (under `shim/`
  rather than the `backends/` naming reserved for reasoning backends).
- `benchmarks/grounding/` (Python, specs/002) likewise lives outside the
  OCaml workspace.

## Context
[ADR-0008](0008-repo-workspace-structure.md) laid out a Cargo workspace,
one crate per pipeline concern. [ADR-0011](0011-ocaml-as-primary-language.md)
replaced Rust with OCaml but explicitly deferred specifying the
replacement workspace structure "to its own ADR when the conversion is
actually carried out." An ADR-audit gap analysis found that
ADR still didn't exist, leaving nobody able to scaffold the repo from
`docs/adr/` alone. This is it.

The structure needs to preserve ADR-0008's original, still-valid goals:
(a) each concern builds/tests in isolation, (b) FFI-heavy or
subprocess-heavy concerns stay isolated so their requirements don't leak
into concerns that don't need them, (c) room for a future service wrapper
without a rewrite. It additionally needs to reflect three decisions
ADR-0008 predates: `gantry-prove` is dropped (ADR-0012), the reasoning
backend is a pluggable shelled-out boundary rather than an owned engine
(ADR-0013), and the integration surface is MCP tool servers (ADR-0020).

## Decision
A single dune workspace (`dune-project` at repo root), libraries under
`lib/`, executables under `bin/`:

```
dune-project
lib/
├── core/            # gantry-core: GADT-indexed IR (ADR-0011/0019),
│                     # Provenance/Validity (ADR-0018). Zero FFI, zero
│                     # subprocess deps: fast to iterate on and
│                     # property-test, same rationale ADR-0008 gave
│                     # gantry-core originally.
├── lang/            # gantry-lang: GSL parser + lowering passes
│                     # (ADR-0016). Depends only on core.
├── infer/           # gantry-infer: grounding gate's `ground`/
│                     # `is_current` implementation (ADR-0019),
│                     # extraction/decoder integration point (ADR-0014).
├── decide/          # gantry-decide: decision-table engine + mandatory
│                     # structural-soundness check (ADR-0017).
├── reasoning_backend/ # gantry-reasoning-backend: implements
│                     # `invoke_backend` (ADR-0019) against whichever
│                     # concrete backend ADR-0023 specifies. The ONLY
│                     # library permitted to shell out to a subprocess
│                     # or cross a non-OCaml FFI boundary, isolating that
│                     # surface exactly as ADR-0008 originally intended
│                     # for gantry-solve.
├── factlog/          # gantry-factlog: EAVT fact store (spec 001).
│                     # Depends on core for Fact/Provenance/Validity
│                     # shapes, no other internal dependency.
└── mcp/             # gantry-mcp: MCP tool-server library implementing
                      # ADR-0020's integration surface; thin binding
                      # layer over infer/decide/factlog's public APIs.
bin/
└── cli/             # gantry-cli: binary wiring infer -> reasoning_backend
                      # -> decide end-to-end (ADR-0016); the only
                      # executable depending on all libraries above.
                      # A future `bin/server/` (always-on MCP server
                      # process) can be added without touching the
                      # libraries, same forward-compatibility ADR-0008
                      # originally claimed.
```

No `lib/prove/` or `lib/solve/`: `solve` is renamed `reasoning_backend`
to reflect ADR-0013's reframing (a pluggable backend boundary, not an
owned ASP/SMT engine specifically), and `prove` doesn't exist per
ADR-0012.

Non-OCaml components (a Rust helper process, if ADR-0023 picks that
option for the reasoning backend; Lean 4 tooling, if a future v1.1+/v2
Prove stage per ADR-0012 is ever built) live outside `lib`/`bin`, e.g.
`backends/<name>/`, each a self-contained, independently-buildable
project `gantry-reasoning-backend` can invoke as a subprocess, never a
dune library dependency, to keep the OCaml workspace's build graph free
of non-OCaml toolchain requirements for contributors who aren't touching
that boundary.

`crates/` and `Cargo.toml` are removed once this structure exists and the
(currently empty, doc-comment-only) stub content is ported over; no
logic is lost in the removal, consistent with ADR-0011's original
assessment.

## Consequences
- The zero-FFI, zero-subprocess guarantee holds for
  `core`/`lang`/`infer`/`factlog`, but not for `decide`/`mcp`:
  `decide` depends on `reasoning_backend`, so `reasoning_backend` is
  transitively linked into every consumer of `decide` (including
  `mcp`). `reasoning_backend` remains the only library that itself
  shells out or crosses FFI, the isolation property ADR-0008 had for
  `gantry-solve`/`gantry-prove`, now for one library instead of two.
- `gantry-prove`'s removal and `gantry-solve`'s rename are the only
  structural deltas from ADR-0008's original seven-crate list; everything
  else carries over by name (with `gantry-` crate-name prefixes dropped
  in favor of dune's path-based library naming).
- This ADR does not pick what's inside `backends/` (Rust helper vs. CLI
  subprocess vs. future LLM-agent integration): that's
  [ADR-0023](0023-reasoning-backend-wire-contract.md)'s job.
- Once this structure is scaffolded, ADR-0008 is fully superseded (update
  its Status line accordingly) rather than left in the partial
  "superseded by OCaml/dune equivalent, pending" state it's in now.
