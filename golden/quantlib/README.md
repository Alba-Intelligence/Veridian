# QuantLib golden vectors (D-049, D-010)

Reference values for specs 09 (IRS), 17 (bonds) and 18 (equity options),
produced once by QuantLib 1.44 (C++, from nixpkgs) outside the platform
runtime. Nothing here is a runtime dependency.

**Status: accepted on 2026-12-15 (D-135).** The three IRS cases are reproduced
by the Julia pricer (`julia/VeridianInstruments`). The bond and option cases
have no code under test yet. Other libraries are to be added as independent
cross-checks (`docs/design/open-tasks.md`, "Independent libraries").

## Reproduce

```
devenv shell
veridian-golden-quantlib        # writes golden/quantlib/golden_vectors.json
```

The script builds `golden_vectors.cpp` with the QuantLib and Boost that
`devenv.nix` provides. Output is deterministic; rerunning must give an
identical file.

## What is in the file

Each case holds `id`, `spec`, `as_of` (2026-11-16), `assumptions`, `inputs`
(every value needed to reproduce it, including the curve nodes) and
`expected`. Cashflow tables carry the discount factor QuantLib used, so a
curve-interpolation difference can be told apart from a pricing difference.
Past cashflows have `null` discount factors and survival probabilities.

| Spec | Cases |
|---|---|
| 09 IRS | 5y overnight swap on a flat curve (near par), on a term structure (off market), seasoned with past fixings, seasoned with a 25 bp spread, and forward-starting (one year after as_of) |
| 17 bonds | 5y annual bond risk-free, on a flat curve, with 2% hazard; 3y semiannual with a coupon paying on as_of and 1% hazard; 5y Bermudan callable (100 and 400 steps); callable with a call price far above par |
| 18 options | European calls (at, out of, in the money, with yield); American Leisen-Reimer calls at 201 and 801 steps; European and American calls with cash dividends |

Curve: linear interpolation on continuously compounded zero rates,
Actual/365 Fixed, nodes in each case.

## Assumptions to review (conventions the specs leave open)

1. **Yield convention (spec 17 open question).** Yield is compounded at the
   coupon frequency on the bond's Actual/Actual ISMA day count, from the
   clean price. Not a statement about which edition Veridian will use.
2. **Risky bond.** The survival-weighted PV is the sum of cashflow times
   discount factor times survival probability, with no recovery value on
   default added. QuantLib has no engine for this exact definition, so the
   product is formed from QuantLib's own cashflows, curve and hazard objects.
   If spec 17 intends recovery to enter the PV, this vector is not the right
   reference.
3. **Callable bond.** Hull-White mean reversion 0.03 and sigma 0.01 are given,
   not calibrated to a swaption cube (spec 17 and 08 open questions). QuantLib's
   tree engine is risk-free: **there is no golden vector for a callable bond
   with credit**. Credit-adjusted callables are covered only by the property
   checks in spec 17. Call prices are clean per 100.
4. **Cash dividends (D-054: escrowed).** European uses QuantLib's
   escrowed-dividend analytic engine. The American reference
   (`am_call_cash_divs_escrowed_lr_steps_801`) is a Leisen-Reimer lattice
   started from the spot less the present value of the dividends; it equals
   the European value because escrowing removes the dividends from the path.
   `am_call_cash_divs_spot_dividend_fd_crosscheck` (finite differences,
   spot-dividend) is kept only to show what the escrowed treatment gives up
   (about 0.14 on a price of 12.7 in that case); it is not a reference for
   spec 18.
5. **Overnight index.** SOFR with its own fixing calendar; schedule on TARGET;
   annual legs, Actual/360, no payment lag, compounding in arrears, a single
   curve for discounting and forecasting. Seasoned case: constant 3.1% past
   fixing.
6. **Tolerances are not set here.** Observed lattice convergence for scale:
   at-the-money American call no-dividend, 201 vs 801 steps differ by 1e-5;
   callable bond 100 vs 400 steps differ by 5e-3 per 100. You decide the
   tolerances that go into the specs.

## Self-checks run on the output

Callable never above straight; a call at 1000 is worth 0; American not below
European, and equal to it without dividends (within 1e-2); survival-weighted
PV below risk-free; IRS NPV equals (fair rate - fixed rate) times annuity.
All pass.
