# ADR-0025: Factlog Storage Scaling Path: Streaming Embedded Index

## Status
Proposed

## Context

The factlog today is a JSONL append-only log replayed in full into
in-process hashtables at `Factlog.open_`. That is the right shape at
current scale, but both open cost and resident memory grow linearly
with log length, forever, because the log is never compacted (it is the
audit artifact and must not be).

Task #62 spiked the decided design before any migration work:

**The JSONL log stays the canonical truth.** An embedded database is a
disposable MATERIALIZED INDEX, streamed from the log, with a persisted
high-water mark (last indexed `tx_id` plus the log byte offset after
that line). `open_` becomes: open the index, read the mark, replay only
the log lines above it. The index can be deleted at any time and
rebuilt from the log; deleting it loses nothing but time.

## Decision

Adopt the streaming-index design with SQLite as the engine, behind the
existing `factlog.mli` surface, when a trigger condition below is hit.
Semantics do not move: validation, provenance ceilings, idempotency,
and corruption checks stay in `lib/factlog`; the index only answers
"current rows below the mark" faster than a full replay.

### Design

- One SQLite file next to the log. Tables: `facts(entity, attribute,
  tx_id, kind, value, provenance_class, asof, valid_until, quote)` with
  an index on `(entity, attribute, tx_id DESC)`; `tx(tx_id, timestamp,
  caller_identity)`; `entities(entity)` WITHOUT ROWID for prefix scans;
  `watermark(id=1, last_tx_id, byte_offset)` as the one-row high-water
  mark.
- Streaming: read the log from `byte_offset`, insert batch-wise, one
  SQLite transaction per N lines (spike used 5000), watermark row
  updated inside each batch so a crash mid-build resumes from the mark
  instead of restarting.
- `journal_mode=WAL`, `synchronous=NORMAL`. Durability lives in the
  JSONL log (every commit fsyncs, unchanged); the index may lose its
  last batch on power cut and simply re-streams it.

### Measured numbers

Spike: `bin/spike/index_spike.ml` (`dune exec bin/spike/index_spike.exe`),
synthetic log mirroring `transaction_line_to_json` field-for-field:
200,000 transactions, 50,000 entities, 1-3 facts/tx (~400k fact rows),
89.2 MB log. Linux 6.19, OCaml 5.3.0, sqlite3-ocaml 5.4.2. Two runs,
numbers stable to ~5%.

| measurement | value |
|---|---|
| (a) cold open, full JSONL replay into hashtables (today's shape) | 1.61 s |
| (a') replayed store heap | 142.0 MB |
| (b) open via index, empty tail | 0.0003 s |
| (c) open via index, 1000-line tail | 0.022 s |
| (d) point query (entity, attribute) current value, index | 5.4 us |
| (d') same query, in-memory hashtable | 0.54 us |
| (e) `find_entities` prefix scan, index (`entities` range scan) | 13.3 us |
| (e') same scan, hashtable fold + sort (today's shape) | 1658 us |
| (f) index build from scratch | 3.04 s |
| (g) index size vs log size | 51.6 MB vs 89.2 MB (0.58x) |

Reading: open drops from O(log) seconds to effectively zero plus ~22 us
per tail line. Point queries get 10x slower (5.4 us vs 0.5 us), which
is noise at MCP-call granularity. Prefix scans get 125x faster because
today's `find_entities` folds the whole entity index per call. The
index costs 0.58x the log in disk and near-zero heap, versus 142 MB of
resident hashtables at this scale. Build from scratch is ~2x one cold
open, paid once, resumable.

### Engine choice: sqlite3 (binding-maturity evidence)

Checked in this repo's local switch (OCaml 5.3.0), December 2026:

| binding | opam version | installs here | upstream activity |
|---|---|---|---|
| sqlite3 (sqlite3-ocaml, Mottl) | 5.4.2 | yes, clean | release Aug 2026, active |
| lmdb (Drup/ocaml-lmdb) | 1.1.3 | no: needs system `lmdb-devel` (root) | release Aug 2026, pushed Dec 2026, active |
| orocksdb (ctypes) | 0.4.0 | no: needs system RocksDB (root) | last release Jun 2018, last push Jun 2019, dead |

sqlite3 wins on all axes that matter here: the only binding that
installs without root in this environment, the most mature (26 releases,
active maintainer), one file, zero server. lmdb is a healthy second if
a system package ever becomes acceptable, but it offers no feature this
design needs that SQLite lacks. orocksdb is disqualified on maintenance
alone. No second harness was run; both alternates failed the install
gate, which is itself the finding.

### Trigger conditions for adopting

Do not migrate yet. Adopt when either holds in a real deployment:

- `open_` exceeds 5 s (extrapolating (a): roughly 600k transactions /
  270 MB of log), or
- replayed store RSS exceeds 1 GB (roughly 1.4M transactions at the
  spike's fact shape).

Until then the hashtable replay is simpler and strictly fewer moving
parts.

### Interface sketch for the real migration

The seam already exists: `apply_transaction` in `lib/factlog/factlog.ml`
is the single function that folds a committed transaction into the
in-memory tables, called from exactly two places (fresh commit in
`assert_facts`, and replay in `open_`). The migration introduces an
index sink consulted at those same two points:

```ocaml
module Index_sink : sig
  type t
  val open_ : index_path:string -> t
  val watermark : t -> int                       (* last indexed tx_id *)
  val byte_offset : t -> int                     (* resume point in the log *)
  val apply : t -> tx_id:int -> transaction_row
            -> (string * string * fact_row) list -> unit
  val flush : t -> byte_offset:int -> unit       (* commit batch + move mark *)
  val close : t -> unit
end
```

- `open_`: open the sink, seek the log to `byte_offset`, replay only
  the tail through the existing `parse_and_apply_line` path, teeing
  each line into `Index_sink.apply`.
- `assert_facts`: after the log line is fsynced (unchanged), tee the
  committed transaction into `Index_sink.apply`. Index write failure is
  non-fatal: log a warning, mark the index stale, rebuild on next open.
- Queries (`state_at`, `find_entities`, ...) move behind the sink only
  in a second step, if the heap trigger fires; the first step can keep
  hashtables for reads and use the index purely to kill open cost.

## Non-goals

- **The index is never the audit artifact.** Replay, corruption checks,
  duplicate-tx detection, and timestamp monotonicity are judged against
  the JSONL log only. Anything the index says that the log does not is
  a bug in the index, resolved by deleting and rebuilding it.
- **No multi-writer.** One process owns the log and its index, same as
  today. If gantry ever needs concurrent writers, shared caches, or
  cross-node time-travel queries, that is the XTDB-shaped step: a real
  document/temporal store with its own transaction log, which would
  replace this design rather than extend it. That decision gets its own
  ADR with its own triggers; nothing here forecloses it, because the
  JSONL log remains the migration source either way.

## Consequences

- One new opam dependency (`sqlite3`, pulls `conf-sqlite3`) when the
  migration lands; none today. The spike installed `sqlite3.5.4.2` into
  the local switch; reversible with `opam remove sqlite3`.
- `mise.toml`'s setup task must add `opam install sqlite3` when (and
  only when) the migration lands.
- The index file is cache-class state: never committed, never backed
  up, safe to `rm`.
