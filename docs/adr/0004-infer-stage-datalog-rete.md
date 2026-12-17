# ADR-0004: Infer Stage — Incremental Datalog Engine (RETE-Style Matching), Built Native

## Status
Proposed — Amended by [ADR-0013](0013-reasoning-agent-pluggable-backend.md)
(from-scratch RETE commitment should be checked against existing
incremental-Datalog-with-provenance options such as Soufflé/CozoDB before
build start; see also the OCaml language note below). Genuinely an
amendment, not a reversal, per [ADR-0015](0015-amended-by-status-value.md)'s
own test: the semantics commitment (semi-naive evaluation + RETE-style
incremental matching, stratified negation only) is unchanged; what's
deprioritized is building that engine from scratch now, not the chosen
semantics themselves. `specs/003-telecom-field-compliance`'s v1 scope
(batch re-derivation, no incremental engine needed yet) doesn't reverse
this ADR either — it's a feature deliberately scoped not to need this
stage's full capability yet, not evidence this ADR's decision changed.

## Context
The Infer stage derives new facts from a base fact set (e.g., LLM-extracted
claims, document fields, prior conversation turns) plus Horn-clause rules,
and must do so incrementally as new facts stream in from an ongoing
agent/LLM interaction — re-deriving everything from scratch on every new
fact is both too slow and the wrong execution model for a live agent loop.

RETE is the classical algorithm for this (reused facts, incremental
match), and is what Drools uses internally. Datalog is the more modern,
better-understood theoretical framework for the same class of problem
(stratified, monotone fact derivation with a clean fixpoint semantics),
and has better-studied incremental/semi-naive evaluation strategies.

Rust's ecosystem has no mature, maintained, production-grade native RETE
implementation. It does have several Datalog-flavored crates (`ascent`,
`crepe`, `cozo`/CozoDB), and `differential-dataflow` provides a strong
model for incremental evaluation, but none of these are drop-in "RETE
engine" replacements, and CozoDB in particular is a full embedded database
product, not a library to embed as a reasoning stage.

## Language note (added post-ADR-0011)
Every "Rust" reference in this ADR's Context/Decision/Consequences below
predates [ADR-0011](0011-ocaml-as-primary-language.md), which moved the
Infer stage to OCaml. Read "native Rust incremental Datalog evaluator" as
"native OCaml," evaluated against the GADT-indexed grounding gate
(`Term[Ungrounded] -> Term[Grounded]`, ADR-0011/ADR-0014) rather than
against Rust's trait/ownership system. The semantics commitment below
(semi-naive evaluation + RETE-style incremental matching, stratified
negation only) is unaffected by the language switch — only the host
language and the candidate libraries evaluated in a follow-up spike
(`ascent`/`crepe`/`differential-dataflow` were Rust-specific and should be
re-evaluated against OCaml-ecosystem equivalents, alongside the
Soufflé/CozoDB revisit ADR-0013 already calls for) change.

## Decision
Build a native Rust incremental Datalog evaluator for the Infer stage,
using semi-naive evaluation with RETE-style incremental re-matching
semantics (the two are complementary, not competing: semi-naive evaluation
is the fixpoint strategy, RETE-style discrimination networks are how we
make repeated incremental fact insertion fast). We do not adopt Drools or
attempt to re-host RETE-as-originally-specified; we adopt its *incremental
matching insight* inside a Datalog semantics, which gives us a cleaner
theoretical foundation (stratified negation, well-defined fixpoints) than
RETE's native production-rule semantics.

We take design inspiration from `ascent`/`crepe` (Datalog-in-Rust macro
approach) and `differential-dataflow` (incremental dataflow execution
model) but do not depend on either directly as of v0 — both are evaluated
as a *library* dependency in a follow-up spike before committing; this ADR
commits to the semantics and execution model, not yet to a specific
upstream crate.

## Consequences
- This is a real build, not a wrapper — budget accordingly. It is the
  second-largest native-engineering investment in the system after the
  IR/compiler itself.
- We get full control over fact provenance tracking (which base facts and
  rule firings produced a derived fact), which the Prove stage needs for
  proof-obligation construction and which an audit trace needs regardless
  of whether proving is invoked.
- We explicitly do not support general stratified Datalog with recursion
  through negation at v0 (standard stratified-negation restriction);
  revisit if a target vertical's policy logic requires it.
