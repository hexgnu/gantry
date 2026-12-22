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
| `batch_size` | no | Records buffered before flushing, default 100 |
| `streams` | yes | Per-stream mapping; a stream with no mapping is a hard error, never a silent drop |

Per stream: `entity_key` (record property whose value becomes the entity id,
as `<stream lowercased>:<value>`; for tap-onevizion use `TRACKOR_ID`, the
stable key property), optional `asof_property` (ISO-8601 property converted
to epoch-seconds `asof`), optional `properties` allowlist (default: every
scalar schema property except key properties, `entity_key`, and
`asof_property`). Nulls and empty strings are skipped. `asof_property` is
strictly opt-in: do not point it at a replication key unless that key truly
means last-modified (OneVizion replication keys are often business dates);
unset, gantry records assertion time, which is the honest default.

Numeric properties (`config.sample.json` has no comment syntax, so read this
before pointing a mapping at a number column): a number-kinded gantry
attribute accepts a decimal string with at most 9 fractional digits. A
more-precise value is rejected fail-closed as `value_kind_mismatch`, never
truncated, so a tap emitting a 10th fractional digit stops the run instead of
silently losing precision. The tap-side `singer.decimal` string mapping is
the upstream half of this guarantee: it keeps the value a wire-exact decimal
string from the source API all the way to gantry.

## Guarantees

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

## Develop

```sh
uv sync && uv run pytest
```
