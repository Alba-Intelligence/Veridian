// Golden vectors from QuantLib (D-010, D-049) for specs 09, 17 and 18.
//
// Run once, outside the platform runtime; never a runtime dependency. Output
// is one JSON document on stdout. Every case lists its inputs in full so the
// Julia side can reproduce it without reading this file, plus the discount
// factors QuantLib used, so a curve-interpolation difference can be told
// apart from a pricing difference.
//
// Conventions chosen here are assumptions where a spec leaves the question
// open; each one is named in the case's "assumptions" list and in README.md.

#include <ql/quantlib.hpp>

#include <cstdio>
#include <iomanip>
#include <iostream>
#include <sstream>
#include <string>
#include <vector>

using namespace QuantLib;

namespace {

std::string num(double x) {
    std::ostringstream s;
    s << std::setprecision(17) << x;
    return s.str();
}

std::string str(const std::string& x) { return "\"" + x + "\""; }

std::string iso(const Date& d) {
    std::ostringstream s;
    s << io::iso_date(d);
    return s.str();
}

// A small JSON object builder: ordered key/value pairs, values pre-rendered.
struct Obj {
    std::vector<std::pair<std::string, std::string>> kv;
    Obj& add(const std::string& k, const std::string& v) {
        kv.emplace_back(k, v);
        return *this;
    }
    Obj& n(const std::string& k, double v) { return add(k, num(v)); }
    Obj& s(const std::string& k, const std::string& v) { return add(k, str(v)); }
    std::string render(int indent = 0) const {
        std::string pad(indent + 2, ' '), out = "{\n";
        for (size_t i = 0; i < kv.size(); ++i) {
            out += pad + str(kv[i].first) + ": " + kv[i].second;
            out += (i + 1 < kv.size() ? ",\n" : "\n");
        }
        return out + std::string(indent, ' ') + "}";
    }
};

std::string arr(const std::vector<std::string>& items, int indent = 0) {
    std::string pad(indent + 2, ' '), out = "[\n";
    for (size_t i = 0; i < items.size(); ++i)
        out += pad + items[i] + (i + 1 < items.size() ? ",\n" : "\n");
    return out + std::string(indent, ' ') + "]";
}

std::string strs(const std::vector<std::string>& v) {
    std::string out = "[";
    for (size_t i = 0; i < v.size(); ++i)
        out += str(v[i]) + (i + 1 < v.size() ? ", " : "");
    return out + "]";
}

const Date as_of(16, November, 2026);  // a Monday
const Calendar cal = TARGET();
const DayCounter curve_dc = Actual365Fixed();

// Discount factor and survival probability exist only from as_of on; a past
// cashflow has neither, reported as null (never as 1 or 0).
std::string df_or_null(const ext::shared_ptr<YieldTermStructure>& c, const Date& d) {
    return d < as_of ? "null" : num(c->discount(d));
}

// Zero curve: linear interpolation on continuously compounded zero rates,
// Actual/365 Fixed. "flat" is 3% at every node.
struct CurveSpec {
    std::string name;
    std::vector<int> years;
    std::vector<double> zeros;
};

const CurveSpec flat_curve{"flat_3pct", {1, 30}, {0.03, 0.03}};
const CurveSpec term_curve{"term_structure",
                           {1, 2, 5, 10, 30},
                           {0.025, 0.028, 0.033, 0.038, 0.041}};

ext::shared_ptr<YieldTermStructure> make_curve(const CurveSpec& c) {
    std::vector<Date> dates{as_of};
    std::vector<Rate> rates{c.zeros.front()};
    for (size_t i = 0; i < c.years.size(); ++i) {
        dates.push_back(cal.advance(as_of, c.years[i], Years));
        rates.push_back(c.zeros[i]);
    }
    return ext::make_shared<ZeroCurve>(dates, rates, curve_dc, cal, Linear(),
                                       Continuous);
}

std::string curve_json(const CurveSpec& c) {
    std::vector<std::string> nodes;
    for (size_t i = 0; i < c.years.size(); ++i) {
        Obj o;
        o.n("years", c.years[i]).n("zero_rate_continuous", c.zeros[i]);
        nodes.push_back(o.render(6));
    }
    Obj o;
    o.s("name", c.name)
        .s("interpolation", "linear on continuously compounded zero rates")
        .s("day_count", "Actual/365 Fixed")
        .s("node_dates_calendar", "TARGET, the node date is as_of plus N years")
        .add("nodes", arr(nodes, 4));
    return o.render(4);
}

Schedule annual_schedule(const Date& start, const Date& end) {
    return Schedule(start, end, Period(1, Years), cal, Following, Following,
                    DateGeneration::Backward, false);
}

// ---------------------------------------------------------------- IRS (09)

std::string irs_case(const std::string& id, const CurveSpec& cs, Real fixed_rate,
                     bool seasoned, Spread spread = 0.0, int forward_years = 0) {
    auto curve = make_curve(cs);
    Handle<YieldTermStructure> h(curve);
    auto index = ext::make_shared<Sofr>(h);

    Date start = seasoned ? cal.advance(as_of, -6, Months)
                 : forward_years > 0 ? cal.advance(as_of, forward_years, Years)
                 : as_of;  // spot-starting per D-033 unless seasoned or forward
    Date end = cal.advance(start, 5, Years);
    Schedule sched = annual_schedule(start, end);

    std::vector<std::string> assumptions{
        "single-curve: the overnight index forecasts on the discount curve",
        "both legs annual, Actual/360, Following, no payment lag, no lookback",
        "overnight leg compounded in arrears (QuantLib default)",
        "cashflows paying on as_of are included"};
    if (spread != 0.0)
        assumptions.push_back(
            "spread on the overnight leg passed as QuantLib's own spread argument "
            "of OvernightIndexedSwap (7th argument), 25 bp, payer side unchanged");
    if (forward_years > 0)
        assumptions.push_back(
            "forward-starting: effective date is as_of plus 1 year (TARGET), "
            "5y tenor; no past fixings are needed, so none are added");
    double fixing = 0.031;
    if (seasoned) {
        // Constant fixings for every business day before as_of; the seasoned
        // case tests that past coupons use fixings and not the curve.
        // Valid fixing dates are those of the index's own calendar (US
        // government securities for SOFR), which is not TARGET.
        for (Date d = start; d < as_of; d = d + 1)
            if (index->isValidFixingDate(d)) index->addFixing(d, fixing);
        assumptions.push_back(
            "constant past fixing of 3.1% on every valid SOFR fixing date; the "
            "index calendar is SOFR's, the swap schedule is TARGET");
    }

    OvernightIndexedSwap swap(OvernightIndexedSwap::Payer, 10000000.0, sched,
                              fixed_rate, Actual360(), index, spread);
    swap.setPricingEngine(ext::make_shared<DiscountingSwapEngine>(
        h, /*includeSettlementDateFlows=*/true));

    std::vector<std::string> fixed_cfs, on_cfs;
    for (auto& cf : swap.fixedLeg()) {
        auto c = ext::dynamic_pointer_cast<Coupon>(cf);
        Obj o;
        o.s("accrual_start", iso(c->accrualStartDate()))
            .s("accrual_end", iso(c->accrualEndDate()))
            .s("payment_date", iso(cf->date()))
            .n("year_fraction", c->accrualPeriod())
            .n("amount", cf->amount())
            .add("discount_factor", df_or_null(curve, cf->date()))
            .add("occurred", cf->hasOccurred(as_of, false) ? "true" : "false");
        fixed_cfs.push_back(o.render(8));
    }
    for (auto& cf : swap.overnightLeg()) {
        auto c = ext::dynamic_pointer_cast<Coupon>(cf);
        Obj o;
        o.s("accrual_start", iso(c->accrualStartDate()))
            .s("accrual_end", iso(c->accrualEndDate()))
            .s("payment_date", iso(cf->date()))
            .n("year_fraction", c->accrualPeriod())
            .n("rate", c->rate())
            .add("discount_factor", df_or_null(curve, cf->date()));
        on_cfs.push_back(o.render(8));
    }

    Obj inputs;
    inputs.s("direction", "payer (pays fixed)")
        .n("notional", 10000000.0)
        .n("fixed_rate", fixed_rate)
        .s("start", iso(start))
        .s("end", iso(end))
        .add("curve", curve_json(cs));
    // Emitted only by the new cases, so the existing cases stay byte-identical.
    if (spread != 0.0) inputs.n("overnight_spread", spread);
    if (forward_years > 0) inputs.n("forward_start_years", forward_years);
    Obj out;
    out.n("npv", swap.NPV())
        .n("fair_rate", swap.fairRate())
        .n("fixed_leg_npv", swap.fixedLegNPV())
        .n("overnight_leg_npv", swap.overnightLegNPV())
        .n("fixed_leg_bps", swap.fixedLegBPS())
        .add("fixed_cashflows", arr(fixed_cfs, 6))
        .add("overnight_cashflows", arr(on_cfs, 6));
    Obj c;
    c.s("id", id)
        .s("spec", "09-irs-pricing")
        .s("as_of", iso(as_of))
        .add("assumptions", strs(assumptions))
        .add("inputs", inputs.render(4))
        .add("expected", out.render(4));
    return c.render(2);
}

// ------------------------------------------------------------- Bonds (17)

struct BondTerms {
    Real coupon;
    int years;
    Frequency freq;
    Integer settlement_days;
};

std::string bond_common_json(const FixedRateBond& b,
                             const ext::shared_ptr<YieldTermStructure>& curve,
                             const ext::shared_ptr<DefaultProbabilityTermStructure>& dp) {
    std::vector<std::string> rows;
    for (auto& cf : b.cashflows()) {
        auto c = ext::dynamic_pointer_cast<Coupon>(cf);
        Obj o;
        if (c) {
            o.s("accrual_start", iso(c->accrualStartDate()))
                .s("accrual_end", iso(c->accrualEndDate()))
                .n("year_fraction", c->accrualPeriod());
        }
        o.s("payment_date", iso(cf->date()))
            .s("kind", c ? "coupon" : "redemption")
            .n("amount", cf->amount())
            .add("discount_factor", df_or_null(curve, cf->date()));
        if (dp)
            o.add("survival_probability",
                  cf->date() < as_of ? "null" : num(dp->survivalProbability(cf->date())));
        rows.push_back(o.render(8));
    }
    return arr(rows, 6);
}

std::string bond_case(const std::string& id, const CurveSpec& cs, const BondTerms& t,
                      double hazard /* 0 = risk free */) {
    auto curve = make_curve(cs);
    Handle<YieldTermStructure> h(curve);
    Date issue = cal.advance(as_of, -1, Years);  // seasoned: one coupon paid
    Date maturity = cal.advance(as_of, t.years, Years);
    Schedule sched(issue, maturity, Period(t.freq), cal, Following, Following,
                   DateGeneration::Backward, false);
    FixedRateBond bond(t.settlement_days, 100.0, sched, {t.coupon},
                       ActualActual(ActualActual::ISMA, sched), Following, 100.0, issue);
    bond.setPricingEngine(
        ext::make_shared<DiscountingBondEngine>(h, /*includeSettlementDateFlows=*/true));

    ext::shared_ptr<DefaultProbabilityTermStructure> dp;
    if (hazard > 0.0)
        dp = ext::make_shared<FlatHazardRate>(0, cal, hazard, Actual365Fixed());

    // Risk-free PV and survival-weighted PV, each cashflow taken from the bond.
    double rf_pv = 0.0, risky_pv = 0.0;
    for (auto& cf : bond.cashflows()) {
        if (cf->hasOccurred(as_of, false)) continue;  // strictly before as_of
        double v = cf->amount() * curve->discount(cf->date());
        rf_pv += v;
        risky_pv += v * (dp ? dp->survivalProbability(cf->date()) : 1.0);
    }
    Real accrued = bond.accruedAmount(as_of);
    // Yield from the bond's own (risk-free) clean price.
    double yield = bond.yield(ActualActual(ActualActual::ISMA, sched), Compounded, t.freq);

    Obj inputs;
    inputs.n("face", 100.0)
        .n("coupon", t.coupon)
        .s("frequency", t.freq == Annual ? "annual" : "semiannual")
        .s("issue", iso(issue))
        .s("maturity", iso(maturity))
        .s("day_count", "Actual/Actual ISMA")
        .s("business_day", "Following, TARGET")
        .n("settlement_days", t.settlement_days)
        .n("hazard_rate_flat", hazard)
        .add("curve", curve_json(cs));
    Obj out;
    out.n("risk_free_dirty_pv_per_100", rf_pv)
        .n("risk_free_clean_price_per_100", bond.cleanPrice())
        .n("accrued_per_100", accrued)
        .n("yield_compounded_at_coupon_frequency", yield);
    if (dp)
        out.n("survival_weighted_dirty_pv_per_100", risky_pv)
            .n("survival_weighted_clean_per_100", risky_pv - accrued);
    out.add("cashflows", bond_common_json(bond, curve, dp));
    Obj c;
    c.s("id", id)
        .s("spec", "17-bond-pricing")
        .s("as_of", iso(as_of))
        .add("assumptions",
             strs({"cashflows paying on as_of are included",
                   "yield: compounded at the coupon frequency on the bond day "
                   "count, from the clean price (convention and edition are an "
                   "open question in spec 17)",
                   "survival-weighted PV multiplies each cashflow by DF times "
                   "survival; no recovery value on default is added (spec 17 "
                   "leaves recovery to the credit curve object for spec 11)",
                   "flat hazard rate, Actual/365 Fixed"}))
        .add("inputs", inputs.render(4))
        .add("expected", out.render(4));
    return c.render(2);
}

std::string callable_case(const std::string& id, const CurveSpec& cs, double call_price,
                          Size steps) {
    auto curve = make_curve(cs);
    Handle<YieldTermStructure> h(curve);
    Date issue = as_of;
    Date maturity = cal.advance(as_of, 5, Years);
    Schedule sched(issue, maturity, Period(Annual), cal, Following, Following,
                   DateGeneration::Backward, false);
    DayCounter dc = Thirty360(Thirty360::BondBasis);

    CallabilitySchedule calls;
    std::vector<std::string> call_dates;
    for (int y = 2; y <= 4; ++y) {  // Bermudan: years 2, 3, 4
        Date d = sched.date(y);
        calls.push_back(ext::make_shared<Callability>(
            Bond::Price(call_price, Bond::Price::Clean), Callability::Call, d));
        call_dates.push_back(iso(d));
    }
    CallableFixedRateBond callable(0, 100.0, sched, {0.05}, dc, Following, 100.0, issue,
                                   calls);

    const double a = 0.03, sigma = 0.01;
    auto model = ext::make_shared<HullWhite>(h, a, sigma);
    callable.setPricingEngine(
        ext::make_shared<TreeCallableFixedRateBondEngine>(model, steps));

    FixedRateBond straight(0, 100.0, sched, {0.05}, dc, Following, 100.0, issue);
    straight.setPricingEngine(
        ext::make_shared<DiscountingBondEngine>(h, /*includeSettlementDateFlows=*/true));

    Obj inputs;
    inputs.n("face", 100.0)
        .n("coupon", 0.05)
        .s("frequency", "annual")
        .s("issue", iso(issue))
        .s("maturity", iso(maturity))
        .s("day_count", "30/360 Bond Basis")
        .s("call_type", "Bermudan, issuer call")
        .add("call_dates", strs(call_dates))
        .n("call_price_clean_per_100", call_price)
        .n("hull_white_mean_reversion", a)
        .n("hull_white_sigma", sigma)
        .n("lattice_steps", (double)steps)
        .add("curve", curve_json(cs));
    Obj out;
    out.n("callable_dirty_npv_per_100", callable.NPV())
        .n("callable_clean_price_per_100", callable.cleanPrice())
        .n("straight_dirty_pv_per_100", straight.NPV())
        .n("call_option_value_per_100", straight.NPV() - callable.NPV())
        .n("accrued_per_100", callable.accruedAmount(as_of));
    Obj c;
    c.s("id", id)
        .s("spec", "17-bond-pricing")
        .s("as_of", iso(as_of))
        .add("assumptions",
             strs({"mean reversion and sigma are given, not calibrated to a "
                   "swaption cube (spec 17 open question); the Veridian "
                   "calibration is tested separately",
                   "the lattice is risk-free: QuantLib's engine has no credit "
                   "curve, so the credit-adjusted callable value has no golden "
                   "vector; only the zero-credit case compares",
                   "call prices are clean per 100 (QuantLib convention)",
                   "straight-bond PV is the closed discounting on the same "
                   "curve; the tree engine's own straight value differs by the "
                   "lattice error, which spec 17 requires to be within "
                   "tolerance"}))
        .add("inputs", inputs.render(4))
        .add("expected", out.render(4));
    return c.render(2);
}

// ---------------------------------------------------------- Options (18)

struct OptTerms {
    Real spot, strike, rate, vol, div_yield;
    Integer years;
    Option::Type type;
};

std::string option_case(const std::string& id, const OptTerms& t, bool american,
                        Size lr_steps, const std::vector<std::pair<int, double>>& cash_divs,
                        bool escrow_lattice = false) {
    Date expiry = cal.advance(as_of, t.years, Years);
    // Escrowed treatment (D-054): spot less the present value of the cash
    // dividends to expiry, discounted at the flat continuous risk-free rate.
    double pv_div = 0.0;
    for (auto& d : cash_divs)
        pv_div += d.second * std::exp(-t.rate * curve_dc.yearFraction(
                                                    as_of, cal.advance(as_of, d.first, Months)));
    Handle<Quote> spot(ext::make_shared<SimpleQuote>(escrow_lattice ? t.spot - pv_div : t.spot));
    Handle<YieldTermStructure> rf(
        ext::make_shared<FlatForward>(as_of, t.rate, curve_dc, Continuous));
    Handle<YieldTermStructure> q(
        ext::make_shared<FlatForward>(as_of, t.div_yield, curve_dc, Continuous));
    Handle<BlackVolTermStructure> vol(
        ext::make_shared<BlackConstantVol>(as_of, cal, t.vol, curve_dc));
    auto process = ext::make_shared<BlackScholesMertonProcess>(spot, q, rf, vol);

    auto payoff = ext::make_shared<PlainVanillaPayoff>(t.type, t.strike);
    ext::shared_ptr<Exercise> ex;
    if (american)
        ex = ext::make_shared<AmericanExercise>(as_of, expiry);
    else
        ex = ext::make_shared<EuropeanExercise>(expiry);
    VanillaOption opt(payoff, ex);

    DividendSchedule divs;
    std::vector<std::string> div_rows;
    for (auto& d : cash_divs) {
        Date dd = cal.advance(as_of, d.first, Months);
        divs.push_back(ext::make_shared<FixedDividend>(d.second, dd));
        Obj o;
        o.s("ex_date", iso(dd)).n("amount", d.second);
        div_rows.push_back(o.render(8));
    }

    std::vector<std::string> assumptions;
    if (!cash_divs.empty()) {
        if (american && escrow_lattice) {
            opt.setPricingEngine(ext::make_shared<BinomialVanillaEngine<LeisenReimer>>(
                process, lr_steps));
            assumptions.push_back(
                "American with cash dividends, escrowed treatment (D-054): "
                "Leisen-Reimer lattice started from the spot less the present "
                "value of the dividends; this is the reference for spec 18");
        } else if (american) {
            opt.setPricingEngine(ext::make_shared<FdBlackScholesVanillaEngine>(
                process, divs, 400, 400, 1));
            assumptions.push_back(
                "American with cash dividends, spot-dividend treatment: "
                "finite-difference engine, 400 time and 400 space steps. "
                "Not the treatment chosen in D-054; kept as a cross-method "
                "check of how much early exercise the escrowed lattice misses");
        } else {
            opt.setPricingEngine(
                ext::make_shared<AnalyticDividendEuropeanEngine>(process, divs));
            assumptions.push_back(
                "European with cash dividends: escrowed-dividend treatment "
                "(spot reduced by the present value of dividends), the "
                "treatment chosen in D-054");
        }
    } else if (american) {
        opt.setPricingEngine(ext::make_shared<BinomialVanillaEngine<LeisenReimer>>(
            process, lr_steps));
        assumptions.push_back("Leisen-Reimer binomial lattice with the stated steps");
    } else {
        opt.setPricingEngine(ext::make_shared<AnalyticEuropeanEngine>(process));
        assumptions.push_back("Black-Scholes-Merton closed form");
    }
    assumptions.push_back("flat risk-free rate, flat dividend yield, flat volatility");
    assumptions.push_back("Actual/365 Fixed year fractions");

    Obj inputs;
    inputs.s("type", t.type == Option::Call ? "call" : "put")
        .s("style", american ? "american" : "european")
        .n("spot", t.spot)
        .n("strike", t.strike)
        .s("expiry", iso(expiry))
        .n("time_to_expiry_years", curve_dc.yearFraction(as_of, expiry))
        .n("risk_free_rate_continuous", t.rate)
        .n("dividend_yield_continuous", t.div_yield)
        .n("volatility", t.vol)
        .n("lattice_steps", american && (cash_divs.empty() || escrow_lattice) ? (double)lr_steps : 0.0)
        .n("present_value_of_cash_dividends", pv_div)
        .add("cash_dividends", arr(div_rows, 6));
    Obj out;
    out.n("npv", opt.NPV());
    // Greeks: the analytic engine and the lattice provide them; the
    // finite-difference engine provides delta and gamma only.
    try { out.n("delta", opt.delta()); } catch (...) {}
    try { out.n("gamma", opt.gamma()); } catch (...) {}
    if (!american && cash_divs.empty()) {
        try { out.n("vega", opt.vega()); } catch (...) {}
    }
    out.n("intrinsic",
          std::max(0.0, t.type == Option::Call ? t.spot - t.strike : t.strike - t.spot));
    out.n("discount_factor", rf->discount(expiry));
    Obj c;
    c.s("id", id)
        .s("spec", "18-equity-option-pricing")
        .s("as_of", iso(as_of))
        .add("assumptions", strs(assumptions))
        .add("inputs", inputs.render(4))
        .add("expected", out.render(4));
    return c.render(2);
}

}  // namespace

