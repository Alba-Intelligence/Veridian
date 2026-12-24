# Collateral management: plan

Status: plan, 2026-12-18 (owner request). Nothing is built. It is not a decision.
Drafted by an advisor agent from a read of the repository. Marks: [V] verified in the repository, [I] inferred or from
general knowledge, [?] a term or fact to check against the source text before use. No paragraph number or figure
here comes from a primary text.

## 1. What collateral management means here

Collateral is cash or securities that one party gives to another to reduce the loss if the other party defaults.
Collateral management computes what must move, records what moved, and reports it.

| Function | Scope | Why |
|---|---|---|
| Variation margin (VM) collateral call calculation: collateral that covers today's mark-to-market | NOW | A pure function of present values we already compute. It fits the calculation graph. |
| Netting set: the trades under one enforceable netting agreement, valued as one amount | NOW | Needed for VM. It is reference data, not a calculation. |
| Collateral agreement terms: threshold, minimum transfer amount (MTA), rounding, independent amount, eligible currencies (CSA = ISDA Credit Support Annex) | NOW, VM terms only | The inputs of the VM formula. Bitemporal reference data. |
| Collateral balance per agreement | NOW, cash in one currency | The collateral call needs the balance already held. |
| Collateral call lifecycle: issue, agree, dispute, settle, fail | NOW, minimal | Has concurrency and failure, so it needs a Quint model (D-055). |
| Eligible collateral and haircuts (CSA term may be "valuation percentage" [?]) | NOW in the test scenarios (user, 2026-12-18) | Mixes of cash, treasuries, bonds with haircuts and G10 foreign currency cash, with ASSUMED terms: see `collateral-scenarios.md`. Needs prices and FX rates as inputs. |
| Initial margin (IM) under the uncleared margin rules: schedule method or ISDA SIMM | LATER | SIMM is licensed [I]. The schedule method needs the regulatory text, not in the repository. |
| Dispute and portfolio reconciliation with the counterparty | LATER | Linear workflow. Allium only. |
| Collateral optimisation (cheapest-to-deliver) | LATER, maybe OUT | Needs inventory, haircuts and costs first. |
| Settlement instructions, substitution, reuse | OUT for now | Operational. Veridian is never the system of record (D-042) and makes no external call (D-047). |
| Repo and securities lending agreements (GMRA, GMSLA) | OUT for now | Different products. The book has OIS swaps and swaptions only [V]. |
| SA-CCR exposure (standardised approach for counterparty credit risk) | LATER, first regulatory user | Same netting set and agreement data. A natural second slice. |
| CVA capital | LATER | Needs counterparty spreads and an exposure first. |
| EMIR and margin-rule compliance reporting | OUT for now | Trade-repository reporting is a different system. We hold no texts. |
| Link to FRTB | NONE direct [I] | FRTB-SA market risk does not use collateral. Collateral affects counterparty credit risk and CVA. Claim no link. |

## 2. What exists and what is missing

Status: this section describes the state before plan step 2 (2026-12-18).

Reusable [V]:
- Bitemporal inputs: `specs/data/01-bitemporal-data.allium` and 01b (corrections, four-eyes). Agreements, balances and
  haircuts fit here.
- `specs/data/16-trade-and-reference-data.allium`: counterparties, legal entities, book hierarchy, reconciliation breaks,
  explicit exclusions. It defines no agreement and no netting set.
- Pricing: `julia/VeridianInstruments` (`present_value`, `girr_delta`, `canonical_value`, `content_hash`). OIS swap and,
  in progress, swaption.
- `julia/VeridianIRSBook` (demo book and market), `julia/VeridianBatch` (batch definition, backward planner),
  worker models `irs:price_chunk`, `irs:value_chunk`, `irs:charge`, `julia/VeridianReport`, `julia/VeridianResults`.
- Control plane: calc_id, calculation store, dispatcher, hosts, trace replay (policy section 7): the pattern for a new
  protocol adapter.
- Texts in `docs/regulatory`: CRR consolidated, CRD, CRR2, CRR3 and the EBA risk indicator list. The parts on counterparty
  credit risk, credit risk mitigation and CVA were not read.

Missing [V]:
- No spec, model or code mentions collateral, collateral call, netting set, CSA, SA-CCR or CVA.
- `Instrument` has `trade_id` but no counterparty or agreement field.
- Scope conflict: `gap-review-2026-11-18.md` and `bcbs239-mapping.md` list counterparty credit risk and XVA as out of
  scope (cite D-002). D-002 itself says only "v1 scope: limited, vanilla IRS, FRTB-SA". Collateral management needs an
  owner decision that widens this.
- [I] No FX market object yet. Multi-currency collateral needs one.

## 3. First slice: variation margin, one netting set, one CSA

