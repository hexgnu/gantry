# Gantry

Gantry is a neurosymbolic **grounding layer for AI inference**: a single
specification compiles down into a typed pipeline so that an AI-assisted
decision ships with a deterministic, replayable, structurally-sound
decision trail, not just a log claiming it followed policy.

```
GSL spec -> INFER (typed grounding gate) -> SOLVE/reason (pluggable, shelled out) -> DECIDE (policy, structurally checked)
```

- **Infer**: ground raw/LLM-extracted input into a GADT-indexed IR that
  encodes "grounded before trusted" as a type-level state machine, not a
  runtime convention. See
  [ADR-0011](docs/adr/0011-ocaml-as-primary-language.md) and
  [ADR-0019](docs/adr/0019-gadt-phase-lattice.md) (four phases; 2 of 4,
  `ungrounded` and `grounded`, implemented in `lib/core` today;
  `reasoning_candidate`/`decide_approved` are not yet types).
- **Solve / reason**: a pluggable, shelled-out reasoning backend (Clingo/
  Z3 today; possibly an LLM-based reasoning agent later) whose output must
  re-enter the typed gate before anything downstream trusts it. See
  [ADR-0013](docs/adr/0013-reasoning-agent-pluggable-backend.md).
- **Decide**: apply business/compliance policy natively. What exists
  today (`lib/decide`): two requirement kinds (min-clearance threshold,
  required-evidence-present) evaluated over grounded, currency-checked
  facts, with exhaustiveness enforced by `-warn-error` variant matching.
  The DMN-style decision-table engine and the per-version structural
  checks (exhaustiveness/non-overlap/non-contradiction,
  [ADR-0017](docs/adr/0017-decide-stage-v2-structural-soundness.md)) are
  design, not code yet.

A prior fourth stage (Prove, via Lean 4 proof certificates) was dropped
from v1. See [ADR-0012](docs/adr/0012-drop-prove-lean4-stage.md) for why
machine-checked proof doesn't deliver the trust claim it was meant to.

Primary implementation language: OCaml (see
[ADR-0011](docs/adr/0011-ocaml-as-primary-language.md), superseding the
original Rust decision in
[ADR-0002](docs/adr/0002-rust-as-primary-language.md)).

## Status

Implementation underway. Specs 001 (fact grounding log), 002 (grounding
benchmark, Decide axis), and 003 (telecom field compliance / the Decide
kernel) have landed as working, tested code. The GSL frontend
(`lib/lang`) and the full pipeline binary (`bin/cli`) do not exist yet.

## What runs today

- `bin/decide`, the Decide kernel as a stdin/stdout JSON process
  (specs/003): two requirement kinds, exact-decimal comparison, and a
  stop-work gate. Facts that fail grounding or currency are reported to
  the caller as `dropped_facts` and force `cannot_evaluate` where they
  could matter, never a cheerful verdict from the survivors.
- `bin/mcp`: the fact-grounding log (specs/001, `lib/factlog` +
  `lib/mcp`) behind a stdin/stdout JSON loop, fronted by the MCP
  protocol shim in `shim/gantry-mcp/` (TypeScript; it spawns `bin/mcp`
  as a child process). Nine MCP tools: `assert_fact`, `assert_facts`,
  `get_current`, `get_as_of`, `get_history`, `get_provenance`,
  `find_entities`, `describe_schema`, `evaluate`; see
  [contracts/mcp-tools.md](specs/001-fact-grounding-log/contracts/mcp-tools.md).
- `benchmarks/grounding/`: Python harness benchmarking the Decide axis
  (specs/002). The canonical run artifact is committed as
  `benchmarks/grounding/report-decide-committed.json`; mutable
  `report-*.json` outputs stay gitignored.
- `bin/cli`: stub; prints "pipeline not yet implemented".

## Build & test

```
mise run setup   # opam switch (OCaml 5.3.0) + dune/yojson/qcheck, shim pnpm install, benchmark venv (uv)
mise run build   # dune build
mise run test    # dune runtest + shim pnpm build/test + benchmark pytest
mise run demo    # dune exec bin/spike/decide_demo.exe (the Decide-stage walkthrough)
```

Outside `mise run *`, run `eval $(opam env)` first; compiled binaries
need no opam env at runtime.

## Environment variables

Single source of truth for `GANTRY_*` configuration; other docs link
here rather than restating it. The `.mcp.json` at the repo root
registers the shim for MCP clients; JSON allows no comments, so this is
the note explaining its `GANTRY_CALLER_IDENTITY` placeholder, which you
must replace with a real registered identity before use.

