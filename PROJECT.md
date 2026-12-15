# Veridian: project description

**Regulation, formalized. Computation, checked.**

This is the detailed description of the project. The [README](README.md) gives
the overview, a worked example (the capital charge of a book of swaps) and a
guide to the repository.

Veridian is a platform design, with a first slice of code, for computing a
bank's market-risk regulatory figures so that every number can be **reproduced,
explained and traced**: back to its inputs, to the code and environment that
produced it, and to the part of the regulation it answers to.

This repository holds the specifications and executable protocol models that
define it, the code built against them so far, and the tools that keep the
three consistent.

## Why

A regulatory figure (a capital charge, a sensitivity, a report cell) is the end
of a long computation over market data, trades and reference data, run by code
of a particular version in a particular environment. Supervisors, validators
and auditors ask why it is what it is, and they ask again two years later.
Most platforms answer by convention: careful people, logs, a wiki. Veridian
tries to answer by construction:

- **The same inputs, code and environment give the same result**, and a result
  is never silently replaced. Every figure is a node in one calculation graph,
  identified by a hash of what it depends on (model version, as-of date, the
  content hashes of its inputs, the results of its prerequisites), recorded in a
  calculation store. An identical request is answered from the calculation store, not recomputed.
- **Time is explicit.** Inputs are bitemporal: what was true on a date and what
  was known when. A figure can be restated or reproduced as of any past moment.
- **Control is part of the system.** Identity and rights, a hash-chained audit
  log, four-eyes release control and independent model validation are specified
  alongside the calculations.
- **The design is checkable, not just written down.** Behaviour is specified in a
  language reviewers can read, the protocols that can fail are modelled and
  checked, and the code is tested against sampled runs of those models.
- **A rule can be followed from the regulation to the test** that checks it, and
  where the chain stops, the tools say so.

None of this makes a figure compliant. Compliance belongs to the bank; Veridian
supplies evidence that can be inspected. What each check does and does not
establish is set out in [ASSURANCE.md](ASSURANCE.md).

## How specs, models and code are tied

A protocol that can fail (where ordering, retries or crashes decide
correctness) is described three times, and each description has its own job.
Other rules have no model; for them the spec and the code are the two
descriptions.

| Role | Written in | What it says |
|---|---|---|
| The contract | Allium (`specs/`), a specification language that reads as structured prose | what must hold: entities and their fields, the allowed status changes, each rule's precondition (`requires`) and postcondition (`ensures`), invariants |
| The transition system | Quint (`models/`), an executable modelling language | how a protocol moves: its actions, their interleavings, crashes, lost replies and retries |
| The implementation | Elixir (control plane) and Julia (compute), written by hand | what actually runs |

**Why three, and why different in kind.** Until now a spec and its model were
tied by name only: a `-- model:` tag in the spec needs its `// spec:` partner in
the model and the other way round. The check confirms that both sides exist, not
that they mean the same thing; consistency rested on review. The design now
under way compiles the contract into executable checks on both the model and the
code. Allium expressions are already machine-readable: the Allium tool prints a
spec's syntax tree and its entities as JSON, and lists each precondition as an
expression (for example `calculation_node.attempts < graph/config.max_attempts`).
One translator of those expressions, with two outputs (Quint and Elixir), is what
is to tie the three together. Allium then becomes a contract that is executed,
not only a document checked for well-formedness. Structure and contracts stay in
Allium even where a model exists; only the explanatory prose there shrinks. How a
modelled protocol moves is defined once, in Quint.

Status words below: IMPLEMENTED (in the repository and run by the gate or the
tests), SPIKE (a prototype exists, not in the gate), PLANNED (not built).

**Contract to model, weakest to strongest**

