# Framing of the worker wire (docs/design/worker-wire.md, section 1): a 4-byte
# big-endian length, then that many bytes of one UTF-8 JSON object.

"Maximum frame body in either direction: 1 MiB (section 1)."
const MAX_FRAME = 1_048_576

"""
A stream that breaks the framing or a message rule. After it the stream is
untrusted and the worker exits with status 3 (section 4).
"""
struct ProtocolError <: Exception
    reason::String
end

Base.showerror(io::IO, e::ProtocolError) = print(io, "ProtocolError: ", e.reason)

"""
    read_frame(io; max = MAX_FRAME) -> Vector{UInt8} | nothing

Reads one frame body. EOF at a frame boundary returns `nothing`. EOF inside a
frame, or a length over `max`, throws `ProtocolError`.
"""
function read_frame(io::IO; max::Integer = MAX_FRAME)
    header = Vector{UInt8}(undef, 4)
    got = readbytes!(io, header, 4)
    got == 0 && return nothing
    got < 4 && throw(ProtocolError("end of stream inside a frame header"))
    len = (Int(header[1]) << 24) | (Int(header[2]) << 16) | (Int(header[3]) << 8) | Int(header[4])
    len > max && throw(ProtocolError("frame of $len bytes exceeds the limit of $max"))
    body = Vector{UInt8}(undef, len)
    got = readbytes!(io, body, len)
    got < len && throw(ProtocolError("end of stream inside a frame body"))
    return body
end

"Writes one frame: the 4-byte big-endian length, then `body`. Flushes."
function write_frame(io::IO, body::AbstractVector{UInt8}; max::Integer = MAX_FRAME)
    n = length(body)
    n > max && throw(ProtocolError("frame of $n bytes exceeds the limit of $max"))
    write(io, hton(UInt32(n)))
    write(io, body)
    flush(io)
    return nothing
end
