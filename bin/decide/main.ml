(* The process boundary specs/002's benchmark actually needs: a
   stdin-JSON -> Decide.evaluate -> stdout-JSON CLI, so a Python
   `decide_kernel` condition calls the real kernel instead of a
   hardcoded demo (ADR-0023's wire-contract pattern, inverted: here a
   non-OCaml caller drives an OCaml binary over a narrow JSON contract,
   not the other way around).

   Fail-closed by design: every required field is validated explicitly
   and a missing/malformed one is a decode error, never a silent
   default -- a prior revision of this file defaulted a malformed
   boolean to `false` and a missing clause/evidence_kind to `""`,
   producing a confident, cited, entirely fabricated verdict from bad
   input. That silent-default class of bug is exactly what this file
   exists to not do, given the rest of the codebase's "never silently
   coerce" discipline (ADR-0014).

   Numeric values travel as decimal strings, never JSON floats --
   ADR-0022's no-float-in-replay-sensitive-arithmetic constraint applies
   to this wire format exactly as much as it does inside decide.ml.
   Timestamps (asof/asserted_at/valid_until/evaluated_at) are the one
   exception: they're wall-clock stamps, not replay-sensitive arithmetic
   values, so they travel as ordinary JSON numbers. *)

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

let optional_timestamp fields k : float option =
  match field fields k with Some (`Float f) -> Some f | Some (`Int i) -> Some (float_of_int i) | _ -> None

