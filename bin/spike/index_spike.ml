(* Spike: streaming embedded index behind the factlog.

   Validates the design where the JSONL log stays canonical truth and a
   SQLite file is a disposable materialized index streamed from the log
   with a persisted high-water mark (last indexed tx_id + byte offset).

   Standalone: generates its own factlog-shaped synthetic log (mirrors
   lib/factlog/factlog.ml's transaction_line_to_json field-for-field)
   and reimplements the hashtable replay baseline rather than linking
   lib/factlog internals. Numbers feed docs/adr/0025.

   Usage: dune exec bin/spike/index_spike.exe [data_dir] *)

(* --- knobs --- *)

let num_transactions = 200_000
let num_entities = 50_000
let tail_lines = 1_000
let insert_batch_lines = 5_000
let point_query_count = 10_000
let prefix_scan_count = 200
let data_dir = if Array.length Sys.argv > 1 then Sys.argv.(1) else "_spike_data"
let log_path = Filename.concat data_dir "factlog.jsonl"
let index_path = Filename.concat data_dir "index.db"
let stale_index_path = Filename.concat data_dir "index_stale.db"

(* --- tiny helpers --- *)

let time_it (f : unit -> 'a) : 'a * float =
  let t0 = Unix.gettimeofday () in
  let r = f () in
  (r, Unix.gettimeofday () -. t0)

let live_heap_bytes () : int =
  Gc.compact ();
  (Gc.stat ()).live_words * (Sys.word_size / 8)

let file_size path = (Unix.stat path).Unix.st_size
let mb bytes = float_of_int bytes /. 1_048_576.

(* --- synthetic log, mirroring transaction_line_to_json --- *)

let attributes =
  (* name, kind. Telecom-flavored to match the beachhead vertical. *)
  [|
    ("power_draw_watts", `Num);
    ("antenna_tilt_deg", `Num);
    ("tower_height_m", `Num);
    ("noise_floor_dbm", `Num);
    ("backhaul_mbps", `Num);
    ("firmware_version", `Str);
    ("vendor", `Str);
    ("region", `Str);
    ("grounding_status", `Str);
    ("alarm_active", `Bool);
    ("backup_power_present", `Bool);
    ("compliant", `Bool);
  |]

let callers = [| "field-app"; "nms-import"; "llm-extractor"; "ops-console" |]

let provenance_classes =
  [| "measured"; "attested"; "derived"; "llm_extracted" |]

let str_values =
  [|
    "v2.1.4";
    "v2.2.0";
    "v3.0.1";
    "acme";
    "northwind";
    "west";
    "east";
    "pass";
    "fail";
  |]

let entity_name i = Printf.sprintf "site-%05d" i

let random_value kind =
  match kind with
  | `Num -> ("num", Printf.sprintf "%d.%02d" (Random.int 1000) (Random.int 100))
  | `Str -> ("str", str_values.(Random.int (Array.length str_values)))
  | `Bool -> ("bool", if Random.bool () then "true" else "false")

let fact_json ~entity ~asof : Yojson.Safe.t =
  let attr, kind = attributes.(Random.int (Array.length attributes)) in
  let vkind, v = random_value kind in
  `Assoc
    ([
       ("entity", `String entity);
       ("attribute", `String attr);
       ("value", `Assoc [ ("kind", `String vkind); ("v", `String v) ]);
       ("provenance_class", `String provenance_classes.(Random.int 4));
       ("asof", `Float asof);
       ( "valid_until",
         if Random.int 10 = 0 then `Float (asof +. 86_400.) else `Null );
     ]
    @
    if Random.int 5 = 0 then
      [ ("quote", `String "reading taken at panel B, per work order") ]
    else [])

let transaction_json ~tx_id ~timestamp : Yojson.Safe.t =
  let entity = entity_name (Random.int num_entities) in
  let n_facts = 1 + Random.int 3 in
  let facts = List.init n_facts (fun _ -> fact_json ~entity ~asof:timestamp) in
  `Assoc
    ([
       ("tx_id", `Int tx_id);
       ("timestamp", `Float timestamp);
       ("caller_identity", `String callers.(Random.int (Array.length callers)));
       ("facts", `List facts);
     ]
    @ (if Random.int 3 = 0 then
         [
           ( "source_text",
             `String "tech report: measured values at site during visit" );
         ]
       else [])
    @
    if Random.int 10 = 0 then
      [
        ("idempotency_key", `String (Printf.sprintf "idem-%d" tx_id));
        ( "payload_digest",
          `String (Printf.sprintf "%08x%08x" tx_id (tx_id * 2654435761)) );
      ]
    else [])

