(* bin/mcp: a stdin/stdout JSON loop (one line in, one line out) wiring
   lib/mcp -- same shape as the already-working bin/decide/main.ml. A
   malformed request envelope is a decode error, never a silently-
   guessed default. The shim (shim/gantry-mcp/) spawns this as a child
   process and speaks contracts/mcp-wire.md's envelope to it over this
   same stdin/stdout.

   Attribute Schema / Caller Channel config: loaded from JSON files at
   startup per data-model.md ("a versioned config file"), with a
   built-in default (covering quickstart.md's example attributes) used
   when no override file is given -- this is deliberately a thin,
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
   (the prior behavior) would start the server with a schema missing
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
                    match (List.assoc_opt "attribute" af, List.assoc_opt "value_kind" af) with
                    | Some (`String attribute), Some (`String vk) -> (
                        match value_kind_of_string vk with
                        | None -> fail (Printf.sprintf "attribute %S has unrecognized value_kind %S" attribute vk)
                        | Some value_kind ->
                            let allowed_values =
                              match List.assoc_opt "allowed_values" af with
                              | None -> None
                              | Some (`List vs) ->
                                  Some
                                    (List.map
                                       (function `String s -> s | _ -> fail (Printf.sprintf "attribute %S: allowed_values must be strings" attribute))
                                       vs)
                              | Some _ -> fail (Printf.sprintf "attribute %S: allowed_values must be a list" attribute)
                            in
                            let unit_ =
                              match List.assoc_opt "unit" af with
                              | None -> None
                              | Some (`String u) -> Some u
                              | Some _ -> fail (Printf.sprintf "attribute %S: unit must be a string" attribute)
                            in
                            let max_provenance_class =
                              match List.assoc_opt "max_provenance_class" af with
                              | None -> None
                              | Some (`String s) -> (
                                  match Core.provenance_class_of_string s with
                                  | Some pc -> Some pc
                                  | None -> fail (Printf.sprintf "attribute %S has unrecognized max_provenance_class %S" attribute s))
                              | Some _ -> fail (Printf.sprintf "attribute %S: max_provenance_class must be a string" attribute)
                            in
                            Factlog.{ attribute; value_kind; allowed_values; unit_; max_provenance_class })
                    | _ -> fail "each attribute entry requires attribute and value_kind")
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
                    match (List.assoc_opt "caller_identity" cf, List.assoc_opt "max_provenance_class" cf) with
                    | Some (`String id), Some (`String pcs) -> (
                        match Core.provenance_class_of_string pcs with
                        | Some pc -> (id, pc)
                        | None -> fail (Printf.sprintf "caller_channel %S has unrecognized max_provenance_class %S" id pcs))
                    | _ -> fail "each caller_channel entry requires caller_identity and max_provenance_class")
                | _ -> fail "each caller_channel entry must be a JSON object")
              items
        | None -> []
        | Some _ -> fail "caller_channels must be a list"
      in
      Factlog.{ schema_version; attributes; caller_channels }
  | _ -> fail "config must be a JSON object"

let load_config ~(schema_path : string option) : Factlog.config =
  let raw =
    match schema_path with
    | Some p when Sys.file_exists p -> In_channel.with_open_text p In_channel.input_all
    | _ -> default_schema_json
  in
  config_of_json (Yojson.Safe.from_string raw)

let () =
  let schema_path = if Array.length Sys.argv > 1 then Some Sys.argv.(1) else Sys.getenv_opt "GANTRY_FACTLOG_SCHEMA" in
  let log_path = Option.value (Sys.getenv_opt "GANTRY_FACTLOG_LOG") ~default:"factlog.jsonl" in
  let config = load_config ~schema_path in
  let store = Factlog.open_ ~log_path config in
  try
    while true do
      let line = input_line stdin in
      if String.trim line <> "" then (
        let now = Unix.gettimeofday () in
        let response =
          match Yojson.Safe.from_string line with
          | exception Yojson.Json_error msg ->
              `Assoc [ ("ok", `Bool false); ("error", `Assoc [ ("error", `String "decode_failure"); ("message", `String msg) ]) ]
          | envelope -> Mcp.handle store now envelope
        in
        print_string (Yojson.Safe.to_string response);
        print_newline ();
        flush stdout)
    done
  with End_of_file -> ()
