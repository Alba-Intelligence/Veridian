# The warm-up of a worker, run before `ready` (bin/worker.jl). A first job spends about 20 s compiling
# the pricer and the result codec; compiled here, it does not count against the first real job, and a
# worker is offered work only when it can do it. One swap goes through each production model along the
# path of a real job: bundle decoding, input files, the model, the result file and its check. The files
# are in a temporary directory: nothing reaches the worker's result directory.
# The start timeout of the control plane (spec 07 worker_start_timeout) covers the warm-up.

const WARM_UP_ID = "0"^64

"""
    warm_up_requested() -> Union{Bool, Nothing}

`VERIDIAN_WARM_UP`: unset or "1" warms up, "0" skips (the test harnesses, which start many workers and
run no production job on most of them). Any other value is `nothing`: the worker must not start.
"""
function warm_up_requested()::Union{Bool, Nothing}
    value = get(ENV, "VERIDIAN_WARM_UP", "1")
    return value == "1" ? true : value == "0" ? false : nothing
end

"""
    warm_up_collateral_requested() -> Bool

`VERIDIAN_WARM_UP_COLLATERAL=1` also warms up the collateral models (WarmUpCollateral.jl) at start-up, about
3 minutes cold (docs/design/open-tasks.md, J7). Unset or "0" leaves them out of the start-up pass. This is the
opt-in for hosts whose package image has no collateral shapes. The precompile workload (D-143) always runs
them, so on a host with the cached image the start-up pass costs little more than a run of the cases.
"""
warm_up_collateral_requested()::Bool = get(ENV, "VERIDIAN_WARM_UP_COLLATERAL", "0") == "1"

"A production model did not succeed in the warm-up: the worker must not report `ready`."
struct WarmUpError <: Exception
    reason::String
end

Base.showerror(io::IO, e::WarmUpError) = print(io, "warm-up failed: ", e.reason)

# Runs one job of `model` through decode_command and run_job; returns the parsed `succeeded` frame.
function warm_up_job(
        dir::AbstractString, model::AbstractString, inputs, prerequisites, log::IO;
        as_of::AbstractString = "2026-01-01T00:00:00.000000Z"
    )
    frame = encode_frame(
        "v" => PROTOCOL_VERSION, "type" => "bundle", "jobs" => [
            Dict{String, Any}(
                "work_item" => 0, "purpose" => "computation", "calc_id" => "calc/sha256_v1/" * WARM_UP_ID,
                "model" => model, "as_of" => as_of,
                "inputs" => inputs, "prerequisites" => prerequisites
            ),
        ]
    )
    output = IOBuffer()
    run_job(only(decode_command(frame).jobs), output, dir, log)
    seekstart(output)
    reply = nothing
    while (body = read_frame(output)) !== nothing
        reply = JSON.parse(String(body))
    end
    reply["type"] == "succeeded" || throw(WarmUpError("$model: $(get(reply, "reason", reply["type"]))"))
    return reply
end

"""
    warm_up(; log = stderr, collateral = warm_up_collateral_requested()) -> Vector{String}

Runs each production model once on a book of one swap and returns their code identifiers.
With `collateral` (default: VERIDIAN_WARM_UP_COLLATERAL=1) it also runs the collateral cases.
The production models must be registered. Throws a `WarmUpError` when one does not succeed.
"""
function warm_up(; log::IO = stderr, collateral::Bool = warm_up_collateral_requested())::Vector{String}
    started = time_ns()
    collateral = mktempdir() do dir
        function scalar(name, text)
            path = joinpath(dir, name)
            write(path, text)
            return Dict{String, Any}(
                "name" => name, "content_id" => "content/sha256_v1/" * WARM_UP_ID,
                "ref" => file_uri(path)
            )
        end
        chunk = [
            scalar(name, text) for (name, text) in (
                    "seed" => "1", "n_positions" => "1", "chunk_index" => "0", "chunk_size" => "1",
                    "as_of" => "2026-01-01",
                )
        ]
        price = warm_up_job(dir, IRS_PRICE_CHUNK, chunk, Any[], log)
        warm_up_job(dir, IRS_VALUE_CHUNK, chunk, Any[], log)
        warm_up_job(
            dir, IRS_CHARGE, Any[], [
                Dict{String, Any}(
                    "name" => "chunk-0", "result_id" => price["result_hash"], "ref" => price["result_ref"]
                ),
            ], log
        )
        collateral ? warm_up_collateral(dir; log = log) : String[]
    end
    println(log, "warm-up done in ", round((time_ns() - started) / 1.0e9; digits = 1), " s")
    flush(log)
    return [IRS_PRICE_CHUNK, IRS_VALUE_CHUNK, IRS_CHARGE, collateral...]
end

# Precompile workload (PrecompileTools): run once when the package is precompiled, so the native code of the
# worker loop and of the production path is in the package image and a start does not compile it. It registers
# the production models in the precompiling process only (a worker registers them again on start), runs the warm-up
# with its log in a buffer, and drives the loop over empty buffers. It writes nothing outside mktempdir and prints
# nothing; it changes no state a worker reads.
# It runs the collateral cases too (D-143), so the Arrow record shapes are compiled into the package image and a
# fresh worker needs no environment switch. An error here is not caught by PrecompileTools: it propagates out of
# the module's precompilation, so the package fails to precompile and no half-built image is written.
@setup_workload begin
    @compile_workload begin
        register_production_models!()
        warm_up(log = IOBuffer(), collateral = true)
        main(input = IOBuffer(), output = IOBuffer(), result_dir = mktempdir(), build = "precompile", log = IOBuffer())
    end
end
