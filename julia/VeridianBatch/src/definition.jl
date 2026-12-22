# Typed constructors of a batch definition (D-122(1)). Each constructor validates its
# fields and throws an ArgumentError naming the field that is wrong.

"The perimeter kinds of the market-risk rules (spec 11): a trading desk, a book, a legal entity."
const PERIMETER_KINDS = (:desk, :book, :legal_entity)

"MAR21.8 GIRR delta tenors, in years. Mirrors `VeridianInstruments`; kept local so this package has no dependency on it."
const MAR21_TENORS = [0.25, 0.5, 1.0, 2.0, 3.0, 5.0, 10.0, 15.0, 20.0, 30.0]

const SECONDS_PER_DAY = 86400
const SECONDS_PER_MINUTE = 60

function check_currency(currency::AbstractString, owner::AbstractString)
    occursin(r"^[A-Z]{3}$", currency) || throw(
        ArgumentError(
            "$owner: currency must be 3 capital ASCII letters, got $(repr(currency))"
        )
    )
    return String(currency)
end

"The book views of a variation margin measure: the present values as priced, or mirrored (negated)."
const BOOK_VIEWS = ("as_priced", "mirror")

"An agreement or netting set reference: a letter or digit first, then letters, digits, `_`, `.` or `-`."
function check_ref(ref::AbstractString, field::AbstractString)
    occursin(r"^[A-Za-z0-9][A-Za-z0-9_.-]*$", ref) || throw(
        ArgumentError(
            "$field must start with a letter or digit and hold only letters, digits, '_', '.' or '-', got $(repr(ref))"
        )
    )
    return String(ref)
end

function check_range(value::Integer, lo::Integer, hi::Integer, field::AbstractString)
    lo <= value <= hi || throw(ArgumentError("$field must be in $lo:$hi, got $value"))
    return Int(value)
end

function check_nonnegative(value::Integer, field::AbstractString)
    value >= 0 || throw(ArgumentError("$field must be >= 0, got $value"))
    return Int(value)
end

"Who the batch runs for: a regulatory perimeter (D-122(2)), pinned at the run's cut-off."
struct Perimeter
    kind::Symbol
    id::String
    function Perimeter(kind::Symbol, id::AbstractString)
        kind in PERIMETER_KINDS || throw(
            ArgumentError(
                "Perimeter: kind must be one of $(join(PERIMETER_KINDS, ", ")), got $(repr(kind))"
            )
        )
        isempty(id) && throw(ArgumentError("Perimeter: id must not be empty"))
        return new(kind, String(id))
    end
end

"GIRR delta of one currency: the sensitivity to a bump of `bump_bp` basis points at each tenor (years)."
struct GirrDeltaMeasure
    currency::String
    bump_bp::Float64
    tenors::Vector{Float64}
end

function GirrDeltaMeasure(
        currency::AbstractString; bump_bp::Real = 1.0,
        tenors::AbstractVector{<:Real} = MAR21_TENORS
    )
    check_currency(currency, "GirrDeltaMeasure")
    (isfinite(bump_bp) && bump_bp > 0) || throw(
        ArgumentError(
            "GirrDeltaMeasure: bump_bp must be positive and finite, got $bump_bp"
        )
    )
    # The canonical hash holds a bump to 0.01 bp; a finer bump would hash like its neighbour.
    abs(bump_bp * 100 - round(bump_bp * 100)) < 1.0e-9 || throw(
        ArgumentError(
            "GirrDeltaMeasure: bump_bp must be a multiple of 0.01 (the hash resolution), got $bump_bp"
        )
    )
    isempty(tenors) && throw(ArgumentError("GirrDeltaMeasure: tenors must not be empty"))
    ts = Float64[t for t in tenors]
    all(t -> isfinite(t) && t > 0, ts) || throw(
        ArgumentError(
            "GirrDeltaMeasure: tenors must be positive years, got $ts"
        )
    )
    issorted(ts) && allunique(ts) || throw(
        ArgumentError(
            "GirrDeltaMeasure: tenors must be strictly increasing, got $ts"
        )
    )
    return GirrDeltaMeasure(String(currency), Float64(bump_bp), ts)
end

"The GIRR delta charge of one currency (MAR21.4 to 21.7), computed from its net GIRR delta."
struct GirrDeltaChargeMeasure
    currency::String
    function GirrDeltaChargeMeasure(currency::AbstractString)
        return new(check_currency(currency, "GirrDeltaChargeMeasure"))
    end
end

"""
The variation margin of one netting set under one collateral agreement (spec 32b): the collateral call
on the present values of its trades. The agreement and the netting set are named by reference, the
book view says whether the present values are taken as priced or mirrored. No default book view.
"""
struct VariationMarginMeasure
    agreement_ref::String
    netting_set_ref::String
    currency::String
    book_view::String
    function VariationMarginMeasure(
            agreement_ref::AbstractString, netting_set_ref::AbstractString,
            currency::AbstractString, book_view::AbstractString
        )
        a = check_ref(agreement_ref, "VariationMarginMeasure: agreement_ref")
        n = check_ref(netting_set_ref, "VariationMarginMeasure: netting_set_ref")
        c = check_currency(currency, "VariationMarginMeasure")
        book_view in BOOK_VIEWS || throw(
            ArgumentError(
                "VariationMarginMeasure: book_view must be \"as_priced\" or \"mirror\", got $(repr(book_view))"
            )
        )
        return new(a, n, c, String(book_view))
    end
