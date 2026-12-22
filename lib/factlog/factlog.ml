(* EAVT fact store (spec 001-fact-grounding-log). See factlog.mli for
   the public contract and why [t]/[fact] are abstract. Storage: two
   in-memory tables (Fact index, Transaction log) per data-model.md's
   Storage engine decision: no embedded KV library, durable via a
   flat append-only JSON-lines log file replayed on [open_]. *)

type value_kind = Str_kind | Num_kind | Bool_kind | Enum_kind

type attribute_schema_entry = {
  attribute : string;
  value_kind : value_kind;
  allowed_values : string list option;
  unit_ : string option;
  max_provenance_class : Core.provenance_class option;
}

type config = {
  schema_version : string;
  attributes : attribute_schema_entry list;
  caller_channels : (string * Core.provenance_class) list;
}

(* [quote] is the source span that justified an llm_extracted fact,
   persisted whenever the caller sent one so a reviewer can see the
   evidence; absent on old log lines simply means "none recorded". *)
type fact_row = {
  value : Core.value;
  provenance_class : Core.provenance_class;
  asserted_by : string;
  asof : float;
  valid_until : float option;
  quote : string option;
}

(* [source_text] lives on the transaction, not the fact: it is shared
   by every fact extracted from the one observation (mcp-tools.md's
   assert_facts shape), so storing it per fact would multiply a 64KB
   report by the batch size. *)
type transaction_row = {
  timestamp : float;
  caller_identity : string;
  source_text : string option;
}

type assert_ok = {
  transaction_id : int;
  timestamp : float;
  facts : asserted_fact list;
}

and asserted_fact = {
  af_entity : string;
  af_attribute : string;
  af_effective_provenance_class : Core.provenance_class;
}

