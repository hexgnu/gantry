(* Perf harness behind the find_entities numbers; not run by `dune runtest`
   (the timed regression check lives in test_factlog.ml). Reproduce:
     dune exec lib/factlog/test/bench_find.exe 20000
   Without the entity index: 3.2s find_entities at 20k, ~60s at 80k.
   With it: ~6ms at 20k, ~30ms at 80k. *)

let () =
  let log_path = Filename.temp_file "factlog_bench" ".jsonl" in
  Sys.remove log_path;
  let store =
    Factlog.open_ ~log_path
      Factlog.
        {
          schema_version = "bench";
          attributes =
            [
              {
                attribute = "amount";
                value_kind = Num_kind;
                allowed_values = None;
                unit_ = None;
                max_provenance_class = None;
              };
            ];
          caller_channels = [ ("tester", Core.Measured) ];
        }
  in
  let n = int_of_string Sys.argv.(1) in
  let inputs =
    List.init n (fun i ->
        Factlog.
          {
            entity = Printf.sprintf "entity_%06d" i;
            attribute = "amount";
            value = Core.Str (string_of_int i);
            declared_provenance_class = Core.Measured;
            asof = None;
            valid_until = None;
            quote = None;
          })
  in
  let t0 = Unix.gettimeofday () in
  (match
     Factlog.assert_facts store ~caller_identity:"tester" ~idempotency_key:None
       ~source_text:None inputs
   with
  | Ok _ -> ()
  | Error _ -> failwith "bench seed failed");
  Printf.printf "seed %d entities (one batch): %.3fs\n%!" n
    (Unix.gettimeofday () -. t0);
  let t0 = Unix.gettimeofday () in
  let entities, truncated =
    Factlog.find_entities store ~entity_prefix:(Some "entity_") ~attribute:None
      ~attribute_value:None ~max_results:1000
  in
  Printf.printf
    "find_entities prefix scan: %.3fs (%d results, truncated=%b)\n%!"
    (Unix.gettimeofday () -. t0)
    (List.length entities) truncated;
  let t0 = Unix.gettimeofday () in
  let entities, _ =
    Factlog.find_entities store ~entity_prefix:None ~attribute:(Some "amount")
      ~attribute_value:(Some (Core.Str "17")) ~max_results:1000
  in
  Printf.printf "find_entities attribute_value scan: %.3fs (%d results)\n%!"
    (Unix.gettimeofday () -. t0)
    (List.length entities);
  let t0 = Unix.gettimeofday () in
  let state =
    Factlog.get_current store ~entity:"entity_000000" ~attributes:None
      ~max_attributes:None ~now:(Unix.gettimeofday ())
  in
  Printf.printf "get_current one entity: %.3fs (%d attrs)\n%!"
    (Unix.gettimeofday () -. t0)
    (List.length state.attributes);
  Factlog.close store;
  Sys.remove log_path
