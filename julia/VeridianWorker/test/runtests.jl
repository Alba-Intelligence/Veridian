using Aqua
using JET
using JSON
using Test
using VeridianCanonical: result_id
using VeridianResults: VeridianResults, read_result
using VeridianWorker

const W = VeridianWorker
const BUILD = "veridian-worker-test+b1"
const CALC = "calc/sha256_v1/" * repeat("4f", 32)
const CONTENT = "content/sha256_v1/" * repeat("aa", 32)
const RESULT = "result/sha256_v1/" * repeat("0c", 32)
const AS_OF = "2026-11-20T00:00:00.000000Z"
const ECHO = W.test_model_code("test:echo")
const REJECT = W.test_model_code("test:reject")
const THROWS = W.test_model_code("test:throw")
const PRINT = W.test_model_code("test:print")
const CRASH = W.test_model_code("test:crash")
const UNKNOWN = W.test_model_code("test:unknown")
const PROJECT = @__DIR__
const WORKER_SCRIPT = joinpath(dirname(@__DIR__), "bin", "worker.jl")
# The flags the Port must pass too (bin/worker.jl moduledoc).
const WORKER_FLAGS = `--startup-file=no --history-file=no --color=no`

W.register_test_models!()

# Helpers -------------------------------------------------------------------------

frame_of(obj) = Vector{UInt8}(codeunits(JSON.json(obj)))

"The framed byte stream of the given frame bodies."
function stream(bodies...)
    io = IOBuffer()
    for body in bodies
        W.write_frame(io, body)
    end
    return take!(io)
end

"The parsed frames of a framed byte stream."
function frames_of(bytes::AbstractVector{UInt8})
    io = IOBuffer(bytes)
    out = Any[]
    while (body = W.read_frame(io)) !== nothing
        push!(out, JSON.parse(String(body)))
    end
    return out
end

types(frames) = [f["type"] for f in frames]

function job_json(;
        work_item, model, inputs = Any[], prerequisites = Any[], calc = CALC,
        purpose = "computation", as_of = AS_OF
    )
    return Dict{String, Any}(
        "work_item" => work_item,
        "purpose" => purpose,
        "calc_id" => calc,
        "model" => model,
        "as_of" => as_of,
        "inputs" => inputs,
        "prerequisites" => prerequisites,
    )
end

bundle_json(jobs...) = Dict{String, Any}("v" => 1, "type" => "bundle", "jobs" => Any[jobs...])

input_json(name, path) = Dict{String, Any}("name" => name, "content_id" => CONTENT, "ref" => W.file_uri(path))

"A bundle with one echo job whose job object is changed by `f`."
function bundle_with(f)
    job = job_json(work_item = 1, model = ECHO)
    f(job)
    return frame_of(bundle_json(job))
end

function run_main(input::Vector{UInt8}, result_dir::AbstractString)
    output = IOBuffer()
    log = IOBuffer()
    code = W.main(input = IOBuffer(input), output = output, result_dir = result_dir, build = BUILD, log = log)
    return (code = code, frames = frames_of(take!(output)), log = String(take!(log)))
end

function fixture_dir()
    dir = mktempdir()
    write(joinpath(dir, "curve.bin"), "curve-bytes")
    write(joinpath(dir, "spot.bin"), "spot")
    return dir
end

