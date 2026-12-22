Replayability (#27): currency is checked at the payload's evaluated_at,
never at wall-clock now. This fact's valid_until (2000.0, epoch 1970) is
decades expired in wall-clock terms, but it was valid at the recorded
evaluated_at (1000.0) -- replaying the payload must evaluate exactly as
it did then, not drop the fact as stale and stop-work.

  $ echo '{"rule_set_version":"v1","evaluated_at":1000.0,"requirement":{"kind":"min_clearance","clause":"c","entity":"j1","measured_attribute":"m","min_feet":"5.0"},"evidence":[{"entity":"j1","attribute":"m","value":"6.0","value_kind":"num","asserted_by":"t","provenance_class":"measured","asof":900.0,"valid_until":2000.0}]}' | ./main.exe
  {"verdict":"compliant","clause":"c","reason":null,"rule_set_version":"v1","evaluated_at":1000.0,"dropped_facts":[]}

And the converse: a fact already expired AT evaluated_at is dropped as
stale (and, being requirement-relevant, forces the stop-work verdict),
even though nothing about wall-clock now says so.

  $ echo '{"rule_set_version":"v1","evaluated_at":3000.0,"requirement":{"kind":"min_clearance","clause":"c","entity":"j1","measured_attribute":"m","min_feet":"5.0"},"evidence":[{"entity":"j1","attribute":"m","value":"6.0","value_kind":"num","asserted_by":"t","provenance_class":"measured","asof":900.0,"valid_until":2000.0}]}' | ./main.exe
  {"verdict":"cannot_evaluate","clause":"c","reason":"fact (j1, m) failed grounding (stale since 2000.000000) and is pending human review; stop-work default: cannot evaluate until review resolves","rule_set_version":"v1","evaluated_at":3000.0,"dropped_facts":[{"entity":"j1","attribute":"m","reason":"stale since 2000.000000"}]}

The other side of the validity window (#64a): a FORWARD-dated fact
(asof after evaluated_at) is not yet evidence at evaluated_at -- it must
stop-work, never serve as a current 6.0ft reading.

  $ echo '{"rule_set_version":"v1","evaluated_at":1000.0,"requirement":{"kind":"min_clearance","clause":"c","entity":"j1","measured_attribute":"m","min_feet":"5.0"},"evidence":[{"entity":"j1","attribute":"m","value":"6.0","value_kind":"num","asserted_by":"t","provenance_class":"measured","asof":5000.0}]}' | ./main.exe
  {"verdict":"cannot_evaluate","clause":"c","reason":"fact (j1, m) failed grounding (takes effect at 5000.000000, evaluated at 1000.000000) and is pending human review; stop-work default: cannot evaluate until review resolves","rule_set_version":"v1","evaluated_at":1000.0,"dropped_facts":[{"entity":"j1","attribute":"m","reason":"takes effect at 5000.000000, evaluated at 1000.000000"}]}

The boundary is inclusive: asof = evaluated_at IS effective (consistent
with valid_until = evaluated_at being current).

  $ echo '{"rule_set_version":"v1","evaluated_at":1000.0,"requirement":{"kind":"min_clearance","clause":"c","entity":"j1","measured_attribute":"m","min_feet":"5.0"},"evidence":[{"entity":"j1","attribute":"m","value":"6.0","value_kind":"num","asserted_by":"t","provenance_class":"measured","asof":1000.0}]}' | ./main.exe
  {"verdict":"compliant","clause":"c","reason":null,"rule_set_version":"v1","evaluated_at":1000.0,"dropped_facts":[]}
