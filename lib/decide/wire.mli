(* JSON codec for Decide's own wire types, promoted out of bin/decide so
   the CLI and lib/mcp's `evaluate` tool decode requirements and encode
   verdicts identically -- two hand-rolled copies of this codec is how
   the two surfaces drift. Decoders follow Jsondec's fail-closed rule:
   a missing/malformed field is a decode error, never a silent default.

   [fact_of_json] exists for the CALLER-SUPPLIED-EVIDENCE path only
   (bin/decide's raw mode, specs/002's benchmark kernel): provenance in
   that payload is caller-declared and trusted. Store-backed evidence
   with enforced effective provenance comes from [Factlog.evidence_for],
   never from this decoder. *)

type fact_result =
  | Fact_ok of Core.current_fact
  | Fact_dropped of Gate.fact_drop

val requirement_of_json : Yojson.Safe.t -> (Decide.requirement, Jsondec.decode_error) result

(* Currency and timestamp defaults are all anchored to [evaluated_at],
   never wall-clock now (#27): replaying a recorded payload after its
   facts expire must evaluate exactly as it did when recorded. *)
val fact_of_json : Yojson.Safe.t -> evaluated_at:float -> fact_result

val fact_drop_to_json : Gate.fact_drop -> Yojson.Safe.t
val verdict_to_json : Decide.verdict -> dropped:Gate.fact_drop list -> Yojson.Safe.t
