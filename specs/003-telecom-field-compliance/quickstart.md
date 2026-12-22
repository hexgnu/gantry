# Quickstart: Validating Grounded Evidence Evaluation

Proves the two real user stories in [spec.md](./spec.md) (User Story 3 is explicitly not built — see spec.md, correctly never built until real data justifies it). Every command below is real and already runs; this isn't a future-implementation guide.

## Prerequisites

- `dune build` from the repo root (OCaml, no external dependencies beyond `unix`/`yojson` for `bin/decide`).

## Scenario A — evaluate whether captured evidence satisfies one requirement (User Story 1, P1)

```sh
dune exec bin/spike/decide_demo.exe
```

**Expect**: six cases print, each with a grounded-fact line (or a grounding-failure line) followed by a `VERDICT` line:
1. Compliant — measured clearance meets the minimum.
2. Non-compliant — measured clearance is short, with the specific shortfall cited.
3. Cannot-evaluate — no clearance measurement was captured at all (not reported as compliant or non-compliant).
4. Cannot-evaluate — a malformed fact (empty attribute) never reaches `Decide.evaluate`; the grounding failure is reported separately, and the requirement correctly falls back to "no measurement captured" rather than crashing or silently proceeding.
5. Cannot-evaluate — evidence exists for the matching *attribute* but the *wrong entity* (regression case for the entity-blindness bug found and fixed this session — must not be reported as satisfying the requirement for a different entity).
6. Cannot-evaluate — two conflicting measurements for the same entity (regression case for the first-wins bug found and fixed this session — must not silently pick one).

This directly exercises FR-001/FR-002/FR-005 and both User Story 1 acceptance scenarios (2 and 3) end to end, including the two adversarial fixes.

## Scenario B — the same evaluation via the real process boundary

```sh
echo '{"rule_set_version":"2026.1","requirement":{"kind":"min_clearance","clause":"1.1 HVAC clearance","entity":"job_1","measured_attribute":"measured_clearance_ft","min_feet":"5.0"},"evidence":[{"entity":"job_1","attribute":"measured_clearance_ft","value":"3.5","value_kind":"num","asserted_by":"tech","provenance_class":"measured"}]}' | dune exec bin/decide/main.exe
```

**Expect**: `{"verdict":"non_compliant","clause":"1.1 HVAC clearance","reason":"measured clearance 3.5ft is below the required 5.0ft",...}` — the same kernel, reached through the contract a non-OCaml caller (today: specs/002's benchmark) actually uses. See [contracts/decide-cli-contract.md](./contracts/decide-cli-contract.md) for the full wire shape, including every decode-error case.

## Scenario C — verdict changes correctly when new evidence is captured (User Story 2, P1)

No single command — this is proven by re-invoking Scenario B's command twice with different `evidence`, since the kernel has no persistence (plan.md's Known Gaps #5: re-evaluation today means the caller re-assembles and re-passes the full evidence set, not a job-level fact store being queried):

1. Run Scenario B's command with `"value":"3.5"` (as above). **Expect**: `non_compliant`.
2. Run it again, changing only `"value":"6.0"`. **Expect**: `compliant` with `"reason":null` — a compliant verdict carries no reason by contract. The flip is traceable to the specific fact that caused it (FR-003) by handing both runs to `Decide.classify_diff`, which returns `Fact_driven` naming the changed fact — entity, attribute, old value, new value (`measured_clearance_ft`: `3.5` → `6.0`). That classification is library-level (exercised in `lib/decide/test/test_decide.ml`), not part of this CLI's single-evaluation wire contract: the subprocess has no persistence, so it never sees two runs to compare.
3. Run it a third time with `"value":"6.0"` unchanged from step 2 but a different `"attribute":"status"` fact added to `evidence` (irrelevant to this requirement). **Expect**: still `compliant` — an irrelevant new fact must not spuriously change the verdict (FR-003's "no-change" case, acceptance scenario 2).

This exercises FR-003/FR-009 and both of User Story 2's acceptance scenarios 1 and 2. Acceptance scenario 3 (supersession semantics for a corrected value) is **not independently testable yet** — it depends on `specs/001-fact-grounding-log`'s supersession behavior, which doesn't exist as running code (plan.md's Known Gaps #5); today, "the latest value" is whatever the caller chooses to include in `evidence`, not something the kernel derives from a fact log's transaction history.

## Scenario D — User Story 3 is correctly not built

**Expect**: no command to run. Confirm by inspection that `lib/decide/decide.ml` has exactly two `requirement` constructors and no reasoning-backend/solver call anywhere in `lib/decide` or `bin/decide`. Per spec.md, this is a feature of the scope, not a gap — User Story 3 exists only to be built *if* real historical data ever surfaces a genuine combinatorial-choice case, and none has yet.

## Known-incomplete, named rather than silently passed over

- **No structural-soundness check** (ADR-0017) runs anywhere in this flow — `rule_set_version` is echoed, not verified against anything. See plan.md's Constitution Check.
- **No MCP surface** — Scenario B talks directly to the subprocess, not through an agent framework via ADR-0020's integration surface.
- **No real historical-data validation** (SC-001/SC-002/SC-005) — every scenario above uses synthetic/hand-authored cases, not partner data. Spec.md's own Assumptions already name this as unresolved.

## Pass/fail

Scenario A (all six cases, especially 5 and 6) and Scenario C (steps 1-2) together are the bar for calling User Stories 1-2 proven today. Scenario B is a contract-conformance check, not a new behavior. Scenario D is a confirmation of correct non-scope, not a test with a pass/fail result of its own.
