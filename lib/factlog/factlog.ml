(* EAVT fact store (spec 001-fact-grounding-log). See factlog.mli for
   the public contract and why [t]/[fact] are abstract. Storage: two
   in-memory tables (Fact index, Transaction log) per data-model.md's
   Storage engine decision -- no embedded KV library, durable via a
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

type fact_row = {
  value : Core.value;
  provenance_class : Core.provenance_class;
  asserted_by : string;
  asof : float;
  valid_until : float option;
}

type transaction_row = { timestamp : float; caller_identity : string }

type assert_ok = { transaction_id : int; timestamp : float; facts : asserted_fact list }
and asserted_fact = { af_entity : string; af_attribute : string; af_effective_provenance_class : Core.provenance_class }

type t = {
  facts : (string * string, (int * fact_row) list) Hashtbl.t; (* (entity,attribute) -> newest-first *)
  transactions : (int, transaction_row) Hashtbl.t;
  mutable next_tx_id : int;
  schema : (string, attribute_schema_entry) Hashtbl.t;
  channels : (string, Core.provenance_class) Hashtbl.t;
  idempotency : (string, assert_ok) Hashtbl.t;
  schema_version : string;
  mutable log_oc : out_channel;
}

(* --- small, zero-dependency helpers --- *)

let contains_substring ~needle haystack =
  let nlen = String.length needle and hlen = String.length haystack in
  if nlen = 0 then true
  else if nlen > hlen then false
  else
    let rec loop i = if i + nlen > hlen then false else if String.sub haystack i nlen = needle then true else loop (i + 1) in
    loop 0

let pc_rank = function Core.Llm_extracted -> 0 | Core.Derived -> 1 | Core.Attested -> 2 | Core.Measured -> 3
let pc_min a b = if pc_rank a <= pc_rank b then a else b

let value_kind_tag = function Core.Str _ -> "str" | Core.Num _ -> "num" | Core.Bool _ -> "bool"

let channel_max (t : t) (caller_identity : string) : Core.provenance_class =
  (* An unregistered channel defaults to the lowest-trust class, per
     data-model.md's Caller Channel, not "no ceiling". *)
  Option.value (Hashtbl.find_opt t.channels caller_identity) ~default:Core.Llm_extracted

(* --- log file (de)serialization --- *)

let value_to_json (v : Core.value) : Yojson.Safe.t =
  `Assoc [ ("kind", `String (value_kind_tag v)); ("v", `String (Core.string_of_value v)) ]

let value_of_json (j : Yojson.Safe.t) : Core.value option =
  match j with
  | `Assoc fields -> (
      match (List.assoc_opt "kind" fields, List.assoc_opt "v" fields) with
      | Some (`String kind), Some (`String v) -> (
          match kind with
          | "str" -> Some (Core.Str v)
          | "num" -> Option.map (fun d -> Core.Num d) (Core.decimal_of_string v)
          | "bool" -> ( match v with "true" -> Some (Core.Bool true) | "false" -> Some (Core.Bool false) | _ -> None)
          | _ -> None)
      | _ -> None)
  | _ -> None

let fact_row_to_json ((entity, attribute, row) : string * string * fact_row) : Yojson.Safe.t =
  `Assoc
    [
      ("entity", `String entity);
      ("attribute", `String attribute);
      ("value", value_to_json row.value);
      ("provenance_class", `String (Core.provenance_class_to_string row.provenance_class));
      ("asof", `Float row.asof);
      ("valid_until", match row.valid_until with Some v -> `Float v | None -> `Null);
    ]

let transaction_line_to_json ((tx_id, tx, rows) : int * transaction_row * (string * string * fact_row) list) : Yojson.Safe.t =
  `Assoc
    [
      ("tx_id", `Int tx_id);
      ("timestamp", `Float tx.timestamp);
      ("caller_identity", `String tx.caller_identity);
      ("facts", `List (List.map fact_row_to_json rows));
    ]

(* Insert a committed transaction's rows into the in-memory tables --
   used both for a fresh commit and for replaying the log at [open_];
   never re-validates (replay trusts what was already committed). *)
let apply_transaction (t : t) (tx_id : int) (tx : transaction_row) (rows : (string * string * fact_row) list) : unit =
  Hashtbl.replace t.transactions tx_id tx;
  List.iter
    (fun (entity, attribute, row) ->
      let key = (entity, attribute) in
      let existing = Option.value (Hashtbl.find_opt t.facts key) ~default:[] in
      Hashtbl.replace t.facts key ((tx_id, row) :: existing))
    rows;
  if tx_id >= t.next_tx_id then t.next_tx_id <- tx_id + 1

(* A line that fails to parse, or parses but doesn't match the committed-
   transaction shape, is corrupt durable state -- crash with a specific,
   actionable message (line number + what was wrong) rather than either
   an opaque [Yojson.Json_error] stack trace or (worse) silently
   skipping the line and losing the facts it recorded. *)
let replay_log (t : t) (log_path : string) : unit =
  if Sys.file_exists log_path then begin
    let ic = open_in log_path in
    let line_no = ref 0 in
    let corrupt msg = failwith (Printf.sprintf "%s:%d: corrupt log entry: %s" log_path !line_no msg) in
    (try
       while true do
         let line = input_line ic in
         incr line_no;
         if String.trim line <> "" then begin
           let json = try Yojson.Safe.from_string line with Yojson.Json_error msg -> corrupt msg in
           match json with
           | `Assoc fields -> (
               match
                 ( List.assoc_opt "tx_id" fields,
                   List.assoc_opt "timestamp" fields,
                   List.assoc_opt "caller_identity" fields,
                   List.assoc_opt "facts" fields )
               with
               | Some (`Int tx_id), Some (`Float timestamp), Some (`String caller_identity), Some (`List facts) ->
                   let rows =
                     List.map
                       (fun f ->
                         match f with
                         | `Assoc ff -> (
                             match
                               ( List.assoc_opt "entity" ff,
                                 List.assoc_opt "attribute" ff,
                                 List.assoc_opt "value" ff,
                                 List.assoc_opt "provenance_class" ff,
                                 List.assoc_opt "asof" ff,
                                 List.assoc_opt "valid_until" ff )
                             with
                             | ( Some (`String entity),
                                 Some (`String attribute),
                                 Some vj,
                                 Some (`String pcs),
                                 Some (`Float asof),
                                 Some vu ) -> (
                                 match (value_of_json vj, Core.provenance_class_of_string pcs) with
                                 | Some value, Some provenance_class ->
                                     let valid_until = match vu with `Float f -> Some f | `Null -> None | _ -> corrupt "valid_until must be a float or null" in
                                     (entity, attribute, { value; provenance_class; asserted_by = caller_identity; asof; valid_until })
                                 | None, _ -> corrupt "fact entry has an unparseable value"
                                 | _, None -> corrupt "fact entry has an unrecognized provenance_class")
                             | _ -> corrupt "fact entry is missing a required field")
                         | _ -> corrupt "fact entry must be a JSON object")
                       facts
                   in
                   apply_transaction t tx_id { timestamp; caller_identity } rows
               | _ -> corrupt "transaction line is missing a required field")
           | _ -> corrupt "transaction line must be a JSON object"
         end
       done
     with End_of_file -> ());
    close_in ic
  end

