# Structure in Allium, behaviour in Quint: single sourcing and the assurance chain (D-127)

Status: decided by the owner on 2026-12-13 (parts 0 to 7 below); open items
listed in section 6. Nothing here is built yet (superseded by the amendment of
2026-12-13: the structure generator exists as a spike, section 11.2). Supplements
D-055 and D-087; amends D-032 (section 3, part 4). The decision log entry to paste
is in section 9.

**Amended 2026-12-13 (after D-128): contract against implementation, section 11.**
The single-sourcing principle now reads: structure and contracts (what must hold)
in Allium; transition system (how a protocol moves) in Quint; behaviour code
hand-written. Earlier wording that the amendment replaces is kept and marked
"superseded by the amendment of 2026-12-13"; where section 11 differs from the
text before it, section 11 governs.

Vocabulary:

| Term | Reviewer | Meaning here |
|---|---|---|
| structure | engineering, domain | entities, their fields, status values (enums), relations between entities, and the vocabulary that names them |
| behaviour | engineering | actions, their guards and effects, interleavings, fault rules, safety and progress properties (superseded by the amendment of 2026-12-13 for guards, effects and safety properties: what must hold is the contract, in Allium; how a protocol moves is the transition system, in Quint; see those two rows) |
| contract | engineering, audit, domain | what must hold, stated in Allium: the `requires` and `ensures` clauses of each rule, the invariants, the allowed status transitions and the entity structure; compiled into checks on the model and on the code (section 11) |
| transition system | engineering | the Quint model's state, actions, interleavings and faults: how a protocol moves from state to state (section 11) |
| rule contract | engineering, domain | the `requires` clauses (precondition) and `ensures` clauses (postcondition) of one Allium rule, compiled into a pre-check and a post-check |
| status transition graph | engineering, domain | the status values of an Allium entity and the allowed changes between them; a directed graph whose edges are the transitions the rules permit |
| expression compiler | engineering | the planned translator from Allium expressions (the fragment the specs use) to Quint and to Elixir predicates; one front end, two back ends |
| trusted base (adapter) | engineering, audit | the hand-written code a check relies on without checking it: per spec, the adapter that maps the code's state to the Allium entities and each rule to a function call; reviewed, not proven |
| refinement check | engineering | a check that every behaviour of the more detailed description (the Quint model, or the code) satisfies the more abstract one (the Allium contract) |
| single source of truth | engineering | each fact is written in exactly one file; every other copy is generated from it and checked for staleness |
| projection (of an entity) | engineering | the Quint type derived from an Allium entity: ids as bounded integers, fields the protocol does not read dropped, by a declared mapping |
| model | engineering | a Quint state machine in `models/` (policy section 1) |
| spec | all | an Allium file in `specs/` |
| obligation | engineering | one test obligation produced by `allium plan` (one per `requires` clause and per rule, policy section 10) |
| conformance evidence | engineering, audit | tests that show the Elixir or Julia code follows a model or spec on the cases run; not a proof |
| trace replay | engineering | model trace driven through the real code by an adapter (policy section 7) |
| trace validation | engineering | the reverse of replay: events recorded from a real run are checked against the model's step relation |
| runtime monitor | engineering | a model invariant evaluated as an assertion over the projected real state during a test run |
| golden vector | quant, engineering | a frozen input with its expected output from an independent implementation |
| bump-and-reprice | quant | a sensitivity computed as the change in value under a prescribed shift of one risk factor (finite difference) |
| automatic differentiation (AD) | quant, engineering | derivatives computed by the program transformation of the pricing code (forward or reverse mode) |
| complex-step derivative | quant | f'(x) ≈ Im f(x + ih)/h; no subtractive cancellation |
| exhaustive check | engineering | every reachable state of a bounded instance visited (TLC, Apalache, Veil), as opposed to random simulation |
| inductive invariant | engineering | an invariant that holds initially and is preserved by every step; proves safety for all depths of the instance |
| canonical encoding | engineering | one byte string per value, so equal values hash equal across implementations |

Evidence markers used on every claim:
[verified in repo] read in this worktree on 2026-12-13;
[verified on installed tool] seen in the `--help` of the installed binary (Quint 0.33.1, allium-cli 3.7.2), not run on a model;
[from the discussion, unverified] stated in the 2026-12-13 discussion, not checked here;
[opinion] judgement of the author of this document (the project advisor).

## 0. Goal

The owner wants to start from a regulatory reporting text (FRTB and related) and
obtain formal guarantees that the infrastructure delivers it, including that
the formulas are implemented faithfully, and wants AD for better sensitivities.
Their concerns, stated in the discussion: Allium is not formal and has no
connection to Quint; the code is not verified and nothing links code to spec.
They do not expect generated code; they do want generated test cases that the
code must meet.

This document records what was decided, why, what was set aside and when to
look again.

## 1. Facts established

### 1.0 What each tool is and is not