| Step | What is enforced | Strength | Status |
|---|---|---|---|
| 0 | Names match both ways (`-- model:` and `// spec:` tags) | names only; meaning is reviewed | IMPLEMENTED |
| 1 | Entity structure: Quint types generated from the Allium entities under a declared mapping (identifiers become small integers; a field the protocol does not read is dropped only if the mapping says so), regenerated and compared in the gate | exact, for structure | IMPLEMENTED for spec 02: the generator runs in the gate, which fails if `models/generated/calculation_graph_types.qnt` is stale; no model imports the types yet and `models/entities.qnt` is still hand-written |
| 2 | Status changes: every model step is a transition Allium allows, and every allowed transition is reached by some run | inclusion on the runs explored; exhaustive on the small instance if Apalache or TLC checks it | SPIKE: the observer is generated for two models and the gate checks that it is fresh; the check itself (`tools/contract_check`) is run by hand, not in the gate |
| 3 | Rule contracts: each rule's `requires` and `ensures` checked before and after every model action tagged with that rule | every run explored | SPIKE: pre- and post-checks are generated for two specs and the gate checks that they are fresh; the check itself is run by hand, not in the gate |
| 4 | Invariants: Allium invariants compiled into Quint and model-checked, replacing the copies now written by hand in the models | every run explored | SPIKE: invariants are compiled for one spec and the gate checks that the output is fresh; the check itself is run by hand, not in the gate |

Steps 2 to 4 rest on a translator from Allium expressions to Quint, limited to the
part of the language the specs use; `tools/README.md` lists what it supports and
what it refuses. Together they form a refinement check: the model's behaviour must
satisfy the contract. Each check comes with a negative control, a deliberately
wrong spec or model that the check must reject.

**Contract to code**

| Check | What it does | Strength | Status |
|---|---|---|---|
| Trace replay | recorded model runs driven step by step through the real code by an adapter, states compared after each step; for some models, faulty runs (mutants) must diverge | sampled runs | IMPLEMENTED for five models |
| Structure | Allium entities compared field by field with the Ash resources, the database schema and the Julia structs, in the gate | exact | PLANNED; a test already ties each database constraint of the calculation store to the model and the specs |
| Status changes | random operation sequences against the real calculation store in property tests; every observed status change must be one Allium allows | sampled | PLANNED |
| Rule contracts | compiled `requires` and `ensures` as Elixir predicates: build a state that meets `requires`, call the code, assert `ensures`; each failing `requires` clause is an input the code must reject | sampled | PLANNED; two such tests exist, written by hand (`# obligation:`) |
| Coverage | every rule and invariant has a generated check or an explicit waiver; removing a check fails the gate; mutation testing shows the checks bite | not a check of the code itself | PLANNED |

**Trusted base and limits**

- The translator is not built. A compiled expression means what the translator
  makes of it, so a translator bug is the main risk; negative controls are how
  it is caught.
- Each spec needs a small hand-written adapter that maps the code's state to the
  Allium entities and each rule to a function call. It is reviewed, not proven.
