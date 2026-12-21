# The submission view of the report (spec specs/regulatory/19d-demo-submission-view.allium, D-129): the
# figures of the report laid out as COREP-style templates, the checks and the flat list of cells.
# A demonstration, NOT A FILING. Every figure is read from ReportInputs; nothing is recomputed here.

"The header of the view (spec SubmissionHeader)."
struct SubmissionHeader
    entity::String
    reference_date::String
    currency::String
    framework::String
end

"One cell of the view (spec SubmissionCell): template, row and column codes, value (USD or a fraction) and source."
struct SubmissionCell
    template::String
    row::String
    column::String
    value::Float64
    source::String
end

"One check (spec Checks): its id, whether it passed, its expression and the two numbers compared, as text."
struct CheckLine
    id::String
    passed::Bool
    expression::String
    left::String
    right::String
end

const SUBMISSION_ENTITY = "DEMO ENTITY (invented)"
const SUBMISSION_FRAMEWORK = "a demonstration layout of COREP-style templates; no EBA taxonomy version applies"
const DEMO01_TITLE = "FRTB general interest rate risk, delta: sensitivities"
const DEMO02_TITLE = "FRTB general interest rate risk, delta: capital requirement"
const DEMO01_ROWS = ["0010", "0020", "0030", "0040", "0050", "0060", "0070", "0080", "0090", "0100"]

submission_header(r::ReportInputs) =
    SubmissionHeader(SUBMISSION_ENTITY, string(r.as_of), r.currency, SUBMISSION_FRAMEWORK)

scenario_row(r::ReportInputs, sym::Symbol) = only(filter(s -> s.scenario == sym, r.scenarios))

"""
    submission_cells(inputs::ReportInputs)::Vector{SubmissionCell}

The cells of the view, sorted by template, row and column code (as text). C DEMO.01 has one row per
tenor (the report must have ten tenors); C DEMO.02 has the three scenarios and the charge; the
published-template cells are those the EBA indicators read, with 0 for the hedge cells (assumed).
"""
function submission_cells(r::ReportInputs)::Vector{SubmissionCell}
    length(r.tenors) == length(DEMO01_ROWS) || throw(
        ArgumentError(
            "submission_cells: C DEMO.01 has $(length(DEMO01_ROWS)) rows, the report has $(length(r.tenors)) tenors"
        )
    )
    cells = SubmissionCell[]
    for (row, t) in zip(DEMO01_ROWS, r.tenors)
        push!(
            cells, SubmissionCell("C DEMO.01", row, "0010", t.net, "MAR21.19"),
            SubmissionCell("C DEMO.01", row, "0020", t.risk_weight, "MAR21.42"),
            SubmissionCell("C DEMO.01", row, "0030", t.weighted, "MAR21.4(3)")
        )
    end
    for (row, sym) in (("0010", :medium), ("0020", :high), ("0030", :low))
        sc = scenario_row(r, sym)
        push!(
            cells, SubmissionCell("C DEMO.02", row, "0010", sc.k_b, "MAR21.4(4)"),
            SubmissionCell("C DEMO.02", row, "0020", sc.s_b, "MAR21.4(4)"),
            SubmissionCell("C DEMO.02", row, "0030", sc.amount, "MAR21.6 MAR21.7")
        )
    end
    push!(cells, SubmissionCell("C DEMO.02", "0040", "0030", r.charge, "MAR21.7"))
    push!(
        cells, SubmissionCell("C 02.00", "0540", "0010", r.rwea, "CRR Article 92(6)(b) EBA list sheet 8 MKR_6"),
        SubmissionCell("C 02.00", "0010", "0010", r.denominators.total_rwea, "INVENTED"),
        SubmissionCell("F 10.00", "0010", "0010", r.assets, "EBA list sheet 8 MKR_16 MKR_19"),
        SubmissionCell("F 10.00", "0010", "0020", r.liabilities, "EBA list sheet 8 MKR_16 MKR_19")
    )
    for (t, row, col) in (
            ("F 10.00", "0020", "0010"), ("F 10.00", "0020", "0020"),
            ("F 11.01", "0010", "0010"), ("F 11.01", "0010", "0020"),
            ("F 11.02", "0010", "0005"), ("F 11.02", "0010", "0007"),
        )
        push!(cells, SubmissionCell(t, row, col, 0.0, "EBA list sheet 8; assumed 0 no hedge"))
    end
    push!(
        cells, SubmissionCell("F 01.01", "0380", "0010", r.denominators.total_assets, "INVENTED"),
        SubmissionCell("F 01.02", "0300", "0010", r.denominators.total_liabilities, "INVENTED")
    )
    return sort(cells; by = c -> (c.template, c.row, c.column))
