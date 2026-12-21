# Feature Specification: Fact Grounding Log

**Feature Branch**: `001-fact-grounding-log`

**Created**: 2026-12-08

**Status**: Draft

**Input**: User description: "Ground AI agent claims through an append-only, Datomic-style EAVT (entity-attribute-value-transaction) fact log, exposed as a callable tool interface (e.g. an MCP server with assert_fact / query tools), as Gantry's first buildable slice — scoped to just the fact log + tool surface, not the Infer/Solve/Decide/Prove pipeline. User is a developer building an LLM agent who wants the agent's claims grounded in verifiable, auditable facts rather than floating free in the LLM's context window. The agent asserts facts it gathers or derives; each fact is immutably logged with provenance (source, timestamp, transaction) and never overwritten — a correction is a new fact in a new transaction. Facts can be queried at their current state or 'as of' a prior point in time, and traced back to their origin. Explicitly out of scope: Infer/Solve/Decide/Prove stages, any UI beyond the tool surface, auth/multi-tenancy beyond basic caller-identity-as-provenance, horizontal scaling. Single-node, local-first MVP meant to validate developers want this at all."

## User Scenarios & Testing *(mandatory)*

### User Story 1 - Reconstruct what the agent knew at decision time (Priority: P1)

A developer's LLM agent gathers information while it works and records each piece as a fact (for example, "claim_42 has amount $62,000," "policy_7 is active"). Later — when reviewing a decision the agent made, debugging unexpected behavior, or responding to an audit request — the developer or a reviewer needs to see exactly what the agent believed to be true at the moment it acted, not what's true now (which may have changed since).

**Why this priority**: This is the entire grounding promise. Without the ability to assert facts and faithfully reconstruct a past state, there is no product — every other capability is built on top of this one.

**Independent Test**: Have an agent assert a sequence of facts about an entity across several separate actions over time, then query for the state "as of" an earlier action. The query must return exactly what was true at that moment — including facts later superseded — without needing any other feature to exist.

**Acceptance Scenarios**:

1. **Given** an agent has asserted several facts about an entity across separate actions, **When** a reviewer requests the entity's current state, **Then** the reviewer sees the latest value for each fact and no superseded values.
2. **Given** the same sequence of facts, **When** a reviewer requests the entity's state as of an earlier point in that sequence, **Then** the reviewer sees exactly what was true at that point, including values that were later changed.
3. **Given** no facts have ever been asserted about an entity, **When** a reviewer queries that entity, **Then** the system clearly reports "no facts recorded" rather than an error or an empty-looking ambiguous result.

---

### User Story 2 - Trace where a fact came from (Priority: P2)

A compliance reviewer or a developer debugging their agent picks a specific fact that influenced a decision (for example, "policy_7 is active") and needs to know who or what asserted it, when, and — if it was later corrected — what it replaced and why the correction happened.

**Why this priority**: This turns a plain history log into something audit-grade. P1 proves the system remembers the past faithfully; P2 proves a human can trust and act on what it remembers by tracing it to a source.

**Independent Test**: Assert a fact with a known caller identity and timestamp, then request that fact's provenance. The response must accurately report the source, timestamp, and the transaction it belongs to, independent of any decision-making logic elsewhere in the system.

**Acceptance Scenarios**:

1. **Given** a fact was asserted by a specific caller at a specific time, **When** someone requests that fact's provenance, **Then** they receive the asserting identity, the timestamp, and the transaction it was recorded in.
2. **Given** a fact was later superseded by a correction, **When** someone requests the provenance of the current value, **Then** they can also see the value it replaced and when the replacement happened.

---

### User Story 3 - Correct a previously asserted fact (Priority: P3)

An agent or developer discovers that an earlier fact was wrong (for example, the claim amount was actually $64,000, not $62,000) and needs to record the correction without destroying the record that the earlier, incorrect belief was once held — and may have already been acted on.

**Why this priority**: Important for real-world usability — facts evolve — but it is a natural consequence of the append-only design already required by P1 rather than new underlying plumbing. The system delivers its core value (P1, P2) even before correction ergonomics are polished.

**Independent Test**: Assert a value for an entity's attribute, then assert a new value for the same entity/attribute. Both values must remain independently retrievable afterward, with the new one reported as current.

**Acceptance Scenarios**:

1. **Given** an entity/attribute already has a recorded value, **When** a caller asserts a new value for the same entity/attribute, **Then** the new value becomes the current value and the old value remains independently retrievable.
2. **Given** a correction has been made, **When** a reviewer queries the entity as of a point before the correction, **Then** they see the original, now-superseded value — not the correction.

---

### Edge Cases