"Runs bin/worker.jl as a subprocess; `bodies` are sent as frames, then stdin is closed."
function run_worker(bodies::AbstractVector; env_extra = Dict{String, String}())
    dir = mktempdir()
    errpath = joinpath(dir, "stderr.log")
    env = copy(ENV)
    env["VERIDIAN_BUILD"] = BUILD
    env["VERIDIAN_RESULT_DIR"] = joinpath(dir, "results")
    env["VERIDIAN_TEST_MODELS"] = "1"
    env["VERIDIAN_WARM_UP"] = "0"   # warm_up_test.jl asks for the warm-up where it checks it
    merge!(env, env_extra)
    cmd = setenv(`$(Base.julia_cmd()) $WORKER_FLAGS --project=$PROJECT $WORKER_SCRIPT`, env)
    proc = open(pipeline(cmd; stderr = errpath), "r+")
    for body in bodies
        W.write_frame(proc, body)
    end
    close(proc.in)
    out = Vector{UInt8}[]
    while (body = W.read_frame(proc)) !== nothing
        push!(out, body)
    end
    wait(proc)
    return (frames = [JSON.parse(String(b)) for b in out], code = proc.exitcode, stderr = read(errpath, String))
end

# Framing -------------------------------------------------------------------------

@testset "frames" begin
    buf = IOBuffer()
    W.write_frame(buf, Vector{UInt8}("{}"))
    @test take!(buf) == UInt8[0, 0, 0, 2, 0x7b, 0x7d]

    buf = IOBuffer()
    W.write_frame(buf, Vector{UInt8}("héllo"))
    W.write_frame(buf, UInt8[])
    seek(buf, 0)
    @test W.read_frame(buf) == Vector{UInt8}("héllo")
    @test W.read_frame(buf) == UInt8[]
    @test W.read_frame(buf) === nothing  # EOF at a frame boundary

    @test W.read_frame(IOBuffer(UInt8[])) === nothing
    @test_throws W.ProtocolError W.read_frame(IOBuffer(UInt8[0, 0, 1]))          # EOF in header
    @test_throws W.ProtocolError W.read_frame(IOBuffer(UInt8[0, 0, 0, 5, 0x61])) # EOF in body
    @test_throws W.ProtocolError W.read_frame(IOBuffer(UInt8[0, 0x10, 0, 1]))    # 1 MiB + 1
    @test_throws W.ProtocolError W.read_frame(IOBuffer(UInt8[0, 0, 0, 5, 1, 2, 3, 4, 5]); max = 4)
    @test_throws W.ProtocolError W.write_frame(IOBuffer(), zeros(UInt8, 1_048_577))
end

@testset "a zero-length frame is a protocol error" begin
    @test_throws W.ProtocolError W.decode_command(UInt8[])
    dir = fixture_dir()
    r = run_main(stream(UInt8[]), joinpath(dir, "results"))
    @test r.code == 3
    @test types(r.frames) == ["ready"]
end

# Worker messages -----------------------------------------------------------------

@testset "worker messages match the wire" begin
    @test JSON.parse(String(W.encode_started(123))) == Dict("v" => 1, "type" => "started", "work_item" => 123)

    ready = JSON.parse(String(W.encode_ready(build = BUILD, julia = "1.11.2", threads = 4, models = [ECHO])))
    @test ready == Dict(
        "v" => 1, "type" => "ready", "build" => BUILD, "julia" => "1.11.2",
        "threads" => 4, "models" => [ECHO], "reduction_order" => "sequential-v1"
    )
    ready2 = JSON.parse(
        String(
            W.encode_ready(
                build = BUILD, julia = "1.11.2", threads = 4,
                models = String[], reduction_order = "r2"
            )
        )
    )
    @test ready2["reduction_order"] == "r2"

    succ = JSON.parse(String(W.encode_succeeded(123, "file:///tmp/r", RESULT, 1840)))
    @test succ == Dict(
        "v" => 1, "type" => "succeeded", "work_item" => 123, "result_ref" => "file:///tmp/r",
        "result_hash" => RESULT, "compute_us" => 1840
    )

    rej = JSON.parse(String(W.encode_rejected(124, repeat("é", 2000), repeat("a", 9000))))
    @test rej["type"] == "rejected"
    @test rej["reason"] == repeat("é", 512)           # 1024 bytes, whole characters
    @test ncodeunits(rej["log_excerpt"]) == 8192

    @test_throws ArgumentError W.encode_started(-1)
    @test_throws ArgumentError W.encode_started(2^53)
    @test_throws ArgumentError W.encode_succeeded(1, "file:///x", CONTENT, 0)
    @test_throws ArgumentError W.encode_succeeded(1, "file:///x", RESULT, -1)
    @test_throws ArgumentError W.encode_ready(build = "", julia = "1", threads = 1, models = String[])
