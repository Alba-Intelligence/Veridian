# Allium specs and Quint models: how the two are used (D-055)

Allium (`specs/`) describes the whole system in domain terms. Quint
(`models/`) is an executable state-machine model, checked by simulation, of
the few protocols where ordering, retries and crashes decide correctness. They
are complementary, not alternatives. This document fixes who owns what.

## 0. CRITICAL PRINCIPLE: minimum surprise (D-124)

Everything a user, reviewer, approver, developer or operator meets (a name, a
number base, a default, a unit, a behaviour, an error message) must be what that
person already expects: from their own field, and from the rest of this system.
Nobody should have to wonder, and a reader who stops to ask "why is it like
this?" has found a defect (report it as a finding, see `CONTRIBUTING.md`).

- Where two expectations conflict, the owner of the decision chooses once, and
  the choice is written down where the reader meets it (a `Vocabulary:` line, a
  header comment, a decision).
- One name per concept and one concept per name. A word that covers two things
  is split (D-123: "calculation store" is the calculation store, not the result store).
- The base of a number is never implicit: numbering is 0-based everywhere,
  "none" is a named negative constant and never 0, and an ordinal is called an
  ordinal (D-121). The full convention, the grep recipes and the known gaps are in
  `docs/design/ordinal-conventions.md`.
- A convention that can be broken silently is enforced mechanically, with a
  negative control that proves the check can fail: the ordinal lint, the
  entities gate, shared golden vectors. Prose alone is not enough.
- A fallback is never silent: when a tool or input is missing the work stops
  and says so; nothing is substituted unseen.

The two rules that follow are this principle applied: 0.1 to words, section 4
and `models/README.md` to numbers.

### 0.1 CRITICAL RULE: vocabulary is chosen for the reviewer

Every spec and model is read and signed off by people who are not its author.
Before a term enters a spec or a model (a type, a variable, an action, an
invariant, a comment), decide who reviews the concept it names, and word it for
that person:

1. **Finance, risk or quant concept** (positions, curves, scenarios, P&L, limits,
   valuation): use the term a financier or quant already uses, with its standard
   meaning. A devops reader may have to be taught the concept; the term is not
   changed to spare them.
2. **Devops, SRE or distributed-systems concept** (hosts, queues, leases, fencing,
   retries, caches, allocations): use the standard engineering term, exactly as
   engineers use it. A finance reader may have to be taught it.
3. **Governance or audit concept** (release, sign-off, four-eyes, supersede,
   model validation): use the control-framework term.
4. **A concept that crosses two audiences** is named in the domain of the
   audience that owns the decision, and the other audience's term is given once
   in a glossary line at the head of the file (`Vocabulary:`).
5. **No private coinages.** A word invented for the project (a "bundle", a "thaw",
   an "attributed work item") is allowed only if no standard term fits; it is then defined in
   the file's `Vocabulary:` block, once, in the first lines. Abbreviations
   (`cp`, `tix`, `eph`, `att`) are not used for identifiers a reviewer reads.
6. **Generic words are not domain names.** "hub", "layer", "tier", "node", "item"
   say nothing about the domain; qualify them or replace them.

Each model and each spec starts with a `Vocabulary:` block that lists its terms,
for each one the intended reviewer and its meaning. A change that adds a term
adds its line. A reviewer who has to ask what a word means has found a defect:
report it as a finding (see `CONTRIBUTING.md`).

## 1. When a protocol needs a model

A spec gets a Quint model when it defines a multi-party protocol in which
interleaving, retry or failure can break the result. Everything else stays
Allium only.

