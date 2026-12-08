# Market Sizing — TAM / SAM / SOM

> Research pass, rigorous depth, regulated-vertical framing. Produced by an
> AI research agent with live web search; every figure below is cited or
> explicitly flagged as a founder/analyst estimate. Treat single-number
> claims with suspicion — see "Confidence & gaps." Re-run/refresh before
> using any figure in an investor deck.

## Executive summary

Gantry sits at the intersection of four overlapping software categories —
BRMS/decision management ($1.7–2.7B, 2026), GRC platforms ($23–65B
depending on scope), AI governance software ($0.4–1.1B, 2026, 28–44% CAGR),
and LLMOps/enterprise AI platforms ($7–8B, 2026) — none of which is
"neurosymbolic AI grounding" on its own, because that category doesn't yet
exist as a tracked market.

- **TAM (best-anchor, 2026): ~$12–25B**, growing toward $30B+ by 2028–2030.
- **SAM (regulated-industry AI-decision auditability, 3–5yr horizon):
  ~$1.5–3B**, bottoms-up from ~4,200 FDIC-insured banks, ~5,950 insurance
  carriers, ~417 US hospital systems, plus the health-IT/legal-tech vendors
  selling into them.
- **SOM (realistic 3–5yr obtainable ARR for an early-stage infra startup):
  $15–40M ARR**, benchmarked against Credo AI, Holistic AI, and Robust
  Intelligence (sold to Cisco for ~$400M after ~4 years).

## 1. TAM — adjacent/overlapping markets

