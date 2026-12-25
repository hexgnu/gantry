Startup invariant (factlog.mli: allowed_values required iff Enum_kind),
both directions. An enum attribute with no allowed_values can never
accept any value, so the server must refuse to start rather than reject
every assert against it with a misleading value_kind_mismatch.

  $ cat > enum_no_values.json <<'EOF'
  > {"schema_version":"t","attributes":[{"attribute":"status","value_kind":"enum"}],"caller_channels":[]}
  > EOF
  $ ./main.exe enum_no_values.json < /dev/null
  Fatal error: exception Failure("malformed schema config: attribute \"status\" is enum-kinded but has no allowed_values (required for enum)")
  [2]

allowed_values on a non-enum kind is config the operator believes is
enforced but never is: also a startup failure.

  $ cat > values_on_string.json <<'EOF'
  > {"schema_version":"t","attributes":[{"attribute":"note","value_kind":"string","allowed_values":["a","b"]}],"caller_channels":[]}
  > EOF
  $ ./main.exe values_on_string.json < /dev/null
  Fatal error: exception Failure("malformed schema config: attribute \"note\" has allowed_values but is not enum-kinded (allowed_values is only legal on enum)")
  [2]

A well-formed enum attribute still starts (empty stdin: clean exit).

  $ cat > good.json <<'EOF'
  > {"schema_version":"t","attributes":[{"attribute":"status","value_kind":"enum","allowed_values":["pending","approved"]}],"caller_channels":[{"caller_identity":"tester","max_provenance_class":"attested"}]}
  > EOF
  $ GANTRY_FACTLOG_LOG=good.jsonl ./main.exe good.json < /dev/null

Fail-closed decode through the real binary. An ISO-8601 asof (the OLD
contract's form) is an explicit correction to epoch seconds, never
silently dropped and defaulted to now (silent backdating), and nothing
may commit.

  $ echo '{"tool":"assert_fact","params":{"entity":"job_1","attribute":"status","value":"pending","caller_identity":"tester","provenance_class":"attested","asof":"2026-01-01T00:00:00Z"}}' | GANTRY_FACTLOG_LOG=wire.jsonl ./main.exe good.json
  {"ok":false,"error":{"error":"invalid_field","message":"asof: timestamps are Unix epoch seconds (JSON number); got a string"}}

A numeric idempotency_key is rejected; silently ignoring it would let a
retry mint a second transaction instead of deduplicating.

  $ echo '{"tool":"assert_fact","params":{"entity":"job_1","attribute":"status","value":"pending","caller_identity":"tester","provenance_class":"attested","idempotency_key":123}}' | GANTRY_FACTLOG_LOG=wire.jsonl ./main.exe good.json
  {"ok":false,"error":{"error":"invalid_field","message":"idempotency_key must be a JSON string"}}

An explicit JSON null is rejected too, same as any other wrong-typed
value (Jsondec.optional_string stays strict): a client that renders an
unset key as `null` (the default for most typed serializers) must omit
the key instead, never get silent dedup-protection loss.

  $ echo '{"tool":"assert_fact","params":{"entity":"job_1","attribute":"status","value":"pending","caller_identity":"tester","provenance_class":"attested","idempotency_key":null}}' | GANTRY_FACTLOG_LOG=wire.jsonl ./main.exe good.json
  {"ok":false,"error":{"error":"invalid_field","message":"idempotency_key must be a JSON string"}}

Enum membership failure is its own error carrying the allowed list, not
a value_kind_mismatch whose retry_instruction cannot be followed (the
kind WAS right).

  $ echo '{"tool":"assert_fact","params":{"entity":"job_1","attribute":"status","value":"open","caller_identity":"tester","provenance_class":"attested"}}' | GANTRY_FACTLOG_LOG=wire.jsonl ./main.exe good.json
  {"ok":false,"error":{"entity":"job_1","attribute":"status","error":"enum_value_not_allowed","given":"open","allowed_values":["pending","approved"],"retry_instruction":"\"open\" is not in this enum attribute's allowed_values; resubmit with value set to one of allowed_values"}}

The evaluate tool: a store-backed verdict over Factlog.evidence_for.
The cited evidence carries the provenance the STORE recorded, and a
caller-supplied evidence parameter is rejected (that mode lives in
bin/decide's CLI). Timestamps are wall-clock, so they're normalized.

  $ cat > eval.json <<'EOF'
  > {"schema_version":"t","attributes":[{"attribute":"measured_clearance_ft","value_kind":"number"}],"caller_channels":[{"caller_identity":"tech","max_provenance_class":"measured"}]}
  > EOF
  $ printf '%s\n%s\n%s\n' \
  >   '{"tool":"assert_fact","params":{"entity":"job_1","attribute":"measured_clearance_ft","value":"3.5","caller_identity":"tech","provenance_class":"measured"}}' \
  >   '{"tool":"evaluate","params":{"rule_set_version":"2026.1","evaluated_at":2000000000,"requirement":{"kind":"min_clearance","clause":"1.1 HVAC clearance","entity":"job_1","measured_attribute":"measured_clearance_ft","min_feet":"5.0"}}}' \
  >   '{"tool":"evaluate","params":{"rule_set_version":"2026.1","evidence":[],"requirement":{"kind":"min_clearance","clause":"1.1 HVAC clearance","entity":"job_1","measured_attribute":"measured_clearance_ft","min_feet":"5.0"}}}' \
  >   | GANTRY_FACTLOG_LOG=eval.jsonl ./main.exe eval.json \
  >   | sed -E 's/"timestamp":[0-9.e+-]+/"timestamp":T/g; s/"asof":[0-9.e+-]+/"asof":T/g'
  {"ok":true,"result":{"transaction_id":1,"timestamp":T,"effective_provenance_class":"measured"}}
  {"ok":true,"result":{"verdict":"non_compliant","clause":"1.1 HVAC clearance","reason":"measured clearance 3.5ft is below the required 5.0ft","rule_set_version":"2026.1","evaluated_at":2000000000.0,"dropped_facts":[],"cited_evidence":[{"entity":"job_1","attribute":"measured_clearance_ft","value":"3.5","provenance_class":"measured","asserted_by":"tech","transaction_id":1,"asof":T,"valid_until":null}],"as_of_transaction":1}}
  {"ok":false,"error":{"error":"invalid_field","message":"evaluate reads evidence from the fact store; an evidence parameter is not accepted (caller-supplied evidence is bin/decide's CLI mode)"}}