- Everything except structure is sampled, unless a model checker explores the
  instance exhaustively. No Apalache or TLC check has yet given an
  exhaustive verdict on any model here (one bounded Apalache run, two steps, was
  made); the exhaustive checks that exist use Veil on three models
  ([below](#what-is-checked-and-how-far)).
- The code's own concurrency (real scheduling, timeouts) is outside these checks
  and needs its own tests.

**The guarantee:** a model checked against its contract, plus evidence that the
code conforms to both; never a proof of the Elixir or Julia code.

## How it is built, and why

| Layer | What | Why this choice | How far it is checked |
|---|---|---|---|
| Calculation graph and calculation store | content-addressed, immutable nodes; memoization; early cutoff when a prerequisite's result is unchanged | reproducibility and explanation by construction | specification, model, replayed tests |
| Control plane (Veridian Fabric), Elixir | calculation store, scheduling, supervision of workers, release control, audit | built for supervised, failing processes; a worker crash cannot corrupt the calculation store | tests, types, Dialyzer |
| Compute plane (Veridian Core), Julia | pricing and risk models, calendars, canonical form and hashing | numerics and the JuliaActuary ecosystem; stateless workers | tests, golden vectors from an independent implementation |
| Specifications in Allium (`specs/`) | the contract in domain terms: entities, fields, rules with their preconditions and postconditions, invariants, surfaces | readable by people who do not read code | `allium check` on every change, human review; see [How specs, models and code are tied](#how-specs-models-and-code-are-tied) |
| Protocol models in [Quint](https://quint-lang.org) (`models/`) | the behaviour of the few protocols where ordering, retries or crashes decide correctness | find what review misses | random simulation on small instances; an exhaustive check on three models, opt-in; see [Status and limits](#status-and-limits) |
| Reproducible environment (Nix, devenv) | checkers, compilers and databases declared and pinned | the same checks run the same way for everyone | declarative and rebuildable; not a proof |

The roles of specs, models and code, and how far each tie between them is
enforced today, are set out [above](#how-specs-models-and-code-are-tied); the
rules are in `docs/design/spec-and-model-policy.md`. Rules that no model covers
are tested through obligations.

Each layer is cheap where it is strong, and each is used where the one above
cannot see. A spec can be wrong in ways only a model or a reading of the
regulation reveals; a model can be right while code drifts from it; code can
pass tests written by someone who misread the rule. The bugs found so far came
from different layers.

## What the models found

So far, the formal specifications and models, above all of the control plane's
distribution protocol, have caught possible bugs early in places that review
easily misses:

- **Failure between doing work and recording it:** results or pending work left
  with no owner when a machine is lost or a process restarts.
- **A write that succeeds while its reply is lost:** the same failure counted
  twice, so that healthy work could be given up.
- **Work done many times over,** where once was intended.
- **A control stricter than intended,** blocking changes it had no reason to
  block.

Where a model keeps faulty behaviour as a *negative control* (a `mutant`
instance), the gate requires the checks to still catch it. `models/README.md`
says what each model covers.

## From regulation to test

A rule in a spec can cite the part of a regulation it implements:

```
-- reg: BCBS239.P3
-- reg: MAR21.16
```

`tools/reg-trace.sh <id>` joins those tags with the spec-to-model tags and with
the tests that replay or name each model, and prints the chain with what each
link is worth (reviewed by people, random simulation, replay of sampled traces,
direct test). Where the chain ends it says so, for example a paragraph whose
specification has no model and no test yet. The tool cites and links the
regulations; it never quotes them. It checks that what is tagged exists; it
cannot check that a spec says what the regulation says or that a test bears on
the rule. Those are review steps.

```
tools/reg-trace.sh BCBS239.P3      # follow one identifier
tools/reg-trace.sh --list          # every identifier some spec cites
tools/reg-trace.sh --check         # fail if a tag names something missing
```

Coverage is thin so far: 37 tag lines in 7 of the 58 spec files, covering one
BCBS 239 principle (P3), MAR21.16, MAR11.1, RBC25 and CRR articles 34, 104, 104a
and 105. A web front end over these relations is planned as a read model; the
tags in the repository stay authoritative.

## Reading path

1. [ASSURANCE.md](ASSURANCE.md): what is proven, what is tested, what is reviewed
   and what is not covered, with the status of each link.
2. `specs/access/04-identity-access-audit.allium`: identity, rights, hash-chained audit.
3. `specs/config/05-configuration-release.allium` and
   `specs/model-risk/21-model-risk-management.allium`: release control and model validation.
4. `specs/calculation/02-calculation-graph.allium`: the calculation store (memoization).
5. `specs/compute/07-julia-workers.allium`: workers, bundles, host supply.
6. `specs/regulatory/11-frtb-sa.allium` and `specs/regulatory/22-simplified-standardised-approach.allium`:
   regulatory calculations.
7. `models/README.md`: what each model covers and what it does not.
8. `docs/design/decisions.md`: the decision log, with the reasoning.

For a picture first, `docs/diagrams/` holds a state diagram of every state
machine in the specs. They are generated from the specs, and the checks fail when
one is out of date.

Large specs are split into parts that sit beside the main file and share its
number: `02-calculation-graph.allium` is continued in `02b-calculation-node-execution`,
`02c-payload-retention`, `02d-attempts-and-inspection` and `02e-shared-inputs`,
and likewise for 01, 04, 06, 07, 10, 13, 19, 20, 21, 25 and 26. Read the main
file first.

## Run the checks

```
devenv shell -- veridian-spec-check
```

This runs `allium check` on all specs, the two-way spec and model traceability
check, the regulation-tag check, and the model checks (random simulation, 20000
runs per check by default; `VERIDIAN_QUINT_RUNS` changes it). Set
`VERIDIAN_VEIL=1` to add the exhaustive Veil check on the three models it covers;
it needs `devenv shell -- veridian-lean-build` first and is off by default.
Needs [devenv](https://devenv.sh) (Nix). All specs are checked together: a single
spec alone gives spurious unresolved-reference warnings.

The model checks alone run as `devenv shell -- veridian-quint-check`; the Elixir
and Julia tests as `veridian-test` and `veridian-julia-test`.

To see the demonstration (a book of 1000 interest rate swaps, its FRTB general
interest rate risk delta charge and a report) run
`devenv shell -- veridian-demo-irs`. It runs in one process and prints the report;
the report's bank-wide denominators are invented and say so.

## The code

| Path | What it is | Check |
|---|---|---|
| `julia/VeridianCanonical/` | The canonical form of results and input content, and their hashes (scheme `sha256_v1`): typed money, rates, discount factors and year fractions, exact half-even rounding; frozen vectors from an independent Python implementation | `devenv shell -- veridian-julia-test` |
| `julia/VeridianResults/` | Result files in Arrow, read back to exactly the value whose hash names them | `devenv shell -- veridian-julia-test` |
| `julia/VeridianWorker/` | The worker process that runs jobs for the control plane; besides test models it runs `irs:price_chunk` and `irs:charge` of the demonstration | `devenv shell -- veridian-julia-test` |
| `julia/VeridianInstruments/` | Overnight index swaps: types and validation generated from `specs/instruments/ois-swap.allium` by `tools/instrument_gen`, pricing (started swaps, spread, forward start; calendars and fixings are data), and the one-sided GIRR delta; reproduces five QuantLib cases | `devenv shell -- veridian-instrument-check` |
| `julia/VeridianFRTB/` | The FRTB sensitivities-based GIRR delta capital charge as MAR21 states it (risk weights, correlations, three scenarios, aggregation), specified in `specs/regulatory/11b-girr-delta-charge.allium` | `devenv shell -- veridian-frtb-check` |
| `julia/VeridianIRSBook/` | A deterministic book of swaps, netting of their deltas, and the charge of the book | `devenv shell -- veridian-frtb-check` |
| `julia/VeridianBatch/` | Typed batch definitions in Julia with a canonical hash, and the plan worked backward from the deadline (critical path, list scheduling); a prototype, not connected to the scheduler | `devenv shell -- veridian-frtb-check` |
| `julia/VeridianReport/` | The demonstration report: the charge tables with MAR21 paragraph ids, and three EBA risk indicators over invented bank-wide denominators | `devenv shell -- veridian-demo-irs` |
| `control_plane/` | The Elixir control plane so far: the calculation-graph calculation store in PostgreSQL through Ash (bundled writes, row locks, memo hits, writes safe to repeat), bitemporal input versions, typed identifiers, the dispatcher, supervision of the workers on one host, and a log of every attempt | `devenv shell -- veridian-test` (and `veridian-dialyzer`) |

The calculation store's rules are a pure state machine that replays the traces of
`models/calculation/calc_graph.qnt` step for step; traces of the dispatch models
are replayed through the real dispatcher; property tests check bundled operations
against the same machine. Database constraints cite the decisions that define
them (`docs/design/decisions.md`, D-072 to D-082). The tests use devenv's
PostgreSQL service, with its data under `.devenv/state/postgres`; the test
script starts it, and stops it afterwards unless `devenv up` had it running.

## Implement it in your language

The specs describe behaviour, not a programming language, but they assume two
roles (a control plane and a compute plane) and name the technology we chose
for them. See [PORTING.md](PORTING.md) for the mapping and for what an
implementation must guarantee.

## What is checked, and how far

- **Specs** are checked for well-formedness on every change (`allium check`:
  structure, names, types). Nothing executes them.
- **Models** are checked by random simulation in the gate: 20000 runs of up to 60
  steps per property, on small instances (for example 5 calculation nodes, 2
  workers, bundles of 2). Absence of a violation is evidence on that instance,
  not a proof.
- **Exhaustive checks** exist for three models only (`shared_inputs`,
  `release_impact`, `scenario_register`), through Veil, and only when
  `VERIDIAN_VEIL=1` is set. A pilot on `shared_inputs` explored 87,657 states with
  no violation. They prove the property for that instance only.
- **Conformance evidence** ties the code to the models: replay tests drive
  recorded model traces through the real code for five of the models, and for
  some of them mutant traces must diverge. Replay shows that the code follows the sampled
  runs, not every behaviour a model allows. Trace validation (checking recorded
  real runs against a model) and the contract checks on the code listed
  [above](#how-specs-models-and-code-are-tied) are planned, not built.
- **Golden vectors** (frozen inputs with outputs from an independent
  implementation) cover the canonical form and hashes; pricing golden vectors are
  produced but not yet accepted, and no pricing code exists to test.
- **Not covered:** the Elixir and Julia code is not proven correct; liveness is
  shown by example runs, not checked under fairness; time, versioning and
  retention are abstracted in the models; numerics beyond golden points; governance
  rules that exist only as prose are reviewed by people. The full list, with the
  status of each link, is in [ASSURANCE.md](ASSURANCE.md).

## Status and limits

- The platform is being built against these specifications. Built so far: the
  canonical-form package, the calculation store, input versions, dispatch and the workers
  of a single host. Not built: distribution across hosts, the planner (so a
  restarted control plane cannot yet rebuild its unfinished jobs by itself),
  identities and the front ends. One calculation chain is implemented end to
  end: overnight index swaps, their GIRR delta and the FRTB GIRR delta charge
  (specs 09, 11b and `specs/instruments`), priced against QuantLib reference
  values and runnable as 20 chunk jobs on four real workers (a control-plane test,
  `irs_distributed_test.exs`). The rest of the regulation chains end at the
  specification: no vega, curvature, other risk class, other instrument or
  report template is implemented. The demonstration's report built from the
  distributed results equals the one built in a single process, byte for byte
  (`irs_report_test.exs`).
- Apalache 0.63.0 is packaged in the Nix environment, and one bounded check was
  recorded: a two-step check of one invariant on `host_supply` took 21 seconds
  (`docs/design/spec-and-model-policy.md`, section 5). By hand on
  `bundled_dispatch` at depth 10 it was too slow (investigated 2026-11-17,
  `models/README.md`). It is not part of the default gate. TLC and inductive
  invariant checks have not been tried.
- Reported sensitivities are the regulation's prescribed shift-and-revalue
  (bump-and-reprice) figures; GIRR delta is the one-sided bump of MAR21.19
  (D-130). Automatic differentiation is used only in tests, as a cross-check
  against a central difference (D-133), not as the reported figure.
- The environment is declared in Nix, but the lock file that pins every input
  (`devenv.lock`) is git-ignored and not published, so a fresh clone may resolve
  different versions.
- Throughput was measured on a shared laptop
  (`docs/design/local-measurements.md`): with bundles of 100, the whole calculation store
  path runs at about 1,200 to 1,400 nodes per second with durable commits (5,200
  with bundles of 500), bound by commit rate; CPU cost was compared by statement
  counts and process CPU, not wall time. A laptop spike measured dispatch
  overhead, calculation store throughput and Slurm behaviour; its report is
  `docs/design/spike-report.md`, and the prototype code is not published.
- Open questions are recorded in each spec as `open question` blocks.
- The regulatory extracts and reference values used while drafting are not
  redistributed here; see `docs/regulatory/README.md`.

## Licence and credits

Copyright 2026 Alba Intelligence Ltd. Apache-2.0, see [LICENSE](LICENSE) and
[NOTICE](NOTICE). Allium is a specification language by JUXT; Quint is by
Informal Systems; TLA+ is by Leslie Lamport. Not affiliated with any of them.

Feedback is welcome as issues, especially on the open questions.
