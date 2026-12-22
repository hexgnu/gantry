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
| `streams` | yes | Per-stream mapping; a stream with no mapping is a hard error, never a silent drop |

Per stream: `entity_key` (record property whose value becomes the entity id;
for tap-onevizion use `TRACKOR_ID`, the stable key property), optional
`asof_property` (ISO-8601 property converted to epoch-seconds `asof`),
optional `properties` allowlist (default: every scalar schema property except
key properties, `entity_key`, and `asof_property`). Nulls and empty strings
are skipped. `asof_property` is strictly opt-in: do not point it at a
replication key unless that key truly means last-modified (OneVizion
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
  durable, literally.
- One record is one `assert_facts` transaction with a deterministic
  idempotency key, so re-running the same tap output replays the original
  acks: zero new transactions.
- Startup validates the mapping against `describe_schema` (unknown
  attributes, unregistered/low-trust channel) and fails listing every gap.
- Any other gantry rejection is fatal with the record named: fail-closed,
  nonzero exit, no silent drops.

Deletions are not propagated: facts are append-only, so a trackor deleted
upstream keeps its last facts current forever. `ACTIVATE_VERSION` (Singer's
full-table deletion signal) is acknowledged on stderr and ignored.
Tombstoning deleted entities is a designed-but-unbuilt option.

Throughput is fsync-bound at roughly 200 records/sec on spinning-adjacent
storage, so a large full-table sweep takes minutes. There is no batching
knob: buffering records in the target measured zero throughput gain (the
wire is one fsynced `assert_facts` call per record regardless) and only
widened the crash blast-radius, so the knob was removed; real batching is a
gantry-side group-commit design task.

Gantry's idempotency table holds 100k keys per log lifetime and ingest mints
a new key per changed record. When the ceiling hits, the run fails with
`idempotency_table_full` and the operator rotates/compacts the log: the
interim runbook until key eviction lands.

Numeric values carry at most 9 fractional digits: a number-kinded gantry
attribute accepts a decimal string, and a more-precise value is rejected
fail-closed as `value_kind_mismatch`, never truncated, so a tap emitting a
10th fractional digit stops the run instead of silently losing precision.
The tap-side `singer.decimal` string mapping is the upstream half of this
guarantee: it keeps the value a wire-exact decimal string from the source
API all the way to gantry.

## Develop

```sh
uv sync && uv run pytest
```