| Spec | Protocol | Model |
|---|---|---|
| 07 julia-workers | bundled dispatch, heartbeat loss, calculation store commit per bundle | `bundled_dispatch.qnt` (D-055, D-056) |
| 02 calculation-graph | node completion and invalidation against the calculation store | `calc_graph.qnt` (D-061) |
| 07d job-dispatch, 02b calculation store | dispatcher and calculation store interplay: capacity and backpressure, held-back nodes, timers and stale retry, send failure, restart recovery (lost requeue: crash-then-cpRestart). Not covered: time, priorities, recycling | `dispatch_calc_store.qnt` (D-097, D-098) |
| 07d job-dispatch, 02b calculation store | idempotent calculation store writes: fencing keys, a write committed with its reply lost, retry (replayed), stale writes and the dispatcher following the calculation store | `calc_store_fence.qnt` (D-104) |
| 02e shared-inputs | declared shared-input stages, one computation per shared input, payloads fetched once per host, dependents on warm hosts | `shared_inputs.qnt` (D-077) |
| 06 batch-scheduling | run cut-off, capacity request, resumption from the calculation store | next (D-059) |
| 20 production-operations | recovery, release freeze window, interrupted-run resume | next with 06 (D-059) |
| 07 julia-workers, the rest | Slurm allocations, hosts joining, retiring, eviction, EOD array | next (D-059) |
| 05 configuration-release, 21 model-risk-management | four-eyes release gate, withdrawn validation | `release_gate.qnt` (D-057) |
| 07b, 07c, 07d (hosts and allocations) | a host (a BEAM node on a grid allocation): lifecycle, heartbeats, self-fence, fence orders, loss, rejoin under a new id, allocation capacity and release, one control-plane restart | `host_supply.qnt` (D-102, D-103, D-111 to D-116) |
| 24 (with the activation rules of 05) | impact run as a gate on a production release, sign-off by someone other than the author, runs stale after another activation | `release_impact.qnt` (D-067) |
| 25 | scenario versions: draft, submit, approval by someone other than the author, run, retire, replace a scheduled version | `scenario_register.qnt` (D-068) |
| 26 | P&L run against the prior day, residual and its review, restatement | `pnl_explain.qnt` (D-069) |
| 23 | promotion of an ephemeral calculation node with its prerequisites, expiry, eviction | `ephemeral_tier.qnt` (D-066) |
| 32c collateral-call-lifecycle, 32c-b collateral-call-settlement | collateral call lifecycle (issued, agreed, disputed, settlement instructed, confirmed, failed, re-instructed, superseded), confirmations that arrive before their instruction or out of order, derived balance and balance break | `collateral_call.qnt` (`models/collateral/`, with `collateral_call_defs.qnt` and `collateral_call_scenarios.qnt`) |

The list is the intended scope, not a promise of order. A protocol is added by
a decision entry when its model is written. Linear workflows (succession,
restatement, review) are not modelled: a model checker finds little in them.

## 2. Authority

For the behaviour a model covers, **the Quint model is authoritative**. The
Allium spec describes that behaviour in domain terms and must stay
representative of the model: each construct of the spec that the model covers
carries a `-- model:` tag, and each model element carries the matching
`// spec:` tag (section 3). Allium remains the contract for everything the
models do not cover, and the only form in which reviewers who do not read
Quint see the protocol. For a modelled protocol, the model is authoritative for
the transition system (how the protocol moves), and the Allium rule contracts,
invariants and allowed status transitions are the contract the model is to be
checked against (section 11, D-127 as amended 2026-12-13; NOT YET IMPLEMENTED
beyond name tags); a failed contract check is a disagreement, handled below.

When the spec and the model disagree:
1. the disagreement is a finding, recorded as an `open question` in the
   spec and a note in `models/README.md`;
2. the user decides which is right; the loser is changed, and a decision entry
   records why;
3. while open, a model may carry both variants; the decision removes the
   loser. The loser may stay only as a labelled negative control (a `mutant`
   instance the gate requires to violate the property), as
   `dispatch_mutant_no_reap` does after D-056.

## 3. Correspondence (checked by `models/trace_check.sh`)

- In the spec, inside a `rule`, `invariant` or `@invariant`:
  `-- model: <model>.<element> [<model>.<element> ...]`
- In the model, on the comment lines directly before an `action`, `val` or
  `def`: `// spec: <spec>#<Construct> [, <spec>#<Construct> ...]` where
  `<spec>` is the spec's stem: its file name without the directory and without
  `.allium`. Stems are unique across the groups (D-120), so `<spec>` names one
  file in `specs/<group>/`. The model's stem is its file name without `.qnt`.
- Every pair has to be stated on both sides. A tag on one side only fails the
  check. Constructs of a modelled spec that carry no tag are reported as a
  count ("11 of 56 traced") and are, by definition, not covered by a model.

The check compares names only. It does not prove that the prose of a rule
says what the model's action does; that is a review item whenever either
changes.

## 4. Gate

`devenv shell -- veridian-spec-check` runs `allium check` on all specs,
the traceability check, the regulation-tag check (`tools/reg-trace.sh --check`, D-084), and the model checks (`veridian-quint-check`). It must
pass before any commit that touches `specs/` or `models/`. A model check that
is expected to be violated (a recorded finding) and stops being violated also
fails the gate: the finding must be closed in the spec, the model and
the README together.

