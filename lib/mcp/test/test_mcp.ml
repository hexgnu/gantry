(* Decode-layer golden tests: raw request JSON straight into
   [Mcp.handle], asserting on the exact wire response. Pins the
   fail-closed contract (a present-but-wrong-typed field is an error
   naming the field and expected shape, never a silent None/default)
   and the enum_value_not_allowed error family. These are
   request/response pairs over the real handler, minus only the
   stdin/stdout loop. *)

let test_config : Factlog.config =
  Factlog.
    {
      schema_version = "test";
      attributes =
        [
          {
            attribute = "amount";
            value_kind = Num_kind;
            allowed_values = None;
            unit_ = None;
            max_provenance_class = None;
          };
          {
            attribute = "status";
            value_kind = Enum_kind;
            allowed_values = Some [ "pending"; "approved" ];
            unit_ = None;
            max_provenance_class = None;
          };
        ];
      caller_channels = [ ("tester", Core.Measured) ];
    }

let fresh_store () : Factlog.t =
  let log_path = Filename.temp_file "mcp_test" ".jsonl" in
  Sys.remove log_path;
  Factlog.open_ ~log_path test_config

(* A store replayed from pre-written log lines: same-key duplicates and
   empty strings are unreachable through the wire, so this is how their
   read-side handling stays pinned end to end. *)
let seeded_store (lines : string list) : Factlog.t =
  let log_path = Filename.temp_file "mcp_test_seeded" ".jsonl" in
  let oc = open_out_bin log_path in
  List.iter (fun l -> output_string oc (l ^ "\n")) lines;
  close_out oc;
  Factlog.open_ ~log_path test_config

let now = 2000000000.0

let handle (store : Factlog.t) (request : string) : Yojson.Safe.t =
  Mcp.handle store now (Yojson.Safe.from_string request)

open Testkit

let member k (j : Yojson.Safe.t) : Yojson.Safe.t =
  match j with
  | `Assoc fields -> (
      match List.assoc_opt k fields with Some v -> v | None -> `Null)
  | _ -> `Null

let is_ok (j : Yojson.Safe.t) : bool = member "ok" j = `Bool true

(* Every rejection must be ok:false AND carry a message that names the
   offending field: an error the caller can act on, not a bare code. *)