Update 2026-12-18 (D-139): the owner accepted all defaults and asked for tests with ASSUMED terms and realistic
scenarios, including mixes of cash, government treasuries, bonds with a haircut and G10 foreign currency cash. So the
slice tests also eligible collateral, haircuts, prices and FX rates as inputs. The assumptions, 24 golden cases and 13
stories are in `collateral-scenarios.md`. New data fixtures: eligible collateral schedule, haircut schedule, collateral
prices, FX rates, collateral inventory by asset. The collateral call stays a check: the counterparty chooses the asset, and Veridian
verifies the value after haircut. An ineligible asset or a missing price or rate rejects the collateral call, naming the asset.

- One counterparty, one netting set (the USD OIS demo book), one CSA with VM terms only (threshold 0, an MTA, a rounding
  amount, USD cash the only eligible collateral), one collateral balance as reference data.
- Graph: price chunks (existing) -> netting-set exposure node (sum of PVs) -> VM collateral call node (credit support amount, then
  delivery or return amount after threshold, MTA and rounding) -> collateral call statement in the report.
- The control plane records the collateral call and runs the minimal lifecycle: issued, agreed, settled, or disputed or failed.

Acceptance, in the style of the IRS demonstration:
0. `devenv shell -- veridian-demo-vm [n_positions] [output.md]` prints a collateral call statement.
1. The distributed run gives the same statement byte for byte as the single-process run.
2. A rerun is all memo hits.
3. About 8 golden cases computed by hand by the owner (below MTA, at MTA, return, rounding up and down, zero exposure,
   negative exposure) match exactly in Decimal.
4. A succession of one trade invalidates only its chunk, the exposure node and the collateral call node.
5. A CSA amendment with a future effective date does not change today's collateral call; a reproduction at the old known_at gives
   the old collateral call.
6. A trade without a netting set, or a CSA with a missing term, is excluded or rejected and listed, never defaulted
   (spec 16 ExplicitExclusions; no silent fallback).
7. The lifecycle replay test passes against the Quint traces, and every negative control diverges.

## 4. Specs, models, code, data, build order

Allium specs (new group `specs/collateral/`, numbers after 31; proposal): 32 collateral agreements (agreement, netting set,
membership, terms, eligible collateral, all as InputSeries); 32b variation margin (contract and invariants); 32c collateral
calls (lifecycle, dispute, settlement, balance). Later: 32d initial margin, 33 SA-CCR, 34 CVA.

Quint model (D-055, D-127): `models/collateral/collateral_call.qnt` is needed. Cases: collateral calls in both directions on one day; a
new valuation while a collateral call is open (supersede rule); a settlement confirmation lost or arriving twice (idempotent
booking); a settlement fail and retry; a balance feed out of order. Candidate invariants: the balance equals the sum of
settled transfers; at most one open collateral call per agreement, payer and valuation date; no transfer counted twice. Dispute
and reconciliation stay Allium only. A later allocation function needs a model: one asset is never promised to two collateral calls.

Julia: new package `VeridianCollateral` (Veridian-only: agreements, netting sets). The pure VM formulas could later be
split into an upstream package if JuliaActuary has none [I, not checked].

Control plane: Ash resources for collateral call and settlement records, lifecycle code written after the model, an adapter
and trace replay (D-059).

Data (bitemporal, specs 01 and 16): agreements and terms, netting-set membership, collateral balances. Later: haircut
schedules, eligible-collateral lists, inventory, FX rates.

Build order (each step sized for one Haiku agent; tests first):
0. Owner answers section 7. A decision entry fixes the scope and amends the reading of D-002.
1. Vocabulary: add the section 5 terms to `docs/design/vocabulary.md`; resolve the clashes there first.
2. Spec 32 with `allium check`. Amend spec 16 so a trade carries counterparty and netting-set references.
3. Spec 32b (VM contract). The owner writes the golden cases into fixtures and reviews them.
4. `VeridianCollateral`: VM formulas. Golden tests first (Decimal, D-015 rounding stated per term).
5. Netting-set exposure from `present_value` per chunk. Test: equals the sum of per-trade PVs of `VeridianIRSBook`.
6. Worker models `collateral:exposure` and `collateral:vm_collateral_call`. Extend `VeridianBatch`. Distributed test and rerun.
7. Spec 32c and `collateral_call.qnt` with negative controls. Run `veridian-spec-check`.
8. Control-plane collateral call records and lifecycle, with trace replay and mutant traces.
9. Collateral call statement in `VeridianReport` and the `veridian-demo-vm` script. Byte-for-byte test.
10. Independent audit of steps 2 to 9 against the specs (not the author). Format, gate, merge.

## 5. Vocabulary

