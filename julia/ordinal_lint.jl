# Ordinal lint for the Julia packages (D-121, ordinals are 0-based).
#
# Julia indexes from 1, so a 0-based ordinal becomes an index in exactly one place:
# VeridianResults.ordinal_to_index. This lint flags, in src/ of each package:
#   R0  a literal index 0, `[0]` (Julia has no index 0): never allowed, no tag;
#   R1  a literal first or last index, `[1]` or `[end]`, on an identifier whose name
#       contains ordinal, work_item, seq, index, position, attempt, rank or id
#       (case-insensitive), unless the line carries `# ordinal-ok: <reason>`.
# Comments are stripped before matching; the tag is read from the original line.
# `firstindex`, `lastindex`, `eachindex`, `first(...)`, `last(...)` are the preferred
# forms and are not flagged. Plain `[1]` on other names (`jobs[1]`, `wire[1]`) is not
# flagged: those are not ordinal names, and the review rule in docs/design/ordinal-conventions.md
# covers them.
#
# Regexes (PCRE, Julia):
#   R0: \[\s*0\s*\]
#   R1: (?i)\b\w*(?:ordinal|work_item|seq|index|position|attempt|rank|id)\w*\s*\[\s*(?:1|end)\s*\]
#   tag: #\s*ordinal-ok:\s*\S

const ORDINAL_LINT_ZERO = r"\[\s*0\s*\]"
const ORDINAL_LINT_NAMED = r"(?i)\b\w*(?:ordinal|work_item|seq|index|position|attempt|rank|id)\w*\s*\[\s*(?:1|end)\s*\]"
const ORDINAL_LINT_TAG = r"#\s*ordinal-ok:\s*\S"

"Violations among `lines` (labelled `path`): a vector of (path, line number, text)."
function ordinal_lint_lines(path::AbstractString, lines::AbstractVector{<:AbstractString})
    out = Tuple{String,Int,String}[]
    for (n, line) in enumerate(lines)
        code = replace(line, r"#.*$" => "")
        tagged = occursin(ORDINAL_LINT_TAG, line)
        bad = occursin(ORDINAL_LINT_ZERO, code) || (!tagged && occursin(ORDINAL_LINT_NAMED, code))
        bad && push!(out, (String(path), n, String(line)))
    end
    return out
end

"Violations in every .jl file under `dir`, recursively."
function ordinal_lint(dir::AbstractString)
    out = Tuple{String,Int,String}[]
    for (root, _, files) in walkdir(dir), f in sort(files)
        endswith(f, ".jl") || continue
        path = joinpath(root, f)
        append!(out, ordinal_lint_lines(path, readlines(path)))
    end
    return out
end

"The lint self-test (negative controls: each reject must be caught; each accept must pass)."
function ordinal_lint_selftest()
    rejects = [
        "x = work_item[1]",
        "last_seq = seqs[end]",
        "y = attempt_ids[1]",
        "z = column[0]",
    ]
    accepts = [
        "x = work_item[1]  # ordinal-ok: a one-element list of work items, first of one",
        "x = jobs[1].work_item",
        "i = firstindex(ids)",
        "# ids[1] inside a comment is not code",
    ]
    failures = String[]
    for r in rejects
        isempty(ordinal_lint_lines("selftest", [r])) && push!(failures, "not rejected: $r")
    end
    for a in accepts
        isempty(ordinal_lint_lines("selftest", [a])) || push!(failures, "not accepted: $a")
    end
    return failures
end
