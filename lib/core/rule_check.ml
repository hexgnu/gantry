(* Spike: can OCaml's own exhaustiveness checker do ADR-0017's
   structural-soundness job, instead of hand-rolling it as a SAT/SMT
   query? Represent the rule table's input domain as a real variant
   type; write the rule logic as a match. A case nobody anticipated
   isn't a runtime surprise -- it's a compile error at rule-authoring
   time. *)

type equipment_type =
  | Breaker_panel
  | Transformer
  | Fiber_splice_box

(* The "compliance rule": what's required before work can proceed,
   per equipment type. This is the thing a human authors/edits when a
   new rule-set version is written. *)
let required_ppe : equipment_type -> string list = function
  | Breaker_panel -> [ "insulated_gloves"; "arc_flash_suit" ]
  | Transformer -> [ "insulated_gloves"; "voltage_detector" ]
  | Fiber_splice_box -> [ "safety_glasses" ]