end

is_fraction(c::SubmissionCell) = c.template == "C DEMO.01" && c.column == "0020"
is_demo(c::SubmissionCell) = startswith(c.template, "C DEMO.")

# Whole units without separator (CSV): 1234.5 gives "1234"; the text view uses format_usd (with separators).
function format_whole(x::Real)::String
    isfinite(x) || throw(ArgumentError("format_whole: amount must be finite, got $x"))
    return string(round(Int, x))
end

text_value(c::SubmissionCell) = is_fraction(c) ? format_ratio(c.value) : format_usd(c.value)
csv_value(c::SubmissionCell) = is_fraction(c) ? format_ratio(c.value) : format_whole(c.value)

cell_index(cells::Vector{SubmissionCell}) = Dict((c.template, c.row, c.column) => c for c in cells)

# The text of the cell at (template, row, column), or "" when the template has no such cell.
function cell_text(idx, t::AbstractString, row::AbstractString, col::AbstractString)::String
    c = get(idx, (t, row, col), nothing)
    return c === nothing ? "" : text_value(c)
end

"""
    submission_checks(inputs::ReportInputs, cells::Vector{SubmissionCell})::Vector{CheckLine}

CHK1 to CHK5 of the spec, computed from the cells of the view (and, for CHK5, the indicator ratios of
the report). Each check states its expression and the two numbers it compares.
"""
function submission_checks(r::ReportInputs, cells::Vector{SubmissionCell})::Vector{CheckLine}
    idx = cell_index(cells)
    at(t, row, col) = idx[(t, row, col)].value
    checks = CheckLine[]

    charge = at("C DEMO.02", "0040", "0030")
    largest = maximum(at("C DEMO.02", row, "0030") for row in ("0010", "0020", "0030"))
    push!(
        checks, CheckLine(
            "CHK1", isapprox(charge, largest; rtol = 1.0e-12),
            "C DEMO.02 r0040 c0030 = largest of r0010 to r0030 c0030",
            format_usd(charge), format_usd(largest)
        )
    )

    rwea = at("C 02.00", "0540", "0010")
    push!(
        checks, CheckLine(
            "CHK2", isapprox(rwea, 12.5 * charge; rtol = 1.0e-12),
            "C 02.00 r0540 c0010 = 12.5 x C DEMO.02 r0040 c0030",
            format_usd(rwea), format_usd(12.5 * charge)
        )
    )

    for (row, name) in (("0010", "medium"), ("0020", "high"), ("0030", "low"))
        s_b = at("C DEMO.02", row, "0020")
        total = sum(at("C DEMO.01", t, "0030") for t in DEMO01_ROWS)
        push!(
            checks, CheckLine(
                "CHK3", isapprox(s_b, total; rtol = 1.0e-9),
                "C DEMO.02 r$row c0020 = sum of C DEMO.01 c0030 ($name scenario)",
                format_usd(s_b), format_usd(total)
            )
        )
    end

    amounts = [at("C DEMO.02", row, col) for row in ("0010", "0020", "0030") for col in ("0010", "0030")]
    push!(amounts, charge)
    least = minimum(amounts)
    push!(
        checks, CheckLine(
            "CHK4", least >= 0,
            "every K_b and capital requirement (C DEMO.02 c0010 and c0030) is not negative",
            format_usd(least), "0"
        )
    )

    for ind in r.indicators
        push!(
            checks, CheckLine(
                "CHK5", 0 <= ind.ratio <= 1,
                "$(ind.id) ratio is within [0, 1]", format_ratio(ind.ratio), "[0.0000, 1.0000]"
            )
        )
    end
    return checks
end

function checks_section!(out::Vector{String}, checks::Vector{CheckLine})
    push!(out, "## Checks", "")
    rows = [[c.id, c.passed ? "PASS" : "FAIL", c.expression, c.left, c.right] for c in checks]
    append!(out, md_table(["Check", "Result", "Expression", "Left", "Right"], rows))
    push!(out, "")
    return out
end

