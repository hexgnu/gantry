(* ADR-0019 spike: run one real fact from the telecom field-compliance
   scenario (specs/003) through the actual ground() function and see what
   happens. Not a demo, a correctness check against a compiler. *)

let () =
  let now = Unix.gettimeofday () in

  (* One concrete fact: a field technician on an installation job
     discovers the equipment type on-site. *)
  let raw =
    Core.raw ~entity:"job_1" ~attribute:"equipment_type"
      ~value:(Some (Core.Str "breaker_panel"))
  in
  let provenance =
    Core.
      {
        asserted_by = "technician_42";
        asserted_at = now;
        provenance_class = Attested;
      }
  in
  let validity = Core.{ asof = now; valid_until = Some (now +. 86400.0) } in

  (match Core.ground raw provenance validity with
  | Ok fact -> (
      Printf.printf "GROUNDED: %s\n" (Core.describe_grounded fact);
      match Core.is_current fact now with
      | Ok _ -> Printf.printf "CURRENT: yes (checked at %f)\n" now
      | Error (Core.Stale_since t) -> Printf.printf "STALE since %f\n" t
      | Error (Core.Not_yet_effective_until t) ->
          Printf.printf "NOT YET EFFECTIVE until %f\n" t)
  | Error (Core.Missing_field f) ->
      Printf.printf "GROUNDING FAILURE: missing %s\n" f);

  (* Second case: a malformed fact (empty attribute). It must fail to
     ground, not be silently coerced. This is the honest-degradation
     path (ADR-0014), exercised here as a grounding_failure, not a crash. *)
  let bad_raw =
    Core.raw ~entity:"job_1" ~attribute:""
      ~value:(Some (Core.Str "breaker_panel"))
  in
  (match Core.ground bad_raw provenance validity with
  | Ok _ -> Printf.printf "UNEXPECTED: malformed fact grounded anyway\n"
  | Error (Core.Missing_field f) ->
      Printf.printf "GROUNDING FAILURE (expected): missing %s\n" f);

  (* Third case: a fact that's already stale (valid_until in the past). *)
  let stale_validity =
    Core.{ asof = now -. 200000.0; valid_until = Some (now -. 100000.0) }
  in
  match Core.ground raw provenance stale_validity with
  | Error _ ->
      Printf.printf
        "UNEXPECTED: should have grounded, staleness is checked separately\n"
  | Ok fact -> (
      match Core.is_current fact now with
      | Ok _ -> Printf.printf "UNEXPECTED: should be stale\n"
      | Error (Core.Stale_since t) ->
          Printf.printf "STALE (expected): since %f\n" t
      | Error (Core.Not_yet_effective_until t) ->
          Printf.printf "UNEXPECTED: not yet effective until %f\n" t)
