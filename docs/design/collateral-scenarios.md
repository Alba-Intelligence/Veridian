# Collateral management: assumed terms and test scenarios

Status: draft, 2026-12-18. Follows D-139 and `collateral-management-plan.md`. Not a decision. Nothing is built.
Marks: [V] verified in the repository (file:line given), [I] inferred or general market knowledge, NOT checked
against a source. ASSUMED: a term chosen for tests only.

## 1. Purpose and rule

We have no real collateral agreement (CSA, ISDA Credit Support Annex) and no regulatory text yet. Tests still need
terms and realistic cases. This file gives them.

- ASSUMED means: we chose this value so that tests can run. It is NOT a rule of an agreement or of a regulation.
  Each one has a reason why it is realistic, and what changes if it is wrong.
- The owner confirms or replaces every assumption (section 9). A confirmed value then cites its source text.
- No legal or regulatory figure is stated here as fact. Market practice is marked [I].
- Use: the golden cases (section 5) become the fixtures of plan steps 3 and 4 (spec 32b, `VeridianCollateral`). The
  stories (section 6) become the inputs of `veridian-demo-vm` and of the acceptance tests of plan section 3. Story
  amounts are produced by one run of the system, reviewed by the owner, then pinned. No PV figure is invented here.
- Every number in sections 4 and 5 is reproduced by scripts in `/home/emmanuel/.claude/jobs/f34f6f29/tmp/scen/`:
  `golden.jl` (G-01 to G-12, integer cents), `mix.jl` (G-13 to G-24, exact rationals), `book_mix.jl` (book facts
  of section 2, a replica of the demo generator). No floating point is used.

**Scope change (owner, 2026-12-18).** Eligible collateral, haircuts and FX (foreign exchange) rates move from LATER
(plan section 1) into the test scenarios. The slice-1 acceptance list and the fixture list of the plan must grow
(section 7). The plan file is updated separately.

## 2. Demo book facts (verified)

- One generator: `demo_book(n; as_of = 2026-12-15, seed = 1)` [V `julia/VeridianIRSBook/src/demo_book.jl:3,54`; other files below are in the same `src/` unless a path is given].
  The demo script uses n = 1000 by default [V `julia/VeridianReport/bin/demo.jl:10`].
- All trades are USD overnight index swaps on SOFR; currency default USD [V `ois_trades.jl:11`].
- Notional: whole dollars, 1,000,000 to 50,000,000 [V `demo_book.jl:41`]. Fixed rate 2.50% to 4.50% in 1 bp steps
  [V `demo_book.jl:42`]. Residual maturity 1 to 30 years [V `demo_book.jl:29`]. Direction pay or receive, 50/50 draw
  [V `demo_book.jl:40`]. 20% seasoned, 10% forward start drawn, 70% spot [V `demo_book.jl:32-38`].
- Demo curve 3.40% to 4.20% zero, fixings 3.1% [V `demo_market.jl:4-5`].
- PV is from the holder's side: pay_fixed PV = overnight leg minus fixed leg [V `julia/VeridianInstruments/src/ois.jl:183`].
- Mix for seed 1, by an independent replica of the generator (`book_mix.jl`, not by the package itself):
  n = 20: 11 pay_fixed, 9 receive_fixed; n = 1000: 478 pay_fixed (notional 12,111,801,607), 522 receive_fixed
  (notional 13,995,390,743), notional 1,075,779 to 49,977,816.
- Net PV of the book for n = 1000, from the holder's (the bank's) side: -167,765,035.37, so the bank owes and posts
  collateral. Figure reported by the main agent from the demo run [not re-run for this note]. Q-01 is answered by the
  owner (D-141): the bank may post, and the demo has two books (S-14, S-15).

## 3. Assumption table

