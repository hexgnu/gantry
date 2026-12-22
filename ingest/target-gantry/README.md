# target-gantry

[Singer](https://www.singer.io/) target that loads tap output into gantry's
fact log, over `bin/mcp`'s one-JSON-per-line wire
(`specs/001-fact-grounding-log/contracts/mcp-wire.md`). Pure stdlib; the
target is the operator-configured transport, so it sets `caller_identity`
itself from config (the same doctrine as the MCP shim's
`GANTRY_CALLER_IDENTITY`; see the root README's environment-variable table).

```sh
tap-onevizion --config tap.json | target-gantry --config gantry.json
```

## Config (`config.json`; see `config.sample.json`)

| Key | Required | Description |
|---|---|---|
| `gantry_bin` | yes | Path to the `bin/mcp` executable (`_build/default/bin/mcp/main.exe`) |
| `gantry_log` | yes | Fact log path, passed to the child as `GANTRY_FACTLOG_LOG` |
| `gantry_schema` | yes | Attribute-schema JSON path, passed as `GANTRY_FACTLOG_SCHEMA` |
| `caller_identity` | yes | Registered caller channel every fact is asserted under |
| `provenance_class` | no | Declared class for every fact, default `attested` |
| `records_per_transaction` | no | Records sharing one `assert_facts` transaction, integer >= 1, default `1` (see Batching) |
| `streams` | yes | Per-stream mapping; a stream with no mapping is a hard error, never a silent drop |

Per stream: `entity_key` (record property whose value becomes the entity id;
for tap-onevizion use `TRACKOR_ID`, the stable key property), optional
`asof_property` (ISO-8601 property converted to epoch-seconds `asof`),
optional `properties` allowlist (default: every scalar schema property except
key properties, `entity_key`, and `asof_property`), optional
`tombstone_attribute` (boolean gantry attribute; see Tombstoning). Nulls and
empty strings are skipped. `asof_property` is strictly opt-in: do not point
it at a replication key unless that key truly means last-modified (OneVizion
replication keys are often business dates); unset, gantry records assertion
time, which is the honest default.

## Entity ids

The entity id is `<stream lowercased>` + `:` + `<entity_key value>`. `:` is
the delimiter and is reserved: a stream name or a key value whose string form
contains `:` is rejected fail-closed with the offender named, never escaped,
so two different (stream, key) pairs can never collide into one entity. Key
values are stringified via `str()`: an integer `7` and the string `"7"` form
the same entity (`job:7`), but an upstream type flip to `"07"` forms a
different one. Keeping the key's string form stable across syncs is an
upstream-contract expectation on the tap.

## Guarantees and limits

- A STATE line is echoed to stdout only after every record before it was
  acked by `bin/mcp`, which fsyncs before acking: an echoed STATE means
  durable, literally. Pending batches are flushed before the echo.
- A batch of records (one at the default) is one `assert_facts` transaction
  with a deterministic idempotency key, so re-running the same tap output
  replays the original acks: zero new transactions.
- Startup validates the mapping against `describe_schema` (unknown
  attributes, non-boolean `tombstone_attribute`, unregistered/low-trust
  channel) and fails listing every gap.
- Any other gantry rejection is fatal with the record (or batch) named:
  fail-closed, nonzero exit, no silent drops.

Ingest mints a new idempotency key per changed batch (per record at the
default). Gantry evicts keys older than its 7-day replay window
automatically, so re-runs replay within the window and the table never
fills under ordinary use; `idempotency_table_full` now means more than a
million keys within one window, which is an overload, not a lifetime
ceiling.

Numeric values carry at most 9 fractional digits: a number-kinded gantry
attribute accepts a decimal string, and a more-precise value is rejected
fail-closed as `value_kind_mismatch`, never truncated, so a tap emitting a
10th fractional digit stops the run instead of silently losing precision.
The tap-side `singer.decimal` string mapping is the upstream half of this
guarantee: it keeps the value a wire-exact decimal string from the source
API all the way to gantry.

## Batching (`records_per_transaction`)

`records_per_transaction: N` buffers mapped records and commits N of them as
ONE `assert_facts` transaction: one fsync per batch instead of per record.
Flushes happen when the buffer is full, before a STATE echo, on
`ACTIVATE_VERSION` (before the tombstone diff), and at EOF. Measured on
disk-backed btrfs (real fsync): 192 records/sec at 1 vs ~10,800-14,400 at
100, a 56-75x gain.

Trade-offs, stated plainly:

- A batch shares one transaction id, so a time-travel read sees whole
  batches, and one bad record rejects the WHOLE batch's transaction: the run
  fails naming the batch and nothing in it commits.
- One idempotency key covers the whole batch: a rerun with byte-identical
  input replays; a rerun with any record fixed is a fresh key and commits the
  corrected batch exactly once.
- Supersession per (entity, attribute) is unaffected. A record for an entity
  already in the buffer force-flushes first (gantry rejects a duplicate
  (entity, attribute) within one transaction), so re-emits inside the window
  become ordered transactions.
- At the default of 1 the wire is byte-identical to the pre-batching target,
  idempotency keys included, so existing logs keep replaying.

## Tombstoning (`tombstone_attribute`)

Without it, deletions are not propagated: facts are append-only, so a
trackor deleted upstream keeps its last facts current forever, and
`ACTIVATE_VERSION` (Singer's full-table deletion signal) is acknowledged on
stderr and ignored.

With `tombstone_attribute` set on a stream (a boolean attribute in gantry's
schema, validated at startup), the target tracks the entity ids seen during
the sweep. On `ACTIVATE_VERSION` it flushes the pending batch, asks
`find_entities` for every known entity of the stream (and, in a second
filtered pass, for those whose current tombstone is true), then:

- Entities known to gantry but absent from the sweep and not already
  tombstoned get one additional fact `{tombstone_attribute: true}`, asserted
  in the same channel with an idempotency key derived from the sweep's
  version, so re-running the same sweep replays instead of re-minting.
- Entities seen in the sweep whose current tombstone is true (rare: only
  previously-tombstoned entities that reappeared) are confirmed with one
  `get_current` read each and get `{tombstone_attribute: false}`.

Tombstoned entities keep all their facts; the tombstone is an additional
current fact a verdict rule can gate on. A reappearing entity gets its facts
re-asserted by the sweep naturally and its tombstone superseded to false at
the version close.

Limitation: `find_entities` answers at most 1000 entities. If the response
is truncated the run fails loudly and writes no tombstones, because a
partial diff would tombstone live entities: tombstoning is fail-closed and
limited to streams under 1000 entities.

## Develop

```sh
uv sync && uv run pytest
```
