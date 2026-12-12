# The messages of worker-wire version 1 (docs/design/worker-wire.md, sections 2 and 3):
# the worker's messages are encoded here, the control plane's are decoded here.

const PROTOCOL_VERSION = 1
const MAX_WORK_ITEM = 2^53 - 1
const MAX_COMPUTE_US = 2^53 - 1
const MAX_JOBS = 1000
const MAX_LIST = 4096
const MAX_REF = 4096
const MAX_NAME = 128
const MAX_STOP_REASON = 128
const MAX_BUILD = 128
const MAX_JULIA = 32
const MAX_THREADS = 1024
const MAX_ORDER = 32
# The reduction order this worker runs jobs with (D-030, D-105). "sequential-v1":
# the jobs of a bundle run one after another and the worker splits no reduction
# across threads. A model may do so only with a fixed order of its own version
# (D-030); the worker does not check this.
const REDUCTION_ORDER = "sequential-v1"
const MAX_REASON = 1024
const MAX_LOG_EXCERPT = 8192

const AS_OF_PATTERN = r"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{6}Z\z"

"The prefix of every file reference: `file:///` then an absolute path."
const FILE_PREFIX = "file:///"

"A bundle job as the control plane sends it (section 2.2)."
struct Input
    name::String
    content_id::String
    ref::String
end

struct Prerequisite
    name::String
    result_id::String
    ref::String
end

struct Job
    work_item::Int
    purpose::Symbol
    calc_id::String
    model::String
    as_of::String
    inputs::Vector{Input}
    prerequisites::Vector{Prerequisite}
end

"A decoded `bundle` frame: jobs run in array order."
struct Bundle
    jobs::Vector{Job}
end

"A decoded `stop` frame."
struct Stop
    reason::String
end

# Identifier and text checks ----------------------------------------------------------

"""
Whether `s` is an identifier text `<kind>/sha256_v1/<64 lowercase hex>`, with
`kind` given without slashes (for example `"calc"` or `"model_code"`).
"""
function valid_id(s::AbstractString, kind::AbstractString)
    prefix = string(kind, "/sha256_v1/")
    ncodeunits(s) == ncodeunits(prefix) + 64 || return false
    startswith(s, prefix) || return false
    for c in SubString(s, ncodeunits(prefix) + 1)
        ((c in '0':'9') || (c in 'a':'f')) || return false
    end
    return true
end

"Whether `s` is an `as_of` text: exactly 27 bytes, a real UTC instant with microseconds."
function valid_as_of(s::AbstractString)
    (ncodeunits(s) == 27 && occursin(AS_OF_PATTERN, s)) || return false
    try
        Dates.DateTime(s[1:19], Dates.DateFormat("yyyy-mm-ddTHH:MM:SS"))
    catch e
        e isa ArgumentError || rethrow()
        return false
    end
    return true
end

"`s` cut to at most `max` bytes, on a character boundary."
function truncate_utf8(s::AbstractString, max::Integer)::String
    ncodeunits(s) <= max && return String(s)
    io = IOBuffer()
    used = 0
    for c in s
        n = ncodeunits(c)
        used + n > max && break
        write(io, c)
        used += n
    end
    return String(take!(io))
end

# File references (`file:///<absolute path>`, percent-encoded) -----------------------

const HEX_DIGITS = "0123456789ABCDEF"

"The `file:` URI of an absolute path. Bytes outside `A-Za-z0-9-._~/` are percent-encoded."
function file_uri(path::AbstractString)::String
    startswith(path, "/") || throw(ArgumentError("not an absolute path: $path"))
    io = IOBuffer()
    write(io, "file://")
    for b in codeunits(path)
        c = Char(b)
        if (b < 0x80 && (isletter(c) || isdigit(c))) || c in "-._~/"
            write(io, b)
        else
            write(io, '%', HEX_DIGITS[(b >> 4) + 1], HEX_DIGITS[(b & 0x0f) + 1])
        end
    end
    return String(take!(io))
end

"The local path of a `file:///<absolute path>` reference. Other forms are refused."
function file_path(uri::AbstractString)::String
    startswith(uri, "file:///") ||
        throw(ArgumentError("only file:///<absolute path> references are supported"))
    bytes = Vector{UInt8}(codeunits(uri))[8:end]
    out = UInt8[]
    i = 1
    while i <= length(bytes)
        b = bytes[i]
        if b == UInt8('%')
            i + 2 <= length(bytes) || throw(ArgumentError("bad percent escape in file reference"))
            push!(out, parse(UInt8, String(bytes[i+1:i+2]); base = 16))
            i += 3
        else
            push!(out, b)
            i += 1
        end
    end
    path = String(out)
    isvalid(path) || throw(ArgumentError("file reference is not UTF-8"))
    return path
