"""The one real Case (specs/005-bench-of-benchmarks): HVAC CITS 115's
six field-verifiable, in-scope clauses (HVAC.1/2/3/4/6/8, kb_asp_ia's
examples/hvac-compliance/rules.jsonl) evaluated against the real site
fixture datacenter01.lp's equipment inventory (3 hvac_vent, 2
hvac_unit, 2 hvac_controller). HVAC.5/7/9 are excluded by name with a
stated reason, never silently dropped (spec 005's exclusion rule).

Evidence values are hand-constructed over the real equipment: datacenter01.lp
is a real equipment inventory, not a record of real field observations, so
there is no real field evidence to read for this fixture site (spec.md's
own Assumption, the same honest limit specs/002's own scenario set lives
with). expected_decide/expected_plan are authored here, before any kernel
call runs (ground truth must stay independent of the pipeline under
test), never derived by running bin/decide/bin/decide-solve
and copying their output back in.

Attribute names are chosen to match each clause's real-world observable
(e.g. "vent_clearance_inches"); Decide.Range_clearance's min_feet/max_feet
field names are a unit-agnostic holdover from the kernel's original
telecom-clearance domain (ADR-0017/spec 003): the decimal values below
are genuinely inches (HVAC.2's real unit), not feet.
"""

from __future__ import annotations

RULE_SET_VERSION = "2026.1"

# Windowing anchor for Plan-stage open_requirement.valid_window.asof only
# (Solve's same_fact overlap check), NOT a Decide currency-check
# evaluated_at (the per-requirement bin/decide calls below omit that
# field entirely, so bin/decide uses wall-clock now; every evidence item's
# asof below is safely in the past with no valid_until, so it stays
# current regardless of when this Case is actually run).
_EVALUATED_AT = 1700000000.0

VENTS = ["intake_vent_a", "return_vent_a", "exhaust_vent_b"]
UNITS = ["crac_01", "crac_02"]
CONTROLLERS = ["hvac_ctrl_main", "hvac_ctrl_backup"]


def _required_evidence_present(clause: str, entity: str, evidence_kind: str) -> dict:
    return {
        "kind": "required_evidence_present",
        "clause": clause,
        "entity": entity,
        "evidence_kind": evidence_kind,
    }


def _range_clearance(clause: str, entity: str, measured_attribute: str, min_feet: str, max_feet: str) -> dict:
    return {
        "kind": "range_clearance",
        "clause": clause,
        "entity": entity,
        "measured_attribute": measured_attribute,
        "min_feet": min_feet,
        "max_feet": max_feet,
    }


def _bool_evidence(entity: str, attribute: str, *, value: bool) -> dict:
    return {
        "entity": entity,
        "attribute": attribute,
        "value": "true" if value else "false",
        "value_kind": "bool",
        "asserted_by": "field_tech_1",
        "provenance_class": "attested",
        "asof": _EVALUATED_AT,
    }


def _num_evidence(entity: str, attribute: str, value: str) -> dict:
    return {
        "entity": entity,
        "attribute": attribute,
        "value": value,
        "value_kind": "num",
        "asserted_by": "field_tech_1",
        "provenance_class": "measured",
        "asof": _EVALUATED_AT,
    }


REQUIREMENTS: list[dict] = [
    # HVAC.1: vents unobstructed, required_evidence_present per vent.
    *(_required_evidence_present("HVAC.1", v, "vents_unobstructed") for v in VENTS),
    # HVAC.2: 30-36in clearance, range_clearance per vent.
    *(_range_clearance("HVAC.2", v, "vent_clearance_inches", "30.0", "36.0") for v in VENTS),
    # HVAC.3: side vents/panels accessible, required_evidence_present per unit.
    *(_required_evidence_present("HVAC.3", u, "side_vents_panels_accessible") for u in UNITS),
    # HVAC.4: clear of equipment/materials, required_evidence_present per vent.
    *(_required_evidence_present("HVAC.4", v, "vents_clear_of_equipment") for v in VENTS),
    # HVAC.6: IP-enabled/remotely accessible, required_evidence_present per controller.
    *(_required_evidence_present("HVAC.6", c, "ip_enabled_remotely_accessible") for c in CONTROLLERS),
    # HVAC.8: system status active/alarm-free, required_evidence_present per controller.
    *(_required_evidence_present("HVAC.8", c, "system_status_active_alarm_free") for c in CONTROLLERS),
]

