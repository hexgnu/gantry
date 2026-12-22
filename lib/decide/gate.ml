(* Spec 003 FR-005 / US1-AC3 / the stop-work edge case: a fact that
   failed grounding is "stuck in human review", and if it could affect
   this requirement the verdict MUST be Cannot_evaluate -- never a
   Compliant (or silently-assumed Non_compliant) computed from whatever
   survived grounding. A prior revision of bin/decide filtered dropped
   facts out and evaluated the survivors, which turned one grounded
   6.0ft reading plus one ungroundable reading for the same
   (entity, attribute) into a confident "compliant" (finding #55). *)

type fact_drop = { entity : string; attribute : string; reason : string }

let reads (requirement : Decide.requirement) : string * string =
  match requirement with
  | Decide.Min_clearance { entity; measured_attribute; _ } -> (entity, measured_attribute)
  | Decide.Required_evidence_present { entity; evidence_kind; _ } -> (entity, evidence_kind)

(* Fail-closed on relevance: a drop blocks unless it is PROVABLY about a
   different (entity, attribute) than the requirement reads. A drop
   whose entity or attribute itself failed to decode (recorded as "")
   cannot be proven irrelevant, so it blocks. *)
let drop_blocks (requirement : Decide.requirement) (d : fact_drop) : bool =
  let req_entity, req_attribute = reads requirement in
  (d.entity = "" || d.entity = req_entity) && (d.attribute = "" || d.attribute = req_attribute)

let requirement_clause = function
  | Decide.Min_clearance { clause; _ } | Decide.Required_evidence_present { clause; _ } -> clause

let blocked_verdict (requirement : Decide.requirement) ~(rule_set_version : string) ~(evaluated_at : float)
    (blocking : fact_drop list) : Decide.verdict =
  let describe_drop (d : fact_drop) =
    Printf.sprintf "fact (%s, %s) failed grounding (%s) and is pending human review"
      (if d.entity = "" then "<undecodable entity>" else d.entity)
      (if d.attribute = "" then "<undecodable attribute>" else d.attribute)
      d.reason
  in
  let reason =
    Printf.sprintf "%s; stop-work default: cannot evaluate until review resolves"
      (String.concat "; " (List.map describe_drop blocking))
  in
  Decide.
    { clause = requirement_clause requirement; rule_set_version; evaluated_at; outcome = Cannot_evaluate { reason } }

let evaluate_gated ~(rule_set_version : string) ~(evaluated_at : float) (requirement : Decide.requirement)
    ~(evidence : Decide.evidence) ~(dropped : fact_drop list) : Decide.verdict =
  match List.filter (drop_blocks requirement) dropped with
  | [] -> Decide.evaluate ~rule_set_version ~evaluated_at requirement evidence
  | blocking -> blocked_verdict requirement ~rule_set_version ~evaluated_at blocking