end

# Encoding (worker to control plane) ---------------------------------------------------

is_int(x) = x isa Integer && !(x isa Bool)

# A work item id is an identity, 0-based: 0 is the first id, valid range 0 to 2^53-1.
function check_work_item(work_item)
    (is_int(work_item) && 0 <= work_item <= MAX_WORK_ITEM) || throw(ArgumentError("work item out of bounds: $work_item"))
    return Int(work_item)
end

function bounded_text(s::AbstractString, lo::Integer, hi::Integer, what::AbstractString)::String
    lo <= ncodeunits(s) <= hi || throw(ArgumentError("$what must be $lo to $hi bytes"))
    return String(s)
end

function encode_frame(fields::Pair...)
    text = JSON.json(Dict{String,Any}(fields...))
    body = Vector{UInt8}(codeunits(text))
    length(body) <= MAX_FRAME || throw(ArgumentError("message over 1 MiB"))
    return body
end

"The `ready` frame: the first frame a worker writes (section 2.4)."
function encode_ready(; build::AbstractString, julia::AbstractString, threads::Integer,
                      models::AbstractVector{<:AbstractString},
                      reduction_order::AbstractString = REDUCTION_ORDER)
    b = bounded_text(build, 1, MAX_BUILD, "build")
    j = bounded_text(julia, 1, MAX_JULIA, "julia")
    (is_int(threads) && 1 <= threads <= MAX_THREADS) || throw(ArgumentError("threads out of bounds"))
    length(models) <= MAX_LIST || throw(ArgumentError("too many models"))
    all(m -> valid_id(m, "model_code"), models) || throw(ArgumentError("models must be model code identifiers"))
    o = bounded_text(reduction_order, 1, MAX_ORDER, "reduction_order")
    return encode_frame(
        "v" => PROTOCOL_VERSION,
        "type" => "ready",
        "build" => b,
        "julia" => j,
        "threads" => Int(threads),
        "models" => String[String(m) for m in models],
        "reduction_order" => o,
    )
end

"The `started` frame, written before the inputs are loaded (section 2.5)."
function encode_started(work_item::Integer)
    return encode_frame("v" => PROTOCOL_VERSION, "type" => "started", "work_item" => check_work_item(work_item))
end

"The `succeeded` frame, written only after the result file is on disk (section 2.6)."
function encode_succeeded(work_item::Integer, result_ref::AbstractString, result_hash::AbstractString, compute_us::Integer)
    t = check_work_item(work_item)
    ref = bounded_text(result_ref, 1, MAX_REF, "result_ref")
    startswith(ref, FILE_PREFIX) || throw(ArgumentError("result_ref must be a file reference"))
    valid_id(result_hash, "result") || throw(ArgumentError("result_hash must be a result identifier"))
    (is_int(compute_us) && 0 <= compute_us <= MAX_COMPUTE_US) || throw(ArgumentError("compute_us out of bounds"))
    return encode_frame(
        "v" => PROTOCOL_VERSION,
        "type" => "succeeded",
        "work_item" => t,
        "result_ref" => ref,
        "result_hash" => String(result_hash),
        "compute_us" => Int(compute_us),
    )
end

"The `rejected` frame. Reason and log excerpt are cut to their bounds here (section 2.1)."
function encode_rejected(work_item::Integer, reason::AbstractString, log_excerpt::AbstractString)
    t = check_work_item(work_item)
    r = isvalid(String, reason) ? truncate_utf8(reason, MAX_REASON) : "invalid reason"
    l = isvalid(String, log_excerpt) ? truncate_utf8(log_excerpt, MAX_LOG_EXCERPT) : "invalid log"
    return encode_frame("v" => PROTOCOL_VERSION, "type" => "rejected", "work_item" => t, "reason" => r, "log_excerpt" => l)
end

# Decoding (control plane to worker) ---------------------------------------------------

"""
    decode_command(frame) -> Bundle | Stop

Decodes one frame body sent by the control plane. Every field and bound of
section 2 is checked; any violation, an unknown type included, throws
`ProtocolError`. `v` is checked first.
"""
function decode_command(frame::AbstractVector{UInt8})::Union{Bundle,Stop}
    length(frame) <= MAX_FRAME || throw(ProtocolError("frame over 1 MiB"))
    text = String(Vector{UInt8}(frame))::String
    isvalid(text) || throw(ProtocolError("frame is not UTF-8"))
    obj = try
        JSON.parse(text)::Any
    catch
        throw(ProtocolError("frame is not JSON"))
    end
    obj isa AbstractDict || throw(ProtocolError("frame is not a JSON object"))
    haskey(obj, "v") || throw(ProtocolError("frame has no version"))
    (obj["v"] isa Int64 && obj["v"] == PROTOCOL_VERSION) || throw(ProtocolError("unsupported protocol version"))
    kind = get(obj, "type", nothing)
    kind isa String || throw(ProtocolError("frame has no message type"))
    if kind == "bundle"
        check_keys(obj, ("v", "type", "jobs"))
        return decode_bundle(obj)
    elseif kind == "stop"
        check_keys(obj, ("v", "type", "reason"))
        return Stop(text_field(obj, "reason", 1, MAX_STOP_REASON))
    end
    throw(ProtocolError("unknown message type"))
