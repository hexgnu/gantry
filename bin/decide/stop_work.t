Spec 003 FR-005 / US1-AC3 stop-work regression: a fact that fails
grounding and is relevant to the requirement's (entity, attribute) MUST
force cannot_evaluate -- never a compliant verdict computed from the
facts that happened to survive. The exact exploit that used to return
"compliant" (one grounded 6.0ft reading, one ungroundable reading for
the same entity/attribute):

  $ echo '{"rule_set_version":"v1","evaluated_at":1000.0,"requirement":{"kind":"min_clearance","clause":"c","entity":"j1","measured_attribute":"m","min_feet":"5.0"},"evidence":[{"entity":"j1","attribute":"m","value":"6.0","value_kind":"num","asserted_by":"t","provenance_class":"measured","asof":1000.0},{"entity":"j1","attribute":"m","value":"","value_kind":"num","asserted_by":"t","provenance_class":"measured","asof":1000.0}]}' | ./main.exe
  {"verdict":"cannot_evaluate","clause":"c","reason":"fact (j1, m) failed grounding (\"\" is not a valid decimal) and is pending human review; stop-work default: cannot evaluate until review resolves","rule_set_version":"v1","evaluated_at":1000.0,"dropped_facts":[{"entity":"j1","attribute":"m","reason":"\"\" is not a valid decimal"}]}

A dropped fact that is PROVABLY about a different (entity, attribute)
does not block: it is reported in dropped_facts but the requirement
still gets its legitimate verdict.

  $ echo '{"rule_set_version":"v1","evaluated_at":1000.0,"requirement":{"kind":"min_clearance","clause":"c","entity":"j1","measured_attribute":"m","min_feet":"5.0"},"evidence":[{"entity":"j1","attribute":"m","value":"6.0","value_kind":"num","asserted_by":"t","provenance_class":"measured","asof":1000.0},{"entity":"j2","attribute":"other","value":"","value_kind":"num","asserted_by":"t","provenance_class":"measured","asof":1000.0}]}' | ./main.exe
  {"verdict":"compliant","clause":"c","reason":null,"rule_set_version":"v1","evaluated_at":1000.0,"dropped_facts":[{"entity":"j2","attribute":"other","reason":"\"\" is not a valid decimal"}]}

Fail-closed on relevance: a drop whose own entity/attribute could not
be decoded cannot be proven irrelevant, so it blocks too.

  $ echo '{"rule_set_version":"v1","evaluated_at":1000.0,"requirement":{"kind":"min_clearance","clause":"c","entity":"j1","measured_attribute":"m","min_feet":"5.0"},"evidence":[{"entity":"j1","attribute":"m","value":"6.0","value_kind":"num","asserted_by":"t","provenance_class":"measured","asof":1000.0},{"value":"6.0","value_kind":"num","asserted_by":"t","provenance_class":"measured","asof":1000.0}]}' | ./main.exe
  {"verdict":"cannot_evaluate","clause":"c","reason":"fact (<undecodable entity>, <undecodable attribute>) failed grounding (entity is required) and is pending human review; stop-work default: cannot evaluate until review resolves","rule_set_version":"v1","evaluated_at":1000.0,"dropped_facts":[{"entity":"","attribute":"","reason":"entity is required"}]}

Same stop-work rule for the required_evidence_present kind, keyed on
evidence_kind instead of measured_attribute:

  $ echo '{"rule_set_version":"v1","evaluated_at":1000.0,"requirement":{"kind":"required_evidence_present","clause":"c2","entity":"j1","evidence_kind":"photo"},"evidence":[{"entity":"j1","attribute":"photo","value":"true","value_kind":"bool","asserted_by":"t","provenance_class":"attested","asof":1000.0},{"entity":"j1","attribute":"photo","value":"yes","value_kind":"bool","asserted_by":"t","provenance_class":"attested","asof":1000.0}]}' | ./main.exe
  {"verdict":"cannot_evaluate","clause":"c2","reason":"fact (j1, photo) failed grounding (\"yes\" is not \"true\" or \"false\") and is pending human review; stop-work default: cannot evaluate until review resolves","rule_set_version":"v1","evaluated_at":1000.0,"dropped_facts":[{"entity":"j1","attribute":"photo","reason":"\"yes\" is not \"true\" or \"false\""}]}
