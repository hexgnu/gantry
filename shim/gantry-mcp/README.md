# gantry-mcp

Thin MCP stdio shim fronting the `bin/mcp` OCaml binary (specs/001-fact-grounding-log). Protocol/framing only; all validation lives in the binary.

## Setup

1. Build the binary first: `eval $(opam env) && dune build bin/mcp/main.exe` (repo root).
2. `npm ci` (dependencies are caret-ranged; `ci` pins you to the lockfile), then `npm run build`. Tests: `npm test`.

## Environment

- `GANTRY_CALLER_IDENTITY` — required; the session's registered caller-channel identity. The shim refuses to start without it and injects it into every identity-carrying call (a client-supplied `caller_identity` is overridden).
- `GANTRY_BIN_MCP_PATH` — path to the `bin/mcp` binary, used exactly as given. Default: `_build/default/bin/mcp/main.exe` resolved relative to this module (not the cwd — MCP clients launch servers from arbitrary directories).
- `GANTRY_FACTLOG_LOG` / `GANTRY_FACTLOG_SCHEMA` — passed through to the binary: transaction-log path (default `factlog.jsonl` in the binary's cwd) and schema-config override.
- `GANTRY_CALL_TIMEOUT_MS` — per-call answer deadline, default 30000; must be a positive number or the shim refuses to start.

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