(* What an idempotency key protects: one exact raw request payload from
   one caller, for a bounded WINDOW after the original commit (see
   idempotency_window_seconds below). [payload_digest] fingerprints the
   facts exactly as sent plus the shared source_text; within the window
   a retry with the same (caller, key) and the same digest replays
   [cached_ok], the same key with a DIFFERENT digest is a caller bug
   surfaced as [`Idempotency_key_reuse], never a silently-returned ack
   for facts that were not committed. Past the window the key is
   evicted and a retry is a NEW request. Both the key and the digest
   are persisted in the transaction's log line so the table survives a
   restart; a key's age is the transaction's own commit timestamp
   (already on every log line), so no second timestamp is stored. *)
type idempotency_claim = { key : string; payload_digest : string }
type idempotency_entry = { cached_ok : assert_ok; claimed_digest : string }

type t = {
  facts : (string * string, (int * fact_row) list) Hashtbl.t;
      (* (entity,attribute) -> newest-first *)
  transactions : (int, transaction_row) Hashtbl.t;
  mutable next_tx_id : int;
  schema : (string, attribute_schema_entry) Hashtbl.t;
  channels : (string, Core.provenance_class) Hashtbl.t;
  idempotency : (string * string, idempotency_entry) Hashtbl.t;
  (* (caller_identity, key) *)
  (* Per-store copies of idempotency_window_seconds /
     max_idempotency_entries: the module constants are the production
     values; open_'s optional overrides exist so tests can exercise the
     window/cap without a week of uptime or a million fsynced commits. *)
  idempotency_window : float;
  idempotency_cap : int;
  mutable commits_until_idempotency_sweep : int;
  schema_version : string;
  mutable log_oc : out_channel;
  (* entity -> set of attributes ever asserted for it. Maintained by
     [apply_transaction] so entity_attributes/find_entities are a
     per-entity lookup / one pass over distinct entities, not a fold
     over the whole fact table per call (an O(n^2) List.mem-dedup fold
     there measured 3.2s at 20k entities). *)
  entity_index : (string, (string, unit) Hashtbl.t) Hashtbl.t;
  (* Highest commit timestamp ever applied; commit clamps against it so
     a wall-clock step back can never mint a transaction that time-
     travel queries would order into the future. *)
  mutable last_ts : float;
}

(* --- small, zero-dependency helpers --- *)

(* Substring-scan DoS guard: the quote-in-source check is O(n*m); a
   measured 1MB source_text with a 500KB quote pinned the serial server
   for ~9s per request, with no audit trace. These caps bound the scan
   before it runs. They live here, at validation, so every caller gets
   them, not in the MCP decode layer. *)
let max_source_text_bytes = 64 * 1024
let max_quote_bytes = 8 * 1024

(* Unbounded-growth bounds. The key cap keeps a single key from being
   a storage vector (keys live in every keyed log line and, within the
   window below, in memory). The idempotency PROMISE is windowed, not
   lifetime: a key protects its payload for [idempotency_window_days]
   after the original commit; past that, the key is evicted and a retry
   is a NEW request that commits again. (The earlier design refused all
   eviction and capped the table at 100k keys for the life of the log,
   which a proven 300k-record ordinary ingest exhausted at key
   100,000.) [max_idempotency_entries] is therefore a memory backstop,
   not the working limit: hitting it means more than that many keyed
   transactions within ONE window, a real overload worth a hard error,
   never a lifetime ceiling. *)
let max_idempotency_key_bytes = 256
let idempotency_window_days = 7

let idempotency_window_seconds =
  float_of_int (idempotency_window_days * 24 * 60 * 60)

let max_idempotency_entries = 1_000_000

(* Eviction amortization: expired keys are swept in O(table) passes,
   never scanned per commit. A sweep runs (a) when a NEW key finds the
   table at the cap (either it frees room or proves a real overload),
   and (b) every [idempotency_sweep_every_n_commits] commits, which
   keeps the steady-state table proportional to one window of keyed
   traffic instead of drifting up to the backstop cap. *)
let idempotency_sweep_every_n_commits = 1024

(* THE window comparison, shared by every site that ages a key (lookup,
   sweep, open-time rebuild) so the three can never disagree on the
   boundary. [committed] is the key's transaction commit timestamp. *)
let idempotency_expired (t : t) ~(committed : float) ~(now : float) : bool =
  now -. committed > t.idempotency_window

let evict_expired_idempotency (t : t) ~(now : float) : unit =
  Hashtbl.filter_map_inplace
    (fun _ (entry : idempotency_entry) ->
      if idempotency_expired t ~committed:entry.cached_ok.timestamp ~now then
        None
      else Some entry)
    t.idempotency

(* Observability for the windowed table (and the direct handle the
   eviction tests assert on): how many keys are currently held. *)
let idempotency_entries (t : t) : int = Hashtbl.length t.idempotency

(* Server-side response caps applied when the caller omits
   max_attributes/max_entries: an omitted cap means these defaults,
   never "unbounded". truncated:true applies as if the caller had sent
   the value. *)
let default_max_attributes = 1000
let default_max_entries = 1000

(* Allocation-free scan: plain O(n*m) compares with zero allocation,
   so with the caps above the worst case is bounded. Nothing may
   allocate in the loop: a per-position needle-sized copy
   ([String.sub haystack i nlen = needle] at every offset) is what
   made the quote-scan DoS above cost ~9s in pure copying even when
   the first byte never matched.
   [unsafe_get] is in-bounds by construction: i <= hlen - nlen and
   j < nlen, so i + j < hlen. *)
let contains_substring ~needle haystack =
  let nlen = String.length needle and hlen = String.length haystack in
  if nlen = 0 then true
  else if nlen > hlen then false
  else begin
    let found = ref false in
    let i = ref 0 in
    while (not !found) && !i <= hlen - nlen do
      let j = ref 0 in
      while
        !j < nlen
        && String.unsafe_get haystack (!i + !j) = String.unsafe_get needle !j
      do
        incr j
      done;
      if !j = nlen then found := true else incr i
    done;
    !found
  end

(* Numeric quote linkage: plain substring matching would let quote
   "13.57" support the value 3.5 (a digit-infix hit at offset 1) and
   is asymmetric across decimal spellings ("3.5" matches a quote
   saying "3.50", but "3.50" never matches a quote saying "3.5"). A
   number is supported only by a STANDALONE numeric token of the quote
   that is decimal-EQUAL to it. A token is a maximal digit run
   (optional leading '-', one '.' only between digits), and it does not
   count when glued to a letter, another digit, or a decimal point on
   either side: "3.5 ft" and "3.50 ft" both support 3.5, while
   "13.57" and "a3.5b" do not. One mechanism closes both the infix
   hole and the spelling asymmetry: tokens are parsed with
   [Core.decimal_of_string] and compared with [Core.decimal_compare].
   Str-kind quotes keep plain substring (free text has no token
   grammar); so do Bool/Enum values (closed sets, no spellings). *)
let quote_supports_number (wanted : Core.decimal) (quote : string) : bool =
  let len = String.length quote in
  let is_digit c = c >= '0' && c <= '9' in
  let is_letter c = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') in
  let rec digits i =
    if i < len && is_digit quote.[i] then digits (i + 1) else i
  in
  let token_end start =
    let i = digits start in
    if i < len && quote.[i] = '.' && i + 1 < len && is_digit quote.[i + 1] then
      digits (i + 1)
    else i
  in
  let clean_before i =
    i = 0
    ||
    let c = quote.[i - 1] in
    not (is_digit c || is_letter c || c = '.')
  in
  let clean_after i = i >= len || not (is_letter quote.[i]) in
  let token_matches start fin =
    match Core.decimal_of_string (String.sub quote start (fin - start)) with
    | Some d -> Core.decimal_compare d wanted = 0
    | None -> false
  in
  let rec scan i =
    if i >= len then false
    else
      let signed = quote.[i] = '-' && i + 1 < len && is_digit quote.[i + 1] in
      if (is_digit quote.[i] || signed) && clean_before i then
        let fin = token_end (if signed then i + 1 else i) in
        if clean_after fin && token_matches i fin then true else scan fin
      else scan (i + 1)
  in
  scan 0

let pc_rank = function
  | Core.Llm_extracted -> 0
  | Core.Derived -> 1
  | Core.Attested -> 2
  | Core.Measured -> 3

let pc_min a b = if pc_rank a <= pc_rank b then a else b

let value_kind_tag = function
  | Core.Str _ -> "str"
  | Core.Num _ -> "num"
  | Core.Bool _ -> "bool"

let channel_max (t : t) (caller_identity : string) : Core.provenance_class =
  (* An unregistered channel defaults to the lowest-trust class, per
     data-model.md's Caller Channel, not "no ceiling". *)
  Option.value
    (Hashtbl.find_opt t.channels caller_identity)
    ~default:Core.Llm_extracted

(* --- log file (de)serialization --- *)

let value_to_json (v : Core.value) : Yojson.Safe.t =
  `Assoc
    [
      ("kind", `String (value_kind_tag v));
      ("v", `String (Core.string_of_value v));
    ]

let value_of_json (j : Yojson.Safe.t) : Core.value option =
  match j with
  | `Assoc fields -> (
      match (List.assoc_opt "kind" fields, List.assoc_opt "v" fields) with
      | Some (`String kind), Some (`String v) -> (
          match kind with
          | "str" -> Some (Core.Str v)
          | "num" -> Option.map (fun d -> Core.Num d) (Core.decimal_of_string v)
          | "bool" -> (
              match v with
              | "true" -> Some (Core.Bool true)
              | "false" -> Some (Core.Bool false)
              | _ -> None)
          | _ -> None)
      | _ -> None)
  | _ -> None

(* [quote] is appended only when present: absent on an old line means
   "no quote recorded", so logs written before quote persistence replay
   unchanged. *)
let fact_row_to_json ((entity, attribute, row) : string * string * fact_row) :
    Yojson.Safe.t =
  `Assoc
    ([
       ("entity", `String entity);
       ("attribute", `String attribute);
       ("value", value_to_json row.value);
       ( "provenance_class",
         `String (Core.provenance_class_to_string row.provenance_class) );
       ("asof", `Float row.asof);
       ( "valid_until",
         match row.valid_until with Some v -> `Float v | None -> `Null );
     ]
    @ match row.quote with Some q -> [ ("quote", `String q) ] | None -> [])

(* idempotency_key/payload_digest are appended only when the commit
   carried a key: absent fields on an old line simply mean "no key",
   so logs written before this field existed replay unchanged. *)
let transaction_line_to_json ~(idempotency : idempotency_claim option)
    ((tx_id, tx, rows) :
      int * transaction_row * (string * string * fact_row) list) : Yojson.Safe.t
    =
  `Assoc
    ([
       (* tx_id is the on-disk field name; never rename it to track the
          public API's transaction_id. Replay compatibility depends on
          it. *)
       ("tx_id", `Int tx_id);
       ("timestamp", `Float tx.timestamp);
       ("caller_identity", `String tx.caller_identity);
       ("facts", `List (List.map fact_row_to_json rows));
     ]
    @ (match tx.source_text with
      | Some st -> [ ("source_text", `String st) ]
      | None -> [])
    @
    match idempotency with
    | Some c ->
        [
          ("idempotency_key", `String c.key);
          ("payload_digest", `String c.payload_digest);
        ]
    | None -> [])

(* Insert a committed transaction's rows into the in-memory tables,
   used both for a fresh commit and for replaying the log at [open_];
   never re-validates (replay trusts what was already committed). *)
let apply_transaction (t : t) (tx_id : int) (tx : transaction_row)
    (rows : (string * string * fact_row) list) : unit =
  Hashtbl.replace t.transactions tx_id tx;
  List.iter
    (fun (entity, attribute, row) ->
      let key = (entity, attribute) in
      let existing = Option.value (Hashtbl.find_opt t.facts key) ~default:[] in
      Hashtbl.replace t.facts key ((tx_id, row) :: existing);
      let attrs =
        match Hashtbl.find_opt t.entity_index entity with
        | Some attrs -> attrs
        | None ->
            let attrs = Hashtbl.create 4 in
            Hashtbl.replace t.entity_index entity attrs;
            attrs
      in
      Hashtbl.replace attrs attribute ())
    rows;
  if tx.timestamp > t.last_ts then t.last_ts <- tx.timestamp;
  if tx_id >= t.next_tx_id then t.next_tx_id <- tx_id + 1

exception Corrupt_line of string

(* Parse one committed-transaction line and apply it to the in-memory
   tables (facts, transactions, idempotency). Raises [Corrupt_line]
   BEFORE mutating anything, so a caller that tolerates the failure
   (replay_log's final-line case) never sees a half-applied line.
   Messages name the entity/attribute and the exact reason (e.g. a
   value spelling the current decimal parser rejects) so an operator
   can find and fix the offending record. [opened_at] is the single
   instant the whole replay ages idempotency keys against; see open_. *)
let parse_and_apply_line (t : t) ~(opened_at : float) (line : string) : unit =
  let corrupt msg = raise (Corrupt_line msg) in
  let json =
    try Yojson.Safe.from_string line with Yojson.Json_error msg -> corrupt msg
  in
  match json with
  | `Assoc fields -> (
      match
        ( List.assoc_opt "tx_id" fields,
          List.assoc_opt "timestamp" fields,
          List.assoc_opt "caller_identity" fields,
          List.assoc_opt "facts" fields )
      with
      | ( Some (`Int tx_id),
          Some (`Float timestamp),
          Some (`String caller_identity),
          Some (`List facts) ) ->
          let rows =
            List.map
              (fun f ->
                match f with
                | `Assoc ff -> (
                    match
                      (List.assoc_opt "entity" ff, List.assoc_opt "attribute" ff)
                    with
                    | Some (`String entity), Some (`String attribute) -> (
                        match
                          ( List.assoc_opt "value" ff,
                            List.assoc_opt "provenance_class" ff,
                            List.assoc_opt "asof" ff,
                            List.assoc_opt "valid_until" ff )
                        with
                        | ( Some vj,
                            Some (`String pcs),
                            Some (`Float asof),
                            Some vu ) -> (
                            match
                              ( value_of_json vj,
                                Core.provenance_class_of_string pcs )
                            with
                            | Some value, Some provenance_class ->
                                let valid_until =
                                  match vu with
                                  | `Float f -> Some f
                                  | `Null -> None
                                  | _ ->
                                      corrupt
                                        (Printf.sprintf
                                           "fact entity=%S attribute=%S: \
                                            valid_until must be a float or \
                                            null"
                                           entity attribute)
                                in
                                let quote =
                                  match List.assoc_opt "quote" ff with
                                  | None ->
                                      None
                                      (* line written before source-span persistence: no quote recorded *)
                                  | Some (`String q) -> Some q
                                  | Some _ ->
                                      corrupt
                                        (Printf.sprintf
                                           "fact entity=%S attribute=%S: quote \
                                            must be a string"
                                           entity attribute)
                                in
                                ( entity,
                                  attribute,
                                  {
                                    value;
                                    provenance_class;
                                    asserted_by = caller_identity;
                                    asof;
                                    valid_until;
                                    quote;
                                  } )
                            | None, _ ->
                                corrupt
                                  (Printf.sprintf
                                     "fact entity=%S attribute=%S has an \
                                      unparseable value %s (a spelling the \
                                      current value parser rejects)"
                                     entity attribute (Yojson.Safe.to_string vj))
                            | _, None ->
                                corrupt
                                  (Printf.sprintf
                                     "fact entity=%S attribute=%S has an \
                                      unrecognized provenance_class %S"
                                     entity attribute pcs))
                        | _ ->
                            corrupt
                              (Printf.sprintf
                                 "fact entity=%S attribute=%S is missing a \
                                  required field"
                                 entity attribute))
                    | _ -> corrupt "fact entry is missing entity/attribute")
                | _ -> corrupt "fact entry must be a JSON object")
              facts
          in
          let idempotency =
            match
              ( List.assoc_opt "idempotency_key" fields,
                List.assoc_opt "payload_digest" fields )
            with
            | None, None ->
                None
                (* line written before idempotency persistence: no key was recorded *)
            | Some (`String key), Some (`String payload_digest) ->
                Some { key; payload_digest }
            | _ ->
                corrupt
                  "idempotency_key and payload_digest must be present \
                   together, both as strings"
          in
          let source_text =
            match List.assoc_opt "source_text" fields with
            | None -> None (* line written before source-span persistence *)
            | Some (`String st) -> Some st
            | Some _ -> corrupt "source_text must be a string"
          in
          (* Both of these are FATAL (plain failwith, not Corrupt_line):
             the line itself parsed fine, so replay_log's torn-tail
             tolerance must not truncate it; that would silently drop
             acknowledged data. A duplicate tx_id means two committed
             transactions claim the same identity; a timestamp running
             backwards means the log was written under a stepping clock
             by a pre-clamp build (or hand-edited) and every time-travel
             answer over it would be wrong. *)
          if Hashtbl.mem t.transactions tx_id then
            failwith
              (Printf.sprintf
                 "duplicate tx_id %d on replay: two committed transactions \
                  claim the same id; the log is corrupt"
                 tx_id);
          if timestamp < t.last_ts then
            failwith
              (Printf.sprintf
                 "non-monotonic commit timestamps on replay: tx_id %d has \
                  timestamp %.6f, earlier than a preceding transaction's %.6f; \
                  the log is corrupt (time-travel answers over it would be \
                  wrong)"
                 tx_id timestamp t.last_ts);
          apply_transaction t tx_id
            { timestamp; caller_identity; source_text }
            rows;
          Option.iter
            (fun (c : idempotency_claim) ->
              (* Keys older than the window are not rebuilt, so the
                 table stays bounded by one window of keyed traffic even
                 after long downtime. The transaction's own facts always
                 replay; only its idempotency entry is skipped.
                 Determinism caveat: [opened_at] is taken once at open_,
                 so the rebuilt window is a deterministic function of the
                 log's timestamps plus that single instant, and two opens
                 at different times legitimately rebuild different
                 windows. That IS the windowed-promise semantics
                 (a retry after the window is a new request), not
                 corruption. *)
              if idempotency_expired t ~committed:timestamp ~now:opened_at then
                ()
              else
                let cached_ok =
                  {
                    transaction_id = tx_id;
                    timestamp;
                    facts =
                      List.map
                        (fun ((e, a, r) : string * string * fact_row) ->
                          {
                            af_entity = e;
                            af_attribute = a;
                            af_effective_provenance_class = r.provenance_class;
                          })
                        rows;
                  }
                in
                Hashtbl.replace t.idempotency (caller_identity, c.key)
                  { cached_ok; claimed_digest = c.payload_digest })
            idempotency
      | _ -> corrupt "transaction line is missing a required field")
  | _ -> corrupt "transaction line must be a JSON object"

(* A line that fails to parse, or parses but doesn't match the committed-
   transaction shape, is corrupt durable state: crash with a specific,
   actionable message (line number + what was wrong), never silently
   skip it and lose the facts it recorded. ONE exception, by position:
   a corrupt FINAL line is what an interrupted append (crash mid-write,
   ENOSPC) leaves behind, and that transaction was never acknowledged
   to its caller, so it is truncated away with a stderr report
   instead of bricking every restart until someone hand-edits the log.
   A corrupt line anywhere BEFORE the end is real corruption of acked
   data and stays fatal. *)
let replay_log (t : t) ~(opened_at : float) (log_path : string) : unit =
  if Sys.file_exists log_path then begin
    let ic = open_in_bin log_path in
    let all_lines =
      Fun.protect
        ~finally:(fun () -> close_in_noerr ic)
        (fun () ->
          let rec go acc line_no offset =
            match input_line ic with
            | line ->
                go
                  ((line_no, offset, line) :: acc)
                  (line_no + 1)
                  (offset + String.length line + 1)
            | exception End_of_file -> List.rev acc
          in
          go [] 1 0)
    in
    let entries =
      List.filter
        (fun ((_, _, line) : int * int * string) -> String.trim line <> "")
        all_lines
    in
    let last_index = List.length entries - 1 in
    List.iteri
      (fun idx (line_no, offset, line) ->
        try parse_and_apply_line t ~opened_at line
        with Corrupt_line msg ->
          if idx = last_index then begin
            Printf.eprintf
              "factlog: %s:%d: dropping torn final log line (%s); it was never \
               acknowledged to its caller; truncating the log to %d bytes; \
               dropped content: %s\n\
               %!"
              log_path line_no msg offset
              (if String.length line > 200 then String.sub line 0 200 ^ "..."
               else line);
            Unix.truncate log_path offset
          end
          else
            failwith
              (Printf.sprintf "%s:%d: corrupt log entry: %s" log_path line_no
                 msg))
      entries
  end

let open_ ?(idempotency_window_seconds = idempotency_window_seconds)
    ?(max_idempotency_entries = max_idempotency_entries) ~(log_path : string)
    (cfg : config) : t =
  let t =
    {
      facts = Hashtbl.create 256;
      transactions = Hashtbl.create 256;
      next_tx_id = 1;
      schema = Hashtbl.create 64;
      channels = Hashtbl.create 64;
      idempotency = Hashtbl.create 64;
      idempotency_window = idempotency_window_seconds;
      idempotency_cap = max_idempotency_entries;
      commits_until_idempotency_sweep = idempotency_sweep_every_n_commits;
      schema_version = cfg.schema_version;
      log_oc = stdout (* replaced below *);
      entity_index = Hashtbl.create 256;
      last_ts = 0.0;
    }
  in
  List.iter (fun e -> Hashtbl.replace t.schema e.attribute e) cfg.attributes;
  List.iter
    (fun (id, pc) -> Hashtbl.replace t.channels id pc)
    cfg.caller_channels;
  (* Lock BEFORE replay, never after: replay_log can truncate a
     torn-looking final line, and against a log another process owns
     that "torn" line may be a commit in flight; truncating it would
     amputate a transaction the owner is about to fsync and acknowledge.
     Holding the exclusive lock first means the read-modify path can
     only ever run on a log no other process is writing. The lock also
     keeps two live processes from replaying the same transactions and
     appending interleaved, unordered tx_ids. *)
  (* No-symlink open + 0o600: the log carries every committed fact, so
     a symlink planted at the configured path (which would redirect
     appends to an attacker-chosen file) is refused, and a fresh log is
     created owner-only. Relative paths stay legal, since where the log
     lives is the operator's choice; only the symlink
     indirection is refused. OCaml's Unix doesn't expose O_NOFOLLOW, so
     this is the standard equivalent: refuse if the path is a symlink,
     open, then verify the opened fd IS the inode the path names
     non-symlinkedly (closing the lstat->open race; once we hold the fd,
     a later symlink swap cannot redirect it). *)
  let symlink_failure () =
    failwith
      (Printf.sprintf
         "%s is a symlink; factlog refuses to follow symlinks for its log; \
          point log_path at the real file"
         log_path)
  in
  (match Unix.lstat log_path with
  | { Unix.st_kind = Unix.S_LNK; _ } -> symlink_failure ()
  | _ -> ()
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> ());
  let fd =
    try
      Unix.openfile log_path
        [ Unix.O_WRONLY; Unix.O_APPEND; Unix.O_CREAT; Unix.O_CLOEXEC ]
        0o600
    with Unix.Unix_error (err, _, _) ->
      failwith
        (Printf.sprintf "cannot open log %s: %s" log_path
           (Unix.error_message err))
  in
  (match (Unix.fstat fd, Unix.lstat log_path) with
  | _, { Unix.st_kind = Unix.S_LNK; _ } ->
      Unix.close fd;
      symlink_failure ()
  | opened, named
    when opened.Unix.st_dev <> named.Unix.st_dev
         || opened.Unix.st_ino <> named.Unix.st_ino ->
      Unix.close fd;
      failwith
        (Printf.sprintf
           "%s changed identity while being opened; refusing to use it as the \
            log"
           log_path)
  | _ -> ()
  | exception Unix.Unix_error (err, _, _) ->
      Unix.close fd;
      failwith
        (Printf.sprintf "cannot verify log %s after open: %s" log_path
           (Unix.error_message err)));
  t.log_oc <- Unix.out_channel_of_descr fd;
  (try Unix.lockf fd Unix.F_TLOCK 0
   with Unix.Unix_error _ ->
     close_out_noerr t.log_oc;
     failwith
       (Printf.sprintf "%s is already locked by another factlog process"
          log_path));
  (* [opened_at] once for the whole replay: every log line's idempotency
     entry is aged against the same instant, so one open rebuilds one
     consistent window. *)
  (try replay_log t ~opened_at:(Unix.gettimeofday ()) log_path
   with e ->
     (* Don't leak the channel (and with it the lock) into an embedder
        that catches the corrupt-log failure and keeps running. *)
     close_out_noerr t.log_oc;
     raise e);
  t

(* Releases the log channel (and with it the lockf lock). Durability
   never depends on this (every commit already fsyncs), so a failing
   flush here (e.g. the fd died after the last commit) is not an error
   worth raising; hence [close_out_noerr]. Needed by embedders that
   reopen the same log in-process (tests, graceful restart); process
   exit does the same. *)
let close (t : t) : unit = close_out_noerr t.log_oc

(* --- assertion pipeline --- *)

type assert_input = {
  entity : string;
  attribute : string;
  value : Core.value;
  declared_provenance_class : Core.provenance_class;
  asof : float option;
  valid_until : float option;
  quote : string option;
}

type length_violation = { limit_bytes : int; length_bytes : int }

type assert_error =
  | Missing_entity
  | Missing_attribute
  | Empty_string_value
    (* Str "" is never a valid fact value, whatever the attribute kind *)
  | Unknown_attribute of { allowed_attributes : string list }
  | Value_kind_mismatch of { expected_value_kind : value_kind }
  | Enum_value_not_allowed of { given : string; allowed_values : string list }
    (* right kind, value outside the closed set *)
  | Missing_source_span of {
      declared : Core.provenance_class;
      effective : Core.provenance_class;
    }
  | Quote_not_in_source of {
      declared : Core.provenance_class;
      effective : Core.provenance_class;
    }
  | Value_not_supported_by_quote of {
      declared : Core.provenance_class;
      effective : Core.provenance_class;
    }
  | Quote_too_long of length_violation (* DoS cap, see max_quote_bytes *)
  | Valid_until_not_after_asof of { asof : float; valid_until : float }
    (* an empty-or-inverted validity window is a caller bug *)
  | Duplicate_in_batch of { other_index : int }
(* this batch already names the same (entity, attribute) at other_index *)

(* A validated-but-not-yet-committed fact. [pf_asof] stays an option
   all the way to [commit] rather than being pre-resolved to a sentinel
   float here: 0.0 is a legitimate Unix-epoch [asof] a caller could
   genuinely send, so collapsing "unset" into 0.0 would silently
   overwrite that caller's real value with [now] at commit time. *)
type pending_fact = {
  pf_value : Core.value;
  pf_provenance_class : Core.provenance_class;
  pf_asof : float option;
  pf_valid_until : float option;
  pf_quote : string option;
}

let allowed_attributes (t : t) : string list =
  Hashtbl.fold (fun k _ acc -> k :: acc) t.schema []

(* Kind and enum membership are separate failures: a string against an
   enum attribute is the RIGHT kind, so a value outside the closed set
   is [Enum_value_not_allowed] (carrying the set, so the error is
   repairable), never a kind mismatch. An Enum_kind entry with no
   allowed_values violates the config invariant (mli: required iff
   Enum_kind): bin/mcp's loader rejects that config at startup, so
   here it degrades to a conservative kind mismatch rather than a
   crash. *)
let check_value_kind (entry : attribute_schema_entry) (v : Core.value) :
    (unit, assert_error) result =
  match (entry.value_kind, v) with
  | Str_kind, Core.Str _ | Num_kind, Core.Num _ | Bool_kind, Core.Bool _ ->
      Ok ()
  | Enum_kind, Core.Str s -> (
      match entry.allowed_values with
      | Some vs when List.mem s vs -> Ok ()
      | Some vs ->
          Error (Enum_value_not_allowed { given = s; allowed_values = vs })
      | None -> Error (Value_kind_mismatch { expected_value_kind = Enum_kind }))
  | _ -> Error (Value_kind_mismatch { expected_value_kind = entry.value_kind })

(* The MCP wire has no exact-decimal carrier: JSON floats are rejected
   outright (ADR-0022: binary float is lossy), so a fractional number
   can only arrive as a decimal string. Schema-aware coercion closes the
   loop: against a Num_kind attribute, a Str that parses as an exact
   decimal IS the number, and the coerced [Num] is what gets stored, so
   provenance/history/read-back stay typed consistently. Against any
   other kind a Str stays a Str; no magic. *)
let coerce_to_kind (entry : attribute_schema_entry) (v : Core.value) :
    Core.value =
  match (entry.value_kind, v) with
  | Num_kind, Core.Str s -> (
      match Core.decimal_of_string s with Some d -> Core.Num d | None -> v)
  | _ -> v

(* Validate one input against schema/channel/source-span rules, WITHOUT
   committing anything; the caller (assert_fact/assert_facts) decides
   when/whether to commit, which is what makes batch atomicity possible:
   every input in a batch is validated before any of them is written. *)
let validate_one (t : t) ~(caller_max : Core.provenance_class)
    ~(source_text : string option) (input : assert_input) :
    (pending_fact, assert_error) result =
  if input.entity = "" then Error Missing_entity
  else if input.attribute = "" then Error Missing_attribute
    (* Before kind checks and coercion, for every attribute kind: an empty
     string is never a valid value. Letting it through on a Str/
     Enum attribute stored a row [Core.ground] rejects, so the read
     bridge could only ever stop-work on it (Gap_ungroundable). *)
  else if input.value = Core.Str "" then Error Empty_string_value
  else
    match input.quote with
    (* Checked before anything touches the quote, and regardless of the
       effective provenance class: the cap is a DoS bound on the
       substring scan, not a grounding rule. *)
    | Some q when String.length q > max_quote_bytes ->
        Error
          (Quote_too_long
             { limit_bytes = max_quote_bytes; length_bytes = String.length q })
    | _ -> (
        (* Window sanity applies only when BOTH ends were given: valid_until
       against a defaulted asof would reject legitimate "valid until
       tomorrow" calls depending on commit-time jitter. asof itself may
       be in the past OR future: backdating/forward-dating a fact's
       effective time is legitimate; the audit timestamp stays honest. *)
        match (input.asof, input.valid_until) with
        | Some asof, Some valid_until when valid_until <= asof ->
            Error (Valid_until_not_after_asof { asof; valid_until })
        | _ -> (
            match Hashtbl.find_opt t.schema input.attribute with
            | None ->
                Error
                  (Unknown_attribute
                     { allowed_attributes = allowed_attributes t })
            | Some entry -> (
                let value = coerce_to_kind entry input.value in
                match check_value_kind entry value with
                | Error e -> Error e
                | Ok () ->
                    let attribute_max =
                      Option.value entry.max_provenance_class
                        ~default:Core.Measured
                    in
                    let effective =
                      pc_min input.declared_provenance_class
                        (pc_min caller_max attribute_max)
                    in
                    let source_span_ok =
                      if effective <> Core.Llm_extracted then Ok ()
                      else
                        match (source_text, input.quote) with
                        | None, _ | _, None ->
                            Error
                              (Missing_source_span
                                 {
                                   declared = input.declared_provenance_class;
                                   effective;
                                 })
                        | Some source_text, Some quote -> (
                            if
                              not (contains_substring ~needle:quote source_text)
                            then
                              Error
                                (Quote_not_in_source
                                   {
                                     declared = input.declared_provenance_class;
                                     effective;
                                   })
                            else
                              match entry.value_kind with
                              | Str_kind ->
                                  Ok ()
                                  (* named limit: doesn't generalize to string-kinded attributes *)
                              | Num_kind | Bool_kind | Enum_kind ->
                                  let supported =
                                    match (entry.value_kind, value) with
                                    | Num_kind, Core.Num d ->
                                        quote_supports_number d quote
                                    (* Bool/Enum keep plain substring (the standalone-token
                             boundary rule is numeric-only); Num_kind with a non-Num
                             value is unreachable after check_value_kind. *)
                                    | _ ->
                                        contains_substring
                                          ~needle:(Core.string_of_value value)
                                          quote
                                  in
                                  if supported then Ok ()
                                  else
                                    Error
                                      (Value_not_supported_by_quote
                                         {
                                           declared =
                                             input.declared_provenance_class;
                                           effective;
                                         }))
                    in
                    Result.map
                      (fun () ->
                        {
                          pf_value = value;
                          pf_provenance_class = effective;
                          pf_asof = input.asof;
                          pf_valid_until = input.valid_until;
                          pf_quote = input.quote;
                        })
                      source_span_ok)))

(* One row per (entity, attribute) per transaction. A batch naming
   the same key twice is rejected whole at validation: with DISTINCT
   values it would commit a conflict the read bridge can only stop-work
   on (Gap_conflicting), and with IDENTICAL values it would record two
   rows for one assertion; a caller bug (double extraction) either
   way, so the key alone decides and no value comparison is needed. The
   error lands on the LATER entry and carries the earlier index, so both
   indices are named. Keys with an empty entity/attribute are skipped:
   those entries already fail Missing_entity/Missing_attribute, and a
   duplicate error on top would point the caller at the wrong repair. *)
let duplicate_errors (inputs : assert_input list) : (int * assert_error) list =
  let seen = Hashtbl.create 8 in
  List.concat
    (List.mapi
       (fun i (input : assert_input) ->
         if input.entity = "" || input.attribute = "" then []
         else
           let key = (input.entity, input.attribute) in
           match Hashtbl.find_opt seen key with
           | Some first_index ->
               [ (i, Duplicate_in_batch { other_index = first_index }) ]
           | None ->
               Hashtbl.replace seen key i;
               [])
       inputs)

(* Canonical fingerprint of the raw request an idempotency key covers:
   the facts exactly as sent (pre-coercion, pre-asof-defaulting) plus
   the shared source_text. A byte-identical retry matches; anything
   else under the same key is [`Idempotency_key_reuse]. Digest (MD5)
   is a fingerprint for caller-bug detection, not a security boundary;
   the alternative (storing the full raw payload in every log line)
   would bloat the log for no honesty gain. *)
let payload_digest ~(source_text : string option) (inputs : assert_input list) :
    string =
  let input_json (i : assert_input) : Yojson.Safe.t =
    `Assoc
      [
        ("entity", `String i.entity);
        ("attribute", `String i.attribute);
        ("value", value_to_json i.value);
        ( "provenance_class",
          `String (Core.provenance_class_to_string i.declared_provenance_class)
        );
        ("asof", match i.asof with Some f -> `Float f | None -> `Null);
        ( "valid_until",
          match i.valid_until with Some f -> `Float f | None -> `Null );
        ("quote", match i.quote with Some q -> `String q | None -> `Null);
      ]
  in
  let payload : Yojson.Safe.t =
    `Assoc
      [
        ( "source_text",
          match source_text with Some s -> `String s | None -> `Null );
        ("facts", `List (List.map input_json inputs));
      ]
  in
  Digest.to_hex (Digest.string (Yojson.Safe.to_string payload))

(* WAL discipline: serialize, write, fsync, and only THEN mutate the
   in-memory tables. The write is result-typed because ENOSPC/EIO is an
   operational outcome, not a programming error: on failure memory
   still exactly matches the durable log and the caller gets [Error].
   (Applying to memory first would let a disk failure leave memory and
   the durable log diverged.) A torn
   partial line this write may leave behind is exactly what
   [replay_log]'s final-line tolerance cleans up on the next open. *)
let commit (t : t) ~(caller_identity : string) ~(now : float)
    ~(source_text : string option) ~(idempotency : idempotency_claim option)
    (validated : (string * string * pending_fact) list) :
    (assert_ok, string) result =
  let tx_id = t.next_tx_id in
  (* Monotonic commit timestamps: gettimeofday can step
     backwards (NTP, operator), and get_as_of(time) picks the highest
     tx with timestamp <= time; a backdated commit would be ordered
     into the future of its predecessors, making time-travel answers
     include transactions that hadn't happened "yet". Clamp to strictly
     after the last applied timestamp; replay validates the same
     invariant. *)
  let timestamp = if now > t.last_ts then now else t.last_ts +. 1e-6 in
  let rows =
    List.map
      (fun ((e, a, pf) : string * string * pending_fact) ->
        ( e,
          a,
          {
            value = pf.pf_value;
            provenance_class = pf.pf_provenance_class;
            asserted_by = caller_identity;
            asof = Option.value pf.pf_asof ~default:timestamp;
            valid_until = pf.pf_valid_until;
            quote = pf.pf_quote;
          } ))
      validated
  in
  let tx = { timestamp; caller_identity; source_text } in
  let line =
    Yojson.Safe.to_string
      (transaction_line_to_json ~idempotency (tx_id, tx, rows))
  in
  match
    output_string t.log_oc line;
    output_char t.log_oc '\n';
    flush t.log_oc;
    (* [flush] only moves the OCaml buffer into the OS page cache; a
       committed transaction is reported to the caller as durable, so it
       must actually survive a crash/power loss before this returns. *)
    Unix.fsync (Unix.descr_of_out_channel t.log_oc)
  with
  | exception e -> Error (Printexc.to_string e)
  | () ->
      apply_transaction t tx_id tx rows;
      (* Amortized expiry sweep (never a per-commit O(table) scan): one
         countdown across all commits, keyed or not, so a long-running
         server sheds expired keys even when traffic stops using them. *)
      t.commits_until_idempotency_sweep <- t.commits_until_idempotency_sweep - 1;
      if t.commits_until_idempotency_sweep <= 0 then begin
        evict_expired_idempotency t ~now:timestamp;
        t.commits_until_idempotency_sweep <- idempotency_sweep_every_n_commits
      end;
      Ok
        {
          transaction_id = tx_id;
          timestamp = tx.timestamp;
          facts =
            List.map
              (fun (e, a, r) ->
                {
                  af_entity = e;
                  af_attribute = a;
                  af_effective_provenance_class = r.provenance_class;
                })
              rows;
        }

let assert_facts (t : t) ~(caller_identity : string)
    ~(idempotency_key : string option) ~(source_text : string option)
    (inputs : assert_input list) :
    ( assert_ok,
      [ `Missing_caller_identity
      | `Empty_batch
      | `Source_text_too_long of length_violation
      | `Idempotency_key_too_long of length_violation
      | `Idempotency_table_full
      | `Idempotency_key_reuse
      | `Commit_io_failure of string
      | `Facts of (int * assert_error) list ] )
    result =
  if caller_identity = "" then Error `Missing_caller_identity
  else if inputs = [] then Error `Empty_batch
  else
    match idempotency_key with
    | Some k when String.length k > max_idempotency_key_bytes ->
        Error
          (`Idempotency_key_too_long
             {
               limit_bytes = max_idempotency_key_bytes;
               length_bytes = String.length k;
             })
    | _ -> (
        match source_text with
        | Some st when String.length st > max_source_text_bytes ->
            Error
              (`Source_text_too_long
                 {
                   limit_bytes = max_source_text_bytes;
                   length_bytes = String.length st;
                 })
        | _ -> (
            let now = Unix.gettimeofday () in
            let claim =
              Option.map
                (fun key ->
                  { key; payload_digest = payload_digest ~source_text inputs })
                idempotency_key
            in
            let prior =
              Option.bind claim (fun c ->
                  match
                    Hashtbl.find_opt t.idempotency (caller_identity, c.key)
                  with
                  | Some entry
                    when idempotency_expired t
                           ~committed:entry.cached_ok.timestamp ~now ->
                      (* The windowed promise has ended for this key: a
                         retry past the window is a NEW request, whatever
                         its payload. Drop the stale entry (don't wait for
                         a sweep) and fall through to commit again. *)
                      Hashtbl.remove t.idempotency (caller_identity, c.key);
                      None
                  | found -> Option.map (fun e -> (c, e)) found)
            in
            match prior with
            | Some (c, entry) ->
                (* Same caller + same key within the window: a
               byte-identical retry replays the
               original ack; a different payload is a bug on the caller's
               side and must never receive an ack for facts that were not
               committed. *)
                if entry.claimed_digest = c.payload_digest then
                  Ok entry.cached_ok
                else Error `Idempotency_key_reuse
            | None -> (
                (* A NEW key against a full table first sweeps expired
                   keys (within-window keys are never evicted: that
                   would silently break their replay promise). Refusal
                   survives only when every held key is still inside the
                   window: more than [t.idempotency_cap] keyed
                   transactions in one window is a real overload worth a
                   hard error, not a lifetime ceiling. Replayed keys are
                   exempt from the cap: they are already-committed
                   history, not growth. *)
                if
                  claim <> None
                  && Hashtbl.length t.idempotency >= t.idempotency_cap
                then evict_expired_idempotency t ~now;
                if
                  claim <> None
                  && Hashtbl.length t.idempotency >= t.idempotency_cap
                then Error `Idempotency_table_full
                else
                  let caller_max = channel_max t caller_identity in
                  let results =
                    List.mapi
                      (fun i input ->
                        (i, validate_one t ~caller_max ~source_text input, input))
                      inputs
                  in
                  let errors =
                    List.filter_map
                      (fun (i, r, _) ->
                        match r with Error e -> Some (i, e) | Ok _ -> None)
                      results
                  in
                  let errors =
                    List.stable_sort
                      (fun ((a, _) : int * assert_error) (b, _) -> compare a b)
                      (errors @ duplicate_errors inputs)
                  in
                  if errors <> [] then Error (`Facts errors)
                  else
                    let validated =
                      List.map
                        (fun (_, r, input) ->
                          match r with
                          | Ok row -> (input.entity, input.attribute, row)
                          | Error _ -> assert false)
                        results
                    in
                    match
                      commit t ~caller_identity ~now ~source_text
                        ~idempotency:claim validated
                    with
                    | Error msg -> Error (`Commit_io_failure msg)
                    | Ok ok ->
                        Option.iter
                          (fun (c : idempotency_claim) ->
                            Hashtbl.replace t.idempotency
                              (caller_identity, c.key)
                              {
                                cached_ok = ok;
                                claimed_digest = c.payload_digest;
                              })
                          claim;
                        Ok ok)))

