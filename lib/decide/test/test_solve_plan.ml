(* Solve.plan_evidence_capture against real clingo: minimum-cost
   evidence-capture planning over a caller-supplied Open Requirement
   set, including shared-fact merging, window/identity limits, and
   backend-failure behavior. *)

open Testkit

let open_req ?(asof = 1000.0) ?valid_until entity attribute :
    Solve.open_requirement =
  {
    requirement =
      Decide.Min_clearance
        {
          clause = "x";
          entity;
          measured_attribute = attribute;
          min_feet = decimal "5.0";
        };
    entity;
    attribute;
    valid_window = { asof; valid_until };
  }

let has_entity_attr plan ea = List.mem ea plan.Solve.captures

let () =
  (* Three independent open requirements, each needing its own capture. *)
  (match
     Solve.plan_evidence_capture
       [
         open_req "job_1" "measured_clearance_ft";
         open_req "job_2" "measured_clearance_ft";
         open_req "job_3" "measured_clearance_ft";
       ]
       ~timeout_s:10
   with
  | Ok plan ->
      check "three independent requirements: total_captures = 3"
        (plan.total_captures = 3);
      check "three independent requirements: each settled by its own capture"
        (List.for_all
           (fun (req, settled) ->
             settled = (req.Solve.entity, req.Solve.attribute))
           plan.settled_by)
  | Error _ ->
      failwith "FAILED: expected Ok plan for three independent requirements");

  (* Two requirements resolving to the identical (entity, attribute)
     with overlapping windows settle together: 1 capture, not 2. *)
  (match
     Solve.plan_evidence_capture
       [
         open_req "job_7" "measured_clearance_ft";
         open_req "job_7" "measured_clearance_ft";
       ]
       ~timeout_s:10
   with
  | Ok plan ->
      check "shared fact: total_captures = 1" (plan.total_captures = 1);
      check "shared fact: capture is (job_7, measured_clearance_ft)"
        (has_entity_attr plan ("job_7", "measured_clearance_ft"));
      check "shared fact: both requirements settled by the same capture"
        (match plan.settled_by with
        | [ (_, a); (_, b) ] ->
            a = ("job_7", "measured_clearance_ft")
            && b = ("job_7", "measured_clearance_ft")
        | _ -> false)
  | Error _ -> failwith "FAILED: expected Ok plan for shared-fact case");

  (* Same (entity, attribute) but disjoint validity windows:
     never merged, even though identity otherwise matches. *)
  (match
     Solve.plan_evidence_capture
       [
         open_req "job_7" "measured_clearance_ft" ~asof:1000.0
           ~valid_until:1010.0;
         open_req "job_7" "measured_clearance_ft" ~asof:2000.0;
       ]
       ~timeout_s:10
   with
  | Ok plan ->
      check "disjoint windows: never merged (total_captures = 2)"
        (plan.total_captures = 2)
  | Error _ -> failwith "FAILED: expected Ok plan for disjoint-window case");

  (* Similar-but-not-identical attribute names are never fuzzy-matched:
     the merge rule's identity half, not just its window half. *)
  (match
     Solve.plan_evidence_capture
       [
         open_req "job_7" "measured_clearance_ft";
         open_req "job_7" "measured_clearance_feet";
       ]
       ~timeout_s:10
   with
  | Ok plan ->
      check "near-miss attribute names: never fuzzy-merged (total_captures = 2)"
        (plan.total_captures = 2)
  | Error _ -> failwith "FAILED: expected Ok plan for near-miss-attribute case");

  (* A deliberately tiny timeout, forced deterministically rather
     than by hoping a real ASP instance happens to be slow: same_fact's
     actual overlap relation isn't an adversarial worst case for a real
     solver, so "make the input big" is not a reliable way to trigger
     this. Instead, a fake `clingo` (a shell script that just sleeps)
     gets prepended onto PATH ahead of the real one; `timeout 1s` then
     deterministically kills it at exactly the boundary run_clingo's own
     exit-124 dispatch already maps to Timeout. This exercises the real
     run_clingo/timeout wrapping code path, not a mocked return value. *)
  let fake_bin_dir = Filename.temp_file "gantry_fake_bin_" "" in
  Sys.remove fake_bin_dir;
  Unix.mkdir fake_bin_dir 0o755;
  let fake_clingo_path = Filename.concat fake_bin_dir "clingo" in
  let oc = open_out fake_clingo_path in
  output_string oc "#!/bin/sh\nsleep 5\n";
  close_out oc;
  Unix.chmod fake_clingo_path 0o755;
  (* GANTRY_CLINGO_PATH is checked before PATH (reasoning_backend.ml's
     own documented precedence); clearing it is required so the fake
     binary on PATH is actually what gets run, not a real clingo the
     ambient environment happens to point the override at. *)
  Unix.putenv "GANTRY_CLINGO_PATH" "";
  Unix.putenv "PATH" (fake_bin_dir ^ ":/usr/bin:/bin");
  (match
     Solve.plan_evidence_capture
       [ open_req "job_1" "measured_clearance_ft" ]
       ~timeout_s:1
   with
  | Error Reasoning_backend.Timeout -> ()
  | Ok _ ->
      failwith
        "FAILED: expected Timeout against a deliberately-slow fake clingo, got \
         Ok"
  | Error other ->
      failwith
        (Printf.sprintf "FAILED: expected Timeout, got: %s"
           (Reasoning_backend.describe other)));

  (* Solve backend unavailable: never a plan computed by any
     other means. Same PATH-restriction technique as test_solve_soundness
     (GANTRY_CLINGO_PATH is already cleared above). *)
  Unix.putenv "PATH" "/usr/bin:/bin";
  check "backend unavailable: never a plan computed by any other means"
    (match
       Solve.plan_evidence_capture
         [ open_req "job_1" "measured_clearance_ft" ]
         ~timeout_s:10
     with
    | Error (Reasoning_backend.Backend_error _ | Reasoning_backend.Timeout) ->
        true
    | _ -> false);

  print_endline
    "OK: all lib/decide Solve.plan_evidence_capture assertions passed"