let open_ ~(log_path : string) (cfg : config) : t =
  let t =
    {
      facts = Hashtbl.create 256;
      transactions = Hashtbl.create 256;
      next_tx_id = 1;
      schema = Hashtbl.create 64;
      channels = Hashtbl.create 64;
      idempotency = Hashtbl.create 64;
      schema_version = cfg.schema_version;
      log_oc = stdout (* replaced below *);
    }
  in
  List.iter (fun e -> Hashtbl.replace t.schema e.attribute e) cfg.attributes;
  List.iter (fun (id, pc) -> Hashtbl.replace t.channels id pc) cfg.caller_channels;
  replay_log t log_path;
  t.log_oc <- open_out_gen [ Open_append; Open_creat ] 0o644 log_path;
  (* A second process opening the same log would replay the same
     transactions this one already holds in memory, then both append to
     the same file with interleaved, unordered tx_ids -- an exclusive,
     non-blocking lock over the whole file turns that corruption into an
     immediate, explicit startup failure instead. *)
  (try Unix.lockf (Unix.descr_of_out_channel t.log_oc) Unix.F_TLOCK 0
   with Unix.Unix_error _ -> failwith (Printf.sprintf "%s is already locked by another factlog process" log_path));
  t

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

type assert_error =
  | Missing_entity
  | Missing_attribute
  | Unknown_attribute of { allowed_attributes : string list }
  | Value_kind_mismatch of { expected_value_kind : value_kind }
  | Missing_source_span of { declared : Core.provenance_class; effective : Core.provenance_class }
  | Quote_not_in_source of { declared : Core.provenance_class; effective : Core.provenance_class }
  | Value_not_supported_by_quote of { declared : Core.provenance_class; effective : Core.provenance_class }