| Market | 2026 size (range across sources) | CAGR | Source |
|---|---|---|---|
| AI governance software | $0.35B–$1.1B | 28–44% through 2030/2035 | [GM Insights](https://www.gminsights.com/industry-analysis/ai-governance-market), [Fortune Business Insights](https://www.fortunebusinessinsights.com/ai-governance-market-105975), [Precedence Research](https://www.precedenceresearch.com/ai-governance-market) |
| BRMS / decision management (Drools/ODM/Pega category) | $1.7B–$2.7B | ~9.7–9.9% | [Persistence Market Research](https://www.persistencemarketresearch.com/market-research/business-rules-management-system-market.asp) |
| GRC software (broad eGRC/platform definitions) | $23.3B–$65.2B | 12.2%+ | [Mordor Intelligence](https://www.mordorintelligence.com/industry-reports/governance-risk-and-compliance-software-market) |
| Model risk management (financial) | $6.8–$7.75B (broad); $0.53B (service-only) | — | search aggregate |
| Clinical decision support software | $4.0B–$10.5B | — | [MarketsandMarkets](https://www.marketsandmarkets.com/Market-Reports/clinical-decision-support-systems-market-18085342.html) |
| Legal AI (contract review/compliance) | $2.75B–$5.6B | — | Mordor, NextMSC, Straits Research |
| LLMOps / MLOps platforms | $7.1B–$8.1B | 20.7–21.6% | [Meticulous Research](https://www.globenewswire.com/news-release/2026/11/06/3397619/28124/en/mlops-llmops-platforms-market-size-share-and-industry-analysis-global-forecast-to-2036-agentic-ai-and-governance-fuel-20-7-cagr-reaching-usd-52-29-billion.html) |
| Formal verification tools (standalone) | **No dedicated market tracked** — genuine category gap, not a sourcing failure | — | — |

**Headline TAM anchor:** BRMS ($2B) + AI governance ($0.7B) + the
regulated-relevant slice of GRC (~$7–20B) + the regulated-industry slice of
LLMOps (~$2–3B) → **$12–25B 2026 TAM**. Anything quoted above $30B is
coming from the broadest GRC "platform" definitions, which include far more
than AI-decision verification — don't cite those without the caveat.

## 2. SAM — regulated-buyer, AI-decision-auditability segment

**Buyer counts (US, sourced):**
- FDIC-insured banks: 4,217 active (Oct 2026); realistic buyers are the top
  200–500 with AI/compliance budget. [FDIC via bankregreports.com](https://www.bankregreports.com/banks/)
- Insurance carriers: ~5,954 major operating carriers. [WebFX aggregate](https://www.webfx.com/industries/insurance/insurance/statistics/)
- US hospitals: 6,090–6,093; health systems: 417 — health-IT vendors
  (Epic, Oracle Health, clinical-AI vendors) are arguably the more
  realistic direct buyer than individual hospitals. [AHA Fast Facts 2026](https://www.aha.org/statistics/fast-facts-us-hospitals)
- Legal: no clean buyer count sourced.

**Contract value anchors (BRMS/GRC comparables):**
- IBM ODM: $120K–$1M+/yr, Year-1 TCO floor ≥$540K with integration.
- Pega: $150K–$500K/yr typical, $1M–$8M+/yr for large enterprise.

**SAM estimate:** ~1,500–2,500 realistic buyers globally (top-tier banks +
insurers + health systems + health/legal-tech ISVs) at $150K–$600K/yr once
mature → **~$1.5–3B** over 3–5 years. This is a bottoms-up estimate, not a
sourced market-research figure.

## 3. SOM — 3–5yr obtainable revenue

| Company | Funding/revenue | Notes |
|---|---|---|
| Credo AI | $39.3M total raised | Series A-II $21M, Jul 2024 |
| Holistic AI | Sources conflict ($335M vs ~$15M raised); ~$8–13M/yr revenue estimated | **Data-quality flag — do not cite without independent verification** |
| Robust Intelligence | Acquired by Cisco for ~$400M (Sept 2024) | Real enterprise traction in ~4 years; relaunched as Cisco AI Defense |
| OneTrust (mature ceiling) | $550M ARR (2025), $4.5–5B valuation, $1.13B raised, 14,000+ customers | Illustrates category's multi-decade ceiling, not a 3–5yr target |

**SOM estimate: $15–40M ARR** in 3–5 years with PMF in 1–2 verticals and
9–18 month enterprise sales cycles — the Credo-AI-to-Robust-Intelligence
range, not OneTrust range. Most speculative number in this report: assumes
favorable execution, not market-given.

## 4. Regulatory tailwinds — and their real timelines

- **EU AI Act, high-risk systems**: deadline **pushed from Aug 2026 to Dec
  2027** (standalone) / **Aug 2028** (embedded in regulated products like
  medical devices). Large-enterprise compliance cost $8–15M initial,
  $1–5M/yr ongoing; conformity assessment €20K–150K/system. **Real but
  slower than originally assumed** — budget urgency likely peaks 2027–2028.
- **US banking model risk**: SR 11-7 **superseded by SR 26-2 (Apr 17,
  2026)** — and the new guidance **explicitly excludes generative and
  agentic AI** from scope; regulators have only announced a future RFI.
  **This is a governance vacuum, not a mandate right now** — a "get ahead
  of it" sales argument, not a compliance-forced buy.
- **FDA SaMD / AI-enabled devices**: 1,614 AI-enabled devices authorized as
  of Sept 2026, ~24–27 new clearances/month. Real, fast-growing, concrete
  trigger for health-IT vendors.
- **NAIC AI Model Bulletin (insurance)**: **29 adopting state
  jurisdictions** as of Oct 2026; new **AI Risk Evaluation Supplement**
  adopted Nov 2026 with a 12-state multistate pilot (Jan–Sept 2026). **Among
  the most concrete and near-term regulatory triggers found** — directly
  requires governance/documentation/controls for underwriting and claims AI.

## 5. Pricing/business-model comparables

- BRMS/decision-platform pricing ($120K–$8M+/yr) is the most relevant
  direct analog for how Gantry would price infrastructure.
- OneTrust's scale shows the category can also support volume SaaS pricing
  at lower ACV — a bimodal strategy (platform-fee infra deals for large
  regulated enterprises + lower-ACV SaaS for smaller ISVs) is plausible.
- Robust Intelligence's exit (~$400M after ~4 years) suggests **strategic
  acquisition is a realistic path** well before IPO-scale revenue.

## Confidence & gaps

**Solid:** FDIC/hospital/carrier counts, FDA device counts and pace, EU AI
Act deadline/cost data, SR 11-7→SR 26-2 transition and gen-AI exclusion,
NAIC bulletin adoption count, Robust Intelligence and OneTrust financials,
BRMS pricing bands.

**Triangulated/soft:** every market-size figure above shows 2–5x spread
across research firms by definition — never quote one number without the
methodology caveat. Holistic AI's funding figures are internally
inconsistent — don't cite either without independent verification. "Formal
verification market" isn't a tracked category; any TAM slice attributed to
Lean/SMT specifically is an unsourced estimate, near-zero as a *standalone*
market (it's a product feature, not something buyers search budget for).

**Not researched:** no direct competitor building the full
infer→solve→decide→prove pipeline as one product — either genuine
whitespace, or a sign buyers don't search/budget in these technical terms
(they buy "AI governance" or "clinical decision support," not "neurosymbolic
grounding" — a go-to-market framing risk, see `competitive-landscape.md`).
No data found on actual willingness-to-pay for *provable* vs. merely
*logged/audited* AI decisions — this is the crux assumption of the whole
thesis and is currently unvalidated. International (non-US) buyer counts
not sized in this pass.
