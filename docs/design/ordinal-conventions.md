# Ordinal conventions (D-121, amended)

Reviewer-facing summary. The decision and its reasons are in `decisions.md` D-121;
the principle behind it is D-124 (`spec-and-model-policy.md` section 0).

## The convention

- Ordinals are 0-based everywhere: the first is 0, the last of `n` is `n - 1`.
  Models (`idsOf(n)`, `firstId`, `lastOf(count)`), the wire (`worker-wire.md`
  section 1.1), Elixir and Julia all use it.
- "None" is a named negative constant (`NO_HOST`, `NO_WORK_ITEM`, `NO_RESULT`, ... all
  -1), never 0. Zero always means the first entity.
- A work item id is an identity, not a position: 0 to 2^53-1, a zero or default work item
  is valid on the wire and is guarded by presence checks and the shared golden
  vectors (`julia/VeridianWorker/test/fixtures/work_item_vectors.json`).
- The attempt sequence is 0-based (persisted attempt numbers, increment B2).
- Real entity ids are opaque strings or UUIDs (D-117); nothing indexes an array with
  an entity id.
- Vocabulary: "ordinal (0-based)". Bare "index" and "position" are not used where
  an ordinal is meant.

## Where the conversion to Julia lives

Julia indexes from 1. A 0-based ordinal becomes a Julia index in exactly one pair
of functions, `ordinal_to_index` and `index_to_ordinal`, in
`julia/VeridianResults/src/ordinal.jl`. Both refuse a value outside their range.
The Arrow decoder (`julia/VeridianResults/src/decode.jl`) uses them for the Arrow
DenseUnion type id and offset, and for the single-row value. No other code adds
or subtracts 1 on an ordinal. Julia code that indexes a Julia array by an ordinal
is a defect, unless it carries `# ordinal-ok: <reason>` (see below).

## What is enforced mechanically

| Where | Check | Runs in | Negative controls |
|---|---|---|---|
| Models (`models/*/*.qnt`, which also matches `models/generated/`) | `ordinal_lint` in `spec-check.nix` (entities block) | `devenv shell -- veridian-spec-check` | 12 self-test controls (11 rejected, 1 accepted) |
| Julia, src/ of VeridianResults, VeridianWorker, VeridianCanonical | `julia/ordinal_lint.jl`, included by each `test/ordinal_lint_test.jl` | the package test suites (`runtests.jl`) | 4 rejects, 4 accepts (`ordinal_lint_selftest`) |
| Julia helpers | `ordinal_test.jl` (round trips, refusals, decode at ordinal 0 and last) | VeridianResults test suite | - |
| Elixir adapters | bijection tests over the model universes (`control_plane/test/veridian/`) | the control plane test suite | - |

The Julia lint rules (regexes in `julia/ordinal_lint.jl`):

- R0: `\[\s*0\s*\]`: a literal index 0. Never allowed, a tag does not excuse it.
- R1: `(?i)\b\w*(?:ordinal|work_item|seq|index|position|attempt|rank|id)\w*\s*\[\s*(?:1|end)\s*\]`:
  a literal first or last index on an ordinal-like name, unless the line carries
  `# ordinal-ok: <reason>`.
- `firstindex`, `lastindex`, `eachindex`, `first(...)`, `last(...)` are the preferred
  forms and are not flagged.

## What is by review only (known gaps)

Read these before relying on a clean lint:

- Elixir has no mechanical check. Use the grep recipes below in review.
- The Julia lint only sees names in its list. `wire[1]` or `jobs[1]` is not flagged;
  a first-element access on a non-ordinal name is a review item.
- The models' lint cannot see a literal non-first id such as `== Set(1)`, a first id
  held in an alias, or ids built by arithmetic (see `models/README.md`).
- Arrow list offsets (`v.offsets[i]` in `decode_untagged`) are passed to Julia's
  index without a conversion; whether Arrow.jl already returns a 1-based range was
  not verified in this increment (test suites not run).

## Elixir grep recipes (review, not gated)

Run from the repository root. Each hit is a review item: is it an ordinal or an id?

```sh
# first element of an id or ordinal list
grep -rnE 'Enum\.at\([^,]*(id|work_item|workItem|seq|attempt|ordinal|index|calc_node|host|req)[^,]*,\s*[01]\)' control_plane
# +1 or -1 on an ordinal-like name (a raw conversion is a defect)
grep -rnE '\b(id|work_item|workItem|seq|attempt|ordinal|index|calc_node|host|req)\w*\s*[-+]\s*1\b' control_plane
# first-id tests written as == 0 or == 1
grep -rnE '\b(id|work_item|workItem|seq|attempt|ordinal|index|calc_node|host|req)\w*\s*(==|!=)\s*[01]\b' control_plane
# tuple or list element access by position on ids
grep -rnE '(List\.first|elem)\(.*\b(id|work_item|workItem|calc_node|host)' control_plane
```

An accepted hit is tagged in the source with a comment that gives the reason
(counts, durations and rolls are not ids). Do not weaken a rule to avoid a tag.
