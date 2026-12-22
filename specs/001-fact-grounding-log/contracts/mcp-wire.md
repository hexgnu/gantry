# Contract: Shim ↔ `bin/mcp` Wire Format

The internal boundary `plan.md`'s Project Structure describes: `shim/gantry-mcp/`
(TypeScript, owns real MCP protocol/transport toward the agent) spawns
`bin/mcp` (OCaml) as a child process and speaks this much smaller JSON
contract to it over the child's stdin/stdout: one line of JSON per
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
{ "id": 1, "tool": "assert_fact | assert_facts | get_current | get_as_of | get_history | get_provenance | find_entities | describe_schema | evaluate", "params": { /* exactly mcp-tools.md's Input shape for this tool */ } }
```

`id` is a number the shim assigns, unique per request for the child's
lifetime. `bin/mcp` echoes it verbatim in the response. An id-less
request (an operator debugging over bare stdin) is tolerated and gets
an id-less response; the id is echoed only when given.

## Response envelope

```json
{ "id": 1, "ok": true, "result": { /* exactly mcp-tools.md's Output shape for this tool */ } }
```
or, on any rejection (`mcp-tools.md`'s per-tool Errors section):
```json
{ "id": 1, "ok": false, "error": { /* exactly mcp-tools.md's error-body shape for this tool/failure */ } }
```

## Correlation is by id, never by arrival order

The shim matches a response line to its request by `id`. A prior
revision matched positionally (FIFO), under which a single stray line
on the child's stdout (anything that prints there besides the
response stream) silently misattributed every subsequent response to
the wrong request, forever. So the shim treats a child stdout line
that is unparseable as JSON, lacks an `id`, or carries an `id` with no
pending request as a poisoned stream: fatal, all in-flight and future
calls rejected with an explicit restart instruction (the same
no-respawn policy as a dead or wedged child). Two responses cannot
legally carry the same `id`: the first consumes the pending slot, so
a duplicate is an unknown id, which is fatal by the rule above.

A request line the binary cannot parse at all has no recoverable `id`,
so its `decode_failure`/`request_too_large` error response is id-less,
which the shim escalates to session death. That is intentional: the
shim never sends such lines (it also enforces the 8MB request cap
locally, before writing), so seeing one means the stream itself is
corrupt. Id-less errors remain reachable, and harmless, over bare
stdin.

**Validation rules**: `bin/mcp` MUST NOT wrap or reshape a tool's own
`Output`/error body: the envelope (`id`/`tool`/`params` on the way
in, `id`/`ok`/`result`/`error` on the way out) is the only thing this
contract adds over `mcp-tools.md`. The shim's job is to translate this
envelope to/from real MCP JSON-RPC framing, not to interpret or
transform the payload.
