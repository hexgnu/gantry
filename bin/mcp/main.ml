(* bin/mcp: a stdin/stdout JSON loop (one line in, one line out) wiring
   lib/mcp, same shape as bin/decide/main.ml. Decoding is fail-closed
   via Jsondec (see jsondec.mli). The shim (shim/gantry-mcp/) spawns
   this as a child process and speaks contracts/mcp-wire.md's envelope
   to it over this same stdin/stdout.

   Attribute Schema / Caller Channel config: loaded from JSON files at
   startup per data-model.md ("a versioned config file"), with a
   built-in default (covering quickstart.md's example attributes) used
   when no override file is given. This is deliberately a thin,
   file-based loader, not a schema-editing tool; a schema change is an
   operator action (replace the file, restart), not something an agent
   can trigger over the wire. *)

let default_schema_json =
  {|{
    "schema_version": "2026.1",
    "attributes": [
      {"attribute": "amount", "value_kind": "number"},
      {"attribute": "status", "value_kind": "enum", "allowed_values": ["pending", "approved", "rejected", "in_progress", "closed"]}
    ],
    "caller_channels": [
      {"caller_identity": "agent-session-1", "max_provenance_class": "attested"},
      {"caller_identity": "agent-session-2", "max_provenance_class": "attested"}
    ]
  }|}

let value_kind_of_string = function
  | "string" -> Some Factlog.Str_kind
  | "number" -> Some Factlog.Num_kind
  | "boolean" -> Some Factlog.Bool_kind
  | "enum" -> Some Factlog.Enum_kind
  | _ -> None

(* A malformed schema/channel config is an operator mistake caught at
   startup, not something to silently paper over: dropping a bad entry
   would start the server with a schema missing
   attributes the operator thought they'd configured, rejecting every
   assert_fact against them with no indication why. Fail fast instead. *)
let config_of_json (j : Yojson.Safe.t) : Factlog.config =
  let fail msg = failwith (Printf.sprintf "malformed schema config: %s" msg) in
  match j with
  | `Assoc fields ->
      let schema_version =
        match List.assoc_opt "schema_version" fields with
        | Some (`String s) -> s
        | Some _ -> fail "schema_version must be a string"
        | None -> fail "schema_version is required"
      in
      let attributes =
        match List.assoc_opt "attributes" fields with
        | Some (`List items) ->
            List.map
              (fun item ->
                match item with
                | `Assoc af -> (
                    match
                      ( List.assoc_opt "attribute" af,
                        List.assoc_opt "value_kind" af )
                    with
                    | Some (`String attribute), Some (`String vk) -> (
                        match value_kind_of_string vk with
                        | None ->
                            fail
                              (Printf.sprintf
                                 "attribute %S has unrecognized value_kind %S"
                                 attribute vk)
                        | Some value_kind ->
                            let allowed_values =
                              match List.assoc_opt "allowed_values" af with
                              | None -> None
                              | Some (`List vs) ->
                                  Some
                                    (List.map
                                       (function
                                         | `String s -> s
                                         | _ ->
                                             fail
                                               (Printf.sprintf
                                                  "attribute %S: \
                                                   allowed_values must be \
                                                   strings"
                                                  attribute))
                                       vs)
                              | Some _ ->
                                  fail
                                    (Printf.sprintf
                                       "attribute %S: allowed_values must be a \
                                        list"
                                       attribute)
                            in
                            let unit_ =
                              match List.assoc_opt "unit" af with
                              | None -> None
                              | Some (`String u) -> Some u
                              | Some _ ->
                                  fail
                                    (Printf.sprintf
                                       "attribute %S: unit must be a string"
                                       attribute)
                            in
                            let max_provenance_class =
                              match
                                List.assoc_opt "max_provenance_class" af
                              with
                              | None -> None
                              | Some (`String s) -> (
                                  match Core.provenance_class_of_string s with
                                  | Some pc -> Some pc
                                  | None ->
                                      fail
                                        (Printf.sprintf
                                           "attribute %S has unrecognized \
                                            max_provenance_class %S"
                                           attribute s))
                              | Some _ ->
                                  fail
                                    (Printf.sprintf
                                       "attribute %S: max_provenance_class \
                                        must be a string"
                                       attribute)
                            in
                            (* factlog.mli's invariant: allowed_values required (Some) iff
                               value_kind = Enum_kind. An enum with no allowed_values can
                               never accept ANY value and every assert against it fails
                               with a misleading value_kind_mismatch; allowed_values on a
                               non-enum kind is dead config the operator believes is
                               enforced. Both are startup failures, not runtime surprises. *)
                            (match (value_kind, allowed_values) with
                            | Factlog.Enum_kind, None ->
                                fail
                                  (Printf.sprintf
                                     "attribute %S is enum-kinded but has no \
                                      allowed_values (required for enum)"
                                     attribute)
                            | ( ( Factlog.Str_kind | Factlog.Num_kind
                                | Factlog.Bool_kind ),
                                Some _ ) ->
                                fail
                                  (Printf.sprintf
                                     "attribute %S has allowed_values but is \
                                      not enum-kinded (allowed_values is only \
                                      legal on enum)"
                                     attribute)
                            | Factlog.Enum_kind, Some _
                            | ( ( Factlog.Str_kind | Factlog.Num_kind
                                | Factlog.Bool_kind ),
                                None ) ->
                                ());
                            Factlog.
                              {
                                attribute;
                                value_kind;
                                allowed_values;
                                unit_;
                                max_provenance_class;
                              })
                    | _ ->
                        fail
                          "each attribute entry requires attribute and \
                           value_kind")
                | _ -> fail "each attribute entry must be a JSON object")
              items
        | None -> []
        | Some _ -> fail "attributes must be a list"
      in
      let caller_channels =
        match List.assoc_opt "caller_channels" fields with
        | Some (`List items) ->
            List.map
              (fun item ->
                match item with
                | `Assoc cf -> (
                    match
                      ( List.assoc_opt "caller_identity" cf,
                        List.assoc_opt "max_provenance_class" cf )
                    with
                    | Some (`String id), Some (`String pcs) -> (
                        match Core.provenance_class_of_string pcs with
                        | Some pc -> (id, pc)
                        | None ->
                            fail
                              (Printf.sprintf
                                 "caller_channel %S has unrecognized \
                                  max_provenance_class %S"
                                 id pcs))
                    | _ ->
                        fail
                          "each caller_channel entry requires caller_identity \
                           and max_provenance_class")
                | _ -> fail "each caller_channel entry must be a JSON object")
              items
        | None -> []
        | Some _ -> fail "caller_channels must be a list"
      in
      Factlog.{ schema_version; attributes; caller_channels }
  | _ -> fail "config must be a JSON object"

