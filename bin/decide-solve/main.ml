(* The process boundary spec 005's harness needs: a stdin-JSON ->
   Solve.plan_evidence_capture -> stdout-JSON CLI, structured identically
   to bin/decide/main.ml (contracts/solve-cli-contract.md). Solve itself
   is unchanged (spec 004); this binary only adds the envelope that
   lets a Python process feed it a real, Decide-derived open-requirement
   set, since bin/spike/decide_solve_demo.ml's hardcoded subcommands
   cannot (specs/005-bench-of-benchmarks/research.md Decision 1).

   check_soundness is deliberately NOT exposed here: this feature's
   Case never calls it, and adding unused CLI surface would be scope
   creep (plan.md Known Gap #1). *)

open Jsondec

let fail (e : decode_error) =
  print_string (Yojson.Safe.to_string (error_to_json e));
  exit 1

(* The real Case has 3 open requirements; any cap in the hundreds is
   free for every real caller. Without a cap, evidence_facts's O(n^2)
   same_fact generation (lib/decide/solve.ml) makes a large
   open_requirements list a cheap way to burn CPU/memory well before
   the solver timeout ever has a chance to fire: measured, 4000 entries
   with a shared (entity, attribute) runs 12+ seconds and ~450MB before
   clingo is even invoked. Rejecting oversized input at decode time,
   before any fact generation, is the fix; it belongs on this wire
   boundary, not inside Solve, which has no contract-level notion of
   "too many" and shouldn't invent one. *)
let max_open_requirements = 500

let open_requirement_of_json (json : Yojson.Safe.t) :
    (Solve.open_requirement, decode_error) result =
  match json with
  | `Assoc fields -> (
      match field fields "requirement" with
      | None ->
          Error
            (decode_error "missing_field" ~message:"requirement is required")
      | Some requirement_json -> (
          match Wire.requirement_of_json requirement_json with
          | Error e -> Error e
          | Ok requirement -> (
              require_string fields "entity" >>= fun entity ->
              require_string fields "attribute" >>= fun attribute ->
              match field fields "valid_window" with
              | None ->
                  Error
                    (decode_error "missing_field"
                       ~message:"valid_window is required")
              | Some (`Assoc vw_fields) -> (
                  match optional_timestamp vw_fields "asof" with
                  | Error e -> Error e
                  | Ok None ->
                      Error
                        (decode_error "missing_field"
                           ~message:"valid_window.asof is required")
                  | Ok (Some asof) -> (
                      match optional_timestamp vw_fields "valid_until" with
                      | Error e -> Error e
                      | Ok valid_until ->
                          Ok
                            Solve.
                              {
                                requirement;
                                entity;
                                attribute;
                                valid_window = { asof; valid_until };
                              }))
              | Some _ ->
                  Error
                    (decode_error "invalid_field"
                       ~message:"valid_window must be a JSON object"))))
  | _ ->
      Error
        (decode_error "invalid_field"
           ~message:"open_requirements item must be a JSON object")

let entity_attr_to_json (entity, attribute) =
  `List [ `String entity; `String attribute ]

let plan_to_json (plan : Solve.plan) : Yojson.Safe.t =
  `Assoc
    [
      ("total_captures", `Int plan.total_captures);
      ("captures", `List (List.map entity_attr_to_json plan.captures));
      ( "settled_by",
        `List
          (List.map
             (fun (req, capture) ->
               `List
                 [
                   `Assoc
                     [
                       ("entity", `String req.Solve.entity);
                       ("attribute", `String req.Solve.attribute);
                     ];
                   entity_attr_to_json capture;
                 ])
             plan.settled_by) );
    ]

(* Reasoning_backend.status -> the contract's error taxonomy. Unsat/
   Ok_result are structurally unreachable for plan_evidence_capture
   (contracts/solve-cli-contract.md): if ever observed, that is a bug
   in Solve itself, not a shape this CLI should crash on, so both are
   reported as malformed_response rather than pattern-match-failing. *)
let status_to_error (status : Reasoning_backend.status) : Yojson.Safe.t =
  match status with
  | Reasoning_backend.Timeout ->
      error_to_json
        (decode_error "timeout" ~message:(Reasoning_backend.describe status))
  | Reasoning_backend.Backend_error _ ->
      error_to_json
        (decode_error "backend_error"
           ~message:(Reasoning_backend.describe status))
  | Reasoning_backend.Malformed_response _ ->
      error_to_json
        (decode_error "malformed_response"
           ~message:(Reasoning_backend.describe status))
  | Reasoning_backend.Unsat | Reasoning_backend.Ok_result _ ->
      error_to_json
        (decode_error "malformed_response"
           ~message:
             (Printf.sprintf "unreachable status for plan_evidence_capture: %s"
                (Reasoning_backend.describe status)))

let () =
  if
    Array.length Sys.argv > 1 && (Sys.argv.(1) = "--help" || Sys.argv.(1) = "-h")
  then (
    print_endline
      "usage: bin/decide-solve  (reads one JSON planning request on stdin, \
       writes the plan JSON to stdout)";
    print_endline
      "contract: specs/005-bench-of-benchmarks/contracts/solve-cli-contract.md";
    exit 0);
  let raw = In_channel.input_all stdin in
  match Yojson.Safe.from_string raw with
  | exception Yojson.Json_error msg ->
      fail (decode_error "decode_failure" ~message:msg)
  | `Assoc fields -> (
      match require_int fields "timeout_s" with
      | Error e -> fail e
      | Ok timeout_s when timeout_s <= 0 ->
          fail
            (decode_error "invalid_field"
               ~message:
                 (Printf.sprintf "timeout_s must be a positive integer, got %d"
                    timeout_s))
      | Ok timeout_s -> (
          match field fields "open_requirements" with
          | Some (`List items) when List.length items > max_open_requirements ->
              fail
                (decode_error "invalid_field"
                   ~message:
                     (Printf.sprintf
                        "open_requirements has %d items, exceeding the %d-item \
                         limit"
                        (List.length items) max_open_requirements))
          | Some (`List items) -> (
              let results = List.map open_requirement_of_json items in
              match List.find_opt Result.is_error results with
              | Some (Error e) -> fail e
              | Some (Ok _) ->
                  assert false
                  (* Result.is_error (Ok _) is false by construction: unreachable. *)
              | None -> (
                  let open_requirements =
                    List.filter_map Result.to_option results
                  in
                  match
                    Solve.plan_evidence_capture open_requirements ~timeout_s
                  with
                  | Ok plan ->
                      print_string (Yojson.Safe.to_string (plan_to_json plan))
                  | Error status ->
                      print_string
                        (Yojson.Safe.to_string (status_to_error status));
                      exit 1))
          | Some _ ->
              fail
                (decode_error "invalid_field"
                   ~message:"open_requirements must be a JSON array")
          | None ->
              fail
                (decode_error "missing_field"
                   ~message:
                     "open_requirements is required (send [] if intentionally \
                      empty)")))
  | _ ->
      fail
        (decode_error "decode_failure"
           ~message:"top-level JSON is not an object")