let generate_log () =
  Random.init 42;
  let oc = open_out log_path in
  let ts = ref 1_700_000_000.0 in
  for tx_id = 1 to num_transactions do
    ts := !ts +. (0.001 +. Random.float 1.0);
    output_string oc
      (Yojson.Safe.to_string (transaction_json ~tx_id ~timestamp:!ts));
    output_char oc '\n'
  done;
  close_out oc

(* --- JSON field access (log lines are machine-written; failure = bug in the spike) --- *)

let assoc_exn name fields =
  match List.assoc_opt name fields with
  | Some v -> v
  | None -> failwith ("missing field " ^ name)

let as_string = function `String s -> s | _ -> failwith "expected string"
let as_int = function `Int i -> i | _ -> failwith "expected int"

let as_float = function
  | `Float f -> f
  | `Int i -> float_of_int i
  | _ -> failwith "expected float"

let as_list = function `List l -> l | _ -> failwith "expected list"
let as_assoc = function `Assoc a -> a | _ -> failwith "expected assoc"

type fact_row = {
  kind : string;
  v : string;
  provenance_class : string;
  asof : float;
  valid_until : float option;
  quote : string option;
}

type parsed_line = {
  tx_id : int;
  timestamp : float;
  caller_identity : string;
  facts : (string * string * fact_row) list;
}

let parse_line (line : string) : parsed_line =
  let fields = as_assoc (Yojson.Safe.from_string line) in
  let facts =
    List.map
      (fun fj ->
        let f = as_assoc fj in
        let value = as_assoc (assoc_exn "value" f) in
        ( as_string (assoc_exn "entity" f),
          as_string (assoc_exn "attribute" f),
          {
            kind = as_string (assoc_exn "kind" value);
            v = as_string (assoc_exn "v" value);
            provenance_class = as_string (assoc_exn "provenance_class" f);
            asof = as_float (assoc_exn "asof" f);
            valid_until =
              (match assoc_exn "valid_until" f with
              | `Float t -> Some t
              | _ -> None);
            quote =
              (match List.assoc_opt "quote" f with
              | Some (`String q) -> Some q
              | _ -> None);
          } ))
      (as_list (assoc_exn "facts" fields))
  in
  {
    tx_id = as_int (assoc_exn "tx_id" fields);
    timestamp = as_float (assoc_exn "timestamp" fields);
    caller_identity = as_string (assoc_exn "caller_identity" fields);
    facts;
  }

(* --- baseline: today's open_ cost, approximated ---

   Mirrors factlog.ml's replay_log + apply_transaction shape: facts keyed
   by (entity, attribute) with newest-first (tx_id, row) lists, an
   entity index of attribute sets, and a transactions table. Skips
   factlog's corruption checks, so this slightly UNDERSTATES today's
   cost. *)

type baseline_store = {
  facts : (string * string, (int * fact_row) list) Hashtbl.t;
  entity_index : (string, (string, unit) Hashtbl.t) Hashtbl.t;
  transactions : (int, float * string) Hashtbl.t;
}

let baseline_replay () : baseline_store =
  let store =
    {
      facts = Hashtbl.create 65536;
      entity_index = Hashtbl.create 65536;
      transactions = Hashtbl.create 65536;
    }
  in
  let ic = open_in log_path in
  (try
     while true do
       let p = parse_line (input_line ic) in
       Hashtbl.replace store.transactions p.tx_id
         (p.timestamp, p.caller_identity);
       List.iter
         (fun (entity, attribute, row) ->
           let key = (entity, attribute) in
           let existing =
             Option.value (Hashtbl.find_opt store.facts key) ~default:[]
           in
           Hashtbl.replace store.facts key ((p.tx_id, row) :: existing);
           let attrs =
             match Hashtbl.find_opt store.entity_index entity with
             | Some attrs -> attrs
             | None ->
                 let attrs = Hashtbl.create 4 in
                 Hashtbl.replace store.entity_index entity attrs;
                 attrs
           in
           Hashtbl.replace attrs attribute ())
         p.facts
     done
   with End_of_file -> ());
  close_in ic;
  store

