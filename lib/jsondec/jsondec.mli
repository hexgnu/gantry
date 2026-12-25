(* Fail-closed JSON decode kit shared by the wire boundaries (lib/mcp
   and bin/decide). It lives in its own tiny library rather than in
   lib/mcp because bin/decide must not drag the fact store in just to
   parse a request.

   The one discipline every helper enforces: a field that is PRESENT
   but the wrong type is a decode ERROR naming the field and the
   expected shape, never a silent None. "Optional" means the field
   may be absent; it never means a malformed value may be ignored.
   JSON `null` counts as present-but-wrong-type like any other value
   EXCEPT for [optional_timestamp] (see its own doc comment below):
   every other helper here rejects an explicit `null`, matching how
   specs/001-fact-grounding-log/contracts/mcp-tools.md documents
   `idempotency_key`'s own decode rule. *)

type decode_error = { error : string; message : string option }

val decode_error : ?message:string -> string -> decode_error
val error_to_json : decode_error -> Yojson.Safe.t

val ( >>= ) :
  ('a, decode_error) result ->
  ('a -> ('b, decode_error) result) ->
  ('b, decode_error) result

val field : (string * Yojson.Safe.t) list -> string -> Yojson.Safe.t option

val require_string :
  (string * Yojson.Safe.t) list -> string -> (string, decode_error) result

val optional_string :
  (string * Yojson.Safe.t) list ->
  string ->
  (string option, decode_error) result

val optional_int :
  (string * Yojson.Safe.t) list -> string -> (int option, decode_error) result

val require_int :
  (string * Yojson.Safe.t) list -> string -> (int, decode_error) result

(* Timestamps have exactly one wire form: Unix epoch seconds as a
   finite JSON number. An ISO-8601 string gets its own explicit
   correction ("timestamps are Unix epoch seconds (JSON number); got a
   string") because that is the mistake a caller reading an old
   contract actually makes; a non-finite number (yojson parses 1e400 as
   infinity and accepts the NaN token) is also a decode error, since it
   would otherwise blow up far away in the response/commit serializer
   instead of in the request that supplied it.

   THE ONE DELIBERATE EXCEPTION to this file's present-but-wrong-type-
   is-always-an-error rule: an explicit JSON `null` is treated the same
   as an absent key, never a decode error. Both decide-cli-contract.md
   and solve-cli-contract.md document `valid_until: null` as the
   legal "never expires" wire form, and real callers (the Case-axis
   harness) send it literally; a caller that must omit the key instead
   of writing `null` is the unusual case for an optional timestamp, not
   the safe default. This exception is scoped to this one function:
   [optional_string]/[optional_int] stay strict, since nothing in this
   codebase's documented contracts gives `null` a meaning for them. *)
val optional_timestamp :
  (string * Yojson.Safe.t) list -> string -> (float option, decode_error) result