| Id | Term | Assumed value | Why realistic | If wrong |
|---|---|---|---|---|
| A-01 | Parties | The bank (Veridian's side) and one counterparty, "CP-1". | Slice 1 of the plan. | More parties: one agreement each. |
| A-02 | Currency of the agreement (base currency) | USD. All collateral calls in USD. | Book is USD only [V]. | FX on the exposure. |
| A-03 | Netting set | The whole demo book: all trades, one counterparty. | Simplest real case. | Membership fixture changes. |
| A-04 | CSA type | Two-way variation margin (VM) CSA. VM: collateral that covers today's mark-to-market. | [I] Usual between banks and large counterparties. | One-way CSA: one direction only. |
| A-05 | CSA threshold T (netting set exposure that is not collateralised), both parties | 0 USD. | D-139; [I] usual for VM today. | R changes (G-11 tests the formula). |
| A-06 | Minimum transfer amount (MTA), both parties, both directions | 500,000 USD. | [I] Order of size often seen. | Below-MTA cases move. |
| A-07 | Rounding unit | 10,000 USD. Delivery amount rounded UP, return amount rounded DOWN. | [I] Usual pattern. | G-03 to G-05, G-10 change. |
| A-08 | Independent amount IA | 0 in slice 1. | No initial margin in slice 1. | R gains IA. |
| A-09 | Valuation date | Every USD business day. | [I] Daily VM is usual. | Fewer collateral calls. |
| A-10 | Valuation time, notification time, settlement lag | Out of scope. | Not a calculation. | Lifecycle model only. |
| A-11 | CSA collateral rate (interest on cash collateral) | Flat 4.30% a year, an explicit input. | [I] SOFR-like level. | PV basis changes. |
| A-12 | PV basis | Slice 1 discounts on the demo curve and says so on the statement. A later step discounts at A-11. A missing rate input rejects the run (D-139 (5)). | Plan risk "PV basis". | Statement wording. |
| A-13 | Disputes | None, except story S-09. | Keep slice 1 small. | More lifecycle cases. |
| A-14 | Calendar | USD business days (US_GOV calendar of the demo). | Book uses it [V `ois_trades.jl`]. | Dates move. |
| A-15 | Bank posting collateral | The bank may post (D-141, owner). Slice 1 computes collateral calls in both directions: the bank receives, returns or posts collateral by the rule of section 4. The details (signed R, held and posted pools, delivery or return by sign, one net transfer) are PROPOSED by the main agent. Was: "not supported: bank would post" (retired). | Two-way VM CSA (A-04); the demo has a receiving book and a posting book (S-14, S-15). | Split transfers or other rounding per direction change G-33, G-34. |
| A-16 | Eligible collateral schedule | USD cash; US Treasuries (UST) in four residual-maturity bands; investment-grade (IG) corporate bonds, one band; EUR, GBP, JPY, CHF cash. | [I] Typical shape of a schedule. | Schedule fixture changes. |
| A-17 | Haircut (percentage cut from market value) | USD cash 0; UST up to 1 y 0.5%; 1 to 5 y 2%; 5 to 10 y 4%; over 10 y 6%; IG corporate 10%; foreign cash 0 (asset). | [I] Longer and riskier assets get larger cuts. | All mixed cases change. |
| A-18 | FX haircut (extra cut on cash not in USD) | 8%, ADDED to the asset haircut. | [I] Figure of this size is often seen. Not checked. | G-16, G-17, G-23 change. |
| A-19 | Concentration limit | IG corporate bonds count for at most 25% of the pool value after haircut, before this limit. The excess counts zero and is listed. | [I] Limits of this kind exist. | G-24 changes. |
| A-20 | Prices | Mid prices per 100 face, dirty (with accrued interest), as of the valuation date, an input. | [I] Usual valuation basis. | Values change. |
| A-21 | FX rates on 2026-12-15 (USD for one unit) | EUR 1.0850; GBP 1.2700; JPY 0.0067; CHF missing on purpose (G-21). | Round, realistic levels [I]. | FX cases change. |
| A-22 | Asset outside the schedule, missing price, missing FX rate, security with no maturity date | The collateral call is rejected and the asset is named. Never valued at zero, never defaulted. A security with no maturity date is outside the schedule (ineligible, D-142, G-41). No FX rate is needed for USD (G-40). | CLAUDE.md: no silent fallback. | none |
| A-23 | Rounding of the pool value | Pool value after haircut, rounded once at the total, to the cent, half-even (D-015). | Project rule D-015. | G-23 changes. |
| A-24 | Who chooses the asset | The counterparty chooses which eligible asset to deliver. The check only verifies the value after haircut. It does not choose. | [I] Usual: the giver chooses. | Allocation logic needed. |
| A-25 | Swaption volatility (story S-07) | Normal (Bachelier) volatility 80 bp = 0.0080. | [I] Realistic USD level. | S-07 amounts. |

What the real CSA would fix: A-04 to A-11, A-13, A-15 to A-19, A-22 to A-24 (schedule, haircuts, MTA, rounding,
thresholds, rate, dispute, who chooses). A-20 and A-21 come from market data feeds, not the CSA.

## 4. The collateral call formula (ASSUMED)

The bank may post collateral (D-141, decided by the owner). The two-way details below are PROPOSED by the main agent
as ASSUMED market practice [I], pending the owner; the real CSA text decides. Specs: 32b (the collateral call), 32d (rejections),
32e (pool value).

Terms, each defined once:
- E: netting set exposure. Net PV of the netting set from the bank's side. Positive means the counterparty owes the
  bank. A netting set with no included trade has E = 0.
- T_c, T_b: CSA thresholds of the counterparty and of the bank (both 0, A-05).
- IA_c, IA_b: independent amounts (both 0, A-08).
- R: credit support amount, signed. Positive: the counterparty must cover the bank (the bank should hold collateral).
  Negative: the bank must cover the counterparty (the bank should post collateral).
- V held: value after haircut of the collateral the bank holds (received from the counterparty). V posted: value after
  haircut of the collateral the bank has posted (held by the counterparty). Both by section 4.1, in USD.
- B: collateral position, B = V held - V posted.
- D: the difference, D = R - B. Positive: collateral moves to the bank, paid by the counterparty. Negative: collateral
  moves to the counterparty, paid by the bank.

Rule:
1. R = max(0, E + IA_c - T_c) - max(0, -E + IA_b - T_b).
2. B = V held - V posted. D = R - B.
3. If D = 0 or |D| < MTA: no collateral call. If |D| = MTA or more: a collateral call. (MTA tested on |D| before rounding, the same in both
   directions.)
4. Delivery or return. A DELIVERY when R and D have the same sign: |D| rounded UP to 10,000. Otherwise (R = 0, or R
   and D of opposite signs) a RETURN: |D| rounded DOWN to 10,000. The four cases:
   - R > 0, D > 0: the counterparty delivers to the bank.
   - R >= 0, D < 0: the bank returns held collateral it does not need.
   - R < 0, D < 0: the bank delivers (posts) to the counterparty.
   - R <= 0, D > 0: the counterparty returns collateral the bank over-posted.
5. If the rounded amount is 0: no collateral call, never a collateral call of 0.
6. One net transfer. When the bank holds collateral but R is negative, the return of what it holds and the new posting
   are one delivery by the bank (G-34). Netting the two legs is ASSUMED; the owner may want them split.
With posted collateral 0 and R >= 0 this is exactly the one-way rule of D-140.

### 4.1 Value of a collateral pool (ASSUMED)

The same rule values each pool, held and posted, with the same schedule (ASSUMED symmetric, D-141, PROPOSED).
V = sum over assets of market value x (1 - asset haircut - FX haircut) x FX rate, with:
market value = cash amount, or face x price / 100; FX haircut 0 for USD; FX rate = USD for one unit. For USD itself
the rate is 1 by definition: it is not read and not needed, and a USD row in the rate table is ignored (G-40).
Then the concentration limit (A-19) removes the excess, and the total is rounded once (A-23).
Any asset outside the schedule, a missing price, or a missing FX rate for a foreign currency rejects the collateral call and
names the asset (A-22). A security with no maturity date cannot be placed in a residual maturity band, so it is
outside the schedule: an ineligible asset (D-142, G-41). A currency with no known minor unit, as the base currency or
in an eligible collateral line, is an invalid term with sub-reason unknown_currency (D-142, G-42).
Substitution: the counterparty swaps one asset for another. The check verifies that V after the swap still covers R
(the collateral call is recomputed; it does not change if V does not change).

Points the owner answered for tests (D-140, D-142, section 9), still to confirm against the real CSA:
- MTA on the net amount D, the same for both directions; tested before rounding; a return rounds down. Decided
  (D-142): a return that rounds below the MTA is still made (for example MTA 505,000, |D| 509,000, unit 10,000:
  return 500,000).
- A full return that rounding cuts (G-12 leaves 4,567.89 held) is allowed.
- Haircuts are added; the concentration limit is measured on the pool value before the limit.
Still open (D-141, PROPOSED): one net transfer or two legs (G-34); the same schedule for posted collateral; whether an
empty netting set needs its own outcome.

## 5. Golden cases (exact, Decimal, cents)

Defaults: T = 0, IA = 0, MTA 500,000.00, rounding 10,000.00. Amounts in USD. Collateral held is USD cash in G-01 to G-12.

| Id | E | V (held) | Other | Expected | Tests |
|---|---|---|---|---|---|
| G-01 | 499,999.99 | 0.00 | | no collateral call (D 499,999.99) | below MTA |
| G-02 | 500,000.00 | 0.00 | | delivery 500,000.00 | exactly MTA collateral calls |
| G-03 | 500,000.01 | 0.00 | | delivery 510,000.00 | just above, round up |
| G-04 | 3,456,789.12 | 1,000,000.00 | | delivery 2,460,000.00 | delivery rounds up |
| G-05 | 2,000,000.00 | 3,456,789.12 | | return 1,450,000.00 | return rounds down |
| G-06 | 0.00 | 2,500,000.00 | | return 2,500,000.00 | zero netting set exposure, full return |
| G-07 | -750,000.00 | 0.00 | | delivery 750,000.00, payer bank (R -750,000.00, D -750,000.00; D-141: the bank may post. Was: REJECT "bank would post") | negative netting set exposure |
| G-08 | 4,200,000.00 | 4,200,000.00 | | no collateral call (D 0.00) | collateral exactly right |
| G-09 | 1,000,000.00 | 1,499,999.99 | | no collateral call (D -499,999.99) | return below MTA |
| G-10 | 987,654,321.09 | 950,000,000.00 | | delivery 37,660,000.00 | large netting set exposure |
| G-11 | 3,250,000.50 | 1,500,000.00 | T_c 1,000,000.00 | delivery 760,000.00 | CSA threshold of the counterparty (outside slice-1 terms; formula test) |
| G-12 | 0.00 | 1,234,567.89 | | return 1,230,000.00; 4,567.89 stays held | rounding cuts a full return |
| G-25 | -100,000.00 | 0.00 | | no collateral call (R -100,000.00, D -100,000.00 below MTA) | below the MTA on the bank side: no collateral call by the MTA rule (no special case since D-141) |
| G-26 | 0.00 | 1,234.00 | MTA 0.00 | no collateral call (return rounds down to 0.00; never a collateral call of 0) | amount rounding to zero |
| G-27 | 1,000,000.00 | 0.00 | rounding unit missing, or 0.00 | REJECT, names "rounding_unit" (missing_term or invalid_term) | rounding unit missing or not above zero |
| G-28 | 1,000,000.00 | USD cash 1,000,000; T_c 250,000.00, T_b 500,000.00, IA_c 5,000,000.00, IA_b 3,000,000.00 | 1,000,000.00 (R 4,250,000.00) | delivery 3,250,000.00 | ASSUMED: all four CSA amounts nonzero, both sides of R (drop any one and the collateral call changes) |
| G-29 | -2,000,000.00 | none; T_c 500,000.00, IA_c 5,000,000.00 | 0.00 (R 500,000.00) | delivery 500,000.00 (= MTA) | ASSUMED: negative netting set exposure, the counterparty side carries R |
| G-30 | 1,506,415.41 | JPY cash 50,001,250 twice (308,207.705 each) | 616,415.41 (per line rounding: 616,415.40) | delivery 890,000.00 (per line rounding: 900,000.00) | ASSUMED: the total is rounded once, not each line |
| G-31 | 2,975,000.00 | EUR cash 2,000,000 with haircut 1% (EUR cash line), FX haircut 8% | 1,974,700.00 (multiplied: 1,976,436.00) | delivery 1,010,000.00 (multiplied: 1,000,000.00) | ASSUMED: haircuts added (9%), not multiplied (8.92%) |

G-28 to G-31 are ASSUMED additions of the audit that followed the first fixtures (they are not in the owner's note; they
belong with G-25 to G-27 until the owner confirms them). Their values were derived by hand and checked by the scratch
script `/tmp/vc_scratch/new_golden.jl` (plain rational arithmetic, no package code), which prints the same R, D, V and
amounts.

Decision trail: G-01 to G-24 follow D-140 (which accepted Q-01 to Q-09 only), except G-07, which changed under D-141.
The owner decided that the bank may post (D-141): the rejection "bank would post" is retired and G-07 becomes a
delivery by the bank. G-25 to G-27 are
PROPOSED rulings of the main agent, added on 2026-12-18 with the audit fixes of specs 32b and 32d: an amount that rounds
to 0 is no collateral call; a rounding unit that is missing or not above zero rejects naming it; G-25 is now plain no collateral call by the MTA
rule. They are PENDING the owner's confirmation (open question in spec 32d). In short: G-01 to G-24 per D-140 (G-07
per D-141); G-25 to G-40 per D-141, PROPOSED; G-41, G-42, Q-03 and the S-14 mirror book ACCEPTED by the owner
(D-142). The first reproduction, before D-141, was
`/home/emmanuel/.claude/jobs/f34f6f29/tmp/scen/golden_amended.jl` (integer cents, no floating point).