let baseline_point_query (store : baseline_store) ~entity ~attribute :
    string option =
  match Hashtbl.find_opt store.facts (entity, attribute) with
  | Some ((_, row) :: _) -> Some row.v
  | _ -> None

(* Mirrors find_entities: full fold over the entity index, then sort. *)
let baseline_prefix_scan (store : baseline_store) ~prefix : string list =
  let plen = String.length prefix in
  let matches e = String.length e >= plen && String.sub e 0 plen = prefix in
  Hashtbl.fold
    (fun e _ acc -> if matches e then e :: acc else acc)
    store.entity_index []
  |> List.sort compare

(* --- SQLite index --- *)

let rc_check (rc : Sqlite3.Rc.t) =
  match rc with
  | Sqlite3.Rc.OK | Sqlite3.Rc.DONE -> ()
  | rc -> failwith ("sqlite: " ^ Sqlite3.Rc.to_string rc)

let exec db sql = rc_check (Sqlite3.exec db sql)

let schema_sql =
  {|
  PRAGMA journal_mode=WAL;
  PRAGMA synchronous=NORMAL;
  CREATE TABLE IF NOT EXISTS tx(
    tx_id INTEGER PRIMARY KEY,
    timestamp REAL NOT NULL,
    caller_identity TEXT NOT NULL);
  CREATE TABLE IF NOT EXISTS facts(
    entity TEXT NOT NULL,
    attribute TEXT NOT NULL,
    tx_id INTEGER NOT NULL,
    kind TEXT NOT NULL,
    value TEXT NOT NULL,
    provenance_class TEXT NOT NULL,
    asof REAL NOT NULL,
    valid_until REAL,
    quote TEXT);
  CREATE INDEX IF NOT EXISTS facts_entity_attr_tx ON facts(entity, attribute, tx_id DESC);
  CREATE TABLE IF NOT EXISTS entities(entity TEXT PRIMARY KEY) WITHOUT ROWID;
  CREATE TABLE IF NOT EXISTS watermark(
    id INTEGER PRIMARY KEY CHECK (id = 1),
    last_tx_id INTEGER NOT NULL,
    byte_offset INTEGER NOT NULL);
  |}

type index_handle = {
  db : Sqlite3.db;
  insert_tx : Sqlite3.stmt;
  insert_fact : Sqlite3.stmt;
  insert_entity : Sqlite3.stmt;
  set_watermark : Sqlite3.stmt;
}

let open_index path : index_handle =
  let db = Sqlite3.db_open path in
  exec db schema_sql;
  {
    db;
    insert_tx =
      Sqlite3.prepare db
        "INSERT OR IGNORE INTO tx(tx_id, timestamp, caller_identity) VALUES \
         (?,?,?)";
    insert_fact =
      Sqlite3.prepare db
        "INSERT INTO facts(entity, attribute, tx_id, kind, value, \
         provenance_class, asof, valid_until, quote) VALUES \
         (?,?,?,?,?,?,?,?,?)";
    insert_entity =
      Sqlite3.prepare db "INSERT OR IGNORE INTO entities(entity) VALUES (?)";
    set_watermark =
      Sqlite3.prepare db
        "INSERT INTO watermark(id, last_tx_id, byte_offset) VALUES (1,?,?) ON \
         CONFLICT(id) DO UPDATE SET last_tx_id=excluded.last_tx_id, \
         byte_offset=excluded.byte_offset";
  }

let run_stmt (stmt : Sqlite3.stmt) (binds : Sqlite3.Data.t list) =
  rc_check (Sqlite3.reset stmt);
  List.iteri (fun i d -> rc_check (Sqlite3.bind stmt (i + 1) d)) binds;
  rc_check (Sqlite3.step stmt)

