# The job graph of a batch: jobs, their dependencies, validation and the demo planner (D-122(3)).

"""
A unit of work of a batch: an identifier, its estimated duration and the jobs it waits for. A job
that runs a model also has the model code (`model`, empty for the IRS stages of the demo) and the
name each prerequisite takes in the model's inputs (`input_names`: name => job id). `literal_inputs`
holds the inputs whose value is known at planning time (name => value, for example the book view).
"""
struct Job
    id::String
    duration_seconds::Float64
    depends_on::Vector{String}
    model::String
    input_names::Vector{Pair{String, String}}
    literal_inputs::Vector{Pair{String, String}}
    function Job(
            id::AbstractString, duration_seconds::Real, depends_on::AbstractVector{<:AbstractString};
            model::AbstractString = "", input_names = Pair{String, String}[],
            literal_inputs = Pair{String, String}[]
        )
        isempty(id) && throw(ArgumentError("Job: id must not be empty"))
        (isfinite(duration_seconds) && duration_seconds >= 0) || throw(
            ArgumentError(
                "Job $(repr(id)): duration_seconds must be finite and >= 0, got $duration_seconds"
            )
        )
        deps = String[String(d) for d in depends_on]
        names = Pair{String, String}[String(n) => String(t) for (n, t) in input_names]
        for (n, t) in names
            t in deps || throw(
                ArgumentError(
                    "Job $(repr(id)): input $(repr(n)) names $(repr(t)), which is not one of its dependencies"
                )
            )
        end
        allunique(first.(names)) || throw(ArgumentError("Job $(repr(id)): two inputs have the same name"))
        lits = Pair{String, String}[String(n) => String(v) for (n, v) in literal_inputs]
        allunique(first.(lits)) || throw(ArgumentError("Job $(repr(id)): two literal inputs have the same name"))
        return new(String(id), Float64(duration_seconds), deps, String(model), names, lits)
    end
end

Base.:(==)(a::Job, b::Job) =
    a.id == b.id && a.duration_seconds == b.duration_seconds && a.depends_on == b.depends_on &&
    a.model == b.model && a.input_names == b.input_names && a.literal_inputs == b.literal_inputs

"Dependencies by job id, for a list of job ids. Every dependency is in the list."
function dependency_map(ids::Vector{String}, jobs)
    return Dict{String, Vector{String}}(j.id => copy(j.depends_on) for j in jobs)
end

"Each job's successors (the jobs that wait for it), by id, sorted."
function successor_map(ids::Vector{String}, deps::Dict{String, Vector{String}})
    succs = Dict{String, Vector{String}}(id => String[] for id in ids)
    for id in ids, d in deps[id]
        push!(succs[d], id)
    end
    for id in ids
        sort!(succs[id])
    end
    return succs
end

"""
    check_graph(jobs)

Rejects duplicate ids and dependencies on unknown jobs, each with an ArgumentError naming the job.
"""
function check_graph(jobs::AbstractVector{Job})
    seen = Set{String}()
    for j in jobs
        j.id in seen && throw(ArgumentError("duplicate job id $(repr(j.id))"))
        push!(seen, j.id)
    end
    for j in jobs, d in j.depends_on
        d in seen || throw(ArgumentError("job $(repr(j.id)) depends on unknown job $(repr(d))"))
    end
    return nothing
end

"""
    topo_order(ids, deps)

A topological order of the jobs, smallest id first among those ready. A cycle raises an
ArgumentError naming a job on the cycle.
"""
function topo_order(ids::Vector{String}, deps::Dict{String, Vector{String}})
    indeg = Dict{String, Int}(id => length(deps[id]) for id in ids)
    succs = successor_map(ids, deps)
    ready = sort!([id for id in ids if indeg[id] == 0])
    order = String[]
    while !isempty(ready)
        id = popfirst!(ready)
        push!(order, id)
        newly = String[]
        for s in succs[id]
            indeg[s] -= 1
            indeg[s] == 0 && push!(newly, s)
        end
        append!(ready, newly)
        sort!(ready)
    end
    length(order) == length(ids) && return order
    throw(ArgumentError("job dependency cycle through job $(repr(cycle_member(ids, deps, order)))"))
end

# A job left unordered still waits for an unordered job; following waits from any of them must
# revisit a job, and the revisited job lies on the cycle.
function cycle_member(ids::Vector{String}, deps::Dict{String, Vector{String}}, order::Vector{String})
    left = setdiff(Set(ids), Set(order))
    cur = minimum(left)
    visited = Set{String}()
    while cur ∉ visited
        push!(visited, cur)
        cur = minimum(d for d in deps[cur] if d in left)
    end
    return cur
end