(* The built-in default schema applies only when NO path was supplied.
   A path that WAS given but can't be read (typo'd, missing, a
   directory, bad permissions) is an operator error and must fail fast:
   silently falling back to the demo schema would erase the operator's
   provenance ceilings. Open directly and handle the error rather than
   Sys.file_exists-then-open: the check-then-open gap is a TOCTOU
   window, and file_exists is true for directories too, which must fail
   cleanly at open rather than crash mid-read. *)
let load_config ~(schema_path : string option) : Factlog.config =
  let raw =
    match schema_path with
    | None -> default_schema_json
    | Some p -> (
        try In_channel.with_open_text p In_channel.input_all
        with Sys_error msg ->
          failwith (Printf.sprintf "cannot read schema config %S: %s" p msg))
  in
  config_of_json (Yojson.Safe.from_string raw)

(* One request line may be at most this many bytes. input_line has
   already buffered the line by the time we see it, but rejecting here
   still keeps an oversized line out of the parser (where deep nesting
   is a stack-overflow vector) and bounds response work. *)
let max_request_bytes = 8 * 1024 * 1024

let error_envelope ~error ~message : Yojson.Safe.t =
  `Assoc
    [
      ("ok", `Bool false);
      ( "error",
        `Assoc [ ("error", `String error); ("message", `String message) ] );
    ]

(* Raised when stdout is gone (the shim/parent closed its end). With
   SIGPIPE ignored that surfaces as Sys_error from the write; it means
   no one is listening anymore, so it is a clean shutdown like
   End_of_file on stdin, not an error. *)
exception Stdout_closed

let write_response_line (s : string) : unit =
  try
    print_string s;
    print_newline ();
    flush stdout
  with Sys_error _ -> raise Stdout_closed

(* The whole per-request path (parse -> handle -> serialize) runs under
   a catch-all: one hostile request (deep nesting overflowing the
   parser's stack, a value yojson's writer refuses to serialize) must
   cost that request an internal_error envelope, never the server. The
   fallback envelopes are built from plain strings (plus an id that
   already survived a parse), so serializing THEM cannot itself raise.
   Stack_overflow is an ordinary catchable exception in OCaml and is
   exactly one of the exploits this guards against.

   Request-id echo (contracts/mcp-wire.md): the shim correlates
   responses by id, not arrival order. Under positional matching one
   stray stdout line permanently misattributes every later response.
   The id is echoed verbatim when the request carried one; an id-less
   request (bare-stdin debugging) gets an id-less response. A line that
   cannot be parsed at all has no recoverable id, so its error response
   is id-less too; the shim treats that as a poisoned stream and dies,
   which is the policy, not a bug. *)
let response_text store now (line : string) : string =
  if String.length line > max_request_bytes then
    Yojson.Safe.to_string
      (error_envelope ~error:"request_too_large"
         ~message:
           (Printf.sprintf "request line is %d bytes; the maximum is %d"
              (String.length line) max_request_bytes))
  else
    match Yojson.Safe.from_string line with
    | exception Yojson.Json_error msg ->
        Yojson.Safe.to_string
          (error_envelope ~error:"decode_failure" ~message:msg)
    | exception exn ->
        Yojson.Safe.to_string
          (error_envelope ~error:"internal_error"
             ~message:(Printexc.to_string exn))
    | envelope -> (
        let id =
          match envelope with
          | `Assoc fields -> List.assoc_opt "id" fields
          | _ -> None
        in
        let with_id response =
          match (id, response) with
          | Some id, `Assoc fields -> `Assoc (("id", id) :: fields)
          | _, response -> response
        in
        match
          Yojson.Safe.to_string (with_id (Mcp.handle store now envelope))
        with
        | text -> text
        | exception exn ->
            Yojson.Safe.to_string
              (with_id
                 (error_envelope ~error:"internal_error"
                    ~message:(Printexc.to_string exn))))

