// Real end-to-end test: a real MCP client talks to the real shim
// (spawned as a subprocess), which spawns the real bin/mcp binary.
// Confirms the shim is pure pass-through (mcp-wire.md's validation
// rule) -- not a unit test against a mocked transport.
import { test } from "node:test";
import assert from "node:assert/strict";
import { Client } from "@modelcontextprotocol/sdk/client/index.js";
import { StdioClientTransport } from "@modelcontextprotocol/sdk/client/stdio.js";
import { randomUUID } from "node:crypto";
import { tmpdir } from "node:os";
import { join } from "node:path";

function textOf(result: { content: Array<{ type: string; text?: string }> }): unknown {
  const first = result.content[0];
  return first && first.type === "text" && first.text ? JSON.parse(first.text) : undefined;
}

test("shim is a pure pass-through over the real bin/mcp binary", async () => {
  const logPath = join(tmpdir(), `gantry-factlog-test-${randomUUID()}.jsonl`);
  const transport = new StdioClientTransport({
    command: process.execPath,
    args: [join(import.meta.dirname, "..", "src", "index.js")],
    env: { ...process.env, GANTRY_FACTLOG_LOG: logPath },
  });
  const client = new Client({ name: "e2e-test-client", version: "0.1.0" });
  await client.connect(transport);

  try {
    const tools = await client.listTools();
    const names = tools.tools.map((t) => t.name).sort();
    assert.deepEqual(names, [
      "assert_fact",
      "assert_facts",
      "describe_schema",
      "find_entities",
      "get_as_of",
      "get_current",
      "get_history",
      "get_provenance",
    ]);

    const asserted = await client.callTool({
      name: "assert_fact",
      arguments: { entity: "job_1", attribute: "amount", value: 100, caller_identity: "agent-session-1", provenance_class: "attested" },
    });
    const assertedBody = textOf(asserted as any) as { transaction_id: number; effective_provenance_class: string };
    assert.equal(assertedBody.effective_provenance_class, "attested");
    assert.equal(typeof assertedBody.transaction_id, "number");

    const current = await client.callTool({ name: "get_current", arguments: { entity: "job_1" } });
    const currentBody = textOf(current as any) as { attributes: Record<string, { value: string }> };
    assert.equal(currentBody.attributes.amount.value, "100");

    // Pure pass-through: an error from bin/mcp arrives unreshaped.
    const rejected = await client.callTool({
      name: "assert_fact",
      arguments: { entity: "job_1", attribute: "not_a_real_attribute", value: 1, caller_identity: "agent-session-1", provenance_class: "attested" },
    });
    const rejectedBody = textOf(rejected as any) as { error: string };
    assert.equal(rejectedBody.error, "unknown_attribute");
    assert.equal((rejected as any).isError, true);

    // A provenance_class the shim's own schema doesn't recognize must
    // still reach bin/mcp and come back as ITS error body (invalid_field,
    // with a retry_instruction), not a generic Zod validation rejection
    // -- the shim's input schemas are a pass-through shape hint, not a
    // second, duplicate source of truth for what's legal.
    const badProvenance = await client.callTool({
      name: "assert_fact",
      arguments: { entity: "job_1", attribute: "amount", value: "100", caller_identity: "agent-session-1", provenance_class: "not_a_real_class" },
    });
    const badProvenanceBody = textOf(badProvenance as any) as { error: string; message?: string };
    assert.equal(badProvenanceBody.error, "invalid_field");
    assert.equal((badProvenance as any).isError, true);
  } finally {
    await client.close();
  }
});

test("a call made after bin/mcp has exited fails explicitly instead of hanging", async () => {
  const logPath = join(tmpdir(), `gantry-factlog-test-${randomUUID()}.jsonl`);
  const transport = new StdioClientTransport({
    command: process.execPath,
    args: [join(import.meta.dirname, "..", "src", "index.js")],
    env: { ...process.env, GANTRY_FACTLOG_LOG: logPath, GANTRY_BIN_MCP_PATH: "/does/not/exist" },
  });
  const client = new Client({ name: "e2e-test-client", version: "0.1.0" });
  await client.connect(transport);

  try {
    // The MCP SDK reports a tool handler's thrown error as a normal
    // (non-exceptional) CallToolResult with isError set, not a
    // protocol-level rejection -- a dead child must still surface as
    // isError, never as a call that resolves looking like success or
    // one that just hangs.
    const result = await client.callTool({
      name: "get_current",
      arguments: { entity: "job_1" },
    });
    assert.equal((result as any).isError, true);
  } finally {
    await client.close();
  }
});