end

# Control-plane messages ----------------------------------------------------------

@testset "bundles and stops decode" begin
    b = W.decode_command(
        frame_of(
            bundle_json(
                job_json(
                    work_item = 1, model = ECHO,
                    inputs = Any[input_json("curve", "/tmp/c")]
                )
            )
        )
    )
    @test b isa W.Bundle
    @test length(b.jobs) == 1
    @test b.jobs[1].work_item == 1 && b.jobs[1].purpose === :computation
    @test b.jobs[1].inputs[1].name == "curve" && b.jobs[1].inputs[1].ref == "file:///tmp/c"

    r = W.decode_command(frame_of(bundle_json(job_json(work_item = 2, model = ECHO, purpose = "recomputation"))))
    @test r.jobs[1].purpose === :recomputation

    s = W.decode_command(frame_of(Dict("v" => 1, "type" => "stop", "reason" => "recycled")))
    @test s isa W.Stop && s.reason == "recycled"
end

@testset "work item ids are 0-based identities: 0 is the first, 2^53-1 the last" begin
    b = W.decode_command(frame_of(bundle_json(job_json(work_item = 0, model = ECHO))))
    @test b.jobs[1].work_item == 0
    @test JSON.parse(String(W.encode_started(0))) == Dict("v" => 1, "type" => "started", "work_item" => 0)
    @test_throws ArgumentError W.encode_started(-1)
    @test_throws ArgumentError W.encode_started(2^53)
end

# The shared golden vectors (test/fixtures/work_item_vectors.json), also read by the Elixir wire test.
@testset "shared work item golden vectors" begin
    vectors = JSON.parsefile(joinpath(@__DIR__, "fixtures", "work_item_vectors.json"))
    for v in vectors["valid"]
        b = W.decode_command(frame_of(bundle_json(job_json(work_item = v, model = ECHO))))
        @test b.jobs[1].work_item == v
        @test JSON.parse(String(W.encode_started(v)))["work_item"] == v
    end
    for v in vectors["invalid"]
        @test_throws W.ProtocolError W.decode_command(frame_of(bundle_json(job_json(work_item = v, model = ECHO))))
        v isa Integer && @test_throws ArgumentError W.encode_started(v)
    end
end