- What happens when two different callers assert conflicting facts about the same entity/attribute at nearly the same time? (Both must be preserved; the system needs a deterministic rule for which becomes "current," and both must remain visible in history.)
- What happens when a query requests a point in time that doesn't exist yet (a future transaction) or predates the entity's first fact? (System should respond clearly rather than returning a misleadingly empty result.)
- What happens when a caller omits its own identity when asserting a fact? (Default: the system requires a caller identity and rejects an assertion that omits one, rather than silently recording it as anonymous — see Assumptions.)
- What happens when a caller omits a provenance class when asserting a fact? (Same default as a missing caller identity: the assertion is rejected, rather than silently defaulting to e.g. `attested` — see FR-008.)
- What happens when a caller declares a `provenance_class` higher than its registered channel (or the target attribute) allows — e.g. an ordinary agent session declaring `measured`? (Corrected per the cross-spec consistency review: the declaration is *not* trusted at face value. FR-013's downgrade-only rule applies — the recorded class is capped at the lower of the caller's channel ceiling and the attribute's ceiling, never the caller's own say-so. There is still no mechanism to verify a caller is being honest within whatever ceiling it's allowed, but it can no longer simply claim a trust level it was never granted.)
- What happens when a caller asserts an attribute the Attribute Schema doesn't declare, or a value that doesn't match the declared attribute's value kind? (FR-012: rejected, with the schema's allowed vocabulary and a retry instruction in the error body — not accepted and not silently coerced to the nearest known attribute.)
- What happens when a caller asserts a value identical to the entity's current value? (The system still records a new transaction rather than silently ignoring it, since the fact that something re-confirmed a belief at a given time is itself part of the audit trail.)
- What happens when the volume of asserted facts grows very large over a long-running agent session? (v1 is explicitly scoped to a single developer's local workload, not production-scale throughput — see Assumptions.)

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: System MUST allow a caller to assert a fact (an entity, an attribute of that entity, and a value) and receive confirmation that it was durably recorded.
- **FR-002**: System MUST record, for every asserted fact, the identity of the asserting caller, a timestamp, a unique transaction identifier, and a declared provenance class (`measured` | `attested` | `derived` | `llm_extracted`, FR-008) — without requiring the caller to supply its own clock or ID scheme. This is what lets a consumer (e.g. the Infer-stage grounding gate, ADR-0011/0018, and specs/003's requirement evaluation, which depends on every fact it consumes carrying this field) distinguish a human/sensor-measured value from an LLM-extracted one.
- **FR-003**: System MUST NOT allow any previously recorded fact to be modified or deleted. A change to a value MUST be recorded as a new fact in a new transaction, leaving the prior fact intact and retrievable.
- **FR-004**: System MUST allow a caller to retrieve the current (latest) value of an entity's attributes.
- **FR-005**: System MUST allow a caller to retrieve the state of an entity's facts as of a specified prior point in time or transaction, returning exactly what was known at that moment — including facts later superseded.
- **FR-006**: System MUST allow a caller to retrieve the full history of a specific entity/attribute in chronological order, showing every value it has held and when and by whom each was asserted.
- **FR-007**: System MUST allow a caller to retrieve, for any individual fact, its provenance — the asserting identity, the timestamp, the transaction, and (if applicable) the fact it superseded.
- **FR-008**: System MUST reject a fact assertion that omits required caller-identity information or a declared provenance class, rather than recording it anonymously or with an assumed default class.
- **FR-009**: System MUST allow a caller to query facts without needing to load the entire fact history into its own working context — query results scale with what was asked for, not with the total size of the log.
- **FR-010**: System MUST be usable by a developer's AI agent as a callable tool within the agent's existing tool-calling workflow, requiring no change to the agent's underlying model or reasoning process.
- **FR-011**: System MUST operate as a single, self-hosted/local instance for v1; multi-node distribution, horizontal scaling, and multi-tenant isolation across unrelated applications are explicitly out of scope.
- **FR-012** (added per cross-spec consistency review, 2026-12-21): System MUST reject an `assert_fact`/`assert_facts` call whose `attribute` isn't declared in a versioned Attribute Schema, or whose `value` doesn't match that attribute's declared value kind — rather than letting any attribute name spring into existence on first write. The rejection response MUST include the schema's allowed attributes/value kind and an explicit retry instruction, since this error body is the only repair signal an LLM-driven caller gets (closes the gap the corpus-callosum spike exposed: a plausible-sounding but hallucinated attribute name, e.g. `equipped_type` for `equipment_type`, must be caught here, not downstream).
- **FR-013** (added per cross-spec consistency review, 2026-12-21): System MUST treat a caller's declared `provenance_class` as a ceiling request, not a grant: the recorded, effective class is the minimum of the caller's declaration, that caller's registered channel ceiling, and the target attribute's ceiling if one is set (data-model.md's Caller Channel/Attribute Schema). A caller's declaration can downgrade trust but never upgrade it past what its channel or the attribute allows — closes the gap where `provenance_class` was previously trusted at face value from the same actor (frequently an LLM) it's meant to keep honest about.
- **FR-014** (added per cross-spec consistency review, 2026-12-21; tightened in a follow-up review the same cycle): System MUST reject an `assert_fact`/`assert_facts` call whose effective `provenance_class` (after FR-013's downgrade) is `llm_extracted` and which omits a `source_span`, or whose `quote` does not appear verbatim in `source_text`, **or whose asserted `value` (rendered as a string) does not itself appear within `quote`** for `number`/`boolean`/`enum`-kinded attributes. The first drafts of this requirement checked only `quote ⊂ source_text` — which a quote like `"the technician arrived at 9am"` satisfies for a fact asserting `measured_clearance_ft = 3.0`, since nothing tied the quote to the value at all. The value-in-quote check is what actually catches "a value with the right shape but a fabricated number," which was this FR's whole stated purpose; the string-kind case doesn't generalize the same way and is a named, accepted gap (see data-model.md). **Known, accepted limit, not solved by this FR**: `source_text` is caller-supplied, by the same actor whose claim is being checked — an extractor that fabricates the entire source report, not just the value, passes this check with probability 1. Closing that requires `source_text` to originate from a channel the caller doesn't control (e.g. a registered document id, a prior tool-call result) rather than the same request asserting the fact; that's a real future dependency (a document/provenance channel that doesn't exist yet), not assumed solved here. `measured`/`attested`/`derived` facts are not required to carry a `source_span` — this requirement is scoped to the one provenance class where the asserting actor has an incentive to fabricate a plausible-looking value.

### Key Entities *(include if feature involves data)*

- **Fact**: a single, immutable assertion of the form (entity, attribute, value, provenance class), recorded once and never altered or removed. Also carries an `asof`/`valid_until` validity window (see data-model.md) so a downstream consumer can tell a fact apart from one that's gone stale — full staleness-check semantics are ADR-0018's concern, not this feature's, but the schema fields live here since they're part of what gets recorded at assertion time.
- **Transaction**: the append-only unit of recording; groups one or more facts asserted together, stamped with a timestamp and the asserting caller's identity. Transactions are strictly ordered and form the basis for "as of" queries.
- **Entity**: the identified "thing" a fact is about (for example, a specific claim or policy), referenced by a stable identifier supplied by the caller.
- **Provenance Record**: the trail attached to a fact — which caller asserted it, in which transaction, at what time, and which prior fact (if any) it superseded.
- **Attribute Schema** (FR-012): a versioned, closed vocabulary of legal attributes and their value kinds — see data-model.md.
- **Caller Channel** (FR-013): a server-side registration of the provenance-class ceiling a given caller identity may assert at — see data-model.md.
- **Source Span** (FR-014): a verbatim quote plus its source text, required on any `llm_extracted` fact, mechanically checked to support the asserted value before the fact is accepted.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: A developer can go from nothing installed to successfully asserting and retrieving their first fact in under 15 minutes, without needing to read engineering documentation beyond a quickstart guide.
- **SC-002**: Given any fact's identifier, a reviewer can retrieve its complete provenance (source, time, and what it superseded or was superseded by) in a single request — with 100% of recorded facts having traceable provenance; zero facts are ever orphaned or anonymous.
- **SC-003**: A reviewer can reconstruct the complete set of facts true as of any past transaction, and that reconstruction is correct for 100% of historical transactions — never approximate, never silently dropping a fact that existed at that time.
- **SC-004**: Correcting a previously asserted fact never destroys the prior value: 100% of superseded facts remain independently retrievable after a correction is recorded.
- **SC-005**: Within the first 60 days of availability, at least 5 external developers integrate an agent against the fact log, assert real facts from real agent runs, and report that it changed how much they trust or how quickly they can debug their agent's behavior — validating that grounding-as-a-tool is something developers actually want, which is the explicit purpose of this first slice.

## Assumptions

- Target users are developers building LLM-based agents (via Claude, LangGraph, or similar frameworks) who want to add grounding/auditability to an agent they already have — not end users of those agents, and not yet the regulated-industry compliance buyers Gantry ultimately targets (see `docs/adr/0024-beachhead-vertical-telecom.md` — telecom field compliance, superseding the insurance beachhead this note originally pointed to); this feature is a developer-adoption validation step that precedes that enterprise motion.
- "Caller identity" reuses whatever identifier the integrating application already has (an API key, session ID, or agent instance ID) — this feature does not build its own authentication/identity system for v1.
- A fact log instance is scoped to one agent/application context for v1; isolating or federating facts across multiple unrelated applications is out of scope (explicit per input description).
- Entity identifiers are supplied by the caller (the caller's own domain language, e.g. `claim_42`), not generated by the system.
- Facts are structured (entity/attribute/value) data that the caller decides to represent — this feature does not derive or infer new facts from existing ones; that capability belongs to a separate, future Infer-stage feature (see `docs/adr/0004-infer-stage-datalog-rete.md`) that will consume this log, not duplicate it.
- No redaction, retention-limit, or right-to-erasure mechanism is included in this v1 scope; immutability-vs-erasure is a known real tension for regulated-industry use later, but is out of scope while this feature is validating developer demand rather than serving a compliance buyer directly.
- Performance expectations for v1 match a single developer's local agent workload, not production enterprise-scale throughput.