let check_error name (response : Yojson.Safe.t) ~(message_contains : string) =
  check (name ^ ": ok must be false") (not (is_ok response));
  match member "message" (member "error" response) with
  | `String m ->
      check
        (Printf.sprintf "%s: message %S must contain %S" name m message_contains)
        (Factlog.contains_substring ~needle:message_contains m)
  | _ ->
      failwith
        (Printf.sprintf "%s: error.message missing from %s" name
           (Yojson.Safe.to_string response))

let assert_amount_with ~(extra : string) : string =
  Printf.sprintf
    {|{"tool":"assert_fact","params":{"entity":"e","attribute":"amount","value":"3.5","caller_identity":"tester","provenance_class":"measured"%s}}|}
    extra

(* --- wrong-typed optional fields are decode errors, never silence --- *)

let () =
  let store = fresh_store () in
  (* ISO-8601 asof (the form a caller reading a stale contract sends)
     must be the explicit
     epoch-seconds correction, never silently dropped and backdated to
     now. *)
  check_error "ISO asof"
    (handle store
       (assert_amount_with ~extra:{|,"asof":"2026-01-01T00:00:00Z"|}))
    ~message_contains:
      "timestamps are Unix epoch seconds (JSON number); got a string";
  check_error "ISO valid_until"
    (handle store
       (assert_amount_with ~extra:{|,"valid_until":"2026-01-01T00:00:00Z"|}))
    ~message_contains:
      "timestamps are Unix epoch seconds (JSON number); got a string";
  check_error "boolean asof"
    (handle store (assert_amount_with ~extra:{|,"asof":true|}))
    ~message_contains:"Unix epoch seconds (JSON number)";
  (* A numeric idempotency_key is an error; ignoring it loses retry dedup. *)
  check_error "idempotency_key:123"
    (handle store (assert_amount_with ~extra:{|,"idempotency_key":123|}))
    ~message_contains:"idempotency_key must be a JSON string";
  (* Nothing above committed: the entity must still have no facts. *)
  check "rejected asserts committed nothing"
    (member "facts_found"
       (member "result"
          (handle store {|{"tool":"get_current","params":{"entity":"e"}}|}))
    = `Bool false);
  (* source_span of the wrong shape. *)
  check_error "source_span as string"
    (handle store
       (assert_amount_with ~extra:{|,"source_span":"the report text"|}))
    ~message_contains:"source_span must be a JSON object";
  (* A numeric epoch asof still works, and is actually stored (the
     positive half of the backdating fix). *)
  let ok = handle store (assert_amount_with ~extra:{|,"asof":1000|}) in
  check "numeric asof accepted" (is_ok ok);
  let state = handle store {|{"tool":"get_current","params":{"entity":"e"}}|} in
  check "numeric asof stored, not defaulted to now"
    (member "asof"
       (member "amount" (member "attributes" (member "result" state)))
    = `Float 1000.0);
  (* max_attributes:5.0 must error, never run silently uncapped. *)
  check_error "max_attributes:5.0"
    (handle store
       {|{"tool":"get_current","params":{"entity":"e","max_attributes":5.0}}|})
    ~message_contains:"max_attributes must be a JSON integer";
  (* A non-string entry in get_current's attributes filter must error,
     never be silently filter_mapped away. *)
  check_error "attributes entry 123"
    (handle store
       {|{"tool":"get_current","params":{"entity":"e","attributes":["amount",123]}}|})
    ~message_contains:"every entry in attributes must be a JSON string";
  check_error "attributes as object"
    (handle store
       {|{"tool":"get_current","params":{"entity":"e","attributes":{}}}|})
    ~message_contains:"attributes must be a JSON array of strings";
  (* Same wrong-typed-timestamp rule inside assert_facts entries. *)
  check_error "assert_facts entry with ISO asof"
    (handle store
       {|{"tool":"assert_facts","params":{"caller_identity":"tester","facts":[{"entity":"e","attribute":"amount","value":"1","provenance_class":"measured","asof":"2026-01-01T00:00:00Z"}]}}|})
    ~message_contains:
      "timestamps are Unix epoch seconds (JSON number); got a string";
  (* get_as_of with a string as_of_time gets the same correction. *)
  check_error "get_as_of ISO as_of_time"
    (handle store
       {|{"tool":"get_as_of","params":{"entity":"e","as_of_time":"2026-01-01T00:00:00Z"}}|})
    ~message_contains:
      "timestamps are Unix epoch seconds (JSON number); got a string"

(* --- enum_value_not_allowed: membership failure is not a kind mismatch --- *)

let () =
  let store = fresh_store () in
  let submit value =
    handle store
      (Printf.sprintf
         {|{"tool":"assert_fact","params":{"entity":"e","attribute":"status","value":%S,"caller_identity":"tester","provenance_class":"measured"}}|}
         value)
  in
  let response = submit "open" in
  check "enum: ok must be false" (not (is_ok response));
  let err = member "error" response in
  check "enum: error tag is enum_value_not_allowed"
    (member "error" err = `String "enum_value_not_allowed");
  check "enum: given echoes the rejected value"
    (member "given" err = `String "open");
  check "enum: allowed_values carries the closed set"
    (member "allowed_values" err
    = `List [ `String "pending"; `String "approved" ]);
  (match member "retry_instruction" err with
  | `String r ->
      check
        "enum: retry_instruction names the real fix (pick from allowed_values)"
        (Factlog.contains_substring ~needle:"allowed_values" r)
  | _ -> failwith "enum: retry_instruction missing");
  (* And the retry it prescribes actually works. *)
  check "enum: an allowed value is accepted" (is_ok (submit "pending"))

(* --- batch_rejected amplification: O(schema + rejected), never
   O(schema x rejected). With a 60-attribute schema and 40 rejected
   facts, an inline-vocabulary shape repeats the full vocabulary 40
   times (a measured 121x amplification at production schema sizes). *)

let wide_store (n_attrs : int) : Factlog.t =
  let log_path = Filename.temp_file "mcp_test_wide" ".jsonl" in
  Sys.remove log_path;
  Factlog.open_ ~log_path
    Factlog.
      {
        schema_version = "test";
        attributes =
          List.init n_attrs (fun i ->
              {
                attribute = Printf.sprintf "attr_%04d" i;
                value_kind = Num_kind;
                allowed_values = None;
                unit_ = None;
                max_provenance_class = None;
              });
        caller_channels = [ ("tester", Core.Measured) ];
      }

let batch_of_unknowns (n : int) : string =
  let fact i =
    Printf.sprintf
      {|{"entity":"e%d","attribute":"no_such_attr_%d","value":"1","provenance_class":"measured"}|}
      i i
  in
  Printf.sprintf
    {|{"tool":"assert_facts","params":{"caller_identity":"tester","facts":[%s]}}|}
    (String.concat "," (List.init n fact))

let count_occurrences ~(needle : string) (haystack : string) : int =
  let nlen = String.length needle in
  let rec go i acc =
    if i + nlen > String.length haystack then acc
    else if String.sub haystack i nlen = needle then go (i + nlen) (acc + 1)
    else go (i + 1) acc
  in
  go 0 0

let () =
  let store = wide_store 60 in
  let response_1 = Yojson.Safe.to_string (handle store (batch_of_unknowns 1)) in
  let response_40 =
    Yojson.Safe.to_string (handle store (batch_of_unknowns 40))
  in
  (* The vocabulary appears exactly once, at the envelope: pick a real
     attribute name and count it across the whole serialized response. *)
  check
    "amplification: schema vocabulary appears exactly once in a 40-fact \
     rejection"
    (count_occurrences ~needle:"attr_0042" response_40 = 1);
  check "amplification: and exactly once in a 1-fact rejection"
    (count_occurrences ~needle:"attr_0042" response_1 = 1);
  (* Size is O(schema + rejected count): growing the rejection 1 -> 40
     adds only per-fact-sized increments (entity/attribute echo + fixed
     error body), never another copy of the schema. 300 bytes/fact is a
     generous fixed bound; 60 attributes alone are ~720 bytes, so an
     inline-vocabulary shape blows through this immediately. *)
  check
    (Printf.sprintf
       "amplification: 40-fact response (%d bytes) grows from 1-fact (%d \
        bytes) by O(count), not O(schema x count)"
       (String.length response_40)
       (String.length response_1))
    (String.length response_40 - String.length response_1 < 39 * 300);
  (* The error is still actionable: tag, per-fact identification, and the
     envelope-level vocabulary are all present. *)
  let err = member "error" (handle store (batch_of_unknowns 2)) in
  check "amplification: batch_rejected tag intact"
    (member "error" err = `String "batch_rejected");
  check "amplification: envelope carries allowed_attributes"
    (match member "allowed_attributes" err with
    | `List l -> List.length l = 60
    | _ -> false);
  match member "rejected_facts" err with
  | `List (first :: _) ->
      check "amplification: per-fact error names the fact"
        (member "attribute" first = `String "no_such_attr_0");
      check "amplification: per-fact error carries no vocabulary copy"
        (member "allowed_attributes" first = `Null)
  | _ -> failwith "amplification: rejected_facts missing"

(* --- single assert_fact keeps the inline vocabulary (one fact, no product) --- *)

let () =
  let store = fresh_store () in
  let response =
    handle store
      {|{"tool":"assert_fact","params":{"entity":"e","attribute":"nope","value":"1","caller_identity":"tester","provenance_class":"measured"}}|}
  in
  check "single unknown_attribute still carries allowed_attributes inline"
    (match member "allowed_attributes" (member "error" response) with
    | `List l -> List.length l = 2
    | _ -> false)

(* --- negative caps are errors, not empty-but-truncated answers --- *)

let () =
  let store = fresh_store () in
  check_error "negative max_attributes"
    (handle store
       {|{"tool":"get_current","params":{"entity":"e","max_attributes":-1}}|})
    ~message_contains:"max_attributes must be a non-negative integer";
  check_error "negative max_entries"
    (handle store
       {|{"tool":"get_history","params":{"entity":"e","max_entries":-5}}|})
    ~message_contains:"max_entries must be a non-negative integer"

(* --- get_as_of out-of-range messages name the actual problem --- *)

let () =
  let store = fresh_store () in
  check_error "future as_of_time"
    (handle store
       (Printf.sprintf
          {|{"tool":"get_as_of","params":{"entity":"e","as_of_time":%f}}|}
          (now +. 60.0)))
    ~message_contains:"as_of_time is in the future";
  check_error "too-high transaction_id"
    (handle store
       {|{"tool":"get_as_of","params":{"entity":"e","transaction_id":999}}|})
    ~message_contains:
      "transaction_id is beyond the log's latest committed transaction"

(* --- validity window over the wire --- *)

let () =
  let store = fresh_store () in
  let response =
    handle store (assert_amount_with ~extra:{|,"asof":2000,"valid_until":1000|})
  in
  let err = member "error" response in
  check "inverted window: error tag"
    (member "error" err = `String "valid_until_not_after_asof");
  check "inverted window: both ends echoed"
    (member "asof" err = `Float 2000.0
    && member "valid_until" err = `Float 1000.0)

(* --- idempotency key cap over the wire --- *)

let () =
  let store = fresh_store () in
  let long_key = String.make (Factlog.max_idempotency_key_bytes + 1) 'k' in
  let response =
    handle store
      (assert_amount_with
         ~extra:(Printf.sprintf {|,"idempotency_key":%S|} long_key))
  in
  let err = member "error" response in
  check "over-cap idempotency_key: error tag"
    (member "error" err = `String "idempotency_key_too_long");
  check "over-cap idempotency_key: limit named"
    (member "limit_bytes" err = `Int Factlog.max_idempotency_key_bytes)

(* --- idempotency_table_full states the windowed promise ---
   The cap is overridden to 1 (the production backstop is 1M keys; a
   million fsynced commits is not a unit test) purely to reach the
   error; the wording under test is the production wording. *)

let () =
  let log_path = Filename.temp_file "mcp_test_cap" ".jsonl" in
  Sys.remove log_path;
  let store = Factlog.open_ ~max_idempotency_entries:1 ~log_path test_config in
  check "cap setup: first keyed assert succeeds"
    (is_ok
       (handle store (assert_amount_with ~extra:{|,"idempotency_key":"K1"|})));
  let err =
    member "error"
      (handle store (assert_amount_with ~extra:{|,"idempotency_key":"K2"|}))
  in
  check "table_full: error tag"
    (member "error" err = `String "idempotency_table_full");
  (match member "message" err with
  | `String m ->
      check "table_full: message names the replay window"
        (Factlog.contains_substring ~needle:"7 days" m)
  | _ -> failwith "table_full: error.message missing");
  match member "retry_instruction" err with
  | `String r ->
      check "table_full: retry_instruction names the window eviction"
        (Factlog.contains_substring ~needle:"7-day window" r)
  | _ -> failwith "table_full: retry_instruction missing"

(* --- source span surfaces in get_provenance; untrusted marking --- *)

let () =
  let store = fresh_store () in
  (* status is Enum_kind, so the stored value is a string; declared
     llm_extracted makes both the span requirement and the untrusted
     marking bite. The quote must contain the value (grounding gate). *)
  let ok =
    handle store
      {|{"tool":"assert_fact","params":{"entity":"job","attribute":"status","value":"approved","caller_identity":"tester","provenance_class":"llm_extracted","source_span":{"source_text":"the request was approved by ops yesterday","quote":"was approved by ops"}}}|}
  in
  check "span setup: llm_extracted assert accepted" (is_ok ok);
  let prov =
    member "result"
      (handle store
         {|{"tool":"get_provenance","params":{"entity":"job","attribute":"status"}}|})
  in
  check "get_provenance surfaces the quote"
    (member "quote" prov = `String "was approved by ops");
  check "get_provenance surfaces the source_text"
    (member "source_text" prov
   = `String "the request was approved by ops yesterday");
  check "get_provenance marks untrusted_content"
    (member "untrusted_content" prov = `Bool true);
  let current =
    member "result"
      (handle store {|{"tool":"get_current","params":{"entity":"job"}}|})
  in
  check "get_current marks untrusted_content for an llm_extracted string value"
    (member "untrusted_content" current = `Bool true);
  let history =
    member "result"
      (handle store {|{"tool":"get_history","params":{"entity":"job"}}|})
  in
  check "get_history marks untrusted_content"
    (member "untrusted_content" history = `Bool true);
  (* A measured-only entity reads back trusted; no span fields appear. *)
  check "measured setup" (is_ok (handle store (assert_amount_with ~extra:"")));
  let current_e =
    member "result"
      (handle store {|{"tool":"get_current","params":{"entity":"e"}}|})
  in
  check "get_current on measured facts is not marked untrusted"
    (member "untrusted_content" current_e = `Bool false);
  let prov_e =
    member "result"
      (handle store
         {|{"tool":"get_provenance","params":{"entity":"e","attribute":"amount"}}|})
  in
  check "get_provenance omits quote/source_text when none recorded"
    (member "quote" prov_e = `Null && member "source_text" prov_e = `Null);
  check "get_provenance on a measured fact is not marked untrusted"
    (member "untrusted_content" prov_e = `Bool false)

