// Thin MCP protocol shim fronting the real bin/mcp OCaml binary.
// Owns real MCP protocol/transport/framing toward the agent on one
// stdio pair; speaks contracts/mcp-wire.md's much smaller envelope
// over its own stdio to a spawned bin/mcp child process on the other.
// Pure pass-through -- no payload transformation, no business logic.
// Input schemas below are deliberately permissive (z.record/z.unknown)
// rather than re-validating each tool's shape: mcp-tools.md's real
// validation already happens fail-closed inside bin/mcp, and
// duplicating it here is exactly the kind of "stopped being thin"
// mcp-wire.md's own validation rule warns against.

import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { StdioServerTransport } from "@modelcontextprotocol/sdk/server/stdio.js";
import { spawn, type ChildProcessByStdio } from "node:child_process";
import { createInterface } from "node:readline";
import type { Writable, Readable } from "node:stream";
import { z } from "zod";

const BIN_MCP_PATH = process.env.GANTRY_BIN_MCP_PATH ?? "../../_build/default/bin/mcp/main.exe";

// bin/mcp is a strict one-line-in, one-line-out loop with no request
// IDs -- responses come back in the same order requests were sent, so
// a simple FIFO queue of pending calls is what keeps a response
// matched to its own request even if the MCP client pipelines calls.
type PendingCall = { resolve: (line: string) => void; reject: (err: Error) => void };
const pending: PendingCall[] = [];

// Once the child has exited, every pending call (it will never see a
// matching response line) and every future call (writing to a dead
// child's stdin either throws EPIPE or silently queues forever) must
// fail immediately and explicitly, not hang -- "pure pass-through"
// still means the shim owns detecting that there's no one to pass
// through to.
let deathReason: Error | null = null;

function startFactlog(): ChildProcessByStdio<Writable, Readable, null> {
  const child = spawn(BIN_MCP_PATH, [], { stdio: ["pipe", "pipe", "inherit"] });
  child.on("error", (err) => {
    // eslint-disable-next-line no-console
    console.error(`failed to spawn bin/mcp at ${BIN_MCP_PATH}:`, err);
    deathReason = err instanceof Error ? err : new Error(String(err));
    while (pending.length > 0) pending.shift()!.reject(deathReason);
  });
  child.on("exit", (code, signal) => {
    deathReason = new Error(`bin/mcp exited (code=${code ?? "null"}, signal=${signal ?? "null"})`);
    while (pending.length > 0) pending.shift()!.reject(deathReason);
  });
  return child;
}

const factlog = startFactlog();
const rl = createInterface({ input: factlog.stdout });

rl.on("line", (line) => {
  const call = pending.shift();
  if (call) call.resolve(line);
});

function callFactlog(tool: string, params: Record<string, unknown>): Promise<{ ok: boolean; result?: unknown; error?: unknown }> {
  if (deathReason) return Promise.reject(deathReason);
  return new Promise((resolve, reject) => {
    pending.push({
      resolve: (line) => {
        try {
          resolve(JSON.parse(line));
        } catch (err) {
          reject(err as Error);
        }
      },
      reject,
    });
    factlog.stdin.write(JSON.stringify({ tool, params }) + "\n");
  });
}

function toolResult(response: { ok: boolean; result?: unknown; error?: unknown }) {
  // mcp-wire.md's validation rule: never reshape result/error -- pass
  // the exact JSON straight through as the tool's text content.
  const payload = response.ok ? response.result : response.error;
  return {
    content: [{ type: "text" as const, text: JSON.stringify(payload) }],
    isError: !response.ok,
  };
}

const server = new McpServer({ name: "gantry-mcp", version: "0.1.0" });

// A loose, "anything goes" shape per field -- real validation is
// bin/mcp's job, not this shim's.
const sourceSpanShape = z.object({ quote: z.string(), source_text: z.string() }).optional();
const anyValue = z.union([z.string(), z.number(), z.boolean()]);

server.registerTool(
  "assert_fact",
  {
    description: "Record a single new fact. For asserting more than one fact from the same observation, prefer assert_facts so they commit as one transaction.",
    inputSchema: {
      entity: z.string().describe("caller-defined entity id"),
      attribute: z.string().describe("MUST be a name declared in the Attribute Schema; see describe_schema"),
      value: anyValue.describe("MUST match that attribute's declared value_kind"),
      caller_identity: z.string(),
      provenance_class: z.string().describe("measured | attested | derived | llm_extracted -- a declaration, not a grant: can only be downgraded, never upgraded"),
      asof: z.number().optional(),
      valid_until: z.number().optional(),
      idempotency_key: z.string().optional(),
      source_span: sourceSpanShape.describe("required if the effective provenance_class resolves to llm_extracted"),
    },
  },
  async (args) => toolResult(await callFactlog("assert_fact", args)),
);

server.registerTool(
  "assert_facts",
  {
    description: "Record multiple facts from one observation as a single atomic transaction.",
    inputSchema: {
      caller_identity: z.string(),
      idempotency_key: z.string().optional(),
      source_text: z.string().optional().describe("shared across every fact in this call; required if any fact resolves to llm_extracted"),
      facts: z.array(
        z.object({
          entity: z.string(),
          attribute: z.string(),
          value: anyValue,
          provenance_class: z.string(),
          asof: z.number().optional(),
          valid_until: z.number().optional(),
          quote: z.string().optional(),
        }),
      ),
    },
  },
  async (args) => toolResult(await callFactlog("assert_facts", args)),
);

server.registerTool(
  "get_current",
  {
    description: "Current value of an entity's attributes.",
    inputSchema: {
      entity: z.string(),
      attributes: z.array(z.string()).optional().describe("restrict the response to just these attributes; omitted means all"),
      max_attributes: z.number().optional(),
    },
  },
  async (args) => toolResult(await callFactlog("get_current", args)),
);

server.registerTool(
  "get_as_of",
  {
    description: "State of an entity as of a prior point, by transaction or by wall-clock time.",
    inputSchema: {
      entity: z.string(),
      transaction_id: z.number().optional(),
      as_of_time: z.number().optional(),
    },
  },
  async (args) => toolResult(await callFactlog("get_as_of", args)),
);

server.registerTool(
  "get_history",
  {
    description: "Full chronological history of one entity, optionally scoped to one attribute.",
    inputSchema: {
      entity: z.string(),
      attribute: z.string().optional(),
      max_entries: z.number().optional(),
    },
  },
  async (args) => toolResult(await callFactlog("get_history", args)),
);

server.registerTool(
  "get_provenance",
  {
    description: "Full provenance of one specific fact.",
    inputSchema: {
      entity: z.string(),
      attribute: z.string(),
      transaction_id: z.number().optional().describe("defaults to the current value's transaction if omitted"),
    },
  },
  async (args) => toolResult(await callFactlog("get_provenance", args)),
);

server.registerTool(
  "find_entities",
  {
    description: "Discover entities the caller doesn't already have an exact id for. At least one filter is required.",
    inputSchema: {
      entity_prefix: z.string().optional(),
      attribute: z.string().optional(),
      attribute_value: anyValue.optional(),
    },
  },
  async (args) => toolResult(await callFactlog("find_entities", args)),
);

server.registerTool(
  "describe_schema",
  {
    description: "Discover the legal attribute vocabulary, and this caller's own provenance-class ceiling, before asserting.",
    inputSchema: {
      attribute: z.string().optional().describe("describe just this one; omitted returns the full schema"),
      caller_identity: z.string(),
    },
  },
  async (args) => toolResult(await callFactlog("describe_schema", args)),
);

const transport = new StdioServerTransport();
await server.connect(transport);
