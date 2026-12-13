# Contract compiler: de-risking spikes for ladder steps 2, 3 and 4 (plan)

Status: PLAN, nothing built, no spike run. Written 2026-12-13 at the owner's
request: "You have the spike for step 1. Plan de-risking spikes for steps 2, 3
and 4 as a matter of next priorities." The ladder is section 11.2 of
`structure-and-behaviour-single-sourcing.md` (D-127 as amended 2026-12-13).
Step 1 is the structure generator spike, `tools/entity_gen/` (spec 02 only).

Vocabulary:

| Term | Reviewer | Meaning here |
|---|---|---|
| contract | engineering | what must hold, written in Allium: `requires` and `ensures` of each rule, invariants, the status transition graph (D-127 section 11) |
| transition system | engineering | the Quint model: state, actions, interleavings, faults |
| status transition graph | engineering | the `transitions status { ... }` block of an Allium entity: allowed edges and terminal statuses |
| expression compiler | engineering | the tool to be built: Allium expressions (from `allium parse` JSON) to Quint expressions and to Elixir predicates |
| projection mapping | engineering | the declared correspondence between Allium names and model names (entities, fields, status values, config, rules); extends the step 1 mapping of `tools/entity_gen` |
| observer module | engineering | a generated Quint module that imports a model unchanged, adds ghost variables (the previous status, the last rule) and wraps the model's actions; the checks are its `val`s |
| pre-check, post-check | engineering | a `requires` clause evaluated in the state before a tagged action; an `ensures` clause evaluated over the states before and after it |
| rule binding | engineering | for one Quint action, which Allium rule (or sequence of rules) it implements and how the rule's trigger parameters map to the action's parameters |
| easy fragment | engineering | Allium expression forms with a direct Quint translation (listed in section 1.3) |
| model abstraction | engineering | a clause whose translation needs a decision because the model does not hold what it reads (a black-box function, time, a dropped field) |
| vacuous check | engineering | a compiled check that cannot fail on the model, because the model's encoding makes it true by construction |
| negative control | engineering, audit | a deliberately wrong spec or model that the check must reject (policy section 0) |
| ITF trace | engineering | Informal Trace Format JSON written by `quint run --out-itf`; with `--mbt` each state carries `mbt::actionTaken` and `mbt::nondetPicks` |
| spike S2, S3, S4 | engineering | the de-risking spike for ladder step 2, 3, 4 (numbered after the ladder steps, not in run order) |

Evidence markers: [measured] a command was run in this worktree on 2026-12-13
and the command is given; [estimate] judgement of the author, method stated;
[unverified] not checked. Scratch scripts named below live in the session's
scratch directory, not in the
repository; each spike commits its own copy under `tools/` if it keeps it.

## 0. The common question

Steps 2 to 4 all rest on one claim of the agreed description: the contract
written in Allium can be compiled, by our own translator, into checks that run on
the Quint model (and later on the Elixir code) and that bite. The three spikes
answer, each for its step, whether the specs' actual expressions fall in a
fragment we can compile, whether the checks hold on the correct models, and
whether negative controls fail them. Target spec text: spec 02
(`specs/calculation/02-calculation-graph.allium`) and spec 02b
(`specs/calculation/02b-calculation-node-execution.allium`). Target models:
`models/calculation/calc_graph.qnt` (instances in `calc_graph_instances.qnt`)
and `models/compute/calc_store_fence.qnt`.

## 1. Evidence gathered now

All commands run from the worktree root with `nice -n 10`; `T` is the scratch
directory above. allium-cli 3.7.2, Quint 0.33.1 [measured: `allium --version`,
`quint --version`].

### 1.0 Sizes

Command: `allium parse specs/calculation/<file>.allium > $T/<file>.parse.json`,
then `python3 -I $T/ast_census.py $T/<file>.parse.json` (walks the AST, counts
node kinds per clause keyword) [measured].

| | spec 02b | spec 02 | total |
|---|---|---|---|
| rules | 12 | 11 | 23 |
| `requires` clauses | 21 | 22 | 43 |
| `ensures` clauses | 12 | 11 | 23 |
| `when` triggers | 12 | 11 | 23 |
| `let` bindings in rules | 1 | 5 | 6 |
| invariants | 5 | 0 | 5 |
| entities (`allium model`) | 0 | 4 | 4 |
| status transition graphs | 0 | 3 (CalculationRequest, PlannedStep, CalculationNode) | 3 |
| status transition edges | 0 | 12 (2 + 6 + 4) | 12 |

