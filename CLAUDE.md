# Gantry: working notes for agents

## Build

- Entry points: `mise run setup` / `build` / `test` / `demo`. Use these, not raw dune/pnpm/pytest invocations.
- Outside `mise run *`, OCaml tooling needs `eval $(opam env)` first (local switch in `_opam/`). Forgetting it is the most common build failure.
- Compiled binaries (`_build/default/bin/...`) need no opam env at runtime.
- The shim (`shim/gantry-mcp/`) uses pnpm, not npm.

## Configuration

- All `GANTRY_*` env vars are documented once, in README.md's "Environment variables" table. Link to it; never restate names or defaults.

## Style

- No em dashes anywhere (code, docs, commit messages). Split with periods, commas, or colons. Never use ` -- ` as a dash substitute either.
- Comments state constraints and invariants (why), not change-justifications ("fixed per review", "was previously X"). No task numbers or finding references in code.
