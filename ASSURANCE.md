# What is proven, tested, reviewed, and not covered

Status: written 2026-12-13, against the repository as of that date. Audience:
compliance, model-risk and audit reviewers, and quants or engineers evaluating
the platform. No knowledge of Quint or Allium is assumed. Every status below
cites a decision (D-nnn, in `docs/design/decisions.md`) or a file in this
repository; where a claim could not be checked, the text says "not verified".

Vocabulary:

| Term | Reviewer | Meaning here |
|---|---|---|
| spec | all | a file in `specs/`, written in Allium: rules, invariants and entities in domain terms |
| model | engineering | a Quint state machine in `models/` for a protocol where ordering, retries or crashes decide correctness |
| simulation | engineering | random runs of a model (20000 by default), each a sequence of at most 60 steps, checking a property after each step |
| exhaustive check | engineering | every reachable state of a small, fixed instance of a model visited; a proof for that instance only |
| Veil | engineering | a checker built on the Lean 4 prover that performs an exhaustive check of a Quint model |
| trace replay | engineering, audit | a model run is driven step by step through the real Elixir code, and the real state is compared with the model state after each step |
| conformance evidence | engineering, audit | tests showing the code follows a spec or model on the cases run; never a proof |
| golden vector | quant, engineering | a frozen input with its expected output from an independent implementation |
| obligation | engineering, audit | one test requirement derived from a spec by the Allium tool (`allium plan`): one per precondition and per rule |
| weed | engineering, audit | an Allium tool that reads a spec and its code and lists where they diverge; its output is a hypothesis |
| propagate | engineering, audit | an Allium tool that maps each obligation to existing tests and writes tests for uncovered ones |
| bump-and-reprice | quant | a sensitivity as the change in value under a prescribed shift of one risk factor; the regulation's "shift and revalue" |
| automatic differentiation (AD) | quant, engineering | derivatives computed by transforming the pricing code itself |
| gate | engineering | `devenv shell -- veridian-spec-check`, which must pass before any change to `specs/` or `models/` is committed |
| link (of the chain) | audit | one step from a regulatory paragraph towards running code, with the evidence that supports it |

Status words: **IMPLEMENTED** (present in this repository and run by a gate or
the test suite), **PARTLY** (present, but limited in scope or not run by
default), **SPIKE** (a trial exists, not in any gate), **PLANNED** (decided,
nothing built). Sections and lists are numbered from 0.

## 0. The claim, in one paragraph

What this platform offers is a checked model plus conformance evidence for the
code. It is never a proof that the Elixir or Julia code is correct (D-127 part
5). A model check means: for a small instance of one protocol (for example 5
calculation nodes, 2 workers, bundles of size 2), no run that the checker tried
broke the stated property. By default the checker is a simulation, which
samples runs and can miss a rare one; absence of a violation is evidence, not
proof (`docs/design/spec-and-model-policy.md` section 5). An exhaustive check
exists for three models only, and only when a reviewer switches it on
(`VERIDIAN_VEIL=1`, D-125); even then it proves the property for that instance,
not for larger ones. Conformance evidence then shows that the code can follow
the sampled model runs, not that it follows every behaviour the model allows
(policy section 7). None of this makes a figure compliant: compliance belongs
to the bank; the platform supplies evidence that can be inspected.

## 1. The assurance chain

Each row is one link from a regulatory clause to running code. "Strength" is
what the evidence can support at best; "Status" is what exists today.