| Variable | Read by | Default | Purpose |
|---|---|---|---|
| `GANTRY_CALLER_IDENTITY` | shim | none; the shim refuses to start without it | The session's registered caller-channel identity, injected into every identity-carrying call (operator configuration, never model input). |
| `GANTRY_BIN_MCP_PATH` | shim | `_build/default/bin/mcp/main.exe`, resolved relative to the compiled shim module | Path to the `bin/mcp` executable the shim spawns. |
| `GANTRY_CALL_TIMEOUT_MS` | shim | `30000` | Per-call timeout in milliseconds for the shim's calls into `bin/mcp`. |
| `GANTRY_FACTLOG_SCHEMA` | `bin/mcp` | built-in default schema; `bin/mcp`'s first CLI argument takes precedence over the variable | Path to the fact-schema JSON. |
| `GANTRY_FACTLOG_LOG` | `bin/mcp` | `factlog.jsonl` in the working directory | Path to the append-only fact log file. |
| `GANTRY_CLINGO_PATH` | `lib/reasoning_backend` | `clingo` found on `PATH` | Path to the clingo solver binary. |

## Beachhead

v1 targets **telecom field compliance**: guiding field technicians
through compliance-bound installation/maintenance work, where required
next steps are re-derived as new on-site facts are discovered. See
[ADR-0024](docs/adr/0024-beachhead-vertical-telecom.md), backed by a real
design-partner relationship (Onevizion) rather than desk research.
Insurance (the original beachhead, ADR-0010) is demoted to not-pursued;
see ADR-0024 for why a live relationship beat it.

## Repo map

- `docs/adr/`: architecture decision records (numbered, immutable once
  Accepted; start at [0001](docs/adr/0001-record-architecture-decisions.md)).
- `docs/spec/pipeline-spec.md`: the GSL language sketch and the shared
  Fact/Term IR that every stage lowers to/from. Ground truth for the
  engine; keep it current as design evolves.
- `docs/research/market-sizing.md`: TAM/SAM/SOM analysis, regulated-
  vertical framing, with sourcing and confidence notes. **Insurance-
  beachhead-era research; the vertical has since changed (ADR-0024).
  Read as historical context, not current targeting.**
- `docs/research/competitive-landscape.md`: direct/adjacent competitors,
  technical state of the art, open-source building-block assessment, white
  space, and key risks. **Same caveat: insurance-specific, and §3's
  build-vs-adopt analysis is Rust-crate-specific, predating ADR-0011's
  OCaml switch.**
- `lib/` / `bin/`: the dune workspace per
  [ADR-0021](docs/adr/0021-dune-workspace-layout.md) (see its shipped-
  layout amendment). Real, tested code: `lib/core` (grounding gate +
  exact decimal), `lib/decide`, `lib/factlog` (append-only EAVT fact
  log, spec 001), `lib/mcp` (tool handlers binding factlog and decide (Gate/Wire) for `evaluate`),
  `lib/jsondec` (fail-closed JSON decoding), `lib/reasoning_backend`
  (Clingo subprocess adapter, spike scope). Doc-comment stubs: `lib/lang`,
  `lib/infer` (`ground`/`is_current` still live in `lib/core`). `bin/`
  holds four executables: `bin/decide` and `bin/mcp` (working,
  cram-tested), `bin/cli` (stub), `bin/spike` (throwaway ADR-validation
  spikes).
- `shim/gantry-mcp/`: TypeScript MCP shim fronting `bin/mcp`
  (protocol/transport only, no fact-log logic).
- `benchmarks/grounding/`: spec 002's Python benchmark harness.
- `ingest/target-gantry/`: Singer target loading tap output (e.g.
  tap-onevizion) into the fact log over `bin/mcp`'s wire; see its README.
- `examples/`: worked GSL programs (currently illustrative of target
  syntax, not yet parseable; see `insurance_claim_routing.gsl`).

## Reading order for a new contributor

1. `docs/adr/0011-ocaml-as-primary-language.md`: the language and the
   GADT-indexed grounding-gate idea everything else builds on.
2. `docs/adr/0016-unified-pipeline-dsl-v2.md`: the core architectural bet
   (supersedes the original `0003`, which is historical record only).
3. `docs/spec/pipeline-spec.md`: what that bet actually requires building.
4. `docs/adr/0004`/`0005` (Infer/Solve technology choices, amended by
   `0013`/`0023`), `docs/adr/0017` (Decide, supersedes `0006`), and
   `docs/adr/0012` (why there's no Prove/Lean4 stage; `0007` is dropped,
   not a live per-stage decision): the per-stage technology decisions.
5. `docs/adr/0024-beachhead-vertical-telecom.md`: who we're building
   this for first, and why.
