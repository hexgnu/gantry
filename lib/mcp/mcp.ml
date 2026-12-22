(* MCP tool-server library implementing ADR-0020's integration
   surface: a thin binding layer over factlog's public API, plus
   decide's Gate/Wire for the evaluate tool. Translates
   contracts/mcp-wire.md's request/response envelope to/from
   contracts/mcp-tools.md's per-tool Input/Output/Error shapes.
   Decoding is fail-closed via Jsondec (see jsondec.mli). *)

open Jsondec

let value_kind_to_string = function
  | Factlog.Str_kind -> "string"
  | Num_kind -> "number"
  | Bool_kind -> "boolean"
  | Enum_kind -> "enum"

(* The wire value is a JSON string/number/boolean per mcp-tools.md. A
   JSON int converts to [Core.Num] exactly (string_of_int is lossless),
   but a JSON float is rejected outright rather than converted: OCaml's
   float can't represent an arbitrary decimal exactly, and routing it
   through [Printf.sprintf "%g"] silently truncates to 6 significant
   digits before parsing, corrupting the asserted value with no error
   (ADR-0022 forbids float in exactly this kind of replay-sensitive
   path). A fractional numeric value must be sent as a decimal string
   instead. *)
let value_of_json (j : Yojson.Safe.t option) : (Core.value, decode_error) result
    =
  match j with
  | Some (`String s) -> Ok (Core.Str s)
  | Some (`Int i) -> (
      match Core.decimal_of_string (string_of_int i) with
      | Some d -> Ok (Core.Num d)
      | None -> Error (decode_error "invalid_value"))
  | Some (`Float _) ->
      Error
        (decode_error "invalid_value"
           ~message:
             "numeric value arrived as a JSON float, which cannot represent an \
              exact decimal; send it as a decimal string instead (e.g. \
              \"3.14\")")
  | Some (`Bool b) -> Ok (Core.Bool b)
  | Some _ ->
      Error
        (decode_error "invalid_field"
           ~message:"value must be a string, number, or boolean")
  | None -> Error (decode_error "missing_field" ~message:"value is required")

let value_to_json (v : Core.value) : Yojson.Safe.t =
  match v with
  | Core.Str s -> `String s
  | Core.Num d -> `String (Core.string_of_decimal d)
  | Core.Bool b -> `Bool b

let pc_of_json fields k ~default : (Core.provenance_class, decode_error) result
    =
  match field fields k with
  | None -> (
      match default with
      | Some d -> Ok d
      | None ->
          Error
            (decode_error "missing_field"
               ~message:(Printf.sprintf "%s is required" k)))
  | Some (`String s) -> (
      match Core.provenance_class_of_string s with
      | Some pc -> Ok pc
      | None ->
          Error
            (decode_error "invalid_field"
               ~message:(Printf.sprintf "unrecognized provenance_class %S" s)))
  | Some _ ->
      Error
        (decode_error "invalid_field"
           ~message:(Printf.sprintf "%s must be a string" k))

(* [attribute_vocabulary_inline]: assert_fact embeds the full
   allowed_attributes list in its one unknown_attribute error; a BATCH
   rejection must not repeat the whole vocabulary per rejected fact (a
   measured 121x response amplification: schema size x rejected count).
   run_assert_facts passes false and emits the list once at the
   batch_rejected envelope instead. *)
