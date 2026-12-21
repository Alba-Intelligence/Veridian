# The demonstration's batch definition and its invented denominators.

"""
Invented whole-bank denominators of the demonstration, in USD. They are NOT bank data: they are
chosen so that the ratios of the demo book fall in [0, 1]. Each is printed with the word INVENTED.
"""
const DEMO_DENOMINATORS = (
    total_rwea = 2.0e10,
    total_assets = 5.0e10,
    total_liabilities = 5.0e10,
)

"The batch of the demonstration: GIRR delta and its charge in USD, one book, a daily run and a deadline."
function demo_definition()
    return BatchDefinition(
        "IRS-OVERNIGHT-DEMO", Perimeter(:book, "USD-OIS-DEMO"),
        [GirrDeltaMeasure("USD"), GirrDeltaChargeMeasure("USD")],
        DailySchedule(18, 0, "America/New_York"),
        Deadline(8, 0; days_after = 1, escalation_lead_minutes = 30)
    )
end
