# The canonical hash of a batch definition (D-122(2)). The encoding is VeridianCanonical's
# `sha256_v1`: this file only maps each field onto a kinded value (a rate, a year fraction, an
# integer, a string) and does not encode anything itself.

"""
    definition_value(def)

The definition as a canonical value: a named record of strings, integers, a rate for each bump
and exact year fractions for each tenor. A bump is held as a rate, so it is rounded to the
canonical 0.01 basis point; a change below that is not a change of definition.
"""
function definition_value(def::BatchDefinition)
    return (
        name = def.name,
        perimeter = (kind = String(def.perimeter.kind), id = def.perimeter.id),
        measures = [measure_value(m) for m in def.measures],
        schedule = (
            hour = Int64(def.schedule.hour),
            minute = Int64(def.schedule.minute),
            time_zone = def.schedule.time_zone,
        ),
        deadline = (
            hour = Int64(def.deadline.hour),
            minute = Int64(def.deadline.minute),
            days_after = Int64(def.deadline.days_after),
            escalation_lead_minutes = Int64(def.deadline.escalation_lead_minutes),
        ),
    )
end

measure_value(m::GirrDeltaMeasure) = (
    type = "girr_delta",
    currency = m.currency,
    bump = Rate(m.bump_bp / 10000),  # basis points to a decimal rate
    tenors = [YearFraction(rationalize(t)) for t in m.tenors],
)

measure_value(m::GirrDeltaChargeMeasure) = (type = "girr_delta_charge", currency = m.currency)

measure_value(m::VariationMarginMeasure) = (
    type = "variation_margin",
    agreement_ref = m.agreement_ref,
    netting_set_ref = m.netting_set_ref,
    currency = m.currency,
    book_view = m.book_view,
)

"""
    definition_hash(def)::String

The hex text of the `sha256_v1` content hash of the definition. Equal definitions hash equal on
any worker; changing any field changes the hash.
"""
definition_hash(def::BatchDefinition)::String = bytes2hex(content_hash(definition_value(def)))
