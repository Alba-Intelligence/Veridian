# Gap review against a regulated financial institution's internal platform (2026-11-18)

Task from `open-tasks.md`. Method: the advisor model proposed gaps from its
knowledge of a regulated financial institution's internal platform; each candidate was then checked
against `specs/` by searching the specs. **No spec was changed and no decision
was recorded.** The list is for discussion.

Labels on claims about that platform: **K** known from public sources, **I** inferred,
**U** unsure. All of it is public-source hypothesis, not knowledge of that institution's
internal system, and none of it may be relied on before it is checked. **Reg**
means the gap comes from regulation, not from the platform.

What is taken as known about that platform (K): a Python-based platform for pricing,
trading and risk across front to back office; its
object database is replicated globally; it works on a dependency graph that
recomputes nodes when inputs change, with "tweaks" for scenarios (K for the
lineage, I for that platform itself); code ships through the platform from one shared
codebase (K from public accounts, the controls around it are U).

## Ranked gaps

| # | Area | Gap | Why it matters | How the platform is thought to handle it | Checked in specs |
|---|---|---|---|---|---|
| 1 | Controls | **Numerical impact of a release.** Before activation, rerun EOD under the candidate release and diff reported figures against tolerances. | The gates in specs 05 and 21 approve content, not effect. Memoization makes it cheap: only changed models recompute. | Fast global code push (K); how impact is tested (U). | Not in 05, 21. 14 has a what-if impact for trades only. |
| 2 | Risk model | **Governed scenarios and stress tests.** Versioned scenario sets (historical, hypothetical) applied as input overlays with their own calc_ids, then aggregated. | Base for stress reporting and later IMA/expected shortfall. Spec 14's what-if is one trader's ad-hoc change. | Tweaks on the graph (K lineage, I that platform). | Only the regulatory correlation scenarios in 11. |
| 3 | Risk model | **P&L and P&L explain.** Daily P&L per book, explained by sensitivities times moves, with a reviewed residual. | Product control needs it; IMA P&L attribution and backtesting need it later. | P&L on the platform (K); explain (I). | No P&L in any spec. |
| 4 | Orchestration | **Ephemeral tier for intraday nodes.** Standing views and desk refreshes currently create persisted nodes at every change. | This is the resource growth worry: results that nobody will audit should not live in the calculation store. Needs a rule for which nodes are durable (EOD, regulatory) and which are cache-only (Nebulex in the design document). | Recompute dependents in memory, keep closes and booked results (I). | Spec 02 defers standing views; spec 14 refreshes through the calculation store; v1 has no real-time feeds (D-034), so this is later but shapes the design now. |
| 5 | Data | **Market data quality.** Detect stale, missing and outlier quotes; fall back to previous close or a proxy; carry the flag onto every reported figure. | A quiet bad quote becomes a reported capital number. | I | Only stale corrections (01) and issuer proxies (08). |
| 6 | Risk model (Reg) | **Independent price verification and prudent valuation** (CRR art. 105). | Valuation adjustments reduce own funds, so they feed specs 22 and 19. | U (may live in a product-control system) | Not in any spec. |
| 7 | Controls | **Limits.** Sensitivity and capital limits per desk, a breach workflow, temporary increases. | Standard desk control; alerts exist (13) but not limits. | U | Not in any spec. |
| 8 | User tools | **Quant sandbox.** Candidate models on production inputs and the shared graph without a release. | Today a quant needs a release; the what-if data class is per trader and only for inputs. | One shared environment with IDE and notebooks (K); details U. | Not in any spec. |
| 9 | Operations | **Regional closes and multi-region.** London, New York and Tokyo snapshots, follow-the-sun batch, regional replicas. | Spec 20 has a synchronous standby only; the DR site is an open question there. | Database replicated globally (K); mechanism U. | 03 has calendars; 20 open question. |
| 10 | Controls (Reg) | **BCBS 239 mapping.** A short document mapping the principles to the specs. | The lineage is already strong; the map is missing. | n/a | Not present. |
| 11 | Risk model (Reg) | **Trading/banking book boundary** (MAR12, RBC25). | Decides which positions enter the capital. | n/a | Residual risk add-on and desk standalone are covered in 11; the boundary is not. |
| 12 | Orchestration | **Schedule dependencies.** Chaining jobs. | D-029 ruled it out for v1. List it as "revisit", not as new work. | I | Decided against. |

Out of scope by earlier decision, listed only: trade booking and life cycle as
system of record (D-042), IMA and DRC extensions (D-002), XVA and counterparty
credit risk, general ledger reconciliation.

## How to use this

Pick the gaps to specify. Each chosen gap becomes a task of its own, with the
design questions put to the user, and recorded as a decision after the answers.
New material goes into new files (the size rule).

## Status

Gaps 1 and 4 specified on 2026-11-18: gap 1 as D-067 (spec 24, model `release_impact.qnt`), gap 4 as D-066 (spec 23, model `ephemeral_tier.qnt`). Gaps 2 and 3 followed: gap 2 as D-068 (specs 25, 25b, model `scenario_register.qnt`), gap 3 as D-069 (spec 26, model `pnl_explain.qnt`). Gap 10 (BCBS 239 mapping) is written, `bcbs239-mapping.md`. Gap 5 specified on 2026-11-22 as D-085 (spec 27). Gap 11 specified on 2026-11-22 as D-086 (specs 28, 28b). Gap 6 specified on 2026-11-22 as D-088 (specs 29, 29b). Gap 7 specified on 2026-11-25 as D-089 (specs 30, 30b, 30c). Gap 8 specified on 2026-11-25 as D-090 (spec 31). Deferred: 9; 12 stays "revisit".