let assert_error_to_json ?(attribute_vocabulary_inline = true)
    (e : Factlog.assert_error) : Yojson.Safe.t =
  let base tag extra = `Assoc (("error", `String tag) :: extra) in
  match e with
  | Factlog.Missing_entity ->
      base "missing_field" [ ("message", `String "entity is required") ]
  | Factlog.Missing_attribute ->
      base "missing_field" [ ("message", `String "attribute is required") ]
  | Factlog.Empty_string_value ->
      base "empty_string_value"
        [
          ( "retry_instruction",
            `String
              "empty strings are never valid fact values; resubmit with a real \
               value, or omit this fact if no value is known" );
        ]
  | Factlog.Unknown_attribute { allowed_attributes } ->
      if attribute_vocabulary_inline then
        base "unknown_attribute"
          [
            ( "allowed_attributes",
              `List (List.map (fun a -> `String a) allowed_attributes) );
            ( "retry_instruction",
              `String
                "retry with one of allowed_attributes, or omit this fact if \
                 none apply" );
          ]
      else
        base "unknown_attribute"
          [
            ( "retry_instruction",
              `String
                "retry with one of the response's top-level \
                 allowed_attributes, or omit this fact if none apply" );
          ]
  | Factlog.Value_kind_mismatch { expected_value_kind } ->
      let retry_instruction =
        match expected_value_kind with
        | Factlog.Num_kind ->
            "resubmit value as a JSON integer or a decimal string (e.g. \
             \"3.5\") that parses as an exact decimal"
        | Str_kind | Bool_kind | Enum_kind ->
            "resubmit value in the expected_value_kind shape"
      in
      base "value_kind_mismatch"
        [
          ( "expected_value_kind",
            `String (value_kind_to_string expected_value_kind) );
          ("retry_instruction", `String retry_instruction);
        ]
  | Factlog.Enum_value_not_allowed { given; allowed_values } ->
      (* Distinct from value_kind_mismatch: the KIND was right (a string
         against an enum attribute); the specific VALUE is outside the
         closed set. The mismatch retry_instruction ("resubmit in the
         expected_value_kind shape") cannot be followed here, so this
         error names the real fix and carries the allowed list. *)
      base "enum_value_not_allowed"
        [
          ("given", `String given);
          ( "allowed_values",
            `List (List.map (fun v -> `String v) allowed_values) );
          ( "retry_instruction",
            `String
              (Printf.sprintf
                 "%S is not in this enum attribute's allowed_values; resubmit \
                  with value set to one of allowed_values"
                 given) );
        ]
  | Factlog.Missing_source_span { declared; effective } ->
      base "missing_source_span"
        [
          ( "declared_provenance_class",
            `String (Core.provenance_class_to_string declared) );
          ( "effective_provenance_class",
            `String (Core.provenance_class_to_string effective) );
          ( "retry_instruction",
            `String
              "resubmit with source_span.quote set to the exact substring of \
               source_span.source_text that supports this value" );
        ]
  | Factlog.Quote_not_in_source { declared; effective } ->
      base "quote_not_in_source"
        [
          ( "declared_provenance_class",
            `String (Core.provenance_class_to_string declared) );
          ( "effective_provenance_class",
            `String (Core.provenance_class_to_string effective) );
          ( "retry_instruction",
            `String
              "source_span.quote must be a literal substring of \
               source_span.source_text" );
        ]
  | Factlog.Value_not_supported_by_quote { declared; effective } ->
      base "value_not_supported_by_quote"
        [
          ( "declared_provenance_class",
            `String (Core.provenance_class_to_string declared) );
          ( "effective_provenance_class",
            `String (Core.provenance_class_to_string effective) );
          ( "retry_instruction",
            `String
              "source_span.quote must itself contain the asserted value; a \
               numeric value must appear as a standalone number (decimal-equal \
               spellings count: \"3.50\" supports 3.5; \"13.57\" does not)" );
        ]
  | Factlog.Quote_too_long { limit_bytes; length_bytes } ->
      base "quote_too_long"
        [
          ("limit_bytes", `Int limit_bytes);
          ("length_bytes", `Int length_bytes);
          ( "retry_instruction",
            `String
              (Printf.sprintf
                 "resubmit with quote at most %d bytes: quote only the minimal \
                  span that supports the value"
                 limit_bytes) );
        ]
  | Factlog.Valid_until_not_after_asof { asof; valid_until } ->
      base "valid_until_not_after_asof"
        [
          ("asof", `Float asof);
          ("valid_until", `Float valid_until);
          ( "retry_instruction",
            `String
              "valid_until must be strictly after asof when both are given; \
               fix whichever end of the validity window is wrong" );
        ]
  | Factlog.Duplicate_in_batch { other_index } ->
      base "duplicate_in_batch"
        [
          ("other_index", `Int other_index);
          ( "retry_instruction",
            `String
              (Printf.sprintf
                 "this fact and facts[%d] assert the same (entity, attribute); \
                  one transaction records one row per key: merge them into a \
                  single entry, or assert the correction in a separate call"
                 other_index) );
        ]

(* Call-level assert errors shared verbatim by assert_fact and
   assert_facts: one serializer so the two tools can never drift. *)
