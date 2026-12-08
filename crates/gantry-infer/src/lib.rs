//! Infer stage: incremental Datalog evaluation with RETE-style incremental matching (ADR-0004).
//! No mature native Rust RETE engine exists (confirmed in docs/research/competitive-landscape.md §3) —
//! this is a from-scratch build, candidate foundations `ascent`/`crepe` to be spiked before adoption.