Two-way rule (D-141, PROPOSED by the main agent as ASSUMED market practice [I], pending the owner; the real CSA text
decides; specs 32b, 32e): B = V held - V posted, each pool valued by section 4.1 with the same schedule (ASSUMED
symmetric); D = R - B; D > 0 the counterparty pays, D < 0 the bank pays; a DELIVERY (rounded up) when D and R have the
same sign, otherwise a RETURN (rounded down); MTA on |D| before rounding; a rounded amount of 0 is no collateral call. With posted
collateral 0 and R >= 0 this is the one-way rule above. G-01 to G-31 recomputed under it with posted collateral empty
are identical to the tables above except G-07 (a delivery by the bank); among the others the payer is the counterparty
for every delivery and the bank for every return. Reproduced, with G-32 to G-39, by `/home/emmanuel/.claude/jobs/f34f6f29/tmp/scen/golden_two_way.jl`
(Rational{BigInt} values, BigInt cents, no floating point; G-20 to G-22 are lookups and are not recomputed there).

| Id | E | Held (V held) | Posted (V posted) | Other | Expected | Tests |
|---|---|---|---|---|---|---|
| G-32 | -2,456,789.12 | none (0.00) | none (0.00) | | delivery 2,460,000.00, payer bank (R -2,456,789.12, D -2,456,789.12) | bank posts, rounded up |
| G-33 | -1,000,000.00 | none (0.00) | USD cash 3,000,000 (3,000,000.00) | | return 2,000,000.00, payer counterparty (B -3,000,000.00, D 2,000,000.00) | counterparty returns over-posted collateral, rounded down |
| G-34 | -1,500,000.00 | USD cash 4,000,000 (4,000,000.00) | none (0.00) | | delivery 5,500,000.00, payer bank (D -5,500,000.00) | one net transfer: the bank returns its held 4,000,000.00 AND posts 1,500,000.00 as a single delivery of 5,500,000.00 rounded up; netting the two legs is ASSUMED (open question in 32b: the owner may want them split) |
| G-35 | -3,000,000.00 | UST 1-5 y face 1,000,000 at 98.50 (965,300.00) | EUR cash 2,000,000 (1,996,400.00); UST 5-10 y face 1,000,000 at 101.25 (972,000.00); total 2,968,400.00 | | delivery 1,000,000.00, payer bank (B -2,003,100.00, D -996,900.00) | both pools with haircuts, foreign cash and FX haircut on the posted side |
| G-36 | -2,000,000.00 | none (0.00) | USD cash 1,600,000 (1,600,000.00) | | no collateral call (D -400,000.00 below MTA) | below MTA on the bank side |
| G-37 | -3,123,456.78 | none | none | T_b 1,000,000.00, IA_b 500,000.00, IA_c 200,000.00 | delivery 2,630,000.00, payer bank (R -2,623,456.78) | bank-side threshold and independent amount with R < 0 |
| G-38 | 1,000,000.00 | none (0.00) | version absent | | REJECT missing_input "collateral_inventory_posted" | absent posted inventory is never zero |
| G-39 | 1,000,000.00 | none (0.00) | empty version (0.00) | | delivery 1,000,000.00, payer counterparty | empty posted inventory is a real zero |

