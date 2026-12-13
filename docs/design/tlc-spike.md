# TLC spike on `calc_store_fence` (D-127 stage 2, open item 0)

Status: run 2026-12-13, by hand, on the owner's instruction. Result: TLC works through
`quint verify --backend=tlc` once one construct is worked around; the full instance is not
exhaustively checked inside 20 minutes; the negative control is caught in about one second.

Vocabulary:

| Term | Reviewer | Meaning |
|---|---|---|
| TLC | engineering | the explicit-state model checker of TLA+: it enumerates every reachable state of a small instance |
| exhaustive (on the instance) | engineering, model risk | every reachable state of the stated instance was visited; says nothing about larger instances |
| distinct state | engineering | a reachable state counted once; "generated" counts every successor computed, duplicates included |
| negative control | engineering | a deliberately wrong model that the check must reject; shows the check can fail |
| counterexample | engineering | a sequence of states that ends in a violation of the checked property |
| instance | engineering | the model with its constants fixed (here 2 calculation nodes, at most 2 attempts) |

## What was run

All commands from a checkout whose `devenv.nix` lists `tlaplus` (the owner added it to the
top-level file). Quint 0.33.1, TLC 2.19-series (`TLC2 Version 2026.12.13`), 8 workers, 8 GB heap.

1. `quint verify models/compute/calc_store_fence.qnt --main=calc_store_fence --invariant=safety --backend=tlc --max-steps=3`
   Result: stops in the translation step, not in TLC:
   `Input was not a valid representation of the QuintIR: While converting operator application of defined operator 'getOnlyElement' ... No entry found for id 3980 in lookup table`.
2. The same on a scratch copy in which line 226,
   `val wr = if (p.size() == 0) fresh else p.getOnlyElement()`, reads
   `... else p.fold(fresh, (acc, x) => x)`. `fold` with that function returns the LAST element
   visited, and the visiting order over a set is unspecified. The `else` branch only excludes
   `p.size() == 0`, so there `p` has at least one element; the two forms agree only if `p` never
   has more than one element, because `getOnlyElement` fails on a set that does not have exactly
   one element while the `fold` form returns an arbitrary element. That "at most one pending
   count write per calculation node and key" is an invariant of the model that has NOT been
   checked [correction, 2026-12-13: an earlier version of this note wrongly argued it from the
   guard]. The scratch copy typechecks. The model in `models/` is not changed. `getOnlyElement` is used by no other
   model in `models/` [searched].
3. The negative control: `--main=calc_store_fence_mutant_no_fence`, the same flags without `--max-steps`.

## Results

| Run | Instance | Wall time | Result |
|---|---|---|---|
| 1, original model | system | 48 s | translation error, no check |
| 2, scratch copy, `safety` | system (2 calculation nodes, `MAX_ATTEMPTS` 2) | stopped at the 20-minute cap | no violation seen; 127,240,006 states generated, 4,005,664 distinct, 553,760 left on the queue, search depth 27 and still growing at about 200,000 distinct states per minute: NOT finished |
| 3, scratch copy, `safety` | `no_fence` mutant (negative control) | 12 s in total, 1 s of checking | violation of `safety` found; 2,384 states generated, 291 distinct; counterexample of 5 states (search depth 6) |

## What this establishes, and what it does not

- Established [ran]: the TLC backend of Quint 0.33.1 runs here, offline. Quint's own package
  carries Apalache 0.62.4 (`share/quint/apalache-dist-0.62.4` in its store path), which translates
  the model to TLA+; nothing was downloaded. A `tlaplus` package in devenv is therefore not needed
  for `quint verify --backend=tlc`; it is needed only to run TLC by hand [inferred: TLC was reached
  through Quint's bundled copy, not through the `tlc` of devenv; not separately tested].
- Established [ran]: TLC catches the `no_fence` mutant, so the check can fail.
- NOT established: that the system instance satisfies `safety` exhaustively. The first 4.0 million
  distinct states, to depth 27, show no violation; that is evidence, not a proof, and it is no
  better than the 20,000 simulated runs of the gate in kind, only larger.
- NOT established: that a smaller instance completes. This is the next measurement.
- `--max-steps` does not bound the TLC backend (the run ignored `--max-steps=3`).

## Findings

1. Quint 0.33.1 with Apalache 0.62.4 cannot translate `getOnlyElement` in this model. It blocks
   TLC and, almost certainly, Apalache on this model (not tested: the same translation step).
   Options: replace the call in the model by the `fold` form (changes the model text; equal
   behaviour ONLY IF at most one pending count write exists per calculation node and key: add that
   as a checked invariant first, run it with the simulator and with TLC, and only then edit
   the model), or wait for a fixed Quint. Until the invariant is checked, the TLC result above
   is a result for the scratch copy.
2. The lean-ctx shell wrapper kills a command whose output exceeds 8 MB or 120 s; a TLC run left
   running that way becomes an orphan. Redirect the output to a file and run in the background.
3. The state space of the system instance is larger than 4 million distinct states; the 20-minute
   cap was reached with the frontier still growing.

## Recommendation

- Do not add TLC to the default gate. As an opt-in check (like `VERIDIAN_VEIL=1`) it is useful
  only on an instance that completes; find one first: for example 1 calculation node, or
  `MAX_ATTEMPTS` 1, measure its distinct states and time, and keep the mutant control (12 s)
  as the gate's proof that the check can fail.
- Decide finding 1 (edit the model or wait for Quint) before wiring anything.
- The Apalache bounded run and the inductive-invariant attempt of the original plan were not run;
  they hit the same translation step.

## Open questions

- Which reduced instance completes, and in how long?
- Is the `fold` replacement acceptable in `models/compute/calc_store_fence.qnt` itself?
- Does the translation error occur with Apalache 0.63.0 (packaged in `nix/apalache.nix`)?

## Check of the `fold` assumption (2026-12-13, simulation only)

Scratch copy (not committed), one added `val` in module `calc_store_fence_model`:
`atMostOneCountPerKey = CALC_NODES.forall(n => pend.filter(x => x.kind == "count" and x.calcNode == n and x.key == tkey.get(n)).size() <= 1)`,
the exact filter of `workerExits`. `quint run ... --main=calc_store_fence --max-samples=20000 --max-steps=60 --backend=rust` (the gate's settings):

| Check | Result |
|---|---|
| `atMostOneCountPerKey` as invariant | holds: no violation in 20,000 runs (8 s) |
| negative control `noPendingCountWrite` (size must be 0) | violated after 72 ms: the invariant can fail |
| witness: a pending count write for the current key exists | witnessed in 16,281 of 20,000 traces (81.4%) |

So the case "exactly one" is common and the case "two or more" did not occur in 20,000 runs. This is
evidence from random simulation, not a proof; TLC on a reduced instance, or the invariant added
to `safety`, would make it exhaustive. Until then the `fold` form in `models/` is a proposal, not
a change. The `getOnlyElement` call runs unchanged in the simulator; it is believed to fail on a
set of the wrong size [not verified], in which case the gate's runs never gave it two elements either.
