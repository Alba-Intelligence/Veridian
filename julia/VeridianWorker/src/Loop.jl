# The worker loop (docs/design/worker-wire.md, sections 5, 6 and 8).

"Exit status of a protocol error: the stream is untrusted (section 4)."
const EXIT_PROTOCOL = 3

"Exit status of a crash: the control plane charges the work items the worker held (section 6)."
const EXIT_CRASH = 70

# Out-of-memory and interrupts are crashes wherever they occur.
is_fatal(e) = e isa OutOfMemoryError || e isa InterruptException

# A result or prerequisite file that does not read back as its result_id is a crash
# too (the file is not what the control plane recorded).
struct StorageError <: Exception
    reason::String
end

Base.showerror(io::IO, e::StorageError) = print(io, e.reason)

# I/O failures and storage errors are crashes while loading inputs or writing results;
# a model's own I/O failure is its rejection.
is_io(e) = e isa Base.SystemError || e isa Base.IOError || e isa StorageError

"""
    main(; input, output, result_dir, build, julia, threads, log) -> Int

Sends `ready`, then runs the bundles read from `input` until a `stop` frame or
the end of the stream. Returns the process exit status: 0 for a clean end, 3 for
a protocol error, 70 for a crash. Frames go to `output`; logs go to `log`.
"""
function main(;
        input::IO = stdin, output::IO = stdout, result_dir::AbstractString, build::AbstractString,
        julia::AbstractString = string(VERSION), threads::Integer = Threads.nthreads(),
        log::IO = stderr
    )::Int
    return try
        write_frame(output, encode_ready(build = build, julia = julia, threads = threads, models = registered_models()))
        while true
            frame = read_frame(input)
            frame === nothing && return 0
            command = decode_command(frame)
            command isa Stop && return 0
            for job in command.jobs
                run_job(job, output, result_dir, log)
            end
        end
    catch e
        if e isa ProtocolError
            println(log, "protocol error: ", e.reason)
            return EXIT_PROTOCOL
        elseif is_fatal(e) || is_io(e)
            println(log, "crash: ", sprint(showerror, e))
            return EXIT_CRASH
        end
        rethrow()
    end
end

"""
Runs one job: `started`, load the inputs, run the model, write the result file,
then `succeeded`; or `rejected` when the model refuses (section 5 and 6).
"""
function run_job(job::Job, output::IO, result_dir::AbstractString, log::IO)
    write_frame(output, encode_started(job.work_item))

    inputs, prerequisites = try
        load_inputs(job)
    catch e
        (is_fatal(e) || is_io(e)) && rethrow()
        return reject_job(output, job, e, log)
    end

    f = model_for(job.model)
    value, compute_us = try
        f === nothing && throw(Rejection("no model registered for code identifier $(job.model)"))
        t0 = time_ns()
        v = f(job, inputs, prerequisites)
        (v, Int(div(time_ns() - t0, 1000)))
    catch e
        is_fatal(e) && rethrow()
        return reject_job(output, job, e, log)
    end
    # Julia buffers stderr when it is a file (the worker's log): flush before the
    # result frame, so the control plane's log tail holds this job's output.
    flush(log)

    id = try
        result_id(value)
    catch e
        is_fatal(e) && rethrow()
        return reject_job(output, job, e, log)
    end

    # A value the Arrow codec refuses is the model's rejection; a file that does not
    # read back is a crash (write_result raises StorageError for it).
    path = try
        write_result(result_dir, id, value)
    catch e
        (is_fatal(e) || is_io(e)) && rethrow()
        return reject_job(output, job, e, log)
    end
    write_frame(output, encode_succeeded(job.work_item, file_uri(path), id, compute_us))
    println(log, "job ", job.work_item, " succeeded ", id)
    return nothing
end

"""
Reads the input files of a job as bytes, and its prerequisite files decoded to typed
values, both keyed by name.
"""
function load_inputs(job::Job)
    inputs = Dict{String, Vector{UInt8}}()
    for i in job.inputs
        inputs[i.name] = read(file_path(i.ref))
    end
    prerequisites = Dict{String, Any}()
    for p in job.prerequisites
        prerequisites[p.name] = read_prerequisite(p)
    end
    return inputs, prerequisites
end