| # | Link | What is used | Strength | Status |
|---|---|---|---|---|
| 0 | regulatory paragraph to spec construct | `-- reg:` tags, checked by `tools/reg-trace.sh --check` in the gate (D-084) | traceability; reviewed by people | IMPLEMENTED, thin: 37 tag lines in 7 of 58 spec files (BCBS 239 principle 3; MAR21.16; MAR11, RBC25 and CRR Articles 34, 104, 104a and 105 in specs 28, 28b, 29 and 29b) |
| 1 | regulatory worked examples as test vectors | regulator examples frozen as golden vectors | high, on the examples | PLANNED (D-127 part 5); none exist |
| 2 | spec to model | `-- model:` and `// spec:` tags, checked both ways by `models/trace_check.sh` in the gate (policy section 3) | names agree; meaning is a review item | IMPLEMENTED |
| 3 | spec well-formed | `allium check` on all specs, in the gate | structure, names, types; no execution | IMPLEMENTED |
| 4 | protocol model, by simulation | `quint run`, 20000 runs of up to 60 steps per property, small instances; negative controls that must still fail | evidence on the instance | IMPLEMENTED for the 11 models in policy section 1 |
| 5 | protocol model, exhaustive | Veil on `shared_inputs`, `release_impact`, `scenario_register` (`spec-check.nix`, D-125) | proof on the instance | PARTLY: opt-in, off by default; the Veil build (`veridian-lean-build`) is not part of the published `devenv.nix` |
| 6 | protocol model, exhaustive (other tools) | Apalache 0.63.0; TLC; inductive invariants | proof on the instance, or for all depths | SPIKE for Apalache (one bounded 2-step check on `host_supply`, 21 s, `docs/design/open-tasks.md`; slow at depth 10 on `bundled_dispatch`, `models/README.md`); PLANNED for TLC and inductive invariants (never tried, policy section 5) |
| 7 | model to Elixir code | trace replay in ExUnit, with mutant traces that must diverge | conformance evidence | IMPLEMENTED for 5 of the 11 models: `bundled_dispatch`, `calc_graph`, `dispatch_calc_store`, `calc_store_fence`, `host_supply` (`control_plane/test/veridian/*_replay_test.exs`) |
| 8 | model to Elixir code, reverse direction | trace validation: events recorded from real runs checked against the model | conformance evidence; catches behaviour the model forbids | PLANNED (D-127 part 6) |
| 9 | model invariants during tests | runtime monitors: model invariants asserted over the real state in every test | conformance evidence | PLANNED (D-127 part 6) |
| 10 | spec rules with no model, to code | weed (divergences) and propagate (obligations to tests) | leads, then direct tests | PARTLY: one trial, spec 02b (D-126); 2 generated tests carry `# obligation:` |
| 11 | obligation coverage | a gate step counting `# obligation:` tags against `allium plan` | completeness of direct tests | PLANNED (D-127 stage 0) |
| 12 | static shape of the code | call-graph test on the compiled BEAM modules, with a negative control (`control_plane/test/veridian/architecture/call_graph_test.exs`) | direct test of the compiled code | IMPLEMENTED (policy section 9) |
| 13 | canonical form and hashes | frozen vectors from an independent Python implementation, checked in Julia (D-075, D-082: 46 content vectors); Elixir parses the Julia hashes (`content_id_interop_test`, `result_id_interop_test`) | byte-exact agreement on the vectors | IMPLEMENTED |
| 14 | requirement to formula | pricing golden vectors from QuantLib 1.44 (D-049, D-010) | independent implementation, on the cases | PARTLY: produced but held outside this published tree, marked "for review", not yet accepted, and no pricing code exists to test |
| 15 | requirement to formula, high precision | a readable reference in BigFloat or Rational written from the regulatory text; optimised code tested against it | high-precision evidence | PLANNED (D-127 stage 4) |
| 16 | formula to floating-point code | interval or BigFloat error bounds | bounded error on the inputs run | PLANNED (D-127 stage 4) |
| 17 | pricing code to AD derivatives | consistency checks (section 4) | strong evidence | PLANNED; no Julia package here depends on an AD library (not found in any `julia/*/Project.toml`) |

## 2. What each tool is and is not

- **Allium.** A specification language in domain terms: entities, rules with
  preconditions and effects, invariants, and open questions. `allium check`
  confirms a spec is well-formed; it does not execute the rules or explore
  states, and it shares no semantics with Quint.
- **Quint.** An executable state-machine language; the gate simulates each
  model and checks its properties on a small instance. A model is not the
  code: nothing in Quint reads Elixir or Julia.
- **Trace replay.** Model runs are written to files and driven through the
  real control plane, comparing states after each step. It shows the code
  can follow the runs sampled; real scheduling and timeouts are outside it.
- **Golden vectors.** Frozen inputs with outputs from an independent
  implementation (Python for hashes, QuantLib for pricing). They check the
  exact cases frozen, and nothing between them.
- **weed.** Reads a spec and its code and lists divergences in both
  directions. Its reports are produced by a language model and are hypotheses
  until a person reads the lines; they are never counted as evidence.
- **propagate.** Turns a spec's obligations into a checklist against existing
  tests and writes tests for uncovered ones. A covered obligation is not a
  proven behaviour: obligations are coarse, one per precondition and per rule.

## 3. Where structure and behaviour are defined (D-127)

- **Structure** (entities, their fields, status values, relations, and the
  words that name them) is defined once, in the Allium spec. The Quint types a
  model uses are to be generated from it, as a declared reduction: identifiers
  become small integers, and every field the protocol does not read is listed
  as dropped, with its reason.
