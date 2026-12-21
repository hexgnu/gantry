(* Property tests over the append-only/time-travel invariants (T027,
   plan.md's Testing section): never-mutate, and get_as_of correctness.
   Each property run gets a fresh store with a throwaway temp log file
   -- these are genuinely random, not a fixed example-based check. *)

let decimal_exn s = Option.get (Core.decimal_of_string s)

let fresh_store () : Factlog.t =
  let log_path = Filename.temp_file "factlog_test" ".jsonl" in
  Sys.remove log_path;
  Factlog.open_ ~log_path
    Factlog.
      {
        schema_version = "test";
        attributes = [ { attribute = "amount"; value_kind = Num_kind; allowed_values = None; unit_ = None; max_provenance_class = None } ];
        caller_channels = [ ("tester", Core.Measured) ];
      }

let assert_amount (store : Factlog.t) (v : int) : int =
  match
    Factlog.assert_fact store ~caller_identity:"tester" ~idempotency_key:None ~source_text:None
      Factlog.
        {
          entity = "e";
          attribute = "amount";
          value = Core.Num (decimal_exn (string_of_int v));
          declared_provenance_class = Core.Measured;
          asof = None;
          valid_until = None;
          quote = None;
        }
  with
  | Ok ok -> ok.transaction_id
  | Error _ -> failwith "unexpected assert failure in test"

let value_at (store : Factlog.t) (tx : int) : string =
  match Factlog.get_as_of store ~entity:"e" ~transaction_id:(Some tx) ~as_of_time:None ~now:(Unix.gettimeofday ()) with
  | Ok (state : Factlog.current_state) -> (
      match List.assoc_opt "amount" state.attributes with
      | Some (v : Factlog.fact_view) -> Core.string_of_value v.value
      | None -> failwith "missing amount in get_as_of result")
  | Error _ -> failwith "unexpected get_as_of failure in test"

let test_time_travel =
  QCheck.Test.make ~count:50 ~name:"get_as_of returns exactly what was true at that transaction, never a later value"
    QCheck.(list_size (Gen.int_range 1 8) nat_small)
    (fun values ->
      let values = List.sort_uniq compare values in
      match values with
      | [] -> true
      | _ ->
          let store = fresh_store () in
          let txs = List.map (assert_amount store) values in
          List.for_all2 (fun v tx -> value_at store tx = string_of_int v) values txs)

let test_never_mutate =
  QCheck.Test.make ~count:50 ~name:"a later assertion never changes an earlier transaction's as-of value"
    QCheck.(pair nat_small (list_size (Gen.int_range 1 5) nat_small))
    (fun (first, rest) ->
      let store = fresh_store () in
      let tx1 = assert_amount store first in
      let before = value_at store tx1 in
      List.iter (fun v -> ignore (assert_amount store v)) rest;
      let after = value_at store tx1 in
      before = after && before = string_of_int first)

let () = exit (QCheck_runner.run_tests ~verbose:true [ test_time_travel; test_never_mutate ])