Edges: `allium model specs/calculation/02-calculation-graph.allium | jq -c
'.entities[] | select(.transition_graphs) | {name, tg: .transition_graphs}'`
prints for each entity the field, the states, the edges as `{from, to}` and the
terminal statuses [measured]. `allium plan ... --format tsv | cut -f2 | sort |
uniq -c` agrees: 12 `transition_edge`, 3 `transition_rejected`, 3
`transition_terminal` obligations for 02 [measured]. The edges of
CalculationNode are declared in 02 and assigned in 02b, so the graph is
cross-file.

Derived values: the spec declares 6 (CalculationRequest `all_done`,
`any_abandoned`; PlannedStep `is_ready`, `node_available`, `node_failed`,
`request_failed`) [measured: read of the spec]; `allium model` lists 4 of them,
by name only, without their expression (`is_ready` and `any_abandoned` are
missing) [measured: `jq '[.entities[] | {name, d: [.derived_values[]?.name]}]'`
on the model JSON]. Derived-value expressions must be read from the `allium
parse` AST (entity items of kind `Assignment`).

### 1.1 `allium analyse` reaches across files

`allium analyse specs/calculation/02-calculation-graph.allium` alone reports all
4 CalculationNode edges as `allium.status.unwitnessedTransition` and two
deadlocks, because the rules that assign that status are in 02b [measured, exit
1]. Run on the closure (`allium analyse` on 02, 02b, 02c, 02d, 01, 05 and 07d
together) these diagnostics disappear for 02; what remains for 02 are three
`conflict` findings (two rules can fire on the same status) [measured, exit 1].
So Allium already witnesses each declared edge by some rule, statically and
across files. It does not say anything about the Quint model.

### 1.2 Status changes the models actually make

Committed ITF fixtures carry `mbt::actionTaken` [measured: `jq '.states[1] |
keys'` on `control_plane/test/fixtures/traces/calc_store_fence/trace_0.itf.json`].
A jq one-liner that compares the `status` map of each consecutive state pair
over the 20 fixture traces of `calc_store_fence` (718 states) found these
status changes, with the action that made them [measured]:

| from | to | action (count) |
|---|---|---|
| LPending | LComputing | release (27), retry (13) |
| LComputing | LComplete | report (11), retry (5) |
| LComputing | LFailed | retry (12), timeout (5), workerExits (7) |

Every observed change is an edge of CalculationNode's graph under the mapping
`LPending`=`pending` and so on. The edge `computing -> pending` is never
observed: in this model a counted crash write keeps the calculation node
`LComputing` and requeues the work item (`stAfter` in `calc_store_fence.qnt`),
which in Allium is `ComputationCrashes` (to `pending`) followed at once by
`DispatchCalculationNode` (back to `computing`, attempts + 1). The same jq over
the 2 committed mutant traces of `calc_store_fence_mutant_no_fence` (31 states)
shows only allowed changes (pending to computing, computing to complete,
computing to failed) [measured]: the status graph alone does not catch the
`no_fence` mutant; a rule contract (`requires: key =
calculation_node.dispatch_key` of `ComputationCrashes`) would.

### 1.3 Expression forms used

From the census output [measured; counts are AST nodes over both files]:

| Form | Count | Quint translation |
|---|---|---|
| field path `x.f`, `x.f.g` (`MemberAccess`) | 02b 107, 02 104 | direct once the projection mapping names the Quint variable (`x.f` becomes `f.get(x)` or a record field) |
| comparison `=` (`Comparison.Eq`; includes assignments in `ensures`) | 115 | direct; in `ensures` it is an assignment (see S3 risk) |
| `!=`, `<`, `<=`, `>` | 6, 2, 3, 2 | direct |
| `and`, `or`, `implies`, `not` | 6, 8, 3, 6 | direct |
| `+` (`BinaryOp.Add`) | 4 | 2 integer (`attempts + 1`), 1 time (`dispatched_at + compute_timeout`), 1 set union (`resolve_all(...) + pinned_inputs`): typed, needs the type of each side |
| `in`, `not in` with a set literal of enum values | 3, 2 (7 set literals) | direct |
| `.all(v => ...)` (lambda) | 7 | direct: `forall` |
| `for x in S:` (invariants, `ensures`) | 12 | direct as `forall` in a predicate; in `ensures` it is a loop of assignments |
| `if ... else` in `ensures` | 12 | direct as a guarded post-condition |
| `null` | 11 | needs the model's named "none" constant (D-121), per field, from the mapping |
| `now` | 20 | model abstraction: neither model has time |
| text literals (`"cancelled"`) | 6 | model abstraction: no model holds reasons |
| `exists`, `not exists`, lookup `Entity{calc_id: id}` | 1, 1, 2 | model abstraction (calc_graph keys calculation nodes by calc_id) |
| `?.`, `??` | 1, 1 | needs the "none" constant |
| entity creation `.created(...)` | 7 | model abstraction (creation is a transition from a "none" status: calc_graph has `NoCalcNode`, `NoStep`, `NoReq`) |
| trigger emission `Name(...)` | 7 | no state: dropped, or bound to the rule it triggers |
| black-box function call | 24 distinct names (for example `disp/work_queue_has_room`, `data/permitted`, `new_dispatch_key`, `calc_id_of`, `bounded`, `released_for_production`) | model abstraction |
| cross-spec reference `alias/Name` (`QualifiedName`) | 02b 20, 02 1 | resolved through the `use` aliases; the type comes from the other file's `allium model` |
| lowercase cross-spec call `alias/fn()` | 7 | parse artefact, see below |
| `when` forms | 02b: 10 trigger calls, 1 `becomes`, 1 time (`dispatched_at + compute_timeout <= now`); 02: 3 trigger calls, 6 derived-value triggers, 1 `transitions_to`, 1 `.created` | derived-value triggers are state predicates; `becomes` and `transitions_to` refer to the previous step |

