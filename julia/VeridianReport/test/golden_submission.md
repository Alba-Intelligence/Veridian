# Submission view (demonstration): DEMO ENTITY (invented), reference date 2026-12-15

NOT A FILING. This is a demonstration layout of COREP-style templates; no EBA taxonomy version applies. The bank-wide figures are INVENTED.

- Entity: DEMO ENTITY (invented)
- Reference date: 2026-12-15
- Currency: USD
- Framework: a demonstration layout of COREP-style templates; no EBA taxonomy version applies
- Batch: IRS-OVERNIGHT-DEMO; definition hash e0bd12083e10e68ea58a570b7b1af8969dd6f9e54a05181297f6908b261a496f

C DEMO.01 - FRTB general interest rate risk, delta: sensitivities

| Row | 0010 Net delta (USD per unit rate) | 0020 Risk weight | 0030 Weighted sensitivity (USD per unit rate) |
|---|---|---|---|
| 0010 Tenor 0.25 years | -2,036,299 | 0.0170 | -34,617 |
| 0020 Tenor 0.5 years | 0 | 0.0170 | 0 |
| 0030 Tenor 1 years | 25,064,056 | 0.0160 | 401,025 |
| 0040 Tenor 2 years | -80,445,893 | 0.0130 | -1,045,797 |
| 0050 Tenor 3 years | -69,338,171 | 0.0120 | -832,058 |
| 0060 Tenor 5 years | -285,422,556 | 0.0110 | -3,139,648 |
| 0070 Tenor 10 years | 144,158,148 | 0.0110 | 1,585,740 |
| 0080 Tenor 15 years | 261,392,803 | 0.0110 | 2,875,321 |
| 0090 Tenor 20 years | 383,986,182 | 0.0110 | 4,223,848 |
| 0100 Tenor 30 years | -212,054,693 | 0.0110 | -2,332,602 |

C DEMO.02 - FRTB general interest rate risk, delta: capital requirement

| Row | 0010 K_b (USD) | 0020 S_b (USD) | 0030 Capital requirement (USD) |
|---|---|---|---|
| 0010 Medium correlation scenario (MAR21.6) | 2,486,485 | 1,701,212 | 2,486,485 |
| 0020 High correlation scenario (MAR21.6) | 1,351,763 | 1,701,212 | 1,351,763 |
| 0030 Low correlation scenario (MAR21.6) | 3,246,222 | 1,701,212 | 3,246,222 |
| 0040 Delta risk capital requirement, largest (MAR21.7) |  |  | 3,246,222 |

Published templates: cells used by the EBA risk indicators (codes of EBA list sheet 8; row and column labels not transcribed)

| Template | Row | Column | Value | Source |
|---|---|---|---|---|
| C 02.00 | 0010 | 0010 | 20,000,000,000 | INVENTED |
| C 02.00 | 0540 | 0010 | 40,577,770 | CRR Article 92(6)(b) EBA list sheet 8 MKR_6 |
| F 01.01 | 0380 | 0010 | 50,000,000,000 | INVENTED |
| F 01.02 | 0300 | 0010 | 50,000,000,000 | INVENTED |
| F 10.00 | 0010 | 0010 | 18,650,078 | EBA list sheet 8 MKR_16 MKR_19 |
| F 10.00 | 0010 | 0020 | 27,380,288 | EBA list sheet 8 MKR_16 MKR_19 |
| F 10.00 | 0020 | 0010 | 0 | EBA list sheet 8; assumed 0 no hedge |
| F 10.00 | 0020 | 0020 | 0 | EBA list sheet 8; assumed 0 no hedge |
| F 11.01 | 0010 | 0010 | 0 | EBA list sheet 8; assumed 0 no hedge |
| F 11.01 | 0010 | 0020 | 0 | EBA list sheet 8; assumed 0 no hedge |
| F 11.02 | 0010 | 0005 | 0 | EBA list sheet 8; assumed 0 no hedge |
| F 11.02 | 0010 | 0007 | 0 | EBA list sheet 8; assumed 0 no hedge |

## Checks

| Check | Result | Expression | Left | Right |
|---|---|---|---|---|
| CHK1 | PASS | C DEMO.02 r0040 c0030 = largest of r0010 to r0030 c0030 | 3,246,222 | 3,246,222 |
| CHK2 | PASS | C 02.00 r0540 c0010 = 12.5 x C DEMO.02 r0040 c0030 | 40,577,770 | 40,577,770 |
| CHK3 | PASS | C DEMO.02 r0010 c0020 = sum of C DEMO.01 c0030 (medium scenario) | 1,701,212 | 1,701,212 |
| CHK3 | PASS | C DEMO.02 r0020 c0020 = sum of C DEMO.01 c0030 (high scenario) | 1,701,212 | 1,701,212 |
| CHK3 | PASS | C DEMO.02 r0030 c0020 = sum of C DEMO.01 c0030 (low scenario) | 1,701,212 | 1,701,212 |
| CHK4 | PASS | every K_b and capital requirement (C DEMO.02 c0010 and c0030) is not negative | 1,351,763 | 0 |
| CHK5 | PASS | MKR_6 ratio is within [0, 1] | 0.0020 | [0.0000, 1.0000] |
| CHK5 | PASS | MKR_16 ratio is within [0, 1] | 0.0005 | [0.0000, 1.0000] |
| CHK5 | PASS | MKR_19 ratio is within [0, 1] | 0.0005 | [0.0000, 1.0000] |

## Sources

- BCBS MAR21 (FRTB standardised approach, GIRR delta): MAR21.4(3) and MAR21.4(4) (weighted sensitivity, K_b and S_b), MAR21.6 and MAR21.7 (scenarios and charge), MAR21.19 (net delta), MAR21.42 (risk weights).
- Regulation (EU) No 575/2013 (CRR), Article 92(6)(b): RWEA = 12.5 x the own funds requirement.
- EBA list of risk indicators, sheet 8 (Market risk): cell references of MKR_6, MKR_16 and MKR_19 (file downloaded 2026-12-15 from the European Banking Authority).

NOT A FILING: a demonstration view for a reader who knows COREP, not a regulatory submission.