let () =
  if
    Array.length Sys.argv > 1 && (Sys.argv.(1) = "--help" || Sys.argv.(1) = "-h")
  then (
    print_endline
      "usage: bin/mcp [schema-config.json]  (one JSON request per stdin line, \
       one response envelope per stdout line)";
    print_endline
      "contracts: specs/001-fact-grounding-log/contracts/mcp-wire.md and \
       mcp-tools.md";
    exit 0);
  (* Without this, the parent closing its read end kills the process
     with SIGPIPE mid-write; ignoring it turns that into the Sys_error
     that write_response_line treats as clean shutdown. *)
  Sys.set_signal Sys.sigpipe Sys.Signal_ignore;
  let schema_path =
    if Array.length Sys.argv > 1 then Some Sys.argv.(1)
    else Sys.getenv_opt "GANTRY_FACTLOG_SCHEMA"
  in
  let log_path =
    Option.value (Sys.getenv_opt "GANTRY_FACTLOG_LOG") ~default:"factlog.jsonl"
  in
  let config = load_config ~schema_path in
  let store = Factlog.open_ ~log_path config in
  try
    while true do
      let line = input_line stdin in
      if String.trim line <> "" then
        let now = Unix.gettimeofday () in
        write_response_line (response_text store now line)
    done
  with End_of_file | Stdout_closed -> ()
