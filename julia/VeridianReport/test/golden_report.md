# Demonstration report: IRS-OVERNIGHT-DEMO

DEMONSTRATION REPORT: bank-wide denominators below are INVENTED.

- Batch: IRS-OVERNIGHT-DEMO
- Definition hash: e0bd12083e10e68ea58a570b7b1af8969dd6f9e54a05181297f6908b261a496f
- As of: 2026-12-15
- Trades: 20
- Currency: USD

## 1. FRTB GIRR delta charge (MAR21)

Bucket USD: all GIRR risk factors of one currency (MAR21.41). Net delta is the PV change per unit rate, one-sided at 1 bp (MAR21.19), summed over the trades (MAR21.4(2)). Risk weights are Table 1 of MAR21.42 without the MAR21.44 reduction, which is off.

| Tenor (years) | Net delta (USD per unit rate) | Risk weight | Weighted sensitivity (USD per unit rate) | Paragraph |
|---|---|---|---|---|
| 0.25 | -2,036,299 | 0.0170 | -34,617 | MAR21.19, MAR21.42, MAR21.4(3) |
| 0.5 | 0 | 0.0170 | 0 | MAR21.19, MAR21.42, MAR21.4(3) |
| 1 | 25,064,056 | 0.0160 | 401,025 | MAR21.19, MAR21.42, MAR21.4(3) |
| 2 | -80,445,893 | 0.0130 | -1,045,797 | MAR21.19, MAR21.42, MAR21.4(3) |
| 3 | -69,338,171 | 0.0120 | -832,058 | MAR21.19, MAR21.42, MAR21.4(3) |
| 5 | -285,422,556 | 0.0110 | -3,139,648 | MAR21.19, MAR21.42, MAR21.4(3) |
| 10 | 144,158,148 | 0.0110 | 1,585,740 | MAR21.19, MAR21.42, MAR21.4(3) |
| 15 | 261,392,803 | 0.0110 | 2,875,321 | MAR21.19, MAR21.42, MAR21.4(3) |
| 20 | 383,986,182 | 0.0110 | 4,223,848 | MAR21.19, MAR21.42, MAR21.4(3) |
| 30 | -212,054,693 | 0.0110 | -2,332,602 | MAR21.19, MAR21.42, MAR21.4(3) |

Weighted sensitivity = risk weight x net delta (MAR21.4(3)).

| Scenario | K_b (USD) | S_b (USD) | Capital amount (USD) | Paragraph |
|---|---|---|---|---|
| medium | 2,486,485 | 1,701,212 | 2,486,485 | MAR21.4(4), MAR21.6, MAR21.46, MAR21.50 |
| high | 1,351,763 | 1,701,212 | 1,351,763 | MAR21.4(4), MAR21.6, MAR21.46, MAR21.50 |
| low | 3,246,222 | 1,701,212 | 3,246,222 | MAR21.4(4), MAR21.6, MAR21.46, MAR21.50 |

With one bucket there are no cross-bucket terms (MAR21.4(5)), so the capital amount is K_b; S_b is shown for reference.

Charge, the largest of the three scenarios (MAR21.7): **USD 3,246,222**.

Market-risk RWEA = 12.5 x charge = USD 40,577,770 (CRR Article 92(6)(b), see Sources).

## 2. EBA risk indicators (demonstration part only)

The EBA indicators are bank-wide ratios from COREP and FINREP. This report computes only the part contributed by the demo book; the denominators are INVENTED.

| Indicator | Numerator cells | Numerator (USD) | Denominator cells | Denominator (USD, INVENTED) | Ratio |
|---|---|---|---|---|---|
| MKR_6 | C 02.00 r0540 | 40,577,770 | C 02.00 r0010, c0010 | 20,000,000,000 (INVENTED, total RWEA) | 0.0020 |
| MKR_16 | F 10.00 | 46,030,367 | F 01.01 r0380 + F 01.02 r0300 | 100,000,000,000 (INVENTED, total assets plus total liabilities) | 0.0005 |
| MKR_19 | F 10.00, F 11.01, F 11.02 | 46,030,367 | F 01.01 r0380 + F 01.02 r0300 | 100,000,000,000 (INVENTED, total assets plus total liabilities) | 0.0005 |

Fair values of the demo swaps, each swap on its own (dirty present value of the pricer):

| Quantity | USD | Used in |
|---|---|---|
| Assets: sum of positive trade PVs | 18,650,078 | MKR_16, MKR_19 |
| Liabilities: absolute sum of negative trade PVs | 27,380,288 | MKR_16, MKR_19 |
| Gross fair value (numerator of MKR_16 and MKR_19) | 46,030,367 | MKR_16, MKR_19 |

- Ratio = numerator / denominator, to 4 decimals. A ratio outside [0,1] is flagged.
- MKR_6 numerator: 12.5 x GIRR delta charge (CRR Article 92(6)(b)).
- Assumption: every swap is held for trading and none is a hedge. MKR_16 excludes hedges and MKR_19 includes them, so both have the same numerator here.
- The EBA indicators are bank-wide. The numerators above are only the demo book's part, over invented whole-bank denominators.

## 3. Provenance

- VeridianIRSBook: the demo book, its market, net GIRR delta and the charge (`book_charge`).
- VeridianInstruments: pricing of the swaps (`present_value`) and the one-sided 1 bp bump (`girr_delta`, MAR21.19).
- VeridianFRTB: the MAR21 aggregation and the three correlation scenarios. This report reads its `RISK_WEIGHTS`, `weighted_sensitivities`, `within_bucket_charge` and `correlation_matrix` through the module namespace (not exported).
- VeridianBatch: the batch definition, its canonical hash (D-122) and the window.
- VeridianReport: this report (`build_report`, `render_report`).

Batch: IRS-OVERNIGHT-DEMO. Measures: GIRR delta, USD, one-sided bump of 1.0 bp at 10 tenors; GIRR delta charge, USD.
Window from the run instant to the deadline: 50,400 s.

No plan given.

Assumptions and items not implemented:

- Reduced risk weights (MAR21.44) are off by default; the weights are Table 1 of MAR21.42.
- One currency (USD); the book is rejected if it has another.
- No inflation or cross-currency basis risk factors; one SOFR curve; constant fixings (demo market).
- No vega or curvature charge; GIRR delta only, in the three MAR21.6 scenarios.
- Dirty present values (accrued interest included); the as-of date is the curve's.
- The denominators are INVENTED and are not bank data.
- MKR_6 row 0540 of C 02.00 may belong to the pre-FRTB standardised approach in force (the CRR3 simplified templates in docs/regulatory/eba-corep-market-risk list C 18.01 to C 23.01). This is inferred from the cell references; it is not mapped to the FRTB templates, and none exists for sensitivities or for MAR21.
- The cell references are those of the EBA list of risk indicators (file downloaded 2026-12-15 from the European Banking Authority, sheet 8, Market risk), read for MKR_6, MKR_16 and MKR_19.

## Sources

- Regulation (EU) No 575/2013 (CRR), consolidated text of 26.06.2026, read from `docs/regulatory/CELEX_02013R0575-20260626_EN_TXT.pdf`. Article 92(6)(b): "institutions shall multiply the own funds requirements set out in paragraph 4, points (b) to (f), by 12,5". Article 92(4)(b)(i) covers market risk of the trading book, calculated under Title IV.
