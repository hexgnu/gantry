# ADR-0009: Beachhead Market: Regulated Verticals, Final Vertical TBD Pending Research

## Status
Superseded by [ADR-0010](0010-beachhead-vertical-insurance.md).

## Context
"AI grounding" is broad enough to target almost any LLM deployment. Early
direction-setting with the founder narrowed this deliberately to regulated/
high-stakes verticals: healthcare (clinical decision support, SaMD),
financial services (credit/underwriting, model risk management under
SR 11-7), insurance (underwriting, claims), and legal (contract/compliance
review). These were chosen over two broader alternatives: general agentic-AI
safety/governance infrastructure, and a horizontal LLM-hallucination-
mitigation dev-tool.

The reasoning: regulated verticals have (a) externally-imposed audit/proof
requirements that create real budget and urgency rather than optional
"nice to have" governance, (b) existing BRMS/GRC spend to anchor pricing
and sales motion against, and (c) a genuine need for the specific thing
Gantry's Prove stage uniquely offers (a third-party-checkable certificate)
that a generic guardrails product doesn't provide.

## Decision
Beachhead is a regulated vertical, not a horizontal AI-safety or dev-tools
play. The specific vertical (financial services model risk/credit
decisioning vs. insurance claims/underwriting vs. healthcare clinical
decision support vs. legal compliance review) is an open decision pending
the market-sizing and competitive-landscape research, which should surface:
regulatory urgency/timeline per vertical, existing BRMS/GRC budget size per
vertical, sales-cycle length, and whether a credible competitor (e.g.
Imandra in finance) already owns the wedge.

## Consequences
- Example GSL programs, the spec's running examples, and early design
  partner conversations should wait on vertical selection rather than
  guessing: writing financial-services examples now risks throwaway work
  if research points to insurance or healthcare instead.
- This ADR is intentionally left open/unresolved on the one decision that
  most needs real data rather than founder intuition; do not let
  engineering momentum force a default choice before the research lands.
