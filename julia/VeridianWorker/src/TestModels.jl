# Test models (increment 4 plan, section 3). The worker registers them only when
# bin/worker.jl sees VERIDIAN_TEST_MODELS=1, and the unit tests register them directly.
#
# Code identifier of a test model: `model_code/sha256_v1/<hex>`, where <hex> is the
# SHA-256 of the model's name as UTF-8 bytes (for example "test:echo").

"The code identifier of the test model called `name`."
test_model_code(name::AbstractString) = "model_code/sha256_v1/" * bytes2hex(SHA.sha256(Vector{UInt8}(codeunits(name))))

"""
The value of `test:echo`: the calc_id, then the sizes of the inputs by name (sorted),
then the result_ids of the prerequisites by name (sorted).
"""
function echo_value(job::Job, inputs::AbstractDict, prerequisites::AbstractDict)
    return Any[
        job.calc_id,
        [(name = n, size = Int64(length(inputs[n]))) for n in sort!(collect(keys(inputs)))],
        [(name = n, result_id = result_id(prerequisites[n])) for n in sort!(collect(keys(prerequisites)))],
    ]
end

echo_model(job, inputs, prerequisites) = echo_value(job, inputs, prerequisites)

reject_model(job, inputs, prerequisites) = throw(Rejection("test:reject refuses every job"))

throw_model(job, inputs, prerequisites) = error("test:throw failed on purpose")

crash_model(job, inputs, prerequisites) = exit(70)

function hang_model(job, inputs, prerequisites)
    while true
        sleep(1)
    end
    return
end

# Spins without yielding to the Julia scheduler: nothing inside the process can end
# it, only a signal from outside (PR_SET_PDEATHSIG in bin/worker.jl). The ccall keeps
# the compiler from removing the loop.
function spin_model(job, inputs, prerequisites)
    while true
        ccall(:getpid, Cint, ())
    end
    return
end

function print_model(job, inputs, prerequisites)
    println("printed by test:print")
    return echo_value(job, inputs, prerequisites)
end

# Writes a frame whose body is not JSON, straight onto the wire, while its job is
# running, then waits: the control plane must treat the stream as broken and kill the
# worker. The stderr line is the tail the control plane logs. The wire is `Main.wire`
# (bin/worker.jl keeps the original stdout there: stdout itself is redirected to stderr).
function garble_model(job, inputs, prerequisites)
    println(stderr, "garbling the wire on purpose")
    # Julia buffers stderr when it is a file: flush, so the line is in the log tail.
    flush(stderr)
    body = Vector{UInt8}(codeunits("not json"))
    write(Main.wire, hton(UInt32(length(body))))
    write(Main.wire, body)
    flush(Main.wire)
    while true
        sleep(1)
    end
    return
end

"Registers the test models under their code identifiers."
function register_test_models!()
    register_model!(test_model_code("test:echo"), echo_model)
    register_model!(test_model_code("test:reject"), reject_model)
    register_model!(test_model_code("test:throw"), throw_model)
    register_model!(test_model_code("test:crash"), crash_model)
    register_model!(test_model_code("test:hang"), hang_model)
    register_model!(test_model_code("test:spin"), spin_model)
    register_model!(test_model_code("test:print"), print_model)
    register_model!(test_model_code("test:garble"), garble_model)
    return nothing
end