G-32 to G-39 are PROPOSED (D-141 two-way rule), pending the owner like G-25 to G-31.

Three more input cases. G-40 is PROPOSED under D-141, pending the owner. G-41 and G-42 follow rulings the owner
ACCEPTED (D-142). Valuation date 2026-12-15, base currency USD, schedule A-16 and A-17. Reproduced by
`/home/emmanuel/.claude/jobs/f34f6f29/tmp/scen/golden_g40_g42.jl`, which also does the FX lookup, the match to a
maturity band and the minor-unit check (Rational{BigInt}, no floating point; residual maturity counted ACT/365F, away
from band edges; ISO 4217 minor units USD, EUR, GBP, CHF 2 and JPY 0). The script also re-runs G-16 and G-21 as
controls: both give the results in the tables of this section.

| Id | E | Held | Other | Expected | Tests |
|---|---|---|---|---|---|
| G-40 | 1,000,000.00 | USD cash 400,000 (400,000.00) | FX table has EUR 1.0850 and no USD row | delivery 600,000.00, payer counterparty (D 600,000.00). The same with a USD row of 1.2000: the row is ignored | USD needs no FX rate: its rate is 1 by definition, never read |
| G-41 | 1,000,000.00 | UST face 1,000,000 at 99.00, asset_ref "UST-NOMAT", no maturity date | | REJECT ineligible_asset, asset "UST-NOMAT" (with a maturity of 2029-12-15: band 1-5 y, V 970,200.00, D 29,800.00, no collateral call) | a security that cannot be placed in a residual maturity band is not eligible (D-142) |
| G-42 | 1,000,000.00 | USD cash 400,000 | base currency "XYZ" (no known minor unit); variant: base USD with an eligible collateral line in "XYZ" | REJECT invalid_term, sub-reason unknown_currency, item "currency XYZ" (both variants) | a currency with no known minor unit cannot be rounded, so the term is unusable (D-142) |