@testset "invalid control-plane frames are protocol errors" begin
    bad = Any[
        Vector{UInt8}("not json"),
        Vector{UInt8}("[1]"),
        UInt8[0x7b, 0xff, 0x7d],
        Vector{UInt8}("{\"v\":1.0,\"type\":\"stop\",\"reason\":\"x\"}"),
        frame_of(Dict("type" => "stop", "reason" => "x")),
        frame_of(Dict("v" => 2, "type" => "stop", "reason" => "x")),
        frame_of(Dict("v" => 1, "type" => "ready")),
        frame_of(Dict("v" => 1, "type" => "started", "work_item" => 1)),
        frame_of(Dict("v" => 1, "type" => "stop", "reason" => "x", "extra" => 1)),
        frame_of(Dict("v" => 1, "type" => "stop", "reason" => "")),
        frame_of(Dict("v" => 1, "type" => "stop", "reason" => repeat("r", 129))),
        frame_of(Dict("v" => 1, "type" => "bundle", "jobs" => Any[])),
        frame_of(Dict("v" => 1, "type" => "bundle", "jobs" => Any[job_json(work_item = i, model = ECHO) for i in 1:1001])),
        bundle_with(j -> (j["work_item"] = -1)),
        bundle_with(j -> (j["work_item"] = 2^53)),
        bundle_with(j -> (j["work_item"] = 1.5)),
        bundle_with(j -> (j["purpose"] = "other")),
        bundle_with(j -> (j["calc_id"] = "calc/sha256_v1/" * repeat("a", 63))),
        bundle_with(j -> (j["calc_id"] = "calc/sha256_v1/" * repeat("A", 64))),
        bundle_with(j -> (j["model"] = CONTENT)),
        bundle_with(j -> (j["as_of"] = "2026-11-20T00:00:00.00000Z")),
        bundle_with(j -> (j["as_of"] = "2026-13-20T00:00:00.000000Z")),
        bundle_with(j -> (j["extra"] = 1)),
        bundle_with(j -> (j["inputs"] = Any[Dict("name" => "a", "content_id" => CONTENT, "ref" => "http://x/a")])),
        bundle_with(j -> (j["prerequisites"] = Any[Dict("name" => "a", "result_id" => CONTENT, "ref" => "file:///a")])),
        bundle_with(j -> (j["inputs"] = Any[Dict("name" => "", "content_id" => CONTENT, "ref" => "file:///a")])),
        bundle_with(j -> (j["inputs"] = Any[Dict("name" => "a", "content_id" => CONTENT, "ref" => "file:///a", "extra" => 1)])),
        zeros(UInt8, 1_048_577),
    ]
    for body in bad
        @test_throws W.ProtocolError W.decode_command(body)
    end
end

# Refs and registry --------------------------------------------------------------

@testset "file references" begin
    @test W.file_uri("/a b/c%d") == "file:///a%20b/c%25d"
    @test W.file_path("file:///a%20b/c%25d") == "/a b/c%d"
    @test_throws ArgumentError W.file_path("file://host/x")
    @test_throws ArgumentError W.file_path("http:///x")
end

@testset "refs on decode must be file:///<absolute path>" begin
    for ref in ["file://host/x", "http://x", "file:relative", "file:///", "/var/x", ""]
        inputs = Any[Dict("name" => "a", "content_id" => CONTENT, "ref" => ref)]
        prereqs = Any[Dict("name" => "p", "result_id" => RESULT, "ref" => ref)]
        @test_throws W.ProtocolError W.decode_command(frame_of(bundle_json(job_json(work_item = 1, model = ECHO, inputs = inputs))))
        @test_throws W.ProtocolError W.decode_command(frame_of(bundle_json(job_json(work_item = 1, model = ECHO, prerequisites = prereqs))))
    end
    ok = Any[Dict("name" => "a", "content_id" => CONTENT, "ref" => "file:///var/x")]
    b = W.decode_command(frame_of(bundle_json(job_json(work_item = 1, model = ECHO, inputs = ok))))
    @test b.jobs[1].inputs[1].ref == "file:///var/x"
end

@testset "duplicate names within a job are protocol errors" begin
    two_inputs = Any[input_json("a", "/tmp/a"), input_json("a", "/tmp/b")]
    @test_throws W.ProtocolError W.decode_command(frame_of(bundle_json(job_json(work_item = 1, model = ECHO, inputs = two_inputs))))
    two_prereqs = Any[
        Dict("name" => "p", "result_id" => RESULT, "ref" => "file:///tmp/p"),
        Dict("name" => "p", "result_id" => RESULT, "ref" => "file:///tmp/q"),
    ]
    @test_throws W.ProtocolError W.decode_command(frame_of(bundle_json(job_json(work_item = 1, model = ECHO, prerequisites = two_prereqs))))
    # The same name in two different jobs is fine.
    ok = bundle_json(
        job_json(work_item = 1, model = ECHO, inputs = Any[input_json("a", "/tmp/a")]),
        job_json(work_item = 2, model = ECHO, inputs = Any[input_json("a", "/tmp/a")])
    )
    @test W.decode_command(frame_of(ok)) isa W.Bundle