let shared_assert_error_to_json
    (e :
      [ `Source_text_too_long of Factlog.length_violation
      | `Idempotency_key_too_long of Factlog.length_violation
      | `Idempotency_table_full
      | `Idempotency_key_reuse
      | `Commit_io_failure of string ]) : Yojson.Safe.t =
  match e with
  | `Idempotency_key_too_long
      ({ limit_bytes; length_bytes } : Factlog.length_violation) ->
      `Assoc
        [
          ("error", `String "idempotency_key_too_long");
          ("limit_bytes", `Int limit_bytes);
          ("length_bytes", `Int length_bytes);
          ( "retry_instruction",
            `String
              (Printf.sprintf
                 "resubmit with an idempotency_key of at most %d bytes (an \
                  opaque id, not a payload)"
                 limit_bytes) );
        ]
  | `Idempotency_table_full ->
      `Assoc
        [
          ("error", `String "idempotency_table_full");
          ( "message",
            `String
              (Printf.sprintf
                 "the server already holds %d idempotency keys committed \
                  within the last %d days (the replay window); more keyed \
                  requests than that in one window is an overload, so new keys \
                  are refused until existing keys age past the window"
                 Factlog.max_idempotency_entries Factlog.idempotency_window_days)
          );
          ( "retry_instruction",
            `String
              (Printf.sprintf
                 "resubmit without an idempotency_key, or retry later: keys \
                  older than the %d-day window are evicted automatically"
                 Factlog.idempotency_window_days) );
        ]
  | `Source_text_too_long
      ({ limit_bytes; length_bytes } : Factlog.length_violation) ->
      `Assoc
        [
          ("error", `String "source_text_too_long");
          ("limit_bytes", `Int limit_bytes);
          ("length_bytes", `Int length_bytes);
          ( "retry_instruction",
            `String
              (Printf.sprintf
                 "resubmit with source_text at most %d bytes: send only the \
                  excerpt containing the quote(s)"
                 limit_bytes) );
        ]
  | `Idempotency_key_reuse ->
      `Assoc
        [
          ("error", `String "idempotency_key_reuse");
          ( "message",
            `String
              "this idempotency_key was already used by this caller for a \
               different payload; nothing was committed" );
          ( "retry_instruction",
            `String
              "resubmit with a fresh idempotency_key, or resend the original \
               payload byte-identically to replay its result" );
        ]
  | `Commit_io_failure msg ->
      `Assoc
        [
          ("error", `String "commit_io_failure");
          ( "message",
            `String
              (Printf.sprintf
                 "writing the transaction log failed (%s); nothing was \
                  committed and in-memory state is unchanged"
                 msg) );
          ( "retry_instruction",
            `String
              "retry the same request (reuse the same idempotency_key) once \
               the server's storage is healthy" );
        ]

(* Read-back trust marking: read responses return caller-supplied
   strings verbatim, and the shim renders the whole payload as one text
   block to the model. A string VALUE whose provenance is llm_extracted
   or attested is caller/document text, not an operator-vetted fact, so
   the top-level untrusted_content flag tells the consumer (shim/client)
   the payload needs delimiting before it is shown to a model.
   Mechanical by design: provenance class + value shape, no content
   inspection. Persisted quotes/source_texts are raw document text and
   always count. *)
let value_is_untrusted (v : Core.value) (pc : Core.provenance_class) : bool =
  match (v, pc) with
  | Core.Str _, (Core.Llm_extracted | Core.Attested) -> true
  | _ -> false

let fact_view_to_json (v : Factlog.fact_view) : Yojson.Safe.t =
  `Assoc
    [
      ("value", value_to_json v.value);
      ("transaction_id", `Int v.transaction_id);
      ("timestamp", `Float v.timestamp);
      ( "provenance_class",
        `String (Core.provenance_class_to_string v.provenance_class) );
      ("asof", `Float v.asof);
      ( "valid_until",
        match v.valid_until with Some f -> `Float f | None -> `Null );
      ("stale", `Bool v.stale);
    ]

let current_state_to_json (s : Factlog.current_state) : Yojson.Safe.t =
  `Assoc
    [
      ("entity", `String s.entity);
      ( "attributes",
        `Assoc (List.map (fun (a, v) -> (a, fact_view_to_json v)) s.attributes)
      );
      ("as_of_transaction", `Int s.as_of_transaction);
      ("truncated", `Bool s.truncated);
      ("facts_found", `Bool s.facts_found);
      ( "untrusted_content",
        `Bool
          (List.exists
             (fun ((_, v) : string * Factlog.fact_view) ->
               value_is_untrusted v.value v.provenance_class)
             s.attributes) );
    ]

let assert_ok_to_json (ok : Factlog.assert_ok) : Yojson.Safe.t =
  match ok.facts with
  | [ f ] ->
      `Assoc
        [
          ("transaction_id", `Int ok.transaction_id);
          ("timestamp", `Float ok.timestamp);
          ( "effective_provenance_class",
            `String
              (Core.provenance_class_to_string f.af_effective_provenance_class)
          );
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
                       ( "effective_provenance_class",
                         `String
                           (Core.provenance_class_to_string
                              f.af_effective_provenance_class) );
                     ])
                 facts) );
        ]

(* --- per-tool handlers --- *)