Collateral mixes. Prices per 100 face; FX on 2026-12-15 (A-21). V is computed by the rule of section 4.1.

| Id | E | Pool | V | Expected | Tests |
|---|---|---|---|---|---|
| G-13 | 3,600,000 | USD cash 3,000,000 | 3,000,000.00 | delivery 600,000.00 | cash only |
| G-14 | 4,000,000 | USD cash 1,000,000; UST 1-5 y face 2,000,000 at 98.50 | 2,930,600.00 | delivery 1,070,000.00 | cash plus treasury |
| G-15 | 5,000,000 | UST 5-10 y face 5,000,000 at 101.25; IG corp face 1,000,000 at 99.00 | 5,751,000.00 | return 750,000.00 | treasury plus bond |
| G-16 | 2,600,000 | EUR cash 2,000,000 | 1,996,400.00 | delivery 610,000.00 (no collateral call without FX haircut: D 430,000.00) | FX rate and FX haircut |
| G-17 | 2,000,000 | USD cash 500,000; UST to 1 y face 1,000,000 at 99.80; GBP cash 400,000; JPY cash 100,000,000 | 2,576,770.00 | return 570,000.00 | four-asset pool |
| G-18 | 2,461,000 | UST 1-5 y face 2,000,000 at 100.00 | 1,960,000.00 | delivery 510,000.00 (no collateral call without haircut: D 461,000.00) | haircut lifts D over MTA |
| G-19 | 2,459,999.99 | same as G-18 | 1,960,000.00 | no collateral call (D 499,999.99) | haircut, just below MTA |
| G-20 | 1,000,000 | USD cash 500,000; ACME common stock 10,000 at 50.00 | none | REJECT, names "ACME common stock" | ineligible asset |
| G-21 | 1,000,000 | USD cash 500,000; CHF cash 1,000,000 | none | REJECT, "missing FX rate CHF/USD on 2026-12-15" | missing FX rate, never zero |
| G-22 | 1,000,000 | UST 1-5 y face 1,000,000, no price | none | REJECT, "missing price for UST F" | missing price, never zero |
| G-23 | 808,207.70 | JPY cash 50,001,250 | 308,207.70 (exact 308,207.705, half-even) | delivery 500,000.00 (half-up would give D 499,999.99: no collateral call) | rounding of the pool value decides the MTA edge |
| G-24 | 2,000,000 | USD cash 1,000,000; IG corp face 1,000,000 at 100.00 | 1,475,000.00 (excess 425,000.00 listed) | delivery 530,000.00 (no collateral call without the limit: D 100,000.00) | concentration limit |

