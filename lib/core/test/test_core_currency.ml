(* Core.is_current boundary pins: the validity window is inclusive on
   both ends (asof = at is effective and valid_until = at is still
   current), and each failure side carries its own typed error with the
   boundary timestamp. *)

open Testkit

let ground ~(asof : float) ~(valid_until : float option) :
    Core.grounded Core.term =
  let provenance =
    Core.
      {
        asserted_by = "tester";
        asserted_at = asof;
        provenance_class = Measured;
      }
  in
  match
    Core.ground
      (Core.raw ~entity:"e" ~attribute:"a" ~value:(Some (Core.Str "v")))
      provenance
      Core.{ asof; valid_until }
  with
  | Ok fact -> fact
  | Error _ -> failwith "setup: ground must succeed"

let () =
  let fact = ground ~asof:1000.0 ~valid_until:(Some 2000.0) in
  (match Core.is_current fact 1000.0 with
  | Ok current ->
      check "asof = at is effective, checked_at = at"
        (Core.current_fact_checked_at current = 1000.0)
  | Error _ -> failwith "asof = at must be effective (inclusive boundary)");
  (match Core.is_current fact 999.999999 with
  | Error (Core.Not_yet_effective_until t) ->
      check "not-yet-effective carries the asof" (t = 1000.0)
  | _ -> failwith "at just before asof must be Not_yet_effective_until");
  (match Core.is_current fact 2000.0 with
  | Ok _ -> ()
  | Error _ ->
      failwith "valid_until = at must still be current (inclusive boundary)");
  (match Core.is_current fact 2000.000001 with
  | Error (Core.Stale_since t) ->
      check "stale carries the valid_until" (t = 2000.0)
  | _ -> failwith "at just past valid_until must be Stale_since");
  (* No valid_until: current from asof onward, never stale. *)
  let open_ended = ground ~asof:1000.0 ~valid_until:None in
  (match Core.is_current open_ended 999.0 with
  | Error (Core.Not_yet_effective_until _) -> ()
  | _ -> failwith "an open-ended fact is still gated by its asof");
  (match Core.is_current open_ended 5000.0 with
  | Ok _ -> ()
  | Error _ -> failwith "an open-ended fact past its asof is current");
  print_endline "test_core_currency: all checks passed"
