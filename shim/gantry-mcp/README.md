# gantry-mcp

Thin MCP stdio shim fronting the `bin/mcp` OCaml binary (specs/001-fact-grounding-log). Protocol/framing only; all validation lives in the binary.

## Setup

1. Build the binary first: `eval $(opam env) && dune build bin/mcp/main.exe` (repo root).
2. `pnpm install --frozen-lockfile` (dependencies are caret-ranged; the frozen lockfile pins resolution), then `pnpm run build`. Tests: `pnpm test`.

## Environment

The repo README's "Environment variables" table is the single source for all `GANTRY_*` variables and their defaults. Shim-specific behavior worth knowing:

- `GANTRY_CALLER_IDENTITY` is required: the shim refuses to start without it and injects it into every identity-carrying call. A client-supplied `caller_identity` is overridden.
- `GANTRY_BIN_MCP_PATH` is used exactly as given; its default resolves relative to this module, not the cwd, because MCP clients launch servers from arbitrary directories.

## Sample MCP client config

```json
{
  "mcpServers": {
    "gantry": {
      "command": "node",
      "args": ["/path/to/gantry/shim/gantry-mcp/dist/src/index.js"],
      "env": {
        "GANTRY_CALLER_IDENTITY": "agent-session-1",
        "GANTRY_FACTLOG_LOG": "/var/lib/gantry/factlog.jsonl"
      }
    }
  }
}
```