## 6. End-to-end stories on the demo book

Book: `demo_book(n)` with seed 1, market `demo_market(2026-12-15)`, terms A-01 to A-25. Amounts are produced by one run,
reviewed by the owner, then pinned. The bank may post (D-141): a negative net PV gives a collateral call paid by the bank, not a
rejection. S-01 to S-13 run on either book of S-14 and S-15.

- S-01 Day one. A new netting set, no collateral held or posted. Expected: one delivery collateral call: by the counterparty on
  the receiving book (S-14), by the bank on the posting book (S-15). First collateral call.
- S-02 Rates up 25 bp, parallel, on all curve nodes. Trades unchanged. A pay_fixed trade gains when rates rise [V
  `ois.jl:14,183`]. The book's net change is NOT known: receive_fixed notional is larger (section 2), which suggests a
  loss [I], but maturities weigh in. Pinned by the run. Expected: a collateral call or a return of the sign the run shows.
- S-03 A small move (for example 1 bp) whose change in E is below the MTA. Expected: no collateral call. Choose the size after S-02.
- S-04 One trade matures or is terminated (a succession). Expected: only its chunk, the exposure node and the collateral call
  node recompute; all else is a memo hit (plan acceptance test 4).
- S-05 A CSA amendment (MTA 500,000 to 250,000) recorded today, effective in 10 business days. Expected: today's collateral call
  unchanged; a replay at the old known_at gives the old collateral call (acceptance test 5).
