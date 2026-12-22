(* Solve-stage wiring (spec 004): two real uses of lib/reasoning_backend's
   Clingo adapter -- rule-set structural soundness (ADR-0017) and minimum-
   cost evidence-capture planning. See contracts/solve-module-contract.md.

   Load-bearing scope note, repeated from specs/004-solve-stage-wiring/
   plan.md's Constitution Check: [check_soundness] checks a *declared rule
   set* (a caller-supplied [Decide.requirement list]), never [decide.ml]'s
   own pattern-match branches -- those are already exhaustive/non-
   overlapping by construction (-warn-error +8), so a runtime check against
   them could never find a counterexample. Do not "fix" this back toward
   that literal-but-vacuous reading. *)

(* -- Rule-set structural soundness -- *)

type contradiction =
  | Duplicate_clause of { clause : string; conflicting_params : (string * string) list }
  | Overlapping_scope of { clause_a : string; clause_b : string; entity : string; attribute : string }

type soundness_result =
  | Sound
  | Unsound of contradiction

val check_soundness :
  rule_set_version:string -> Decide.requirement list -> timeout_s:int -> (soundness_result, Reasoning_backend.status) result

(* -- Minimum-cost evidence-capture planning -- *)

type valid_window = { asof : float; valid_until : float option }

type open_requirement = {
  requirement : Decide.requirement;
  entity : string;
  attribute : string;
  valid_window : valid_window;
}

type plan = {
  captures : (string * string) list;
  settled_by : (open_requirement * (string * string)) list;
  total_captures : int;
}

val plan_evidence_capture : open_requirement list -> timeout_s:int -> (plan, Reasoning_backend.status) result
