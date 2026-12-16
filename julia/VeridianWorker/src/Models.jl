# The model registry: a model is a function `f(job, inputs, prerequisites)` that
# returns a VeridianCanonical value. Its code identifier is `model_code/sha256_v1/<hex>`.

"""
A deterministic refusal by a model: the job is rejected with `reason`
(docs/design/worker-wire.md, section 6).
"""
struct Rejection <: Exception
    reason::String
end

Rejection(reason::AbstractString) = Rejection(String(reason))

Base.showerror(io::IO, e::Rejection) = print(io, e.reason)

const REGISTRY = Dict{String, Any}()

"""
    register_model!(code_hash, f)

Registers `f(job, inputs, prerequisites)` under `code_hash`, a `model_code`
identifier. `inputs` maps each name to the bytes of its file (`Dict{String,Vector{UInt8}}`);
`prerequisites` maps each name to its decoded, verified value (`Dict{String,Any}`).
"""
function register_model!(code_hash::AbstractString, f)
    valid_id(code_hash, "model_code") || throw(ArgumentError("not a model code identifier"))
    REGISTRY[String(code_hash)] = f
    return nothing
end

"The code identifiers of the registered models, sorted."
registered_models() = sort!(collect(keys(REGISTRY)))

"The registered function for `code_hash`, or `nothing`."
model_for(code_hash::AbstractString) = get(REGISTRY, code_hash, nothing)
