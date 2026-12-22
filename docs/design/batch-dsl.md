# Batch definition and planning (D-122)

Status: prototype (`julia/VeridianBatch`), written for the IRS demonstration (D-129).
Not yet connected to the scheduler (spec 06) or to a release (spec 05).

## 1. What a batch is

A batch is a daily calculation request stated as code: which positions (the scope),
which results (the measures), when it starts (the schedule) and when the results must be
available (the deadline). Example, from D-122:

    every day at 21:00, book BK, GIRR delta (USD) and the delta charge, results by 03:00 next day

Julia is the one configuration language (D-122 (1)). A definition is built from typed
constructors, evaluated at release verification, and reduced to a canonical hashed value
(`definition_hash`, through `VeridianCanonical`); the control plane only consumes the hash
and the canonical value. A change of any field changes the hash, so a run records exactly
which definition produced it.

## 2. Scope

The scope is a regulatory perimeter, not a filter: a desk, a book or a legal entity
(D-122 (2)), taken at the run's cut-off. The prototype carries the kind and the identifier;
resolving them to positions is the job of the book and reference-data specs (04, 16).

## 3. Measures

A measure names the calculation, not its code. `GirrDeltaMeasure` is the one-sided bump of
MAR21.19 (default 1 bp, D-130) at the ten MAR21.8 tenors; `GirrDeltaChargeMeasure` is the
charge of spec 11b. Each measure expands into jobs; the shocked curves are computed once and
shared by every position (spec 02e).

`VariationMarginMeasure` is the collateral call of one netting set under one collateral agreement.
It names the agreement, the netting set, the currency and the book view (`"as_priced"` or
`"mirror"`; there is no default). Any other book view is refused when the definition is built.
Two margin measures may not share an agreement or a netting set. For each margin measure the
plan adds three kinds of job, after the IRS stages:

- `pv/<agreement_ref>/chunk-NNNN`: the present values of one chunk of positions, in the same
  chunks as the revaluation jobs. It waits for the curves of its currency (model `irs:pv_chunk`).
- `exposure/<netting_set_ref>`: the netting set's exposure. It waits for every pv chunk job and
  names each one `chunk_NNNN` (model `collateral:exposure`). It also carries the measure's book
  view as a literal input, so a job knows whether its present values are as priced or mirrored.
  The pv and collateral call jobs carry no literal input.
- `vm_collateral_call/<agreement_ref>`: the collateral call. It waits for the exposure job (model
  `collateral:vm_collateral_call`).

Chunk numbers start at 0. The book view is part of the definition hash, and it reaches the job
list as a literal input of the exposure job. It is not part of the job ids, which depend only on
the agreement and netting set references.

## 4. The plan, worked backward

The jobs of one run form a graph (the demonstration's four stages):

| Stage | Jobs | Depends on |
|---|---|---|
| 1. shocked curves | base plus one per tenor (11) | none |
| 2. revaluation | one per chunk of positions | all of stage 1 |
| 3. netting | one | all of stage 2 |
| 4. charge | one | stage 3 |

Planning is the critical-path method plus list scheduling, no solver (D-122 (3)):

- Backward pass from the deadline gives each job's latest start; forward pass gives its
  earliest start; the difference is the slack; the jobs with no slack are the critical path.
- A list-scheduling simulation on the available workers (longest remaining path first) gives
  the projected completion. The critical-path length is a lower bound; the simulation is the
  figure that is compared with the window.
- `release_check` refuses a definition whose projected completion passes the window, naming
  both numbers (refusal at release time).
- `early_warning` recomputes the projection for the jobs still to run and fires while the
  deadline can still be met by escalation, not only when it has been missed.

Durations are estimates (seconds per position, seconds per curve bump). Where they come from
(measurements of earlier runs, spec 21 benchmarks) is open; the demonstration states them.

## 5. Not done

- Elixir side: consuming the canonical definition, expanding it into calculation nodes,
  escalation actions (spec 06, the planned 06 model).
- Time zones and daylight-saving changes: the prototype stores the zone name only.
- Several deadlines per batch, dependencies between batches, reruns (06b).
- The MAR21.8 tenors are copied into `VeridianBatch` (no dependency on the instruments package); a drift between the copies is not yet caught by a check.
- Durations of the netting and charge jobs (60 s) are guesses, not measurements.
- A solver for host-count optimisation (only if measurements show a need, D-122).