end

@testset "model registry" begin
    @test_throws ArgumentError W.register_model!("model_code/sha256_v1/XYZ", (job, inputs, prerequisites) -> nothing)
    @test ECHO in W.registered_models()
    @test issorted(W.registered_models())
end

# The loop, through IOBuffers ------------------------------------------------------

@testset "a bundle runs in order, with result files" begin
    dir = fixture_dir()
    results = joinpath(dir, "results")
    inputs = Any[input_json("curve", joinpath(dir, "curve.bin")), input_json("spot", joinpath(dir, "spot.bin"))]
    bundle = bundle_json(
        job_json(work_item = 7, model = ECHO, inputs = inputs),
        job_json(work_item = 8, model = REJECT),
        job_json(work_item = 9, model = ECHO, inputs = inputs[1:1]),
    )
    r = run_main(stream(frame_of(bundle)), results)
    @test r.code == 0
    @test types(r.frames) == ["ready", "started", "succeeded", "started", "rejected", "started", "succeeded"]
    @test r.frames[1]["build"] == BUILD && ECHO in r.frames[1]["models"]
    @test r.frames[2]["work_item"] == 7

    expected = Any[CALC, [(name = "curve", size = Int64(11)), (name = "spot", size = Int64(4))], Any[]]
    expected_id = result_id(expected)
    s = r.frames[3]
    @test s["work_item"] == 7 && s["result_hash"] == expected_id && s["compute_us"] >= 0
    file = joinpath(results, "sha256_v1", last(expected_id, 64) * ".arrow")
    @test s["result_ref"] == W.file_uri(file)
    @test result_id(read_result(read(file))) == expected_id

    rej = r.frames[5]
    @test rej["work_item"] == 8
    @test rej["reason"] == "test:reject refuses every job"
    @test startswith(rej["log_excerpt"], "ERROR: ")

    # Rewriting the same result is idempotent.
    again = run_main(stream(frame_of(bundle)), results)
    @test again.code == 0 && result_id(read_result(read(file))) == expected_id
end

@testset "an existing result file is kept, and no temporary file is left" begin
    dir = mktempdir()
    value = "kept"
    id = result_id(value)
    hex = last(id, 64)
    final = W.write_result(dir, id, value)
    before = stat(final)
    again = W.write_result(dir, id, value)
    after = stat(again)
    @test again == final
    @test final == joinpath(dir, "sha256_v1", hex * ".arrow")
    @test result_id(read_result(read(final))) == id
    @test after.inode == before.inode     # not replaced by a rename over it
    @test readdir(dirname(final)) == [hex * ".arrow"]
end

@testset "a wrong file at the final name is replaced by the right one" begin
    value = "right"
    id = result_id(value)
    hex = last(id, 64)
    for planted in (
            Vector{UInt8}("not arrow"), let io = IOBuffer()
                VeridianResults.write_result(io, "wrong"); take!(io)
            end,
        )
        dir = mktempdir()
        final = joinpath(dir, "sha256_v1", hex * ".arrow")
        mkpath(dirname(final))
        write(final, planted)
        W.write_result(dir, id, value)
        @test result_id(read_result(read(final))) == id
        @test readdir(dirname(final)) == [hex * ".arrow"]
    end
end

@testset "rejections are deterministic and carry the reason" begin
    dir = fixture_dir()
    results = joinpath(dir, "results")
    floatm = W.test_model_code("test:float")
    W.register_model!(floatm, (job, inputs, prerequisites) -> 1.5)
    bundle = bundle_json(
        job_json(work_item = 1, model = UNKNOWN),
        job_json(work_item = 2, model = THROWS),
        job_json(work_item = 3, model = floatm),
    )
    r = run_main(stream(frame_of(bundle)), results)
    @test r.code == 0
    rej = filter(f -> f["type"] == "rejected", r.frames)
    @test [f["work_item"] for f in rej] == [1, 2, 3]
    @test occursin("no model registered", rej[1]["reason"])
    @test occursin("test:throw failed on purpose", rej[2]["reason"])
    @test occursin("cannot encode", rej[3]["reason"])
