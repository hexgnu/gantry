(* The spec-003 stop-work gate (FR-005 / US1-AC3), promoted out of
   bin/decide so every assembly point -- the CLI and lib/mcp's
   `evaluate` tool -- shares ONE implementation of "a dropped fact that
   could affect this requirement forces Cannot_evaluate". When the gate
   lived only in bin/decide, any second front-end would have silently
   reintroduced the drop-and-proceed bug (finding #55). [Decide.evaluate]
   still only ever sees grounded evidence; this module is the assembly
   layer's decision about what was dropped BEFORE grounding. *)

type fact_drop = { entity : string; attribute : string; reason : string }

(* The one (entity, attribute) pair a requirement reads. [drop_blocks]
   and any evidence lookup must key on exactly this pair -- exposing it
   stops callers re-deriving it inconsistently. *)
val reads : Decide.requirement -> string * string

(* Fail-closed relevance: a drop blocks unless it is PROVABLY about a
   different (entity, attribute) than the requirement reads. A drop
   whose entity or attribute itself failed to decode (recorded as "")
   cannot be proven irrelevant, so it blocks. *)
val drop_blocks : Decide.requirement -> fact_drop -> bool

(* Blocking drops force the stop-work Cannot_evaluate naming each
   blocked fact and its drop reason; otherwise delegates to
   [Decide.evaluate]. The ONLY place this choice is made. *)
val evaluate_gated :
  rule_set_version:string ->
  evaluated_at:float ->
  Decide.requirement ->
  evidence:Decide.evidence ->
  dropped:fact_drop list ->
  Decide.verdict
