# ADR-0022: Rule-Set Versioning and Deterministic-Replay Semantics

## Status
Accepted

Implementation status (2026-12-21): content-hash version identity is
unimplemented. `Decide.evaluate` takes `rule_set_version` as a free-form
string label that is echoed into the verdict, not derived from compiled
IR (no compiled IR exists yet — `lib/lang` is a stub), and no
hash-keyed store of structural-soundness results exists. What IS
implemented from this ADR: exact-decimal arithmetic (`Core.decimal`,
mantissa/scale, never float) in the one replay-sensitive comparison.

## Context
[ADR-0012](0012-drop-prove-lean4-stage.md) named "deterministic replay"
(re-execute against the same facts and rule-set version, get an
identical decision) as the actual differentiator replacing the dropped
Prove certificate, and used the phrase "bit-identical re-execution." Per
this session's ADR audit (gap analysis, Part 2 #5), neither "rule-set
version" nor "bit-identical" was ever defined — not what a version is,
not how it's stored, not what "bit-identical" means across an OCaml
toolchain upgrade (which can change floating-point rounding, hash-table
iteration order, etc. — things that are real at the bytes level and
irrelevant to whether a decision is trustworthy).

"Bit-identical" over-claims. The guarantee a reviewer actually needs is
narrower and more defensible: **given the same grounded facts and the
same rule-set version, the decision — which row fired, what output
value(s) it produced, and the structural-soundness verdict — is
identical**, regardless of which conforming implementation or toolchain
version produced it. That's a specification-level guarantee (same
semantics, same output), not a claim about OCaml's internal heap
representation being byte-for-byte identical across compiler versions.

## Decision
**Rule-set version identity**: a content hash (SHA-256) of the *compiled*
IR for a `policy`/`decision` block — the post-`gantry-lang`-lowering
form, not the raw GSL source text. Hashing the compiled form, not the
source, means whitespace/comment/formatting changes in GSL don't change
the version (nothing observable changed), while any change to the
decision table's actual rows, hit policy, or referenced fact/rule
definitions does (something observable could have changed). A
human-readable label (e.g. a semver-style tag) MAY be attached for
communication purposes but is never the identity — two rule sets with
the same hash are the same version regardless of what labels either was
given; two with different hashes are different versions even if a human
forgot to bump a label.

**Storage**: a rule-set version's compiled IR, its structural-soundness
check result (ADR-0017/0012: exhaustive/non-overlapping/non-
contradictory, or the counterexample if it failed), and the check's
timestamp are stored together, keyed by the content hash, append-only
(new compiled IR → new hash → new row; never overwritten, same
immutability discipline as a `Fact`, spec 001). `decide()`'s contract
(ADR-0019) looks up this stored result by hash rather than re-running the
check per call.

**Replay guarantee, precisely stated**: for a given `(grounded fact set,
rule-set version hash)` pair, `decide()` MUST produce the same row
firing(s) and output value(s) every time, on any conforming
implementation, regardless of host toolchain version — this is what
ADR-0012's "deterministic replay" and "bit-identical" claims actually
mean, and this ADR narrows "bit-identical" to this decision-output-level
guarantee rather than a byte-level one. This is achievable because the
IR's arithmetic sorts (`Int`, `Decimal`) are specified as exact
(fixed-point/rational), not floating-point — a decision that is
guaranteed is only guaranteed if the arithmetic underneath it can't drift
by toolchain or platform. If a future IR change introduces any
floating-point sort, this guarantee must be re-examined for that sort
specifically.

## Consequences
- `docs/spec/pipeline-spec.md` and ADR-0012 should be read with
  "bit-identical" meaning what this ADR specifies, not a literal
  byte-level claim — no further edit required to either, but future
  readers should be pointed here, not left to over-interpret ADR-0012's
  original phrasing.
- `gantry-core`'s IR must guarantee its arithmetic sorts stay exact
  (no floats) for this replay guarantee to hold — a real constraint on
  future IR extensions, not just documentation.
- The structural-soundness check (ADR-0017) becomes cacheable per
  rule-set-version hash rather than something re-run on every decision,
  which is also a real performance property, not just a correctness one.
- A rule-set version is immutable once hashed — "editing" a decision
  table produces a new version (new hash), never an in-place change to an
  existing one, mirroring the Fact immutability discipline this project
  already committed to elsewhere (spec 001, ADR-0014).