- **Behaviour** (actions, their order and interleaving, failures, and the
  safety and progress properties) is defined once, in the Quint model, where a
  model exists. The spec points to it and keeps a short domain paragraph for
  reviewers who do not read Quint. Rules no model covers stay in the spec and
  are tested through obligations.
- Status: the principle is accepted (D-127). The generator is a SPIKE: it is
  not in the gate, `veridian-spec-check` does not run it, and the Quint types
  in `models/entities.qnt` are still written by hand (policy section 11). The
  required check that no field is dropped without a declared reason is
  PLANNED.

## 4. Sensitivities

- Reported sensitivities come from the prescribed shift-and-revalue method
  (bump-and-reprice). D-036 records MAR21.16 to 21.25 as defining
  sensitivities this way, with other methods allowed only if shown to the
  supervisor to be very close (MAR21.16 FAQ1). Spec 11
  (`specs/regulatory/11-frtb-sa.allium`, invariant `PrescribedShifts`) states
  the shifts: 1 bp absolute for rates and spreads, 1% relative for equity and
  FX. The shift sizes are to be checked again against the primary text
  (D-127 part 4); not verified here.
- Automatic differentiation is internal only. It may run on pricing for
  reconciliation and internal use, never as the reported figure, and must
  reconcile with the prescribed numbers within a stated tolerance (D-127 part
  4, amending D-032). The reconciliation spec, which must state that tolerance
  and list the cases where derivatives are not defined (branches, floors,
  bucket assignment, discrete schedules), is not yet written.
- Planned checks on AD (none built): forward against reverse mode by an
  adjoint identity; against complex-step and high-precision finite
  differences; against analytic Greeks where they exist; the sum of
  first-order sensitivities against the change in value under a parallel
  bump.
- No FRTB calculation is implemented yet, so every regulatory chain for these
  figures ends at the spec (`tools/reg-trace.sh MAR21.20` shows it).

## 5. What nothing covers today

From the coverage map recorded with D-127:

- **Liveness and fairness of protocols.** Progress is shown by example runs
  (witnesses), not checked under fairness assumptions.
- **Governance and authorisation rules that exist only as prose.** No checker
  reads them; they are reviewed by people.
- **Meaning of a spec-to-model pair.** The tag check compares names; whether
  the rule's text says what the model's action does is a review step.
- **Canonical-form agreement between Elixir and Julia** beyond the frozen
  vectors; the control plane does not compute hashes itself.
- **Numerics** beyond golden points: floating-point error, and AD.
- **Time, versioning and retention.** Models abstract time away
  (`dispatch_calc_store`: "not covered: time, priorities, recycling"); the
  rules exist in spec prose only.
- **Spec constructs tied to nothing.** A construct with no model tag, no
  obligation test and no golden vector is covered by review only; a per-spec
  list of such constructs is an open task (D-127), not yet produced.

Alloy 6 is set aside for now (D-127 part 3): it has no simulation or trace
replay path, so the conformance evidence above would not carry over, and it
would add a third language for the same facts.

## 6. How to check a claim yourself

All commands run from the repository root and need
[devenv](https://devenv.sh) (Nix). The commands below are defined in
`spec-check.nix` and `code-check.nix`; their output was not re-run for this
page.

```
devenv shell -- veridian-spec-check     # the gate: allium check, tag checks,
                                         # regulation tags, model simulation
devenv shell -- veridian-quint-check    # model checks only
VERIDIAN_QUINT_RUNS=100000 devenv shell -- veridian-quint-check
                                         # more random runs per property
devenv shell -- veridian-test           # Elixir tests, including trace replay
devenv shell -- veridian-julia-test     # Julia tests, including hash vectors
tools/reg-trace.sh BCBS239.P3           # follow one regulatory identifier
tools/reg-trace.sh --list               # every identifier a spec cites
```

To judge a single claim:

0. Find the property in the model (`models/<group>/<model>.qnt`) and the
   instance it is checked on; the size stated there is all the check covers.
1. Find the negative control for it (a `mutant` instance); the gate fails if
   the control stops failing, so the check is shown able to fail.
2. Find the replay test for that model in `control_plane/test/veridian/`; if
   there is none, the code is not tied to that model.
3. Read the spec construct against the cited paragraph of the regulation; no
   tool does this step.

`models/README.md` gives, per model, what it covers, its instance size, its
results with dates, and what it leaves out.
