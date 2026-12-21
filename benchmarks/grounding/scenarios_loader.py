"""T005: load Scenario files per contracts/harness-contracts.md §1.

Decide-axis setup.requirement's numeric fields (min_feet) and
evidence[].value travel as decimal strings with an explicit value_kind
in the JSON -- this loader never parses them as float, it passes the
strings straight through to bin/decide, which is the only thing that
interprets them.
"""

from __future__ import annotations

import json
from pathlib import Path

from models import Scenario

SCENARIOS_DIR = Path(__file__).parent / "scenarios"


def load_scenarios(axis: str) -> list[Scenario]:
    directory = SCENARIOS_DIR / axis
    scenarios = []
    for path in sorted(directory.glob("*.json")):
        raw = json.loads(path.read_text())
        scenarios.append(
            Scenario(
                id=raw["id"],
                axis=raw["axis"],
                category=raw["category"],
                setup=raw["setup"],
                ground_truth=raw["ground_truth"],
                probe=raw.get("probe"),
                distractors=raw.get("distractors"),
                adversarial_kind=raw.get("adversarial_kind"),
                ground_truth_source=raw.get("ground_truth_source"),
            )
        )
    return scenarios
