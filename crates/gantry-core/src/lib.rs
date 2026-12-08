//! Shared Fact/Term IR used by every pipeline stage (ADR-0003, docs/spec/pipeline-spec.md §3).
//! No FFI dependencies by design (ADR-0008) — keep this crate fast to iterate on and fuzzable.

pub mod ir {
    /// Placeholder — see docs/spec/pipeline-spec.md §3 for the IR shape this crate must implement.
    pub struct Term;
}