function template_section!(
        out::Vector{String}, code::String, title::String, headers::Vector{String},
        rows::Vector{Vector{String}}
    )
    push!(out, "$code - $title", "")
    append!(out, md_table(headers, rows))
    push!(out, "")
    return out
end

function demo01_rows(r::ReportInputs, idx)
    return [
        [
            "$row Tenor $(format_tenor(t.tenor)) years", cell_text(idx, "C DEMO.01", row, "0010"),
            cell_text(idx, "C DEMO.01", row, "0020"), cell_text(idx, "C DEMO.01", row, "0030"),
        ]
            for (row, t) in zip(DEMO01_ROWS, r.tenors)
    ]
end

function demo02_rows(idx)
    labels = [
        "0010 Medium correlation scenario (MAR21.6)", "0020 High correlation scenario (MAR21.6)",
        "0030 Low correlation scenario (MAR21.6)", "0040 Delta risk capital requirement, largest (MAR21.7)",
    ]
    return [
        [
            label, cell_text(idx, "C DEMO.02", row, "0010"), cell_text(idx, "C DEMO.02", row, "0020"),
            cell_text(idx, "C DEMO.02", row, "0030"),
        ]
            for (label, row) in zip(labels, ("0010", "0020", "0030", "0040"))
    ]
end

"""
    render_submission(inputs::ReportInputs)::String

The submission view as text: title block (NOT A FILING, INVENTED), the two demonstration templates,
the published-template cells, the checks and the sources. Same inputs give the same bytes.
"""
function render_submission(r::ReportInputs)::String
    cells = submission_cells(r)
    idx = cell_index(cells)
    h = submission_header(r)
    out = String[]
    push!(out, "# Submission view (demonstration): $(h.entity), reference date $(h.reference_date)", "")
    push!(out, "NOT A FILING. This is $(h.framework). The bank-wide figures are INVENTED.", "")
    push!(
        out, "- Entity: $(h.entity)", "- Reference date: $(h.reference_date)", "- Currency: $(h.currency)",
        "- Framework: $(h.framework)", "- Batch: $(r.batch_name); definition hash $(r.definition_hash)", ""
    )

    template_section!(
        out, "C DEMO.01", DEMO01_TITLE,
        ["Row", "0010 Net delta (USD per unit rate)", "0020 Risk weight", "0030 Weighted sensitivity (USD per unit rate)"],
        demo01_rows(r, idx)
    )
    template_section!(
        out, "C DEMO.02", DEMO02_TITLE,
        ["Row", "0010 K_b (USD)", "0020 S_b (USD)", "0030 Capital requirement (USD)"], demo02_rows(idx)
    )

    push!(
        out, "Published templates: cells used by the EBA risk indicators (codes of EBA list sheet 8; " *
            "row and column labels not transcribed)", ""
    )
    published = [[c.template, c.row, c.column, text_value(c), c.source] for c in cells if !is_demo(c)]
    append!(out, md_table(["Template", "Row", "Column", "Value", "Source"], published))
    push!(out, "")

    checks_section!(out, submission_checks(r, cells))

    push!(
        out, "## Sources", "",
        "- BCBS MAR21 (FRTB standardised approach, GIRR delta): MAR21.4(3) and MAR21.4(4) (weighted " *
            "sensitivity, K_b and S_b), MAR21.6 and MAR21.7 (scenarios and charge), MAR21.19 (net delta), " *
            "MAR21.42 (risk weights).",
        "- Regulation (EU) No 575/2013 (CRR), Article 92(6)(b): RWEA = 12.5 x the own funds requirement.",
        "- EBA list of risk indicators, sheet 8 (Market risk): cell references of MKR_6, MKR_16 and MKR_19 " *
            "(file downloaded 2026-12-15 from the European Banking Authority).", "",
        "NOT A FILING: a demonstration view for a reader who knows COREP, not a regulatory submission."
    )
    return join(out, "\n") * "\n"
end

"""
    cells_csv(inputs::ReportInputs)::String

The cells as CSV: header `template,row,column,value,source`, one line per cell in the order of
`submission_cells`. Amounts are whole USD without separators; risk weights have four decimals.
"""
function cells_csv(r::ReportInputs)::String
    lines = ["template,row,column,value,source"]
    for c in submission_cells(r)
        push!(lines, join([c.template, c.row, c.column, csv_value(c), c.source], ","))
    end
    return join(lines, "\n") * "\n"
end
