# Competitive & Technical Landscape

> Research pass, rigorous depth. Produced by an AI research agent with live
> web search. Funding/valuation figures sourced partly from secondary
> aggregators (flagged where so) — treat as directionally correct, not
> audited, until independently verified.

## Executive summary

No one is building exactly this pipeline as a unified product. The closest
real analog — **Imandra** — covers Solve+Prove for finance but has no
LLM-facing Infer/Decide layer and isn't Rust. The best-funded neurosymbolic
plays (**Harmonic AI** $1.45B, **AUI** $750M, **Symbolica** $33M) are all
betting on *replacing* the LLM's reasoning core, not *grounding* an
existing LLM's output against auditable rules — a materially different
pitch. Traditional BRMS incumbents (Drools, ODM, FICO Blaze, Pega — a
$2.3B market) own the Decide layer today but have no LLM story and are
JVM-locked. AI governance vendors (Credo AI, Holistic AI, Arthur) sit one
layer up — policy/monitoring, not symbolic grounding of outputs. The
technical building blocks (Clingo, Z3/cvc5, Lean 4) all have usable Rust
bindings; the real gaps are a production-grade Rust RETE/Drools-equivalent
and Lean-Rust interop maturity — both solvable but unproven at scale.

## 1. Direct/adjacent competitors

