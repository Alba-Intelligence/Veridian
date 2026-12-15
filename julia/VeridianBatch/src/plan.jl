# Planning backward from the deadline (D-122(3)): the critical-path method (earliest and latest
# times, slack, critical path), list scheduling on a fixed number of identical workers, the
# release refusal and the early warning. No solver: every step is a pass over the graph.

"""
    Plan

The plan of a job graph against a window (seconds from the start of the run to the deadline).
`earliest_*` and `latest_start`, `slack` and `critical_path` are the critical-path method with
unlimited workers; `start`, `finish` and `projected_completion` are the list-scheduling
simulation on `workers` identical workers. `feasible` is true when the projected completion is
no later than the window.
"""
struct Plan
    jobs::Vector{Job}
    workers::Int
    window_seconds::Float64
    earliest_start::Dict{String,Float64}
    earliest_finish::Dict{String,Float64}
    latest_start::Dict{String,Float64}
    slack::Dict{String,Float64}
    critical_path::Vector{String}
    critical_path_seconds::Float64
    start::Dict{String,Float64}
    finish::Dict{String,Float64}
    projected_completion::Float64
    feasible::Bool
end

Base.:(==)(a::Plan, b::Plan) = all(f -> getfield(a, f) == getfield(b, f), fieldnames(Plan))

"A release refused because the schedule cannot finish inside its window (D-122(3))."
struct ScheduleInfeasible <: Exception
    projected_completion::Float64
    window_seconds::Float64
end

function Base.showerror(io::IO, e::ScheduleInfeasible)
    print(io, "ScheduleInfeasible: projected completion $(e.projected_completion) s is after the " *
              "window of $(e.window_seconds) s; the schedule is refused at release (D-122)")
end

"""
    plan(jobs, workers, window_seconds)

Plans `jobs` on `workers` identical workers against a window of `window_seconds`. Returns a
`Plan`; an infeasible plan is returned with `feasible = false`, and `release_check` refuses it.
"""
function plan(jobs::AbstractVector{Job}, workers::Integer, window::Real)::Plan
    workers >= 1 || throw(ArgumentError("plan: workers must be at least 1, got $workers"))
    (isfinite(window) && window > 0) || throw(ArgumentError(
        "plan: window_seconds must be positive and finite, got $window"))
    sorted = sort(collect(jobs); by = j -> j.id)
    check_graph(sorted)
    ids = String[j.id for j in sorted]
    deps = dependency_map(ids, sorted)
    order = topo_order(ids, deps)
    dur = Dict{String,Float64}(j.id => j.duration_seconds for j in sorted)
    es, ef, ls, slack, cp, cp_len = critical_path_method(order, deps, dur, Float64(window))
    starts, finishes, projected = list_schedule(order, deps, dur, Int(workers), 0.0)
    return Plan(sorted, Int(workers), Float64(window), es, ef, ls, slack, cp, cp_len,
                starts, finishes, projected, projected <= window)
end

# Critical-path method with unlimited workers. Earliest start and finish run forward; latest start
# runs backward from the window (the deadline), so slack is measured against the window. The
# critical path is the longest chain by duration.
function critical_path_method(order::Vector{String}, deps::Dict{String,Vector{String}},
                              dur::Dict{String,Float64}, window::Float64)
    succs = successor_map(order, deps)
    es = Dict{String,Float64}()
    ef = Dict{String,Float64}()
    for id in order
        es[id] = maximum((ef[d] for d in deps[id]); init = 0.0)
        ef[id] = es[id] + dur[id]
    end
    ls = Dict{String,Float64}()
    lf = Dict{String,Float64}()
    for id in reverse(order)
        lf[id] = isempty(succs[id]) ? window : minimum(ls[s] for s in succs[id])
        ls[id] = lf[id] - dur[id]
    end
    slack = Dict{String,Float64}(id => ls[id] - es[id] for id in order)
    cp, len = longest_chain(order, deps, ef)
    return es, ef, ls, slack, cp, len
end

