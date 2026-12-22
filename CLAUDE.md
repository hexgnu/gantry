# Gantry: working notes for agents

## Build

- Entry points: `mise run setup` / `build` / `test` / `lint` / `demo`. Use these, not raw dune/pnpm/pytest invocations.
- Optional pre-push hook: `sh tools/install-hooks.sh` (copies `tools/pre-push`, which runs `mise run lint`). Never auto-installed.
- Outside `mise run *`, OCaml tooling needs `eval $(opam env)` first (local switch in `_opam/`). Forgetting it is the most common build failure.
- Compiled binaries (`_build/default/bin/...`) need no opam env at runtime.
- The shim (`shim/gantry-mcp/`) uses pnpm, not npm.

## Configuration

- All `GANTRY_*` env vars are documented once, in README.md's "Environment variables" table. Link to it; never restate names or defaults.

## Style

- `mise run lint` must pass; it enforces the style rules below.
- No em dashes anywhere (code, docs, commit messages). Split with periods, commas, or colons. Never use ` -- ` as a dash substitute either.
- Comments state constraints and invariants (why), not change-justifications ("fixed per review", "was previously X"). No task numbers or finding references in code.