(* get_current's attributes filter: a non-string entry is a decode
   error, never silently filter_mapped away. Dropping it would turn a
   typo'd filter into a shorter answer the caller mistakes for
   complete. *)
let optional_string_list fields k : (string list option, decode_error) result =
  match field fields k with
  | None -> Ok None
  | Some (`List l) ->
      List.fold_right
        (fun item acc ->
          acc >>= fun tl ->
          match item with
          | `String s -> Ok (s :: tl)
          | _ ->
              Error
                (decode_error "invalid_field"
                   ~message:
                     (Printf.sprintf "every entry in %s must be a JSON string" k)))
        l (Ok [])
      >>= fun l -> Ok (Some l)
  | Some _ ->
      Error
        (decode_error "invalid_field"
           ~message:(Printf.sprintf "%s must be a JSON array of strings" k))

(* A negative response cap is a caller bug and is a typed error, never
   an empty-but-truncated answer: letting it reach the generic
   "total > m" comparison yields an empty, truncated:true result,
   indistinguishable from "entity has nothing", which is exactly the
   silent-wrong-answer shape this surface forbids. *)
let optional_count (fields : (string * Yojson.Safe.t) list) (k : string) :
    (int option, decode_error) result =
  optional_int fields k >>= function
  | Some n when n < 0 ->
      Error
        (decode_error "invalid_field"
           ~message:(Printf.sprintf "%s must be a non-negative integer" k))
  | v -> Ok v

let handle_get_current (t : Factlog.t) (fields : (string * Yojson.Safe.t) list)
    (now : float) : (Yojson.Safe.t, decode_error) result =
  require_string fields "entity" >>= fun entity ->
  optional_string_list fields "attributes" >>= fun attributes ->
  optional_count fields "max_attributes" >>= fun max_attributes ->
  Ok
    (current_state_to_json
       (Factlog.get_current t ~entity ~attributes ~max_attributes ~now))

