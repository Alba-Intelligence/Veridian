"""
    VeridianBatch

Prototype of D-122: a batch definition written as typed Julia constructors, its canonical hash
(through VeridianCanonical), and the planner that works the batch's job graph backward from its
deadline: critical path, latest starts, slack, list scheduling, release refusal and early warning.
No solver. Scope and vocabulary follow `specs/batch/06-batch-scheduling.allium`.
"""
module VeridianBatch

using VeridianCanonical: Rate, YearFraction, content_hash

include("definition.jl")
include("hashing.jl")
include("graph.jl")
include("plan.jl")

export Perimeter, GirrDeltaMeasure, GirrDeltaChargeMeasure, VariationMarginMeasure, DailySchedule, Deadline
export BatchDefinition
export MAR21_TENORS, window_seconds, definition_hash
export Job, jobs_for, Plan, plan, release_check, early_warning, ScheduleInfeasible

end # module