| Tool | What it is | What it checks | What it does not do |
|---|---|---|---|
| Allium (`allium` CLI 3.7.2) | behavioural spec language in domain terms; entities, rules with `requires`/effects, invariants, open questions | `check`: well-formedness (structure, names, types). `analyse`: data flow, reachability, deadlock and conflict detection [verified on installed tool: help text]. `plan`: test obligations. `model`: entities as JSON | no execution, no state exploration, no semantics shared with Quint; `analyse` is not used in the gate today [verified in repo: policy section 4 lists `allium check` only] |
| Quint 0.33.1 | executable state machine language | `run`: random simulation (backends `rust` default, `typescript`), `--invariants`, `--witnesses`, `--seed`, `--mbt` (experimental) [verified on installed tool]; `test`: scenarios; `verify`: backends `apalache` (default) and `tlc`, `--inductive-invariant` [verified on installed tool]; `compile --target tlaplus` or `json` [verified on installed tool] | a model is not the code; nothing in Quint reads Elixir or Julia |
| Veil (Lean 4 via Quint's Lean route) | exhaustive checking of a Quint model from Lean, opt-in (`VERIDIAN_VEIL=1`) | 3 models translate and are checked exhaustively on their instances: `shared_inputs`, `release_impact`, `scenario_register` [verified in repo: `veil-spike.md`, D-125] | not in the installed Quint 0.33.1 `--backend` choices; built from a pinned Quint source by `nix/veil.nix` [verified in repo and on installed tool]; refuses most protocol models as written (section 1.2) |
| ExUnit replay, StreamData, golden vectors | conformance evidence for the code | replay of model traces, properties, frozen numbers | proofs |

None of these verifies the Elixir or Julia code. [verified in repo: policy section 5, 7]

### 1.1 Repository

- Specs: 13 groups under `specs/` (`access`, `batch`, `calculation`, `compute`,
  `config`, `console`, `data`, `market`, `model-risk`, `operations`,
  `regulatory`, `risk`, `valuation`), 58 `.allium` files, 46 of them declaring
  entities or values, 97 lines matching `(external )?(entity|value) Name`.
  [verified in repo] The discussion said 14 groups and 96 declarations; the
  difference is a count, not a substance (the regex may count differently).
- Models: 15 `.qnt` files in `models/calculation`, `compute`, `config`, `risk`,
  about 11 distinct protocols (instance and scenario files excluded), plus
  `models/entities.qnt` (83 lines: id aliases, the `Life` enum, universe
  builders, sentinels, counting rules). [verified in repo] Policy section 1's
  table lists 6 models with a file name; `host_supply`, `release_impact`,
  `pnl_explain`, `scenario_register` and `ephemeral_tier` exist but are not in
  that table. [verified in repo]
- Status enums are defined inside each model, with abbreviated names (for
  example `type AState`, `type Pres`, `type LSt` in `host_supply.qnt`), not in
  `entities.qnt`. [verified in repo]
- Correspondence: name-only tags `-- model:` / `// spec:`, checked both ways by
  `models/trace_check.sh`; it does not compare meaning (policy section 3).
  [verified in repo]
- Gate: `devenv shell -- veridian-spec-check`; models by random simulation,
  20000 runs of up to 60 steps per property; small instances (5 calculation
  nodes, 2 workers, bundle size 2). [verified in repo: policy section 5,
  `veil-spike.md`]
- Exhaustive checking, as recorded:
  - Apalache: tried once on `bundled_dispatch` at depth 10, stopped after
    13 minutes at state 8 [verified in repo: `models/README.md`]. Apalache is
    now packaged in `nix/apalache.nix` (D-125) [verified in repo]. Policy
    section 5 still says "Apalache is not packaged in nixpkgs" and section 8
    gap 1 says "`quint verify` is not usable": both are out of date with
    respect to D-125 and `veil-spike.md`. [verified in repo]
  - Veil: see 1.0; `calc_store_fence`, `release_gate` and `ephemeral_tier`
    stopped at a 20-minute cap; `host_supply` and `bundled_dispatch` refused
    (assignments reading other state through a helper definition);
    `calc_graph_instances` ran 29 minutes and 9.8 GB without finishing;
    `pnl_explain` elaboration error. [verified in repo: `veil-spike.md`]
  - TLC backend and `--inductive-invariant`: never tried here. [verified in
    repo: no mention in `models/README.md`, `veil-spike.md` or the policy]
  - `dispatch_calc_store`: not in either Veil survey. [verified in repo]
- Conformance today [verified in repo]:
  - replay tests in `control_plane/test/veridian/` for `bundled_dispatch`
    (`dispatch_replay_test`), `calc_graph` (`graph_replay_test`),
    `dispatch_calc_store`, `calc_store_fence`, `host_supply`, and the
    dispatcher and calculation store (`dispatcher_replay_test`,
    `calc_store_replay_test`); committed trace fixtures for four models, with
    mutant fixtures for `bundled_dispatch`, `dispatch_calc_store` and
    `host_supply`. The discussion said "about 3 to 4 protocols"; 5 models
    have a replay test.
  - BEAM call-graph architecture test (policy section 9).
  - QuantLib golden vectors (`golden/quantlib/`); canonical form vectors
    (`content_id_interop_test`, `result_id_interop_test`; D-075: 46 frozen
    vectors from an independent Python implementation).
  - weed and propagate on spec 02b (D-126): weed 22 constructs, 6 aligned, 15
    diverging, 1 unverifiable; propagate 43 obligations, 18 covered, 10
    partial, 15 not; 2 generated tests (2 `# obligation:` lines in
    `control_plane/test`); `allium model` returned no entities for 02b. The
    reports are LLM-produced hypotheses.
  - StreamData `~> 1.4` is a dependency of `control_plane`. [verified in repo]
- Canonical encoding exists already: `VeridianCanonical`, scheme `sha256_v1`,
  tagged and length-prefixed, fields sorted by name bytes, frozen (D-075);
  every hash names its scheme (D-041). [verified in repo] It is not
  deterministic CBOR nor JCS; open item 1 below must start from it.
- Sensitivities: D-032 "prescribed shocks and bumps are separate memoized
  graph nodes; automatic differentiation only inside calibration"; D-046
  "regulatory sensitivities always come from the bumped graph nodes"; spec 11
  header: "MAR21.19-21.25: 1 bp absolute for rates and spreads, 1% relative for
  equity and FX". [verified in repo] The primary text was not checked:
  `docs/regulatory/` holds the EU texts (CRR, CRR3 as PDFs, plus extracts) but
  no BCBS MAR21 text, and no PDF reader is installed here.
  [verified in repo] No Julia package in `julia/` depends on ForwardDiff,
  Enzyme, Zygote or IntervalArithmetic. [verified in repo]

### 1.2 Outside the repository

- julia-in-lean (github.com/MilesCranmer/julia-in-lean, Apache-2.0): hand-written
  Lean 4 models, one per Julia Base function, not a formalisation of Julia
  semantics; proofs are about the models only; the value came from stating
  properties and differential testing against real Julia (about 400 bugs
  found, 75 to 107 filed, counts not reconcilable); about USD 5,000 of API
  cost; 128 of 130 first-pass proofs withdrawn as hollow; memory-safety phase
  unfinished; Lean 4.34.1 without Mathlib. [from the discussion, unverified:
  read by a subagent on 2026-12-13]
- Lean `Float` is opaque and Lean has no mature IEEE-754 theory comparable to
  Coq's Flocq. [opinion, unverified]
- Lean 4.35.0 is in the project toolchain through Veil; the Veil dependency set
  does not include Mathlib. [verified in repo: `veil-spike.md` pin table]

## 2. Coverage map

| Concern | Quint models | Allium specs | Neither today |
|---|---|---|---|
| distributed protocols (dispatch, calculation store fencing, host supply, graph completion, shared inputs, release gate) | authoritative (D-055) | domain description, tagged | liveness and fairness: progress is shown by witnesses, not checked under fairness |
| everything else: access, data classes, regulatory mappings, governance, operations, linear workflows | none (policy section 1: "a model checker finds little") | contract; weed and propagate | governance and authorisation rules that exist only as prose (no checker reads them) |
| overlap | tagged constructs; names compared only | | meaning of a tagged pair (review item) |
| keys and hashes | ids as `int` | id fields | canonical form agreement Elixir to Julia beyond the interop vectors |
| numerics | none | formulas cited, not executable | numerics beyond golden points; floating-point error; AD |
| time, versioning, retention | time abstracted (`dispatch_calc_store`: "not covered: time, priorities, recycling") | rules in prose | checked nowhere |

## 3. Decisions (2026-12-13, owner)

Parts are numbered from 0 (D-121). The discussion called them D1 to D8; part
*n* is the discussion's D*n+1*.

**Part 0. Keep both Allium and Quint.** Allium is not replaced by Quint and
not everything moves into Quint. Reasons: Alternative 0 and 1 in section 4.

**Part 1. Single-sourcing principle.**
- Structure (entities, fields, status enums, relations, vocabulary) is
  defined once, in Allium. A Quint type module is generated from it,
  regenerated and diffed in the gate. Allium to Quint is the mechanical
  direction.
- Behaviour (actions, interleavings, fault rules, safety and progress
  properties) is defined once, in Quint, where a model exists. Allium refers to
  it by `-- model:` tags and a short domain paragraph, and may carry a generated
  summary. Rules no model covers stay in Allium, tested through propagate
  obligations. (Superseded by the amendment of 2026-12-13, section 11: the
  `requires`, `ensures`, invariants and status transitions stay in Allium as the
  contract; Quint defines the transition system; only the explanatory prose of
  the Allium rules shrinks.)
- The Quint types are a projection of the Allium entities: bounded int ids,
  fields irrelevant to the protocol dropped, aliases that erase (as
  `entities.qnt` does today). So the generator needs a declared mapping per
  entity (kept, renamed, dropped, with a reason) and a check, with a negative
  control, that no field is dropped without a declared line.

Why: duplication of the same fact in two languages is where the two drift
(weed found 15 divergences on one spec); one direction of generation removes
one class of drift without asking reviewers to read Quint. [opinion]

**Part 2. Workflow.**
0. Draft the concepts in Allium, in reviewer vocabulary.
1. Decide whether a protocol needs a model (policy section 1).
2. For a protocol: generate its Quint types from the Allium entities, then
   write actions and invariants in Quint.
3. Shrink the Allium rule text for that protocol to a domain paragraph plus
   model pointers (subject to open item 4). (Superseded by the amendment of
   2026-12-13: shrink only the explanatory prose; `requires`, `ensures`,
   invariants and transitions stay, section 11.)

Concepts are not encoded in Quint when nothing is checked about them: a Quint
type module of a property-free concept only type-checks and imposes a
vocabulary the domain reviewers do not read.

**Part 3. Alloy 6 is set aside for now.** Owner: "set Alloy6 for the moment.
You may revisit later." Alternative 3.

**Part 4. Sensitivities: reporting on bump-and-reprice, AD maintained
alongside.** Reported sensitivities stay the regulation-prescribed
bump-and-reprice numbers (spec 11 cites MAR21.19-21.25: 1 bp absolute for rates
and spreads, 1% relative for equity and FX; to be checked against the primary
text, see 1.1). AD is an internal alternative that must reconcile with the
prescribed numbers within a stated tolerance. Owner: "we need to maintain
both". This amends D-032 ("automatic differentiation only inside
calibration"): AD may now run on pricing, for reconciliation and internal use,
never as the reported figure.

Reconciliation needs its own spec, stating the tolerance and the list of
non-differentiable cases (branches, max and min, floors, bucket assignment,
discrete schedules). AD checks:

| Check | What it catches |
|---|---|
| forward mode (ForwardDiff.jl) against reverse mode (Enzyme.jl or Zygote.jl) by ⟨Jv, w⟩ = ⟨v, Jᵀw⟩ for random v, w | a wrong adjoint |
| against complex-step and high-precision (BigFloat) finite differences | AD bugs and cancellation in the bumps |
| against analytic Greeks where they exist (Black-Scholes-Merton) | both |
| sum of first-order sensitivities against the PV change under a parallel bump | missing risk factors |

**Part 5. What the formal guarantee is.** The guarantee is a checked model
plus conformance evidence for the code, never a proof of the Elixir or Julia
code. The assurance chain:

| Link | Means | Strength |
|---|---|---|
| regulatory clause to requirement | reg-trace tags; regulator worked examples as vectors | traceability and review |
| requirement to distributed protocol | Quint model, exhaustive on small instances (TLC, inductive invariant, Veil where it fits) | proof on the model, for the instance |
| model to Elixir code | trace replay, trace validation, runtime monitors | conformance evidence |
| requirement to formula | pure, readable reference implementation in BigFloat or Rational written from the regulatory text; optimised code differentially tested against it | high-precision evidence |
| formula to floating-point code | interval or BigFloat error bounds | bounded error, on the inputs run |
| code to AD derivatives | consistency identities, finite differences (part 4) | strong evidence |

**Part 6. Tests the code must meet, generated from three sources.**
- Quint traces and witnesses: `quint run --mbt`, targeted witnesses for rare
  states, replayed by the existing adapters.
- Allium obligations: `allium plan` turned into StreamData properties with
  boundary-biased generators (empty and one-element sets, equal timestamps,
  maximum retries, the named "none" constant), each test carrying
  `# obligation: <id>`; obligation coverage becomes a gate.
- Runtime monitors: the Quint invariants evaluated as assertions over the
  projected real state in every integration, property and chaos test. This is
  the largest gain identified for the code-to-spec gap. [opinion]

Plus trace validation (record event traces from real runs, check the model's
step relation accepts them: catches behaviour of the code that the model
forbids, which replay cannot), and a semantic tag check: every tagged Allium
invariant maps to a Quint `val` or carries an explicit waiver, with a negative
control. (Superseded in part by the amendment of 2026-12-13: the Allium
invariants are to be compiled into Quint `val`s, ladder step 4, replacing the
hand-copied duplicates; the waiver list moves into the coverage gate of the
code-side checks, section 11.3.)

**Part 7. Lean.** Not for floating-point code. Possibly one optional Lean file
proving FRTB aggregation well-defined over the reals (sign of the square-root
argument, positive semi-definiteness of the correlation matrices, floor
behaviour) as an audit artefact, done last and only if the owner wants one.
Note: it would need Mathlib (reals, square roots, matrices), which the Veil
toolchain does not bring. [verified in repo for the toolchain; the Mathlib need
is opinion]

## 4. Alternatives set aside

Numbered from 0; the discussion's A*n* is alternative *n−1*.

### Alternative 0: replace Allium by Quint entirely (discussion A1)

- **What.** One language: every spec becomes a Quint module.
- **Why set aside.**
  - Allium is the reviewer-facing contract: the only form in which reviewers
    who do not read Quint see a protocol (policy section 2), and the
    vocabulary rule (section 0.1) is built around those reviewers. [verified
    in repo]
  - Most of the system is not a state machine: access, data classes,
    regulatory mappings, governance, operations, linear workflows where "a
    model checker finds little" (policy section 1). [verified in repo]
  - Allium admits open questions and deliberate incompleteness; a Quint model
    must be total to run. [opinion, from the language designs]
  - The toolchain hangs off Allium: `allium check`, reg-trace, weed,
    propagate, diagrams (D-110). [verified in repo]
  - The project rules mandate Allium for all specs (D-055). [verified in repo]
  - The cost of keeping both is duplication on the modelled protocols (about
    11); part 1 addresses it.
- **Reopen if** reviewers of the protocol specs read Quint directly and the
  non-protocol specs shrink to a size where a second language costs more than
  it gives; or Allium development stops.

### Alternative 1: define all concepts in Quint first, even with nothing to prove (A2)

- **What.** Every entity gets a Quint type before or instead of its Allium form.
- **Why set aside.** Type-checking only, no property checked; pushes names
  toward engineering vocabulary away from the reviewers (section 0.1); Allium
  would still need the concepts, so it duplicates rather than removes.
  [opinion]
- **Reopen if** a checker appears that checks something useful about
  property-free types (for example, cross-language schema agreement driven
  from Quint).

### Alternative 2: structure in Quint, Allium generated from it (A3)

- **What.** The reverse of part 1.
- **Why set aside.** Quint carries no descriptions, no `Vocabulary:` entries,
  no open questions, so generated Allium would lose them; the direction is
  lossy; Allium cannot import Quint. [opinion; the import limit is from the
  discussion, unverified]
- **Reopen if** Allium gains an import of external type definitions and Quint
  gains documentation attributes that round-trip.

### Alternative 3: Alloy 6 (A4)

- **What.** A relational language with joins and transitive closure,
  SAT-based bounded checking and counterexample visualisation; Alloy 6 added
  mutable state and temporal operators with bounded temporal checking.
  [from the discussion, unverified: general knowledge, not tested here;
  packaging in Nix unknown]
- **Strengths.** Structural invariants over relations (nobody approves their
  own change, exactly one owner, an acyclic graph); maps almost one-to-one from
  Allium entities. [opinion]
- **Why set aside.** No simulation, trace generation or replay path, so the
  conformance chain of part 6 would not carry over; bounded; weak on numbers
  and strings; a third toolchain and vocabulary, which is the duplication the
  owner raised. Set aside for protocols in D-087 and still. Owner, 2026-12-13:
  "set Alloy6 for the moment. You may revisit later."
- **Note.** D-087's stated reason ("does not cover concurrency and failure")
  is inaccurate for Alloy 6, as `open-tasks.md` ("Alloy 6 trial on separation
  of duties", 2026-11-28) already records; the reason that stands is
  duplication with Quint, not expressiveness. [verified in repo]
- **Reopen by** the pilot already scoped in `open-tasks.md`: exactly one
  structural or governance spec (separation of duties across specs 04, 04b
  and the approval rules of 05, 06b, 13, 21, 29b, 30b, or data classes, or a
  regulatory mapping), a few real structural invariants, the Alloy generated
  from the Allium entities. Adopt only if it finds something that
  `allium check`, `allium analyse` and the tests miss (the three open design
  questions listed there are a ready test); otherwise drop it and record the
  result.

### Alternative 4: other protocol languages: TLA+ (TLC, Apalache), P, FizzBee (A5)

Assessed in D-087 (policy section 8), not re-derived: TLA+ adds no semantics
over Quint, which compiles to it; P is the strongest rival but a second
toolchain for the same role; FizzBee is younger with no gain. Note: TLC is
reachable from Quint itself (`quint verify --backend tlc`, `quint compile
--target tlaplus`) [verified on installed tool], so using TLC does not require
adopting TLA+ as a language. **Reopen** under D-087's triggers.

### Alternative 5: Lean 4 for the Julia numerics, julia-in-lean style (A6)

- **What.** Lean models of the Julia pricing and aggregation functions with
  proofs about them; or Lean as a general third spec language.
- **Why set aside.** The proofs would be about hand-written models, not about
  the Julia code (as in julia-in-lean, whose value came from differential
  testing, not the proofs) [from the discussion, unverified]; floating point
  has no mature theory in Lean [opinion, unverified]; the cost observed there
  (USD 5,000, 128 of 130 proofs hollow) is high for the evidence obtained
  [from the discussion, unverified]. Differential testing against a
  high-precision reference (part 5) gets the same benefit without Lean.
  [opinion]
- **Kept:** the optional FRTB aggregation file of part 7.
- **Reopen if** a maintained IEEE-754 library for Lean 4 appears, or a
  regulator or auditor asks for machine-checked proofs of a formula.

### Alternative 6: smaller items set aside (A7)

| Item | Why set aside | Reopen if |
|---|---|---|
| protobuf for anything hashed | its encoding is not canonical across implementations [opinion; from protobuf's own documentation as recalled, unverified]; `VeridianCanonical` already exists (D-075) | never for hashed data; fine as transport |
| a contracts library everywhere (pre/postconditions in Elixir) | runtime monitors from the models (part 6) give the checks that matter with one source; scattered contracts would be a third statement of the rules [opinion] | monitors prove too coarse (superseded in part by the amendment of 2026-12-13: Elixir pre- and post-checks are now planned, compiled from the Allium rule contracts and run in property tests, so they are not a third hand-written statement; a hand-written contracts library in production code stays set aside, section 11.3) |
| formalising Julia semantics | research-scale; no one has it [opinion] | a maintained formal semantics appears |
| counting weed findings as verification evidence | weed reports are LLM-produced hypotheses (policy section 10) | never as evidence; they remain leads |
| more Quint models before exhaustive checks exist on the core ones | simulation only on the core models; adding models adds gate time (78% of the gate is `quint run`, `veil-spike.md`) without stronger evidence [verified in repo for the figure] | open item 0 settles exhaustive checking |

### Alternative 7: AD as the reported number (A8)

- **What.** Report AD sensitivities instead of bump-and-reprice.
- **Why set aside.** The regulation prescribes the shift (spec 11's citation,
  to be checked against the primary text); the difference between a bump and
  a derivative is second order in the bump size for smooth payoffs and can be
  large near kinks and barriers; a reported number that differs from the
  prescribed method is a finding for the supervisor. [opinion, with the
  prescription to be verified]
- **Reopen if** a regulation or a supervisor accepts AD sensitivities, or the
  primary text turns out not to prescribe the shift method.

### Alternative 8: verified languages or code extraction (A9)

- **What.** Dafny, F*, Lean extraction, to prove the Elixir and Julia code.
- **Why set aside.** Unrealistic at this scale and with this team; the owner
  does not expect generated code. [opinion; owner's statement from the
  discussion]
- **Reopen if** a small, pure, stable kernel (the canonical encoding is the
  candidate) needs a proof for an audit.

## 5. Staged plan

Order matters: each stage gives evidence the next one uses. Stages are numbered
from 0.

| Stage | Work | Done when |
|---|---|---|
| 0 | Close the 02b obligation gap: StreamData properties for the 15 uncovered obligations, `# obligation:` on each; obligation coverage as a gate step with a negative control | coverage reported by the gate; a removed tag fails it |
| 1 | Canonical key encoding: decide whether `VeridianCanonical` `sha256_v1` stays the scheme or a standard one (deterministic CBOR, RFC 8949 section 4.2; JCS, RFC 8785) is added as a new scheme (D-041); cross-language hash vectors from the existing interop tests | Elixir and Julia agree on every vector, with a negative control |
| 2 | Exhaustive-checking spike: TLC and `--inductive-invariant` on `calc_store_fence` and `dispatch_calc_store`, smaller instances if needed; compare with Veil's results | policy sections 5 and 8 rewritten from measured results |
| 3 | Trace validation and runtime monitors, first on `dispatch_calc_store` | a monitor fails on a planted mutant in the code |
| 4 | Numerical robustness: BigFloat reference for one formula chain, IntervalArithmetic.jl bounds, metamorphic properties; then the AD reconciliation spec (part 4) | reference and optimised code agree within a stated tolerance |
| 5 | Optional Lean file on FRTB aggregation (part 7) | only if the owner asks |
| spikes, after stage 0 | Structure generator (part 1) on spec 02b's entities; Allium-to-Quint translation of the state-machine fragment (open item 3) on 02b | each spike reports what translated, what did not, and the cost |

## 6. Open items (not decided)

Numbered from 0; the discussion's (a) to (g). Status after the owner's answers
of 2026-12-13 (D-128, and section 10 below); the text of each item is unchanged.


0. Whether policy sections 5 and 8 ("exhaustive checking unusable") are out of
   date: partly answered already (Veil on 3 models, D-125); TLC and inductive
   invariants untried; settle by stage 2. **Still open.** The run cut-off and
   resume model (D-128 Q8) is written after the stage 2 spike.
1. Canonical key encoding and cross-language vectors (stage 1). Protobuf
   excluded for hashed data. **Partly answered** (D-128 Q7): keep `sha256_v1`,
   add no CBOR or JCS scheme. Exact input types for kinds that lose information
   under the 6-decimal rate rounding are still open: a NEW task.
2. A per-spec "covered by nothing" list: constructs with no model tag, no
   obligation test and no golden vector. **Still open** (not covered by D-128).
3. Allium-to-Quint translation of rule guards and effects, beyond types. No
   mature translator is known; only a spike will tell. **Still open** (D-128
   Q1 covers structure only). (Restated by the amendment of 2026-12-13: the
   rule guards and effects are not translated into Quint actions; their
   contracts are compiled into checks on the Quint actions, ladder steps 2 to 4,
   section 11.2. Not built; needs a de-risking spike.)
4. Whether the Allium text of protocol specs can shrink: depends on who reviews
   protocol specs. If they accept Quint plus a short domain paragraph, the
   duplicated Allium text goes. **Still open**: D-128 Q2 is an experiment on
   `calc_store_fence`, not yet run. Stub rules stay (D-128 Q3). (Superseded by
   the amendment of 2026-12-13: shrinking now means the explanatory prose only;
   `requires`, `ensures`, invariants and transitions stay, because they are the
   contract that gets compiled. The D-128 Q2 experiment shrinks prose only.)
5. Mutation testing for Elixir: tool maturity uncertain. **Still open** (not
   covered by D-128).
6. Numerical robustness methods (IntervalArithmetic.jl, BigFloat differential
   runs, metamorphic properties): stage 4 chooses. **Still open.** The AD
   defaults of D-128 Q11 (part 4) are a separate item.

## 7. Risks, and what would reverse a decision

| Risk | Effect | Reverses or changes |
|---|---|---|
| `allium model` keeps returning no entities (it did for 02b) | the structure generator has no input but `allium parse` | part 1 needs a parser-based generator or is delayed; if neither works, part 1 is reopened |
| generated Quint types rename the model enums (`AState`, `Pres`, `LSt`) | ITF traces carry variant names: trace fixtures, adapters and pinned seeds (D-125) change | migration cost; plan it per model, not all at once |
| the projection drops a field that matters to the protocol | a model proves a property of a system that differs from the spec | the dropped-field check with its negative control is mandatory, not optional |
| Veil, TLC and Apalache all fail on the core models at useful sizes | the "proof on the model" link of part 5 stays simulation evidence | part 5's table is restated as evidence; alternative 4 reconsidered |
| runtime monitors are too slow or the projection too costly | part 6's largest gain is lost | fall back to monitors in integration tests only |
| primary text does not prescribe 1 bp / 1% as spec 11 states | part 4's reasons change | reconsider alternative 7 |
| reviewers will not read a Quint pointer instead of Allium rule text | protocol specs keep both texts | open item 4 answered "no"; duplication stays, checked by tags (superseded by the amendment of 2026-12-13: the rule contracts stay in Allium in any case, so reviewers keep reading them; the risk now concerns the explanatory prose only) |
| the expression compiler cannot translate the Allium fragment the specs use (amendment of 2026-12-13) | ladder steps 2 to 4 and code-side check 2 stay unbuilt; consistency stays name-based | alternative A of section 11.4 comes back |
| a bug in the expression compiler makes a check pass that should fail (amendment of 2026-12-13) | false assurance on model and code at once | negative controls are mandatory: a deliberately wrong spec or model must fail the check |

## 8. How to revisit

- Read section 1 again first: every fact there has an evidence marker; re-check
  the [from the discussion, unverified] ones before relying on them.
- Each alternative states its reopening condition. When one is met, write a
  new decision entry that supersedes the relevant part of D-127; never edit
  this record in place except to add a pointer to the superseding entry.
- Stage 2 is expected to change policy sections 5 and 8; that change is its
  own decision entry and cites this document.
- The policy (`spec-and-model-policy.md`) is not changed by this document.
  After the owner confirms, sections 1 (stale model table), 5, 6 (workflow of
  part 2) and 8 need updating; listed here so they are not forgotten.
  (Superseded: policy section 11 was added for D-127, and the amendment of
  2026-12-13 rewrote it.)
- The amendment of 2026-12-13 (section 11) was made in place, on the owner's
  instruction ("Modify D127"), instead of a new decision entry: no text was
  deleted, superseded wording carries a pointer, and the D-127 and D-128 rows
  carry an "Amended 2026-12-13" sentence.

## 9. Decision entry to paste into `docs/design/decisions.md`

```
| D-127 | 2026-12-13 | accepted (user, in discussion: "set Alloy6 for the moment. You may revisit later."; "we need to maintain both") | **Structure in Allium, behaviour in Quint; the assurance chain.** (0) Keep Allium and Quint; neither replaces the other. (1) Structure (entities, fields, status enums, relations, vocabulary) is defined once in Allium; a Quint type module is generated from it as a declared projection (bounded int ids, dropped fields listed with a reason, a check with a negative control that nothing is dropped silently), regenerated and diffed in the gate. Behaviour (actions, interleavings, faults, safety and progress) is defined once in Quint where a model exists; Allium points to it (`-- model:` tags, a domain paragraph). Rules no model covers stay Allium, tested through propagate obligations. (2) Workflow: Allium first; decide if a model is needed (policy section 1); generate types, write actions and invariants in Quint; shrink the Allium rule text to a paragraph and pointers. Nothing goes into Quint that has no property to check. (3) Alloy 6 set aside for now; the pilot in `open-tasks.md` is the way back. (4) Reported sensitivities stay bump-and-reprice as prescribed (spec 11: MAR21.19-21.25, to be checked against the primary text); AD is maintained as an internal alternative reconciled within a stated tolerance, in its own spec listing the non-differentiable cases; amends D-032 (AD no longer only inside calibration). (5) The guarantee is a checked model plus conformance evidence, never a proof of the Elixir or Julia code. (6) Generated tests: Quint traces and witnesses, Allium obligations as StreamData properties with `# obligation:` tags and a coverage gate, runtime monitors of the model invariants; plus trace validation and a semantic tag check with a waiver list. (7) No Lean for floating-point code; an optional Lean file on FRTB aggregation over the reals, last, if wanted. Alternatives, reasons and reopening conditions, open items (exhaustive checking spike, canonical encoding, covered-by-nothing list, rule translation, shrinking protocol text, Elixir mutation testing, numerical robustness) and the staged plan: `docs/design/structure-and-behaviour-single-sourcing.md`. Supplements D-055, D-087. Nothing built yet. |
```

This block is the original text of 2026-12-13. The row in `decisions.md` carries
the amendment sentence of section 11.6.

## 10. Addendum 2026-12-13 (D-128)

The owner answered the open questions of D-127 on 2026-12-13.
The record is D-128 in `decisions.md`. The text above is not rewritten; where
this addendum differs from it, this addendum governs.

- Part 1, structure: the generator's input is the Allium structure data
  (`allium model` JSON), not the Quint projection (the spike on spec 02 dropped
  36 of 45 fields). Outputs: Quint types, Elixir types or an Ash check, Julia
  structs with JSON schema, status transition tables. Check mode first (compare
  the Allium structure with the Ash and Julia types); generation later.
- Part 1, behaviour: no Quint-to-source generator. Behaviour code stays
  hand-written, guarded by replay, obligation tests and planned runtime
  monitors. The projection mapping and its negative control remain mandatory
  for the Quint types.
- D-018 (Julia owns instrument types) and D-080 (Ash owns schema) are amended
  by a later entry, PENDING. Generating Ash resources needs its own decision.
- Part 2, step 3 and open item 4: Allium stub rules stay for transitions only
  Quint defines (one line each, with the `-- model:` tag). Shrinking protocol
  prose is decided by the experiment on `calc_store_fence` (D-128 Q2).
  (Superseded by the amendment of 2026-12-13: the stub stays and is now an
  executable contract, so it keeps its `requires` and `ensures` and is no longer
  limited to one line; the experiment shrinks explanatory prose only.)
- Part 4: the AD defaults of D-128 Q11 (autodiff for desk sensitivities and
  calibration Jacobians; mismatch keeps the prescribed bump and raises an
  alert; tolerance the larger of 0.01 percent or 0.01 in reporting currency per
  risk class, an assistant proposal and NOT a regulatory figure; an "autodiff not
  eligible" flag per calculation node; central difference stays the default, D-039) go into
  the reconciliation spec when drafted.
- Stage 2 and the run model: one small model for run cut-off and resume (D-128
  Q8), written after the TLC and inductive-invariant spike. The rest of spec 06
  and spec 20 stay Allium-only.
- Stage 1: `sha256_v1` kept (D-128 Q7). Exact input types are a new task that
  needs its own scheme ruling.
- Q4 (restart recovery), Q5 (calculation node fields), Q6 (cancel
  authorisation), Q9 (host_supply rejoin) and Q10 (Alloy 6
  parked): D-128 records each answer; the work they imply is in
  `open-tasks.md`, section "D-127 follow-up tasks".
- Sections 1, 2, 4 and 7 are not changed by this addendum.

## 11. Amendment 2026-12-13 (after D-128): contract against implementation

Owner decision, 2026-12-13: "Modify D127 to follow your current description."
This section governs where the text before it differs; the superseded wording
above is kept and marked. Terms: `Vocabulary:` block at the head (contract,
transition system, rule contract, status transition graph, expression compiler,
trusted base (adapter), refinement check). Evidence markers as in the head of
this document; [from the description] means stated in the agreed description of
2026-12-13 and not re-run while writing this section.

### 11.0 What changed

The single-sourcing principle of part 1 now reads:

- **Structure and contracts in Allium**: entities, fields, status values,
  relations and vocabulary (unchanged), plus what must hold: the `requires` and
  `ensures` clauses of each rule, the invariants, and the allowed status
  transitions (the status transition graph).
- **Transition system in Quint**: how a protocol moves: state, actions,
  interleavings, faults.
- **Behaviour code hand-written**: the Elixir and Julia implementation (as
  D-128 Q1 already decided; no generated behaviour code).

The contract is compiled into executable checks on both the model and the code.
One expression compiler with two back ends (Quint and Elixir) ties the three
together. Allium changes role: from documentation tied to the model by names, to
a checked contract.

For a modelled protocol, the `requires`, `ensures`, invariants and transitions
stay in Allium; only the explanatory prose of the Allium rules shrinks. The stub
rule of D-128 Q3 stays and is now an executable contract. This refines part 1,
part 2 step 3, open item 4 and D-128 Q2 and Q3; it does not reverse the
structure principle (structure is still defined once, in Allium, and generated
from it).

### 11.1 Why

- Today the two descriptions of a protocol are the same kind of thing (rules in
  Allium, rules in Quint) tied only by names: `-- model:` and `// spec:` tags,
  checked both ways by `models/trace_check.sh`, which does not compare meaning
  (policy section 3). [verified in repo] Consistency between Allium and Quint
  is therefore name-based only, and the meaning of a tagged pair is a review
  item.
- Making the two descriptions different in kind (contract against transition
  system) gives something to check: the model's behaviour must satisfy the
  contract, a refinement check. Compiling the same contract into checks on the
  code extends the check to the implementation.
- Allium expressions are machine-readable [verified, in the agreed description
  of 2026-12-13]: `allium parse` prints the syntax tree as JSON; `allium plan
  <spec> --format tsv` emits each `requires` clause as an expression (example:
  `calculation_node.attempts < graph/config.max_attempts`); `allium model`
  prints entities, fields and config as JSON (it returned no entities for 02b,
  section 1.1). `allium analyse` does process analysis (data flow,
  reachability, conflicts) but does not execute rules. So the compiler starts
  from existing output, not from a new parser.

### 11.2 Enforcement ladder, Allium to Quint (weakest to strongest)

| Step | What is enforced | Strength | Status |
|---|---|---|---|
| 0 | Names match both ways (`-- model:` and `// spec:` tags) | names only | exists |
| 1 | Entity structure: Quint types generated from Allium with a declared mapping, a no-silent-drop check and regenerate-and-diff in the gate | exact for structure | spike exists (tools/entity_gen, 10 tests pass, spec 02 only), not in the gate |
| 2 | Status transitions: every Quint step must be an allowed transition in Allium's status transition graph, and every Allium transition must be reached by some trace; stated as a Quint step property so Apalache or TLC can check it exhaustively on the small instance | trace inclusion; exhaustive on the instance | not built; needs a de-risking spike |
| 3 | Rule contracts: `requires` and `ensures` of each Allium rule compiled into pre- and post-checks that run on every Quint action tagged with that rule | checked on all explored runs | not built; needs a de-risking spike |
| 4 | Invariants: Allium invariants compiled into Quint `val`s and model-checked, replacing today's hand-copied duplicates | same | not built; needs a de-risking spike |

Step 1's status is [from the description]; the spike's files are listed in
`tools/README.md` [verified in repo]; its tests were not re-run for this
section. Steps 2 to 4 need an Allium-expression-to-Quint translator (the
expression compiler) restricted to the fragment the specs actually use. Fragment
coverage is unknown until tried. A translator bug is the main risk, so negative
controls are mandatory: a deliberately wrong spec or model must fail the check.

### 11.3 Allium to code: checks, as formally as possible

There is no proof of the Elixir or Julia code. The strongest realistic
enforcement, numbered from 0:

| Check | What is enforced | Strength | Status |
|---|---|---|---|
| 0 | Structure: Allium entities compared with the Ash resources, the database schema and the Julia structs, field by field, in the gate (the existing schema trace test is a start) | exact | planned (check mode first, D-128) |
| 1 | Transitions: runtime monitor in property tests: random operation sequences against the real calculation store; every observed status change must be in the Allium status transition graph | sampled | planned |
| 2 | Rule contracts: the same compiled `requires` and `ensures` become Elixir predicates; a property test builds a state satisfying `requires`, calls the code, asserts `ensures`; negative cases come from `allium plan` (each failing `requires` clause is an input the code must reject) | sampled | planned |
| 3 | Coverage gate: every rule and invariant has either a generated check or an explicit waiver; removing a check fails the gate; mutation testing shows the checks bite | completeness of the check list | planned |

Two obligation tests exist by hand (`# obligation:` in
`control_plane/test/veridian/calc_store_fence_test.exs`, lines 199 and 218)
[verified in repo]. Already in place for the protocols that have a model: Quint
trace replay through adapters for five models (policy section 7; section 1.1
lists them) [verified in repo]; committed mutant fixtures, negative controls
that must diverge, exist for `bundled_dispatch`, `dispatch_calc_store` and
`host_supply` (section 1.1) [verified in repo].

### 11.4 Trusted base and limits

- **Trusted base:** the small hand-written adapter per spec that maps the code's
  state to the Allium entities and each rule to a function call; and the
  expression compiler, whose translation defines the meaning of every compiled
  check. Both are reviewed, not proven.
- Real concurrency in the code (scheduling, timeouts) stays outside these
  checks, as for replay (policy section 7).
- Everything on the code side is sampled except structure, which is exact.
- The compiler is not built; fragment coverage of the Allium expression
  language is unknown; the semantics of compiled expressions is defined by our
  translator, so translator bugs are the main risk (negative controls).
- Steps 2 to 4 and the code-side checks are sampled evidence except where
  Apalache or TLC explores the instance exhaustively. Exhaustive checking of the
  TLC or Apalache kind has not yet produced a verdict at a useful depth on any
  model in this repo: the TLC spike is blocked (`docs/design/tlc-spike.md` on
  branch `worktree-tlc-spike`, [from the description, not read here]); Apalache
  is recorded only as a two-step bounded check of one invariant on `host_supply`
  (21 s) and a run on `bundled_dispatch` stopped at depth 10 (section 1.1,
  `open-tasks.md`) [verified in repo]. Veil checks three models exhaustively on
  their instances (section 1.0).
- Never a proof of the Elixir or Julia code. The guarantee stays as in part 5:
  a checked model plus conformance evidence.

### 11.5 Alternatives set aside for this amendment

Lettered, not numbered, to keep them apart from the alternatives of section 4.

**A. Keep the Allium rules as prose tied by name tags only (status quo).**
- Why set aside: consistency between Allium and Quint stays name-based; nothing
  compares what a tagged rule says with what the action does (policy section
  3). Weed found 15 divergences on spec 02b alone (section 1.1), which is the
  kind of drift name tags cannot catch. The `requires` clauses are already
  machine-readable (11.1), so the cost of checking them is one compiler, not a
  new language. [opinion, on verified figures]
- Reopen if the de-risking spike shows that the fragment the specs use cannot be
  translated at an acceptable cost, or that negative controls cannot be made to
  fail reliably.

**B. Model authoritative, Allium generated from Quint.**
- Why set aside: the direction is lossy: Quint carries no descriptions, no
  `Vocabulary:` entries and no open questions (alternative 2 of section 4);
  generated Allium would carry engineering names, against section 0.1 of the
  policy; and the reviewers who do not read Quint would review generated text
  whose source they cannot read. [opinion]
- Reopen under the conditions of alternative 2 of section 4 (Allium imports
  external types, Quint gains documentation attributes that round-trip).

**C. Translate the Allium rules wholesale into Quint transition code.**
- Why set aside: Quint actions are abstractions chosen by the modeller, not
  restatements of rules: they carry the non-determinism (`nondet` picks), the
  faults (crash, lost reply, stale retry) and the interleavings that make a
  model find bugs, and an Allium rule states none of these. A model generated
  from the rules would be a sequential replay of the rules and would lose
  exactly what the model is for; it would also make Quint a second copy of the
  same facts. Compiling the contracts into checks on hand-written actions keeps
  the modeller's abstraction and still ties the two. [opinion]
- Reopen if Allium gains concurrency and fault constructs with a defined
  semantics, or the spike shows that the hand-written actions of a model only
  restate its rules.

**D. Prove the code (Dafny, F*, or a similar verified language).**
- Why set aside: as alternative 8 of section 4: unrealistic at this scale and
  with this team, and the owner does not expect generated code. Compiled
  contracts give checked evidence on the code that runs, not on a re-written
  copy. [opinion; owner's statement from the discussion]
- Reopen under alternative 8's condition: a small, pure, stable kernel (the
  canonical encoding is the candidate) needs a proof for an audit.

**E. Do nothing about code conformance beyond trace replay.**
- Why set aside: replay covers five modelled protocols and only the traces
  simulated (policy section 7); for the rules of every other spec the code is
  tied to the spec only by obligation tests, two of which exist (11.3) out of 43
  obligations on 02b (section 1.1). The compiled rule contracts and the coverage
  gate cover the unmodelled rules from the same source as the model checks.
  [opinion, on verified figures]
- Reopen if the code-side checks cost more than they find: mutation testing
  (check 3) shows they do not bite, or the adapters cost more than the replay
  they would extend.

### 11.6 Effect on the text above and on the decision log

- Superseded and marked: the "Nothing here is built yet" status line; the
  `behaviour` row of the `Vocabulary:` block; part 1, behaviour bullet; part 2,
  step 3; part 6, semantic tag check (in part); alternative 6, contracts-library
  row (in part); open items 3 (restated) and 4; section 7, last risk row; section
  8, policy bullet; section 10, stub-rule bullet. Section 7 gains two risk rows
  for the compiler.
- Policy section 11 is rewritten to state the amended principle, the ladder and
  the code-side checks, every unbuilt item marked NOT YET IMPLEMENTED; policy
  section 2 gains one sentence on the contract.
- `decisions.md`: the D-127 row gains the sentence "Amended 2026-12-13 (after
  D-128): ..." and the D-128 row's Q2 and Q3 state that the contracts stay.
- Next steps, in order: a de-risking spike of the expression compiler on one
  modelled spec (fragment coverage, a negative control per step); then ladder
  steps 2 to 4; the code-side checks follow D-128's "check mode first".
