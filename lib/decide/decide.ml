(* Minimal Decide stage (ADR-0017): requirement + grounded evidence ->
   verdict + cited reason. Generic clearance/evidence-presence example,
   structurally representative of a facility-inspection standard
   (numeric clearance bound + required-evidence check) -- NOT any
   specific partner's confidential document content.

   Consumes Core.Grounded facts (already passed the left-brain gate) --
   this stage never sees raw/ungrounded input. The requirement match is
   exhaustive (-warn-error +8, same discipline as rule_check.ml): adding
   a new requirement kind without updating evaluate fails to compile. *)

type requirement =
  | Min_clearance of { clause : string; min_feet : float }
  | Required_evidence_present of { clause : string; evidence_kind : string }

type verdict =
  | Compliant of { clause : string }
  | Non_compliant of { clause : string; reason : string }
  | Cannot_evaluate of { clause : string; reason : string }
      (* Required grounded fact is simply absent -- not a violation, a
         gap in what's known. Distinct from Non_compliant: an unproven
         requirement isn't the same claim as a proven violation. *)

let find_value (facts : (string * string) list) (attribute : string) : string option =
  List.assoc_opt attribute facts

let evaluate (req : requirement) (facts : (string * string) list) : verdict =
  match req with
  | Min_clearance { clause; min_feet } -> (
      match find_value facts "measured_clearance_ft" with
      | None -> Cannot_evaluate { clause; reason = "no clearance measurement was captured" }
      | Some v -> (
          match float_of_string_opt v with
          | None ->
              Cannot_evaluate
                { clause; reason = Printf.sprintf "captured value %S is not a number" v }
          | Some measured ->
              if measured >= min_feet then Compliant { clause }
              else
                Non_compliant
                  {
                    clause;
                    reason =
                      Printf.sprintf "measured clearance %.1fft is below the required %.1fft"
                        measured min_feet;
                  }))
  | Required_evidence_present { clause; evidence_kind } -> (
      match find_value facts evidence_kind with
      | Some "true" -> Compliant { clause }
      | Some "false" ->
          Non_compliant { clause; reason = Printf.sprintf "%s was not captured" evidence_kind }
      | _ -> Cannot_evaluate { clause; reason = Printf.sprintf "no %s fact present" evidence_kind })

let describe = function
  | Compliant { clause } -> Printf.sprintf "COMPLIANT (%s)" clause
  | Non_compliant { clause; reason } -> Printf.sprintf "NON-COMPLIANT (%s): %s" clause reason
  | Cannot_evaluate { clause; reason } -> Printf.sprintf "CANNOT EVALUATE (%s): %s" clause reason
