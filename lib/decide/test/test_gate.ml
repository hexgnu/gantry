(* Gate is the stop-work gate. These tests pin the blocking
   semantics at the library level so both assembly points (bin/decide,
   lib/mcp evaluate) inherit them; bin/decide's cram tests separately pin
   the wire bytes. *)

open Testkit

let contains ~needle haystack =
  let n = String.length needle and h = String.length haystack in
  let rec loop i =
    i + n <= h && (String.sub haystack i n = needle || loop (i + 1))
  in
  n = 0 || loop 0

let d s =
  match Core.decimal_of_string s with
  | Some d -> d
  | None -> failwith ("bad decimal " ^ s)

let requirement =
  Decide.Min_clearance
    {
      clause = "1.1 HVAC clearance";
      entity = "job_1";
      measured_attribute = "m";
      min_feet = d "5.0";
    }

let rep_requirement =
  Decide.Required_evidence_present
    {
      clause = "2.3 arc flash";
      entity = "job_2";
      evidence_kind = "arc_flash_suit_worn";
    }

let current_fact ~entity ~attribute ~value ~at =
  let provenance =
    Core.{ asserted_by = "tech"; asserted_at = at; provenance_class = Measured }
  in
  let validity = Core.{ asof = at; valid_until = None } in
  match
    Core.ground
      (Core.raw ~entity ~attribute ~value:(Some value))
      provenance validity
  with
  | Error _ -> failwith "test fact failed to ground"
  | Ok fact -> (
      match Core.is_current fact at with
      | Ok c -> c
      | Error _ -> failwith "test fact not current")

let () =
  (* reads: single source for the (entity, attribute) a requirement keys on *)
  check "reads: min_clearance" (Gate.reads requirement = ("job_1", "m"));
  check "reads: required_evidence_present"
    (Gate.reads rep_requirement = ("job_2", "arc_flash_suit_worn"));

  (* drop_blocks: relevance is fail-closed *)
  let drop e a = { Gate.entity = e; attribute = a; reason = "r" } in
  check "same (entity, attribute) blocks"
    (Gate.drop_blocks requirement (drop "job_1" "m"));
  check "different entity does not block"
    (not (Gate.drop_blocks requirement (drop "job_9" "m")));
  check "different attribute does not block"
    (not (Gate.drop_blocks requirement (drop "job_1" "other")));
  check "undecodable entity blocks (fail-closed)"
    (Gate.drop_blocks requirement (drop "" "m"));
  check "undecodable attribute blocks (fail-closed)"
    (Gate.drop_blocks requirement (drop "job_1" ""));
  check "both undecodable blocks" (Gate.drop_blocks requirement (drop "" ""));

  (* evaluate_gated: no blocking drops -> Decide.evaluate's answer *)
  let at = 1000.0 in
  let fact =
    current_fact ~entity:"job_1" ~attribute:"m" ~value:(Core.Num (d "6.0")) ~at
  in
  let v =
    Gate.evaluate_gated ~rule_set_version:"v1" ~evaluated_at:at requirement
      ~evidence:[ fact ] ~dropped:[]
  in
  check "no drops: delegates to evaluate (compliant)"
    (v.Decide.outcome = Decide.Compliant);

  let v =
    Gate.evaluate_gated ~rule_set_version:"v1" ~evaluated_at:at requirement
      ~evidence:[ fact ]
      ~dropped:[ drop "job_9" "m" ]
  in
  check "irrelevant drop: still compliant" (v.Decide.outcome = Decide.Compliant);

  (* blocking drop forces stop-work Cannot_evaluate even with winning evidence *)
  let v =
    Gate.evaluate_gated ~rule_set_version:"v1" ~evaluated_at:at requirement
      ~evidence:[ fact ]
      ~dropped:[ drop "job_1" "m" ]
  in
  (match v.Decide.outcome with
  | Decide.Cannot_evaluate { reason } ->
      check "stop-work reason names the fact" (contains ~needle:"job_1" reason);
      check "stop-work reason names the default"
        (contains
           ~needle:"stop-work default: cannot evaluate until review resolves"
           reason)
  | _ -> failwith "FAILED: blocking drop must force Cannot_evaluate");

  (* blocked verdict carries the requirement's clause and metadata *)
  check "blocked verdict keeps clause" (v.Decide.clause = "1.1 HVAC clearance");
  check "blocked verdict keeps rule_set_version"
    (v.Decide.rule_set_version = "v1");
  check "blocked verdict keeps evaluated_at" (v.Decide.evaluated_at = at);

  print_endline "OK: all gate assertions passed"
