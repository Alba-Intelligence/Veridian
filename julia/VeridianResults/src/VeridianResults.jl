"""
VeridianResults: the Arrow codec for canonical result values.

`write_result(io, value)` writes a canonical value (VeridianCanonical) as an Arrow
file, and `read_result(bytes)` reads it back. The invariant is
`canonical_bytes(read_result(bytes)) == canonical_bytes(value)`: the Arrow bytes
themselves are never compared, and the hash stays over the canonical bytes.

Layout `veridian_arrow_v1`: each kind is an Arrow type tagged with the extension
name `veridian.<kind>`. The reader reads the raw Arrow vectors (convert=false) and
refuses nulls, unknown layouts, unknown extension names and hash mismatches.
"""
module VeridianResults

import Arrow
import Arrow: ArrowTypes
using Dates
using VeridianCanonical

export write_result, read_result

"Refuses a value or file with an ArgumentError: the codec never rounds or widens."
refuse(msg::AbstractString) = throw(ArgumentError(msg))

include("ordinal.jl")
include("wire.jl")
include("encode.jl")
include("decode.jl")

end # module