| Term | Reviewer | Meaning | Conflict with a project term |
|---|---|---|---|
| netting set | finance, legal | The trades with one counterparty under one enforceable netting agreement, valued as one amount. | YES. `VeridianIRSBook` uses "net" for the FRTB sum of sensitivities per risk factor. Keep "net sensitivity" there. |
| collateral agreement, CSA | finance, legal | The contract that sets margin terms between two parties. | none found |
| variation margin (VM) | finance | Collateral that covers the current mark-to-market of a netting set. | none |
| initial margin (IM) | finance | Collateral that covers potential future exposure over a close-out period. | none |
| independent amount | finance | A fixed extra amount in a CSA, separate from VM [? overlap with IM]. | none |
| threshold | finance | The exposure below which no collateral call is made. | YES. Spec 13 has an alert kind "threshold". Write "CSA threshold". |
| minimum transfer amount (MTA) | finance | The smallest transfer the agreement allows. | none |
| rounding | finance | Rounding of the transfer amount to a unit, up or down by direction [?]. | YES. D-015 rounds half-even. State the CSA rule per term. |
| credit support amount, delivery amount, return amount | finance [?] | The required collateral, and the amount to send or give back. | none |
| collateral call | finance, operations | A demand for a delivery amount on a valuation date. | Weak: "call" also means a function call or a call option; a bare "call" is never used (D-145). Write "collateral call". |
| credit exposure | finance, credit | The amount lost if the counterparty defaults now, before collateral. | YES. Specs 19d and 22 use "risk exposure amount". Always qualify. |
| eligible collateral, haircut | finance | The assets the CSA accepts, and the percentage cut from their value. | none |
| collateral allocation | finance, operations | The choice of which assets go to which collateral call. | YES. Spec 07c "allocation" is a Slurm host allocation (D-037). Never use the bare word. |
| margin | finance | Collateral exchanged under a CSA. | Weak: spec 07 `walltime_drain_margin`. Use "margin" only for collateral. |
| collateral settlement | finance, operations | The confirmed transfer of collateral. | Models use "settled" for protocol completion. Always write "collateral settlement". |
| dispute | finance, operations | A disagreement over a collateral call amount. | none |
| valuation agent [?] | finance, legal | The party that computes the collateral call. | Spec group "valuation" (09, 17, 18). Use the full term. |
| SA-CCR, CVA | regulatory | Standardised counterparty credit risk exposure; credit valuation adjustment risk capital. | none |
| four-eyes approval of agreement terms | governance | Approval of an entered term by a second person. | Reuse D-007. |

## 6. Risks and unknowns

- Role: is Veridian the calculator of record for collateral calls, or a shadow check of the bank's collateral system? This
  changes everything after step 6. D-042 says Veridian is never the system of record.
- PV basis: the collateral call uses the agreed CSA valuation. The demo PV uses one curve; the discounting must match the CSA
  collateral rate [I]. A mismatch gives wrong collateral calls silently, so make it a stated input.
- Scope creep: IM, SIMM, haircuts, multi-currency and optimisation are each large. Keep slice 1 to cash VM in one currency.
- Legal terms vary by CSA version [I, not checked]. Paragraph meaning must come from the text the owner supplies.
- Dispute rules, for example whether the undisputed amount still moves [I, not checked].
- Texts needed and NOT in the repository (no paragraph numbers given; none checked): EMIR (Regulation (EU) No 648/2012);
  Commission Delegated Regulation (EU) 2016/2251; BCBS-IOSCO margin requirements for non-centrally cleared derivatives;
  Basel Framework chapters on SA-CCR and CVA [?]; ISDA CSA documents, ISDA SIMM (licensed), GMRA and GMSLA (licensed);
  EBA COREP counterparty credit risk templates [?].
- In the repository but not read: the parts of CRR (and CRR3) on credit risk mitigation, counterparty credit risk and CVA.

## 7. Owner questions (recommended default in brackets)

- 0. Does collateral management widen D-002 and the earlier "counterparty credit risk and XVA out of scope" reading?
  [Yes, by a new decision limited to VM in slice 1.]
- 1. Is Veridian the calculator of record for collateral calls, or an independent check? [An independent check that records
  the collateral calls it computes. It issues nothing and makes no external call (as D-047).]
- 2. First slice: cash VM in USD under one CSA with threshold 0? [Yes.]
- 3. First regulatory user after VM: SA-CCR or IM under the margin rules? [SA-CCR: it fits the CRR and EBA focus and
  reuses the netting set.]
- 4. Who owns agreement terms? [A legal or collateral operations data owner. A feed from the collateral system as a
  DataSource (spec 10), with four-eyes (D-007) only for corrections made inside Veridian.]
- 5. Should the CSA collateral rate drive discounting for the VM PV? [Yes, as an explicit input. A missing input rejects
  the run.]
- 6. Separate package `VeridianCollateral`, formulas kept Veridian-only until stable? [Yes.]
- 7. Does the owner supply the CSA, margin-rule and SA-CCR texts before spec 32b? [Yes. No legal or regulatory figure is
  written from memory.]