A scenario run passes only when at least one scenario ran and none failed. A
negative-control scenario passes only on a failed assertion (QNT508), not on
any other error.

The ordinal lint (D-121, amended) is part of the entities block of the same
gate and has its own negative controls. It rejects, unless the line carries
`// ordinal-ok: <reason>`: a `.to(` outside `entities.qnt`, a literal int `Set`
as a registered universe (typed or not), a `== 0|1` style test on an id-like name
(also mirrored, and camelCase names such as `nodeId`), a literal `.get(0)`, a tuple
key `((0, ...))`, a Map key `Map(0 -> ...)`, and a record field `h: 0`. Comments
are not matched. Its limits are in `models/README.md`. Counts, attempts, epochs, times and fault-selector rolls are
the only reasons to tag a line.

## 5. Limits, stated plainly

- The models are checked by random simulation (default 20000 runs per check),
  not exhaustively by default, and `quint verify` is not part of the default
  gate. Apalache 0.63.0 is packaged in `nix/apalache.nix` (D-125). Recorded
  runs: by hand on `bundled_dispatch` at depth 10 it was too slow
  (`models/README.md`); a bounded check of one invariant on `host_supply`
  (two steps) took 21 s (`open-tasks.md`). Veil (D-125) checks `shared_inputs`,
  `release_impact` and `scenario_register` exhaustively on their instances only
  when `VERIDIAN_VEIL=1` is set (opt-in, off by default; `veil-spike.md`).
  TLC and `--inductive-invariant` are untried.
- A model covers a small instance (5 nodes, 2 workers, bundle size 2).
  Absence of a violation is evidence, not proof.
- A model is not the implementation. Nothing yet ties the Elixir control plane
  to the model; section 7 fixes how it will be tied (D-059).

## 6. Adding a protocol

1. Draft the Allium spec as usual and run `allium check`.
2. Write the Quint model: state, actions, a `safety` property, and a progress
   witness (a violated `notAllSettled`-style property).
3. Tag both sides (section 3); run `veridian-spec-check`.
4. Record the protocol and its model by a decision entry, and update the
   table in section 1.
5. Design the model so it can be replayed (section 7): actions take their
   non-determinism as arguments (`nondet` picks), and the state is plain data
   an adapter can project from the real system.

## 7. Conformance with the Elixir control plane (D-059)

Quint formalises the distribution and coordination the Elixir control plane
performs, so the code has to be shown to follow the model, not just resemble
it. Method: **trace replay in ExUnit**.

1. Quint writes traces: `quint run <model> --main=<instance> --n-traces=N
   --out-itf=<dir>/trace_{seq}.itf.json --mbt`. `--mbt` adds to each state the
   action taken and the values it picked. Traces of the system instance, and
   the violating traces of negative controls, are both kept as fixtures.
2. For each modelled protocol the control plane has one **adapter** module
   (test support, not production code). It starts the real components with
   fakes only for the outside world (workers, clock, calculation store), and maps
   each model action to the matching call or message.