let read_watermark (db : Sqlite3.db) : (int * int) option =
  let stmt =
    Sqlite3.prepare db
      "SELECT last_tx_id, byte_offset FROM watermark WHERE id=1"
  in
  let result =
    match Sqlite3.step stmt with
    | Sqlite3.Rc.ROW ->
        let geti i =
          match Sqlite3.column stmt i with
          | Sqlite3.Data.INT n -> Int64.to_int n
          | _ -> failwith "watermark: expected INT"
        in
        Some (geti 0, geti 1)
    | Sqlite3.Rc.DONE -> None
    | rc -> failwith ("sqlite: " ^ Sqlite3.Rc.to_string rc)
  in
  rc_check (Sqlite3.finalize stmt);
  result

let index_line (h : index_handle) (p : parsed_line) =
  let open Sqlite3.Data in
  run_stmt h.insert_tx
    [ INT (Int64.of_int p.tx_id); FLOAT p.timestamp; TEXT p.caller_identity ];
  List.iter
    (fun (entity, attribute, (row : fact_row)) ->
      run_stmt h.insert_fact
        [
          TEXT entity;
          TEXT attribute;
          INT (Int64.of_int p.tx_id);
          TEXT row.kind;
          TEXT row.v;
          TEXT row.provenance_class;
          FLOAT row.asof;
          (match row.valid_until with Some t -> FLOAT t | None -> NULL);
          (match row.quote with Some q -> TEXT q | None -> NULL);
        ];
      run_stmt h.insert_entity [ TEXT entity ])
    p.facts

(* Stream the log into the index from the persisted high-water mark.
   One sqlite transaction per [insert_batch_lines] lines; the watermark
   row is updated inside each batch, so a crash leaves a consistent
   index that simply resumes from its mark. [stop_after_tx] exists only
   to manufacture the stale-index scenario for the tail measurement. *)
let stream_from_watermark ?(stop_after_tx = max_int) (h : index_handle) : int =
  let start_offset =
    match read_watermark h.db with Some (_, off) -> off | None -> 0
  in
  let ic = open_in log_path in
  seek_in ic start_offset;
  let lines_applied = ref 0 in
  let in_batch = ref false in
  let last_tx = ref 0 in
  (try
     let continue = ref true in
     while !continue do
       let line = input_line ic in
       let offset_after = pos_in ic in
       let p = parse_line line in
       if p.tx_id > stop_after_tx then continue := false
       else begin
         if not !in_batch then begin
           exec h.db "BEGIN";
           in_batch := true
         end;
         index_line h p;
         last_tx := p.tx_id;
         incr lines_applied;
         if !lines_applied mod insert_batch_lines = 0 then begin
           run_stmt h.set_watermark
             Sqlite3.Data.
               [ INT (Int64.of_int p.tx_id); INT (Int64.of_int offset_after) ];
           exec h.db "COMMIT";
           in_batch := false
         end
         else
           run_stmt h.set_watermark
             Sqlite3.Data.
               [ INT (Int64.of_int p.tx_id); INT (Int64.of_int offset_after) ]
       end
     done
   with End_of_file -> ());
  if !in_batch then exec h.db "COMMIT";
  close_in ic;
  !lines_applied

let close_index (h : index_handle) =
  List.iter
    (fun s -> rc_check (Sqlite3.finalize s))
    [ h.insert_tx; h.insert_fact; h.insert_entity; h.set_watermark ];
  exec h.db "PRAGMA wal_checkpoint(TRUNCATE)";
  if not (Sqlite3.db_close h.db) then failwith "sqlite: close failed"

let index_point_query (db : Sqlite3.db) (stmt : Sqlite3.stmt) ~entity ~attribute
    : string option =
  rc_check (Sqlite3.reset stmt);
  rc_check (Sqlite3.bind stmt 1 (Sqlite3.Data.TEXT entity));
  rc_check (Sqlite3.bind stmt 2 (Sqlite3.Data.TEXT attribute));
  ignore db;
  match Sqlite3.step stmt with
  | Sqlite3.Rc.ROW -> (
      match Sqlite3.column stmt 0 with
      | Sqlite3.Data.TEXT v -> Some v
      | _ -> None)
  | Sqlite3.Rc.DONE -> None
  | rc -> failwith ("sqlite: " ^ Sqlite3.Rc.to_string rc)

