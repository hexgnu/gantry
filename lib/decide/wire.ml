(* The one JSON codec for Decide's wire types, shared by the CLI and
   lib/mcp's evaluate so the two surfaces cannot drift. Decoders follow
   Jsondec's fail-closed rule. Local constraints: numeric values travel
   as decimal strings (ADR-0022), timestamps as epoch-second JSON
   numbers only (Jsondec rejects strings), and a malformed evidence
   entry becomes a Fact_dropped carrying whatever entity/attribute could
   still be read; the Gate decides whether that drop blocks. *)

open Jsondec

type fact_result =
  | Fact_ok of Core.current_fact
  | Fact_dropped of Gate.fact_drop

let value_of_json fields ~(value_kind : string) :
    (Core.value, decode_error) result =
  match field fields "value" with
  | Some (`String s) -> (
      match value_kind with
      | "str" -> Ok (Core.Str s)
      | "num" -> (
          match Core.decimal_of_string s with
          | Some d -> Ok (Core.Num d)
          | None ->
              Error
                (decode_error "invalid_value"
                   ~message:(Printf.sprintf "%S is not a valid decimal" s)))
      | "bool" -> (
          match s with
          | "true" -> Ok (Core.Bool true)
          | "false" -> Ok (Core.Bool false)
          | _ ->
              Error
                (decode_error "invalid_value"
                   ~message:(Printf.sprintf "%S is not \"true\" or \"false\"" s))
          )
      | other ->
          Error
            (decode_error "invalid_value_kind"
               ~message:(Printf.sprintf "unknown value_kind %S" other)))
  | Some _ ->
      Error
        (decode_error "invalid_value"
           ~message:"value must be a JSON string regardless of value_kind")
  | None -> Error (decode_error "missing_field" ~message:"value is required")

(* Core owns the class-string vocabulary; this only adds the decode
   error that Jsondec callers expect. *)
let provenance_class_of_string s =
  match Core.provenance_class_of_string s with
  | Some c -> Ok c
  | None ->
      Error
        (decode_error "invalid_field"
           ~message:(Printf.sprintf "unrecognized provenance_class %S" s))

let fact_drop_to_json (d : Gate.fact_drop) : Yojson.Safe.t =
  `Assoc
    [
      ("entity", `String d.Gate.entity);
      ("attribute", `String d.Gate.attribute);
      ("reason", `String d.Gate.reason);
    ]

(* Currency and timestamp defaults are all anchored to [evaluated_at],
   never wall-clock now: replaying a recorded payload after its
   facts expire must evaluate exactly as it did when recorded. The
   verdict is a pure function of the payload, and [evaluated_at] is the
   payload's one notion of "when". *)
let fact_of_json (json : Yojson.Safe.t) ~(evaluated_at : float) : fact_result =
  match json with
  | `Assoc fields -> (
      let decoded =
        require_string fields "entity" >>= fun entity ->
        require_string fields "attribute" >>= fun attribute ->
        require_string fields "value_kind" >>= fun value_kind ->
        value_of_json fields ~value_kind >>= fun value ->
        require_string fields "asserted_by" >>= fun asserted_by ->
        require_string fields "provenance_class" >>= fun provenance_class_str ->
        (match provenance_class_of_string provenance_class_str with
          | Ok c -> Ok c
          | Error e -> Error e)
        >>= fun provenance_class ->
        optional_timestamp fields "asserted_at" >>= fun asserted_at ->
        optional_timestamp fields "asof" >>= fun asof ->
        optional_timestamp fields "valid_until" >>= fun valid_until ->
        let asserted_at = Option.value asserted_at ~default:evaluated_at in
        let asof = Option.value asof ~default:evaluated_at in
        Ok
          ( entity,
            attribute,
            value,
            asserted_by,
            provenance_class,
            asserted_at,
            asof,
            valid_until )
      in
      match decoded with
      | Error e ->
          let entity =
            match field fields "entity" with Some (`String s) -> s | _ -> ""
          in
          let attribute =
            match field fields "attribute" with
            | Some (`String s) -> s
            | _ -> ""
          in
          Fact_dropped
            {
              Gate.entity;
              attribute;
              reason = Option.value e.message ~default:e.error;
            }
      | Ok
          ( entity,
            attribute,
            value,
            asserted_by,
            provenance_class,
            asserted_at,
            asof,
            valid_until ) -> (
          let provenance =
            Core.{ asserted_by; asserted_at; provenance_class }
          in
          let validity = Core.{ asof; valid_until } in
          match
            Core.ground
              (Core.raw ~entity ~attribute ~value:(Some value))
              provenance validity
          with
          | Error (Core.Missing_field f) ->
              Fact_dropped
                {
                  Gate.entity;
                  attribute;
                  reason = Printf.sprintf "missing %s" f;
                }
          | Ok fact -> (
              match Core.is_current fact evaluated_at with
              | Ok current -> Fact_ok current
              | Error (Core.Stale_since t) ->
                  Fact_dropped
                    {
                      Gate.entity;
                      attribute;
                      reason = Printf.sprintf "stale since %f" t;
                    }
              | Error (Core.Not_yet_effective_until t) ->
                  Fact_dropped
                    {
                      Gate.entity;
                      attribute;
                      reason =
                        Printf.sprintf "takes effect at %f, evaluated at %f" t
                          evaluated_at;
                    })))
  | _ ->
      Fact_dropped
        {
          Gate.entity = "";
          attribute = "";
          reason = "evidence entry is not a JSON object";
        }

let requirement_of_json (json : Yojson.Safe.t) :
    (Decide.requirement, decode_error) result =
  match json with
  | `Assoc fields -> (
      require_string fields "kind" >>= fun kind ->
      require_string fields "clause" >>= fun clause ->
      require_string fields "entity" >>= fun entity ->
      match kind with
      | "min_clearance" -> (
          require_string fields "measured_attribute"
          >>= fun measured_attribute ->
          require_string fields "min_feet" >>= fun min_feet_str ->
          match Core.decimal_of_string min_feet_str with
          | Some min_feet ->
              Ok
                (Decide.Min_clearance
                   { clause; entity; measured_attribute; min_feet })
          | None ->
              Error
                (decode_error "invalid_field"
                   ~message:
                     (Printf.sprintf "min_feet %S is not a valid decimal"
                        min_feet_str)))
      | "required_evidence_present" ->
          require_string fields "evidence_kind" >>= fun evidence_kind ->
          Ok
            (Decide.Required_evidence_present { clause; entity; evidence_kind })
      | "range_clearance" -> (
          require_string fields "measured_attribute"
          >>= fun measured_attribute ->
          require_string fields "min_feet" >>= fun min_feet_str ->
          require_string fields "max_feet" >>= fun max_feet_str ->
          match
            ( Core.decimal_of_string min_feet_str,
              Core.decimal_of_string max_feet_str )
          with
          | Some min_feet, Some max_feet ->
              Ok
                (Decide.Range_clearance
                   { clause; entity; measured_attribute; min_feet; max_feet })
          | None, _ ->
              Error
                (decode_error "invalid_field"
                   ~message:
                     (Printf.sprintf "min_feet %S is not a valid decimal"
                        min_feet_str))
          | _, None ->
              Error
                (decode_error "invalid_field"
                   ~message:
                     (Printf.sprintf "max_feet %S is not a valid decimal"
                        max_feet_str)))
      | other ->
          Error
            (decode_error "invalid_requirement_kind"
               ~message:
                 (Printf.sprintf
                    "unknown requirement kind %S (expected one of: \
                     min_clearance, required_evidence_present, \
                     range_clearance)"
                    other)))
  | _ ->
      Error
        (decode_error "invalid_requirement"
           ~message:"requirement must be a JSON object")

let verdict_to_json (v : Decide.verdict) ~(dropped : Gate.fact_drop list) :
    Yojson.Safe.t =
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
