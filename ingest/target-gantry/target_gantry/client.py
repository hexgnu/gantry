"""Minimal wire client for bin/mcp: one JSON line per request on the child's
stdin, one JSON line per response on its stdout, correlated by id
(specs/001-fact-grounding-log/contracts/mcp-wire.md).

Deliberately not an import of the TypeScript shim, but the same policy in
miniature: a dead child, a per-call timeout, or a response whose id is not
the pending request's id poisons the wire and kills the run. There is only
ever one request in flight, so correlation degenerates to an equality check,
which is still a check: a stray stdout line must never be mistaken for an ack.
"""

from __future__ import annotations

import json
import os
import select
import subprocess
import time

# Matches the shim's per-call default (GANTRY_CALL_TIMEOUT_MS; see the root
# README's environment-variable table).
CALL_TIMEOUT_S = 30.0

_READ_CHUNK = 65536


class GantryWireError(Exception):
    """The child died, timed out, or spoke an unparseable stream: fatal."""


class GantryToolError(Exception):
    """bin/mcp answered ok:false; carries the tool and its error body."""

    def __init__(self, tool: str, error: object) -> None:
        super().__init__(f"{tool} rejected: {json.dumps(error)}")
        self.tool = tool
        self.error = error


class GantryClient:
    def __init__(self, gantry_bin: str, log_path: str, schema_path: str) -> None:
        env = {**os.environ, "GANTRY_FACTLOG_LOG": log_path, "GANTRY_FACTLOG_SCHEMA": schema_path}
        try:
            # stderr is inherited: the child's diagnostics belong on the
            # operator's stderr, never mixed into the correlated stdout wire.
            self._proc = subprocess.Popen([gantry_bin], stdin=subprocess.PIPE, stdout=subprocess.PIPE, env=env)
        except OSError as exc:
            raise GantryWireError(f"cannot spawn gantry_bin {gantry_bin!r}: {exc}") from exc
        self._next_id = 1
        self._buf = b""

    def call(self, tool: str, params: dict) -> dict:
        req_id = self._next_id
        self._next_id += 1
        request = json.dumps({"id": req_id, "tool": tool, "params": params}, separators=(",", ":"))
        stdin = self._proc.stdin
        if stdin is None:  # pragma: no cover - Popen(stdin=PIPE) guarantees it
            raise GantryWireError("child stdin is not a pipe")
        try:
            stdin.write(request.encode() + b"\n")
            stdin.flush()
        except (BrokenPipeError, OSError) as exc:
            raise GantryWireError(self._death_note(f"write for {tool} failed")) from exc

        line = self._read_line(tool)
        try:
            # parse_float=str keeps every numeric read-back wire-exact, the
            # same reason the target parses tap output that way.
            response = json.loads(line, parse_float=str)
        except json.JSONDecodeError as exc:
            raise GantryWireError(f"unparseable response line from gantry: {line[:200]!r}") from exc
        if not isinstance(response, dict) or response.get("id") != req_id:
            raise GantryWireError(
                f"response to {tool} carries id {response.get('id') if isinstance(response, dict) else None!r}, "
                f"expected {req_id}: stream is poisoned"
            )
        if response.get("ok") is True:
            return response["result"]
        if response.get("ok") is False:
            raise GantryToolError(tool, response.get("error"))
        raise GantryWireError(f"response to {tool} has no ok field: {line[:200]!r}")

    def _read_line(self, tool: str) -> bytes:
        stdout = self._proc.stdout
        if stdout is None:  # pragma: no cover - Popen(stdout=PIPE) guarantees it
            raise GantryWireError("child stdout is not a pipe")
        fd = stdout.fileno()
        deadline = time.monotonic() + CALL_TIMEOUT_S
        while b"\n" not in self._buf:
            remaining = deadline - time.monotonic()
            if remaining <= 0 or not select.select([fd], [], [], remaining)[0]:
                raise GantryWireError(f"{tool} call timed out after {CALL_TIMEOUT_S}s")
            chunk = os.read(fd, _READ_CHUNK)
            if chunk == b"":
                raise GantryWireError(self._death_note(f"child closed stdout mid-{tool}"))
            self._buf += chunk
        line, self._buf = self._buf.split(b"\n", 1)
        return line

    def _death_note(self, context: str) -> str:
        code = self._proc.poll()
        return f"{context}; gantry child {'exited with code ' + str(code) if code is not None else 'is unresponsive'}"

    def close(self) -> None:
        if self._proc.stdin is not None:
            self._proc.stdin.close()
        try:
            self._proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            self._proc.kill()
            self._proc.wait()