- S-06 One trade with no netting set, and a second CSA with no MTA. Expected: the trade excluded and listed; the CSA
  rejected and listed; nothing defaulted (acceptance test 6, spec 16 ExplicitExclusions [V]).
- S-07 A swaption is added: European payer swaption, 1 year into a 5-year OIS swap, normal volatility 0.0080 (A-25),
  priced by `present_value(::Swaption{OisSwap}, ...)` [V `julia/VeridianInstruments/src/swaption_pricing.jl:95`]. Expected: E includes it; a
  book with two instrument kinds still gives one statement.
- S-08 (lifecycle, Quint model) A collateral call is issued. Before it is settled, a new valuation arrives. Expected: the supersede
  rule of `collateral_call.qnt` applies; at most one open collateral call per agreement, direction and valuation date.
- S-09 (lifecycle, Quint model) The counterparty disputes the collateral call by an amount. ASSUMED [I]: the undisputed part
  still moves. The owner confirms (Q-07).
- S-10 Treasury price fall. Pool: USD treasuries only. Prices fall 2 points; trades unchanged. Expected: V falls, a
  delivery collateral call rises with no trade change; only the pool value and collateral call nodes recompute.
- S-11 FX move. Pool: EUR cash. EUR/USD falls from 1.0850 to 1.0500. Expected: V falls; a collateral call if the change passes the MTA.
- S-12 Substitution. The counterparty replaces USD cash by UST with the same value after haircut. Expected: collateral call
  unchanged (no collateral call); the pool fixture changes; the check records the substitution.
- S-13 Downgrade. An IG corporate bond becomes ineligible from a future effective date (recorded today). Expected:
  today's collateral call unchanged; from the effective date the bond is rejected and listed, and the collateral call excludes it; replay
  at the old known_at gives the old result (bitemporal).