"""
    jobs_for(def, n_positions; chunk, seconds_per_position, seconds_per_curve_bump,
             netting_seconds = 60.0, charge_seconds = 60.0, exposure_seconds = 60.0,
             call_seconds = 60.0)

The job graph of the demo for a batch over `n_positions` positions, per currency:
stage 1, one job per shocked curve (the base and one per tenor), shared by all positions;
stage 2, one revaluation job per chunk of `chunk` positions, waiting for all stage-1 jobs of its
currency; stage 3, one netting job waiting for all stage-2 jobs of the currency; stage 4, one
charge job per GIRR delta charge measure, waiting for the netting job of its currency.
Each variation margin measure adds, after those stages: one `pv/<agreement_ref>/chunk-NNNN` job per
chunk (model `irs:pv_chunk`, waiting for the curves of its currency, as the revaluation jobs do);
one `exposure/<netting_set_ref>` job (model `collateral:exposure`) waiting for all of its pv jobs,
named chunk_NNNN, and carrying its book view as a literal input; one `vm_collateral_call/<agreement_ref>` job (model `collateral:vm_collateral_call`) waiting for the
exposure job. The durations are estimates given by the caller; the netting, charge, exposure and
call durations are prototype defaults, not measured.
"""
function jobs_for(
        def::BatchDefinition, n_positions::Integer; chunk::Integer = 50,
        seconds_per_position::Real, seconds_per_curve_bump::Real,
        netting_seconds::Real = 60.0, charge_seconds::Real = 60.0,
        exposure_seconds::Real = 60.0, call_seconds::Real = 60.0
    )
    n_positions >= 1 || throw(ArgumentError("jobs_for: n_positions must be at least 1, got $n_positions"))
    chunk >= 1 || throw(ArgumentError("jobs_for: chunk must be at least 1, got $chunk"))
    seconds_per_position >= 0 || throw(ArgumentError("jobs_for: seconds_per_position must be >= 0"))
    seconds_per_curve_bump >= 0 || throw(ArgumentError("jobs_for: seconds_per_curve_bump must be >= 0"))
    jobs = Job[]
    curves = Dict{String, Vector{String}}()   # the curve jobs of each currency, made once
    irs_currencies = sort!(unique(m.currency for m in def.measures if !(m isa VariationMarginMeasure)))
    for c in irs_currencies
        revals = chunk_jobs!(
            jobs, "reval/$c",
            curves_of!(jobs, curves, def, c, seconds_per_curve_bump), n_positions, chunk,
            seconds_per_position, ""
        )
        net = Job("net/$c", netting_seconds, revals)
        push!(jobs, net)
        for m in def.measures
            m isa GirrDeltaChargeMeasure && m.currency == c &&
                push!(jobs, Job("charge/$c", charge_seconds, [net.id]))
        end
    end
    for m in def.measures
        m isa VariationMarginMeasure || continue
        pvs = chunk_jobs!(
            jobs, "pv/$(m.agreement_ref)",
            curves_of!(jobs, curves, def, m.currency, seconds_per_curve_bump), n_positions, chunk,
            seconds_per_position, "irs:pv_chunk"
        )
        names = Pair{String, String}["chunk_$(lpad(i - 1, 4, '0'))" => id for (i, id) in enumerate(pvs)]
        ex = Job(
            "exposure/$(m.netting_set_ref)", exposure_seconds, pvs;
            model = "collateral:exposure", input_names = names,
            literal_inputs = ["book_view" => m.book_view]
        )
        push!(jobs, ex)
        push!(
            jobs, Job(
                "vm_collateral_call/$(m.agreement_ref)", call_seconds, [ex.id];
                model = "collateral:vm_collateral_call", input_names = ["exposure" => ex.id]
            )
        )
    end
    return jobs
end

# The curve jobs of a currency, made the first time the currency is needed and shared after that.
function curves_of!(
        jobs::Vector{Job}, cache::Dict{String, Vector{String}}, def::BatchDefinition,
        currency::String, seconds::Real
    )
    haskey(cache, currency) || (cache[currency] = curve_jobs!(jobs, currency, curve_tenors(def, currency), seconds))
    return cache[currency]
end

# The tenors of a currency's curve: those of its GIRR delta measure, else the MAR21 tenors.
function curve_tenors(def::BatchDefinition, currency::String)
    for m in def.measures
        m isa GirrDeltaMeasure && m.currency == currency && return m.tenors
    end
    return MAR21_TENORS
end

function curve_jobs!(jobs::Vector{Job}, currency::String, tenors::Vector{Float64}, seconds::Real)
    ids = String["curve/$currency/base"]
    for t in tenors
        push!(ids, "curve/$currency/tenor-$(t)y")
    end
    for id in ids
        push!(jobs, Job(id, seconds, String[]))
    end
    return ids
end

# The chunks of `n` positions, `chunk` positions to a job, each job waiting for `depends`. Ids are
# `<prefix>/chunk-NNNN`; the chunk ordinals are 0-based (D-121). Used by the revaluation and pv jobs.
function chunk_jobs!(
        jobs::Vector{Job}, prefix::String, depends::Vector{String}, n::Integer,
        chunk::Integer, seconds_per_position::Real, model::String
    )
    ids = String[]
    for k in 0:(cld(n, chunk) - 1)
        size = min(chunk, n - k * chunk)
        id = "$prefix/chunk-$(lpad(k, 4, '0'))"
        push!(jobs, Job(id, size * seconds_per_position, depends; model = model))
        push!(ids, id)
    end
    return ids
end