Parse artefact [measured: the AST of `DispatchCalculationNode`'s second
`requires`]: `disp/work_queue_has_room()` parses as `BinaryOp{left: Ident
"disp", op: "Div", right: Call "work_queue_has_room"}`, a division, while
`disp/WorkQueueRoomAvailable()` (capitalised) parses as a `QualifiedName`. The
two files have 7 `Div` nodes and 7 lowercase cross-spec calls in their text
(`disp/work_queue_has_room` 2, `data/permitted` 2, `cfg/active_release` 2,
`exec/new_dispatch_key` 1) and no real division, so all 7 are taken to be this
artefact [measured for one; the other 6 inferred from the census call list]. A
translator that trusts the AST would emit a division. `allium plan --format tsv`
prints the clause as source text (`calculation_node.attempts > 0 or
disp/work_queue_has_room()`) [measured], so the plan is useful for obligation
names and source spans, not as compiler input.

### 1.4 Coverage estimates

Method: each clause is classed by hand from the census output (node kinds and
calls per clause, printed by `ast_census.py`) and from the model text.
"Syntactic" means every node kind is in the easy fragment and no black-box call
or `now` occurs. "Checkable" also requires that one of the two models, through
its `// spec:` tags, holds every field the clause reads. These are [estimate]s;
the class of each clause is what S3 and S4 confirm or refute.

| Clauses | Syntactic easy | Checkable on a tagged model |
|---|---|---|
| `requires`, 02b | 17 of 21 | 9 of 14 (8 tagged rules) |
| `requires`, 02 | 18 of 22 | 9 of 15 (7 tagged rules; `AcceptCalculationRequest` 0 of 6) |
| `requires`, both | 35 of 43 (81 percent) | 18 of 29 (62 percent) |
| invariants, 02b | 2 of 5 | 1 of 5 (`AttemptsBounded`); `OneCalcNodePerCalcId` is vacuous on calc_graph; 3 read data class or model release, which no model holds |

`ensures` statements [measured with `python3 -I $T/ensures_census.py` on both
parse files; it walks `Block`, `if`, `for` and `let` down to single statements]:
82 statements, of which 48 plain assignments (59 percent), 12 assignments of
`now`, 3 of a text, 5 of a black-box call, 7 entity creations, 7 trigger
emissions. Status assignments: 19 (8 in 02b, 11 in 02), all plain. An `ensures`
clause counts as easy only if all its statements are: 4 of 23 are
(`ComputationRunReported`, `StepCompletesWithCalculationNode`,
`StepFailsWithCalculationNode`, `StepCancelledWithRequest`) [measured from the
same output]; about 12 of 23 become easy if statements on fields the projection
drops (times, reasons, the attempt log) are skipped by the mapping [estimate].

Tags [measured: `grep -n "// spec:" models/compute/calc_store_fence.qnt
models/calculation/calc_graph.qnt`]: the two models carry spec tags to 8 of the
12 rules of 02b and 2 of its 5 invariants, and to 7 of the 11 rules of 02.
Untagged: `ComputationStartsOnWorker`, `ComputationStartsRunning`,
`ComputationRunReported`, `PlanningFails`, `RegisterReleaseModels`,
`StartPlanning`, `ExpandPlan`, `AddPlannedStep`.

### 1.5 Findings that shape the plan

