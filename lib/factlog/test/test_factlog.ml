(* Property tests over the append-only/time-travel invariants
   (plan.md's Testing section): never-mutate, and get_as_of correctness.
   Each property run gets a fresh store with a throwaway temp log file;
   these are genuinely random, not a fixed example-based check. *)

open Testkit

let store_at ?idempotency_window_seconds ?max_idempotency_entries
    (log_path : string) : Factlog.t =
  Factlog.open_ ?idempotency_window_seconds ?max_idempotency_entries ~log_path
    Factlog.
      {
        schema_version = "test";
        attributes =
          [
            {
              attribute = "amount";
              value_kind = Num_kind;
              allowed_values = None;
              unit_ = None;
              max_provenance_class = None;
            };
            {
              attribute = "note";
              value_kind = Str_kind;
              allowed_values = None;
              unit_ = None;
              max_provenance_class = None;
            };
            {
              attribute = "state";
              value_kind = Enum_kind;
              allowed_values = Some [ "on"; "off" ];
              unit_ = None;
              max_provenance_class = None;
            };
            {
              attribute = "flag";
              value_kind = Bool_kind;
              allowed_values = None;
              unit_ = None;
              max_provenance_class = None;
            };
          ];
        caller_channels =
          [ ("tester", Core.Measured); ("tester2", Core.Measured) ];
      }

let fresh_log_path () : string =
  let log_path = Filename.temp_file "factlog_test" ".jsonl" in
  Sys.remove log_path;
  log_path

let fresh_store () : Factlog.t = store_at (fresh_log_path ())

let assert_amount (store : Factlog.t) (v : int) : int =
  match
    Factlog.assert_fact store ~caller_identity:"tester" ~idempotency_key:None
      ~source_text:None
      Factlog.
        {
          entity = "e";
          attribute = "amount";
          value = Core.Num (decimal (string_of_int v));
          declared_provenance_class = Core.Measured;
          asof = None;
          valid_until = None;
          quote = None;
        }
  with
  | Ok ok -> ok.transaction_id
  | Error _ -> failwith "unexpected assert failure in test"

let value_at (store : Factlog.t) (tx : int) : string =
  match
    Factlog.get_as_of store ~entity:"e" ~transaction_id:(Some tx)
      ~as_of_time:None ~now:(Unix.gettimeofday ())
  with
  | Ok (state : Factlog.current_state) -> (
      match List.assoc_opt "amount" state.attributes with
      | Some (v : Factlog.fact_view) -> Core.string_of_value v.value
      | None -> failwith "missing amount in get_as_of result")
  | Error _ -> failwith "unexpected get_as_of failure in test"

let test_time_travel =
  QCheck.Test.make ~count:50
    ~name:
      "get_as_of returns exactly what was true at that transaction, never a \
       later value"
    QCheck.(list_size (Gen.int_range 1 8) nat_small)
    (fun values ->
      let values = List.sort_uniq compare values in
      match values with
      | [] -> true
      | _ ->
          let store = fresh_store () in
          let txs = List.map (assert_amount store) values in
          List.for_all2
            (fun v tx -> value_at store tx = string_of_int v)
            values txs)

let test_never_mutate =
  QCheck.Test.make ~count:50
    ~name:"a later assertion never changes an earlier transaction's as-of value"
    QCheck.(pair nat_small (list_size (Gen.int_range 1 5) nat_small))
    (fun (first, rest) ->
      let store = fresh_store () in
      let tx1 = assert_amount store first in
      let before = value_at store tx1 in
      List.iter (fun v -> ignore (assert_amount store v)) rest;
      let after = value_at store tx1 in
      before = after && before = string_of_int first)

(* Decimal-string coercion against a Num_kind attribute (the MCP wire
   rejects JSON floats per ADR-0022, so "3.5" over the wire is the only
   way a fractional number can arrive). Example-based, not property-
   based: each case pins one exact contract point. *)

let assert_value (store : Factlog.t) ~(attribute : string) (value : Core.value)
    =
  Factlog.assert_fact store ~caller_identity:"tester" ~idempotency_key:None
    ~source_text:None
    Factlog.
      {
        entity = "e";
        attribute;
        value;
        declared_provenance_class = Core.Measured;
        asof = None;
        valid_until = None;
        quote = None;
      }

let current_value (store : Factlog.t) ~(attribute : string) : Core.value =
  let state =
    Factlog.get_current store ~entity:"e" ~attributes:None ~max_attributes:None
      ~now:(Unix.gettimeofday ())
  in
  match List.assoc_opt attribute state.attributes with
  | Some (v : Factlog.fact_view) -> v.value
  | None ->
      failwith (Printf.sprintf "missing %s in get_current result" attribute)

let () =
  let store = fresh_store () in
  (* A decimal string against a number attribute coerces to Num and reads back as "3.5". *)
  (match assert_value store ~attribute:"amount" (Core.Str "3.5") with
  | Ok _ -> ()
  | Error _ -> failwith "asserting \"3.5\" to a number attribute must succeed");
  (match current_value store ~attribute:"amount" with
  | Core.Num d ->
      check "stored value reads back as 3.5" (Core.string_of_decimal d = "3.5")
  | Core.Str _ | Core.Bool _ ->
      failwith "stored value for a number attribute must be Num, not Str/Bool");
  (* Round-trip: re-asserting the read-back string form still succeeds and stays Num. *)
  (match
     assert_value store ~attribute:"amount"
       (Core.Str
          (Core.string_of_value (current_value store ~attribute:"amount")))
   with
  | Ok _ -> ()
  | Error _ -> failwith "round-trip read->assert of a number value must succeed");
  check "round-tripped value is still Num 3.5"
    (match current_value store ~attribute:"amount" with
    | Core.Num d -> Core.string_of_decimal d = "3.5"
    | _ -> false);
  (* A non-decimal string against a number attribute is still a kind mismatch. *)
  (match assert_value store ~attribute:"amount" (Core.Str "abc") with
  | Error
      (`Fact
         (Factlog.Value_kind_mismatch { expected_value_kind = Factlog.Num_kind }))
    ->
      ()
  | Ok _ | Error _ ->
      failwith
        "asserting \"abc\" to a number attribute must fail value_kind_mismatch");
  (* A decimal-looking string against a string attribute stays a Str; no magic. *)
  (match assert_value store ~attribute:"note" (Core.Str "3.5") with
  | Ok _ -> ()
  | Error _ -> failwith "asserting \"3.5\" to a string attribute must succeed");
  check "string attribute keeps Str, never coerces"
    (match current_value store ~attribute:"note" with
    | Core.Str s -> s = "3.5"
    | _ -> false)

(* --- idempotency: durability, caller scoping, payload identity --- *)

let num_input ~(entity : string) (v : string) : Factlog.assert_input =
  Factlog.
    {
      entity;
      attribute = "amount";
      value = Core.Str v;
      declared_provenance_class = Core.Measured;
      asof = None;
      valid_until = None;
      quote = None;
    }

let assert_with_key (store : Factlog.t) ~(caller : string) ~(key : string)
    (input : Factlog.assert_input) =
  Factlog.assert_fact store ~caller_identity:caller ~idempotency_key:(Some key)
    ~source_text:None input

let history_length (store : Factlog.t) ~(entity : string) : int =
  let entries, _ =
    Factlog.get_history store ~entity ~attribute:(Some "amount")
      ~max_entries:None
  in
  List.length entries

let () =
  let log_path = fresh_log_path () in
  let store = store_at log_path in
  let tx1 =
    match
      assert_with_key store ~caller:"tester" ~key:"K"
        (num_input ~entity:"inv" "1")
    with
    | Ok ok -> ok.transaction_id
    | Error _ -> failwith "idempotency: first keyed assert must succeed"
  in
  (* Same caller, same key, same payload, same process: the cached ack. *)
  (match
     assert_with_key store ~caller:"tester" ~key:"K"
       (num_input ~entity:"inv" "1")
   with
  | Ok ok ->
      check "same-process keyed retry returns the original transaction_id"
        (ok.transaction_id = tx1)
  | Error _ -> failwith "same-process keyed retry must succeed");
  check "same-process keyed retry commits nothing new"
    (history_length store ~entity:"inv" = 1);
  (* Same caller, same key, DIFFERENT payload: an explicit typed error,
     never the cached ack. *)
  (match
     assert_with_key store ~caller:"tester" ~key:"K"
       (num_input ~entity:"inv" "2")
   with
  | Error `Idempotency_key_reuse -> ()
  | Ok _ ->
      failwith
        "key reuse with a different payload must not return the cached ack"
  | Error _ ->
      failwith
        "key reuse with a different payload must be `Idempotency_key_reuse");
  (* DIFFERENT caller, same key string, different facts: a different key
     entirely, so caller B's facts commit and B never sees A's ack. *)
  (match
     assert_with_key store ~caller:"tester2" ~key:"K"
       (num_input ~entity:"inv-b" "7")
   with
  | Ok ok ->
      check
        "cross-caller same key string commits the second caller's own \
         transaction"
        (ok.transaction_id <> tx1)
  | Error _ ->
      failwith "cross-caller assert with a colliding key string must succeed");
  check "cross-caller facts are actually committed"
    (history_length store ~entity:"inv-b" = 1);
  (* Restart: the idempotency table must be rebuilt from the log. *)
  Factlog.close store;
  let store2 = store_at log_path in
  check "within-window keys are rebuilt at open"
    (Factlog.idempotency_entries store2 = 2);
  (match
     assert_with_key store2 ~caller:"tester" ~key:"K"
       (num_input ~entity:"inv" "1")
   with
  | Ok ok ->
      check
        "restart-then-retry returns the original transaction_id, not a \
         duplicate"
        (ok.transaction_id = tx1)
  | Error _ ->
      failwith "restart-then-retry with the identical payload must succeed");
  check "restart-then-retry mints no duplicate transaction"
    (history_length store2 ~entity:"inv" = 1);
  (match
     assert_with_key store2 ~caller:"tester" ~key:"K"
       (num_input ~entity:"inv" "9")
   with
  | Error `Idempotency_key_reuse -> ()
  | _ ->
      failwith
        "restart + key reuse with a different payload must be \
         `Idempotency_key_reuse");
  Factlog.close store2

(* --- WAL: torn final line is truncated and reported; mid-log corruption stays fatal --- *)

let read_file (path : string) : string =
  let ic = open_in_bin path in
  let n = in_channel_length ic in
  let s = really_input_string ic n in
  close_in ic;
  s

(* Runs [f] with fd 2 redirected to a temp file, returns (result of f,
   captured stderr). Factlog reports a dropped torn tail on stderr. *)
let with_captured_stderr (f : unit -> 'a) : 'a * string =
  flush stderr;
  let saved = Unix.dup Unix.stderr in
  let path = Filename.temp_file "factlog_stderr" ".txt" in
  let fd = Unix.openfile path [ Unix.O_WRONLY; Unix.O_TRUNC ] 0o600 in
  Unix.dup2 fd Unix.stderr;
  Unix.close fd;
  let restore () =
    flush stderr;
    Unix.dup2 saved Unix.stderr;
    Unix.close saved
  in
  let result =
    try f ()
    with e ->
      restore ();
      raise e
  in
  restore ();
  (result, read_file path)

let two_tx_log () : string =
  let log_path = fresh_log_path () in
  let store = store_at log_path in
  (match
     Factlog.assert_fact store ~caller_identity:"tester" ~idempotency_key:None
       ~source_text:None
       (num_input ~entity:"e" "1")
   with
  | Ok _ -> ()
  | Error _ -> failwith "torn-tail setup: first assert must succeed");
  (match
     Factlog.assert_fact store ~caller_identity:"tester" ~idempotency_key:None
       ~source_text:None
       (num_input ~entity:"e" "2")
   with
  | Ok _ -> ()
  | Error _ -> failwith "torn-tail setup: second assert must succeed");
  Factlog.close store;
  log_path

let () =
  let log_path = two_tx_log () in
  let size = (Unix.stat log_path).Unix.st_size in
  Unix.truncate log_path (size - 25) (* tear the final record mid-line *);
  let store, reported = with_captured_stderr (fun () -> store_at log_path) in
  check "torn tail: the drop is reported on stderr"
    (Factlog.contains_substring ~needle:"torn final log line" reported);
  check "torn tail: only the acked transaction survives"
    (history_length store ~entity:"e" = 1);
  let tx =
    match
      Factlog.assert_fact store ~caller_identity:"tester" ~idempotency_key:None
        ~source_text:None
        (num_input ~entity:"e" "3")
    with
    | Ok ok -> ok.transaction_id
    | Error _ -> failwith "torn tail: asserting after recovery must succeed"
  in
  check "torn tail: the never-acked tx_id is reused" (tx = 2);
  Factlog.close store;
  (* The truncated-then-appended log must replay cleanly. *)
  let store2 = store_at log_path in
  check "torn tail: log replays cleanly after recovery + new commit"
    (history_length store2 ~entity:"e" = 2);
  Factlog.close store2

let () =
  let log_path = two_tx_log () in
  let lines = String.split_on_char '\n' (read_file log_path) in
  (match lines with
  | first :: rest ->
      let torn_first = String.sub first 0 (String.length first - 30) in
      let oc = open_out_bin log_path in
      output_string oc (String.concat "\n" (torn_first :: rest));
      close_out oc
  | [] -> failwith "mid-log setup: expected a two-line log");
  match store_at log_path with
  | exception Failure msg ->
      check "mid-log corruption is fatal with an actionable message"
        (Factlog.contains_substring ~needle:"corrupt log entry" msg)
  | store ->
      Factlog.close store;
      failwith "mid-log corruption must fail the open, not be skipped"

(* --- WAL: open_ must take the lock BEFORE replay can truncate ---
   If replay ran before lockf, a second process merely ATTEMPTING
   startup against a live log could truncate the owner's in-flight
   (soon-to-be-acked) commit as a "torn tail",
   then die on the lock. Here a real second process (fork) holds the
   lock with a half-flushed record; open_ must fail with the lock error
   without modifying a single byte of the file. *)

let () =
  let log_path = fresh_log_path () in
  let store = store_at log_path in
  (match
     Factlog.assert_fact store ~caller_identity:"tester" ~idempotency_key:None
       ~source_text:None
       (num_input ~entity:"e" "1")
   with
  | Ok _ -> ()
  | Error _ -> failwith "lock-order setup: first assert must succeed");
  Factlog.close store;
  let ready_r, ready_w = Unix.pipe () in
  match Unix.fork () with
  | 0 ->
      (* Child: the "owner" process mid-commit; it holds the exclusive
         lock and has flushed half of tx2's line. *)
      Unix.close ready_r;
      let oc = open_out_gen [ Open_append; Open_creat ] 0o644 log_path in
      Unix.lockf (Unix.descr_of_out_channel oc) Unix.F_TLOCK 0;
      output_string oc {|{"tx_id":2,"timestamp":17|};
      flush oc;
      ignore (Unix.write ready_w (Bytes.of_string "R") 0 1);
      Unix.close ready_w;
      Unix.sleep 30 (* hold the lock; the parent SIGKILLs us *);
      Unix._exit 0
  | child_pid ->
      Unix.close ready_w;
      ignore (Unix.read ready_r (Bytes.create 1) 0 1);
      Unix.close ready_r;
      let size_before = (Unix.stat log_path).Unix.st_size in
      (match store_at log_path with
      | exception Failure msg ->
          check "locked log: open_ fails with the explicit lock error"
            (Factlog.contains_substring ~needle:"already locked" msg)
      | second ->
          Factlog.close second;
          failwith "open_ against a log another process holds locked must fail");
      check "locked log: the owner's in-flight bytes are untouched"
        ((Unix.stat log_path).Unix.st_size = size_before);
      Unix.kill child_pid Sys.sigkill;
      ignore (Unix.waitpid [] child_pid);
      (* Once the owner is gone (lock released), the same half line IS a
         genuine torn tail: open_ succeeds and truncates it. *)
      let reopened, _reported =
        with_captured_stderr (fun () -> store_at log_path)
      in
      check "after the owner dies, the torn tail is recovered"
        (history_length reopened ~entity:"e" = 1);
      Factlog.close reopened

(* --- WAL: a failed log write returns Error and leaves memory unchanged --- *)

(* Close the store's own fd for [log_path] out from under it, via
   /proc/self/fd (this suite already assumes Linux elsewhere). The
   int->file_descr cast is the standard Unix-only trick; test-only. *)
let close_fd_pointing_at (path : string) : unit =
  let closed = ref false in
  Array.iter
    (fun fd ->
      match Unix.readlink ("/proc/self/fd/" ^ fd) with
      | target when target = path ->
          Unix.close (Obj.magic (int_of_string fd) : Unix.file_descr);
          closed := true
      | _ -> ()
      | exception _ -> ())
    (Sys.readdir "/proc/self/fd");
  if not !closed then failwith "io-failure setup: no fd found for the log file"

let () =
  let log_path = fresh_log_path () in
  let store = store_at log_path in
  (match
     Factlog.assert_fact store ~caller_identity:"tester" ~idempotency_key:None
       ~source_text:None
       (num_input ~entity:"e" "1")
   with
  | Ok _ -> ()
  | Error _ -> failwith "io-failure setup: first assert must succeed");
  close_fd_pointing_at log_path;
  (match
     Factlog.assert_fact store ~caller_identity:"tester" ~idempotency_key:None
       ~source_text:None
       (num_input ~entity:"e" "2")
   with
  | Error (`Commit_io_failure _) -> ()
  | Ok _ -> failwith "a failed log write must not be reported as committed"
  | Error _ -> failwith "a failed log write must be `Commit_io_failure");
  check "failed commit leaves in-memory state unchanged"
    (history_length store ~entity:"e" = 1);
  check "failed commit leaves the durable log unchanged"
    (List.length
       (List.filter
          (fun l -> String.trim l <> "")
          (String.split_on_char '\n' (read_file log_path)))
    = 1)

(* --- windowed idempotency: expiry, eviction, the memory backstop --- *)

(* Rewrite every line's commit timestamp to [timestamp]: manufactures a
   log whose keyed transactions are older than the idempotency window.
   Commit clamps timestamps monotonically, so an old-timestamped keyed
   line can only be built by hand, the same way the replay tests above
   hand-build torn lines. *)
let backdate_log (log_path : string) ~(timestamp : float) : unit =
  let lines =
    List.filter
      (fun l -> String.trim l <> "")
      (String.split_on_char '\n' (read_file log_path))
  in
  let oc = open_out_bin log_path in
  List.iter
    (fun line ->
      match Yojson.Safe.from_string line with
      | `Assoc fields ->
          let fields =
            List.map
              (fun (k, v) ->
                if k = "timestamp" then (k, `Float timestamp) else (k, v))
              fields
          in
          output_string oc (Yojson.Safe.to_string (`Assoc fields) ^ "\n")
      | _ -> failwith "backdate_log: expected a JSON object line")
    lines;
  close_out oc

(* A key older than the window: skipped at open, and a retry is a NEW
   request that commits again (the windowed promise, stated honestly). *)
let () =
  let log_path = fresh_log_path () in
  let store = store_at log_path in
  let tx1 =
    match
      assert_with_key store ~caller:"tester" ~key:"K"
        (num_input ~entity:"inv" "1")
    with
    | Ok ok -> ok.transaction_id
    | Error _ -> failwith "windowed: first keyed assert must succeed"
  in
  Factlog.close store;
  backdate_log log_path
    ~timestamp:
      (Unix.gettimeofday () -. Factlog.idempotency_window_seconds -. 3600.0);
  let store2 = store_at log_path in
  check "open_ skips keys older than the window on rebuild"
    (Factlog.idempotency_entries store2 = 0);
  check "the expired transaction's facts still replay"
    (history_length store2 ~entity:"inv" = 1);
  (match
     assert_with_key store2 ~caller:"tester" ~key:"K"
       (num_input ~entity:"inv" "1")
   with
  | Ok ok ->
      check "a byte-identical retry past the window mints a NEW transaction"
        (ok.transaction_id <> tx1)
  | Error _ ->
      failwith "a byte-identical retry past the window must commit anew");
  check "the past-window retry actually committed"
    (history_length store2 ~entity:"inv" = 2);
  Factlog.close store2

(* In-process expiry at lookup: the entry is still in the table (no
   sweep has run), but the window has passed, so even a DIFFERENT
   payload under the same key is a new request, never
   `Idempotency_key_reuse` from beyond the window. *)
let () =
  let store = store_at ~idempotency_window_seconds:0.05 (fresh_log_path ()) in
  let tx1 =
    match
      assert_with_key store ~caller:"tester" ~key:"K"
        (num_input ~entity:"inv" "1")
    with
    | Ok ok -> ok.transaction_id
    | Error _ -> failwith "lookup-expiry: first keyed assert must succeed"
  in
  Unix.sleepf 0.1;
  (match
     assert_with_key store ~caller:"tester" ~key:"K"
       (num_input ~entity:"inv" "2")
   with
  | Ok ok ->
      check "a different payload past the window commits a new transaction"
        (ok.transaction_id <> tx1)
  | Error `Idempotency_key_reuse ->
      failwith "a key past the window must not reject as key reuse"
  | Error _ -> failwith "a key past the window must commit a new transaction");
  check "the stale entry was replaced by the new commit's entry"
    (Factlog.idempotency_entries store = 1);
  check "both transactions are in history"
    (history_length store ~entity:"inv" = 2);
  Factlog.close store

(* At the cap, a new key sweeps EXPIRED keys only: fresh keys keep their
   replay promise through the sweep. *)
let () =
  let store =
    store_at ~idempotency_window_seconds:0.5 ~max_idempotency_entries:3
      (fresh_log_path ())
  in
  let keyed key entity =
    match
      assert_with_key store ~caller:"tester" ~key (num_input ~entity "1")
    with
    | Ok ok -> ok.transaction_id
    | Error _ -> failwith "at-cap sweep: keyed assert must succeed"
  in
  let _k1 = keyed "K1" "e1" in
  let _k2 = keyed "K2" "e2" in
  Unix.sleepf 0.75 (* K1/K2 age past the 0.5s window *);
  let k3 = keyed "K3" "e3" in
  check "below the cap nothing is swept yet"
    (Factlog.idempotency_entries store = 3);
  let _k4 = keyed "K4" "e4" (* at cap: must evict K1/K2, then insert *) in
  check "at-cap insert evicts only the expired keys"
    (Factlog.idempotency_entries store = 2);
  (match
     assert_with_key store ~caller:"tester" ~key:"K3"
       (num_input ~entity:"e3" "1")
   with
  | Ok ok ->
      check "a fresh key keeps its replay promise through the sweep"
        (ok.transaction_id = k3)
  | Error _ -> failwith "a fresh key must still replay after the sweep");
  Factlog.close store

(* At the cap with every key fresh: the hard error survives, now meaning
   "more than cap keys within one window", a real overload. *)
let () =
  let store = store_at ~max_idempotency_entries:2 (fresh_log_path ()) in
  let keyed key entity =
    match
      assert_with_key store ~caller:"tester" ~key (num_input ~entity "1")
    with
    | Ok ok -> ok.transaction_id
    | Error _ -> failwith "backstop: keyed assert must succeed"
  in
  let k1 = keyed "K1" "e1" in
  let _k2 = keyed "K2" "e2" in
  (match
     assert_with_key store ~caller:"tester" ~key:"K3"
       (num_input ~entity:"e3" "1")
   with
  | Error `Idempotency_table_full -> ()
  | Ok _ -> failwith "at-cap with every key fresh must refuse a new key"
  | Error _ ->
      failwith "at-cap with every key fresh must be `Idempotency_table_full`");
  check "the refused call committed nothing"
    (history_length store ~entity:"e3" = 0);
  (* Replayed keys and unkeyed calls are exempt from the cap. *)
  (match
     assert_with_key store ~caller:"tester" ~key:"K1"
       (num_input ~entity:"e1" "1")
   with
  | Ok ok ->
      check "replaying an existing key is exempt from the cap"
        (ok.transaction_id = k1)
  | Error _ -> failwith "a keyed replay must succeed at the cap");
  (match
     Factlog.assert_fact store ~caller_identity:"tester" ~idempotency_key:None
       ~source_text:None
       (num_input ~entity:"e4" "1")
   with
  | Ok _ -> ()
  | Error _ -> failwith "an unkeyed assert must succeed at the cap");
  Factlog.close store

(* The amortized sweep: expired keys are dropped by ordinary commit
   traffic, without any at-cap pressure. *)
let () =
  let store = store_at ~idempotency_window_seconds:0.05 (fresh_log_path ()) in
  (match
     assert_with_key store ~caller:"tester" ~key:"K"
       (num_input ~entity:"inv" "1")
   with
  | Ok _ -> ()
  | Error _ -> failwith "amortized sweep: keyed assert must succeed");
  Unix.sleepf 0.1;
  check "before the sweep the expired key is still held"
    (Factlog.idempotency_entries store = 1);
  for _ = 1 to Factlog.idempotency_sweep_every_n_commits do
    ignore (assert_amount store 1)
  done;
  check "the amortized sweep drops expired keys"
    (Factlog.idempotency_entries store = 0);
  Factlog.close store

(* --- substring scan: correctness against a String.sub reference, and the DoS timing --- *)

let reference_contains ~needle haystack =
  let nlen = String.length needle and hlen = String.length haystack in
  if nlen = 0 then true
  else if nlen > hlen then false
  else
    let rec loop i =
      if i + nlen > hlen then false
      else if String.sub haystack i nlen = needle then true
      else loop (i + 1)
    in
    loop 0

let abc_string max_len =
  QCheck.make ~print:(Printf.sprintf "%S")
    QCheck.Gen.(
      string_size ~gen:(oneof_list [ 'a'; 'b'; 'c' ]) (int_range 0 max_len))

let test_substring_reference =
  QCheck.Test.make ~count:2000
    ~name:"contains_substring agrees with the String.sub reference"
    (QCheck.pair (abc_string 40) (abc_string 8))
    (fun (haystack, needle) ->
      Factlog.contains_substring ~needle haystack
      = reference_contains ~needle haystack)

let test_substring_embedded =
  QCheck.Test.make ~count:500
    ~name:"contains_substring finds an embedded needle"
    (QCheck.triple (abc_string 20) (abc_string 20) (abc_string 20))
    (fun (pre, mid, post) ->
      Factlog.contains_substring ~needle:mid (pre ^ mid ^ post))

let () =
  (* The recorded exploit shape: 1MB source_text, 500KB quote that never
     matches. A String.sub-per-position scan burns ~9s copying; the
     in-place scan must be effectively instant. *)
  let haystack = String.make (1024 * 1024) 'a' in
  let needle = "b" ^ String.make ((500 * 1024) - 1) 'a' in
  let t0 = Unix.gettimeofday () in
  let found = Factlog.contains_substring ~needle haystack in
  let elapsed = Unix.gettimeofday () -. t0 in
  check "1MB/500KB scan finds nothing" (not found);
  check
    (Printf.sprintf "1MB/500KB scan completes under 100ms (took %.4fs)" elapsed)
    (elapsed < 0.1)

(* --- DoS caps: typed rejections at validation --- *)

let () =
  let store = fresh_store () in
  let input ~quote =
    Factlog.
      {
        entity = "e";
        attribute = "amount";
        value = Core.Str "1";
        declared_provenance_class = Core.Measured;
        asof = None;
        valid_until = None;
        quote;
      }
  in
  let big_source = String.make (Factlog.max_source_text_bytes + 1) 'x' in
  (match
     Factlog.assert_fact store ~caller_identity:"tester" ~idempotency_key:None
       ~source_text:(Some big_source) (input ~quote:(Some "1"))
   with
  | Error (`Source_text_too_long (v : Factlog.length_violation)) ->
      check "source_text cap reports limit and length"
        (v.limit_bytes = Factlog.max_source_text_bytes
        && v.length_bytes = Factlog.max_source_text_bytes + 1)
  | _ -> failwith "over-cap source_text must be `Source_text_too_long");
  let big_quote = String.make (Factlog.max_quote_bytes + 1) 'q' in
  (match
     Factlog.assert_fact store ~caller_identity:"tester" ~idempotency_key:None
       ~source_text:(Some "small")
       (input ~quote:(Some big_quote))
   with
  | Error (`Fact (Factlog.Quote_too_long (v : Factlog.length_violation))) ->
      check "quote cap reports limit and length"
        (v.limit_bytes = Factlog.max_quote_bytes
        && v.length_bytes = Factlog.max_quote_bytes + 1)
  | _ -> failwith "over-cap quote must be Quote_too_long");
  (* At-cap inputs are accepted (the cap is a bound, not off-by-one). *)
  let at_cap_source = String.make Factlog.max_source_text_bytes 'x' in
  match
    Factlog.assert_fact store ~caller_identity:"tester" ~idempotency_key:None
      ~source_text:(Some at_cap_source) (input ~quote:None)
  with
  | Ok _ -> ()
  | Error _ -> failwith "at-cap source_text must be accepted"

(* --- find_entities perf: index scan, not an O(n^2) fold ---
   A whole-fact-table fold with List.mem dedup measures 3.2s at
   20k entities (and ~60s at 80k). The entity-index pass is ~6ms at 20k;
   the bound here is generous for CI noise, not the target. *)

let () =
  let store = fresh_store () in
  let inputs =
    List.init 20_000 (fun i ->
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
  (match
     Factlog.assert_facts store ~caller_identity:"tester" ~idempotency_key:None
       ~source_text:None inputs
   with
  | Ok _ -> ()
  | Error _ -> failwith "perf seed: 20k batch must commit");
  let t0 = Unix.gettimeofday () in
  let entities, truncated =
    Factlog.find_entities store ~entity_prefix:(Some "entity_") ~attribute:None
      ~attribute_value:None ~max_results:1000
  in
  let elapsed = Unix.gettimeofday () -. t0 in
  check "perf: prefix scan returns the cap"
    (List.length entities = 1000 && truncated);
  check
    (Printf.sprintf
       "perf: find_entities over 20k entities under 250ms (took %.3fs)" elapsed)
    (elapsed < 0.25);
  let t0 = Unix.gettimeofday () in
  let entities, _ =
    Factlog.find_entities store ~entity_prefix:None ~attribute:(Some "amount")
      ~attribute_value:(Some (Core.Str "17")) ~max_results:1000
  in
  let elapsed = Unix.gettimeofday () -. t0 in
  check "perf: attribute_value scan finds the one match"
    (entities = [ "entity_000017" ]);
  check
    (Printf.sprintf "perf: attribute_value scan under 250ms (took %.3fs)"
       elapsed)
    (elapsed < 0.25)

(* --- find_entities decimal equality: match by meaning --- *)

let () =
  let store = fresh_store () in
  (match assert_value store ~attribute:"amount" (Core.Str "100.00") with
  | Ok _ -> ()
  | Error _ -> failwith "decimal-eq setup: asserting \"100.00\" must succeed");
  let find value =
    fst
      (Factlog.find_entities store ~entity_prefix:None
         ~attribute:(Some "amount") ~attribute_value:(Some value)
         ~max_results:10)
  in
  check "find_entities: Num 100 matches stored 100.00"
    (find (Core.Num (decimal "100")) = [ "e" ]);
  check
    "find_entities: Str \"100\" coerces against a Num attribute and matches \
     100.00"
    (find (Core.Str "100") = [ "e" ]);
  check "find_entities: a different number does not match"
    (find (Core.Str "100.01") = []);
  (* No magic on string attributes: representation IS identity there. *)
  (match assert_value store ~attribute:"note" (Core.Str "100") with
  | Ok _ -> ()
  | Error _ -> failwith "decimal-eq setup: asserting note must succeed");
  let find_note value =
    fst
      (Factlog.find_entities store ~entity_prefix:None ~attribute:(Some "note")
         ~attribute_value:(Some value) ~max_results:10)
  in
  check
    "find_entities: Str attribute stays structural (\"100.00\" does not match \
     \"100\")"
    (find_note (Core.Str "100.00") = [])

(* --- monotonic commit timestamps --- *)

let raw_tx_line ~(tx_id : int) ~(timestamp : float) ~(value : string) : string =
  Printf.sprintf
    {|{"tx_id":%d,"timestamp":%f,"caller_identity":"tester","facts":[{"entity":"e","attribute":"amount","value":{"kind":"num","v":"%s"},"provenance_class":"measured","asof":%f,"valid_until":null}]}|}
    tx_id timestamp value timestamp

let write_log (path : string) (lines : string list) : unit =
  let oc = open_out_bin path in
  List.iter (fun l -> output_string oc (l ^ "\n")) lines;
  close_out oc

let () =
  (* Clamp: a replayed log whose last commit is in the FUTURE (the shape
     a clock step-back leaves behind) must not let the next commit's
     timestamp run backwards past it. *)
  let log_path = fresh_log_path () in
  let future = Unix.gettimeofday () +. 10_000.0 in
  write_log log_path [ raw_tx_line ~tx_id:1 ~timestamp:future ~value:"1" ];
  let store = store_at log_path in
  (match
     Factlog.assert_fact store ~caller_identity:"tester" ~idempotency_key:None
       ~source_text:None
       (num_input ~entity:"e" "2")
   with
  | Ok ok ->
      check
        "clamp: a commit after a future-stamped replay is stamped strictly \
         later, never earlier"
        (ok.timestamp > future)
  | Error _ -> failwith "clamp: assert after future-stamped replay must succeed");
  Factlog.close store;
  (* And the clamped log replays cleanly (it satisfies its own replay
     monotonicity validation). *)
  let store2 = store_at log_path in
  check "clamp: the clamped log replays" (history_length store2 ~entity:"e" = 2);
  Factlog.close store2

let () =
  (* Replay validation: timestamps running backwards mid-log are fatal. *)
  let log_path = fresh_log_path () in
  write_log log_path
    [
      raw_tx_line ~tx_id:1 ~timestamp:2000.0 ~value:"1";
      raw_tx_line ~tx_id:2 ~timestamp:1000.0 ~value:"2";
    ];
  (match store_at log_path with
  | exception Failure msg ->
      check "non-monotonic replay is fatal with a clear message"
        (Factlog.contains_substring ~needle:"non-monotonic" msg)
  | store ->
      Factlog.close store;
      failwith "a non-monotonic log must fail the open");
  (* Duplicate tx_id: two committed transactions claiming the same id. *)
  let log_path = fresh_log_path () in
  write_log log_path
    [
      raw_tx_line ~tx_id:1 ~timestamp:1000.0 ~value:"1";
      raw_tx_line ~tx_id:1 ~timestamp:2000.0 ~value:"2";
    ];
  match store_at log_path with
  | exception Failure msg ->
      check "duplicate tx_id on replay is fatal and names the tx_id"
        (Factlog.contains_substring ~needle:"duplicate tx_id 1" msg)
  | store ->
      Factlog.close store;
      failwith "a duplicate tx_id must fail the open"

(* --- log file hardening: no symlinks, owner-only perms --- *)

let () =
  let real = Filename.temp_file "factlog_real" ".jsonl" in
  let link = Filename.temp_file "factlog_link" ".jsonl" in
  Sys.remove link;
  Unix.symlink real link;
  (match store_at link with
  | exception Failure msg ->
      check "symlinked log path is refused with a clear error"
        (Factlog.contains_substring ~needle:"symlink" msg)
  | store ->
      Factlog.close store;
      failwith "open_ through a symlink must fail");
  check "refused symlink open wrote nothing through the link"
    ((Unix.stat real).Unix.st_size = 0);
  Sys.remove link;
  Sys.remove real;
  let log_path = fresh_log_path () in
  let store = store_at log_path in
  check "a fresh log is created mode 600"
    ((Unix.stat log_path).Unix.st_perm = 0o600);
  Factlog.close store

(* --- unbounded growth: key length cap, default response caps --- *)

let () =
  let store = fresh_store () in
  let long_key = String.make (Factlog.max_idempotency_key_bytes + 1) 'k' in
  (match
     assert_with_key store ~caller:"tester" ~key:long_key
       (num_input ~entity:"e" "1")
   with
  | Error (`Idempotency_key_too_long (v : Factlog.length_violation)) ->
      check "over-cap idempotency_key reports limit and length"
        (v.limit_bytes = Factlog.max_idempotency_key_bytes
        && v.length_bytes = Factlog.max_idempotency_key_bytes + 1)
  | _ ->
      failwith "an over-cap idempotency_key must be `Idempotency_key_too_long");
  check "over-cap key committed nothing" (history_length store ~entity:"e" = 0);
  match
    assert_with_key store ~caller:"tester"
      ~key:(String.make Factlog.max_idempotency_key_bytes 'k')
      (num_input ~entity:"e" "1")
  with
  | Ok _ -> ()
  | Error _ -> failwith "an at-cap idempotency_key must be accepted"

let () =
  (* get_history: max_entries omitted means default_max_entries, not
     unbounded. default+1 commits on one (entity,attribute), as separate
     transactions, since one batch may not name the same key twice. *)
  let store = fresh_store () in
  List.iter
    (fun i ->
      match
        Factlog.assert_fact store ~caller_identity:"tester"
          ~idempotency_key:None ~source_text:None
          (num_input ~entity:"e" (string_of_int i))
      with
      | Ok _ -> ()
      | Error _ -> failwith "default-cap seed assert must commit")
    (List.init (Factlog.default_max_entries + 1) Fun.id);
  let entries, truncated =
    Factlog.get_history store ~entity:"e" ~attribute:(Some "amount")
      ~max_entries:None
  in
  check "get_history with max_entries omitted caps at default_max_entries"
    (List.length entries = Factlog.default_max_entries && truncated)

let () =
  (* get_current: max_attributes omitted means default_max_attributes. *)
  let n = Factlog.default_max_attributes + 1 in
  let log_path = fresh_log_path () in
  let store =
    Factlog.open_ ~log_path
      Factlog.
        {
          schema_version = "test";
          attributes =
            List.init n (fun i ->
                {
                  attribute = Printf.sprintf "attr_%04d" i;
                  value_kind = Num_kind;
                  allowed_values = None;
                  unit_ = None;
                  max_provenance_class = None;
                });
          caller_channels = [ ("tester", Core.Measured) ];
        }
  in
  let inputs =
    List.init n (fun i ->
        Factlog.
          {
            entity = "e";
            attribute = Printf.sprintf "attr_%04d" i;
            value = Core.Str "1";
            declared_provenance_class = Core.Measured;
            asof = None;
            valid_until = None;
            quote = None;
          })
  in
  (match
     Factlog.assert_facts store ~caller_identity:"tester" ~idempotency_key:None
       ~source_text:None inputs
   with
  | Ok _ -> ()
  | Error _ -> failwith "wide-entity seed batch must commit");
  let state =
    Factlog.get_current store ~entity:"e" ~attributes:None ~max_attributes:None
      ~now:(Unix.gettimeofday ())
  in
  check "get_current with max_attributes omitted caps at default_max_attributes"
    (List.length state.attributes = Factlog.default_max_attributes
    && state.truncated);
  Factlog.close store

(* --- facts_found is bounded by the queried transaction --- *)

let () =
  let store = fresh_store () in
  ignore (assert_amount store 1) (* tx1: entity "e" *);
  (match
     Factlog.assert_fact store ~caller_identity:"tester" ~idempotency_key:None
       ~source_text:None
       (num_input ~entity:"late" "2")
   with
  | Ok ok ->
      check "facts_found setup: late entity lands at tx2" (ok.transaction_id = 2)
  | Error _ -> failwith "facts_found setup: second assert must succeed");
  let now = Unix.gettimeofday () in
  (match
     Factlog.get_as_of store ~entity:"late" ~transaction_id:(Some 1)
       ~as_of_time:None ~now
   with
  | Ok s ->
      check
        "facts_found: an entity that did not exist at tx1 reports false (no \
         whole-store leak)"
        (not s.facts_found)
  | Error _ -> failwith "facts_found: get_as_of tx1 must succeed");
  (match
     Factlog.get_as_of store ~entity:"late" ~transaction_id:(Some 2)
       ~as_of_time:None ~now
   with
  | Ok s ->
      check "facts_found: true at the transaction that created it" s.facts_found
  | Error _ -> failwith "facts_found: get_as_of tx2 must succeed");
  (* A time before the first commit resolves to tx 0: nothing existed. *)
  match
    Factlog.get_as_of store ~entity:"e" ~transaction_id:None
      ~as_of_time:(Some 1.0) ~now
  with
  | Ok s ->
      check "facts_found: pre-first-fact as_of_time reports false"
        (not s.facts_found)
  | Error _ ->
      failwith
        "facts_found: pre-first-fact as_of_time must succeed (1.0 is in the \
         past)"

(* --- validity window sanity --- *)

let () =
  let store = fresh_store () in
  let input ~asof ~valid_until =
    Factlog.
      {
        entity = "e";
        attribute = "amount";
        value = Core.Str "1";
        declared_provenance_class = Core.Measured;
        asof;
        valid_until;
        quote = None;
      }
  in
  (match
     Factlog.assert_fact store ~caller_identity:"tester" ~idempotency_key:None
       ~source_text:None
       (input ~asof:(Some 2000.0) ~valid_until:(Some 1000.0))
   with
  | Error (`Fact (Factlog.Valid_until_not_after_asof { asof; valid_until })) ->
      check "inverted window echoes both ends"
        (asof = 2000.0 && valid_until = 1000.0)
  | _ -> failwith "valid_until <= asof must be Valid_until_not_after_asof");
  (match
     Factlog.assert_fact store ~caller_identity:"tester" ~idempotency_key:None
       ~source_text:None
       (input ~asof:(Some 2000.0) ~valid_until:(Some 2000.0))
   with
  | Error (`Fact (Factlog.Valid_until_not_after_asof _)) -> ()
  | _ -> failwith "an empty window (valid_until = asof) must be rejected too");
  (match
     Factlog.assert_fact store ~caller_identity:"tester" ~idempotency_key:None
       ~source_text:None
       (input ~asof:(Some 1000.0) ~valid_until:(Some 2000.0))
   with
  | Ok _ -> ()
  | Error _ -> failwith "a proper window must be accepted");
  (* Backdating stays legitimate: a future asof alone is not an error. *)
  match
    Factlog.assert_fact store ~caller_identity:"tester" ~idempotency_key:None
      ~source_text:None
      (input ~asof:(Some (Unix.gettimeofday () +. 3600.0)) ~valid_until:None)
  with
  | Ok _ -> ()
  | Error _ ->
      failwith
        "a future asof with no valid_until must be accepted (forward-dating is \
         legitimate)"

(* --- source span persistence: the reviewer can see the quote --- *)

let () =
  let log_path = fresh_log_path () in
  let store = store_at log_path in
  let source_text =
    "technician report: the measured amount was 42 at closing"
  in
  (match
     Factlog.assert_fact store ~caller_identity:"tester" ~idempotency_key:None
       ~source_text:(Some source_text)
       Factlog.
         {
           entity = "e";
           attribute = "amount";
           value = Core.Str "42";
           declared_provenance_class = Core.Llm_extracted;
           asof = None;
           valid_until = None;
           quote = Some "amount was 42";
         }
   with
  | Ok _ -> ()
  | Error _ ->
      failwith "span-persistence setup: llm_extracted assert must succeed");
  let check_provenance (store : Factlog.t) ~(label : string) =
    match
      Factlog.get_provenance store ~entity:"e" ~attribute:"amount"
        ~transaction_id:None
    with
    | Some (p : Factlog.provenance_view) ->
        check
          (label ^ ": quote is persisted and surfaced")
          (p.quote = Some "amount was 42");
        check
          (label ^ ": source_text is persisted and surfaced")
          (p.source_text = Some source_text)
    | None -> failwith (label ^ ": provenance must exist")
  in
  check_provenance store ~label:"in-process";
  Factlog.close store;
  let store2 = store_at log_path in
  check_provenance store2 ~label:"after replay";
  (* A fact asserted without a span keeps None, never an empty string. *)
  (match
     Factlog.assert_fact store2 ~caller_identity:"tester" ~idempotency_key:None
       ~source_text:None
       (num_input ~entity:"plain" "1")
   with
  | Ok _ -> ()
  | Error _ -> failwith "span-persistence: plain assert must succeed");
  (match
     Factlog.get_provenance store2 ~entity:"plain" ~attribute:"amount"
       ~transaction_id:None
   with
  | Some (p : Factlog.provenance_view) ->
      check "no span recorded means None"
        (p.quote = None && p.source_text = None)
  | None -> failwith "plain provenance must exist");
  Factlog.close store2

(* --- read-side grounding bridge: evidence_for ------------- *)

let bridge_input ?(value = Core.Num (decimal "6.0")) ?(asof = None)
    ?(valid_until = None) ?(quote = None) ?(declared = Core.Measured) ~entity
    ~attribute () =
  Factlog.
    {
      entity;
      attribute;
      value;
      declared_provenance_class = declared;
      asof;
      valid_until;
      quote;
    }

let () =
  (* Happy path: the bridged fact is the stored value, currency-checked
     at exactly [at] (Decide's contract is float-exact equality). *)
  let store = fresh_store () in
  (match
     Factlog.assert_fact store ~caller_identity:"tester" ~idempotency_key:None
       ~source_text:None
       (bridge_input ~entity:"job_1" ~attribute:"amount" ())
   with
  | Ok _ -> ()
  | Error _ -> failwith "bridge happy path: assert must succeed");
  (* Far-future probe time: a defaulted asof is the commit timestamp
     (wall-clock), and a forward-dated fact is a gap, so the
     probe must sit after it. Fixed instant keeps checked_at float-exact. *)
  let at = 4000000000.0 in
  (match Factlog.evidence_for store ~entity:"job_1" ~attribute:"amount" ~at with
  | Ok [ cited ] ->
      let term = Core.current_fact_term cited.Factlog.cf_fact in
      check "bridge: value matches the stored fact"
        (Core.string_of_value (Core.fact_value term) = "6.0");
      check "bridge: checked_at is exactly the requested at"
        (Core.current_fact_checked_at cited.Factlog.cf_fact = at);
      check "bridge: entity/attribute round-trip"
        (Core.fact_entity term = "job_1" && Core.fact_attribute term = "amount");
      check "bridge: asserted_by is the committing caller"
        ((Core.fact_provenance term).Core.asserted_by = "tester");
      check "bridge: transaction id cited" (cited.Factlog.cf_transaction_id = 1)
  | Ok _ -> failwith "bridge happy path: expected exactly one cited fact"
  | Error _ -> failwith "bridge happy path: expected Ok");

  (* Absent: a gap, never Ok []. *)
  (match
     Factlog.evidence_for store ~entity:"nobody" ~attribute:"amount" ~at
   with
  | Error Factlog.Gap_absent -> ()
  | _ -> failwith "bridge: absent entity must be Gap_absent");

  (* Stale boundary: at = valid_until is current; past it is Gap_stale
     carrying the stored valid_until. *)
  (match
     Factlog.assert_fact store ~caller_identity:"tester" ~idempotency_key:None
       ~source_text:None
       (bridge_input ~entity:"job_2" ~attribute:"amount" ~asof:(Some 1000.0)
          ~valid_until:(Some 2000.0) ())
   with
  | Ok _ -> ()
  | Error _ -> failwith "bridge stale setup: assert must succeed");
  (match
     Factlog.evidence_for store ~entity:"job_2" ~attribute:"amount" ~at:2000.0
   with
  | Ok [ _ ] -> ()
  | _ -> failwith "bridge: at = valid_until must still be current");
  (match
     Factlog.evidence_for store ~entity:"job_2" ~attribute:"amount" ~at:2000.5
   with
  | Error (Factlog.Gap_stale { valid_until }) ->
      check "bridge: Gap_stale carries stored valid_until" (valid_until = 2000.0)
  | _ -> failwith "bridge: past valid_until must be Gap_stale");

  (* Supersession across transactions is NOT a conflict: newest wins. *)
  (match
     Factlog.assert_fact store ~caller_identity:"tester2" ~idempotency_key:None
       ~source_text:None
       (bridge_input ~entity:"job_1" ~attribute:"amount"
          ~value:(Core.Num (decimal "3.5"))
          ())
   with
  | Ok _ -> ()
  | Error _ -> failwith "bridge supersession setup: assert must succeed");
  (match Factlog.evidence_for store ~entity:"job_1" ~attribute:"amount" ~at with
  | Ok [ cited ] ->
      let term = Core.current_fact_term cited.Factlog.cf_fact in
      check "bridge: supersession yields the newest value"
        (Core.string_of_value (Core.fact_value term) = "3.5");
      check "bridge: supersession cites the newest tx, asserted_by its caller"
        ((Core.fact_provenance term).Core.asserted_by = "tester2")
  | _ -> failwith "bridge: supersession must be Ok with the newest fact");

  (* Not-yet-effective: a forward-dated fact is a gap carrying its
     asof; the boundary is inclusive (asof = at is effective, consistent
     with valid_until = at being current). *)
  (match
     Factlog.assert_fact store ~caller_identity:"tester" ~idempotency_key:None
       ~source_text:None
       (bridge_input ~entity:"job_future" ~attribute:"amount"
          ~asof:(Some (at +. 100.0))
          ())
   with
  | Ok _ -> ()
  | Error _ ->
      failwith
        "bridge not-yet-effective setup: forward-dated assert must succeed");
  (match
     Factlog.evidence_for store ~entity:"job_future" ~attribute:"amount"
       ~at:(at +. 100.0)
   with
  | Ok [ _ ] -> ()
  | _ -> failwith "bridge: at = asof must be effective");
  (match
     Factlog.evidence_for store ~entity:"job_future" ~attribute:"amount"
       ~at:(at +. 99.5)
   with
  | Error (Factlog.Gap_not_yet_effective { asof }) ->
      check "bridge: Gap_not_yet_effective carries the stored asof"
        (asof = at +. 100.0)
  | _ -> failwith "bridge: at just before asof must be Gap_not_yet_effective");
  Factlog.close store

(* ?as_of_transaction pins the bridge to the store state as of that
   transaction. Supersession-aware: pinned mid-chain it returns the value
   current AT that tx, with that row's provenance, never the head's.
   [at] stays the independent currency axis. *)
let () =
  let store = fresh_store () in
  let assert_as caller value =
    match
      Factlog.assert_fact store ~caller_identity:caller ~idempotency_key:None
        ~source_text:None
        (bridge_input ~entity:"chain" ~attribute:"amount"
           ~value:(Core.Num (decimal value))
           ())
    with
    | Ok (ok : Factlog.assert_ok) -> ok.transaction_id
    | Error _ -> failwith "pin setup: assert must succeed"
  in
  let tx1 = assert_as "tester" "6.0" in
  let tx2 = assert_as "tester2" "3.5" in
  let at = 4000000000.0 in
  (match Factlog.evidence_for store ~entity:"chain" ~attribute:"amount" ~at with
  | Ok [ cited ] ->
      check "pin: unpinned (head) sees the newest value"
        (Core.string_of_value
           (Core.fact_value (Core.current_fact_term cited.Factlog.cf_fact))
        = "3.5");
      check "pin: unpinned cites the newest tx"
        (cited.Factlog.cf_transaction_id = tx2)
  | _ -> failwith "pin: unpinned must be Ok with the newest fact");
  (match
     Factlog.evidence_for ~as_of_transaction:tx1 store ~entity:"chain"
       ~attribute:"amount" ~at
   with
  | Ok [ cited ] ->
      let term = Core.current_fact_term cited.Factlog.cf_fact in
      check "pin: pinned mid-chain sees the value current AT that tx"
        (Core.string_of_value (Core.fact_value term) = "6.0");
      check "pin: pinned citation is the pinned tx"
        (cited.Factlog.cf_transaction_id = tx1);
      check "pin: pinned provenance is that row's committing caller"
        ((Core.fact_provenance term).Core.asserted_by = "tester")
  | _ -> failwith "pin: pinned mid-chain must be Ok with the then-current fact");
  (match
     Factlog.evidence_for ~as_of_transaction:(tx1 - 1) store ~entity:"chain"
       ~attribute:"amount" ~at
   with
  | Error Factlog.Gap_absent -> ()
  | _ -> failwith "pin: a tx before the fact existed must be Gap_absent");
  check "pin: latest_transaction_id is the head"
    (Factlog.latest_transaction_id store = tx2);
  Factlog.close store

(* One batch may not name the same (entity, attribute) twice: the
   whole batch is rejected at validation (nothing committed), with the
   error on the later entry naming the earlier index. Key-based: an
   identical duplicate is rejected exactly like a distinct one. *)
let () =
  let store = fresh_store () in
  let dup_batch v1 v2 =
    Factlog.assert_facts store ~caller_identity:"tester" ~idempotency_key:None
      ~source_text:None
      [
        bridge_input ~entity:"dup" ~attribute:"amount"
          ~value:(Core.Num (decimal v1))
          ();
        bridge_input ~entity:"dup" ~attribute:"amount"
          ~value:(Core.Num (decimal v2))
          ();
      ]
  in
  (match dup_batch "9.0" "3.5" with
  | Error (`Facts [ (1, Factlog.Duplicate_in_batch { other_index = 0 }) ]) -> ()
  | _ ->
      failwith
        "duplicate batch: distinct values must be Duplicate_in_batch on index \
         1 naming index 0");
  (match dup_batch "9.0" "9.00" with
  | Error (`Facts [ (1, Factlog.Duplicate_in_batch { other_index = 0 }) ]) -> ()
  | _ ->
      failwith
        "duplicate batch: identical values (even across decimal spellings) are \
         rejected the same way");
  check "duplicate batch: nothing was committed"
    (history_length store ~entity:"dup" = 0);
  (* Same entity, different attributes: not a duplicate. *)
  (match
     Factlog.assert_facts store ~caller_identity:"tester" ~idempotency_key:None
       ~source_text:None
       [
         bridge_input ~entity:"dup" ~attribute:"amount" ();
         bridge_input ~entity:"dup" ~attribute:"note" ~value:(Core.Str "fine")
           ();
       ]
   with
  | Ok _ -> ()
  | Error _ ->
      failwith
        "duplicate batch: distinct attributes for one entity must still commit");
  Factlog.close store

(* Raw committed-transaction lines, bypassing assert-time validation: how
   logs written before the duplicate-batch and empty-string rules put
   same-key duplicates and empty strings into a store (replay never
   re-validates), the ONLY way such rows can exist,
   so the bridge's Gap_conflicting / Gap_ungroundable arms stay covered. *)
let raw_facts_line ~(tx_id : int) ~(timestamp : float)
    (facts : (string * string * string * string) list) : string =
  let fact_json (entity, attribute, kind, v) =
    Printf.sprintf
      {|{"entity":%S,"attribute":%S,"value":{"kind":%S,"v":%S},"provenance_class":"measured","asof":%f,"valid_until":null}|}
      entity attribute kind v timestamp
  in
  Printf.sprintf
    {|{"tx_id":%d,"timestamp":%f,"caller_identity":"tester","facts":[%s]}|}
    tx_id timestamp
    (String.concat "," (List.map fact_json facts))

let store_from_raw (facts : (string * string * string * string) list) :
    Factlog.t =
  let log_path = fresh_log_path () in
  write_log log_path [ raw_facts_line ~tx_id:1 ~timestamp:1000.0 facts ];
  store_at log_path

let () =
  let at = 4000000000.0 in
  (* Conflict: the winning transaction committed two distinct values for
     one key, filtered by tx_id, not position. *)
  let store =
    store_from_raw
      [ ("dup", "amount", "num", "9.0"); ("dup", "amount", "num", "3.5") ]
  in
  (match Factlog.evidence_for store ~entity:"dup" ~attribute:"amount" ~at with
  | Error (Factlog.Gap_conflicting { values; _ }) ->
      check
        "bridge: replayed same-tx duplicate is Gap_conflicting with both values"
        (List.length values = 2)
  | _ ->
      failwith
        "bridge: replayed same-tx distinct values must be Gap_conflicting");
  Factlog.close store;
  (* ...but the SAME value twice (scale-insensitive) is not a conflict. *)
  let store =
    store_from_raw
      [ ("dup2", "amount", "num", "9.0"); ("dup2", "amount", "num", "9.00") ]
  in
  (match Factlog.evidence_for store ~entity:"dup2" ~attribute:"amount" ~at with
  | Ok [ _ ] -> ()
  | _ ->
      failwith "bridge: replayed identical duplicate values are not a conflict");
  Factlog.close store;
  (* Str "" in a replayed row (a log written before the empty-string
     rule) is what Core.ground rejects:
     the bridge surfaces stop-work material, never a verdict from thin air. *)
  let store = store_from_raw [ ("job_3", "note", "str", "") ] in
  (match Factlog.evidence_for store ~entity:"job_3" ~attribute:"note" ~at with
  | Error (Factlog.Gap_ungroundable _) -> ()
  | _ -> failwith "bridge: replayed empty Str must be Gap_ungroundable");
  Factlog.close store

(* An empty string is never a valid fact value, for every attribute
   kind: rejected at assert, before kind checks. *)
let () =
  let store = fresh_store () in
  let assert_empty ~attribute =
    Factlog.assert_fact store ~caller_identity:"tester" ~idempotency_key:None
      ~source_text:None
      (bridge_input ~entity:"e" ~attribute ~value:(Core.Str "") ())
  in
  (match assert_empty ~attribute:"note" with
  | Error (`Fact Factlog.Empty_string_value) -> ()
  | _ ->
      failwith
        "empty Str against a Str-kind attribute must be Empty_string_value");
  (match assert_empty ~attribute:"state" with
  | Error (`Fact Factlog.Empty_string_value) -> ()
  | _ ->
      failwith
        "empty Str against an Enum-kind attribute must be Empty_string_value, \
         not enum membership");
  (match assert_empty ~attribute:"amount" with
  | Error (`Fact Factlog.Empty_string_value) -> ()
  | _ ->
      failwith
        "empty Str against a Num-kind attribute must be Empty_string_value, \
         not a kind mismatch");
  check "empty-string rejections committed nothing"
    (history_length store ~entity:"e" = 0);
  Factlog.close store

(* --- numeric quote linkage: a number is supported only by a
   STANDALONE decimal-equal token of the quote, never a digit-infix
   substring hit, and decimal-equal spellings match in both directions.
   Non-numeric kinds keep their old behavior (Bool/Enum plain substring,
   Str exempt). *)

let () =
  let store = fresh_store () in
  let grounded ~attribute ~value ~quote =
    Factlog.assert_fact store ~caller_identity:"tester" ~idempotency_key:None
      ~source_text:(Some quote)
      Factlog.
        {
          entity = "e";
          attribute;
          value;
          declared_provenance_class = Core.Llm_extracted;
          asof = None;
          valid_until = None;
          quote = Some quote;
        }
  in
  let accepted name r =
    match r with
    | Ok _ -> ()
    | Error _ -> failwith ("quote linkage: " ^ name ^ " must be accepted")
  in
  let rejected name r =
    match r with
    | Error (`Fact (Factlog.Value_not_supported_by_quote _)) -> ()
    | _ ->
        failwith
          ("quote linkage: " ^ name ^ " must be Value_not_supported_by_quote")
  in
  (* The infix hole: "3.5" is a digit-infix of "13.57". *)
  rejected "value 3.5 vs quote \"13.57\""
    (grounded ~attribute:"amount" ~value:(Core.Str "3.5")
       ~quote:"reading 13.57 at pole");
  accepted "value 3.5 vs quote \"3.5 ft\""
    (grounded ~attribute:"amount" ~value:(Core.Str "3.5")
       ~quote:"clearance 3.5 ft");
  (* Decimal-equal spellings count, in BOTH directions: "3.5" must match
     a quote saying "3.50" and "3.50" a quote saying "3.5". *)
  accepted "value 3.5 vs quote \"3.50 ft\""
    (grounded ~attribute:"amount" ~value:(Core.Str "3.5")
       ~quote:"clearance 3.50 ft");
  accepted "value 3.50 vs quote \"3.5 ft\""
    (grounded ~attribute:"amount" ~value:(Core.Str "3.50")
       ~quote:"clearance 3.5 ft");
  (* Letter-glued digits are an identifier, not a number. *)
  rejected "value 3.5 vs quote \"a3.5b\""
    (grounded ~attribute:"amount" ~value:(Core.Str "3.5")
       ~quote:"serial a3.5b observed");
  (* Longer-number flanks stay rejected on either side. *)
  rejected "value 3.5 vs quote \"3.57\""
    (grounded ~attribute:"amount" ~value:(Core.Str "3.5") ~quote:"reading 3.57");
  rejected "value 3.5 vs quote \"13.5\""
    (grounded ~attribute:"amount" ~value:(Core.Str "3.5") ~quote:"reading 13.5");
  (* Sentence punctuation is a clean boundary. *)
  accepted "value 3.5 vs quote ending \"is 3.5.\""
    (grounded ~attribute:"amount" ~value:(Core.Str "3.5")
       ~quote:"the clearance is 3.5.");
  (* Integers work through the same token mechanism. *)
  accepted "value 42 vs quote \"was 42 at\""
    (grounded ~attribute:"amount" ~value:(Core.Str "42")
       ~quote:"the amount was 42 at closing");
  rejected "value 42 vs quote \"142\""
    (grounded ~attribute:"amount" ~value:(Core.Str "42")
       ~quote:"the amount was 142");
  (* Non-numeric kinds keep plain substring: an infix hit still passes... *)
  accepted "enum \"on\" vs quote \"monitor\""
    (grounded ~attribute:"state" ~value:(Core.Str "on")
       ~quote:"the monitor reports");
  accepted "bool true vs quote \"untrue\""
    (grounded ~attribute:"flag" ~value:(Core.Bool true) ~quote:"an untrue rumor");
  (* ...and a Str-kinded value needs no quote mention at all. *)
  accepted "str value, unrelated quote"
    (grounded ~attribute:"note" ~value:(Core.Str "west wall")
       ~quote:"inspection complete");
  Factlog.close store

(* Batch atomicity as a property: ONE invalid
   fact anywhere in a batch commits nothing; the durable log is
   byte-identical and next_tx_id is untouched (the next successful
   commit takes exactly the id the batch would have taken). *)
let test_batch_atomicity =
  QCheck.Test.make ~count:60
    ~name:
      "a batch with any invalid fact leaves next_tx_id and the log \
       byte-identical"
    QCheck.(triple (int_range 1 6) (int_bound 100) (int_bound 2))
    (fun (n, pos_seed, bad_kind) ->
      let log_path = fresh_log_path () in
      let store = store_at log_path in
      let tx1 = assert_amount store 1 in
      let goods =
        List.init n (fun i ->
            num_input ~entity:(Printf.sprintf "g%d" i) (string_of_int i))
      in
      let bad =
        match bad_kind with
        | 0 ->
            Factlog.
              {
                (num_input ~entity:"bad" "1") with
                attribute = "no_such_attribute";
              }
        | 1 ->
            Factlog.
              {
                (num_input ~entity:"bad" "1") with
                value = Core.Str "not-a-number";
              }
        | _ ->
            Factlog.
              {
                (num_input ~entity:"bad" "1") with
                asof = Some 2000.0;
                valid_until = Some 1000.0;
              }
      in
      let pos = pos_seed mod (n + 1) in
      let inputs =
        List.filteri (fun i _ -> i < pos) goods
        @ (bad :: List.filteri (fun i _ -> i >= pos) goods)
      in
      let size_before = (Unix.stat log_path).Unix.st_size in
      let rejected_at_pos =
        match
          Factlog.assert_facts store ~caller_identity:"tester"
            ~idempotency_key:None ~source_text:None inputs
        with
        | Error (`Facts errs) ->
            List.exists
              (fun ((i, _) : int * Factlog.assert_error) -> i = pos)
              errs
        | Ok _ | Error _ -> false
      in
      let log_unchanged = (Unix.stat log_path).Unix.st_size = size_before in
      let nothing_visible =
        List.for_all
          (fun (i : Factlog.assert_input) ->
            history_length store ~entity:i.entity = 0)
          goods
      in
      let tx_next = assert_amount store 2 in
      Factlog.close store;
      rejected_at_pos && log_unchanged && nothing_visible && tx_next = tx1 + 1)

(* The provenance property: the bridged fact's class is
   ALWAYS pc_min(declared, channel ceiling, attribute ceiling), never an
   upgrade, in particular never the declared class when any ceiling is
   lower; and asserted_by is the committing caller, never a read-time
   string. Each case builds a store with generated ceilings; the quote/
   source_text satisfy the llm_extracted evidence gate so every generated
   combination commits. Persistence leg: reopening from the log yields the
   identical bridged provenance. *)
let test_bridge_provenance =
  let classes =
    [| Core.Measured; Core.Attested; Core.Derived; Core.Llm_extracted |]
  in
  let rank = function
    | Core.Llm_extracted -> 0
    | Core.Derived -> 1
    | Core.Attested -> 2
    | Core.Measured -> 3
  in
  let pc_min a b = if rank a <= rank b then a else b in
  QCheck.Test.make ~count:60
    ~name:
      "evidence_for never upgrades provenance: bridged class = min(declared, \
       channel, attribute)"
    QCheck.(triple (int_bound 3) (int_bound 3) (int_bound 3))
    (fun (di, ci, ai) ->
      let declared = classes.(di)
      and channel = classes.(ci)
      and attr_cap = classes.(ai) in
      let expected = pc_min declared (pc_min channel attr_cap) in
      let log_path = fresh_log_path () in
      let store =
        Factlog.open_ ~log_path
          Factlog.
            {
              schema_version = "test";
              attributes =
                [
                  {
                    attribute = "obs";
                    value_kind = Str_kind;
                    allowed_values = None;
                    unit_ = None;
                    max_provenance_class = Some attr_cap;
                  };
                ];
              caller_channels = [ ("field-channel", channel) ];
            }
      in
      (match
         Factlog.assert_fact store ~caller_identity:"field-channel"
           ~idempotency_key:None ~source_text:(Some "observed: val 42 on site")
           Factlog.
             {
               entity = "e";
               attribute = "obs";
               value = Core.Str "42";
               declared_provenance_class = declared;
               asof = None;
               valid_until = None;
               quote = Some "val 42";
             }
       with
      | Ok _ -> ()
      | Error _ ->
          failwith
            "provenance property: assert must succeed for every ceiling \
             combination");
      let bridged_class (st : Factlog.t) =
        (* Probe after the commit-time asof: a forward-dated fact is a
           gap, not evidence. *)
        match
          Factlog.evidence_for st ~entity:"e" ~attribute:"obs" ~at:4000000000.0
        with
        | Ok [ cited ] ->
            let p =
              Core.fact_provenance
                (Core.current_fact_term cited.Factlog.cf_fact)
            in
            (p.Core.provenance_class, p.Core.asserted_by)
        | _ -> failwith "provenance property: expected Ok [cited]"
      in
      let cls, by = bridged_class store in
      Factlog.close store;
      let reopened = store_at log_path in
      (* store_at's schema lacks obs/field-channel, but rows replay from the
         log; the bridge must present the PERSISTED class, independent of
         the live schema's ceilings, so reopen with the original config. *)
      Factlog.close reopened;
      let store2 =
        Factlog.open_ ~log_path
          Factlog.
            {
              schema_version = "test";
              attributes =
                [
                  {
                    attribute = "obs";
                    value_kind = Str_kind;
                    allowed_values = None;
                    unit_ = None;
                    max_provenance_class = Some attr_cap;
                  };
                ];
              caller_channels = [ ("field-channel", channel) ];
            }
      in
      let cls2, by2 = bridged_class store2 in
      Factlog.close store2;
      cls = expected && by = "field-channel" && cls2 = expected
      && by2 = "field-channel")

let () =
  exit
    (QCheck_runner.run_tests ~verbose:true
       [
         test_time_travel;
         test_never_mutate;
         test_substring_reference;
         test_substring_embedded;
         test_batch_atomicity;
         test_bridge_provenance;
       ])