**Imandra** — Edinburgh/Austin, founded 2014. $23M early + $31M Series A+
(Coatue, Wells Fargo Strategic Capital). Customers: Goldman Sachs, Citi,
Euronext, TMX, OneChronos, BLOX Markets. Formal verification of financial
protocols (FIX, SWIFT) and trading algorithms; recently positioning as
"neurosymbolic" (genAI + symbolic reasoning) for finance/code
verification/regulatory compliance. **Gap vs. Gantry:** finance-only, no
productized Infer (Rete/Datalog) or Decide (BRMS-style) stages, not Rust,
not cross-vertical. This is the strongest argument *against* financial
services as Gantry's beachhead — Imandra already owns finance-specific
Solve+Prove with bank relationships. [imandra.ai](https://www.imandra.ai/)

**Harmonic AI** — Vlad Tenev/Tudor Achim, founded 2023. $295M across 3
rounds in 14 months; Series C Nov 2025 at $1.45B valuation (unicorn).
"Aristotle" model outputs Lean-4-checked proofs, IMO 2025 gold-medal
performance. A math/reasoning-model company, not an enterprise
grounding/compliance layer — but validates "Lean as trust layer" as a
large-money thesis, and could plausibly move downstream into enterprise
verification later. [Sacra](https://sacra.com/c/harmonic/)

**AUI (Augmented Intelligence Inc.)** — $750M valuation bridge, ~$60M
total raised, GTM partnership with Google (Oct 2024). "Apollo-1" combines
LLMs + neurosymbolic AI for "enterprise-ready, deterministic conversational
AI." **The most dangerous adjacent competitor by valuation/momentum** —
explicitly selling determinism to enterprises with hyperscaler
distribution — but model-centric, not an open/auditable pipeline a buyer
can inspect. [VentureBeat](https://venturebeat.com/ai/the-beginning-of-the-end-of-the-transformer-era-neuro-symbolic-ai-startup)

**Symbolica AI** — ex-Tesla (George Morgan), $33M raised. Neurosymbolic
foundation models via category/type theory for "provably correct structured
outputs." Model-level, not a pipeline/DSL product — overlaps conceptually,
not directly.

**Verses AI** ("Genius" platform) — Active Inference/Bayesian, not
rule/ASP/proof-based. Different technical bet; adjacent category, not a
direct threat to this specific stack.

**Robust Intelligence → Cisco AI Defense** — Acquired by Cisco for ~$400M
(2024), relaunched Jan 2025 as red-teaming/runtime guardrails/AI-BOM. This
is **AI security/guardrails, not formal correctness proof** — a different
problem (blocking bad inputs/outputs vs. proving decisions correct) — but
signals big platform vendors will bundle grounding-adjacent features for
free, a real pricing-pressure risk.

**AI governance layer** (Credo AI, Holistic AI, Arthur AI, Protect AI —
acquired by Palo Alto Networks for $635M Jul 2025) — policy/risk/monitoring
dashboards, not symbolic grounding engines. Potential **channel
partners/acquirers** more than competitors: a regulated buyer may already
own one of these and want Gantry's proof layer to feed into it.

**RelationalAI** — $144.5M raised (incl. Snowflake Ventures/AT&T Ventures
extension, Dec 2025). "Enterprise ontology" + relational knowledge graph
with built-in rules/graph/predictive/prescriptive reasoners, native to
Snowflake. **The closest thing to an Infer+Decide competitor at enterprise
scale** — if it extends into formal proof/compliance certificates, it
becomes serious given Snowflake's distribution. No evidence yet of ASP or
Lean-grade proof output.

**Traditional BRMS incumbents** (Decide layer today, $2.3B market) —
Drools (OSS/JVM, Red Hat wrapper, DMN-compliant), IBM ODM, FICO Blaze
Advisor (dominant in **insurance underwriting/credit decisioning**, $822M
FY2025 software revenue), Pega ($695.9M cloud revenue 2025). None have a
credible LLM-grounding or formal-proof story — the displaceable incumbent
base, but deep regulated-shop embedding means high switching costs and long
sales cycles either way.

## 2. Technical state of the art (2023–2025)

- **LLM + ASP**: active academic area ("LLMs as ASP Programmers",
  self-correcting feedback against solver output, NL→ASP via AMR parsing).
  Academic only — no productized LLM-to-ASP compiler found.
- **LLM + SMT**: survey-stage ("Fusion of LLMs and Formal Methods for
  Trustworthy AI Agents"); Z3 used as counterexample-generator in iterative
  plan-repair loops; **MCP-Solver** (constraint programming exposed to LLMs
  via MCP) is the closest pattern to a product shape — expose a solver as
  a tool-call target.
- **LLM + Lean/theorem proving**: most mature of the three. LeanDojo, Lean
  Copilot, DeepSeek-Prover-V2, Goedel-Prover, Kimina-Prover, Seed-Prover,
  APOLLO — active arms race, math-competition-oriented, now bleeding into
  repo-scale formal verification benchmarks. Real commercial pull
  (Harmonic), most mature LLM tooling — but oriented at generating proofs,
  not consuming business facts to certify a decision.
- **Net assessment**: each stage is individually being proven out in
  research; nobody found chains all four as one spec-to-certificate
  pipeline for enterprise decisions.

## 3. Open-source building blocks

| Component | Status for Rust/Gantry |
|---|---|
| Clingo/Potassco (ASP) | MIT; official `clingo-rs`/`clingo-sys` (Potassco-maintained, updated Jan 2025) + `clingox`. **Solid, low-risk.** |
| Z3 (SMT) | `z3`/`z3-sys` crates, actively maintained. **Solid.** |
| cvc5 (SMT) | official `cvc5-rs`, active (v0.6 tracks cvc5 ≥1.4.0). **Solid**, good cross-check/second-solver option. |
| Lean 4 | No stable, widely-adopted Rust interop yet. `lean-rs`/`lean-rs-sys`, `lean-ffi` (argumentcomputer) exist but read as early/thin. **Highest-risk dependency in the stack** — budget real in-house engineering. |
| Rust Datalog | `ascent` and `crepe` are the actively maintained, proc-macro-based options. `ddlog` (VMware) **archived Nov 2022** — do not depend on it. `CozoDB` reported largely unmaintained by 2025. **Build Infer on `ascent`/`crepe`, not CozoDB/ddlog.** |
| Rust RETE | **The real white-space gap.** `adeschamps/rete` reads as an unmaintained reference impl. `rust-rule-engine` (KSD-CO, GRL syntax) more active but young/single-maintainer. No production-grade Rust RETE/BRMS equivalent exists today — confirms ADR-0004's "build native" decision rather than adopt. |
| Drools | Apache 2.0, JVM. Not embeddable at low latency from Rust — the incumbent to displace, not a dependency (consistent with ADR-0002/0006). |

## 4. White space

Nobody found is doing the full chain as one spec-to-certificate pipeline:
ground facts (Rete/Datalog) → check feasibility/optimize (ASP/SMT) → apply
business policy (rules engine) → emit a machine-checked proof artifact
attached to the decision. Each stage has either (a) research-only
treatment, (b) a single-vertical commercial product (Imandra = finance,
Solve+Prove only), or (c) a model-centric company solving reasoning
generally (Harmonic, AUI, Symbolica, Verses) rather than grounding a
specific decision. The differentiated claim available to Gantry:
**"one DSL, four verifiable stages, one proof artifact per decision,"**
portable across verticals — not locked to one domain the way Imandra is to
finance protocols.

Two genuinely hard, unsolved pieces needing real engineering rather than
integration: (1) a production-grade Rust RETE engine, (2) a mature, stable
Lean 4–Rust interop layer. Both buildable, neither a quick dependency add.

## Key risks

1. **AUI ($750M) and Harmonic ($1.45B)** are well-capitalized and could
   extend downstream into this exact enterprise-grounding pitch — AUI
   already sells "deterministic enterprise AI" with Google distribution,
   an advantage Gantry won't have for years.
2. **RelationalAI**, Snowflake-backed with reasoning capabilities, could
   add a proof/certificate layer faster than Gantry can build distribution
   — it already sits inside enterprise data platforms where regulated data
   lives.
3. **Platform bundling risk**: Cisco (AI Defense) and hyperscalers absorb
   adjacent guardrail/governance capability for free as part of broader
   security/cloud bundles — buyers may settle for "good enough" guardrails
   rather than paying separately for formal proof.
4. **Switching-cost moat cuts both ways**: BRMS incumbents (ODM, FICO
   Blaze, Drools/Red Hat) are deeply embedded in regulated decision
   infrastructure — protects Gantry from fast copying, but means long,
   expensive sales cycles to displace or sit alongside them. FICO Blaze's
   dominance specifically in **insurance underwriting/credit decisioning**
   is the concrete incumbent to plan the GTM wedge against if that vertical
   is chosen (see ADR-0010).
5. **Possible direct prior art**: a GitHub org (`neurosymbolic-ai`)
   publishes a catalog (`symbolic-ai-engines`) spanning nearly this exact
   technology list (Datalog/ASP/SMT/Rete/Lean) as a comparison resource,
   not a product — worth a direct look before assuming clean whitespace.
6. **Funding-figure reliability**: several numbers above came from SEO
   aggregator sites rather than primary sources — directionally correct,
   not audited.

## Implication for vertical choice (feeds ADR-0010)

Financial services is the vertical with the *least* whitespace — Imandra
already has bank relationships and a Solve+Prove story there, and SR 26-2
explicitly excludes gen-AI/agentic AI from scope right now (see
`market-sizing.md` §4), weakening the regulatory-urgency argument for
finance specifically. Insurance has a concrete, near-term regulatory
trigger (NAIC AI Model Bulletin, 29 states, new Nov 2026 supplement), a
dominant but displaceable BRMS incumbent (FICO Blaze Advisor) with no
LLM/proof story, and no neurosymbolic/formal-verification competitor found
targeting it specifically — the strongest combination of urgency, budget
anchor, and whitespace of the four candidate verticals.