let value_of_json fields ~(value_kind : string) : (Core.value, decode_error) result =
  match field fields "value" with
  | Some (`String s) -> (
      match value_kind with
      | "str" -> Ok (Core.Str s)
      | "num" -> (
          match Core.decimal_of_string s with
          | Some d -> Ok (Core.Num d)
          | None -> Error (decode_error "invalid_value" ~message:(Printf.sprintf "%S is not a valid decimal" s)))
      | "bool" -> (
          match s with
          | "true" -> Ok (Core.Bool true)
          | "false" -> Ok (Core.Bool false)
          | _ -> Error (decode_error "invalid_value" ~message:(Printf.sprintf "%S is not \"true\" or \"false\"" s)))
      | other -> Error (decode_error "invalid_value_kind" ~message:(Printf.sprintf "unknown value_kind %S" other)))
  | Some _ -> Error (decode_error "invalid_value" ~message:"value must be a JSON string regardless of value_kind")
  | None -> Error (decode_error "missing_field" ~message:"value is required")

let provenance_class_of_string = function
  | "measured" -> Ok Core.Measured
  | "attested" -> Ok Core.Attested
  | "derived" -> Ok Core.Derived
  | "llm_extracted" -> Ok Core.Llm_extracted
  | other -> Error (decode_error "invalid_field" ~message:(Printf.sprintf "unrecognized provenance_class %S" other))

type fact_drop = { entity : string; attribute : string; reason : string }

type fact_result =
  | Fact_ok of (Core.grounded Core.term * Core.proof_of_currency)
  | Fact_dropped of fact_drop

let fact_drop_to_json (d : fact_drop) : Yojson.Safe.t =
  `Assoc [ ("entity", `String d.entity); ("attribute", `String d.attribute); ("reason", `String d.reason) ]

let fact_of_json (json : Yojson.Safe.t) ~(now : float) : fact_result =
  match json with
  | `Assoc fields -> (
      let decoded =
        require_string fields "entity" >>= fun entity ->
        require_string fields "attribute" >>= fun attribute ->
        require_string fields "value_kind" >>= fun value_kind ->
        value_of_json fields ~value_kind >>= fun value ->
        require_string fields "asserted_by" >>= fun asserted_by ->
        require_string fields "provenance_class" >>= fun provenance_class_str ->
        (match provenance_class_of_string provenance_class_str with Ok c -> Ok c | Error e -> Error e)
        >>= fun provenance_class ->
        let asserted_at = Option.value (optional_timestamp fields "asserted_at") ~default:now in
        let asof = Option.value (optional_timestamp fields "asof") ~default:now in
        let valid_until = optional_timestamp fields "valid_until" in
        Ok (entity, attribute, value, asserted_by, provenance_class, asserted_at, asof, valid_until)
      in
      match decoded with
      | Error e ->
          let entity = match field fields "entity" with Some (`String s) -> s | _ -> "" in
          let attribute = match field fields "attribute" with Some (`String s) -> s | _ -> "" in
          Fact_dropped { entity; attribute; reason = Option.value e.message ~default:e.error }
      | Ok (entity, attribute, value, asserted_by, provenance_class, asserted_at, asof, valid_until) -> (
          let provenance = Core.{ asserted_by; asserted_at; provenance_class } in
          let validity = Core.{ asof; valid_until } in
          match Core.ground (Core.raw ~entity ~attribute ~value:(Some value)) provenance validity with
          | Error (Core.Missing_field f) -> Fact_dropped { entity; attribute; reason = Printf.sprintf "missing %s" f }
          | Ok fact -> (
              match Core.is_current fact now with
              | Ok proof -> Fact_ok (fact, proof)
              | Error (Core.Stale_since t) ->
                  Fact_dropped { entity; attribute; reason = Printf.sprintf "stale since %f" t })))
  | _ -> Fact_dropped { entity = ""; attribute = ""; reason = "evidence entry is not a JSON object" }

let requirement_of_json (json : Yojson.Safe.t) : (Decide.requirement, decode_error) result =
  match json with
  | `Assoc fields ->
      require_string fields "kind" >>= fun kind ->
      require_string fields "clause" >>= fun clause ->
      require_string fields "entity" >>= fun entity ->
      (match kind with
      | "min_clearance" ->
          require_string fields "measured_attribute" >>= fun measured_attribute ->
          require_string fields "min_feet" >>= fun min_feet_str ->
          (match Core.decimal_of_string min_feet_str with
          | Some min_feet -> Ok (Decide.Min_clearance { clause; entity; measured_attribute; min_feet })
          | None ->
              Error
                (decode_error "invalid_field" ~message:(Printf.sprintf "min_feet %S is not a valid decimal" min_feet_str)))
      | "required_evidence_present" ->
          require_string fields "evidence_kind" >>= fun evidence_kind ->
          Ok (Decide.Required_evidence_present { clause; entity; evidence_kind })
      | other ->
          Error
            (decode_error "invalid_requirement_kind"
               ~message:
                 (Printf.sprintf "unknown requirement kind %S (expected one of: min_clearance, required_evidence_present)"
                    other)))
  | _ -> Error (decode_error "invalid_requirement" ~message:"requirement must be a JSON object")

let verdict_to_json (v : Decide.verdict) ~(dropped : fact_drop list) : Yojson.Safe.t =
  let outcome_tag, reason =
    match v.outcome with
    | Decide.Compliant -> ("compliant", None)
    | Decide.Non_compliant { reason } -> ("non_compliant", Some reason)
    | Decide.Cannot_evaluate { reason } -> ("cannot_evaluate", Some reason)
  in
  `Assoc
    [
      ("verdict", `String outcome_tag);
      ("clause", `String v.clause);
      ("reason", match reason with Some r -> `String r | None -> `Null);
      ("rule_set_version", `String v.rule_set_version);
      ("evaluated_at", `Float v.evaluated_at);
      ("dropped_facts", `List (List.map fact_drop_to_json dropped));
    ]

let fail (e : decode_error) =
  print_string (Yojson.Safe.to_string (error_to_json e));
  exit 1

let () =
  let raw = In_channel.input_all stdin in
  let now = Unix.gettimeofday () in
  match Yojson.Safe.from_string raw with
  | exception Yojson.Json_error msg -> fail (decode_error "decode_failure" ~message:msg)
  | `Assoc fields -> (
      let evaluated_at = Option.value (optional_timestamp fields "evaluated_at") ~default:now in
      match require_string fields "rule_set_version" with
      | Error e -> fail e
      | Ok rule_set_version -> (
          match field fields "requirement" with
          | None -> fail (decode_error "missing_field" ~message:"requirement is required")
          | Some requirement_json -> (
              match requirement_of_json requirement_json with
              | Error e -> fail e
              | Ok requirement -> (
                  (* "evidence" is REQUIRED, even when intentionally
                     empty (send `[]`) -- a prior version treated an
                     absent key as "legitimately empty," which silently
                     accepted a mis-keyed payload (e.g. a caller still
                     using the old "facts" name) as a zero-evidence
                     scenario instead of erroring. There is no longer
                     any input shape that resolves to empty evidence
                     except an explicit `"evidence": []`. *)
                  match field fields "evidence" with
                  | Some (`List items) ->
                      let results = List.map (fact_of_json ~now) items in
                      let evidence = List.filter_map (function Fact_ok f -> Some f | Fact_dropped _ -> None) results in
                      let dropped = List.filter_map (function Fact_dropped d -> Some d | Fact_ok _ -> None) results in
                      let verdict = Decide.evaluate ~rule_set_version ~evaluated_at requirement evidence in
                      print_string (Yojson.Safe.to_string (verdict_to_json verdict ~dropped))
                  | Some _ -> fail (decode_error "invalid_field" ~message:"evidence must be a JSON array")
                  | None -> fail (decode_error "missing_field" ~message:"evidence is required (send [] if intentionally empty)")))))
  | _ -> fail (decode_error "decode_failure" ~message:"top-level JSON is not an object")