let index_prefix_scan (stmt : Sqlite3.stmt) ~prefix : string list =
  rc_check (Sqlite3.reset stmt);
  rc_check (Sqlite3.bind stmt 1 (Sqlite3.Data.TEXT prefix));
  rc_check (Sqlite3.bind stmt 2 (Sqlite3.Data.TEXT (prefix ^ "\xff")));
  let acc = ref [] in
  let continue = ref true in
  while !continue do
    match Sqlite3.step stmt with
    | Sqlite3.Rc.ROW -> (
        match Sqlite3.column stmt 0 with
        | Sqlite3.Data.TEXT e -> acc := e :: !acc
        | _ -> ())
    | Sqlite3.Rc.DONE -> continue := false
    | rc -> failwith ("sqlite: " ^ Sqlite3.Rc.to_string rc)
  done;
  List.rev !acc

(* --- scenario runner --- *)

let () =
  (try Unix.mkdir data_dir 0o755
   with Unix.Unix_error (Unix.EEXIST, _, _) -> ());
  List.iter
    (fun p ->
      List.iter
        (fun ext -> try Sys.remove (p ^ ext) with Sys_error _ -> ())
        [ ""; "-wal"; "-shm" ])
    [ index_path; stale_index_path ];

  Printf.printf
    "spike config: %d transactions, %d entities, batch=%d lines/tx\n%!"
    num_transactions num_entities insert_batch_lines;

  let (), gen_s = time_it generate_log in
  let log_bytes = file_size log_path in
  Printf.printf "generated log: %.1f MB in %.2fs\n%!" (mb log_bytes) gen_s;

  (* (a) cold open via full JSONL replay into hashtables *)
  let heap_before = live_heap_bytes () in
  let store, replay_s = time_it baseline_replay in
  let heap_after = live_heap_bytes () in
  let store_heap_mb = mb (heap_after - heap_before) in
  Printf.printf
    "(a) cold open, full replay into hashtables: %.2fs, store heap %.1f MB\n%!"
    replay_s store_heap_mb;

  (* (f) index build from scratch, i.e. streaming from an empty mark *)
  let build_h = open_index index_path in
  let lines_built, build_s =
    time_it (fun () -> stream_from_watermark build_h)
  in
  close_index build_h;
  assert (lines_built = num_transactions);
  let index_bytes = file_size index_path in
  Printf.printf
    "(f) index build from scratch: %.2fs\n\
     (g) index file %.1f MB vs log %.1f MB (%.2fx)\n\
     %!"
    build_s (mb index_bytes) (mb log_bytes)
    (float_of_int index_bytes /. float_of_int log_bytes);

  (* stale index for the tail scenario: watermark stopped tail_lines early *)
  let stale_h = open_index stale_index_path in
  let stale_lines =
    stream_from_watermark ~stop_after_tx:(num_transactions - tail_lines) stale_h
  in
  close_index stale_h;
  assert (stale_lines = num_transactions - tail_lines);

  (* (b) open via index + empty tail *)
  let open_empty_s =
    let (), s =
      time_it (fun () ->
          let h = open_index index_path in
          let applied = stream_from_watermark h in
          assert (applied = 0);
          if not (Sqlite3.db_close h.db) then failwith "close failed")
    in
    s
  in
  Printf.printf "(b) open via index, empty tail: %.4fs\n%!" open_empty_s;

  (* (c) open via index + tail_lines tail *)
  let open_tail_s =
    let (), s =
      time_it (fun () ->
          let h = open_index stale_index_path in
          let applied = stream_from_watermark h in
          assert (applied = tail_lines);
          if not (Sqlite3.db_close h.db) then failwith "close failed")
    in
    s
  in
  Printf.printf "(c) open via index, %d-line tail: %.4fs\n%!" tail_lines
    open_tail_s;

  (* (d) point query: (entity, attribute) -> current value *)
  Random.init 7;
  let queries =
    Array.init point_query_count (fun _ ->
        ( entity_name (Random.int num_entities),
          fst attributes.(Random.int (Array.length attributes)) ))
  in
  let db = Sqlite3.db_open index_path in
  let point_stmt =
    Sqlite3.prepare db
      "SELECT value FROM facts WHERE entity=? AND attribute=? ORDER BY tx_id \
       DESC LIMIT 1"
  in
  let idx_hits, idx_point_s =
    time_it (fun () ->
        Array.fold_left
          (fun n (e, a) ->
            if index_point_query db point_stmt ~entity:e ~attribute:a <> None
            then n + 1
            else n)
          0 queries)
  in
  let base_hits, base_point_s =
    time_it (fun () ->
        Array.fold_left
          (fun n (e, a) ->
            if baseline_point_query store ~entity:e ~attribute:a <> None then
              n + 1
            else n)
          0 queries)
  in
  assert (idx_hits = base_hits);
  Printf.printf
    "(d) point query x%d (%d hits): index %.1f us/q, hashtable %.2f us/q\n%!"
    point_query_count idx_hits
    (idx_point_s /. float_of_int point_query_count *. 1e6)
    (base_point_s /. float_of_int point_query_count *. 1e6);

  (* (e) find_entities prefix scan *)
  Random.init 13;
  let prefixes =
    Array.init prefix_scan_count (fun _ ->
        Printf.sprintf "site-%03d" (Random.int (num_entities / 100)))
  in
  let prefix_stmt =
    Sqlite3.prepare db
      "SELECT entity FROM entities WHERE entity >= ? AND entity < ? ORDER BY \
       entity"
  in
  let idx_found, idx_prefix_s =
    time_it (fun () ->
        Array.fold_left
          (fun n p -> n + List.length (index_prefix_scan prefix_stmt ~prefix:p))
          0 prefixes)
  in
  let base_found, base_prefix_s =
    time_it (fun () ->
        Array.fold_left
          (fun n p -> n + List.length (baseline_prefix_scan store ~prefix:p))
          0 prefixes)
  in
  assert (idx_found = base_found);
  Printf.printf
    "(e) prefix scan x%d (%d entities found): index %.1f us/scan, hashtable \
     fold %.1f us/scan\n\
     %!"
    prefix_scan_count idx_found
    (idx_prefix_s /. float_of_int prefix_scan_count *. 1e6)
    (base_prefix_s /. float_of_int prefix_scan_count *. 1e6);

  rc_check (Sqlite3.finalize point_stmt);
  rc_check (Sqlite3.finalize prefix_stmt);
  if not (Sqlite3.db_close db) then failwith "close failed";

  Printf.printf "\n| measurement | value |\n|---|---|\n";
  Printf.printf "| (a) cold open, full JSONL replay (hashtables) | %.2f s |\n"
    replay_s;
  Printf.printf "| (a') replayed store heap | %.1f MB |\n" store_heap_mb;
  Printf.printf "| (b) open via index, empty tail | %.4f s |\n" open_empty_s;
  Printf.printf "| (c) open via index, %d-line tail | %.4f s |\n" tail_lines
    open_tail_s;
  Printf.printf "| (d) point query, index | %.1f us |\n"
    (idx_point_s /. float_of_int point_query_count *. 1e6);
  Printf.printf "| (d') point query, hashtable | %.2f us |\n"
    (base_point_s /. float_of_int point_query_count *. 1e6);
  Printf.printf "| (e) prefix scan, index | %.1f us |\n"
    (idx_prefix_s /. float_of_int prefix_scan_count *. 1e6);
  Printf.printf "| (e') prefix scan, hashtable fold+sort | %.1f us |\n"
    (base_prefix_s /. float_of_int prefix_scan_count *. 1e6);
  Printf.printf "| (f) index build from scratch | %.2f s |\n" build_s;
  Printf.printf "| (g) index size / log size | %.1f MB / %.1f MB (%.2fx) |\n"
    (mb index_bytes) (mb log_bytes)
    (float_of_int index_bytes /. float_of_int log_bytes)