let assert_fact (t : t) ~(caller_identity : string)
    ~(idempotency_key : string option) ~(source_text : string option)
    (input : assert_input) :
    ( assert_ok,
      [ `Missing_caller_identity
      | `Source_text_too_long of length_violation
      | `Idempotency_key_too_long of length_violation
      | `Idempotency_table_full
      | `Idempotency_key_reuse
      | `Commit_io_failure of string
      | `Fact of assert_error ] )
    result =
  match
    assert_facts t ~caller_identity ~idempotency_key ~source_text [ input ]
  with
  | Ok ok -> Ok ok
  | Error `Missing_caller_identity -> Error `Missing_caller_identity
  | Error (`Source_text_too_long v) -> Error (`Source_text_too_long v)
  | Error (`Idempotency_key_too_long v) -> Error (`Idempotency_key_too_long v)
  | Error `Idempotency_table_full -> Error `Idempotency_table_full
  | Error `Idempotency_key_reuse -> Error `Idempotency_key_reuse
  | Error (`Commit_io_failure msg) -> Error (`Commit_io_failure msg)
  | Error `Empty_batch ->
      assert false (* unreachable: we always pass exactly one input *)
  | Error (`Facts [ (_, e) ]) -> Error (`Fact e)
  | Error (`Facts _) ->
      assert false (* unreachable: exactly one input, at most one error *)

(* --- queries --- *)

type fact_view = {
  value : Core.value;
  transaction_id : int;
  timestamp : float;
  provenance_class : Core.provenance_class;
  asof : float;
  valid_until : float option;
  stale : bool;
}

type current_state = {
  entity : string;
  attributes : (string * fact_view) list;
  as_of_transaction : int;
  truncated : bool;
  facts_found : bool;
}

let entity_attributes (t : t) (entity : string) : string list =
  match Hashtbl.find_opt t.entity_index entity with
  | None -> []
  | Some attrs -> Hashtbl.fold (fun a () acc -> a :: acc) attrs []

let latest_at_or_before (t : t) (entity : string) (attribute : string)
    (max_tx : int) : (int * fact_row) option =
  match Hashtbl.find_opt t.facts (entity, attribute) with
  | None -> None
  | Some rows ->
      List.find_opt
        (fun (tx_id, _) -> tx_id <= max_tx)
        rows (* rows is newest-first *)

let make_fact_view (t : t) (tx_id : int) (row : fact_row) ~(now : float) :
    fact_view =
  let timestamp =
    match Hashtbl.find_opt t.transactions tx_id with
    | Some tx -> tx.timestamp
    | None -> row.asof
  in
  {
    value = row.value;
    transaction_id = tx_id;
    timestamp;
    provenance_class = row.provenance_class;
    asof = row.asof;
    valid_until = row.valid_until;
    stale = (match row.valid_until with Some vu -> now > vu | None -> false);
  }

let state_at (t : t) ~(entity : string) ~(attributes : string list option)
    ~(max_attributes : int option) ~(max_tx : int) ~(now : float) :
    current_state =
  let max_attributes =
    Option.value max_attributes ~default:default_max_attributes
  in
  let attrs = Option.value attributes ~default:(entity_attributes t entity) in
  let rows =
    List.filter_map
      (fun a ->
        Option.map
          (fun (tx_id, row) -> (a, make_fact_view t tx_id row ~now))
          (latest_at_or_before t entity a max_tx))
      attrs
  in
  let rows = List.sort (fun (a, _) (b, _) -> compare a b) rows in
  let total = List.length rows in
  let capped =
    if total > max_attributes then
      List.filteri (fun i _ -> i < max_attributes) rows
    else rows
  in
  {
    entity;
    attributes = capped;
    as_of_transaction = max_tx;
    truncated = total > max_attributes;
    (* Bounded by max_tx, never whole-store existence: a
       time-travel view must not leak that the entity exists NOW when it
       had no facts yet at the requested point. Checked across ALL the
       entity's attributes, not just a caller-filtered subset: the
       field answers "did this entity exist then", not "did your filter
       match". *)
    facts_found =
      List.exists
        (fun a -> latest_at_or_before t entity a max_tx <> None)
        (entity_attributes t entity);
  }

let get_current (t : t) ~(entity : string) ~(attributes : string list option)
    ~(max_attributes : int option) ~(now : float) : current_state =
  state_at t ~entity ~attributes ~max_attributes ~max_tx:(t.next_tx_id - 1) ~now

(* The two out-of-range cases are distinct errors because their repairs
   differ: a too-high transaction_id needs a smaller id (the message can
   even name the latest), while a future as_of_time is a conceptual
   mistake: time travel only looks backward from now. *)
type as_of_error =
  [ `Both_or_neither_time_and_transaction
  | `Transaction_out_of_range
  | `Time_in_future ]

let get_as_of (t : t) ~(entity : string) ~(transaction_id : int option)
    ~(as_of_time : float option) ~(now : float) :
    (current_state, as_of_error) result =
  match (transaction_id, as_of_time) with
  | Some _, Some _ | None, None -> Error `Both_or_neither_time_and_transaction
  | Some tx, None ->
      if tx > t.next_tx_id - 1 then Error `Transaction_out_of_range
      else
        Ok
          (state_at t ~entity ~attributes:None ~max_attributes:None ~max_tx:tx
             ~now)
  | None, Some time ->
      if time > now then Error `Time_in_future
      else
        let resolved =
          Hashtbl.fold
            (fun tx_id (tx : transaction_row) acc ->
              if tx.timestamp <= time && tx_id > acc then tx_id else acc)
            t.transactions 0
        in
        Ok
          (state_at t ~entity ~attributes:None ~max_attributes:None
             ~max_tx:resolved ~now)

type history_entry = {
  h_attribute : string;
  h_value : Core.value;
  h_transaction_id : int;
  h_timestamp : float;
  h_caller_identity : string;
  h_provenance_class : Core.provenance_class;
  h_asof : float;
  h_valid_until : float option;
}

let get_history (t : t) ~(entity : string) ~(attribute : string option)
    ~(max_entries : int option) : history_entry list * bool =
  let max_entries = Option.value max_entries ~default:default_max_entries in
  let attrs =
    match attribute with Some a -> [ a ] | None -> entity_attributes t entity
  in
  let entries =
    List.concat_map
      (fun a ->
        match Hashtbl.find_opt t.facts (entity, a) with
        | None -> []
        | Some rows ->
            List.map
              (fun ((tx_id, row) : int * fact_row) ->
                let caller_identity =
                  match Hashtbl.find_opt t.transactions tx_id with
                  | Some (tx : transaction_row) -> tx.caller_identity
                  | None -> ""
                in
                {
                  h_attribute = a;
                  h_value = row.value;
                  h_transaction_id = tx_id;
                  h_timestamp =
                    (match Hashtbl.find_opt t.transactions tx_id with
                    | Some (tx : transaction_row) -> tx.timestamp
                    | None -> row.asof);
                  h_caller_identity = caller_identity;
                  h_provenance_class = row.provenance_class;
                  h_asof = row.asof;
                  h_valid_until = row.valid_until;
                })
              rows)
      attrs
  in
  let entries =
    List.sort (fun a b -> compare b.h_transaction_id a.h_transaction_id) entries
  in
  let total = List.length entries in
  if total > max_entries then
    (List.filteri (fun i _ -> i < max_entries) entries, true)
  else (entries, false)

(* [p_provenance_class] rides along so read surfaces can tell whether a
   neighboring value is trusted text; a supersedes/superseded_by value
   without its class would be an unlabeled caller string. *)
type provenance_fact = {
  p_value : Core.value;
  p_transaction_id : int;
  p_provenance_class : Core.provenance_class;
}

(* [provenance_view] (not plain [provenance]): the query-view record
   get_provenance returns, sibling of [fact_view]; the bare name
   would collide with Core.provenance, the per-fact provenance TERM. *)
type provenance_view = {
  caller_identity : string;
  timestamp : float;
  transaction_id : int;
  provenance_class : Core.provenance_class;
  asof : float;
  valid_until : float option;
  quote : string option;
      (* the span that justified an llm_extracted value; None on pre-persistence facts *)
  source_text : string option; (* the transaction's shared observation text *)
  supersedes : provenance_fact option;
  superseded_by : provenance_fact option;
}

let get_provenance (t : t) ~(entity : string) ~(attribute : string)
    ~(transaction_id : int option) : provenance_view option =
  match Hashtbl.find_opt t.facts (entity, attribute) with
  | None -> None
  | Some rows -> (
      let rows = List.sort (fun (a, _) (b, _) -> compare b a) rows in
      let target_tx =
        Option.value transaction_id
          ~default:(match rows with (tx, _) :: _ -> tx | [] -> -1)
      in
      match List.find_opt (fun (tx, _) -> tx = target_tx) rows with
      | None -> None
      | Some (tx_id, row) ->
          (* A fact row without its transaction row would be an internal
             invariant break; degrade to the same row-level fallbacks
             make_fact_view/get_history use rather than raising
             Not_found out of a query API. *)
          let tx_caller_identity, tx_timestamp, tx_source_text =
            match Hashtbl.find_opt t.transactions tx_id with
            | Some (tx : transaction_row) ->
                (tx.caller_identity, tx.timestamp, tx.source_text)
            | None -> (row.asserted_by, row.asof, None)
          in
          let older = List.filter (fun (i, _) -> i < tx_id) rows in
          let newer = List.filter (fun (i, _) -> i > tx_id) rows in
          let pf ((i, r) : int * fact_row) =
            {
              p_value = r.value;
              p_transaction_id = i;
              p_provenance_class = r.provenance_class;
            }
          in
          let supersedes =
            match older with entry :: _ -> Some (pf entry) | [] -> None
          in
          let superseded_by =
            match List.sort (fun (a, _) (b, _) -> compare a b) newer with
            | entry :: _ -> Some (pf entry)
            | [] -> None
          in
          Some
            {
              caller_identity = tx_caller_identity;
              timestamp = tx_timestamp;
              transaction_id = tx_id;
              provenance_class = row.provenance_class;
              asof = row.asof;
              valid_until = row.valid_until;
              quote = row.quote;
              source_text = tx_source_text;
              supersedes;
              superseded_by;
            })

(* Values match by meaning, not representation: "100" and
   "100.00" are the same number, and structural (=) on the decimal
   representation says otherwise. Non-Num pairs keep structural
   equality; cross-kind pairs never match. *)
let value_equal (a : Core.value) (b : Core.value) : bool =
  match (a, b) with
  | Core.Num x, Core.Num y -> Core.decimal_compare x y = 0
  | _ -> a = b

let find_entities (t : t) ~(entity_prefix : string option)
    ~(attribute : string option) ~(attribute_value : Core.value option)
    ~(max_results : int) : string list * bool =
  let matches_prefix e =
    match entity_prefix with
    | Some p ->
        String.length e >= String.length p
        && String.sub e 0 (String.length p) = p
    | None -> true
  in
  (* The wire can only carry a fractional number as a decimal string, so
     coerce the wanted value to the filtered attribute's declared kind
     exactly as assert does; otherwise Str "3.5" could never match the
     Num the store coerced at assert time. *)
  let attribute_value =
    match (attribute, attribute_value) with
    | Some a, Some v ->
        Some
          (match Hashtbl.find_opt t.schema a with
          | Some entry -> coerce_to_kind entry v
          | None -> v)
    | _, v -> v
  in
  let current_value e a =
    Option.map
      (fun ((_, row) : int * fact_row) -> row.value)
      (latest_at_or_before t e a (t.next_tx_id - 1))
  in
  let matches_attribute e =
    match attribute with
    | None -> true
    | Some a -> (
        match current_value e a with
        | None -> false
        | Some v -> (
            match attribute_value with
            | None -> true
            | Some want -> value_equal v want))
  in
  (* One pass over the entity index: keys are already distinct, so no
     dedup at all (a whole-fact-table fold deduping via List.mem is
     O(n^2), a measured 3.2s at 20k entities). No early exit: results
     are the lexicographically-first max_results, and a hash fold's
     order is arbitrary, so every match must be seen before sorting. *)
  let filtered =
    Hashtbl.fold
      (fun e _ acc ->
        if matches_prefix e && matches_attribute e then e :: acc else acc)
      t.entity_index []
  in
  let filtered = List.sort compare filtered in
  let total = List.length filtered in
  if total > max_results then
    (List.filteri (fun i _ -> i < max_results) filtered, true)
  else (filtered, false)

type schema_view_entry = {
  sv_attribute : string;
  sv_value_kind : value_kind;
  sv_allowed_values : string list option;
  sv_unit : string option;
  sv_max_provenance_class : Core.provenance_class option;
}

let describe_schema (t : t) ~(attribute : string option)
    ~(caller_identity : string) :
    schema_view_entry list * string * Core.provenance_class option =
  let entries =
    Hashtbl.fold
      (fun _ (e : attribute_schema_entry) acc ->
        match attribute with
        | Some a when a <> e.attribute -> acc
        | _ ->
            {
              sv_attribute = e.attribute;
              sv_value_kind = e.value_kind;
              sv_allowed_values = e.allowed_values;
              sv_unit = e.unit_;
              sv_max_provenance_class = e.max_provenance_class;
            }
            :: acc)
      t.schema []
  in
  ( List.sort (fun a b -> compare a.sv_attribute b.sv_attribute) entries,
    t.schema_version,
    Hashtbl.find_opt t.channels caller_identity )

(* --- read-side grounding bridge --------------------------------------

   The store's validation (ceilings, spans, kinds) runs at assert time
   on fact_rows; Decide's gate runs on Core.current_fact. This function
   is the only connection between them: without it a decide surface
   would ground caller-supplied JSON with caller-DECLARED provenance,
   and the carefully stored effective class would never flow into a
   verdict. Here the committed row (its EFFECTIVE provenance class, the
   committing caller, and the commit timestamp) is re-presented through
   Core.ground/Core.is_current, so the evidence Decide sees is typed,
   currency-checked at [at], and carries the provenance the STORE
   recorded, never what a read-time caller declares. Plain [ground] is
   sound here: every argument is copied verbatim from a committed row
   inside this module (fields private, no read-time input touches
   them), and [ground]'s checks are a subset of assert-time validation
   except the empty-Str residue surfaced as [Gap_ungroundable]. *)

type gap =
  | Gap_absent
  | Gap_stale of { valid_until : float }
  | Gap_not_yet_effective of { asof : float }
  | Gap_conflicting of { transaction_id : int; values : Core.value list }
  | Gap_ungroundable of { reason : string }

type cited_fact = { cf_fact : Core.current_fact; cf_transaction_id : int }

let latest_transaction_id (t : t) : int = t.next_tx_id - 1

let evidence_for ?as_of_transaction (t : t) ~(entity : string)
    ~(attribute : string) ~(at : float) : (cited_fact list, gap) result =
  (* [as_of_transaction] pins the evidence to the store state as of that
     transaction (the same max_tx bound get_as_of/state_at use), so a
     verdict can be re-derived against the exact state that produced
     it. Default is head. Range
     validation (a pin beyond head) is the caller's job, mirroring
     get_as_of; an over-head pin here just behaves like head. *)
  let max_tx = Option.value as_of_transaction ~default:(t.next_tx_id - 1) in
  match latest_at_or_before t entity attribute max_tx with
  | None -> Error Gap_absent
  | Some (tx_id, row) -> (
      (* Conflict = 2+ distinct values committed for this key by the
         WINNING transaction. DEFENSIVE: assert_facts rejects a batch
         naming one key twice, so this arm is reachable only from rows
         replayed out of a log written before that rule.
         Filter by tx_id, never by position: within a transaction the
         prepend order is reversed, so position means nothing. *)
      let winning_rows =
        match Hashtbl.find_opt t.facts (entity, attribute) with
        | None -> [ row ]
        | Some rows ->
            List.filter_map
              (fun (tx, r) -> if tx = tx_id then Some r else None)
              rows
      in
      let distinct_values =
        List.fold_left
          (fun acc (r : fact_row) ->
            if List.exists (value_equal r.value) acc then acc
            else r.value :: acc)
          [] winning_rows
      in
      match distinct_values with
      | [] | [ _ ] -> (
          let tx = Hashtbl.find_opt t.transactions tx_id in
          let provenance =
            Core.
              {
                asserted_by = row.asserted_by;
                asserted_at =
                  (match tx with Some tx -> tx.timestamp | None -> row.asof);
                provenance_class = row.provenance_class;
              }
          in
          let validity =
            Core.{ asof = row.asof; valid_until = row.valid_until }
          in
          match
            Core.ground
              (Core.raw ~entity ~attribute ~value:(Some row.value))
              provenance validity
          with
          | Error (Core.Missing_field f) ->
              (* DEFENSIVE: an empty Str (the one stored shape
                 [ground] rejects) is refused at assert
                 (Empty_string_value), so this arm is reachable only
                 from rows replayed out of a log written before that
                 rule. Treated as stuck-pending-review: the assembly
                 layer's stop-work gate turns this into Cannot_evaluate,
                 never a verdict from thin air. Unparseable stored
                 values are NOT reachable here: replay fails the whole
                 open on one, and live commits store an already-typed
                 Core.value. *)
              Error
                (Gap_ungroundable
                   { reason = Printf.sprintf "stored %s is empty" f })
          | Ok fact -> (
              match Core.is_current fact at with
              | Error (Core.Stale_since vu) ->
                  Error (Gap_stale { valid_until = vu })
              | Error (Core.Not_yet_effective_until asof) ->
                  Error (Gap_not_yet_effective { asof })
              | Ok current ->
                  Ok [ { cf_fact = current; cf_transaction_id = tx_id } ]))
      | values ->
          Error
            (Gap_conflicting
               { transaction_id = tx_id; values = List.rev values }))