end

function check_keys(obj::AbstractDict, allowed::Tuple)
    for k in keys(obj)
        k in allowed || throw(ProtocolError("unexpected field"))
    end
    return nothing
end

function get_field(obj::AbstractDict, key::AbstractString)
    haskey(obj, key) || throw(ProtocolError("missing field $key"))
    return obj[key]
end

function text_field(obj::AbstractDict, key::AbstractString, lo::Integer, hi::Integer)
    v = get_field(obj, key)
    (v isa String && lo <= ncodeunits(v) <= hi) || throw(ProtocolError("invalid field $key"))
    return v
end

function int_field(obj::AbstractDict, key::AbstractString, lo::Integer, hi::Integer)
    v = get_field(obj, key)
    (v isa Int64 && lo <= v <= hi) || throw(ProtocolError("invalid field $key"))
    return Int(v)
end

function id_field(obj::AbstractDict, key::AbstractString, kind::AbstractString)
    v = get_field(obj, key)
    (v isa String && valid_id(v, kind)) || throw(ProtocolError("invalid field $key"))
    return v
end

"A ref is `file:///<absolute path>`: the path after the three slashes is not empty."
function ref_field(obj::AbstractDict, key::AbstractString)
    v = text_field(obj, key, 1, MAX_REF)
    (startswith(v, FILE_PREFIX) && ncodeunits(v) > ncodeunits(FILE_PREFIX)) ||
        throw(ProtocolError("invalid field $key"))
    return v
end

"Whether some name occurs twice in `names`."
function has_duplicate_names(names)
    seen = Set{String}()
    for n in names
        n in seen && return true
        push!(seen, n)
    end
    return false
end

function list_field(obj::AbstractDict, key::AbstractString)
    v = get_field(obj, key)
    (v isa AbstractVector && length(v) <= MAX_LIST) || throw(ProtocolError("invalid field $key"))
    return v
end

function decode_bundle(obj::AbstractDict)
    jobs = get_field(obj, "jobs")
    (jobs isa AbstractVector && 1 <= length(jobs) <= MAX_JOBS) || throw(ProtocolError("invalid field jobs"))
    return Bundle(Job[decode_job(j) for j in jobs])
end

function decode_job(j)
    j isa AbstractDict || throw(ProtocolError("job is not an object"))
    check_keys(j, ("work_item", "purpose", "calc_id", "model", "as_of", "inputs", "prerequisites"))
    purpose = get_field(j, "purpose")
    purpose_sym = if purpose == "computation"
        :computation
    elseif purpose == "recomputation"
        :recomputation
    else
        throw(ProtocolError("invalid field purpose"))
    end
    as_of = text_field(j, "as_of", 27, 27)
    valid_as_of(as_of) || throw(ProtocolError("invalid field as_of"))
    inputs = Input[decode_input(x) for x in list_field(j, "inputs")]
    prerequisites = Prerequisite[decode_prerequisite(x) for x in list_field(j, "prerequisites")]
    has_duplicate_names(i.name for i in inputs) && throw(ProtocolError("duplicate input name"))
    has_duplicate_names(p.name for p in prerequisites) && throw(ProtocolError("duplicate prerequisite name"))
    return Job(
        int_field(j, "work_item", 0, MAX_WORK_ITEM),
        purpose_sym,
        id_field(j, "calc_id", "calc"),
        id_field(j, "model", "model_code"),
        as_of,
        inputs,
        prerequisites,
    )
end

function decode_input(x)
    x isa AbstractDict || throw(ProtocolError("input is not an object"))
    check_keys(x, ("name", "content_id", "ref"))
    return Input(text_field(x, "name", 1, MAX_NAME), id_field(x, "content_id", "content"), ref_field(x, "ref"))
end

function decode_prerequisite(x)
    x isa AbstractDict || throw(ProtocolError("prerequisite is not an object"))
    check_keys(x, ("name", "result_id", "ref"))
    return Prerequisite(text_field(x, "name", 1, MAX_NAME), id_field(x, "result_id", "result"), ref_field(x, "ref"))
end