let handle_get_as_of (t : Factlog.t) (fields : (string * Yojson.Safe.t) list)
    (now : float) : (Yojson.Safe.t, decode_error) result =
  require_string fields "entity" >>= fun entity ->
  optional_int fields "transaction_id" >>= fun transaction_id ->
  optional_timestamp fields "as_of_time" >>= fun as_of_time ->
  match Factlog.get_as_of t ~entity ~transaction_id ~as_of_time ~now with
  | Ok s -> Ok (current_state_to_json s)
  | Error `Both_or_neither_time_and_transaction ->
      Error
        (decode_error "invalid_field"
           ~message:"exactly one of transaction_id or as_of_time is required")
  | Error `Transaction_out_of_range ->
      Error
        (decode_error "out_of_range"
           ~message:
             "requested transaction_id is beyond the log's latest committed \
              transaction")
  | Error `Time_in_future ->
      Error
        (decode_error "out_of_range"
           ~message:
             "as_of_time is in the future; time-travel queries can only look \
              backward from now")

let handle_get_history (t : Factlog.t) (fields : (string * Yojson.Safe.t) list)
    : (Yojson.Safe.t, decode_error) result =
  require_string fields "entity" >>= fun entity ->
  optional_string fields "attribute" >>= fun attribute ->
  optional_count fields "max_entries" >>= fun max_entries ->
  let entries, truncated =
    Factlog.get_history t ~entity ~attribute ~max_entries
  in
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
                      ( "provenance_class",
                        `String
                          (Core.provenance_class_to_string h.h_provenance_class)
                      );
                      ("asof", `Float h.h_asof);
                      ( "valid_until",
                        match h.h_valid_until with
                        | Some f -> `Float f
                        | None -> `Null );
                    ])
                entries) );
         ("truncated", `Bool truncated);
         ( "untrusted_content",
           `Bool
             (List.exists
                (fun (h : Factlog.history_entry) ->
                  value_is_untrusted h.h_value h.h_provenance_class)
                entries) );
       ])

let handle_get_provenance (t : Factlog.t)
    (fields : (string * Yojson.Safe.t) list) :
    (Yojson.Safe.t, decode_error) result =
  require_string fields "entity" >>= fun entity ->
  require_string fields "attribute" >>= fun attribute ->
  optional_int fields "transaction_id" >>= fun transaction_id ->
  match Factlog.get_provenance t ~entity ~attribute ~transaction_id with
  | None ->
      Error
        (decode_error "not_found"
           ~message:
             "no fact recorded for this (entity, attribute, transaction_id)")
  | Some (p : Factlog.provenance_view) ->
      let pf_json (pf : Factlog.provenance_fact) =
        `Assoc
          [
            ("value", value_to_json pf.p_value);
            ("transaction_id", `Int pf.p_transaction_id);
            ( "provenance_class",
              `String (Core.provenance_class_to_string pf.p_provenance_class) );
          ]
      in
      let pf_untrusted (pf : Factlog.provenance_fact option) =
        match pf with
        | Some pf -> value_is_untrusted pf.p_value pf.p_provenance_class
        | None -> false
      in
      let untrusted =
        p.quote <> None || p.source_text <> None || pf_untrusted p.supersedes
        || pf_untrusted p.superseded_by
      in
      Ok
        (`Assoc
           (("caller_identity", `String p.caller_identity)
           :: ("timestamp", `Float p.timestamp)
           :: ("transaction_id", `Int p.transaction_id)
           :: ( "provenance_class",
                `String (Core.provenance_class_to_string p.provenance_class) )
           :: ("asof", `Float p.asof)
           :: ( "valid_until",
                match p.valid_until with Some f -> `Float f | None -> `Null )
           :: ("untrusted_content", `Bool untrusted)
           :: ((match p.quote with
                 | Some q -> [ ("quote", `String q) ]
                 | None -> [])
              @ (match p.source_text with
                | Some st -> [ ("source_text", `String st) ]
                | None -> [])
              @ (match p.supersedes with
                | Some pf -> [ ("supersedes", pf_json pf) ]
                | None -> [])
              @
              match p.superseded_by with
              | Some pf -> [ ("superseded_by", pf_json pf) ]
              | None -> [])))

let handle_find_entities (t : Factlog.t)
    (fields : (string * Yojson.Safe.t) list) :
    (Yojson.Safe.t, decode_error) result =
  optional_string fields "entity_prefix" >>= fun entity_prefix ->
  optional_string fields "attribute" >>= fun attribute ->
  let run attribute_value =
    let entities, truncated =
      Factlog.find_entities t ~entity_prefix ~attribute ~attribute_value
        ~max_results:1000
    in
    Ok
      (`Assoc
         [
           ("entities", `List (List.map (fun e -> `String e) entities));
           ("truncated", `Bool truncated);
         ])
  in
  match field fields "attribute_value" with
  | Some _ when attribute = None ->
      Error
        (decode_error "invalid_field"
           ~message:"attribute_value requires attribute")
  | Some j -> value_of_json (Some j) >>= fun v -> run (Some v)
  | None ->
      if entity_prefix = None && attribute = None then
        Error
          (decode_error "invalid_field"
             ~message:
               "at least one filter (entity_prefix or attribute) is required")
      else run None

let handle_describe_schema (t : Factlog.t)
    (fields : (string * Yojson.Safe.t) list) ~(caller_identity : string) :
    (Yojson.Safe.t, decode_error) result =
  optional_string fields "attribute" >>= fun attribute ->
  let entries, schema_version, caller_max =
    Factlog.describe_schema t ~attribute ~caller_identity
  in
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
                      ( "value_kind",
                        `String (value_kind_to_string e.sv_value_kind) );
                      ( "allowed_values",
                        match e.sv_allowed_values with
                        | Some vs -> `List (List.map (fun v -> `String v) vs)
                        | None -> `Null );
                      ( "unit",
                        match e.sv_unit with
                        | Some u -> `String u
                        | None -> `Null );
                      ( "max_provenance_class",
                        match e.sv_max_provenance_class with
                        | Some pc ->
                            `String (Core.provenance_class_to_string pc)
                        | None -> `Null );
                      ("schema_version", `String schema_version);
                    ])
                entries) );
         ( "caller_channel_max_provenance_class",
           `String
             (Core.provenance_class_to_string
                (Option.value caller_max ~default:Core.Llm_extracted)) );
       ])

(* --- entry point --- *)

let ok_envelope (result : Yojson.Safe.t) : Yojson.Safe.t =
  `Assoc [ ("ok", `Bool true); ("result", result) ]

let err_envelope (error : Yojson.Safe.t) : Yojson.Safe.t =
  `Assoc [ ("ok", `Bool false); ("error", error) ]

(* Naming split: handle_* returns (result, decode_error) result and the
   dispatcher wraps it in an envelope; run_* builds its own complete
   envelopes, because the assert tools' per-tool error bodies
   (mcp-tools.md's distinct error shapes) need direct access to the
   envelope builder, not a generic [decode_error]. *)
let run_assert_fact (t : Factlog.t) (fields : (string * Yojson.Safe.t) list) :
    Yojson.Safe.t =
  let result =
    require_string fields "entity" >>= fun entity ->
    require_string fields "attribute" >>= fun attribute ->
    value_of_json (field fields "value") >>= fun value ->
    require_string fields "caller_identity" >>= fun caller_identity ->
    pc_of_json fields "provenance_class" ~default:None
    >>= fun declared_provenance_class ->
    optional_timestamp fields "asof" >>= fun asof ->
    optional_timestamp fields "valid_until" >>= fun valid_until ->
    optional_string fields "idempotency_key" >>= fun idempotency_key ->
    (match field fields "source_span" with
      | None -> Ok (None, None)
      | Some (`Assoc ss) ->
          optional_string ss "source_text" >>= fun source_text ->
          optional_string ss "quote" >>= fun quote -> Ok (source_text, quote)
      | Some _ ->
          Error
            (decode_error "invalid_field"
               ~message:
                 "source_span must be a JSON object with source_text and quote"))
    >>= fun (source_text, quote) ->
    Ok
      ( entity,
        attribute,
        value,
        caller_identity,
        declared_provenance_class,
        asof,
        valid_until,
        idempotency_key,
        source_text,
        quote )
  in
  match result with
  | Error e -> err_envelope (error_to_json e)
  | Ok
      ( entity,
        attribute,
        value,
        caller_identity,
        declared_provenance_class,
        asof,
        valid_until,
        idempotency_key,
        source_text,
        quote ) -> (
      let input =
        Factlog.
          {
            entity;
            attribute;
            value;
            declared_provenance_class;
            asof;
            valid_until;
            quote;
          }
      in
      match
        Factlog.assert_fact t ~caller_identity ~idempotency_key ~source_text
          input
      with
      | Ok ok -> ok_envelope (assert_ok_to_json ok)
      | Error `Missing_caller_identity ->
          err_envelope
            (`Assoc
               [
                 ("error", `String "missing_field");
                 ("message", `String "caller_identity is required");
               ])
      | Error
          (( `Source_text_too_long _ | `Idempotency_key_too_long _
           | `Idempotency_table_full | `Idempotency_key_reuse
           | `Commit_io_failure _ ) as e) ->
          err_envelope (shared_assert_error_to_json e)
      | Error (`Fact e) ->
          err_envelope
            (match assert_error_to_json e with
            | `Assoc fs ->
                `Assoc
                  (("entity", `String entity)
                  :: ("attribute", `String attribute)
                  :: fs)
            | other -> other))

let run_assert_facts (t : Factlog.t) (fields : (string * Yojson.Safe.t) list) :
    Yojson.Safe.t =
  let result =
    require_string fields "caller_identity" >>= fun caller_identity ->
    optional_string fields "idempotency_key" >>= fun idempotency_key ->
    optional_string fields "source_text" >>= fun source_text ->
    match field fields "facts" with
    | Some (`List items) -> (
        let parsed =
          List.map
            (fun item ->
              match item with
              | `Assoc ff ->
                  require_string ff "entity" >>= fun entity ->
                  require_string ff "attribute" >>= fun attribute ->
                  value_of_json (field ff "value") >>= fun value ->
                  pc_of_json ff "provenance_class" ~default:None
                  >>= fun declared_provenance_class ->
                  optional_timestamp ff "asof" >>= fun asof ->
                  optional_timestamp ff "valid_until" >>= fun valid_until ->
                  optional_string ff "quote" >>= fun quote ->
                  Ok
                    Factlog.
                      {
                        entity;
                        attribute;
                        value;
                        declared_provenance_class;
                        asof;
                        valid_until;
                        quote;
                      }
              | _ ->
                  Error
                    (decode_error "invalid_field"
                       ~message:"each entry in facts must be a JSON object"))
            items
        in
        let errs =
          List.filter_map (function Error e -> Some e | Ok _ -> None) parsed
        in
        match errs with
        | e :: _ -> Error e
        | [] ->
            Ok
              ( caller_identity,
                idempotency_key,
                source_text,
                List.filter_map
                  (function Ok i -> Some i | Error _ -> None)
                  parsed ))
    | _ -> Error (decode_error "missing_field" ~message:"facts is required")
  in
  match result with
  | Error e -> err_envelope (error_to_json e)
  | Ok (caller_identity, idempotency_key, source_text, inputs) -> (
      match
        Factlog.assert_facts t ~caller_identity ~idempotency_key ~source_text
          inputs
      with
      | Ok ok -> ok_envelope (assert_ok_to_json ok)
      | Error `Missing_caller_identity ->
          err_envelope
            (`Assoc
               [
                 ("error", `String "missing_field");
                 ("message", `String "caller_identity is required");
               ])
      | Error `Empty_batch ->
          err_envelope
            (`Assoc
               [
                 ("error", `String "invalid_field");
                 ("message", `String "facts must be a non-empty array");
               ])
      | Error
          (( `Source_text_too_long _ | `Idempotency_key_too_long _
           | `Idempotency_table_full | `Idempotency_key_reuse
           | `Commit_io_failure _ ) as e) ->
          err_envelope (shared_assert_error_to_json e)
      | Error (`Facts errs) ->
          (* allowed_attributes appears ONCE at the envelope, never per
             rejected fact: embedding the vocabulary in every
             unknown_attribute error makes the response O(schema x
             rejected), a measured 121x amplification. It is the same
             list for every fact by construction. *)
          let allowed_attributes =
            List.find_map
              (fun ((_, e) : int * Factlog.assert_error) ->
                match e with
                | Factlog.Unknown_attribute { allowed_attributes } ->
                    Some allowed_attributes
                | _ -> None)
              errs
          in
          err_envelope
            (`Assoc
               ([
                  ("error", `String "batch_rejected");
                  ( "rejected_facts",
                    `List
                      (List.map
                         (fun (i, e) ->
                           let input = List.nth inputs i in
                           match
                             assert_error_to_json
                               ~attribute_vocabulary_inline:false e
                           with
                           | `Assoc fs ->
                               `Assoc
                                 (("entity", `String input.entity)
                                 :: ("attribute", `String input.attribute)
                                 :: fs)
                           | other -> other)
                         errs) );
                ]
               @
               match allowed_attributes with
               | Some attrs ->
                   [
                     ( "allowed_attributes",
                       `List (List.map (fun a -> `String a) attrs) );
                   ]
               | None -> [])))

(* --- evaluate (ADR-0020's Decide-stage tool) --------------------------

   The store-backed assembly path: evidence comes ONLY from
   Factlog.evidence_for, typed, currency-checked at evaluated_at, and
   carrying the provenance the store recorded at assert time (ceilings
   applied), never a class the caller declares at read time. There is
   deliberately no evidence parameter; caller-supplied evidence is
   bin/decide's explicitly-labeled CLI mode for the benchmark kernel.
   Every store gap flows through Gate.evaluate_gated, the same
   stop-work gate bin/decide uses, so the two assembly points cannot
   drift on what blocks a verdict. *)

let reason_of_gap ~(entity : string) ~(attribute : string)
    ~(evaluated_at : float) (gap : Factlog.gap) : string =
  match gap with
  | Factlog.Gap_absent ->
      Printf.sprintf "no committed %s fact for %s" attribute entity
  | Factlog.Gap_stale { valid_until } ->
      Printf.sprintf "valid_until %f is before evaluated_at %f" valid_until
        evaluated_at
  | Factlog.Gap_not_yet_effective { asof } ->
      Printf.sprintf "takes effect at %f, evaluated at %f" asof evaluated_at
  | Factlog.Gap_conflicting { transaction_id; values } ->
      Printf.sprintf "transaction %d committed conflicting values (%s)"
        transaction_id
        (String.concat ", " (List.map Core.string_of_value values))
  | Factlog.Gap_ungroundable { reason } -> reason

let cited_fact_to_json (cited : Factlog.cited_fact) : Yojson.Safe.t =
  let term = Core.current_fact_term cited.Factlog.cf_fact in
  let p = Core.fact_provenance term in
  let v = Core.fact_validity term in
  `Assoc
    [
      ("entity", `String (Core.fact_entity term));
      ("attribute", `String (Core.fact_attribute term));
      ("value", value_to_json (Core.fact_value term));
      ( "provenance_class",
        `String (Core.provenance_class_to_string p.Core.provenance_class) );
      ("asserted_by", `String p.Core.asserted_by);
      ("transaction_id", `Int cited.Factlog.cf_transaction_id);
      ("asof", `Float v.Core.asof);
      ( "valid_until",
        match v.Core.valid_until with Some vu -> `Float vu | None -> `Null );
    ]

let handle_evaluate (t : Factlog.t) (fields : (string * Yojson.Safe.t) list)
    (now : float) : (Yojson.Safe.t, decode_error) result =
  (match field fields "evidence" with
    | Some _ ->
        Error
          (decode_error "invalid_field"
             ~message:
               "evaluate reads evidence from the fact store; an evidence \
                parameter is not accepted (caller-supplied evidence is \
                bin/decide's CLI mode)")
    | None -> Ok ())
  >>= fun () ->
  require_string fields "rule_set_version" >>= fun rule_set_version ->
  optional_timestamp fields "evaluated_at" >>= fun evaluated_at ->
  let evaluated_at = Option.value evaluated_at ~default:now in
  optional_int fields "transaction_id" >>= fun transaction_id ->
  (* Pin validation mirrors get_as_of's, same wording: a pin beyond the
     latest committed transaction is out_of_range, never a silent clamp
     to head. transaction_id and evaluated_at are independent axes: the
     pin decides WHICH facts exist, evaluated_at decides WHEN currency
     is judged. *)
  let head = Factlog.latest_transaction_id t in
  (match transaction_id with
    | Some tx when tx > head ->
        Error
          (decode_error "out_of_range"
             ~message:
               "requested transaction_id is beyond the log's latest committed \
                transaction")
    | _ -> Ok ())
  >>= fun () ->
  let as_of_transaction = Option.value transaction_id ~default:head in
  (match field fields "requirement" with
    | Some j -> Wire.requirement_of_json j
    | None ->
        Error (decode_error "missing_field" ~message:"requirement is required"))
  >>= fun requirement ->
  let entity, attribute = Gate.reads requirement in
  let verdict, dropped, citations =
    match
      Factlog.evidence_for ?as_of_transaction:transaction_id t ~entity
        ~attribute ~at:evaluated_at
    with
    | Ok cited ->
        let evidence =
          List.map (fun (c : Factlog.cited_fact) -> c.Factlog.cf_fact) cited
        in
        ( Gate.evaluate_gated ~rule_set_version ~evaluated_at requirement
            ~evidence ~dropped:[],
          [],
          cited )
    | Error gap ->
        let drop =
          {
            Gate.entity;
            attribute;
            reason = reason_of_gap ~entity ~attribute ~evaluated_at gap;
          }
        in
        ( Gate.evaluate_gated ~rule_set_version ~evaluated_at requirement
            ~evidence:[] ~dropped:[ drop ],
          [ drop ],
          [] )
  in
  match Wire.verdict_to_json verdict ~dropped with
  | `Assoc verdict_fields ->
      (* as_of_transaction is the tx the evidence was actually read from
         (the pin when given, otherwise head), recorded on EVERY
         response so callers can pin a later replay to it. *)
      Ok
        (`Assoc
           (verdict_fields
           @ [
               ("cited_evidence", `List (List.map cited_fact_to_json citations));
               ("as_of_transaction", `Int as_of_transaction);
             ]))
  | other -> Ok other

let handle (t : Factlog.t) (now : float) (envelope : Yojson.Safe.t) :
    Yojson.Safe.t =
  match envelope with
  | `Assoc top -> (
      match (field top "tool", field top "params") with
      | Some (`String tool), Some (`Assoc fields) -> (
          match tool with
          | "assert_fact" -> run_assert_fact t fields
          | "assert_facts" -> run_assert_facts t fields
          | "get_current" -> (
              match handle_get_current t fields now with
              | Ok r -> ok_envelope r
              | Error e -> err_envelope (error_to_json e))
          | "get_as_of" -> (
              match handle_get_as_of t fields now with
              | Ok r -> ok_envelope r
              | Error e -> err_envelope (error_to_json e))
          | "get_history" -> (
              match handle_get_history t fields with
              | Ok r -> ok_envelope r
              | Error e -> err_envelope (error_to_json e))
          | "get_provenance" -> (
              match handle_get_provenance t fields with
              | Ok r -> ok_envelope r
              | Error e -> err_envelope (error_to_json e))
          | "find_entities" -> (
              match handle_find_entities t fields with
              | Ok r -> ok_envelope r
              | Error e -> err_envelope (error_to_json e))
          | "describe_schema" -> (
              match require_string fields "caller_identity" with
              | Error e -> err_envelope (error_to_json e)
              | Ok caller_identity -> (
                  match handle_describe_schema t fields ~caller_identity with
                  | Ok r -> ok_envelope r
                  | Error e -> err_envelope (error_to_json e)))
          | "evaluate" -> (
              match handle_evaluate t fields now with
              | Ok r -> ok_envelope r
              | Error e -> err_envelope (error_to_json e))
          | other ->
              err_envelope
                (`Assoc
                   [
                     ("error", `String "unknown_tool");
                     ( "message",
                       `String (Printf.sprintf "unknown tool %S" other) );
                   ]))
      | Some (`String _), _ ->
          err_envelope
            (`Assoc
               [
                 ("error", `String "invalid_field");
                 ("message", `String "params must be a JSON object");
               ])
      | _ ->
          err_envelope
            (`Assoc
               [
                 ("error", `String "missing_field");
                 ("message", `String "tool is required");
               ]))
  | _ ->
      err_envelope
        (`Assoc
           [
             ("error", `String "decode_failure");
             ("message", `String "request envelope must be a JSON object");
           ])
