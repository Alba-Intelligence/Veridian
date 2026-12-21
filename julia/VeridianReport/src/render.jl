# The Markdown rendering of the report. A pure function of its inputs: no clock, no randomness,
# so the same inputs give the same bytes.

function md_table(headers::Vector{String}, rows::Vector{Vector{String}})::Vector{String}
    out = String["| " * join(headers, " | ") * " |", "|" * join(fill("---", length(headers)), "|") * "|"]
    for row in rows
        push!(out, "| " * join(row, " | ") * " |")
    end
    return out
end

# A ratio, with the outside-[0,1] flag the brief asks for.
function ratio_cell(x::Real)::String
    text = format_ratio(x)
    0 <= x <= 1 && return text
    return text * " (outside [0,1]: check the invented denominators)"
end

function frtb_section!(out::Vector{String}, r::ReportInputs)
    push!(out, "## 1. FRTB GIRR delta charge (MAR21)", "")
    push!(
        out, "Bucket $(r.currency): all GIRR risk factors of one currency (MAR21.41). Net delta is the PV " *
            "change per unit rate, one-sided at 1 bp (MAR21.19), summed over the trades (MAR21.4(2)). Risk " *
            "weights are Table 1 of MAR21.42 without the MAR21.44 reduction, which is off.", ""
    )
    rows = [
        [
            format_tenor(t.tenor), format_usd(t.net), format_ratio(t.risk_weight), format_usd(t.weighted),
            "MAR21.19, MAR21.42, MAR21.4(3)",
        ] for t in r.tenors
    ]
    append!(
        out, md_table(
            [
                "Tenor (years)", "Net delta (USD per unit rate)", "Risk weight",
                "Weighted sensitivity (USD per unit rate)", "Paragraph",
            ], rows
        )
    )
    push!(out, "", "Weighted sensitivity = risk weight x net delta (MAR21.4(3)).", "")
    rows = [
        [
            string(s.scenario), format_usd(s.k_b), format_usd(s.s_b), format_usd(s.amount),
            "MAR21.4(4), MAR21.6, MAR21.46, MAR21.50",
        ] for s in r.scenarios
    ]
    append!(out, md_table(["Scenario", "K_b (USD)", "S_b (USD)", "Capital amount (USD)", "Paragraph"], rows))
    push!(
        out, "", "With one bucket there are no cross-bucket terms (MAR21.4(5)), so the capital amount " *
            "is K_b; S_b is shown for reference.", ""
    )
    push!(out, "Charge, the largest of the three scenarios (MAR21.7): **USD $(format_usd(r.charge))**.", "")
    push!(out, "Market-risk RWEA = 12.5 x charge = USD $(format_usd(r.rwea)) (CRR Article 92(6)(b), see Sources).", "")
    return out
end

function eba_section!(out::Vector{String}, r::ReportInputs)
    push!(out, "## 2. EBA risk indicators (demonstration part only)", "")
    push!(
        out, "The EBA indicators are bank-wide ratios from COREP and FINREP. This report computes only the " *
            "part contributed by the demo book; the denominators are INVENTED.", ""
    )
    rows = [
        [
            i.id, i.numerator_cells, format_usd(i.numerator), i.denominator_cells,
            "$(format_usd(i.denominator)) (INVENTED, $(i.denominator_name))", ratio_cell(i.ratio),
        ]
            for i in r.indicators
    ]
    append!(
        out, md_table(
            [
                "Indicator", "Numerator cells", "Numerator (USD)", "Denominator cells",
                "Denominator (USD, INVENTED)", "Ratio",
            ], rows
        )
    )
    gross = r.assets + r.liabilities
    push!(out, "", "Fair values of the demo swaps, each swap on its own (dirty present value of the pricer):", "")
    fv = [
        ["Assets: sum of positive trade PVs", format_usd(r.assets), "MKR_16, MKR_19"],
        ["Liabilities: absolute sum of negative trade PVs", format_usd(r.liabilities), "MKR_16, MKR_19"],
        ["Gross fair value (numerator of MKR_16 and MKR_19)", format_usd(gross), "MKR_16, MKR_19"],
    ]
    append!(out, md_table(["Quantity", "USD", "Used in"], [collect(row) for row in fv]))
    push!(
        out, "", "- Ratio = numerator / denominator, to 4 decimals. A ratio outside [0,1] is flagged.",
        "- MKR_6 numerator: 12.5 x GIRR delta charge (CRR Article 92(6)(b)).",
        "- Assumption: every swap is held for trading and none is a hedge. MKR_16 excludes hedges and " *
            "MKR_19 includes them, so both have the same numerator here.",
        "- The EBA indicators are bank-wide. The numerators above are only the demo book's part, over " *
            "invented whole-bank denominators.", ""
    )
    return out