- S-14 The bank receives collateral (D-141). The book is the demo book with every trade's direction turned round, so
  its net PV from the bank's side is +167,765,035.37 for n = 1000 (the mirror of S-15). The counterparty owes the bank
  and delivers collateral to it. Day one, with no collateral held: a delivery by the counterparty of 167,770,000.00
  (R rounded up to 10,000). The mirror is a demo construction: it is not a second real portfolio. The owner accepted
  it for the "bank receives" demo (D-142).
- S-15 The bank posts collateral (D-141). The book is the demo book as priced, from the holder's (the bank's) side:
  net PV -167,765,035.37 for n = 1000. The bank owes the counterparty and posts collateral to it. Day one, with no
  collateral posted: a delivery by the bank of 167,770,000.00 (|R| rounded up to 10,000). Later days: when the bank
  has posted too much, the counterparty returns the excess (as G-33).
The day-one amounts of S-14 and S-15 follow from the reported net PV by the rule of section 4 (T = 0, IA = 0, nothing
held or posted), checked by `/home/emmanuel/.claude/jobs/f34f6f29/tmp/scen/golden_two_way.jl`; the net PV itself is
pinned by the run, then the owner reviews it.

## 7. Data to create (fixtures; names only)

All are bitemporal input series (spec 01): each version has an effective date and a known_at.
- `csa_terms.<agreement>`: thresholds, MTA, rounding unit and directions, IA, collateral rate, base currency.
- `netting_set_membership.<netting_set>`: trade ids per netting set.
- `eligible_collateral_schedule.<agreement>`: asset classes and maturity bands.
- `haircut_schedule.<agreement>`: asset haircut per class and band, FX haircut, concentration limits.
- `collateral_prices.<date>`: mid dirty prices per security.
- `fx_rates.<date>`: USD per unit, per currency.
- `collateral_inventory.<agreement>`: collateral held by the bank, by asset (cash per currency, securities by face,
  each with its form and, for a security, its maturity date).
- `collateral_inventory_posted.<agreement>`: collateral posted by the bank, same shape (D-141). An absent version is a
  rejection; an empty version is zero.
- `golden_cases_vm.<version>`: G-01 to G-42, inputs and expected results.
New acceptance tests for slice 1: pool value equals the sum of section 4.1 by hand; an ineligible asset, missing
price or missing FX rate rejects and names the asset; a substitution with equal value leaves the collateral call unchanged.

Owner checklist before pinning a story:
- Every term used is in the table with its ASSUMED label and source "none yet".
- The run's E, V, D and collateral call are shown with the trade count and the as_of.
- The sign of E agrees with the PV convention of section 2.
- Distributed and single-process runs agree byte for byte; a rerun is all memo hits.
- Rejections name the item and the reason; no amount is zero by default.

## 8. Not covered

Initial margin, SA-CCR, CVA, interest payment on collateral, settlement instructions, securities in currencies other
than USD, wrong-way risk, collateral choice optimisation.

## 9. Assumptions confirmed by the owner (D-140, 2026-12-18: "Question recommendations accepted")

The recommended answer below is the accepted one. These stay ASSUMED terms until the real CSA and market data feeds
arrive (Q-08). Q-01 was later answered by the owner (D-141): the bank may post.

- Q-01 If the demo book's net PV is negative, what happens? [D-140: keep A-15 (reject) and decide after the first run.
  ANSWERED by the owner, D-141: the bank may post; the demo has two books, one where the bank receives collateral and
  one where it posts (S-14, S-15). The two-way details (section 4) are PROPOSED by the main agent, pending the owner.]
- Q-02 MTA on the net amount, same for both directions? [Yes.]
- Q-03 MTA tested before rounding? [Yes. Confirmed by the owner (D-142): a return that rounds below the MTA is still
  made.]
- Q-04 Return rounded down even when it leaves a small balance (G-12)? [Yes, until the CSA says otherwise.]
- Q-05 Haircuts added, not multiplied (A-18)? [Added.]
- Q-06 Concentration limit base (A-19)? [Pool value before the limit.]
- Q-07 Undisputed part of a disputed collateral call still moves? [Yes, as an assumption only.]
- Q-08 Values of A-06, A-07, A-11, A-17, A-18, A-21, A-25? [Keep until the CSA and market data feeds arrive.]
- Q-09 Pool value rounded once at the total, half-even (A-23)? [Yes, D-015.]
