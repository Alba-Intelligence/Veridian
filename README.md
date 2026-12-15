# Can an institution trust a number that an AI helped write?

Formal methods applied to regulatory calculation, shown on one concrete case: the Basel capital charge for 1,000 interest rate swaps, built with Allium, Quint, Julia and Elixir.

This repository is Veridian. The first part explains the idea and walks through the worked example; the [repository guide](#repository-guide) that follows says where things are and how to run them.

## The question

Formal models applied to regulatory texts are attractive and not new ^[1976: Reflections on TAXMAN: An Experiment in Artificial Intelligence and Legal Reasoning, Harvard Law Review Vol. 90, No. 5 (Mar., 1977), pp. 837-893. https://doi.org/10.2307/1340132]. The question here is how such guarantees can be maintained all the way to production, with an agentic workflow doing much of the writing:

- How can a regulatory requirement be formalised, and shown to internal reviewers, regulators or auditors to be enforced?
- How can one make sure that the code implementing the requirement is correct, and stays correct in production?

A formal representation of the legal text is only one side. The other is the formalisation of the execution protocol, the calculation graph and the control plane. The models and the code must check each other, and the code must be able to replay traces generated from the models. The aim is to run it on a real compute grid, with the failure modes and concurrency of a production system. That last step is not done yet (see [What this does not do](#what-this-does-not-do)).

For the project description in full (the tie between specifications, models and code, what is checked and how far, the roles of the control plane and the compute plane), see [PROJECT.md](PROJECT.md); for what is proven, tested and reviewed, [ASSURANCE.md](ASSURANCE.md).

The rest of this part gives the idea (why now, what formal methods are, how the pieces connect), then follows one calculation through five layers.

## Why now: regulators are formalising, and agents can help keep up

Regulatory requirements keep getting more elaborate: more risk classes, more parameters, more reports, more precise data definitions. Regulators and supervisors are moving in the same direction as formal methods: official machine-readable taxonomies, ontologies, data point models and reporting templates with identified cells. A cell that has an identifier and a definition is a statement that can be checked, which is a natural match for specifications.

Writing a precise specification of hundreds of pages of text is tedious, the volume makes it error-prone, and few people can do it. AI agents help here, with a caveat: an agent that writes code and specifications very quickly is also wrong very quickly, and confidently. What makes it usable is the harness placed around it. Formal specifications, models that can say no, independent cross-checks and commit gates are that harness: the agent proposes, the harness disposes. Agents make formalisation affordable. Formalisation makes agent output trustworthy.

## What formal methods are

Formal methods are mathematical logic applied to software engineering (including hardware description languages).

The first hurdle is to choose the right logic for the problem. The formal verification of a communication protocol needs an understanding of time (temporal logic, implemented via state machines). Recent spectacular mathematical results use Lean, which formalises proofs of theorems (dependent type theory). Different problem, different logic, different specification language, different guarantees.

A formal language describes external _behaviour_, as distinct from _implementation_: the data, its properties, and invariants (what must remain true no matter what).

Here, Allium describes the overall behaviour of the system: what a model, an instrument, a calculation, a regulation or a report is. Once a batch is requested, it is sent for distributed calculation, which has to be synchronised, stored safely and made available. That requires extensive communication between systems, and ordering, retries and crashes decide whether it is correct. That protocol is modelled in Quint.

## From formalisation to code

Formalisation is separate from implementation: the code still has to be shown to enforce the specifications. Each interface where two sources of knowledge connect is another place where statements have to be kept in sync, so the number of interfaces is kept small. The flow is:

- Allium is drafted by agents and reviewed by the owner, as a high-level description of the system behaviour taken from the regulations, with tags that refer back to the regulation.
- Quint (the coordination protocol): contracts, transitions and invariants are generated from Allium for the main protocols. The protocol behaviour itself is written by hand, with agent help, and tied to the specification by tags.
- Quint simulates random runs and produces traces, which are replayed through the Elixir control plane. The Julia numerical code is checked by tests.
- Results are further verified against QuantLib, an independent library.

```{mermaid}
flowchart TD

  subgraph REG["`Regulation`"]
    R[MAR21 text, EBA lists]
  end

  subgraph SPEC["`**ALLIUM**
                  What must hold`"]
    S["Rules tagged reg:"]
    I["Instrument definitions"]
  end

  subgraph MOD["`**QUINT**
                 How it moves`"]
    G["Generated contracts, transitions, invariants"]
    M["Protocol models"]
  end

  subgraph DEF["`Definition of a run (_Julia_)`"]
    BD["`**Batch definition**
         book, scenarios, sensitivities`"]
    PL["`**Plan**
         dependency graph, critical path, chunks`"]
  end

  subgraph RUN["`EXECUTION`"]
    E["`**Elixir control plane**
        dispatcher`"]
    H{"`Hash of model version, as-of date and inputs already in the store?`"}
    J["`**Julia workers**
        price, value, charge`"]
    DB[("`**Calculation store**
          result per hash`")]
    A[("`**Result files**
         referenced by hash`")]
  end

  subgraph OUT["`OUTPUT`"]
    REP["Report and submission-style view"]
  end

  R -->|"drafted by agent, reviewed by owner"| S
  S --> I
  S -->|generated| G
  G --- M
  I -->|generated types| J
  I --> BD
  BD --> PL
  PL -->|"chunks, with dependencies"| E
  E --> H
  H -->|"`**YES**: memo hit, no compute`"| DB
  H -->|"`**NO**: dispatch chunk`"| J
  J -->|"result by hash"| A
  J -->|"commit when the bundle completes"| DB
  DB -->|"dependants read results"| E
  A --> REP
  DB --> REP

  M -.->|"traces replayed through the real code"| E
  S -.->|"tests, QuantLib values, printed Basel tables"| J
  S -.->|"tags checked both ways"| M
  REP -.->|"distributed run equals single-process run"| BD

  subgraph LEGEND["LEGEND"]
    direction LR
    L0[Source]
    L1[Written by developers, with agents]
    L2[Drafted by agents, reviewed by a person]
    L3[Generated]
    L4[(Data store)]
    L5{Decision}
  end

  classDef source fill:#fff,stroke:#000,stroke-dasharray: 4 3
  class L0,R source

  classDef human fill:#fde,stroke:#a36
  class L1,M,E,J,BD,PL human

  classDef agent fill:#ffe,stroke:#aa3
  class L2,S,I agent

  classDef gen fill:#eee,stroke:#888,stroke-dasharray: 4 3
  class L3,G gen
```

Solid arrows produce, dotted arrows verify.

## The case: a capital charge for 1,000 swaps

The example is deliberately small and complete. A book of 1,000 interest rate swaps (random but reproducible) is priced, its sensitivities to interest rates are computed, the Basel market risk capital charge for general interest rate risk (the delta charge of the FRTB standardised approach, chapter MAR21 of the Basel framework) is calculated, and a report is produced in the shape of a regulatory submission. Five layers follow.

### Layer 1: the Allium specification says what must hold

The rules are written in Allium, a specification language for behaviour that is designed for agents to draft and cross-check. Each rule carries the paragraph of the Basel text it comes from. Two examples, reduced: one defines the correlation between two points of a curve, the other states that the delta charge is the largest of three scenarios.

```
@invariant WithinBucketCorrelation
    -- reg: MAR21.46 MAR21.45
    -- For two tenors Tk and Tl of the same curve:
    --   rho_kl = max( exp( -3% * |Tk - Tl| / min(Tk, Tl) ), 40% )

@invariant ChargeIsLargestScenario
    -- reg: MAR21.7
    -- The delta risk charge is the largest of the three scenario
    -- results (medium, high, low). It is not negative.
```

A reviewer from risk or compliance can read this without learning a programming language. The `reg:` tags are checked: every tag must name a registered regulatory source, and for any paragraph the chain from the paragraph to the rule, the model and the test can be listed (`tools/reg-trace.sh`). The tags show where a rule comes from. They do not prove that the rule says what the regulation says: that stays a human review. The whole set of Allium specifications (some 60 files, of the order of 15,000 lines) is mechanically checked for consistency and for undefined behaviour before any commit.

### Layer 2: the Quint model says how the system moves, and can be wrong in useful ways

Rules about calculation do not say what happens when a compute host dies halfway through, or when a result is committed but the acknowledgement is lost. Those are protocol questions, modelled in Quint, a language for state machines. The models are checked mainly by simulating many random runs and probing for violations. For three small models, an exhaustive checker built on Lean (Veil) is also available as an option. One property of the model that guards the calculation store against counting a failed attempt twice:

```
// A work item is counted at most once, however often its crash write is retried.
val countedOncePerKey = counts.keys().forall(k => counts.get(k) <= 1)
```

It looks trivial. But each model also contains deliberately broken variants (mutants), written by hand, and the gate requires the simulator to find each of them violating the property. A check that cannot fail proves nothing, so every important check has a negative control. There are about a dozen such models. Traces generated from them are replayed through the real Elixir code, where they found errors that reading and unit tests had missed. In one case the replay showed that the model was too coarse and the code was right.

### Layer 3: the code is ordinary, readable and tested against the specification

The numerical code is written in Julia, on top of the JuliaActuary packages. The correlation of the specification above is computed as:

```julia
const TENOR_DECAY = 0.03        # footnote 13 of Table 2
const CORRELATION_FLOOR = 0.4   # Table 2 minimum

"""
    base_correlation(tk, tl)

The medium-scenario correlation between two tenors of the same curve:
max(exp(-3% * |Tk - Tl| / min(Tk, Tl)), 40%) (MAR21.46, footnote 13).
"""
base_correlation(tk::Real, tl::Real) =
    max(exp(-TENOR_DECAY * abs(tk - tl) / min(tk, tl)), CORRELATION_FLOOR)
```

The constants and the documentation cite the table and paragraph that define them. A test suite reproduces the correlation table printed in the Basel text from this formula. Swap pricing is tested against an independent library, QuantLib, and replicates it to better than 10 parts per billion.

### Layer 4: the calculation graph makes every number traceable

Each calculation is a node identified by a hash of the model version, the as-of date and its inputs. The same inputs give the same identity and the same result, so a result is computed once and looked up afterwards. A reviewer who asks "where does this number come from?" gets a chain of nodes, and an auditor can replay any one of them and obtain the same hash and the same chain of results.

The Elixir control plane spreads the work over Julia workers and commits the results to a database. The 1,000 swaps were run in chunks over several parallel worker processes: the report built from the distributed results is byte-for-byte identical to the one built in a single process.

### Layer 5: the report is shaped like what a supervisor expects

The report shows the sensitivities by tenor, the three scenario charges and the final charge in cells with row and column identifiers, with consistency checks between cells. It is marked as not a filing: the denominators are invented, and the supervisor's real templates for this charge are not yet mapped (the repository holds the CRR3 simplified-approach templates, not templates for sensitivities). The full output of the demonstration follows, as generated by `veridian-demo-irs` and stored in [docs/examples](docs/examples/).

#### Submission view (demonstration): DEMO ENTITY (invented), reference date 2026-12-15

_NOT A FILING. This is a demonstration layout of COREP-style templates; no EBA taxonomy version applies. The bank-wide figures are INVENTED._

- Entity: DEMO ENTITY (invented)
- Reference date: 2026-12-15
- Currency: USD
- Framework: a demonstration layout of COREP-style templates; no EBA taxonomy version applies
- Batch: IRS-OVERNIGHT-DEMO; definition hash e0bd12083e10e68ea58a570b7b1af8969dd6f9e54a05181297f6908b261a496f

##### C DEMO.01 - FRTB general interest rate risk, delta: sensitivities

| Row | 0010 Net delta (USD per unit rate) | 0020 Risk weight | 0030 Weighted sensitivity (USD per unit rate) |
|---|---|---|---|
| 0010 Tenor 0.25 years | 18,347,466 | 0.0170 | 311,907 |
| 0020 Tenor 0.5 years | 162,411,318 | 0.0170 | 2,760,992 |
| 0030 Tenor 1 years | 48,128,154 | 0.0160 | 770,050 |
| 0040 Tenor 2 years | 157,287,278 | 0.0130 | 2,044,735 |
| 0050 Tenor 3 years | 207,981,030 | 0.0120 | 2,495,772 |
| 0060 Tenor 5 years | -3,036,387,260 | 0.0110 | -33,400,260 |
| 0070 Tenor 10 years | -3,780,290,899 | 0.0110 | -41,583,200 |
| 0080 Tenor 15 years | -5,149,836,571 | 0.0110 | -56,648,202 |
| 0090 Tenor 20 years | -5,046,251,413 | 0.0110 | -55,508,766 |
| 0100 Tenor 30 years | -8,095,851,709 | 0.0110 | -89,054,369 |

##### C DEMO.02 - FRTB general interest rate risk, delta: capital requirement

| Row | 0010 K_b (USD) | 0020 S_b (USD) | 0030 Capital requirement (USD) |
|---|---|---|---|
| 0010 Medium correlation scenario (MAR21.6) | 265,776,316 | -267,811,340 | 265,776,316 |
| 0020 High correlation scenario (MAR21.6) | 269,505,452 | -267,811,340 | 269,505,452 |
| 0030 Low correlation scenario (MAR21.6) | 261,994,106 | -267,811,340 | 261,994,106 |
| 0040 Delta risk capital requirement, largest (MAR21.7) |  |  | 269,505,452 |

Published templates: cells used by the EBA risk indicators (codes of EBA list sheet 8; row and column labels not transcribed)

| Template | Row | Column | Value | Source |
|---|---|---|---|---|
| C 02.00 | 0010 | 0010 | 20,000,000,000 | INVENTED |
| C 02.00 | 0540 | 0010 | 3,368,818,152 | CRR Article 92(6)(b) EBA list sheet 8 MKR_6 |
| F 01.01 | 0380 | 0010 | 50,000,000,000 | INVENTED |
| F 01.02 | 0300 | 0010 | 50,000,000,000 | INVENTED |
| F 10.00 | 0010 | 0010 | 866,189,612 | EBA list sheet 8 MKR_16 MKR_19 |
| F 10.00 | 0010 | 0020 | 1,033,954,648 | EBA list sheet 8 MKR_16 MKR_19 |
| F 10.00 | 0020 | 0010 | 0 | EBA list sheet 8; assumed 0 no hedge |
| F 10.00 | 0020 | 0020 | 0 | EBA list sheet 8; assumed 0 no hedge |
| F 11.01 | 0010 | 0010 | 0 | EBA list sheet 8; assumed 0 no hedge |
| F 11.01 | 0010 | 0020 | 0 | EBA list sheet 8; assumed 0 no hedge |
| F 11.02 | 0010 | 0005 | 0 | EBA list sheet 8; assumed 0 no hedge |
| F 11.02 | 0010 | 0007 | 0 | EBA list sheet 8; assumed 0 no hedge |

##### Reporting checks

| Check | Result | Expression | Left | Right |
|---|---|---|---|---|
| CHK1 | PASS | C DEMO.02 r0040 c0030 = largest of r0010 to r0030 c0030 | 269,505,452 | 269,505,452 |
| CHK2 | PASS | C 02.00 r0540 c0010 = 12.5 x C DEMO.02 r0040 c0030 | 3,368,818,152 | 3,368,818,152 |
| CHK3 | PASS | C DEMO.02 r0010 c0020 = sum of C DEMO.01 c0030 (medium scenario) | -267,811,340 | -267,811,340 |
| CHK3 | PASS | C DEMO.02 r0020 c0020 = sum of C DEMO.01 c0030 (high scenario) | -267,811,340 | -267,811,340 |
| CHK3 | PASS | C DEMO.02 r0030 c0020 = sum of C DEMO.01 c0030 (low scenario) | -267,811,340 | -267,811,340 |
| CHK4 | PASS | every K_b and capital requirement (C DEMO.02 c0010 and c0030) is not negative | 261,994,106 | 0 |
| CHK5 | PASS | MKR_6 ratio is within [0, 1] | 0.1684 | [0.0000, 1.0000] |
| CHK5 | PASS | MKR_16 ratio is within [0, 1] | 0.0190 | [0.0000, 1.0000] |
| CHK5 | PASS | MKR_19 ratio is within [0, 1] | 0.0190 | [0.0000, 1.0000] |

##### Sources

- BCBS MAR21 (FRTB standardised approach, GIRR delta): MAR21.4(3) and MAR21.4(4) (weighted sensitivity, K_b and S_b), MAR21.6 and MAR21.7 (scenarios and charge), MAR21.19 (net delta), MAR21.42 (risk weights).
- Regulation (EU) No 575/2013 (CRR), Article 92(6)(b): RWEA = 12.5 x the own funds requirement.
- EBA list of risk indicators, sheet 8 (Market risk): cell references of MKR_6, MKR_16 and MKR_19 (file downloaded 2026-12-15 from the European Banking Authority).

_NOT A FILING: a demonstration view for a reader who knows COREP, not a regulatory submission._

## What the checks caught, and who caught it

Agents did a large share of the work: drafting specifications, writing tests, implementing models, and cross-checking. Three rules keep that safe. The author of a piece of work is never its auditor. Tests are written first and seen to fail. And every finding (an error caught before it reached anything that matters) is written down, with how it was found: about a hundred so far, by review, reading, tests, model checking, replay and the gates.

One example. An agent was briefed to build the report's risk indicator cells and given a summary of the supervisor's formulas. It implemented the summary faithfully, and the summary was wrong about the denominators of two indicators. Reading the code against the supervisor's published indicator list, not against a summary of it, caught the error. The lesson is now a rule: a brief quotes the formula and the data points from the source, never a paraphrase. In another instance, a gate check passed only by chance because the run it was meant to examine had produced nothing. That is why the negative controls exist: a check is trusted only once it has been seen to fail.

## What this does not do

This is not an end-to-end formally verified system. The gaps:

- **Allium to Quint is code generation, and the generators are not proven.** Contracts, transitions and invariants (and a first projection of the entity types) are generated from the specification into Quint, and the gate fails if a generated file is stale or edited by hand. Nothing proves that the generators are right, and the protocol behaviour in the models is still written by hand, tied to the specification by tags checked by name, not by meaning.
- **Quint produces simulations, not proofs.** Random runs find bugs. They do not show that the runs were exhaustive. An exhaustive checker (Veil, built on Lean) is available as an option and runs on three small models, but the main protocols are too large for it at the depth needed.
- **The Julia implementation is written by developers, with agents.** There is no automated, proven translation from the regulatory text to the code. The link is a chain of checks: tagged paragraph, specification rule, test, independent library.
- **Not yet on a real compute grid.** The distributed run uses real worker processes on one machine; the integration with a real scheduler (Slurm) has so far only been simulated. On this small book, distribution does not make anything faster either: starting a worker costs about 20 seconds, the 1,000 swaps take well under a second once warm, and the speed-up measured on 100 chunks from 1 to 4 workers was 1.08x.

Fully formal code generation from legal text is not possible today. What is possible is adding layers of provability at several points, so that a failure at any one of them is likely to be visible at another.

## What is next

More regulatory reporting templates (FRTB); more risk classes and risk measures; derivatives such as the swaption as a composed instrument; the real compute grid. The research question of most interest is how far a regulator's own formal data model (taxonomy, data points, validation rules) can be used directly as the source of the specification.

## Discussion

Code is now cheap to produce, and agents make it cheaper. What is scarce is the ability to show a regulator, an auditor or a model validator why a number is right and where it came from. A specification that reviewers can read, a model that can say no, and a gate that stops a commit are what make agent-speed development acceptable in a regulated setting.

Conversations are welcome with teams building risk, regulatory reporting or model validation platforms, and with universities teaching formal methods or quantitative finance in practice. The specifications, models and code are in this repository.

---

# Repository guide

This part says where things are and how to run the demonstration.

**Start here.** To see what the platform produces, read the example report
[docs/examples/irs-demo-report.md](docs/examples/irs-demo-report.md) and its
submission-style view [irs-demo-submission.md](docs/examples/irs-demo-submission.md).
To see why it is built this way, read `docs/guide/`. To see one regulation
paragraph traced through the whole chain, run `tools/reg-trace.sh MAR21.46`.

Design intent: `docs/design/veridian_research.md`. Decisions:
`docs/design/decisions.md` (D-nnn). Open work: `docs/design/open-tasks.md`.

## The flow, from regulation to a report

```
regulation (docs/regulatory)         MAR21, CRR, EBA lists: the sources
   -> specs/ (Allium)                the contract: entities, rules, invariants, each tagged -- reg: <id>
   -> models/ (Quint)                the transition system of protocols that can fail
   -> tools/instrument_gen           Julia types and validation generated from specs/instruments
   -> julia/ (Julia)                 pricing, sensitivities, the FRTB charge, the report
   -> tests, QuantLib golden values  golden/quantlib, julia/*/test, control_plane/test
```

What each arrow guarantees, and what it does not:

| Link | Checked by | Not proven |
|---|---|---|
| regulation -> spec | `-- reg:` tags name a registered source; `tools/reg-trace.sh` lists the chain | that a rule says what the paragraph says (human review) |
| spec -> model | tags checked both ways; contracts, transitions and invariants are generated from the spec (`models/generated/`, freshness checked by `models/generated_check.sh`) | the generators; tags are paired by name, not meaning |
| model -> code | traces from the models are replayed through the Elixir dispatcher | that the sampled traces are exhaustive (random simulation; exhaustive checking only on three small models) |
| spec -> Julia | tests, independent QuantLib values, checks against the printed Basel tables | any automatic translation from text to code |

The result is layers of checks, not a formally verified system.

The demonstration (interest rate swaps, D-129):

```
book of 1000 swaps -> batch definition + plan (VeridianBatch) -> control plane -> workers
   -> chunk results (irs:price_chunk) -> net delta -> charge (irs:charge) -> report
```

| Step | Where | Status |
|---|---|---|
| Instrument definition (fields, rules) | `specs/instruments/ois-swap.allium` -> `julia/VeridianInstruments` | built, checked by `veridian-instrument-check` |
| Pricing, GIRR delta | `julia/VeridianInstruments` | built; five QuantLib cases reproduced |
| GIRR delta charge | `specs/regulatory/11b-girr-delta-charge.allium`, `julia/VeridianFRTB` | built |
| Book, netting | `julia/VeridianIRSBook` | built |
| Batch definition, backward plan | `julia/VeridianBatch`, `docs/design/batch-dsl.md` | prototype, not connected to the scheduler |
| Distributed run | `julia/VeridianWorker`, `control_plane/test/veridian/worker/irs_distributed_test.exs` | built, needs the database; 1.08x from 1 to 4 workers at 100 chunks, because a worker's first job takes about 20 s (`docs/design/open-tasks.md`) |
| Report | `julia/VeridianReport`, `control_plane/test/veridian/worker/irs_report_test.exs` | built; the report built from the distributed results equals the single-process report byte for byte |
| Submission-style view | `specs/regulatory/19d-demo-submission-view.allium`, `julia/VeridianReport` | built; demonstration templates `C DEMO.nn`, invented denominators, not a filing; real templates for sensitivities not yet mapped |

## Run it

Everything runs inside devenv (`devenv shell -- <command>`); prefix with `nice -n 10`.

| Command | What it does |
|---|---|
| `veridian-demo-irs [n [report.md [submission.md submission.csv]]]` | the demonstration in one process (default 1000 swaps); prints the report, and writes the files when paths are given |
| `veridian-spec-check` | the full gate: Allium, traceability, models, generators, Julia (about 25 minutes) |
| `veridian-julia-test` | the Julia packages' tests |
| `veridian-instrument-check`, `veridian-frtb-check` | the instrument and FRTB parts of the above |
| `veridian-test` | the Elixir tests (needs PostgreSQL: start `devenv up` in this directory first) |
| `veridian-golden-quantlib` | regenerates the QuantLib reference values (`golden/quantlib`) |
| `tools/reg-trace.sh <id>` | follows one regulation id through spec, model and tests |

The distributed run is a control-plane test; see the entry "Distributed IRS run"
in `docs/design/open-tasks.md` for its command.

## Map

| Path | Contents |
|---|---|
| `specs/` | Allium specs by area; the generated index is [docs/spec-index.md](docs/spec-index.md) |
| `models/` | Quint models and their trace checks |
| `julia/` | Julia packages (canonical form, results, worker, instruments, FRTB, IRS book, batch, report) |
| `control_plane/` | the Elixir control plane (Ash, PostgreSQL, dispatcher, calculation store) |
| `tools/` | generators and checks (`instrument_gen`, `entity_gen`, `contract_check`, `reg-trace.sh`, `spec-index.sh`); see `tools/README.md` |
| `golden/` | reference values from independent libraries |
| `docs/guide/` | why the infrastructure is shaped this way; read these first |
| `docs/design/` | decisions, backlog, design notes, measurements |
| `docs/regulatory/` | how the regulation sources are cited (the source documents themselves are not redistributed) |
| `docs/trace/` | the registry of regulatory sources used by `tools/reg-trace.sh` |
| `docs/diagrams/` | generated diagrams of the specs and models |
| `docs/examples/` | example deliverables, generated and checked against the code (the demonstration report) |

## Conventions

- Numbering is 0-based everywhere; "none" is a named negative constant, never 0 (D-121).
- One name per concept; a keyword is the reviewer's own term, with other audiences'
  terms given once in a `Vocabulary:` block (`docs/design/spec-and-model-policy.md`).
- Every spec check reports zero diagnostics of any severity (D-109).
- A convention that can break silently is enforced by a check with a negative control.