end

@testset "stop, end of stream and protocol errors" begin
    dir = fixture_dir()
    results = joinpath(dir, "results")
    job = job_json(work_item = 1, model = ECHO)

    r = run_main(
        stream(
            frame_of(bundle_json(job)), frame_of(Dict("v" => 1, "type" => "stop", "reason" => "recycled")),
            frame_of(bundle_json(job_json(work_item = 2, model = ECHO)))
        ), results
    )
    @test r.code == 0
    @test types(r.frames) == ["ready", "started", "succeeded"]

    r = run_main(UInt8[], results)
    @test r.code == 0 && types(r.frames) == ["ready"]

    r = run_main(stream(Vector{UInt8}("not json")), results)
    @test r.code == 3 && types(r.frames) == ["ready"]

    r = run_main(UInt8[0, 0, 0, 9, 0x7b], results)
    @test r.code == 3

    r = run_main(stream(frame_of(Dict("v" => 1, "type" => "started", "work_item" => 1))), results)
    @test r.code == 3
end

@testset "stop is read only after the bundle before it completes" begin
    dir = fixture_dir()
    results = joinpath(dir, "results")
    first = bundle_json(job_json(work_item = 1, model = ECHO), job_json(work_item = 2, model = REJECT))
    later = bundle_json(job_json(work_item = 3, model = ECHO))
    stop = Dict("v" => 1, "type" => "stop", "reason" => "recycled")
    r = run_main(stream(frame_of(first), frame_of(stop), frame_of(later)), results)
    @test r.code == 0
    @test types(r.frames) == ["ready", "started", "succeeded", "started", "rejected"]
    @test [f["work_item"] for f in r.frames[2:end]] == [1, 1, 2, 2]
end

@testset "a missing input file is an I/O crash (exit 70)" begin
    dir = fixture_dir()
    missing_input = input_json("gone", joinpath(dir, "missing.bin"))
    body = frame_of(bundle_json(job_json(work_item = 5, model = ECHO, inputs = Any[missing_input])))
    r = run_main(stream(body), joinpath(dir, "results"))
    @test r.code == 70
    @test types(r.frames) == ["ready", "started"]
end

@testset "prerequisites are decoded and checked against their result_id" begin
    dir = fixture_dir()
    results = joinpath(dir, "results")
    value = "prereq-value"
    pid = result_id(value)
    path = joinpath(dir, "prereq.arrow")
    prereq(ref_path) = Any[Dict("name" => "p", "result_id" => pid, "ref" => W.file_uri(ref_path))]
    job(p) = job_json(work_item = 1, model = ECHO, prerequisites = p)

    # A good prerequisite: test:echo reports its id, and the result file decodes to it.
    io = IOBuffer()
    VeridianResults.write_result(io, value)
    write(path, take!(io))
    r = run_main(stream(frame_of(bundle_json(job(prereq(path))))), results)
    @test r.code == 0
    @test types(r.frames) == ["ready", "started", "succeeded"]
    expected = Any[CALC, Any[], [(name = "p", result_id = pid)]]
    @test result_id(read_result(read(W.file_path(r.frames[3]["result_ref"])))) == result_id(expected)

    # Corrupt bytes at the prerequisite's file: a crash, never a rejection.
    write(path, "not arrow")
    r = run_main(stream(frame_of(bundle_json(job(prereq(path))))), results)
    @test r.code == 70
    @test types(r.frames) == ["ready", "started"]

    # A readable file holding another value: a crash.
    io = IOBuffer()
    VeridianResults.write_result(io, "other")
    write(path, take!(io))
    r = run_main(stream(frame_of(bundle_json(job(prereq(path))))), results)
    @test r.code == 70
    @test types(r.frames) == ["ready", "started"]

    # A missing prerequisite file: a crash.
    r = run_main(stream(frame_of(bundle_json(job(prereq(joinpath(dir, "absent.arrow")))))), results)
    @test r.code == 70
    @test types(r.frames) == ["ready", "started"]
