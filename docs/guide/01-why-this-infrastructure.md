# Why this infrastructure

## The problem

A regulatory figure (a capital charge, a sensitivity, a report cell) is the
end of a long computation over market data, trades and reference data, run by
code of a particular version in a particular environment. A supervisor, a
validator or an internal auditor will ask why the number is what it is, and
may ask again two years later. The platform has to be able to answer without
anyone's memory: the same inputs, code and environment must give the same
result, and the chain from the rule to the check must be written down. The
design follows from that requirement, not from taste in technology.

## The layers and the reason for each

**1. One calculation graph, content-addressed (specs 01 and 02; D-004, D-041).**
Every figure is a node in one graph. A node's identity (`calc_id`) is a hash
of what it depends on: model version, as-of date, the content hashes of its
inputs, and the result hashes of its prerequisites. A node is immutable;
a correction creates a new version. This gives three properties at once:
a result is never silently replaced, an identical request is answered from the
calculation store instead of recomputed (memoization), and a change that leaves a
prerequisite's result unchanged stops propagating (early cutoff). Hashes name
their scheme (D-041), so the scheme can change in a reviewed release without
rewriting history. Canonical rounding (D-004) exists so that two results equal
for every practical purpose have the same hash.

**2. Elixir control plane, Julia compute workers (D-001).** The part that
must stay up, keep the calculation store and coordinate retries is written in Elixir on
the BEAM, which is built for supervised, failing processes. The part that does
the numerics is Julia, stateless, started and killed by the control plane. A
worker crash cannot corrupt the calculation store because the worker never writes to it.
Pricing code builds on JuliaActuary and stays separable from Veridian
specifics so it can be contributed upstream.

**3. Specifications in Allium (`specs/`; D-055).** Behaviour is written once,
in a language made for specifications, with named rules and invariants that
reviewers who do not read code can read. `allium check` runs on every change.
Strength: *reviewed by people*, plus the checker's consistency rules. A spec
says what is intended; it does not run. Under D-127 the spec also defines the
structure (entities, fields, status values) from which the Quint types of a
model are to be generated. That generator is a SPIKE: it is not run by the
gate, and `models/entities.qnt` is still written by hand (PLANNED to gate).

**4. Executable models in Quint for protocols that can fail (`models/`;
D-055, D-056, D-061, D-077).** Where ordering, retries or crashes decide
correctness (bundled dispatch, node completion against the calculation store, shared
layers), a small state-machine model is simulated and its safety properties
checked. This found a real defect in the first version of the dispatch spec: a
worker declared lost between a result report and the bundle commit left nodes
stranded for ever (D-056, `models/README.md`). For behaviour a model covers,
the model is authoritative and the spec is tagged to it both ways (policy
section 3). Strength: *random simulation, 20,000 runs per check, small
instance*. Absence of a violation is evidence, not proof. An exhaustive check
is possible but not in the default gate: Apalache is packaged (`nix/apalache.nix`,
D-125), and a full-depth run on `bundled_dispatch` was too slow when tried
(`models/README.md`, 2026-11-17). Veil checks three models exhaustively on their
instances, only with `VERIDIAN_VEIL=1` (D-125).

**5. Code tied to the models by trace replay (D-059).** Quint writes traces;
ExUnit replays each step through an adapter against the real Elixir code (and
the real PostgreSQL calculation store) and compares the model's state with a projection of
the real state. A difference is a finding, not a test to adjust. Strength: the
code *can follow the sampled traces*. It does not show it follows every
behaviour of the model, and real concurrency and timeouts are outside a replay
(policy section 7). Five models have a replay test. Trace validation (the
reverse direction: events from real runs checked against the model) and
runtime monitors (model invariants asserted in the tests) are PLANNED
(D-127 part 6); neither is built.

**6. Golden vectors and independent cross-checks (D-010, D-049).** Pricing and
regulatory formulas are checked against values produced outside the platform
(today QuantLib vectors for pricing; vectors for regulatory formulas are still to come), and
data classes `production`, `golden`, `synthetic` and `test` never mix inside
one calculation. Golden vectors count as golden only once a person has accepted
them (D-049).

**7. Types and static analysis (D-072, D-076).** Typed identifiers, `@spec`s,
strict constructors, and Dialyzer in the gate: eventual strong typing of every
input in both languages is a requirement. It is gradual while the code is
young.

**8. A reproducible environment (next page).**

## Why so many layers

No single layer is enough. A spec can be wrong in ways only a model or a
regulation reading will reveal; a model can be right and the code drift from
it; code can pass tests written by the same person who misread the rule. The
bugs found so far came from different layers: the dispatch defect from the
model, a misplaced multiplier from reading the regulation against the spec
(a content mistake the checkers did not catch). Each layer is cheap where it is
strong and is used where the next one up cannot see.

## What this does not give

It does not prove a figure compliant. It makes the claim *checkable*: every
figure can be traced to its inputs, model code and environment (D-064), and a
rule can be traced to what claims to implement it (page 3). Where a layer is
absent, the tools say so rather than implying coverage.

The guarantee the platform offers is a checked model plus conformance evidence
for the code. It is never a proof of the Elixir or Julia code (D-127 part 5).
The status of each link in the chain, with its open gaps, is in the top-level
`README.md`, section "What is checked, and how far".