# The chain ending at the job with the largest earliest finish, walked back through the
# predecessor that sets each earliest start. Ties go to the smallest id.
function longest_chain(order::Vector{String}, deps::Dict{String,Vector{String}}, ef::Dict{String,Float64})
    isempty(order) && return String[], 0.0
    last = order[1]
    for id in order
        ef[id] > ef[last] && (last = id)
    end
    chain = String[last]
    cur = last
    while !isempty(deps[cur])
        prev = ""
        best = -Inf
        for d in sort(deps[cur])
            if ef[d] > best
                best = ef[d]
                prev = d
            end
        end
        push!(chain, prev)
        cur = prev
    end
    return reverse(chain), ef[last]
end

"""
    list_schedule(order, deps, dur, workers, t0)

Simulates the jobs on `workers` identical workers from time `t0`. Whenever a worker is free it
takes the ready job with the longest remaining path (ties by id). Returns the start and finish
times by id and the projected completion (the last finish).
"""
function list_schedule(order::Vector{String}, deps::Dict{String,Vector{String}},
                       dur::Dict{String,Float64}, workers::Int, t0::Float64)
    tail = remaining_path(order, deps, dur)
    starts = Dict{String,Float64}()
    finishes = Dict{String,Float64}()
    done = Set{String}()
    pending = Set(order)
    running = Tuple{Float64,String}[]
    free = workers
    t = t0
    while length(done) < length(order)
        finished = [r for r in running if r[1] <= t]
        for (_, id) in finished
            push!(done, id)
        end
        free += length(finished)
        filter!(r -> r[1] > t, running)
        ready = [id for id in order if id in pending && all(d -> d in done, deps[id])]
        sort!(ready; by = id -> (-tail[id], id))
        for id in ready
            free == 0 && break
            starts[id] = t
            finishes[id] = t + dur[id]
            push!(running, (t + dur[id], id))
            delete!(pending, id)
            free -= 1
        end
        length(done) == length(order) && break
        isempty(running) && error("internal: list scheduling stalled with $(length(pending)) jobs pending")
        t = minimum(first.(running))
    end
    projected = isempty(finishes) ? t0 : maximum(values(finishes))
    return starts, finishes, projected
end

# Longest remaining path from each job to the end of the graph, including the job's own duration.
function remaining_path(order::Vector{String}, deps::Dict{String,Vector{String}}, dur::Dict{String,Float64})
    succs = successor_map(order, deps)
    tail = Dict{String,Float64}()
    for id in reverse(order)
        tail[id] = dur[id] + maximum((tail[s] for s in succs[id]); init = 0.0)
    end
    return tail
end

"""
    release_check(plan)

Refuses a plan whose projected completion is after its window, with a `ScheduleInfeasible`
naming both numbers. A feasible plan returns `nothing`.
"""
function release_check(p::Plan)
    p.feasible || throw(ScheduleInfeasible(p.projected_completion, p.window_seconds))
    return nothing
end

"""
    early_warning(plan, now_seconds, completed; observed_durations = Dict())

True when the remaining jobs, started from `now_seconds` on the same workers, project to a
completion after the window: escalation fires before the deadline is missed. `completed` is the
set of finished job ids. `observed_durations` gives the duration seen so far for a job that is
running longer than planned; unlisted jobs take their planned duration. Jobs that were started
but not completed are treated as not started, which is pessimistic.
"""
function early_warning(p::Plan, now::Real, completed::AbstractSet{String};
                       observed_durations::AbstractDict{String,<:Real} = Dict{String,Float64}())
    known = Set(j.id for j in p.jobs)
    for id in completed
        id in known || throw(ArgumentError("early_warning: completed job $(repr(id)) is not in the plan"))
    end
    for id in keys(observed_durations)
        id in known || throw(ArgumentError("early_warning: observed job $(repr(id)) is not in the plan"))
    end
    remaining = sort!([j.id for j in p.jobs if !(j.id in completed)])
    isempty(remaining) && return false
    deps = Dict{String,Vector{String}}(
        j.id => String[d for d in j.depends_on if !(d in completed)] for j in p.jobs if !(j.id in completed))
    dur = Dict{String,Float64}(
        j.id => Float64(get(observed_durations, j.id, j.duration_seconds)) for j in p.jobs if !(j.id in completed))
    _, _, projected = list_schedule(remaining, deps, dur, p.workers, Float64(now))
    return projected > p.window_seconds
end