(* --- evaluate: store-backed verdicts over the bridge --- *)

let evaluate_req ?(entity = "e") ?(min_feet = "5.0") ?(extra = "") () : string =
  Printf.sprintf
    {|{"tool":"evaluate","params":{"rule_set_version":"v1","requirement":{"kind":"min_clearance","clause":"c1","entity":%S,"measured_attribute":"amount","min_feet":%S}%s}}|}
    entity min_feet extra

let assert_num store ~entity ~value ~extra =
  let r =
    handle store
      (Printf.sprintf
         {|{"tool":"assert_fact","params":{"entity":%S,"attribute":"amount","value":%S,"caller_identity":"tester","provenance_class":"measured"%s}}|}
         entity value extra)
  in
  check
    (Printf.sprintf "evaluate setup: assert %s=%s must commit" entity value)
    (is_ok r)

let verdict_of (response : Yojson.Safe.t) : string =
  match member "verdict" (member "result" response) with
  | `String s -> s
  | _ -> "<missing>"

let reason_of (response : Yojson.Safe.t) : string =
  match member "reason" (member "result" response) with
  | `String s -> s
  | _ -> ""

let () =
  let store = fresh_store () in

  (* compliant, with cited evidence carrying stored provenance + tx id *)
  assert_num store ~entity:"job_ok" ~value:"6.0" ~extra:"";
  let r = handle store (evaluate_req ~entity:"job_ok" ()) in
  check "evaluate: ok envelope" (is_ok r);
  check "evaluate: compliant" (verdict_of r = "compliant");
  (match member "cited_evidence" (member "result" r) with
  | `List [ cited ] ->
      check "evaluate: cited value is the stored fact"
        (member "value" cited = `String "6.0");
      check "evaluate: cited provenance is the stored effective class"
        (member "provenance_class" cited = `String "measured");
      check "evaluate: cited asserted_by is the committing caller"
        (member "asserted_by" cited = `String "tester");
      check "evaluate: cited transaction_id present"
        (match member "transaction_id" cited with `Int _ -> true | _ -> false)
  | _ -> failwith "evaluate: expected exactly one cited_evidence entry");

  (* non_compliant *)
  assert_num store ~entity:"job_low" ~value:"3.5" ~extra:"";
  let r = handle store (evaluate_req ~entity:"job_low" ()) in
  check "evaluate: non_compliant below threshold"
    (verdict_of r = "non_compliant");

  (* absent -> stop-work cannot_evaluate through the shared gate *)
  let r = handle store (evaluate_req ~entity:"job_missing" ()) in
  check "evaluate: absent is cannot_evaluate" (verdict_of r = "cannot_evaluate");
  check "evaluate: absent reason names the gap"
    (Factlog.contains_substring
       ~needle:"no committed amount fact for job_missing" (reason_of r));
  check "evaluate: absent reason is the stop-work default"
    (Factlog.contains_substring
       ~needle:"stop-work default: cannot evaluate until review resolves"
       (reason_of r));
  check "evaluate: absent has no cited evidence"
    (match member "cited_evidence" (member "result" r) with
    | `List [] -> true
    | _ -> false);

  (* expired at evaluated_at -> cannot_evaluate carrying the expiry *)
  assert_num store ~entity:"job_old" ~value:"6.0"
    ~extra:{|,"asof":1000000000,"valid_until":1500000000|};
  let r = handle store (evaluate_req ~entity:"job_old" ()) in
  check "evaluate: expired is cannot_evaluate" (verdict_of r = "cannot_evaluate");
  check "evaluate: expired reason carries valid_until"
    (Factlog.contains_substring ~needle:"valid_until 1500000000" (reason_of r));
  (* ...but evaluating AT a time the fact was valid replays the verdict *)
  let r =
    handle store
      (evaluate_req ~entity:"job_old" ~extra:{|,"evaluated_at":1200000000|} ())
  in
  check "evaluate: historical evaluated_at sees the then-valid fact"
    (verdict_of r = "compliant");

  (* a forward-dated fact (asof after evaluated_at) is not yet evidence:
     stop-work, with both times named *)
  assert_num store ~entity:"job_soon" ~value:"6.0" ~extra:{|,"asof":2500000000|};
  let r = handle store (evaluate_req ~entity:"job_soon" ()) in
  check "evaluate: not-yet-effective is cannot_evaluate"
    (verdict_of r = "cannot_evaluate");
  check "evaluate: not-yet-effective reason names both times"
    (Factlog.contains_substring
       ~needle:
         "takes effect at 2500000000.000000, evaluated at 2000000000.000000"
       (reason_of r));
  check "evaluate: not-yet-effective is the stop-work default"
    (Factlog.contains_substring ~needle:"stop-work default" (reason_of r));
  (* ...and evaluating AT its asof (inclusive boundary) sees it *)
  let r =
    handle store
      (evaluate_req ~entity:"job_soon" ~extra:{|,"evaluated_at":2500000000|} ())
  in
  check "evaluate: evaluated_at = asof sees the fact"
    (verdict_of r = "compliant");

  (* a batch naming the same (entity, attribute) twice is rejected at
     validation: nothing commits, the later entry names the earlier *)
  let r =
    handle store
      {|{"tool":"assert_facts","params":{"caller_identity":"tester","facts":[{"entity":"job_dup","attribute":"amount","value":"9.0","provenance_class":"measured"},{"entity":"job_dup","attribute":"amount","value":"3.5","provenance_class":"measured"}]}}|}
  in
  check "duplicate batch: rejected" (not (is_ok r));
  let err = member "error" r in
  check "duplicate batch: batch_rejected envelope"
    (member "error" err = `String "batch_rejected");
  (match member "rejected_facts" err with
  | `List [ rejected ] -> (
      check "duplicate batch: error tag is duplicate_in_batch"
        (member "error" rejected = `String "duplicate_in_batch");
      check "duplicate batch: names the duplicated key"
        (member "entity" rejected = `String "job_dup"
        && member "attribute" rejected = `String "amount");
      check "duplicate batch: other_index names the first occurrence"
        (member "other_index" rejected = `Int 0);
      match member "retry_instruction" rejected with
      | `String ri ->
          check "duplicate batch: retry_instruction points at the other entry"
            (Factlog.contains_substring ~needle:"facts[0]" ri)
      | _ -> failwith "duplicate batch: retry_instruction missing")
  | _ -> failwith "duplicate batch: expected exactly one rejected fact");
  check "duplicate batch: nothing committed"
    (member "facts_found"
       (member "result"
          (handle store {|{"tool":"get_current","params":{"entity":"job_dup"}}|}))
    = `Bool false);

  (* conflicting values in ONE committed transaction are only reachable
     from a log written before duplicate-key batch validation; replayed,
     evaluate still stop-works on them *)
  let seeded =
    seeded_store
      [
        {|{"tx_id":1,"timestamp":1000.0,"caller_identity":"tester","facts":[{"entity":"job_dup","attribute":"amount","value":{"kind":"num","v":"9.0"},"provenance_class":"measured","asof":1000.0,"valid_until":null},{"entity":"job_dup","attribute":"amount","value":{"kind":"num","v":"3.5"},"provenance_class":"measured","asof":1000.0,"valid_until":null}]}|};
      ]
  in
  let r = handle seeded (evaluate_req ~entity:"job_dup" ()) in
  check "evaluate: conflicting is cannot_evaluate"
    (verdict_of r = "cannot_evaluate");
  check "evaluate: conflicting reason names the values"
    (Factlog.contains_substring ~needle:"conflicting values" (reason_of r));
  Factlog.close seeded;

  (* an empty string value is rejected at assert, truthfully *)
  let r =
    handle store
      {|{"tool":"assert_fact","params":{"entity":"job_e","attribute":"status","value":"","caller_identity":"tester","provenance_class":"measured"}}|}
  in
  check "empty string: rejected" (not (is_ok r));
  check "empty string: error tag"
    (member "error" (member "error" r) = `String "empty_string_value");
  (match member "retry_instruction" (member "error" r) with
  | `String ri ->
      check "empty string: retry_instruction is truthful"
        (Factlog.contains_substring
           ~needle:"empty strings are never valid fact values" ri)
  | _ -> failwith "empty string: retry_instruction missing");
  check "empty string: nothing committed"
    (member "facts_found"
       (member "result"
          (handle store {|{"tool":"get_current","params":{"entity":"job_e"}}|}))
    = `Bool false);

  (* evidence parameter is rejected: store-backed only *)
  check_error "evaluate: evidence param rejected"
    (handle store (evaluate_req ~entity:"job_ok" ~extra:{|,"evidence":[]|} ()))
    ~message_contains:"an evidence parameter is not accepted"

(* The end-to-end ceiling test: an llm-capped channel declares "measured";
   the verdict's cited evidence must report the EFFECTIVE class the store
   recorded (llm_extracted), never the declaration. That is the whole
   point of the bridge. *)
let () =
  let log_path = Filename.temp_file "mcp_test_ceiling" ".jsonl" in
  Sys.remove log_path;
  let store =
    Factlog.open_ ~log_path
      Factlog.
        {
          schema_version = "test";
          attributes =
            [
              {
                attribute = "amount";
                value_kind = Num_kind;
                allowed_values = None;
                unit_ = None;
                max_provenance_class = None;
              };
            ];
          caller_channels = [ ("llm-agent", Core.Llm_extracted) ];
        }
  in
  let r =
    handle store
      {|{"tool":"assert_fact","params":{"entity":"job_x","attribute":"amount","value":"3.5","caller_identity":"llm-agent","provenance_class":"measured","source_span":{"source_text":"tech report: clearance 3.5 ft at pole","quote":"clearance 3.5 ft"}}}|}
  in
  check "ceiling setup: llm-channel assert with span commits" (is_ok r);
  let r = handle store (evaluate_req ~entity:"job_x" ()) in
  check "ceiling: verdict computed from the stored fact"
    (verdict_of r = "non_compliant");
  (match member "cited_evidence" (member "result" r) with
  | `List [ cited ] ->
      check
        "ceiling: cited class is the EFFECTIVE llm_extracted, never the \
         declared measured"
        (member "provenance_class" cited = `String "llm_extracted");
      check "ceiling: asserted_by is the llm channel"
        (member "asserted_by" cited = `String "llm-agent")
  | _ -> failwith "ceiling: expected exactly one cited_evidence entry");
  Factlog.close store

(* --- evaluate transaction_id pin: verdict replay ---------------------
   The pin re-derives a verdict against the exact store state that
   produced it; evaluated_at stays the independent currency axis. Every
   response carries as_of_transaction (the tx actually read, head or
   pinned) so the pin can be recorded at evaluation time. *)

let () =
  let store = fresh_store () in

  (* v1: compliant at head, and the response names the head tx *)
  assert_num store ~entity:"job_pin" ~value:"6.0" ~extra:"";
  let original = handle store (evaluate_req ~entity:"job_pin" ()) in
  check "pin: ok envelope" (is_ok original);
  check "pin: v1 verdict is compliant" (verdict_of original = "compliant");
  let pinned_tx =
    match member "as_of_transaction" (member "result" original) with
    | `Int i -> i
    | _ ->
        failwith
          "pin: as_of_transaction missing from an unpinned evaluate response"
  in
  check "pin: unpinned evaluate reports the head transaction" (pinned_tx = 1);
  let semantic r =
    let result = member "result" r in
    ( member "verdict" result,
      member "clause" result,
      member "reason" result,
      member "rule_set_version" result,
      member "evaluated_at" result,
      member "dropped_facts" result,
      member "cited_evidence" result )
  in

  (* v2 supersedes and flips the head verdict *)
  assert_num store ~entity:"job_pin" ~value:"3.5" ~extra:"";
  let at_head = handle store (evaluate_req ~entity:"job_pin" ()) in
  check "pin: superseding v2 flips the head verdict"
    (verdict_of at_head = "non_compliant");
  check "pin: head evaluate reports the new head tx"
    (member "as_of_transaction" (member "result" at_head) = `Int 2);

  (* pinned at v1's tx: the original verdict re-derives, byte-equal on
     every semantic field *)
  let replayed =
    handle store
      (evaluate_req ~entity:"job_pin"
         ~extra:(Printf.sprintf {|,"transaction_id":%d|} pinned_tx)
         ())
  in
  check "pin: replayed verdict is the original compliant"
    (verdict_of replayed = "compliant");
  check "pin: replay is byte-equal on the semantic fields"
    (semantic replayed = semantic original);
  check "pin: replayed response echoes the pinned tx"
    (member "as_of_transaction" (member "result" replayed) = `Int pinned_tx);

  (* a pin beyond head mirrors get_as_of: out_of_range, same wording *)
  let beyond =
    handle store
      (evaluate_req ~entity:"job_pin" ~extra:{|,"transaction_id":999|} ())
  in
  check "pin: beyond head is the out_of_range error tag"
    (member "error" (member "error" beyond) = `String "out_of_range");
  check_error "pin: beyond head names the problem" beyond
    ~message_contains:
      "transaction_id is beyond the log's latest committed transaction";

  (* pinned where the fact did not exist yet at that tx: absent, so
     cannot_evaluate through the shared gate, never a leaked future fact *)
  assert_num store ~entity:"job_late" ~value:"6.0" ~extra:"";
  (* commits as tx 3 *)
  let r =
    handle store
      (evaluate_req ~entity:"job_late" ~extra:{|,"transaction_id":2|} ())
  in
  check "pin: fact absent at the pinned tx is cannot_evaluate"
    (verdict_of r = "cannot_evaluate");
  check "pin: absent-at-pin reason names the gap"
    (Factlog.contains_substring ~needle:"no committed amount fact for job_late"
       (reason_of r));
  check "pin: absent-at-pin has no cited evidence"
    (match member "cited_evidence" (member "result" r) with
    | `List [] -> true
    | _ -> false)

(* --- get_history golden: cross-attribute ordering + truncation --- *)

let () =
  let store = fresh_store () in
  let assert_h ~attribute ~value =
    check
      (Printf.sprintf "history setup: %s=%s" attribute value)
      (is_ok
         (handle store
            (Printf.sprintf
               {|{"tool":"assert_fact","params":{"entity":"h","attribute":%S,"value":%S,"caller_identity":"tester","provenance_class":"measured"}}|}
               attribute value)))
  in
  assert_h ~attribute:"amount" ~value:"1";
  assert_h ~attribute:"status" ~value:"pending";
  assert_h ~attribute:"amount" ~value:"2";
  let history_of response =
    match member "history" (member "result" response) with
    | `List l -> l
    | _ -> failwith "history: expected a list"
  in
  let tx_ids l =
    List.map
      (fun e -> match member "transaction_id" e with `Int i -> i | _ -> -1)
      l
  in
  let full = handle store {|{"tool":"get_history","params":{"entity":"h"}}|} in
  check "history: newest-first ACROSS attributes"
    (tx_ids (history_of full) = [ 3; 2; 1 ]);
  check "history: entries interleave by transaction, never grouped by attribute"
    (List.map (member "attribute") (history_of full)
    = [ `String "amount"; `String "status"; `String "amount" ]);
  check "history: caller_identity rides on every entry"
    (List.for_all
       (fun e -> member "caller_identity" e = `String "tester")
       (history_of full));
  check "history: full view is not truncated"
    (member "truncated" (member "result" full) = `Bool false);
  let capped =
    handle store
      {|{"tool":"get_history","params":{"entity":"h","max_entries":2}}|}
  in
  check "history: truncation keeps the NEWEST entries"
    (tx_ids (history_of capped) = [ 3; 2 ]);
  check "history: truncation is reported"
    (member "truncated" (member "result" capped) = `Bool true);
  let filtered =
    handle store
      {|{"tool":"get_history","params":{"entity":"h","attribute":"amount"}}|}
  in
  check "history: attribute filter scopes the entries, newest first"
    (tx_ids (history_of filtered) = [ 3; 1 ])

(* --- get_provenance supersedes chain golden --- *)

let () =
  let store = fresh_store () in
  List.iter
    (fun v ->
      check
        (Printf.sprintf "chain setup: amount=%s" v)
        (is_ok
           (handle store
              (Printf.sprintf
                 {|{"tool":"assert_fact","params":{"entity":"c","attribute":"amount","value":%S,"caller_identity":"tester","provenance_class":"measured"}}|}
                 v))))
    [ "1"; "2"; "3" ];
  let prov req = member "result" (handle store req) in
  let latest =
    prov
      {|{"tool":"get_provenance","params":{"entity":"c","attribute":"amount"}}|}
  in
  check "chain: default is the current fact"
    (member "transaction_id" latest = `Int 3);
  check "chain: latest supersedes tx2's value"
    (member "value" (member "supersedes" latest) = `String "2"
    && member "transaction_id" (member "supersedes" latest) = `Int 2);
  check "chain: latest has no superseded_by (omitted, not null-filled)"
    (member "superseded_by" latest = `Null);
  let middle =
    prov
      {|{"tool":"get_provenance","params":{"entity":"c","attribute":"amount","transaction_id":2}}|}
  in
  check "chain: middle supersedes tx1"
    (member "transaction_id" (member "supersedes" middle) = `Int 1);
  check "chain: middle superseded_by tx3 with its value"
    (member "transaction_id" (member "superseded_by" middle) = `Int 3
    && member "value" (member "superseded_by" middle) = `String "3");
  check "chain: neighbor values carry their provenance_class (never unlabeled)"
    (member "provenance_class" (member "superseded_by" middle)
    = `String "measured");
  let first =
    prov
      {|{"tool":"get_provenance","params":{"entity":"c","attribute":"amount","transaction_id":1}}|}
  in
  check "chain: first has no supersedes" (member "supersedes" first = `Null);
  check "chain: first superseded_by tx2"
    (member "transaction_id" (member "superseded_by" first) = `Int 2);
  check_error "chain: a transaction that never touched the fact is not_found"
    (handle store
       {|{"tool":"get_provenance","params":{"entity":"c","attribute":"amount","transaction_id":99}}|})
    ~message_contains:"no fact recorded"

(* --- describe_schema golden: filter, version, ceilings --- *)

let () =
  let store = fresh_store () in
  let r =
    handle store
      {|{"tool":"describe_schema","params":{"caller_identity":"tester"}}|}
  in
  check "schema: ok envelope" (is_ok r);
  (match member "attributes" (member "result" r) with
  | `List [ a; b ] ->
      check "schema: entries sorted by attribute"
        (member "attribute" a = `String "amount"
        && member "attribute" b = `String "status");
      check "schema: value kinds"
        (member "value_kind" a = `String "number"
        && member "value_kind" b = `String "enum");
      check "schema: enum carries its closed set"
        (member "allowed_values" b
        = `List [ `String "pending"; `String "approved" ]);
      check "schema: non-enum allowed_values is null"
        (member "allowed_values" a = `Null);
      check "schema: schema_version on every entry"
        (member "schema_version" a = `String "test"
        && member "schema_version" b = `String "test")
  | _ -> failwith "schema: expected exactly two attributes");
  check "schema: registered caller sees its own ceiling"
    (member "caller_channel_max_provenance_class" (member "result" r)
    = `String "measured");
  (match
     member "attributes"
       (member "result"
          (handle store
             {|{"tool":"describe_schema","params":{"attribute":"status","caller_identity":"tester"}}|}))
   with
  | `List [ only ] ->
      check "schema: attribute filter returns exactly that one"
        (member "attribute" only = `String "status")
  | _ -> failwith "schema: attribute filter must return exactly one entry");
  (* An unknown attribute filter is an empty list (discovery tool), not an error. *)
  (match
     member "attributes"
       (member "result"
          (handle store
             {|{"tool":"describe_schema","params":{"attribute":"nope","caller_identity":"tester"}}|}))
   with
  | `List [] -> ()
  | _ -> failwith "schema: unknown attribute filter must return an empty list");
  (* An unregistered caller's channel ceiling defaults to lowest-trust, never "no ceiling". *)
  check "schema: unregistered caller defaults to llm_extracted"
    (member "caller_channel_max_provenance_class"
       (member "result"
          (handle store
             {|{"tool":"describe_schema","params":{"caller_identity":"stranger"}}|}))
    = `String "llm_extracted");
  check_error "schema: missing caller_identity"
    (handle store {|{"tool":"describe_schema","params":{}}|})
    ~message_contains:"caller_identity"

(* --- find_entities over the wire: filter rules + decimal equality --- *)

let () =
  let store = fresh_store () in
  check "find setup"
    (is_ok
       (handle store
          {|{"tool":"assert_fact","params":{"entity":"job_1","attribute":"amount","value":"3.5","caller_identity":"tester","provenance_class":"measured"}}|}));
  check_error "find: no filter at all"
    (handle store {|{"tool":"find_entities","params":{}}|})
    ~message_contains:"at least one filter";
  check_error "find: attribute_value without attribute"
    (handle store
       {|{"tool":"find_entities","params":{"attribute_value":"3.5"}}|})
    ~message_contains:"attribute_value requires attribute";
  check "find: prefix match over the wire"
    (member "entities"
       (member "result"
          (handle store
             {|{"tool":"find_entities","params":{"entity_prefix":"job_"}}|}))
    = `List [ `String "job_1" ]);
  check "find: decimal-equal value match over the wire"
    (member "entities"
       (member "result"
          (handle store
             {|{"tool":"find_entities","params":{"attribute":"amount","attribute_value":"3.50"}}|}))
    = `List [ `String "job_1" ])

(* --- numeric quote linkage over the wire --- *)

let () =
  let store = fresh_store () in
  let r =
    handle store
      {|{"tool":"assert_fact","params":{"entity":"q","attribute":"amount","value":"3.5","caller_identity":"tester","provenance_class":"llm_extracted","source_span":{"source_text":"meter read 13.57 at noon","quote":"read 13.57 at"}}}|}
  in
  check
    "quote linkage wire: a digit-infix quote is value_not_supported_by_quote"
    (member "error" (member "error" r) = `String "value_not_supported_by_quote");
  (match member "retry_instruction" (member "error" r) with
  | `String ri ->
      check
        "quote linkage wire: retry_instruction names the standalone-number rule"
        (Factlog.contains_substring ~needle:"standalone number" ri)
  | _ -> failwith "quote linkage wire: retry_instruction missing");
  check "quote linkage wire: a decimal-equal spelling is accepted"
    (is_ok
       (handle store
          {|{"tool":"assert_fact","params":{"entity":"q","attribute":"amount","value":"3.5","caller_identity":"tester","provenance_class":"llm_extracted","source_span":{"source_text":"clearance 3.50 ft at pole","quote":"clearance 3.50 ft"}}}|}))

(* --- protocol fuzz, pure in-process: ~200 structured-random
   hostile envelopes into Mcp.handle. The invariant is the server's whole
   contract: whatever parseable JSON arrives (NUL bytes, invalid UTF-8,
   duplicate keys, deep nesting, wrong-typed everything), the response is
   ONE well-formed envelope (an Assoc with an "ok" boolean and an error
   body when ok is false), never an exception. Truncated/unparseable
   byte streams never reach Mcp.handle: bin/mcp's reader turns those into
   a decode_failure envelope before parsing, so the fuzz space here is
   every hostile shape that parses. Fixed seed: reproducible, not flaky. *)

let () =
  let store = fresh_store () in
  Random.init 60;
  let junk_strings =
    [|
      "assert_fact";
      "get_current";
      "no_such_tool";
      "";
      "e";
      "entity";
      "amount";
      "value";
      "caller_identity";
      "provenance_class";
      "measured";
      "3.5";
      "-";
      "null";
      "\x00mid\x00nul";
      "\xff\xfenot utf8\xc3(";
      String.make 300 'x';
      "\xf0\x9f\x98\x80";
    |]
  in
  let rand_string () = junk_strings.(Random.int (Array.length junk_strings)) in
  let rec rand_json depth : Yojson.Safe.t =
    match if depth <= 0 then Random.int 5 else Random.int 8 with
    | 0 -> `Null
    | 1 -> `Bool (Random.bool ())
    | 2 -> `Int (Random.int 2001 - 1000)
    | 3 ->
        `Float
          (match Random.int 3 with
          | 0 -> Random.float 4e9
          | 1 -> Float.nan
          | _ -> Float.infinity)
    | 4 -> `String (rand_string ())
    | 5 -> `List (List.init (Random.int 4) (fun _ -> rand_json (depth - 1)))
    | 6 ->
        `Assoc
          (List.init (Random.int 4) (fun _ ->
               (rand_string (), rand_json (depth - 1))))
    | _ ->
        (* duplicate keys: legal Yojson, hostile JSON *)
        let k = rand_string () in
        `Assoc [ (k, rand_json (depth - 1)); (k, rand_json (depth - 1)) ]
  in
  let tools =
    [|
      "assert_fact";
      "assert_facts";
      "get_current";
      "get_as_of";
      "get_history";
      "get_provenance";
      "find_entities";
      "describe_schema";
      "evaluate";
      "bogus";
    |]
  in
  let envelope i : Yojson.Safe.t =
    match i mod 4 with
    | 0 -> rand_json 3
    | 1 ->
        `Assoc
          [
            ("tool", `String tools.(Random.int (Array.length tools)));
            ("params", rand_json 3);
          ]
    | 2 ->
        `Assoc
          [
            ("tool", `String tools.(Random.int (Array.length tools)));
            ( "params",
              `Assoc
                (List.init (Random.int 6) (fun _ ->
                     (rand_string (), rand_json 2))) );
          ]
    | _ -> `Assoc [ ("tool", rand_json 1); ("params", rand_json 2) ]
  in
  for i = 0 to 199 do
    let req = envelope i in
    let response =
      try Mcp.handle store now req
      with e ->
        failwith
          (Printf.sprintf "fuzz %d: Mcp.handle raised %s on %s" i
             (Printexc.to_string e)
             (Yojson.Safe.to_string req))
    in
    (match response with
    | `Assoc fields -> (
        match List.assoc_opt "ok" fields with
        | Some (`Bool false) ->
            if List.assoc_opt "error" fields = None then
              failwith
                (Printf.sprintf "fuzz %d: ok:false without an error body" i)
        | Some (`Bool true) ->
            ()
            (* a random shape may legitimately succeed, e.g. describe_schema with a junk caller *)
        | _ -> failwith (Printf.sprintf "fuzz %d: response has no ok boolean" i)
        )
    | _ -> failwith (Printf.sprintf "fuzz %d: response is not a JSON object" i));
    let line =
      try Yojson.Safe.to_string response
      with e ->
        failwith
          (Printf.sprintf "fuzz %d: response does not serialize: %s" i
             (Printexc.to_string e))
    in
    if String.contains line '\n' then
      failwith
        (Printf.sprintf "fuzz %d: response serializes to more than one line" i)
  done

let () = print_endline "test_mcp: all checks passed"
