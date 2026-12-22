(* The process boundary specs/002's benchmark actually needs: a
   stdin-JSON -> Decide -> stdout-JSON CLI, so a Python `decide_kernel`
   condition calls the real kernel instead of a hardcoded demo.

   CALLER-SUPPLIED EVIDENCE MODE, by design: provenance_class in this
   payload is caller-declared and trusted, because this CLI is specs/002's
   deterministic-replay vehicle: the verdict must be a pure function of
   the payload (see replay.t), which a store read could not give without
   snapshotting. The store-backed path with ENFORCED effective provenance
   is lib/mcp's `evaluate` tool over Factlog.evidence_for; this binary
   stays the isolated kernel boundary.

   Decoding and encoding live in lib/decide's Wire module and the
   stop-work gate in its Gate module, shared verbatim with the MCP
   evaluate tool so the two assembly points cannot drift. What remains
   here is only the envelope: read stdin, decode the envelope fields,
   partition evidence decode results, print the verdict.

   Decoding is fail-closed via Jsondec (see jsondec.mli). Wall-clock now
   is used for exactly one thing: defaulting an omitted evaluated_at. *)

open Jsondec

let fail (e : decode_error) =
  print_string (Yojson.Safe.to_string (error_to_json e));
  exit 1

let () =
  if
    Array.length Sys.argv > 1 && (Sys.argv.(1) = "--help" || Sys.argv.(1) = "-h")
  then (
    print_endline
      "usage: bin/decide  (reads one JSON evaluation request on stdin, writes \
       the verdict JSON to stdout)";
    print_endline
      "contract: \
       specs/003-telecom-field-compliance/contracts/decide-cli-contract.md";
    exit 0);
  let raw = In_channel.input_all stdin in
  let now = Unix.gettimeofday () in
  match Yojson.Safe.from_string raw with
  | exception Yojson.Json_error msg ->
      fail (decode_error "decode_failure" ~message:msg)
  | `Assoc fields -> (
      match optional_timestamp fields "evaluated_at" with
      | Error e -> fail e
      | Ok evaluated_at -> (
          let evaluated_at = Option.value evaluated_at ~default:now in
          match require_string fields "rule_set_version" with
          | Error e -> fail e
          | Ok rule_set_version -> (
              match field fields "requirement" with
              | None ->
                  fail
                    (decode_error "missing_field"
                       ~message:"requirement is required")
              | Some requirement_json -> (
                  match Wire.requirement_of_json requirement_json with
                  | Error e -> fail e
                  | Ok requirement -> (
                      (* "evidence" is REQUIRED, even when intentionally
                         empty (send `[]`): treating an absent key as
                         "legitimately empty" would silently accept a
                         mis-keyed payload (e.g. a caller still using an
                         old "facts" name) as a zero-evidence scenario
                         instead of erroring. No input shape resolves to
                         empty evidence except an explicit
                         `"evidence": []`. *)
                      match field fields "evidence" with
                      | Some (`List items) ->
                          let results =
                            List.map (Wire.fact_of_json ~evaluated_at) items
                          in
                          let evidence =
                            List.filter_map
                              (function
                                | Wire.Fact_ok f -> Some f
                                | Wire.Fact_dropped _ -> None)
                              results
                          in
                          let dropped =
                            List.filter_map
                              (function
                                | Wire.Fact_dropped d -> Some d
                                | Wire.Fact_ok _ -> None)
                              results
                          in
                          let verdict =
                            Gate.evaluate_gated ~rule_set_version ~evaluated_at
                              requirement ~evidence ~dropped
                          in
                          print_string
                            (Yojson.Safe.to_string
                               (Wire.verdict_to_json verdict ~dropped))
                      | Some _ ->
                          fail
                            (decode_error "invalid_field"
                               ~message:"evidence must be a JSON array")
                      | None ->
                          fail
                            (decode_error "missing_field"
                               ~message:
                                 "evidence is required (send [] if \
                                  intentionally empty)"))))))
  | _ ->
      fail
        (decode_error "decode_failure"
           ~message:"top-level JSON is not an object")