3. An ExUnit test replays every step of a trace through the adapter and, after
   each step, compares the model's state with a projection of the real state
   (the model's variables are the contract of the projection). A difference is
   a finding, handled as in section 2.
4. Where replay finds drift, a StreamData state machine (D-049) may be added for
   that protocol; it is not the default.
5. Traces are regenerated by a devenv script and a fixed seed, committed only
   when the model changes, and the replay runs in the normal Elixir test run.
   Until the first control-plane code exists the adapters do not, and the gate
   of section 4 covers the models alone.

The `dispatch_calc_store` model (D-097) is replayed by `Veridian.Test.DispatchCalcStoreAdapter`
(`control_plane/test/support/dispatch_calc_store_adapter.ex`), driven by
`control_plane/test/veridian/dispatch_calc_store_replay_test.exs`. Its fixtures are
`control_plane/fixtures/traces/dispatch_calc_store/` (20 random traces) and
`control_plane/fixtures/traces/dispatch_calc_store_mutants/` (4 negative controls,
each of which must diverge from the real dispatcher).

Limits: replay shows that the code can follow the traces simulated, not that it
follows every behaviour of the model; the implementation's own concurrency
(real scheduling, timeouts) is outside a replay and still needs its own tests.

## 8. Alternatives considered (D-087)

Reviewed 2026-11-22, after the first months of use. Result: keep Allium and
Quint. The comparison below is an assessment from reading and from our own
use, not a benchmark; the only measured evidence is the bug that simulation
found in spec 07 (D-056).

| Candidate | Role | Why not |
|---|---|---|
| TLA+ with TLC or Apalache | protocol models | Quint compiles to the same engine (Apalache); TLA+ would add no semantics and a syntax harder for an Elixir and Julia team |
| P | failure-heavy distributed protocols | strongest rival, but a second toolchain, and its model-authoritative role would duplicate D-055 |
| Alloy 6 | structural and relational invariants | does not cover the concurrency and failure protocols the models are for |
| FizzBee | protocol models | younger, smaller community; no advantage over Quint for us |
| none found | behavioural specs in domain terms | no alternative to Allium of the same kind; also mandated by the project rules |

Known gaps, tracked and not reasons to switch:

1. The default gate gives evidence from simulation, not proof. `quint verify`
   (Apalache, Veil) is run by hand or through the opt-in `VERIDIAN_VEIL=1`
   gate (section 5); its results hold for the small instance checked only.
2. File size caps (specs about 400 lines, models about 500) leave splits
   pending (`open-tasks.md`).
3. Tests derived from specs (propagate) and drift detection against code
   (weed): exercised on spec 02b on 2026-12-12 and adopted, within limits
   (section 10, D-126). For regulatory figures the golden vectors and EBA/BCBS
   extracts remain the stronger check than any spec language.

Revisit when: Apalache is fast enough to verify the system
instance, or a protocol appears that the models cannot express, or propagate
and weed fail on the first real spec.

## 9. Architecture rules checked in code

Some rules concern the static shape of the code: who may block on whom. The
example is `WorkerLinkNeverBlocks` (spec 07): the worker link never blocks on
the dispatcher. A model or an Alloy graph of such a rule can only restate the
call graph we declared, so it cannot find a call we did not declare. These rules
are checked against the compiled code by
`control_plane/test/veridian/architecture/call_graph_test.exs`:

- BEAM imports: the remote calls between the process modules are read from the
  compiled module chunks;
- run-time classification: each Dispatcher function that is reached is
  classified as a cast (it returns `:ok` against a server name that does not
  exist) or a call (it exits with `:noproc`); no real server is contacted;
- a cycle search over the synchronous edges, with a negative control that must
  produce a cycle, so that the search itself is tested.

Architecture rules have no model tag (section 3). They are ordinary ExUnit
tests, and they do not replace the models: a model covers behaviour over time,
and this check covers the shape of the code.

**Lesson (D-097).** A difference between a replay and its model is a finding,
not a failure to silence. In the first `dispatch_calc_store` model, release, requeue
and commit were separate steps, while the code does each as one atomic event,
and a failed timeout write disarms the timer, which the model did not have. Where
the code's atomicity is the design, the model is changed to match the code, and
the decision entry says so. Where the code and the model disagree on something
that is not design, section 2 applies: the user decides which side loses.

## 10. Conformance of code to specs: weed and propagate (D-126)

Section 7 ties the code to the models for the few modelled protocols. For every
other rule of every spec, two Allium tools check the code against the spec.
They were tried on spec 02b (calculation node execution, 298 lines, 43 test
obligations, code in `calc_store*` and the dispatcher) on 2026-12-12. Both found
things nobody had recorded, so both are part of the process.

**weed (check mode)** compares a spec with its code in both directions. On 02b
it reported 22 constructs checked, 6 aligned, 15 diverging and 1 unverifiable,
none previously recorded as an open question. Examples: a spec rule that always
mints a new key where the code deliberately replays the key held (spec bug, the
D-104 behaviour); a spec timeout trigger that is a persisted deadline where the
code uses an in-memory timer (spec bug on mechanism); fields the spec sets that
the calculation node row does not have (`completed_at`, `computed_by`,
`failure_reason`: code gap); a guard the code needs for fencing that the spec
does not state (spec gap). Roughly half of the 15 are known increments not yet
built (aspirational), which is also information.

**propagate (reconcile mode)** turns `allium plan <spec> --format tsv` into a
checklist and maps each obligation to the tests that already exist. On 02b: 43
obligations, 18 covered, 10 partial, 15 not covered. Most uncovered ones were
status-guard failures (a rule's `requires` clause violated), stale-key
rejections, the cancel and planning-failure rules, and the data-class
invariants. These are not found by model replay, because the models do not
cover them.

Rules:

1. **When.** Run weed on a spec when an increment implements or changes rules of
   it, and before the spec is described as implemented. Run the propagate
   reconciliation at the same time. A rename stage is not a trigger.
2. **Who.** A subagent that did not write the code or the spec does it, with a
   read-only brief naming the spec, the code directories and the report format
   (the weed output format, and a table obligation, verdict, test, kind). The
   author never audits.
3. **Reconcile, do not regenerate.** Existing hand-written tests are kept.
   Tests are generated only for uncovered obligations, in the style of the
   neighbouring tests, each with a comment `# obligation: <id>` so coverage can
   be checked. A generated test that fails because the code differs from the
   spec stays as the spec states it: it is a finding, not a test to adjust.
4. **Classify.** Each divergence is classified as spec bug, code bug,
   aspirational design or intentional gap. The user decides each one that is
   design. A spec bug is fixed in the spec, a code bug in the code, an
   aspirational gap becomes an `open question` in the spec, an intentional gap
   is written into the spec. Each is recorded as a finding, noting that weed
   or propagate found it.
5. **Order with the models.** Where a rule carries a `-- model:` tag, the model
   stays authoritative (section 2): a weed divergence on that rule is first
   compared with the model, and the user decides as in section 2.

Limits, stated plainly:

- The reports are produced by a model reading code. Every finding is a
  hypothesis until someone has read the lines; check each before acting.
- Obligations are coarse: one per `requires` clause and per rule, so a covered
  obligation is not a proven behaviour, and some are ill-formed (a defensive
  clause for an unreachable state, a compound temporal claim, an invariant
  defined in another spec).
- `allium model` returned no entities for 02b, so the domain-model step of the
  propagate skill was not used.
- A shell search was refused by the permission classifier during the trial, so
  the audits read files instead of searching; a code module outside the named
  directories can be missed ("none found" means "not in the files read").
- Cost on 02b, from the subagent reports: about 146,000 tokens and 2 minutes for
  weed, about 227,000 tokens and 10 minutes for reconcile.
- Test generation was tried on two obligations only
  (`rule-failure.ComputationRejects.2` and `rule-failure.ComputationCrashes.1`),
  written into `calc_store_fence_test.exs` by a subagent on 2026-12-12. In the
  full gate (660 tests) both passed, so the code matches the spec on those two:
  the generated tests found no defect, and they close two obligations. Two
  tests are a small sample, and they were the easiest kind (a guard that returns
  unchanged). The subagent could not run them itself (Postgres), and the user
  ran the gate; plan for that. The same run had four unrelated `PortTest`
  failures.
- Neither tool replaces golden vectors for numbers, or replay for protocols.

## 11. Single sourcing: structure and contracts in Allium, transition system in Quint (D-127, amended 2026-12-13)

Status: D-127 accepted by the user, 2026-12-13; amended the same day after
D-128 ("Modify D127 to follow your current description"). Only name tags (step
0) exist and the structure generator is a spike; everything else below is NOT
YET IMPLEMENTED. The earlier wording of this section (behaviour defined once in
Quint, Allium rule text shrunk to a domain paragraph) is superseded. Reasons,
alternatives, limits and history:
`docs/design/structure-and-behaviour-single-sourcing.md`, section 11 for the
amendment.

Terms (reviewer, meaning; full list in the design document's `Vocabulary:`):
**contract** (engineering, audit, domain): what must hold, stated in Allium:
rule `requires` and `ensures`, invariants, allowed status transitions, entity
structure. **Transition system** (engineering): the Quint model's state,
actions, interleavings and faults. **Rule contract** (engineering, domain): the
`requires` and `ensures` of one rule, as a pre-check and a post-check. **Status
transition graph** (engineering, domain): an entity's status values and the
allowed changes between them. **Expression compiler** (engineering): the planned
translator of Allium expressions into Quint and Elixir predicates. **Trusted
base (adapter)** (engineering, audit): the hand-written code a check relies on
unchecked. **Refinement check** (engineering): every behaviour of the model, or
of the code, satisfies the Allium contract.

What is defined where:

- Structure (entities, their fields, status values, relations between
  entities, and the vocabulary that names them) is defined once, in the Allium
  spec. A Quint type module is generated from it. The generated module is a
  projection: ids are bounded integers, fields the protocol does not read are
  dropped, and each entity has a declared mapping that lists every kept,
  renamed or dropped field with its reason. Until the generator exists,
  `models/entities.qnt` is written by hand.
- Contracts (what must hold: the `requires` and `ensures` of each rule, the
  invariants, the allowed status transitions) are defined once, in the Allium
  spec, including for modelled protocols.
- The transition system (how a protocol moves: actions, interleavings, faults)
  is defined once, in the Quint model of section 1. The model is authoritative
  for it (section 2). The Allium spec refers to it by `-- model:` tags
  (section 3).
- Behaviour code is hand-written; no behaviour code is generated (D-128).
- The contract is compiled into executable checks on both the model and the
  code, by one expression compiler with a Quint and an Elixir back end. NOT YET
  IMPLEMENTED.
- A rule that no model covers stays in Allium and is tested through propagate
  obligations (section 10), and later through the code-side checks below.

Enforcement ladder, Allium to Quint (weakest to strongest):

| Step | What is enforced | Strength | Status |
|---|---|---|---|
| 0 | Names match both ways (`-- model:` and `// spec:` tags, section 3) | names only | exists |
| 1 | Entity structure: Quint types generated from Allium with a declared mapping, a no-silent-drop check and regenerate-and-diff in the gate | exact for structure | spike exists (tools/entity_gen, 10 tests pass, spec 02 only), not in the gate |
| 2 | Status transitions: every Quint step is an allowed transition of the Allium status transition graph, and every Allium transition is reached by some trace; a Quint step property, so Apalache or TLC can check it exhaustively on the small instance | trace inclusion; exhaustive on the instance | not built; needs a de-risking spike |
| 3 | Rule contracts: `requires` and `ensures` of each Allium rule compiled into pre- and post-checks run on every Quint action tagged with that rule | checked on all explored runs | not built; needs a de-risking spike |
| 4 | Invariants: Allium invariants compiled into Quint `val`s and model-checked, replacing today's hand-copied duplicates | same | not built; needs a de-risking spike |

Steps 1 to 4 are NOT YET IMPLEMENTED in the gate. Steps 2 to 4 need the
expression compiler, restricted to the fragment of Allium the specs use;
fragment coverage is unknown until tried. Negative controls are mandatory: a
deliberately wrong spec or model must fail each check.

Checks of the code against the contract (all NOT YET IMPLEMENTED; there is no
proof of the Elixir or Julia code):

| Check | What is enforced | Status |
|---|---|---|
| 0 | Structure: Allium entities against the Ash resources, the database schema and the Julia structs, field by field, in the gate; exact | planned (check mode first, D-128) |
| 1 | Transitions: a runtime monitor in property tests; random operation sequences against the real calculation store; every observed status change must be in the Allium status transition graph | planned |
| 2 | Rule contracts: the compiled `requires` and `ensures` as Elixir predicates; a property test builds a state satisfying `requires`, calls the code, asserts `ensures`; each failing `requires` clause from `allium plan` is an input the code must reject | planned |
| 3 | Coverage gate: every rule and invariant has a generated check or an explicit waiver; removing a check fails the gate; mutation testing shows the checks bite | planned |

Trusted base: the hand-written adapter per spec that maps the code's state to
the Allium entities and each rule to a function call, and the expression
compiler itself; reviewed, not proven. Real concurrency in the code stays
outside these checks. Everything on the code side is sampled except structure,
which is exact. Trace replay (section 7) stays as it is.

Workflow for a protocol that gets a model:

1. Draft the concepts and the rule contracts in Allium, in reviewer vocabulary
   (section 0.1).
2. Decide whether the protocol needs a model (section 1).
3. Generate the Quint types of its entities. NOT YET IMPLEMENTED: until the
   generator exists, the types are written by hand.
4. Write the actions (the transition system) in Quint. The invariants and rule
   contracts are to be compiled from Allium (ladder steps 3 and 4), NOT YET
   IMPLEMENTED: until the compiler exists, the invariants are hand-copied into
   Quint and tagged (section 3).
5. Shrink only the explanatory prose of the Allium rules of that protocol; keep
   the `requires`, `ensures`, invariants and transitions. A rule for a
   transition only Quint defines stays as a stub with its `-- model:` tag and
   its `requires` and `ensures` (D-128 Q3, as amended).

No Quint encoding is written for a concept that has no property to check. A
type module for such a concept adds a type check and no evidence, and it
imposes engineering names on a concept that domain reviewers read in Allium.

Requirements for the generator (NOT YET IMPLEMENTED):

- a declared mapping for each entity, as above;
- a check that no field is dropped without a declared line, with a negative
  control: a spec with an undeclared dropped field must fail the check;
- regeneration and a diff in the gate, so that a stale generated file fails
  it. The gate wiring is NOT YET IMPLEMENTED; `veridian-spec-check` does not
  run the generator today.