end

"A measure is a value the batch computes: a GIRR delta by shift-and-revalue, the GIRR delta charge, or a variation margin."
const Measure = Union{GirrDeltaMeasure, GirrDeltaChargeMeasure, VariationMarginMeasure}

"The clock time at which a batch's run instant falls, in the named time zone (D-016, D-024)."
struct DailySchedule
    hour::Int
    minute::Int
    time_zone::String
    function DailySchedule(hour::Integer, minute::Integer, time_zone::AbstractString)
        h = check_range(hour, 0, 23, "DailySchedule: hour")
        m = check_range(minute, 0, 59, "DailySchedule: minute")
        isempty(time_zone) && throw(ArgumentError("DailySchedule: time_zone must not be empty"))
        return new(h, m, String(time_zone))
    end
end

"The hard deadline of a batch's results, with the lead time of its escalation (spec 06, D-028)."
struct Deadline
    hour::Int
    minute::Int
    days_after::Int
    escalation_lead_minutes::Int
    function Deadline(
            hour::Integer, minute::Integer; days_after::Integer = 1,
            escalation_lead_minutes::Integer
        )
        h = check_range(hour, 0, 23, "Deadline: hour")
        m = check_range(minute, 0, 59, "Deadline: minute")
        d = check_nonnegative(days_after, "Deadline: days_after")
        e = check_nonnegative(escalation_lead_minutes, "Deadline: escalation_lead_minutes")
        return new(h, m, d, e)
    end
end

"""
A batch: a name, its perimeter, the measures it computes, its daily schedule and its deadline.
The time from the schedule's run instant to the deadline is the window (see `window_seconds`).
"""
struct BatchDefinition
    name::String
    perimeter::Perimeter
    measures::Vector{Measure}
    schedule::DailySchedule
    deadline::Deadline
    function BatchDefinition(
            name::AbstractString, perimeter::Perimeter, measures::AbstractVector,
            schedule::DailySchedule, deadline::Deadline
        )
        isempty(name) && throw(ArgumentError("BatchDefinition: name must not be empty"))
        isempty(measures) && throw(ArgumentError("BatchDefinition: measures must not be empty"))
        ms = Measure[m for m in measures]
        check_measures(ms)
        w = window_seconds(schedule, deadline)
        w > 0 || throw(
            ArgumentError(
                "BatchDefinition: deadline must be after the start of the run: the run starts at " *
                    "$(schedule.hour):$(lpad(schedule.minute, 2, '0')) and the deadline is " *
                    "$(deadline.days_after) day(s) later at $(deadline.hour):$(lpad(deadline.minute, 2, '0'))"
            )
        )
        lead = deadline.escalation_lead_minutes * SECONDS_PER_MINUTE
        lead <= w || throw(
            ArgumentError(
                "BatchDefinition: deadline.escalation_lead_minutes ($(deadline.escalation_lead_minutes) " *
                    "minutes) is longer than the window of $(w / SECONDS_PER_MINUTE) minutes"
            )
        )
        return new(String(name), perimeter, ms, schedule, deadline)
    end
end

function check_measures(ms::Vector{Measure})
    delta = [m.currency for m in ms if m isa GirrDeltaMeasure]
    length(unique(delta)) == length(delta) || throw(
        ArgumentError(
            "BatchDefinition: measures has two GIRR delta measures for the same currency"
        )
    )
    charge = [m.currency for m in ms if m isa GirrDeltaChargeMeasure]
    length(unique(charge)) == length(charge) || throw(
        ArgumentError(
            "BatchDefinition: measures has two GIRR delta charge measures for the same currency"
        )
    )
    # Each agreement and each netting set has one margin chain: its job ids would collide otherwise.
    agreements = [m.agreement_ref for m in ms if m isa VariationMarginMeasure]
    length(unique(agreements)) == length(agreements) || throw(
        ArgumentError(
            "BatchDefinition: measures has two variation margin measures for the same agreement_ref"
        )
    )
    netting = [m.netting_set_ref for m in ms if m isa VariationMarginMeasure]
    length(unique(netting)) == length(netting) || throw(
        ArgumentError(
            "BatchDefinition: measures has two variation margin measures for the same netting_set_ref"
        )
    )
    return nothing
end

"Seconds from the run instant to the deadline. Non-positive means the deadline is not after the start."
function window_seconds(schedule::DailySchedule, deadline::Deadline)::Float64
    start = schedule.hour * 3600 + schedule.minute * SECONDS_PER_MINUTE
    stop = deadline.hour * 3600 + deadline.minute * SECONDS_PER_MINUTE
    return Float64(deadline.days_after * SECONDS_PER_DAY + stop - start)
end

"The window of a batch in seconds, from its run instant to its deadline."
window_seconds(def::BatchDefinition)::Float64 = window_seconds(def.schedule, def.deadline)
