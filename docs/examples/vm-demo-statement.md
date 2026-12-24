# Collateral call demonstration

This document shows the variation margin check of the demonstration book of 1000 trades, for two sides of one
netting set (NS-1) with one counterparty (CP-1). Every term is an ASSUMED term, not a real agreement. Each
statement is computed by the same arithmetic as the worker models (irs:pv_chunk, collateral:exposure and
collateral:vm_collateral_call), in one process. The inputs are the demonstration fixtures of the package.

## Book A: the bank receives collateral (ASSUMED terms, not a real agreement)

### Agreement and trades

- Agreement: CSA-CP1-NS1
- Counterparty: CP-1
- Netting set: NS-1
- Valuation date: 2026-12-15
- Base currency: USD

Present values are discounted on the demo curve, not on the CSA rate (assumed A-12).

Trades counted: 1000.
Trades excluded: none.

### Netting set exposure

Amounts are shown to the minor unit of the base currency (the cent for USD), rounded half to even, and stored to 4 decimal places (D-004). A figure shown to 4 decimal places is the stored figure.

Netting set exposure from the bank's side: USD 167,765,035.37.

### Terms used

- Threshold of CP-1: USD 0.00. CP-1 posts only for the exposure above this amount.
- Threshold of the bank: USD 0.00. The bank posts only for its own exposure above this amount.
- Independent amount of CP-1: USD 0.00. It is added to the exposure before the threshold is taken off.
- Independent amount of the bank: USD 0.00. It is added to the bank's side of the exposure before its threshold is taken off.
- Minimum transfer amount: USD 500,000.00. It is tested on the difference D before rounding: no collateral call is made when |D| is below it. A return rounded down below it is still made (D-142).
- Rounding: a delivery is rounded up, and a return is rounded down, to a multiple of USD 10,000.00.
- Eligible collateral schedule: csa-demo. Valuation calendar: US_GOV.
- Collateral interest rate: 4.30% a year. It is not used in this calculation.

### Credit support amount

Credit support amount R: USD 167,765,035.37. R is the exposure after the independent amounts and the thresholds of both sides (see the terms above).

CP-1 must cover USD 167,765,035.37 to the bank.

### Collateral held

There is nothing held.

### Collateral posted

There is nothing posted.

### Concentration checks

- Held, IG corporate: value USD 0.00; limit 25% of the value before the limits, that is USD 0.00; within the limit.
- Posted, IG corporate: value USD 0.00; limit 25% of the value before the limits, that is USD 0.00; within the limit.

### Collateral position and difference

Collateral position B (value held minus value posted): USD 0.00.

Difference D (credit support amount R minus B): USD 167,765,035.37.

### Decision

CP-1 must deliver USD 167,770,000.00.

### Rejections

None.

### Inputs

The inputs, each with its sha256 digest of the bytes read, or its value:
- demo/receive/agreement.json: af1aa649cf8074cc34a9569721b85daf6f89db9d292fd15f083f7539c12b128f
- demo/receive/csa_terms.json: ee4330e8ddbb5046df1e907c09c67766963fb018e91d744e45f43d395e75d4a6
- demo/receive/fx_rates.json: 7725dca0fa72953f559982bbb06186503d671791c2c098e2239a5b0852d39cd1
- demo/receive/inventory_held.json: a44dd14d45fcfc4330d788db7dcc16d6cae19523d34a4d152b0153d93ab9e2d4
- demo/receive/inventory_posted.json: a44dd14d45fcfc4330d788db7dcc16d6cae19523d34a4d152b0153d93ab9e2d4
- demo/receive/prices.json: 8346dfdc0cfe8dcc57178b5add39a35c316014799a28bae0133d67b3e17b3fbe
- demo/receive/schedule.json: 35b8f4a91060e54018156028c537aca4e913fc7c835e16406da3e04f1a8c7408
- book_view: mirror
- n: 1000

## Book B: the bank posts collateral (ASSUMED terms, not a real agreement)

### Agreement and trades

- Agreement: CSA-CP1-NS1
- Counterparty: CP-1
- Netting set: NS-1
- Valuation date: 2026-12-15
- Base currency: USD

Present values are discounted on the demo curve, not on the CSA rate (assumed A-12).

Trades counted: 1000.
Trades excluded: none.

### Netting set exposure

Amounts are shown to the minor unit of the base currency (the cent for USD), rounded half to even, and stored to 4 decimal places (D-004). A figure shown to 4 decimal places is the stored figure.

Netting set exposure from the bank's side: USD -167,765,035.37.

### Terms used

- Threshold of CP-1: USD 0.00. CP-1 posts only for the exposure above this amount.
- Threshold of the bank: USD 0.00. The bank posts only for its own exposure above this amount.
- Independent amount of CP-1: USD 0.00. It is added to the exposure before the threshold is taken off.
- Independent amount of the bank: USD 0.00. It is added to the bank's side of the exposure before its threshold is taken off.
- Minimum transfer amount: USD 500,000.00. It is tested on the difference D before rounding: no collateral call is made when |D| is below it. A return rounded down below it is still made (D-142).
- Rounding: a delivery is rounded up, and a return is rounded down, to a multiple of USD 10,000.00.
- Eligible collateral schedule: csa-demo. Valuation calendar: US_GOV.
- Collateral interest rate: 4.30% a year. It is not used in this calculation.

### Credit support amount

Credit support amount R: USD -167,765,035.37. R is the exposure after the independent amounts and the thresholds of both sides (see the terms above).

The bank must cover USD 167,765,035.37 to CP-1.

### Collateral held

There is nothing held.

### Collateral posted

There is nothing posted.

### Concentration checks

- Held, IG corporate: value USD 0.00; limit 25% of the value before the limits, that is USD 0.00; within the limit.
- Posted, IG corporate: value USD 0.00; limit 25% of the value before the limits, that is USD 0.00; within the limit.

### Collateral position and difference

Collateral position B (value held minus value posted): USD 0.00.

Difference D (credit support amount R minus B): USD -167,765,035.37.

### Decision

The bank must deliver USD 167,770,000.00.

### Rejections

None.

### Inputs

The inputs, each with its sha256 digest of the bytes read, or its value:
- demo/post/agreement.json: af1aa649cf8074cc34a9569721b85daf6f89db9d292fd15f083f7539c12b128f
- demo/post/csa_terms.json: ee4330e8ddbb5046df1e907c09c67766963fb018e91d744e45f43d395e75d4a6
- demo/post/fx_rates.json: 7725dca0fa72953f559982bbb06186503d671791c2c098e2239a5b0852d39cd1
- demo/post/inventory_held.json: a44dd14d45fcfc4330d788db7dcc16d6cae19523d34a4d152b0153d93ab9e2d4
- demo/post/inventory_posted.json: a44dd14d45fcfc4330d788db7dcc16d6cae19523d34a4d152b0153d93ab9e2d4
- demo/post/prices.json: 8346dfdc0cfe8dcc57178b5add39a35c316014799a28bae0133d67b3e17b3fbe
- demo/post/schedule.json: 35b8f4a91060e54018156028c537aca4e913fc7c835e16406da3e04f1a8c7408
- book_view: as_priced
- n: 1000