int main() {
    Settings::instance().evaluationDate() = as_of;
    Settings::instance().includeReferenceDateEvents() = true;

    std::vector<std::string> cases;

    // Spec 09
    cases.push_back(irs_case("irs_5y_flat_near_par", flat_curve, 0.0304, false));
    cases.push_back(irs_case("irs_5y_term_off_market", term_curve, 0.035, false));
    cases.push_back(irs_case("irs_5y_seasoned_with_fixings", term_curve, 0.032, true));
    cases.push_back(irs_case("irs_5y_seasoned_with_spread", term_curve, 0.032, true, 0.0025));
    cases.push_back(irs_case("irs_5y_forward_start", term_curve, 0.033, false, 0.0, 1));

    // Spec 17
    cases.push_back(bond_case("bond_5y_annual_risk_free", term_curve, {0.04, 5, Annual, 0}, 0.0));
    cases.push_back(bond_case("bond_5y_annual_zero_hazard_property", flat_curve, {0.04, 5, Annual, 0}, 0.0));
    cases.push_back(bond_case("bond_5y_annual_credit_2pct", term_curve, {0.04, 5, Annual, 0}, 0.02));
    cases.push_back(bond_case("bond_3y_semiannual_credit_1pct", term_curve, {0.035, 3, Semiannual, 0}, 0.01));
    cases.push_back(callable_case("callable_5y_bermudan_call_100", term_curve, 100.0, 100));
    cases.push_back(callable_case("callable_5y_bermudan_call_100_steps_400", term_curve, 100.0, 400));
    cases.push_back(callable_case("callable_5y_call_far_above_par_worthless", term_curve, 1000.0, 100));

    // Spec 18
    OptTerms atm{100.0, 100.0, 0.03, 0.25, 0.0, 1, Option::Call};
    OptTerms otm{100.0, 110.0, 0.03, 0.25, 0.0, 1, Option::Call};
    OptTerms itm_div{100.0, 90.0, 0.03, 0.25, 0.02, 1, Option::Call};
    cases.push_back(option_case("eu_call_atm_no_div", atm, false, 0, {}));
    cases.push_back(option_case("eu_call_otm_no_div", otm, false, 0, {}));
    cases.push_back(option_case("eu_call_itm_yield_2pct", itm_div, false, 0, {}));
    cases.push_back(option_case("am_call_atm_no_div_steps_801", atm, true, 801, {}));
    cases.push_back(option_case("am_call_atm_no_div_steps_201", atm, true, 201, {}));
    cases.push_back(option_case("am_call_itm_yield_2pct_steps_801", itm_div, true, 801, {}));
    cases.push_back(option_case("am_call_itm_yield_2pct_steps_201", itm_div, true, 201, {}));
    // Cash dividends 3 and 9 months out, 1.0 each (spot 100).
    OptTerms div_opt{100.0, 95.0, 0.03, 0.25, 0.0, 1, Option::Call};
    cases.push_back(option_case("eu_call_cash_divs_escrowed", div_opt, false, 0, {{3, 1.0}, {9, 1.0}}));
    cases.push_back(option_case("am_call_cash_divs_escrowed_lr_steps_801", div_opt, true, 801, {{3, 1.0}, {9, 1.0}}, true));
    cases.push_back(option_case("am_call_cash_divs_spot_dividend_fd_crosscheck", div_opt, true, 0, {{3, 1.0}, {9, 1.0}}));

    Obj root;
    root.s("generator", "QuantLib C++ via nixpkgs")
        .s("quantlib_version", QL_VERSION)
        .s("decision", "D-049")
        .s("status", "for review; not accepted as golden until the user signs off")
        .s("as_of", iso(as_of))
        .add("cases", arr(cases));
    std::cout << root.render() << "\n";
    return 0;
}