0. Rule to action is not one to one. `calc_store_fence`'s count write is
   `ComputationCrashes` then `DispatchCalculationNode` (1.2). Its `retry` action
   is untagged and stands for a different rule per write kind and per answer
   (`release`: `DispatchCalculationNode`; `count` applied: the pair above; `count`
   not applied: `CrashWriteNotCurrent`; `commit`: `ComputationSucceeds`).
   `calc_graph.crash` is tagged with two rules (`ComputationCrashes`,
   `ComputationTimesOut`). Attempts are counted at the crash write in the
   fence model and at the dispatch in 02b; the sums agree only for the composed
   pair [measured: read of `attAfter` and of the two rules].
1. Config differs by design: spec `max_attempts = 3` [measured: `allium model`
   config], model `MAX_ATTEMPTS = 2` in both models [measured: grep]. The
   mapping must bind config names to model constants.
2. An observer module typechecks: a probe module that imports
   `calc_store_fence_model(MUTANT = "none")` unchanged, adds ghost variables
   `prevStatus`, `observed`, `lastRule`, wraps `step` and one tagged action
   (`release`), and defines `transitionsAllowed` as a `val`, passes `quint
   typecheck` [measured: `$T/probe/fence_transitions_probe.qnt` with copies of
   the model and `entities.qnt`; exit 0]. Quint import paths must be relative,
   and absolute paths fail to load [measured]. Only the typecheck ran; the
   probe was not simulated.

## 2. Spike S2: status transitions (ladder step 2)

(a) Risk, as a question. Can the model's status changes be compared with
Allium's status transition graph through a declared status mapping, inside
Quint (so that simulation, and later Apalache or TLC, check it), without editing
the model, and does the check fail on a planted wrong edge?

(b) Evidence now: the graph is machine-readable (`transition_graphs` in `allium
model` JSON, 12 edges, 3 terminal sets); the models encode status as maps of sum
types (`calcNodeSt: int -> CalcNodeSt`, `stepSt`, `reqSt` in calc_graph;
`status` in calc_store_fence); calc_graph adds "none" variants (`NoCalcNode`,
`NoStep`, `NoReq`) for "not created yet"; the fence model never makes
`computing -> pending` (1.2); the observer pattern typechecks (1.5, 2). No
expression compiler is needed for this step.

(c) Method.
0. Extend the step 1 mapping (JSON, as in `tools/entity_gen/mappings/`) with,
   per model: the Quint variable holding each Allium status field and the
   variant for each status value, with each "none" variant declared as
   "creation" and a reason. The no-silent-drop check of step 1 applies: an
   Allium status value or a Quint variant that the mapping does not name fails.
1. Generate, per model instance, an observer module: ghost `prev<Var>` per
   mapped status variable, `obsInit = all { init, prev' = <the init value> }`,
   `obsStep = all { step, prev' = <var> }`, and three kinds of `val`:
   `transitionsAllowed` (each pair (prev, current) is equal, or an edge, or
   creation from "none"), `terminalStays`, and per edge a witness
   `notReached_<from>_<to>` (meant to be violated, as the models' witnesses
   are).
2. Run `quint run --step obsStep --init obsInit --invariant transitionsAllowed`
   on calc_graph (fixed instance) and calc_store_fence, at spike sizes (for
   example 2000 runs of 60 steps; the gate uses 20000), and each witness to
   record which edges are reached.
3. Second route, static on traces: an ITF checker over the committed fixtures
   (the jq of 1.2 as a script) gives the same verdict outside Quint and is the
   seed of the code-side runtime monitor (check 1 of section 11.3).
4. Negative controls (d), then the report: edges reached per model, run time,
   lines of code.
Observation of the Quint side is dynamic (simulation or ITF with `--mbt`); a
static reading of action bodies is not attempted.

(d) Success: no violation on the correct models, in simulation and on the 20
fixture traces; every Allium edge reached by at least one model, or listed as
not reached with a reason; every negative control below rejected with a message
naming the entity, the edge and the action. Failure: a correct model rejected
for a reason the mapping cannot express, or a negative control accepted.
Negative controls:
- NC-S2-0 (model): in a copy of `calc_graph.qnt`, the guard of `crash` accepts
  `Failed` as well as `Computing`. After `reject` at attempts 1 (below
  `MAX_ATTEMPTS` 2) a crash moves `failed -> pending`, out of a terminal status.
  Must be rejected.
- NC-S2-1 (model): in a copy of `calc_graph.qnt`, the guard of `succeed` accepts
  `Pending`. `pending -> complete` is not an edge. Must be rejected.
