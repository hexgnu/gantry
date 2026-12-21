# Phase 1 Data Model: Telecom Field Compliance — Grounded Evidence Evaluation

Describes the real types in `lib/core`/`lib/decide` as they exist today, plus the spec-level entities (`Job`, `Compliance Rule Set`) that don't have a corresponding type yet — named as such, not glossed over.

## Entities with real code today

### On-Site Fact (`Core.grounded Core.term`)

A single grounded fact about an entity, per spec.md's Key Entities. Real, abstract (`core.mli`) — constructible only via `Core.ground`.

| Field | Type | Notes |
|---|---|---|
| `entity` | string | Caller-supplied (e.g. a job id). No `Job` type exists yet — see Entities without code below. |
| `attribute` | string | e.g. `measured_clearance_ft`. No attribute schema exists in this feature (that's spec 001's job, not yet built); `decide.ml`'s two requirement kinds each name their own expected attribute directly. |
| `value` | `Core.value` = `Str of string \| Num of Core.decimal \| Bool of bool` | Structured, not a bare string — `Num` is the zero-float exact decimal (research.md). |
| `provenance` | `{ asserted_by : string; asserted_at : float; provenance_class : Measured \| Attested \| Derived \| Llm_extracted }` | Matches ADR-0018 exactly. |
| `validity` | `{ asof : float; valid_until : float option }` | Matches ADR-0018; checked by `is_current`, not by `ground`. |

**Validation rules** (enforced by `Core.ground`, not by convention): `entity`/`attribute` non-empty; `value` is `Some` of a non-empty `Str`, or any `Num`/`Bool` (both of which have no "empty" representation by construction). A `None` value or empty `Str ""` is rejected as `Missing_field "value"`.

**Lifecycle**: `ungrounded term` (via `Core.raw`) → `grounded term` (via `Core.ground`, the only path) → paired with a `proof_of_currency` (via `Core.is_current`, the only path) to become `Decide.evidence`'s element type. No other transitions exist.

### Requirement (`Decide.requirement`)

One specific, citable clause — what `Decide.evaluate` evaluates one of at a time. Real, two kinds today.

| Kind | Fields | Notes |
|---|---|---|
| `Min_clearance` | `clause : string`, `entity : string`, `measured_attribute : string`, `min_feet : Core.decimal` | Numeric-threshold check. `measured_attribute` is parameterized (not hardcoded), consistent with `Required_evidence_present`'s `evidence_kind` — a prior revision hardcoded `"measured_clearance_ft"` directly in `evaluate`, inconsistent with its sibling; fixed this session. |
| `Required_evidence_present` | `clause : string`, `entity : string`, `evidence_kind : string` | Boolean-presence check. |

`Decide.requirement_kind : requirement -> string` is the exhaustive-checked (compiler-enforced) source of truth for the kind-string literal, so a caller (e.g. `bin/decide`'s JSON decoder) has one canonical place to read it from rather than re-typing `"min_clearance"` independently. This protects the encode direction only — see Known Gaps in plan.md for why the JSON decode direction (string → variant) can't be made exhaustive-checked the same way.

**Validation rules**: both kinds require non-empty `clause`/`entity`, enforced by `bin/decide`'s decoder (`require_string`), not by `decide.ml` itself — `Decide.evaluate` trusts its `requirement` argument's fields are well-formed, since OCaml's type system already guarantees every field is present and correctly-kinded by construction; only string *content* (empty string, garbage) needs a decode-time check, and that check lives at the one boundary where untrusted text becomes a `requirement` value.

### Evidence (`Decide.evidence`)

`(Core.grounded Core.term * Core.proof_of_currency) list` — the complete set of grounded, currency-checked facts `Decide.evaluate` is given for one call. Not a `Job`'s full fact history (see Entities without code) — just whatever the caller assembled for this one evaluation.

**Lookup semantics** (`Decide.find_value`, internal — not exposed in `decide.mli`): scoped by **both** `entity` and `attribute`. Zero matches → `Cannot_evaluate` ("no \<kind\> fact was captured for \<entity\>"). Exactly one match → that value. Two or more matches (conflicting evidence for the same `(entity, attribute)`) → `Cannot_evaluate` ("conflicting \<kind\> facts were captured for \<entity\>"), never "first one wins" — a prior revision matched on `attribute` alone (entity-blind) and took the first list match on conflict; both were real bugs, found and fixed this session via two adversarial regression cases in `bin/spike/decide_demo.ml`.

### Verdict (`Decide.verdict`)

The output of one `evaluate` call. One envelope record wrapping an `outcome` variant, not three separate verdict constructors each repeating the same three fields (a DRY fix this session — the prior shape triplicated `clause`/`rule_set_version`/`evaluated_at` across `Compliant`/`Non_compliant`/`Cannot_evaluate`).

| Field | Type | Notes |
|---|---|---|
| `clause` | string | Always present, in every outcome — FR-001's "never a generic pass/fail with no cited clause." |
| `rule_set_version` | string | Caller-supplied free text today, **not** a content hash (ADR-0022) — see Known Gaps in plan.md; there's no compiled rule content yet to hash. |
| `evaluated_at` | float | The evaluation timestamp (FR-009), used to distinguish a fact-driven diff from an expiry-driven one across two evaluations of the same requirement. |
| `outcome` | `Compliant \| Non_compliant of { reason : string } \| Cannot_evaluate of { reason : string }` | `Compliant` carries no reason (nothing to explain); the other two always do. |

**Validation rules**: `Decide.evaluate` is total over every `(requirement, evidence)` pair — every code path produces a `verdict`, never raises. There is no invalid `verdict` representable by construction, since `outcome`'s two reason-carrying constructors require a `reason` string at the type level.

**Known representational gap** (see plan.md): `verdict` is a plain record, not phantom-typed as `DecideApproved` (ADR-0019) — nothing at the type level distinguishes a `verdict` that came from a real `evaluate` call from a hand-constructed one with the same shape. This is the same category of gap `core.mli` already closed for `Fact`/`proof_of_currency`, not yet closed here, because the phase doesn't exist in `lib/core` yet (see plan.md's Constitution Check on ADR-0019).

## Entities without code yet (named, not silently assumed)

### Job

Spec.md's "single field-work engagement... the entity on which grounded facts accumulate over its lifetime." No `Job` type exists anywhere in `lib/`. Today, `entity : string` (a bare, caller-supplied id) stands in for it everywhere — `Decide.requirement`'s `entity` field and `Core.grounded term`'s `entity` field are both just strings, with nothing enforcing that the same string consistently refers to one real job, or that a job's full fact history is discoverable from it. That discoverability is exactly what `specs/001-fact-grounding-log` is for; it doesn't exist as running code yet.

### Compliance Rule Set

Spec.md's "versioned (ADR-0022) Decide-stage decision table... encoding which requirements apply under which fact combinations." No such table exists — `decide.ml`'s two requirement kinds are the entire "rule set" today, compiled into OCaml source rather than loaded as versioned, hashable content. See research.md's "Requirement representation" decision for why this is deliberate for v1, not an oversight.

## Relationships

```
Requirement (1) ──evaluated-against──> (1) Evidence ──produces──> (1) Verdict
Evidence (0..N) ──references──> (1) On-Site Fact   [via entity+attribute lookup]
On-Site Fact (1) ──belongs-to──> (1) Job            [string-id only; no Job type exists]
Requirement (1) ──drawn-from──> (1) Compliance Rule Set  [no Rule Set type exists; requirement IS the content today]
```
