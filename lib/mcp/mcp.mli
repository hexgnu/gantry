(* MCP tool-server library (ADR-0020): translates contracts/mcp-wire.md
   request envelopes into factlog calls (and, for the evaluate tool,
   decide's Gate/Wire) and back into per-tool response shapes
   (contracts/mcp-tools.md). Sealed to the one entry point bin/mcp's
   loop and the golden tests drive: the per-tool handlers and
   serializers are implementation detail, reachable (and pinned) only
   through the wire. *)

(* [handle store now envelope] runs one request end to end. Total: every
   malformed envelope/tool/params shape is an ok:false error envelope,
   never an exception. [now] is passed in (not read from the clock here)
   so tests can pin it. *)
val handle : Factlog.t -> float -> Yojson.Safe.t -> Yojson.Safe.t
