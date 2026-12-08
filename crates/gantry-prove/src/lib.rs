//! Prove stage: translates Decide-stage decisions + GSL invariants into Lean 4 proof
//! obligations, discharged via subprocess `lake`/`lean` invocation at v0 (ADR-0007).
//! Must surface `unresolved` explicitly when an obligation can't be discharged — never silent-skip.