(* A validated-but-not-yet-committed fact. [pf_asof] stays an option
   all the way to [commit] rather than being pre-resolved to a sentinel
   float here -- 0.0 is a legitimate Unix-epoch [asof] a caller could
   genuinely send, so collapsing "unset" into 0.0 would silently
   overwrite that caller's real value with [now] at commit time. *)
type pending_fact = {
  pf_value : Core.value;
  pf_provenance_class : Core.provenance_class;
  pf_asof : float option;
  pf_valid_until : float option;
}

let allowed_attributes (t : t) : string list = Hashtbl.fold (fun k _ acc -> k :: acc) t.schema []

let value_matches_kind (entry : attribute_schema_entry) (v : Core.value) : bool =
  match (entry.value_kind, v) with
  | Str_kind, Core.Str _ -> true
  | Num_kind, Core.Num _ -> true
  | Bool_kind, Core.Bool _ -> true
  | Enum_kind, Core.Str s -> ( match entry.allowed_values with Some vs -> List.mem s vs | None -> false)
  | _ -> false

(* Validate one input against schema/channel/source-span rules, WITHOUT
   committing anything -- the caller (assert_fact/assert_facts) decides
   when/whether to commit, which is what makes batch atomicity possible:
   every input in a batch is validated before any of them is written. *)
let validate_one (t : t) ~(caller_max : Core.provenance_class) ~(source_text : string option) (input : assert_input) :
    (pending_fact, assert_error) result =
  if input.entity = "" then Error Missing_entity
  else if input.attribute = "" then Error Missing_attribute
  else
    match Hashtbl.find_opt t.schema input.attribute with
    | None -> Error (Unknown_attribute { allowed_attributes = allowed_attributes t })
    | Some entry ->
        if not (value_matches_kind entry input.value) then Error (Value_kind_mismatch { expected_value_kind = entry.value_kind })
        else
          let attribute_max = Option.value entry.max_provenance_class ~default:Core.Measured in
          let effective = pc_min input.declared_provenance_class (pc_min caller_max attribute_max) in
          let source_span_ok =
            if effective <> Core.Llm_extracted then Ok ()
            else
              match (source_text, input.quote) with
              | None, _ | _, None ->
                  Error (Missing_source_span { declared = input.declared_provenance_class; effective })
              | Some source_text, Some quote ->
                  if not (contains_substring ~needle:quote source_text) then
                    Error (Quote_not_in_source { declared = input.declared_provenance_class; effective })
                  else (
                    match entry.value_kind with
                    | Str_kind -> Ok () (* named limit: doesn't generalize to string-kinded attributes *)
                    | Num_kind | Bool_kind | Enum_kind ->
                        let value_str = Core.string_of_value input.value in
                        if contains_substring ~needle:value_str quote then Ok ()
                        else Error (Value_not_supported_by_quote { declared = input.declared_provenance_class; effective }))
          in
          Result.map
            (fun () -> { pf_value = input.value; pf_provenance_class = effective; pf_asof = input.asof; pf_valid_until = input.valid_until })
            source_span_ok

let commit (t : t) ~(caller_identity : string) ~(now : float) (validated : (string * string * pending_fact) list) : assert_ok =
  let tx_id = t.next_tx_id in
  let rows =
    List.map
      (fun ((e, a, pf) : string * string * pending_fact) ->
        ( e,
          a,
          {
            value = pf.pf_value;
            provenance_class = pf.pf_provenance_class;
            asserted_by = caller_identity;
            asof = Option.value pf.pf_asof ~default:now;
            valid_until = pf.pf_valid_until;
          } ))
      validated
  in
  let tx = { timestamp = now; caller_identity } in
  apply_transaction t tx_id tx rows;
  output_string t.log_oc (Yojson.Safe.to_string (transaction_line_to_json (tx_id, tx, List.map (fun (e, a, r) -> (e, a, r)) rows)));
  output_char t.log_oc '\n';
  flush t.log_oc;
  (* [flush] only moves the OCaml buffer into the OS page cache -- a
     committed transaction is reported to the caller as durable, so it
     must actually survive a crash/power loss before this returns. *)
  Unix.fsync (Unix.descr_of_out_channel t.log_oc);
  {
    transaction_id = tx_id;
    timestamp = tx.timestamp;
    facts = List.map (fun (e, a, r) -> { af_entity = e; af_attribute = a; af_effective_provenance_class = r.provenance_class }) rows;
  }

let assert_facts (t : t) ~(caller_identity : string) ~(idempotency_key : string option) ~(source_text : string option)
    (inputs : assert_input list) : (assert_ok, [ `Missing_caller_identity | `Empty_batch | `Facts of (int * assert_error) list ]) result =
  if caller_identity = "" then Error `Missing_caller_identity
  else if inputs = [] then Error `Empty_batch
  else
    match Option.bind idempotency_key (Hashtbl.find_opt t.idempotency) with
    | Some prior -> Ok prior
    | None ->
        let caller_max = channel_max t caller_identity in
        let results = List.mapi (fun i input -> (i, validate_one t ~caller_max ~source_text input, input)) inputs in
        let errors = List.filter_map (fun (i, r, _) -> match r with Error e -> Some (i, e) | Ok _ -> None) results in
        if errors <> [] then Error (`Facts errors)
        else
          let validated =
            List.map (fun (_, r, input) -> match r with Ok row -> (input.entity, input.attribute, row) | Error _ -> assert false) results
          in
          let now = Unix.gettimeofday () in
          let ok = commit t ~caller_identity ~now validated in
          Option.iter (fun k -> Hashtbl.replace t.idempotency k ok) idempotency_key;
          Ok ok

let assert_fact (t : t) ~(caller_identity : string) ~(idempotency_key : string option) ~(source_text : string option)
    (input : assert_input) : (assert_ok, [ `Missing_caller_identity | `Fact of assert_error ]) result =
  match assert_facts t ~caller_identity ~idempotency_key ~source_text [ input ] with
  | Ok ok -> Ok ok
  | Error `Missing_caller_identity -> Error `Missing_caller_identity
  | Error `Empty_batch -> assert false (* unreachable: we always pass exactly one input *)
  | Error (`Facts [ (_, e) ]) -> Error (`Fact e)
  | Error (`Facts _) -> assert false (* unreachable: exactly one input, at most one error *)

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
  Hashtbl.fold (fun (e, a) _ acc -> if e = entity then a :: acc else acc) t.facts []

let latest_at_or_before (t : t) (entity : string) (attribute : string) (max_tx : int) : (int * fact_row) option =
  match Hashtbl.find_opt t.facts (entity, attribute) with
  | None -> None
  | Some rows -> List.find_opt (fun (tx_id, _) -> tx_id <= max_tx) rows (* rows is newest-first *)

let make_fact_view (t : t) (tx_id : int) (row : fact_row) ~(now : float) : fact_view =
  let timestamp = match Hashtbl.find_opt t.transactions tx_id with Some tx -> tx.timestamp | None -> row.asof in
  {
    value = row.value;
    transaction_id = tx_id;
    timestamp;
    provenance_class = row.provenance_class;
    asof = row.asof;
    valid_until = row.valid_until;
    stale = (match row.valid_until with Some vu -> now > vu | None -> false);
  }

let state_at (t : t) ~(entity : string) ~(attributes : string list option) ~(max_attributes : int option) ~(max_tx : int)
    ~(now : float) : current_state =
  let attrs = Option.value attributes ~default:(entity_attributes t entity) in
  let rows =
    List.filter_map (fun a -> Option.map (fun (tx_id, row) -> (a, make_fact_view t tx_id row ~now)) (latest_at_or_before t entity a max_tx)) attrs
  in
  let rows = List.sort (fun (a, _) (b, _) -> compare a b) rows in
  let total = List.length rows in
  let capped = match max_attributes with Some m when total > m -> List.filteri (fun i _ -> i < m) rows | _ -> rows in
  {
    entity;
    attributes = capped;
    as_of_transaction = max_tx;
    truncated = (match max_attributes with Some m -> total > m | None -> false);
    facts_found = entity_attributes t entity <> [];
  }

let get_current (t : t) ~(entity : string) ~(attributes : string list option) ~(max_attributes : int option) ~(now : float) :
    current_state =
  state_at t ~entity ~attributes ~max_attributes ~max_tx:(t.next_tx_id - 1) ~now

type as_of_error = [ `Both_or_neither_time_and_transaction | `Out_of_range ]

let get_as_of (t : t) ~(entity : string) ~(transaction_id : int option) ~(as_of_time : float option) ~(now : float) :
    (current_state, as_of_error) result =
  match (transaction_id, as_of_time) with
  | Some _, Some _ | None, None -> Error `Both_or_neither_time_and_transaction
  | Some tx, None -> if tx > t.next_tx_id - 1 then Error `Out_of_range else Ok (state_at t ~entity ~attributes:None ~max_attributes:None ~max_tx:tx ~now)
  | None, Some time ->
      if time > now then Error `Out_of_range
      else
        let resolved =
          Hashtbl.fold
            (fun tx_id (tx : transaction_row) acc -> if tx.timestamp <= time && tx_id > acc then tx_id else acc)
            t.transactions 0
        in
        Ok (state_at t ~entity ~attributes:None ~max_attributes:None ~max_tx:resolved ~now)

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

let get_history (t : t) ~(entity : string) ~(attribute : string option) ~(max_entries : int option) : history_entry list * bool =
  let attrs = match attribute with Some a -> [ a ] | None -> entity_attributes t entity in
  let entries =
    List.concat_map
      (fun a ->
        match Hashtbl.find_opt t.facts (entity, a) with
        | None -> []
        | Some rows ->
            List.map
              (fun ((tx_id, row) : int * fact_row) ->
                let caller_identity =
                  match Hashtbl.find_opt t.transactions tx_id with Some (tx : transaction_row) -> tx.caller_identity | None -> ""
                in
                {
                  h_attribute = a;
                  h_value = row.value;
                  h_transaction_id = tx_id;
                  h_timestamp =
                    (match Hashtbl.find_opt t.transactions tx_id with Some (tx : transaction_row) -> tx.timestamp | None -> row.asof);
                  h_caller_identity = caller_identity;
                  h_provenance_class = row.provenance_class;
                  h_asof = row.asof;
                  h_valid_until = row.valid_until;
                })
              rows)
      attrs
  in
  let entries = List.sort (fun a b -> compare b.h_transaction_id a.h_transaction_id) entries in
  let total = List.length entries in
  match max_entries with
  | Some m when total > m -> (List.filteri (fun i _ -> i < m) entries, true)
  | _ -> (entries, false)

type provenance_fact = { p_value : Core.value; p_transaction_id : int }

type provenance = {
  caller_identity : string;
  timestamp : float;
  transaction_id : int;
  provenance_class : Core.provenance_class;
  asof : float;
  valid_until : float option;
  supersedes : provenance_fact option;
  superseded_by : provenance_fact option;
}

let get_provenance (t : t) ~(entity : string) ~(attribute : string) ~(transaction_id : int option) : provenance option =
  match Hashtbl.find_opt t.facts (entity, attribute) with
  | None -> None
  | Some rows -> (
      let rows = List.sort (fun (a, _) (b, _) -> compare b a) rows in
      let target_tx = Option.value transaction_id ~default:(match rows with (tx, _) :: _ -> tx | [] -> -1) in
      match List.find_opt (fun (tx, _) -> tx = target_tx) rows with
      | None -> None
      | Some (tx_id, row) ->
          let tx = Hashtbl.find t.transactions tx_id in
          let older = List.filter (fun (i, _) -> i < tx_id) rows in
          let newer = List.filter (fun (i, _) -> i > tx_id) rows in
          let supersedes = match older with (i, r) :: _ -> Some { p_value = r.value; p_transaction_id = i } | [] -> None in
          let superseded_by =
            match List.sort (fun (a, _) (b, _) -> compare a b) newer with (i, r) :: _ -> Some { p_value = r.value; p_transaction_id = i } | [] -> None
          in
          Some
            {
              caller_identity = tx.caller_identity;
              timestamp = tx.timestamp;
              transaction_id = tx_id;
              provenance_class = row.provenance_class;
              asof = row.asof;
              valid_until = row.valid_until;
              supersedes;
              superseded_by;
            })

let find_entities (t : t) ~(entity_prefix : string option) ~(attribute : string option) ~(attribute_value : Core.value option)
    ~(max_results : int) : string list * bool =
  let all_entities = Hashtbl.fold (fun (e, _) _ acc -> if List.mem e acc then acc else e :: acc) t.facts [] in
  let matches_prefix e = match entity_prefix with Some p -> String.length e >= String.length p && String.sub e 0 (String.length p) = p | None -> true in
  let current_value e a = Option.map (fun ((_, row) : int * fact_row) -> row.value) (latest_at_or_before t e a (t.next_tx_id - 1)) in
  let matches_attribute e =
    match attribute with
    | None -> true
    | Some a -> (
        match current_value e a with
        | None -> false
        | Some v -> ( match attribute_value with None -> true | Some want -> v = want))
  in
  let filtered = List.filter (fun e -> matches_prefix e && matches_attribute e) all_entities in
  let filtered = List.sort compare filtered in
  let total = List.length filtered in
  if total > max_results then (List.filteri (fun i _ -> i < max_results) filtered, true) else (filtered, false)

type schema_view_entry = {
  sv_attribute : string;
  sv_value_kind : value_kind;
  sv_allowed_values : string list option;
  sv_unit : string option;
  sv_max_provenance_class : Core.provenance_class option;
}

let describe_schema (t : t) ~(attribute : string option) ~(caller_identity : string) :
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
  (List.sort (fun a b -> compare a.sv_attribute b.sv_attribute) entries, t.schema_version, Hashtbl.find_opt t.channels caller_identity)