end

function provenance_section!(out::Vector{String}, r::ReportInputs)
    push!(out, "## 3. Provenance", "")
    push!(
        out, "- VeridianIRSBook: the demo book, its market, net GIRR delta and the charge (`book_charge`).",
        "- VeridianInstruments: pricing of the swaps (`present_value`) and the one-sided 1 bp bump (`girr_delta`, MAR21.19).",
        "- VeridianFRTB: the MAR21 aggregation and the three correlation scenarios. This report reads its " *
            "`RISK_WEIGHTS`, `weighted_sensitivities`, `within_bucket_charge` and `correlation_matrix` through the " *
            "module namespace (not exported).",
        "- VeridianBatch: the batch definition, its canonical hash (D-122) and the window.",
        "- VeridianReport: this report (`build_report`, `render_report`).", ""
    )
    push!(
        out, "Batch: $(r.batch_name). Measures: " * join(r.measures, "; ") * ".",
        "Window from the run instant to the deadline: $(format_count(r.window_seconds)) s.", ""
    )
    if r.plan === nothing
        push!(out, "No plan given.", "")
    else
        p = r.plan
        push!(
            out, "- Workers: $(p.workers).",
            "- Critical path: $(format_count(p.critical_path_seconds)) s.",
            "- Projected completion: $(format_count(p.projected_completion)) s against a window of " *
                "$(format_count(p.window_seconds)) s; feasible: $(p.feasible ? "yes" : "no").", ""
        )
    end
    push!(out, "Assumptions and items not implemented:", "")
    push!(
        out, "- Reduced risk weights (MAR21.44) are off by default; the weights are Table 1 of MAR21.42.",
        "- One currency (USD); the book is rejected if it has another.",
        "- No inflation or cross-currency basis risk factors; one SOFR curve; constant fixings (demo market).",
        "- No vega or curvature charge; GIRR delta only, in the three MAR21.6 scenarios.",
        "- Dirty present values (accrued interest included); the as-of date is the curve's.",
        "- The denominators are INVENTED and are not bank data.",
        "- MKR_6 row 0540 of C 02.00 may belong to the pre-FRTB standardised approach in force (the CRR3 " *
            "simplified templates in docs/regulatory/eba-corep-market-risk list C 18.01 to C 23.01). This is " *
            "inferred from the cell references; it is not mapped to the FRTB templates, and none exists for " *
            "sensitivities or for MAR21.",
        "- The cell references are those of the EBA list of risk indicators (file downloaded 2026-12-15 " *
            "from the European Banking Authority, sheet 8, Market risk), read for MKR_6, MKR_16 and MKR_19.", ""
    )
    return out
end

function sources_section!(out::Vector{String})
    push!(
        out, "## Sources", "",
        "- Regulation (EU) No 575/2013 (CRR), consolidated text of 26.06.2026, read from " *
            "`docs/regulatory/CELEX_02013R0575-20260626_EN_TXT.pdf`. Article 92(6)(b): \"institutions shall " *
            "multiply the own funds requirements set out in paragraph 4, points (b) to (f), by 12,5\". " *
            "Article 92(4)(b)(i) covers market risk of the trading book, calculated under Title IV."
    )
    return out
end

"""
    render_report(inputs::ReportInputs)::String

The demonstration report as Markdown: header, FRTB GIRR delta (MAR21), EBA risk indicators, provenance
and sources. Same inputs give the same text.
"""
function render_report(r::ReportInputs)::String
    out = String[]
    push!(out, "# Demonstration report: $(r.batch_name)", "")
    push!(out, "DEMONSTRATION REPORT: bank-wide denominators below are INVENTED.", "")
    push!(
        out, "- Batch: $(r.batch_name)", "- Definition hash: $(r.definition_hash)",
        "- As of: $(r.as_of)", "- Trades: $(r.trades)", "- Currency: $(r.currency)", ""
    )
    frtb_section!(out, r)
    eba_section!(out, r)
    provenance_section!(out, r)
    sources_section!(out)
    return join(out, "\n") * "\n"
end
