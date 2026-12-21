(* The process boundary specs/002's benchmark actually needs: a
   stdin-JSON -> Decide.evaluate -> stdout-JSON CLI, so a Python
   `gantry_decide` condition calls the real kernel instead of a
   hardcoded demo (ADR-0023's wire-contract pattern, inverted: here a
   non-OCaml caller drives an OCaml binary over a narrow JSON contract,
   not the other way around).

   Numeric values travel as decimal strings, never JSON floats --
   ADR-0022's no-float-in-replay-sensitive-arithmetic constraint applies
   to this wire format exactly as much as it does inside decide.ml. *)

let value_of_json ~(kind : string) (raw : string) : Core.value =
  match kind with
  | "num" -> (
      match Core.decimal_of_string raw with
      | Some d -> Core.Num d
      | None -> Core.Str raw (* unparseable -- let Decide's own "not a number" path report it *))
  | "bool" -> Core.Bool (raw = "true")
  | _ -> Core.Str raw

let provenance_class_of_string = function
  | "measured" -> Core.Measured
  | "attested" -> Core.Attested
  | "derived" -> Core.Derived
  | _ -> Core.Llm_extracted

let fact_of_json (json : Yojson.Safe.t) ~(now : float) : (Core.grounded Core.term * Core.proof_of_currency) option =
  match json with
  | `Assoc fields -> (
      let str k = match List.assoc_opt k fields with Some (`String s) -> s | _ -> "" in
      let float_opt k =
        match List.assoc_opt k fields with Some (`Float f) -> Some f | Some (`Int i) -> Some (float_of_int i) | _ -> None
      in
      let entity = str "entity" and attribute = str "attribute" in
      let value = value_of_json ~kind:(str "value_kind") (str "value") in
      let provenance =
        Core.
          {
            asserted_by = str "asserted_by";
            asserted_at = Option.value (float_opt "asserted_at") ~default:now;
            provenance_class = provenance_class_of_string (str "provenance_class");
            supersedes = None;
          }
      in
      let validity = Core.{ asof = Option.value (float_opt "asof") ~default:now; valid_until = float_opt "valid_until" } in
      match Core.ground (Core.raw ~entity ~attribute ~value) provenance validity with
      | Error (Core.Missing_field f) ->
          Printf.eprintf "dropped fact %s.%s: missing %s\n" entity attribute f;
          None
      | Ok fact -> (
          match Core.is_current fact now with
          | Ok proof -> Some (fact, proof)
          | Error (Core.Stale_since t) ->
              Printf.eprintf "dropped fact %s.%s: stale since %f\n" entity attribute t;
              None))
  | _ -> None

let requirement_of_json (json : Yojson.Safe.t) : Decide.requirement option =
  match json with
  | `Assoc fields -> (
      let str k = match List.assoc_opt k fields with Some (`String s) -> s | _ -> "" in
      match str "kind" with
      | "min_clearance" -> (
          match Core.decimal_of_string (str "min_feet") with
          | Some min_feet -> Some (Decide.Min_clearance { clause = str "clause"; min_feet })
          | None -> None)
      | "required_evidence_present" ->
          Some (Decide.Required_evidence_present { clause = str "clause"; evidence_kind = str "evidence_kind" })
      | _ -> None)
  | _ -> None

let verdict_to_json (v : Decide.verdict) : Yojson.Safe.t =
  match v with
  | Decide.Compliant { clause; rule_set_version; evaluated_at } ->
      `Assoc
        [
          ("verdict", `String "compliant");
          ("clause", `String clause);
          ("reason", `Null);
          ("rule_set_version", `String rule_set_version);
          ("evaluated_at", `Float evaluated_at);
        ]
  | Decide.Non_compliant { clause; reason; rule_set_version; evaluated_at } ->
      `Assoc
        [
          ("verdict", `String "non_compliant");
          ("clause", `String clause);
          ("reason", `String reason);
          ("rule_set_version", `String rule_set_version);
          ("evaluated_at", `Float evaluated_at);
        ]
  | Decide.Cannot_evaluate { clause; reason; rule_set_version; evaluated_at } ->
      `Assoc
        [
          ("verdict", `String "cannot_evaluate");
          ("clause", `String clause);
          ("reason", `String reason);
          ("rule_set_version", `String rule_set_version);
          ("evaluated_at", `Float evaluated_at);
        ]

let () =
  let raw = In_channel.input_all stdin in
  let now = Unix.gettimeofday () in
  match Yojson.Safe.from_string raw with
  | exception Yojson.Json_error msg ->
      print_string (Yojson.Safe.to_string (`Assoc [ ("error", `String "decode_failure"); ("message", `String msg) ]));
      exit 1
  | `Assoc fields -> (
      let rule_set_version =
        match List.assoc_opt "rule_set_version" fields with Some (`String s) -> s | _ -> "unversioned"
      in
      let requirement = Option.bind (List.assoc_opt "requirement" fields) requirement_of_json in
      let facts =
        match List.assoc_opt "facts" fields with
        | Some (`List items) -> List.filter_map (fun j -> fact_of_json j ~now) items
        | _ -> []
      in
      match requirement with
      | None ->
          print_string
            (Yojson.Safe.to_string (`Assoc [ ("error", `String "invalid_requirement") ]));
          exit 1
      | Some requirement ->
          let verdict = Decide.evaluate ~rule_set_version ~evaluated_at:now requirement facts in
          print_string (Yojson.Safe.to_string (verdict_to_json verdict)))
  | _ ->
      print_string (Yojson.Safe.to_string (`Assoc [ ("error", `String "decode_failure"); ("message", `String "top-level JSON is not an object") ]));
      exit 1
