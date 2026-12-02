# Test models (increment 4 plan, section 3). The worker registers them only when
# bin/worker.jl sees VERIDIAN_TEST_MODELS=1, and the unit tests register them directly.
#
# Code identifier of a test model: `model_code/sha256_v1/<hex>`, where <hex> is the
# SHA-256 of the model's name as UTF-8 bytes (for example "test:echo").

"The code identifier of the test model called `name`."
test_model_code(name::AbstractString) = "model_code/sha256_v1/" * bytes2hex(SHA.sha256(Vector{UInt8}(codeunits(name))))

"""
The value of `test:echo`: the calc_id, then the sizes of the inputs and of the
prerequisites by name (sorted by name).
"""
function echo_value(job::Job, inputs::AbstractDict, prerequisites::AbstractDict)
    return Any[
        job.calc_id,
        [(name = n, size = Int64(length(inputs[n]))) for n in sort!(collect(keys(inputs)))],
        [(name = n, size = Int64(length(prerequisites[n]))) for n in sort!(collect(keys(prerequisites)))],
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
end

function print_model(job, inputs, prerequisites)
    println("printed by test:print")
    return echo_value(job, inputs, prerequisites)
end

"Registers the test models under their code identifiers."
function register_test_models!()
    register_model!(test_model_code("test:echo"), echo_model)
    register_model!(test_model_code("test:reject"), reject_model)
    register_model!(test_model_code("test:throw"), throw_model)
    register_model!(test_model_code("test:crash"), crash_model)
    register_model!(test_model_code("test:hang"), hang_model)
    register_model!(test_model_code("test:print"), print_model)
    return nothing
end
