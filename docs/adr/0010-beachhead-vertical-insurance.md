# ADR-0010: Beachhead Vertical — Insurance Underwriting & Claims

## Status
Superseded by [ADR-0024](0024-beachhead-vertical-telecom.md)

## Context
ADR-0009 deferred the specific regulated-vertical choice (financial
services, insurance, healthcare, legal) pending market and competitive
research. That research (`docs/research/market-sizing.md`,
`docs/research/competitive-landscape.md`) is now in hand and points
consistently toward one answer:

- **Financial services** has the *least* whitespace: Imandra already has
  Goldman/Citi-grade bank relationships and a Solve+Prove product for
  finance specifically (ADR context: competitive-landscape.md §1). Worse,
  SR 11-7 was superseded by SR 26-2 (Apr 2026), which **explicitly excludes
  generative and agentic AI from scope** — the regulatory-urgency argument
  for finance is currently weak, not strong, contrary to initial intuition.
- **Healthcare** has a real and fast-growing trigger (1,614 FDA-authorized
  AI-enabled devices, ~24-27/month), but the direct buyer is ambiguous
  (hospital systems vs. health-IT/EHR vendors), sales cycles in health
  systems are notoriously long, and SaMD clearance is about device
  approval, not an AI-decision-grounding product category per se.
- **Legal** has the weakest sourced data on buyer count, market size, and
  regulatory trigger of the four — insufficient evidence to lead with it.
- **Insurance** has the strongest combination of signals: a concrete,
  near-term regulatory trigger (NAIC AI Model Bulletin adopted in 29 state
  jurisdictions as of Oct 2026, with a new AI Risk Evaluation Supplement
  and a 12-state multistate pilot already running); a dominant,
  displaceable BRMS incumbent in exactly the target workflow (FICO Blaze
  Advisor owns underwriting/credit-decisioning, $822M FY2025 software
  revenue, with no LLM or formal-proof story); and no neurosymbolic or
  formal-verification competitor found targeting insurance specifically
  (Imandra is finance-only).

Insurance underwriting and claims decisions also map cleanly onto the four
pipeline stages: policy/applicant facts and claim history (Infer), rate/
eligibility and reserve-optimization constraints (Solve), approve/deny/
route-to-manual-review decisioning against underwriting guidelines
(Decide), and certification that a decision complied with the applicable
state's NAIC-bulletin-driven AI governance requirements (Prove) — a direct,
legible match between the regulatory ask ("show your AI decision was
governed and compliant") and what Gantry's Prove-stage certificate is.

## Decision
Gantry's beachhead vertical is **insurance underwriting and claims
decisioning**, specifically targeting P&C and health insurance carriers
(and the InsurTech/claims-platform ISVs selling into them) operating in
NAIC AI Model Bulletin-adopting states. Financial services model-risk
remains a credible second vertical once gen-AI/agentic model-risk
regulation (the anticipated Fed RFI) materializes, but is explicitly
deprioritized for v1 given Imandra's existing position there. Healthcare
and legal are deprioritized for v1 pending clearer buyer-count and
regulatory-trigger data.

## Consequences
- `docs/spec/pipeline-spec.md`'s worked example, early example GSL
  programs under `/examples`, and early design-partner outreach should
  target insurance underwriting/claims workflows, not generic or
  financial-services examples.
- GTM messaging should lead with "NAIC AI Model Bulletin readiness" as the
  concrete, near-term compliance hook rather than a generic "AI governance"
  pitch — this is the most defensible urgency signal found in research.
- FICO Blaze Advisor is the incumbent to study closely for displacement
  strategy and integration/coexistence story (regulated shops rarely rip
  and replace BRMS wholesale — a coexistence story, e.g. Gantry as the
  proof/audit layer sitting alongside an existing Blaze/ODM deployment, is
  likely a faster wedge than a full replacement pitch).
- This is a reversible GTM decision, not a technical lock-in — the
  pipeline architecture (ADR-0003–0007) is vertical-agnostic by design;
  changing beachhead later costs sales/marketing rework, not an engine
  rewrite.
