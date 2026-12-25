Success: two open requirements resolving to the same (entity,
attribute) with overlapping validity windows settle together, one
capture.

  $ echo '{"timeout_s":10,"open_requirements":[{"requirement":{"kind":"min_clearance","clause":"c","entity":"job_1","measured_attribute":"m","min_feet":"5.0"},"entity":"job_1","attribute":"m","valid_window":{"asof":1000.0,"valid_until":null}},{"requirement":{"kind":"min_clearance","clause":"c","entity":"job_1","measured_attribute":"m","min_feet":"5.0"},"entity":"job_1","attribute":"m","valid_window":{"asof":1000.0}}]}' | ./main.exe
  {"total_captures":1,"captures":[["job_1","m"]],"settled_by":[[{"entity":"job_1","attribute":"m"},["job_1","m"]],[{"entity":"job_1","attribute":"m"},["job_1","m"]]]}

Zero open requirements: a real, empty plan, never an error.

  $ echo '{"timeout_s":10,"open_requirements":[]}' | ./main.exe
  {"total_captures":0,"captures":[],"settled_by":[]}

Decode failure: a missing required field is a decode error and nonzero
exit, same taxonomy as bin/decide.

  $ echo '{"timeout_s":10}' | ./main.exe
  {"error":"missing_field","message":"open_requirements is required (send [] if intentionally empty)"}
  [1]

An unknown requirement kind, reusing Wire.requirement_of_json's own
decode path verbatim.

  $ echo '{"timeout_s":10,"open_requirements":[{"requirement":{"kind":"bogus","clause":"c","entity":"e"},"entity":"e","attribute":"a","valid_window":{"asof":1.0}}]}' | ./main.exe
  {"error":"invalid_requirement_kind","message":"unknown requirement kind \"bogus\" (expected one of: min_clearance, required_evidence_present, range_clearance)"}
  [1]

Backend unavailable: restricting PATH and clearing the override (which
reasoning_backend.ml checks before PATH) makes clingo unspawnable;
never a silent empty plan.

  $ echo '{"timeout_s":10,"open_requirements":[]}' | PATH=/usr/bin:/bin GANTRY_CLINGO_PATH= ./main.exe
  {"error":"backend_error","message":"BACKEND_ERROR: failed to spawn solver binary \"clingo\": No such file or directory"}
  [1]

Timeout: a deliberately slow fake clingo on PATH, killed by run_clingo's
own timeout before it can return.

  $ mkdir -p fakebin
  $ printf '#!/bin/sh\nsleep 5\n' > fakebin/clingo
  $ chmod +x fakebin/clingo
  $ echo '{"timeout_s":1,"open_requirements":[]}' | PATH="$PWD/fakebin:$PATH" GANTRY_CLINGO_PATH= ./main.exe
  {"error":"timeout","message":"TIMEOUT"}
  [1]
