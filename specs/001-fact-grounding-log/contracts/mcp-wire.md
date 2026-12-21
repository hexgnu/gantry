# Contract: Shim ↔ `bin/mcp` Wire Format

The internal boundary `plan.md`'s Project Structure describes: `shim/gantry-mcp/`
(TypeScript, owns real MCP protocol/transport toward the agent) spawns
`bin/mcp` (OCaml) as a child process and speaks this much smaller JSON
contract to it over the child's stdin/stdout — one line of JSON per
request, one line of JSON per response, matching the stdin/stdout-JSON
shape `bin/decide` (specs/003) already established.

This is deliberately *not* a second copy of `mcp-tools.md`'s tool
definitions. The shim is thin by design (plan.md's Technical Context):
every tool's `Input`/`Output`/`Errors` shape in `mcp-tools.md` is exactly
what travels over this wire too, wrapped in one small envelope. If the
two ever need to differ per-tool, that's a sign the shim has stopped
being thin and `mcp-tools.md`'s own tool contracts need revisiting, not
a reason to duplicate them here.

## Request envelope

```json
{ "tool": "assert_fact | assert_facts | get_current | get_as_of | get_history | get_provenance | find_entities | describe_schema", "params": { /* exactly mcp-tools.md's Input shape for this tool */ } }
```

## Response envelope

```json
{ "ok": true, "result": { /* exactly mcp-tools.md's Output shape for this tool */ } }
```
or, on any rejection (`mcp-tools.md`'s per-tool Errors section):
```json
{ "ok": false, "error": { /* exactly mcp-tools.md's error-body shape for this tool/failure */ } }
```

**Validation rules**: `bin/mcp` MUST NOT wrap or reshape a tool's own
`Output`/error body — the envelope (`tool`/`params` on the way in,
`ok`/`result`/`error` on the way out) is the only thing this contract
adds over `mcp-tools.md`. The shim's job is to translate this envelope
to/from real MCP JSON-RPC framing, not to interpret or transform the
payload.