# Keyed by "clause::entity" (report.requirement_id), matching cases where
# evidence was actually captured. Three requirement instances are
# deliberately left with NO evidence entry at all: the cannot_evaluate/
# open subset Plan is exercised against:
#   HVAC.4::exhaust_vent_b, HVAC.3::crac_02, HVAC.6::hvac_ctrl_backup.
EVIDENCE: dict[str, list[dict]] = {
    "HVAC.1::intake_vent_a": [_bool_evidence("intake_vent_a", "vents_unobstructed", value=True)],
    "HVAC.1::return_vent_a": [_bool_evidence("return_vent_a", "vents_unobstructed", value=True)],
    "HVAC.1::exhaust_vent_b": [_bool_evidence("exhaust_vent_b", "vents_unobstructed", value=True)],
    "HVAC.2::intake_vent_a": [_num_evidence("intake_vent_a", "vent_clearance_inches", "32.0")],
    "HVAC.2::return_vent_a": [_num_evidence("return_vent_a", "vent_clearance_inches", "33.5")],
    # Deliberately out of range (> 36.0): a real, non_compliant result,
    # not an open/missing-evidence one.
    "HVAC.2::exhaust_vent_b": [_num_evidence("exhaust_vent_b", "vent_clearance_inches", "38.0")],
    "HVAC.3::crac_01": [_bool_evidence("crac_01", "side_vents_panels_accessible", value=True)],
    # HVAC.3::crac_02: no evidence captured yet (open).
    "HVAC.4::intake_vent_a": [_bool_evidence("intake_vent_a", "vents_clear_of_equipment", value=True)],
    "HVAC.4::return_vent_a": [_bool_evidence("return_vent_a", "vents_clear_of_equipment", value=True)],
    # HVAC.4::exhaust_vent_b: no evidence captured yet (open).
    "HVAC.6::hvac_ctrl_main": [_bool_evidence("hvac_ctrl_main", "ip_enabled_remotely_accessible", value=True)],
    # HVAC.6::hvac_ctrl_backup: no evidence captured yet (open).
    "HVAC.8::hvac_ctrl_main": [_bool_evidence("hvac_ctrl_main", "system_status_active_alarm_free", value=True)],
    # Deliberately false: a real, non_compliant result, not open.
    "HVAC.8::hvac_ctrl_backup": [_bool_evidence("hvac_ctrl_backup", "system_status_active_alarm_free", value=False)],
}

EXCLUDED_CLAUSES: list[dict] = [
    {"clause": "HVAC.5", "reason": "process_only, no observables"},
    {"clause": "HVAC.7", "reason": "needs site-specific IP range, not a fixed constant"},
    {"clause": "HVAC.9", "reason": "photo-quality, not a grounding concern"},
]

EXPECTED_DECIDE: dict[str, dict] = {
    "HVAC.1::intake_vent_a": {"verdict": "compliant", "clause": "HVAC.1"},
    "HVAC.1::return_vent_a": {"verdict": "compliant", "clause": "HVAC.1"},
    "HVAC.1::exhaust_vent_b": {"verdict": "compliant", "clause": "HVAC.1"},
    "HVAC.2::intake_vent_a": {"verdict": "compliant", "clause": "HVAC.2"},
    "HVAC.2::return_vent_a": {"verdict": "compliant", "clause": "HVAC.2"},
    "HVAC.2::exhaust_vent_b": {"verdict": "non_compliant", "clause": "HVAC.2"},
    "HVAC.3::crac_01": {"verdict": "compliant", "clause": "HVAC.3"},
    "HVAC.3::crac_02": {"verdict": "cannot_evaluate", "clause": "HVAC.3"},
    "HVAC.4::intake_vent_a": {"verdict": "compliant", "clause": "HVAC.4"},
    "HVAC.4::return_vent_a": {"verdict": "compliant", "clause": "HVAC.4"},
    "HVAC.4::exhaust_vent_b": {"verdict": "cannot_evaluate", "clause": "HVAC.4"},
    "HVAC.6::hvac_ctrl_main": {"verdict": "compliant", "clause": "HVAC.6"},
    "HVAC.6::hvac_ctrl_backup": {"verdict": "cannot_evaluate", "clause": "HVAC.6"},
    "HVAC.8::hvac_ctrl_main": {"verdict": "compliant", "clause": "HVAC.8"},
    "HVAC.8::hvac_ctrl_backup": {"verdict": "non_compliant", "clause": "HVAC.8"},
}

# The three open (cannot_evaluate) requirements above have no two sharing
# an (entity, attribute) pair (each clause names its own attribute), so
# the real Case's minimum-cost plan has no consolidation opportunity to
# demonstrate; that is exercised separately, by construction, in the
# synthetic US2 fixtures (tests/fixtures/). Three independent captures is
# itself the honest, real result for this Case, not a simplification.
EXPECTED_PLAN: dict = {
    "total_captures": 3,
    "captures": [
        ["crac_02", "side_vents_panels_accessible"],
        ["exhaust_vent_b", "vents_clear_of_equipment"],
        ["hvac_ctrl_backup", "ip_enabled_remotely_accessible"],
    ],
    "settled_by": [
        [
            {"entity": "crac_02", "attribute": "side_vents_panels_accessible"},
            ["crac_02", "side_vents_panels_accessible"],
        ],
        [
            {"entity": "exhaust_vent_b", "attribute": "vents_clear_of_equipment"},
            ["exhaust_vent_b", "vents_clear_of_equipment"],
        ],
        [
            {"entity": "hvac_ctrl_backup", "attribute": "ip_enabled_remotely_accessible"},
            ["hvac_ctrl_backup", "ip_enabled_remotely_accessible"],
        ],
    ],
}

CASE: dict = {
    "case_id": "hvac_cits_115",
    "rule_set_version": RULE_SET_VERSION,
    "evaluated_at": _EVALUATED_AT,
    "requirements": REQUIREMENTS,
    "evidence": EVIDENCE,
    "excluded_clauses": EXCLUDED_CLAUSES,
    "expected_decide": EXPECTED_DECIDE,
    "expected_plan": EXPECTED_PLAN,
}