end

# Subprocess tests ----------------------------------------------------------------

@testset "bin/worker.jl as a process" begin
    r = run_worker([frame_of(bundle_json(job_json(work_item = 4, model = PRINT)))])
    @test r.code == 0
    @test types(r.frames) == ["ready", "started", "succeeded"]   # print went to stderr, frames intact
    @test occursin("printed by test:print", r.stderr)
    @test isfile(W.file_path(r.frames[3]["result_ref"]))

    r = run_worker([frame_of(bundle_json(job_json(work_item = 9, model = CRASH)))])
    @test r.code == 70
    @test types(r.frames) == ["ready", "started"]

    r = run_worker([Vector{UInt8}("not json")])
    @test r.code == 3
    @test types(r.frames) == ["ready"]

    r = run_worker(Vector{UInt8}[])
    @test r.code == 0
    @test types(r.frames) == ["ready"]

    r = run_worker(Vector{UInt8}[]; env_extra = Dict("VERIDIAN_BUILD" => ""))
    @test r.code == 3
    @test occursin("VERIDIAN_BUILD", r.stderr)

    # A print at package load time goes to stderr; the stdout frames stay intact.
    r = run_worker(
        [frame_of(bundle_json(job_json(work_item = 6, model = ECHO)))];
        env_extra = Dict("VERIDIAN_TEST_PRINT_AT_LOAD" => "1")
    )
    @test r.code == 0
    @test types(r.frames) == ["ready", "started", "succeeded"]
    @test occursin("printed at load", r.stderr)
end

@testset "a hung job killed from outside never reports success" begin
    dir = mktempdir()
    env = copy(ENV)
    env["VERIDIAN_BUILD"] = BUILD
    env["VERIDIAN_RESULT_DIR"] = joinpath(dir, "results")
    env["VERIDIAN_TEST_MODELS"] = "1"
    env["VERIDIAN_WARM_UP"] = "0"   # warm_up_test.jl asks for the warm-up where it checks it
    cmd = setenv(`$(Base.julia_cmd()) $WORKER_FLAGS --project=$PROJECT $WORKER_SCRIPT`, env)
    proc = open(pipeline(cmd; stderr = joinpath(dir, "stderr.log")), "r+")
    W.write_frame(proc, frame_of(bundle_json(job_json(work_item = 11, model = W.test_model_code("test:hang")))))
    seen = Any[]
    while true
        body = W.read_frame(proc)
        body === nothing && error("the worker ended before it reported started")
        push!(seen, JSON.parse(String(body)))
        seen[end]["type"] == "started" && break
    end
    kill(proc, 9)
    rest = Any[]
    reader = @async begin
        while (body = W.read_frame(proc)) !== nothing
            push!(rest, JSON.parse(String(body)))
        end
    end
    @test timedwait(() -> istaskdone(reader), 60.0) === :ok
    wait(proc)
    @test proc.termsignal == 9
    all_frames = vcat(seen, rest)
    @test types(all_frames) == ["ready", "started"]
    @test !any(f -> f["type"] == "succeeded", all_frames)
end

# Package quality ----------------------------------------------------------------

@testset "Aqua" begin
    Aqua.test_all(VeridianWorker)
end

@testset "JET" begin
    JET.test_package(VeridianWorker; target_modules = (VeridianWorker,))
end

include("ordinal_lint_test.jl")

# The production models (irs:price_chunk, irs:charge).
include("production_models_test.jl")
include("warm_up_test.jl")
include("value_chunk_test.jl")
include("pv_chunk_test.jl")
include("collateral_models_test.jl")