"""
Reads a prerequisite's result file and decodes it, then checks that the value has the
result_id the job names. A missing, unreadable or mismatching file is a StorageError
or an I/O error: a crash, never a rejection.
"""
function read_prerequisite(p::Prerequisite)
    bytes = read(file_path(p.ref))
    value = try
        VeridianResults.read_result(bytes)
    catch e
        e isa ArgumentError || rethrow()
        throw(StorageError("prerequisite $(p.name) is not a readable result: $(sprint(showerror, e))"))
    end
    result_id(value) == p.result_id ||
        throw(StorageError("prerequisite $(p.name) does not decode to $(p.result_id)"))
    return value
end

"""
Writes the Arrow result file of `value` to `result_dir/<scheme>/<hex>.arrow` through a
temporary file in the same directory, fsynced. Before the rename the temporary file is
read back and must decode to `id` (a StorageError otherwise). An existing final file is
kept only if it decodes to `id`; otherwise the rename replaces it. The final name is
complete or absent. A value the codec refuses raises ArgumentError (the model's
rejection); a failed write, fsync or rename is an I/O error (a crash, exit 70). No
temporary file is left behind on an error (a killed process can leave one).
"""
function write_result(result_dir::AbstractString, id::AbstractString, value)::String
    hex = last(id, 64)
    dir = joinpath(result_dir, SCHEME)
    mkpath(dir)
    final = joinpath(dir, "$(hex).arrow")
    tmp = joinpath(dir, ".$(hex).$(getpid()).$(time_ns()).tmp")
    try
        open(tmp, "w") do io
            VeridianResults.write_result(io, value)
            flush(io)
            rc = ccall(:fsync, Cint, (Cint,), Base.fd(io))
            rc == 0 || Base.systemerror("fsync of the result file", true)
        end
        check_result_file(tmp, id)
        if decodes_to(final, id)
            rm(tmp; force = true)
        else
            Base.Filesystem.rename(tmp, final)
        end
    catch
        rm(tmp; force = true)
        rethrow()
    end
    return final
end

"Throws a StorageError unless the file at `path` reads back as the result `id`."
function check_result_file(path::AbstractString, id::AbstractString)
    decoded = try
        VeridianResults.read_result(read(path))
    catch e
        e isa ArgumentError || rethrow()
        throw(StorageError("the result file does not read back: $(sprint(showerror, e))"))
    end
    result_id(decoded) == id || throw(StorageError("the result file reads back as another result"))
    return nothing
end

"Whether the file at `path` exists and reads back as the result `id`."
function decodes_to(path::AbstractString, id::AbstractString)::Bool
    isfile(path) || return false
    try
        return result_id(VeridianResults.read_result(read(path))) == id
    catch e
        (e isa ArgumentError || e isa Base.SystemError || e isa Base.IOError) || rethrow()
        return false
    end
end

"Sends `rejected` for the job and logs the reason."
function reject_job(output::IO, job::Job, e, log::IO)
    reason = e isa Rejection ? e.reason : sprint(showerror, e)
    println(log, "job ", job.work_item, " rejected: ", reason)
    flush(log)
    write_frame(output, encode_rejected(job.work_item, reason, "ERROR: " * sprint(showerror, e) * "\n"))
    return nothing
end

"""
    run_from_environment(output; input, log) -> Int

The process entry point: reads VERIDIAN_BUILD (required) and VERIDIAN_RESULT_DIR
(required, absolute) from the environment, then runs `main`. A missing or invalid
setting is reported on `log` and gives status 3.
"""
function run_from_environment(output::IO; input::IO = stdin, log::IO = stderr)::Int
    build = get(ENV, "VERIDIAN_BUILD", "")
    if !(1 <= ncodeunits(build) <= MAX_BUILD)
        println(log, "VERIDIAN_BUILD must be set to the build identifier (1 to 128 bytes)")
        return EXIT_PROTOCOL
    end
    result_dir = get(ENV, "VERIDIAN_RESULT_DIR", "")
    if !isabspath(result_dir)
        println(log, "VERIDIAN_RESULT_DIR must be set to an absolute path")
        return EXIT_PROTOCOL
    end
    return main(input = input, output = output, result_dir = result_dir, build = build, log = log)
end
