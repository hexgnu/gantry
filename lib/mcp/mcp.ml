(* MCP tool-server library implementing ADR-0020's integration
   surface; a thin binding layer over factlog's public API. Translates
   contracts/mcp-wire.md's request/response envelope to/from
   contracts/mcp-tools.md's per-tool Input/Output/Error shapes.

   Fail-closed by design, same discipline as bin/decide/main.ml: every
   required field is validated explicitly; a missing/malformed field is
   a decode error, never a silent default. *)

type decode_error = { error : string; message : string option }

let decode_error ?message error : decode_error = { error; message }

let error_to_json (e : decode_error) : Yojson.Safe.t =
  `Assoc (("error", `String e.error) :: match e.message with Some m -> [ ("message", `String m) ] | None -> [])

let ( >>= ) (r : ('a, decode_error) result) (f : 'a -> ('b, decode_error) result) : ('b, decode_error) result =
  match r with Error e -> Error e | Ok x -> f x

let field fields k = List.assoc_opt k fields

let require_string fields k : (string, decode_error) result =
  match field fields k with
  | Some (`String "") -> Error (decode_error "invalid_field" ~message:(Printf.sprintf "%s must not be empty" k))
  | Some (`String s) -> Ok s
  | Some _ -> Error (decode_error "invalid_field" ~message:(Printf.sprintf "%s must be a JSON string" k))
  | None -> Error (decode_error "missing_field" ~message:(Printf.sprintf "%s is required" k))

let optional_string fields k : string option = match field fields k with Some (`String s) -> Some s | _ -> None
let optional_timestamp fields k : float option = match field fields k with Some (`Float f) -> Some f | Some (`Int i) -> Some (float_of_int i) | _ -> None
let optional_int fields k : int option = match field fields k with Some (`Int i) -> Some i | _ -> None

let value_kind_to_string = function Factlog.Str_kind -> "string" | Num_kind -> "number" | Bool_kind -> "boolean" | Enum_kind -> "enum"

(* The wire value is a JSON string/number/boolean per mcp-tools.md -- a
   JSON int converts to [Core.Num] exactly (string_of_int is lossless),
   but a JSON float is rejected outright rather than converted: OCaml's
   float can't represent an arbitrary decimal exactly, and routing it
   through [Printf.sprintf "%g"] silently truncates to 6 significant
   digits before parsing, corrupting the asserted value with no error
   (ADR-0022 forbids float in exactly this kind of replay-sensitive
   path). A fractional numeric value must be sent as a decimal string
   instead. *)
let value_of_json (j : Yojson.Safe.t option) : (Core.value, decode_error) result =
  match j with
  | Some (`String s) -> Ok (Core.Str s)
  | Some (`Int i) -> ( match Core.decimal_of_string (string_of_int i) with Some d -> Ok (Core.Num d) | None -> Error (decode_error "invalid_value"))
  | Some (`Float _) ->
      Error
        (decode_error "invalid_value"
           ~message:"numeric value arrived as a JSON float, which cannot represent an exact decimal -- send it as a decimal string instead (e.g. \"3.14\")")
  | Some (`Bool b) -> Ok (Core.Bool b)
  | Some _ -> Error (decode_error "invalid_field" ~message:"value must be a string, number, or boolean")
  | None -> Error (decode_error "missing_field" ~message:"value is required")

let value_to_json (v : Core.value) : Yojson.Safe.t =
  match v with
  | Core.Str s -> `String s
  | Core.Num d -> `String (Core.string_of_decimal d)
  | Core.Bool b -> `Bool b

let pc_of_json fields k ~default : (Core.provenance_class, decode_error) result =
  match field fields k with
  | None -> ( match default with Some d -> Ok d | None -> Error (decode_error "missing_field" ~message:(Printf.sprintf "%s is required" k)))
  | Some (`String s) -> (
      match Core.provenance_class_of_string s with
      | Some pc -> Ok pc
      | None -> Error (decode_error "invalid_field" ~message:(Printf.sprintf "unrecognized provenance_class %S" s)))
  | Some _ -> Error (decode_error "invalid_field" ~message:(Printf.sprintf "%s must be a string" k))

let assert_error_to_json (e : Factlog.assert_error) : Yojson.Safe.t =
  let base tag extra = `Assoc (("error", `String tag) :: extra) in
  match e with
  | Factlog.Missing_entity -> base "missing_field" [ ("message", `String "entity is required") ]
  | Factlog.Missing_attribute -> base "missing_field" [ ("message", `String "attribute is required") ]
  | Factlog.Unknown_attribute { allowed_attributes } ->
      base "unknown_attribute"
        [
          ("allowed_attributes", `List (List.map (fun a -> `String a) allowed_attributes));
          ("retry_instruction", `String "retry with one of allowed_attributes, or omit this fact if none apply");
        ]
  | Factlog.Value_kind_mismatch { expected_value_kind } ->
      base "value_kind_mismatch"
        [
          ("expected_value_kind", `String (value_kind_to_string expected_value_kind));
          ("retry_instruction", `String "resubmit value in the expected_value_kind shape");
        ]
  | Factlog.Missing_source_span { declared; effective } ->
      base "missing_source_span"
        [
          ("declared_provenance_class", `String (Core.provenance_class_to_string declared));
          ("effective_provenance_class", `String (Core.provenance_class_to_string effective));
          ("retry_instruction", `String "resubmit with source_span.quote set to the exact substring of source_span.source_text that supports this value");
        ]
  | Factlog.Quote_not_in_source { declared; effective } ->
      base "quote_not_in_source"
        [
          ("declared_provenance_class", `String (Core.provenance_class_to_string declared));
          ("effective_provenance_class", `String (Core.provenance_class_to_string effective));
          ("retry_instruction", `String "source_span.quote must be a literal substring of source_span.source_text");
        ]
  | Factlog.Value_not_supported_by_quote { declared; effective } ->
      base "value_not_supported_by_quote"
        [
          ("declared_provenance_class", `String (Core.provenance_class_to_string declared));
          ("effective_provenance_class", `String (Core.provenance_class_to_string effective));
          ("retry_instruction", `String "source_span.quote must itself contain the asserted value");
        ]

let fact_view_to_json (v : Factlog.fact_view) : Yojson.Safe.t =
  `Assoc
    [
      ("value", value_to_json v.value);
      ("transaction_id", `Int v.transaction_id);
      ("timestamp", `Float v.timestamp);
      ("provenance_class", `String (Core.provenance_class_to_string v.provenance_class));
      ("asof", `Float v.asof);
      ("valid_until", match v.valid_until with Some f -> `Float f | None -> `Null);
      ("stale", `Bool v.stale);
    ]

let current_state_to_json (s : Factlog.current_state) : Yojson.Safe.t =
  `Assoc
    [
      ("entity", `String s.entity);
      ("attributes", `Assoc (List.map (fun (a, v) -> (a, fact_view_to_json v)) s.attributes));
      ("as_of_transaction", `Int s.as_of_transaction);
      ("truncated", `Bool s.truncated);
      ("facts_found", `Bool s.facts_found);
    ]

let assert_ok_to_json (ok : Factlog.assert_ok) : Yojson.Safe.t =
  match ok.facts with
  | [ f ] ->
      `Assoc
        [
          ("transaction_id", `Int ok.transaction_id);
          ("timestamp", `Float ok.timestamp);
          ("effective_provenance_class", `String (Core.provenance_class_to_string f.af_effective_provenance_class));
        ]
  | facts ->
      `Assoc
        [
          ("transaction_id", `Int ok.transaction_id);
          ("timestamp", `Float ok.timestamp);
          ( "facts",
            `List
              (List.map
                 (fun (f : Factlog.asserted_fact) ->
                   `Assoc
                     [
                       ("entity", `String f.af_entity);
                       ("attribute", `String f.af_attribute);
                       ("effective_provenance_class", `String (Core.provenance_class_to_string f.af_effective_provenance_class));
                     ])
                 facts) );
        ]

(* --- per-tool handlers --- *)

let handle_get_current (t : Factlog.t) (fields : (string * Yojson.Safe.t) list) (now : float) : (Yojson.Safe.t, decode_error) result =
  require_string fields "entity" >>= fun entity ->
  let attributes = match field fields "attributes" with Some (`List l) -> Some (List.filter_map (function `String s -> Some s | _ -> None) l) | _ -> None in
  let max_attributes = optional_int fields "max_attributes" in
  Ok (current_state_to_json (Factlog.get_current t ~entity ~attributes ~max_attributes ~now))

let handle_get_as_of (t : Factlog.t) (fields : (string * Yojson.Safe.t) list) (now : float) : (Yojson.Safe.t, decode_error) result =
  require_string fields "entity" >>= fun entity ->
  let transaction_id = optional_int fields "transaction_id" in
  let as_of_time = optional_timestamp fields "as_of_time" in
  match Factlog.get_as_of t ~entity ~transaction_id ~as_of_time ~now with
  | Ok s -> Ok (current_state_to_json s)
  | Error `Both_or_neither_time_and_transaction ->
      Error (decode_error "invalid_field" ~message:"exactly one of transaction_id or as_of_time is required")
  | Error `Out_of_range -> Error (decode_error "out_of_range" ~message:"requested transaction/time is beyond the log's latest committed transaction")

let handle_get_history (t : Factlog.t) (fields : (string * Yojson.Safe.t) list) : (Yojson.Safe.t, decode_error) result =
  require_string fields "entity" >>= fun entity ->
  let attribute = optional_string fields "attribute" in
  let max_entries = optional_int fields "max_entries" in
  let entries, truncated = Factlog.get_history t ~entity ~attribute ~max_entries in
  Ok
    (`Assoc
      [
        ("entity", `String entity);
        ( "history",
          `List
            (List.map
               (fun (h : Factlog.history_entry) ->
                 `Assoc
                   [
                     ("attribute", `String h.h_attribute);
                     ("value", value_to_json h.h_value);
                     ("transaction_id", `Int h.h_transaction_id);
                     ("timestamp", `Float h.h_timestamp);
                     ("caller_identity", `String h.h_caller_identity);
                     ("provenance_class", `String (Core.provenance_class_to_string h.h_provenance_class));
                     ("asof", `Float h.h_asof);
                     ("valid_until", match h.h_valid_until with Some f -> `Float f | None -> `Null);
                   ])
               entries) );
        ("truncated", `Bool truncated);
      ])

let handle_get_provenance (t : Factlog.t) (fields : (string * Yojson.Safe.t) list) : (Yojson.Safe.t, decode_error) result =
  require_string fields "entity" >>= fun entity ->
  require_string fields "attribute" >>= fun attribute ->
  let transaction_id = optional_int fields "transaction_id" in
  match Factlog.get_provenance t ~entity ~attribute ~transaction_id with
  | None -> Error (decode_error "not_found" ~message:"no fact recorded for this (entity, attribute, transaction_id)")
  | Some (p : Factlog.provenance) ->
      let pf_json (pf : Factlog.provenance_fact) = `Assoc [ ("value", value_to_json pf.p_value); ("transaction_id", `Int pf.p_transaction_id) ] in
      Ok
        (`Assoc
          (("caller_identity", `String p.caller_identity)
          :: ("timestamp", `Float p.timestamp)
          :: ("transaction_id", `Int p.transaction_id)
          :: ("provenance_class", `String (Core.provenance_class_to_string p.provenance_class))
          :: ("asof", `Float p.asof)
          :: ("valid_until", (match p.valid_until with Some f -> `Float f | None -> `Null))
          :: (match p.supersedes with Some pf -> [ ("supersedes", pf_json pf) ] | None -> [])
          @ (match p.superseded_by with Some pf -> [ ("superseded_by", pf_json pf) ] | None -> [])))

let handle_find_entities (t : Factlog.t) (fields : (string * Yojson.Safe.t) list) : (Yojson.Safe.t, decode_error) result =
  let entity_prefix = optional_string fields "entity_prefix" in
  let attribute = optional_string fields "attribute" in
  let run attribute_value =
    let entities, truncated = Factlog.find_entities t ~entity_prefix ~attribute ~attribute_value ~max_results:1000 in
    Ok (`Assoc [ ("entities", `List (List.map (fun e -> `String e) entities)); ("truncated", `Bool truncated) ])
  in
  match field fields "attribute_value" with
  | Some _ when attribute = None -> Error (decode_error "invalid_field" ~message:"attribute_value requires attribute")
  | Some j -> value_of_json (Some j) >>= fun v -> run (Some v)
  | None ->
      if entity_prefix = None && attribute = None then
        Error (decode_error "invalid_field" ~message:"at least one filter (entity_prefix or attribute) is required")
      else run None

let handle_describe_schema (t : Factlog.t) (fields : (string * Yojson.Safe.t) list) ~(caller_identity : string) : (Yojson.Safe.t, decode_error) result =
  let attribute = optional_string fields "attribute" in
  let entries, schema_version, caller_max = Factlog.describe_schema t ~attribute ~caller_identity in
  Ok
    (`Assoc
      [
        ( "attributes",
          `List
            (List.map
               (fun (e : Factlog.schema_view_entry) ->
                 `Assoc
                   [
                     ("attribute", `String e.sv_attribute);
                     ("value_kind", `String (value_kind_to_string e.sv_value_kind));
                     ("allowed_values", (match e.sv_allowed_values with Some vs -> `List (List.map (fun v -> `String v) vs) | None -> `Null));
                     ("unit", (match e.sv_unit with Some u -> `String u | None -> `Null));
                     ("max_provenance_class", (match e.sv_max_provenance_class with Some pc -> `String (Core.provenance_class_to_string pc) | None -> `Null));
                     ("schema_version", `String schema_version);
                   ])
               entries) );
        ("caller_channel_max_provenance_class", `String (Core.provenance_class_to_string (Option.value caller_max ~default:Core.Llm_extracted)));
      ])

(* --- entry point --- *)

let ok_envelope (result : Yojson.Safe.t) : Yojson.Safe.t = `Assoc [ ("ok", `Bool true); ("result", result) ]
let err_envelope (error : Yojson.Safe.t) : Yojson.Safe.t = `Assoc [ ("ok", `Bool false); ("error", error) ]

(* Full, rich handling of assert_fact/assert_facts lives here rather
   than in the ad-hoc stub above -- building the per-tool error bodies
   (mcp-tools.md's two distinct error shapes) needs direct access to
   the envelope builder, not a generic [decode_error]. *)
let run_assert_fact (t : Factlog.t) (fields : (string * Yojson.Safe.t) list) : Yojson.Safe.t =
  let result =
    require_string fields "entity" >>= fun entity ->
    require_string fields "attribute" >>= fun attribute ->
    value_of_json (field fields "value") >>= fun value ->
    require_string fields "caller_identity" >>= fun caller_identity ->
    pc_of_json fields "provenance_class" ~default:None >>= fun declared_provenance_class ->
    let asof = optional_timestamp fields "asof" in
    let valid_until = optional_timestamp fields "valid_until" in
    let idempotency_key = optional_string fields "idempotency_key" in
    let source_text, quote =
      match field fields "source_span" with
      | Some (`Assoc ss) -> (optional_string ss "source_text", optional_string ss "quote")
      | _ -> (None, None)
    in
    Ok (entity, attribute, value, caller_identity, declared_provenance_class, asof, valid_until, idempotency_key, source_text, quote)
  in
  match result with
  | Error e -> err_envelope (error_to_json e)
  | Ok (entity, attribute, value, caller_identity, declared_provenance_class, asof, valid_until, idempotency_key, source_text, quote) -> (
      let input = Factlog.{ entity; attribute; value; declared_provenance_class; asof; valid_until; quote } in
      match Factlog.assert_fact t ~caller_identity ~idempotency_key ~source_text input with
      | Ok ok -> ok_envelope (assert_ok_to_json ok)
      | Error `Missing_caller_identity -> err_envelope (`Assoc [ ("error", `String "missing_field"); ("message", `String "caller_identity is required") ])
      | Error (`Fact e) ->
          err_envelope
            (match assert_error_to_json e with
            | `Assoc fs -> `Assoc (("entity", `String entity) :: ("attribute", `String attribute) :: fs)
            | other -> other))

let run_assert_facts (t : Factlog.t) (fields : (string * Yojson.Safe.t) list) : Yojson.Safe.t =
  let result =
    require_string fields "caller_identity" >>= fun caller_identity ->
    let idempotency_key = optional_string fields "idempotency_key" in
    let source_text = optional_string fields "source_text" in
    match field fields "facts" with
    | Some (`List items) ->
        let parsed =
          List.map
            (fun item ->
              match item with
              | `Assoc ff ->
                  require_string ff "entity" >>= fun entity ->
                  require_string ff "attribute" >>= fun attribute ->
                  value_of_json (field ff "value") >>= fun value ->
                  pc_of_json ff "provenance_class" ~default:None >>= fun declared_provenance_class ->
                  let asof = optional_timestamp ff "asof" in
                  let valid_until = optional_timestamp ff "valid_until" in
                  let quote = optional_string ff "quote" in
                  Ok Factlog.{ entity; attribute; value; declared_provenance_class; asof; valid_until; quote }
              | _ -> Error (decode_error "invalid_field" ~message:"each entry in facts must be a JSON object"))
            items
        in
        let errs = List.filter_map (function Error e -> Some e | Ok _ -> None) parsed in
        ( match errs with
        | e :: _ -> Error e
        | [] -> Ok (caller_identity, idempotency_key, source_text, List.filter_map (function Ok i -> Some i | Error _ -> None) parsed))
    | _ -> Error (decode_error "missing_field" ~message:"facts is required")
  in
  match result with
  | Error e -> err_envelope (error_to_json e)
  | Ok (caller_identity, idempotency_key, source_text, inputs) -> (
      match Factlog.assert_facts t ~caller_identity ~idempotency_key ~source_text inputs with
      | Ok ok -> ok_envelope (assert_ok_to_json ok)
      | Error `Missing_caller_identity -> err_envelope (`Assoc [ ("error", `String "missing_field"); ("message", `String "caller_identity is required") ])
      | Error `Empty_batch -> err_envelope (`Assoc [ ("error", `String "invalid_field"); ("message", `String "facts must be a non-empty array") ])
      | Error (`Facts errs) ->
          err_envelope
            (`Assoc
              [
                ("error", `String "batch_rejected");
                ( "rejected_facts",
                  `List
                    (List.map
                       (fun (i, e) ->
                         let input = List.nth inputs i in
                         match assert_error_to_json e with
                         | `Assoc fs -> `Assoc (("entity", `String input.entity) :: ("attribute", `String input.attribute) :: fs)
                         | other -> other)
                       errs) );
              ]))

let handle (t : Factlog.t) (now : float) (envelope : Yojson.Safe.t) : Yojson.Safe.t =
  match envelope with
  | `Assoc top -> (
      match (field top "tool", field top "params") with
      | Some (`String tool), Some (`Assoc fields) -> (
          match tool with
          | "assert_fact" -> run_assert_fact t fields
          | "assert_facts" -> run_assert_facts t fields
          | "get_current" -> ( match handle_get_current t fields now with Ok r -> ok_envelope r | Error e -> err_envelope (error_to_json e))
          | "get_as_of" -> ( match handle_get_as_of t fields now with Ok r -> ok_envelope r | Error e -> err_envelope (error_to_json e))
          | "get_history" -> ( match handle_get_history t fields with Ok r -> ok_envelope r | Error e -> err_envelope (error_to_json e))
          | "get_provenance" -> ( match handle_get_provenance t fields with Ok r -> ok_envelope r | Error e -> err_envelope (error_to_json e))
          | "find_entities" -> ( match handle_find_entities t fields with Ok r -> ok_envelope r | Error e -> err_envelope (error_to_json e))
          | "describe_schema" -> (
              match require_string fields "caller_identity" with
              | Error e -> err_envelope (error_to_json e)
              | Ok caller_identity -> (
                  match handle_describe_schema t fields ~caller_identity with Ok r -> ok_envelope r | Error e -> err_envelope (error_to_json e)))
          | other -> err_envelope (`Assoc [ ("error", `String "unknown_tool"); ("message", `String (Printf.sprintf "unknown tool %S" other)) ]))
      | Some (`String _), _ -> err_envelope (`Assoc [ ("error", `String "invalid_field"); ("message", `String "params must be a JSON object") ])
      | _ -> err_envelope (`Assoc [ ("error", `String "missing_field"); ("message", `String "tool is required") ]))
  | _ -> err_envelope (`Assoc [ ("error", `String "decode_failure"); ("message", `String "request envelope must be a JSON object") ])
