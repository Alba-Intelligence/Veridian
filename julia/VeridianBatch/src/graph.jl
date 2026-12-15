# The job graph of a batch: jobs, their dependencies, validation and the demo planner (D-122(3)).

"A unit of work of a batch: an identifier, its estimated duration and the jobs it waits for."
struct Job
    id::String
    duration_seconds::Float64
    depends_on::Vector{String}
    function Job(id::AbstractString, duration_seconds::Real, depends_on::AbstractVector{<:AbstractString})
        isempty(id) && throw(ArgumentError("Job: id must not be empty"))
        (isfinite(duration_seconds) && duration_seconds >= 0) || throw(ArgumentError(
            "Job $(repr(id)): duration_seconds must be finite and >= 0, got $duration_seconds"))
        return new(String(id), Float64(duration_seconds), String[String(d) for d in depends_on])
    end
end

Base.:(==)(a::Job, b::Job) =
    a.id == b.id && a.duration_seconds == b.duration_seconds && a.depends_on == b.depends_on

"Dependencies by job id, for a list of job ids. Every dependency is in the list."
function dependency_map(ids::Vector{String}, jobs)
    return Dict{String,Vector{String}}(j.id => copy(j.depends_on) for j in jobs)
end

"Each job's successors (the jobs that wait for it), by id, sorted."
function successor_map(ids::Vector{String}, deps::Dict{String,Vector{String}})
    succs = Dict{String,Vector{String}}(id => String[] for id in ids)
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
function topo_order(ids::Vector{String}, deps::Dict{String,Vector{String}})
    indeg = Dict{String,Int}(id => length(deps[id]) for id in ids)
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
function cycle_member(ids::Vector{String}, deps::Dict{String,Vector{String}}, order::Vector{String})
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
             netting_seconds = 60.0, charge_seconds = 60.0)

The job graph of the demo for a batch over `n_positions` positions, per currency:
stage 1, one job per shocked curve (the base and one per tenor), shared by all positions;
stage 2, one revaluation job per chunk of `chunk` positions, waiting for all stage-1 jobs of its
currency; stage 3, one netting job waiting for all stage-2 jobs of the currency; stage 4, one
charge job per GIRR delta charge measure, waiting for the netting job of its currency.
The durations are estimates given by the caller; `netting_seconds` and `charge_seconds` are
prototype defaults, not measured.
"""
function jobs_for(def::BatchDefinition, n_positions::Integer; chunk::Integer = 50,
                  seconds_per_position::Real, seconds_per_curve_bump::Real,
                  netting_seconds::Real = 60.0, charge_seconds::Real = 60.0)
    n_positions >= 1 || throw(ArgumentError("jobs_for: n_positions must be at least 1, got $n_positions"))
    chunk >= 1 || throw(ArgumentError("jobs_for: chunk must be at least 1, got $chunk"))
    seconds_per_position >= 0 || throw(ArgumentError("jobs_for: seconds_per_position must be >= 0"))
    seconds_per_curve_bump >= 0 || throw(ArgumentError("jobs_for: seconds_per_curve_bump must be >= 0"))
    jobs = Job[]
    currencies = sort!(unique(m.currency for m in def.measures))
    for c in currencies
        curves = curve_jobs!(jobs, c, curve_tenors(def, c), seconds_per_curve_bump)
        revals = reval_jobs!(jobs, c, curves, n_positions, chunk, seconds_per_position)
        net = Job("net/$c", netting_seconds, revals)
        push!(jobs, net)
        for m in def.measures
            m isa GirrDeltaChargeMeasure && m.currency == c &&
                push!(jobs, Job("charge/$c", charge_seconds, [net.id]))
        end
    end
    return jobs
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

function reval_jobs!(jobs::Vector{Job}, currency::String, curves::Vector{String}, n::Integer,
                     chunk::Integer, seconds_per_position::Real)
    ids = String[]
    for k in 0:(cld(n, chunk) - 1)   # chunk ordinals are 0-based (D-121)
        size = min(chunk, n - k * chunk)
        id = "reval/$currency/chunk-$(lpad(k, 4, '0'))"
        push!(jobs, Job(id, size * seconds_per_position, curves))
        push!(ids, id)
    end
    return ids
end