- NC-S2-2 (spec): a copy of spec 02 without the edge `computing -> failed`.
  The fence fixtures alone contain 24 such changes (1.2). Must be rejected.
- NC-S2-3 (coverage): a copy of spec 02 with an added edge `pending -> failed`
  that no model makes. The coverage report must list it as not reached.
- NC-S2-4 (mapping): a mapping that leaves `LFailed` unmapped, or maps it to
  `complete`: the first must fail the no-silent-drop check; the second must
  be rejected by `terminalStays` or by NC-S2-2-like changes (this shows how far
  the mapping is trusted).

(e) Effort [estimate]: 2 to 3 working days. Code: generator about 250 to 400
lines of Elixir (reusing step 1's mapping loader), ITF checker about 80 lines,
tests about 150 lines, 2 mapping files, 2 generated observer modules of about
40 lines each.

(f) If it fails: status transitions stay at ladder step 0 (names) for the model
side; `allium analyse` on the spec closure (1.1) remains the static witness that
each edge is produced by a rule; the code-side runtime monitor (check 1 of
section 11.3) still works, since it needs only the graph and the ITF-style
checker. For D-127 the transitions stay in Allium as the contract for the code,
and the claim "every Quint step is an allowed transition" is withdrawn.

(g) Dependencies: step 1 mapping format (exists, spec 02). Not the expression
compiler, not stage 0, not the TLC spike. The "exhaustive on the instance"
strength of the ladder needs Apalache or TLC on the observer module; that part
is optional in S2 and is reported as not done if the TLC spike is still
blocked.

## 3. Spike S3: rule contracts (ladder step 3), Quint and Elixir back ends

(a) Risk, as a question. Can each tagged Quint action be given a rule binding
(one rule, a fixed sequence, or a choice that depends on the action's
parameters) such that the compiled pre-checks and post-checks hold on the
correct models, fail on negative controls, and agree between the Quint and the
Elixir back ends on the same states?

(b) Evidence now: 43 `requires`, 35 syntactically easy, 18 of 29 checkable on a
tagged model [estimate, 1.4]; 82 `ensures` statements, 48 plain [measured, 1.4];
rule to action is many to many and conditional (1.5, 0); the `ensures` equality
is an assignment whose left side is the new state and whose right side reads the
old one (`calculation_node.attempts = calculation_node.attempts + 1`), and
conditions inside `ensures` read the old state (`if calculation_node.attempts <
graph/config.max_attempts`) [unverified: inferred from the spec text, not from
the Allium language reference]; 7 lowercase cross-spec calls parse as divisions
(1.3); `when` triggers are partly state predicates (6 derived values) and partly
references to the previous step (`becomes`, `transitions_to`).

(c) Method.
0. Shared front end (built once, with S4): load the `allium parse` JSON of the
   spec and of every `use`d file, build the symbol table (aliases, entities,
   fields, types from `allium model`, derived values from the AST), repair the
   division artefact (an `Ident` that is a `use` alias on the left of `Div`
   becomes a qualified call), and reject anything outside the declared fragment
   with the clause's source span.
1. Two-state semantics: compile each `requires` to a predicate over the old
   state; each `ensures` to a predicate over (old, new): assignments become
   `new.f == old-expression`, `if` becomes a guarded implication, `for` over a
   relationship becomes `forall`, creation and emission become what the mapping
   says (skipped with a reason, or a check on the "none" to status change).
2. Rule binding in the mapping, per model: action, rule or rule sequence,
   parameter map (for example fence `workerExits(w, n, r)`: `calculation_node :=
   n`, `key := tkey.get(n)`), a guard for conditional bindings (fence `retry`
   by `wr.kind` and by the answer), and per clause either "check" or "skip"
   with a reason (black box, time, dropped field). For a sequence, the
   intermediate state is the one the first rule's `ensures` defines, restricted
   to the mapped fields.
3. Quint back end: extend S2's observer module so that each bound action is
   wrapped, records the old values of the mapped variables and `lastRule`, and
   defines `val contractHolds` (the pre-check on the recorded old state and the
   post-check on the current state, for the rule recorded). Run it under `quint
   run` on calc_graph (fixed instance) and calc_store_fence.
4. Elixir back end: the same compiled clauses as Elixir functions over the
   projected state used by the existing replay adapters
   (`control_plane/test/veridian/calc_store_fence_replay_test.exs`). Differential
   check: evaluate both back ends on every state pair of the 20 committed fence
   fixtures (the Quint side through the observer module's `val`s on the same
   trace, or `quint run` traces with `--mbt`); any disagreement is a translator
   defect.
5. Report: clauses checked, skipped (with reason), refused (outside the
   fragment); time; lines of code.
Rules in scope for the spike: `DispatchCalculationNode`, `ComputationCrashes`,
`CrashWriteNotCurrent`, `ComputationSucceeds`, `ComputationRejects` (02b) and
`StepBindsToCalculationNode`, `StepCompletesWithCalculationNode`,
`RequestFails` (02). The remaining tagged rules are counted, not compiled.

(d) Success: on both correct models, `contractHolds` never fails; at least the
checkable share of 1.4 (18 of 29 `requires`) is compiled, not skipped; the two
back ends agree on every fixture state pair; each negative control rejected,
with the rule, the clause and the action named. Failure: a correct model fails
a compiled clause and no rule binding in the mapping fixes it without editing
the model, or the back ends disagree on a case the spike cannot explain, or a
negative control is accepted.
Negative controls:
- NC-S3-0 (existing model mutant): `calc_store_fence_mutant_no_fence`. A count
  write is applied with `wr.key` different from the calculation node's key, so
  `ComputationCrashes` `requires: key = calculation_node.dispatch_key` fails
  on that step. The status graph does not catch this mutant (1.2); the rule
  contract must. The 2 committed mutant traces are the first test input.
- NC-S3-1 (model): in a copy of `calc_graph.qnt`, `crash` sets `Pending`
  whatever the attempts. At attempts 2 (`MAX_ATTEMPTS`) the post-check of
  `ComputationCrashes` (`else: calculation_node.status = failed`) fails.
- NC-S3-2 (spec): a copy of 02b with `DispatchCalculationNode` ensuring
  `calculation_node.attempts = calculation_node.attempts + 2`. `calc_graph.dispatch`
  and fence `release` must both fail the post-check.
- NC-S3-3 (spec): a copy of 02b with `ComputationSucceeds` also requiring
  `calculation_node.attempts = 1`. calc_graph can reach success after a retry
  (its witness `notRetried` exists to show it; not re-run here), so the
  pre-check must fail.
- NC-S3-4 (back end): an Elixir back end with `<` compiled as `<=`; the
  differential check against the Quint back end must report it on the fixtures.
A weakened `requires` (for example `<` replaced by `<=` in
`DispatchCalculationNode`) is not a usable negative control: the model's own
guard is stronger, so the check passes. This is expected and is stated in the
report.

(e) Effort [estimate]: 6 to 9 working days after S2 and the S4 front end. Code:
two-state compiler and rule binding about 300 to 500 lines, Elixir back end about
200 to 300 lines, differential harness about 150 lines, tests about 300 lines,
mapping additions per model about 50 to 100 lines (this part is trusted base,
reviewed, not proven).

(f) If it fails: keep the contract in Allium as the contract for the code; the
Elixir back end alone (check 2 of section 11.3) is still worth building, with
`allium plan` negative cases; the Quint side of rule correspondence stays at step
0 (names) plus S2 and S4. D-127 as amended loses "one expression compiler with
two back ends" for the model side; the `requires` and `ensures` of modelled
protocols still stay in Allium (they remain the code's contract). If the cause
is the many-to-many binding, the alternative is that models are split one action
per rule, which is a design change to the models, see decision point 0.

(g) Dependencies: S2 (observer module, mapping format); the S4 front end
(parser, symbol table, Quint emitter). Not the TLC spike. Stage 0 of D-127 (the
02b obligation gap) is not needed for the Quint side; the Elixir back end reuses
`# obligation:` tags if stage 0 has added them, and is not blocked otherwise.

Note (2026-12-13, guard reading). The Allium language reference reads an `if` guard in an `ensures`
in the resulting state. The owner decided that this project reads it in the pre-state, because the
specs mean that (DispatchCalculationNode `if dispatch_key = null: dispatch_key = new_key()` is
self-contradictory under the reference reading). The compiler's default is `"guard_state": "pre"`;
a mapping may select the reference reading with `"guard_state": "resulting"`. Compile prints the
choice. Effects found: calc_graph and fence crash guards (`attempts < MAX`) now read the old count;
the verdicts are unchanged because ComputationCrashes does not assign attempts. The DispatchCalculationNode
dispatch_key guard is not compiled under either reading (its assignment calls a black box). The
fixture test (tools/test/contract_check_s3_guard_test.exs) shows the two readings disagree on the
correct and mutant calc_graph models. Deviation recorded in tools/README.md, S3a.

## 4. Spike S4: invariants compiled to Quint `val`s (ladder step 4)

(a) Risk, as a question. Do the Allium invariants that a model is tagged with
compile to Quint `val`s that are equivalent to the hand-written ones, fail on
negative controls, and, where the model's encoding makes them true by
construction, is that vacuity detected rather than reported as a pass?

(b) Evidence now: 5 invariants in 02b, 0 in 02 [measured]; their forms are
`for`, comparisons, `implies`, `.all` with a lambda, `in` and `not in` set
literals, field paths, one black-box call [measured, 1.3]. 2 are tagged in
calc_graph (`attemptsBounded`, `oneCalcNodePerCalcId`) [measured]. `AttemptsBounded`
is a direct translation; `OneCalcNodePerCalcId` quantifies over pairs of
calculation nodes with distinct calc_ids, while calc_graph identifies a
calculation node by its calc_id and checks a ghost counter `created` instead, so
a literal translation is vacuous; `CalculationNodeInputsShareDataClass` and
`WhatifNeverLeaks` read data classes, which calc_graph does not model ("What is
not modelled: ... data classes" in its header); `ProductionUsesReviewedModels`
calls a black box [measured: read of the spec and model]. The model's other 10
safety `val`s (for example `oneInFlight`, `doneIsSound`) correspond to no
invariant of 02 or 02b; three of them carry tags to spec 02c [measured: read of
`calc_graph.qnt`].

(c) Method.
0. Build the shared front end (S3 step 0) and a Quint emitter for state
   predicates: `for` and `.all` to `forall`, field paths through the mapping,
   config through the mapping's constant bindings, `null` through the named
   "none" constants.
1. Compile the 5 invariants of 02b; emit `val`s into the S2 observer module
   (generated, never into the hand-written model).
2. For each tagged invariant, check equivalence with the hand-written `val` on
   the same runs: both must hold together and fail together on every negative
   control (a disagreement is a defect of one of them).
3. Vacuity: for each compiled `val`, the spike needs a planted mutant that
   violates it; where none can exist in the model's encoding, the invariant is
   reported as vacuous on that model, with the abstraction it would need (for
   `OneCalcNodePerCalcId`: map "the set of calculation nodes" to the ghost
   `created` count).
4. Invariants with no model: a waiver in the mapping with a reason; the coverage
   list (tagged, compiled, waived) is the report.

(d) Success: `AttemptsBounded` compiled, holds on the fixed instance, fails on
both negative controls below, and agrees with `attemptsBounded`;
`OneCalcNodePerCalcId` flagged as vacuous, not passed; the three others waived
with reasons, and removing a waiver fails the coverage check. Failure: a
compiled `val` that differs from the hand-written one on a run, or a vacuous one
reported as a pass.
Negative controls:
- NC-S4-0 (spec): a copy of 02b with `AttemptsBounded` as `n.attempts <
  graph/config.max_attempts`. calc_graph reaches attempts equal to
  `MAX_ATTEMPTS` (two dispatches), so the compiled `val` must fail.
- NC-S4-1 (model): a copy of `calc_graph.qnt` with the guard of `dispatch` as
  `attempts.get(n) <= MAX_ATTEMPTS`. Attempts reach `MAX_ATTEMPTS + 1`; the
  compiled `val` and `attemptsBounded` must both fail.
- NC-S4-2 (vacuity): the literal translation of `OneCalcNodePerCalcId` on
  calc_graph; the spike must report that no mutant of the model's encoding can
  violate it.
- NC-S4-3 (coverage): the mapping with the waiver of
  `CalculationNodeInputsShareDataClass` removed must fail.

(e) Effort [estimate]: 3 to 5 working days, most of it the shared front end and
the Quint emitter (about 400 to 600 lines with the symbol table and the parse
artefact repair), invariant-specific code about 100 lines, tests about 250 lines.

(f) If it fails: keep the hand-written `val`s, add the D-127 follow-up "semantic
tag check" (each tagged Allium invariant maps to a Quint `val` or a waiver, with
a negative control) as the step 4 substitute; the "replacing today's hand-copied
duplicates" part of the ladder is withdrawn. Since 1 of 5 invariants in 02b is
checkable on a model today, the loss on this spec is small; the result matters
for specs with more invariants.

(g) Dependencies: step 1 mapping format; S2's observer module if the `val`s are
emitted there (otherwise a separate generated module that imports the model). Not
the TLC spike; not stage 0.

## 5. Order

Recommended order: S2 first, then S4, then S3. S2 needs no expression compiler,
its inputs are verified (`transition_graphs` JSON, ITF fixtures with
`mbt::actionTaken`, an observer module that typechecks), so it gives the first
checked result fastest and builds the mapping and observer module that S3
reuses. S4 builds the expression compiler on the smallest fragment (state
predicates, one state). S3 comes last: it adds two-state semantics, rule
bindings and the Elixir back end on top of both.

In parallel: S2 and the S4 front end (parser loading, symbol table, parse
artefact repair, Quint emitter) touch different code and can run at the same
time. S3 waits for both.

Shared components, to be built as one library, not three tools:
- the projection mapping (one file per model: entities, fields and status
  values of step 1, plus config bindings, rule bindings, skips and waivers);
- the Allium loader and symbol table (multi-file: the `use` closure, since 02b
  declares no entity of its own);
- the expression compiler with the Quint emitter (S4, S3) and the Elixir emitter
  (S3);
- the observer module generator (S2, extended by S3 and S4);
- the ITF reader (S2's trace route, S3's differential check, and later the
  code-side runtime monitor).
Step 1's `tools/entity_gen` is the natural home or the first user of the
library (decision point 5).

## 6. Decision points (for the owner)

0. Rule bindings. A Quint action may implement a sequence of rules (fence count
   write: `ComputationCrashes` then `DispatchCalculationNode`) or a choice that
   depends on its parameters (fence `retry`). Do we allow sequences and
   conditional bindings in the mapping (S3 as planned), or require each model
   action to implement one rule (models change)?
1. Transition coverage. "Every Allium transition is reached by some trace": per
   model, or over all models tagged with the spec? `computing -> pending` is
   reached by calc_graph and never by calc_store_fence.
2. Frame. Are fields not named in an `ensures` required to stay unchanged (a
   frame check), or are only named fields checked?
3. Projection gaps. A clause that reads a field the model drops (`dispatch_key`
   in calc_graph, data classes): skipped automatically with the mapping's drop
   reason, or failing until a per-clause skip is written?
4. Black boxes and time (`disp/work_queue_has_room()`, `data/permitted(...)`,
   `now`): treated as unconstrained (the clause is skipped), bound to a model
   definition by the mapping, or both, decided per function?
5. Library home and language: extend `tools/entity_gen` into the shared library,
   or a new tool that `entity_gen` uses; Elixir as for step 1?
6. Vacuous invariants (`OneCalcNodePerCalcId` on calc_graph): accept a declared
   abstraction (the ghost `created` counter) as its translation, or waive it?
7. Ordering against D-127 stage 0. The staged plan put these spikes after stage
   0; the owner's instruction makes them next priorities. Confirm that S2 and
   S4 start before stage 0 (neither uses its output).
8. The division parse artefact of lowercase cross-spec calls: repair it in our
   loader, report it to the Allium maintainers, or both? (No upstream contact
   is made without the owner's go-ahead.)

### Decisions (owner, 2026-12-14)

The defaults applied in S2, S3 and S4 are confirmed for all nine decision points:
0 sequences and conditional bindings allowed; 1 transition coverage across all models
tagged with a spec; 2 no frame check for now; 3 dropped fields skip the clause with the
drop reason; 4 black boxes and time are skipped and listed; 5 the library stays in
`tools/contract_check`, Elixir, with every code file under 500 lines (so the tool is
split into a library and thin commands); 6 vacuous invariants are reported and waived,
never accepted; 7 closed (S2 and S4 ran before stage 0); 8 parse artefacts are repaired
in our loader, with no upstream contact. The `if` guards of `ensures` read the pre-state
(S3a note, section 3).

## 7. What this plan does not establish

- No spike was run. The only Quint command run was `quint typecheck` on the
  probe module (1.5, 2); simulation of an observer module, the `--step` and
  `--init` options on it, and its run time are [unverified].
- The coverage figures of 1.4 are [estimate]s from a hand classification of
  census output; the census scripts are in the scratch directory, not reviewed.
- The two-state reading of `ensures` (left side new, right side and conditions
  old) is inferred from the spec text; the Allium language reference was not
  read for it [unverified].
- What `allium analyse`'s "invariant verification" does was not examined; it
  reported no invariant finding on 02b.
- Nothing here is exhaustive: all checks planned are on simulated runs and on
  committed traces. The "exhaustive on the instance" strength needs Apalache or
  TLC, and no exhaustive verdict exists on any model in this repository (TLC
  spike blocked, `docs/design/tlc-spike.md` on branch `worktree-tlc-spike`, not
  read here).
- Only specs 02 and 02b and two models were measured; other specs may use other
  forms (for example durations, sums over sets, string operations).
- The Elixir back end is never a proof of the code; it is sampled evidence over
  the states the replay adapters produce.
- Effort figures are [estimate]s.
