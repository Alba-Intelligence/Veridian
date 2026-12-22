# Protocol models (Quint)

Rules for models and specs, authority and the traceability tags:
`docs/design/spec-and-model-policy.md` (D-055). The full gate is
`devenv shell -- veridian-spec-check`; `models/trace_check.sh` is its
traceability part.

Layout (D-120): each model sits in a group directory that matches its spec
chapters, `models/<group>/<stem>.qnt` (calculation, collateral, compute, config, risk); the
stem is the file name without the directory and is unique. `entities.qnt` and
this README stay at the root. Imports between models use the relative path
(`from "../entities"` from a group directory).

## Shared entities (`entities.qnt`, D-117; generated projection, D-127)

Today `entities.qnt` is written by hand. It holds the entity types (ids are `int` aliases; workers and users
are `str`), the sentinels, the shared `Life` enum and the universe builders. An
alias erases to its base type in ITF traces, so the traces do not change.
Each model imports it and exports it: `import entities.* from "../entities"`,
`export entities.*` inside the model module, then sizes its universes with a
builder, e.g. `val HOSTS: Set[HostId] = hostsOf(5)`, or declares a `const` of an
entity universe as `NAME: Set[Type]` (USERS and RELEASES are instance constants).
The module has no `const`: a parameterised shared module cannot be re-exported
(QNT404/QNT500). The registry comments `// universe: NAME Type` in `entities.qnt`
name the universes the gate checks; a model may not redefine an entity type.
The gate is in `spec-check.nix` (`veridian-quint-check`): no `const` in
`entities.qnt`, no model redefines one of its types, and each model in
`entities_migrated` imports it and declares each registered universe it has as
`NAME: Set[Type]`. Instance, scenario and timing files import entities through
their model.

D-127 (`docs/design/structure-and-behaviour-single-sourcing.md`;
`docs/design/spec-and-model-policy.md` section 11, accepted 2026-12-13) makes the
Allium spec the source of structure: entities, fields, status values and relations
are written once, in Allium. The Quint types are meant to be a generated
projection of them: ids as bounded ints, fields the protocol does not read
dropped, and each drop declared with a reason in a mapping file. The entity
generator (`tools/entity_gen/`; see `tools/README.md`) is run by the gate
(`models/generated_check.sh`, part of `veridian-spec-check`), but only to check
that its output for spec 02, `models/generated/calculation_graph_types.qnt`, is
fresh. `entities.qnt` is still hand-written and no model imports the generated
types yet. Generated files all start with the marker line `// GENERATED FROM
ALLIUM: do not edit`; the gate fails if one is stale, edited by hand, or if the
marker appears elsewhere. The other generated files in `models/generated/`
(`*_transitions.qnt`, `*_contracts_*.qnt`, `*_invariants.qnt`) come from
`tools/contract_check/` (see `tools/README.md`) and are checked the same way. No
generator is proven: the gate checks freshness, not correctness.

## How a model relates to its Allium spec (D-127)

- Behaviour is written here: the actions, interleavings, fault rules and safety
  and progress properties of a modelled protocol. For the behaviour a model covers,
  the model is authoritative (`docs/design/spec-and-model-policy.md` section 2).
- The spec keeps a short domain paragraph for reviewers who do not read Quint, and
  `-- model:` tags that name the elements below. Each element here carries a
  matching `// spec:` tag (policy section 3). `models/trace_check.sh` checks that the
  tags pair up by name; it does not compare meaning.
- Structure (the entity types) comes from the spec, not from this README; see
  "Shared entities" above.
- A rule that no model covers stays in the spec, tested through propagate
  obligations (policy section 10).
- The workflow for a protocol that gets a model is in policy section 11.

## Ordinals are 0-based (D-121, amended)

The whole-repository convention (Julia conversion helper, Elixir and wire rules,
known gaps) is in `docs/design/ordinal-conventions.md`; this section covers the models.

Every dense id universe in a model is 0-based and built by `idsOf(count)` (or a
typed builder such as `reqsOf(3)`), never a literal `Set(...)` and never `1.to(n)`.
Instance files pass builder calls, e.g. `CALC_NODES = calcNodesOf(4)`.
A `universeDense` invariant (universe equals `idsOf(size)`, in `safety`) exists only
where the universe is a literal or an instance parameter: ephemeral_tier,
shared_inputs, bundled_dispatch, calc_graph, release_gate, release_impact,
scenario_register. host_supply, dispatch_calc_store and calc_store_fence build their
universes with a builder in a `pure val`, so the invariant would be a tautology
there and is not added.

"None" is a named negative constant: `NO_HOST`, `NO_ALLOC`, `NO_WORK_ITEM`, `NO_CALC_NODE`,
`NO_KEY` (all -1, entities.qnt) and `NO_RESULT` (calc_graph, -1). Zero is never
"none". A first id is tested through `firstId`, `isFirst(id)` or `lastOf(count)`.
Counts, attempts, epochs, times and fault-selector rolls are not ids; a line that
the lint would flag but that is one of these carries `// ordinal-ok: <reason>`.
Tags in use: the two fault rolls (`bundled_dispatch.qnt:352`,
`dispatch_calc_store.qnt:412`), and the literal id maps (`Map(0 -> ...)`: calc_graph
INPUT, ephemeral_tier PRE, shared_inputs SHARED_INPUT_DEPS and NEEDS, host_supply
ARRAY), 25 lines in all.

The lint is `ordinal_lint` in the entities block of `spec-check.nix`. It strips
comments before matching and reads the tag from the original line. It rejects an
untagged: `.to(` outside `entities.qnt`; literal int `Set` for a registered
universe, typed or not; `.get(0)`; tuple key `((0, ...))`; Map key `Map(0 ->`,
`, 0 ->` or a line starting `0 ->`; record field `name: 0|1`; comparison
`id ==|!=|>=|<=|<|> 0|1` and the mirrored `0|1 op id`. Id-like names: `n h w calcNode
host alloc workItem wi t req r release version id key rel tid rid`, plus any camelCase
name ending in `Id` or `Key`. A grep error (status 2) fails the gate; no match
(status 1) is normal. Its self-test has one negative control per rule class, each
of which must be rejected with status 1, and a clean line with a comment and a tag
which must pass.

What the lint cannot see: a literal non-first id such as `== Set(1)`; a first id
held in an alias (`val z = 0` then `x == z`); bare names outside the list (`k`, `d`,
`time`), which are step ordinals or time by policy; ids built by arithmetic; a
two-line comparison; and any name not in the list. Its patterns are checked by
the self-test only for the listed forms.

Request and version ids are 0-based. The INPUT and RESULT values of calc_graph are
content (input versions, result hashes), not ids, and keep their values.
`DAYS` in pnl_explain is calendar time and keeps its literal range.

`bundled_dispatch.qnt` models bundled dispatch of spec 07 (D-044, D-045):
work items, workers, results in flight, heartbeat loss declaration (including a
false timeout), process death and one calculation store transaction per bundle. A stop
counts an attempt only against its attributed work item (D-094): on a host loss the running work item, and nobody
when nothing started; on a process exit the running work item, or when nothing
started the work item due next. Every other held work item is requeued uncounted. A
process exit is announced to the control plane at once (`procDies` is
WorkerExited); a heartbeat loss (`declareLost`) can still follow a live process.
Fault budget: a process exit spends two faults (the dead process and the lost
host), as before.

`shared_inputs.qnt` models the shared inputs of a plan (spec 02e, D-077): shared inputs
declared in stages, computed once, their payloads held once per host in a cache,
and dependents given only to hosts that already hold the shared inputs they need, in
bundles that need the same shared inputs. Instance `inputs` is the behaviour; each
`inputs_mutant_*` removes one control and the gate requires it to break the
property that guards it (`no_layers`, `every_host_computes`, `cold_hosts`,
`mixed_bundles`, `no_cache`). Size: 4 shared inputs in two stages, 6 positions, 2 hosts,
bundle of 2. Not modelled: which calculation nodes are shared inputs, the fan-in fallback, payload
size, cache eviction, host loss (open questions in spec 02e).

`dispatch_calc_store.qnt` splits the dispatch of spec 07d from the calculation store
of spec 02b: the calculation store (calculation node state, dispatch count, calculation nodes held back for
capacity) and the dispatcher (bounded work queue, workers, bundles, timeouts).
Instance `dispatch_calc_store` is the behaviour; `dispatch_calc_store_mutant_no_room`,
`_no_guard`, `_send_counts`, `_no_held_back` and `_count_all` are negative
controls. A process exit (`workerExits`) counts an attempt only against its attributed work item (the running
work item, or the work item due next when nothing started); a host loss (`hostLost`)
counts an attempt against the running work item only, and nobody when nothing started. Every other
held work item is requeued uncounted (`countsOnlyAttributed`, mutant `count_all`).
Size: 3
calculation nodes, 2 workers, bundle of 2, work queue capacity 1, 2 dispatches per calculation node. Not
modelled: time, priorities, builds, memo hits, recycling, purged payloads. The
witnesses use `--step=deepStep` (rarer faults): with `step`, random runs lose
both workers before the graph settles. Each action is one event of the code: taking a bundle
also releases the held-back calculation nodes that now fit (HeldBackCalculationNodeDispatched); the
last report of a bundle also commits it; a count requeues the work item in the
same step; a timeout retry is cleared by progress (code: forget_timeouts).
Not modelled: a failed release write (the code retries it; a unit test covers
it). A control-plane restart (`cpRestart`, one per run) is one atomic event:
every work item, held-back calculation node, worker timer and retry is dropped, every worker is
a new idle process, and the calculation store is kept. With `RECOVER` every computing calculation node
is queued again, uncounted: attempts unchanged, no start assumed, capacity
bypassed (as for a retry). Mutant `no_recover` leaves the computing calculation nodes with no
work item (`computingHasWorkItem`). Bug g, a crash committed in the calculation store whose
requeue was lost, is now reachable as crash-then-cpRestart (`crashThenRestartTest`);
the double count after a lost commit reply is modelled in `calc_store_fence.qnt`. A
restart also re-offers held-back calculation nodes, so it is a second release route:
`notRefusedSettled` is violated by the no_held_back mutant through a restart.
Fresh calculation nodes wait while older calculation nodes are held back. `notRefusedSettled` (a calculation node was held back
and all settle) is the witness that shows the held-back gap; `notAllSettled`
alone is also violated by runs that never hold a calculation node back.

`calc_store_fence.qnt` models idempotent calculation store writes (D-104, specs 02b, 07d): a
write may commit while its reply is lost, and the dispatcher retries it. Each
work item has a fencing key, unique for ever; the calculation node keeps its current one. A
write with the current key applies; a retry of a committed write answers
replayed and changes nothing; any other is stale, and the dispatcher follows the
calculation store. Writes: release (first dispatch), the crash write of a process exit or a
timeout (it carries the next work item's key), the commit; each answered, committed
with the reply lost, or not committed with the reply lost. Also: retry, the drop
of a timeout retry by progress, one restart, and a worker that exits after its
report while the commit is in doubt (`reportedWorkerExits`, D-106: the work item
follows the calculation store, no write). A process exit reuses a pending crash write of
its work item. Instance `calc_store_fence` is the
behaviour; `calc_store_fence_mutant_no_fence` ignores the keys and must violate
`countedOncePerKey` and fail `lostCrashReplyTest` and `lateSuccessTest`.
Witnesses: `notReplayed`, `notStaleDiscarded`, `notAllSettled`. Size: 2 calculation nodes, 2
workers, bundles of one, 2 dispatches per calculation node. Not modelled: bundles of more
than one, recomputation, rejections, the start write, capacity. No replay
adapter yet (increment 3b).

`host_supply.qnt` models the compute hosts of increment 6 (specs 07b, 07c, 07d;
D-102, D-103, D-111 (4), D-112, D-113): host lifecycle, heartbeat and reply, the
host's own self-fence, fence orders, loss, rejoin under a new id, allocation
capacity and release, and one control-plane restart after which the hosts of the
previous run are not marked gone: each is declared gone (reason `previous_run`,
with no attempt counted, no list of earlier ids kept, D-115) when its first heartbeat or
ready arrives, and is fenced then. A host is known to a run once it joined in it.
Instance `host_supply` is the behaviour. Each
`host_supply_mutant_*` is a negative control that must violate the property the
gate names: `accept_gone_heartbeat` (`goneNeverServes`, `oldRunNeverServes`),
`no_self_fence` and `timeout_equal_cp` (`selfFenceFirst`),
`release_on_zero_live` (`releasedOnlyWhenJobEnded`),
`duplicate_restart_work_item` (`oneOpenWorkItem`), `restart_keeps_assign`
(`noWorkItemOnDeadId`), `room_ignores_retired` (`withinArray`), `thaw_no_fence`
(`noExecOnGoneAfterDue`). `retired_guard` (the retired guard on a self-fence,
D-114 resume) is caught by the scenario `resumedRetiredStopsFirstTest`; random
runs do not reach it. `presence_gated_fence`, `lost_frees_retiring` and
`count_gone_in_array` are caught by the scenarios in `host_supply_scenarios.qnt`
(`restartFencesHostTest`, `retiringLostStaysDownTest`, `rejoinAfterFenceTest`);
`resumedDueStopsFirstTest` and `resumedLostStopsFirstTest` catch `thaw_no_fence`
(D-114: a resumed host stops itself first). `reply_at_arrival` by `replyArrivalTest` in `host_supply_timing.qnt`, since that
scenario cannot reach its end on the behaviour (the timer is then due).
Witnesses (meant to be violated): `notRejoined`, `notArrayServing`,
`notReleased`, `notRestartedAndServing`, `notFencedByOrder`. Finding (D-115, not
fixed; the user decides): `notStaleFencedPlaceFreed` is violated. A host of the
previous run that fences itself at the restart (its connection drops) never
contacts the control plane again, so nothing declares it gone and its place
stays taken; a restart can then leave an allocation with no free place until the
grid ends the job. Size: 5 host ids,
2 allocations (one host; an array of two), 2 work items, one restart. Not modelled:
more than one worker per host, bundles, priorities, memory, walltime, EOD
alerts, delays (in-flight messages have no bound), counts and attempts (see
`calc_store_fence.qnt`). Simplifications: the CP's work item key is the calculation store key; a
frozen host is fenced by its no-reply timer (its supervisor is not frozen); a
fence order and a connection loss are obeyed by a running host only. Work items are
a set of `{t, h, k}` (h = -1 while queued), so a calculation node's open work items are counted;
a set cannot hold two work items with the same key, so `duplicate_restart_work_item`
mints a fresh key. `noAcceptFromDead` restates the accept guard; the
`accept_gone_heartbeat` control does not violate it, so it has no control.

Replay: `control_plane/test/veridian/dispatch_calc_store_replay_test.exs` drives the
traces through the real Dispatcher with `Veridian.Test.DispatchCalcStoreAdapter`
(20 random and 5 mutant fixtures). The finding that changed the model (the
first version was coarser than the code) and its decision are in D-097; the rule
behind it is in `docs/design/spec-and-model-policy.md`, section 9.

Run with `devenv shell -- veridian-quint-check` (random simulation, offline;
`VERIDIAN_QUINT_RUNS` sets the runs per check, default 20000). The simulator
samples runs; it does not prove anything. `quint verify` is not part of the gate;
see "Exhaustive checking (status)" below.

Size: 5 calculation nodes, 2 workers, bundle size 2, 2 crashes per calculation node, at most 2 faults
per run. Not modelled: priorities, builds, memo hits, time, backpressure, host
presence, recycling.

## Result (2026-11-17, 20000+ runs per check)

| Instance | `safety` | `noOrphanedReport` | all calculation nodes settle |
|---|---|---|---|
| `dispatch` (the system, D-056) | holds | holds | reachable |
| `dispatch_mutant_no_reap` (negative control, not behaviour) | holds | **violated** | not checked |

`safety` is: a worker never holds more than the bundle size, a completed calculation node
stays complete, a calculation node is committed at most once, and an assigned work item always
belongs to a worker not declared lost.

**Finding, resolved (D-056).** The first version of spec 07 said a worker's
death crashes only the work items it still holds, while `BatchedCalcStoreWrite`
records a bundle's completions in one transaction after the last report. If the
host was declared lost between the first report and the commit (a real death,
or a false heartbeat timeout), the reported calculation nodes were neither held nor
committed and stayed reported for ever. Shortest case found: bundle {0, 1};
calculation node 1 reported; host declared lost before calculation node 0 is reported.

Spec 07 now keeps a reported result on its work item until the bundle commits, and
a lost worker's reported-but-uncommitted work items are crashed like the held ones
(the graph retries; recomputation is cheap by memo, and a late result from the
lost worker is ignored). `dispatch_mutant_no_reap` is the old behaviour kept as
a negative control: the gate requires it to violate `noOrphanedReport`.

## Exhaustive checking (status)

The default gate checks by random simulation (`quint run`) and runs the scenarios
(`quint test`). It calls `quint verify` only for the Veil set, and only when
`VERIDIAN_VEIL=1` is set (below). A `quint verify` result holds for the instance it
was run on, and not beyond it.

**Apalache: packaged, not in the gate.** `nix/apalache.nix` builds Apalache 0.63.0
from the upstream release zip, pinned by hash, with a JDK on its path (D-125).
`devenv.nix` adds the package to the shell (lines 11 and 45). Two versions are in
play and the choice is open: Quint 0.33.1 asks for Apalache 0.62.4, and when its
own copy under `$QUINT_HOME` (default `~/.quint`) is missing it downloads that
release with no hash check. Which copy a `quint verify` run inside devenv uses has
not been checked. Recorded runs:

- 2026-11-17, `quint verify models/compute/bundled_dispatch.qnt --main=dispatch
  --invariant=safety --max-steps=10`, in a scratch `QUINT_HOME`, with Syncthing
  running, using Apalache as Quint downloaded it (0.62.4 is the version Quint asks
  for; the run's version was not logged). It works, but the cost grows with depth:
  after about 13 minutes it had checked states 0 to 7 and was part way through
  state 8, each state slower than the last. Stopped there. A complete run of this
  model needs 16 or more steps, so exhaustive checking of this instance at useful
  depth is not practical.
- 2026-12-10 (`docs/design/open-tasks.md`, under "Shared entities (D-117) done;
  open points"): `quint verify` with Apalache 0.63.0 on `host_supply` with the id
  aliases, `--invariant=withinArray --max-steps=2`, 21 s. Deeper bounds are not
  recorded.

Not tried: a smaller instance for `verify` only (for example 3 calculation nodes
and one worker) at bounded depth; the TLC backend; `--inductive-invariant`.

**Veil: opt-in, `VERIDIAN_VEIL=1`.** The gate then checks the safety property of
`shared_inputs`, `release_impact` and `scenario_register` exhaustively with
`quint verify --backend veil` on their instances (`spec-check.nix`, D-125). It needs
`veridian-lean-build` (`nix/veil.nix`) to have built the Lean side first. A failure
to give a verdict fails the gate; there is no fallback to simulation. Recorded
(2026-12-12, `docs/design/veil-spike.md`):

- `shared_inputs`: 87,657 states, no violation; 13 s for a repeated identical check
  once compiled. Its two mutants each gave a counterexample in 46 s.
- `release_impact`: 3,145 states, no violation (381 s on the first run).
- `scenario_register`: 14,553 states, no violation (54 s).
- Gate with the flag: 2778 s and 2188 s (first and second run, 2026-12-13), against
  1083 s without it (2026-12-12). The flag stays off by default; use it for
  exhaustive evidence before a release, not for speed.
- Refused or not finished: `host_supply` and `bundled_dispatch` are refused
  (assignments that read each other through a helper definition);
  `calc_graph_instances` ran 29 minutes at 9.8 GB without finishing;
  `calc_store_fence`, `release_gate` and `ephemeral_tier` stopped at the 20-minute
  cap; `pnl_explain` failed to elaborate.

TLC and `--inductive-invariant` are untried.

## `collateral_call.qnt`: the collateral call lifecycle (specs 32c, 32c-b)

`models/collateral/collateral_call.qnt` is authoritative for the transition system of
a collateral call (issued, agreed, disputed, settlement instructed, confirmed, failed,
re-instructed, superseded) and for the derived balance and balance break. Its
helpers are in `collateral_call_defs.qnt`; its must-fail scenarios are in
`collateral_call_scenarios.qnt`, which `veridian-spec-check` runs both ways (each
must-fail case has to fail). The Allium contract is `specs/collateral/32c-collateral-call-lifecycle.allium`
and `specs/collateral/32c-b-collateral-call-settlement.allium`.

## `release_gate.qnt`: the production release gate (specs 05, 21)

Models releases that are submitted and then evaluated at a separate step,
validations that expire, are withdrawn or replaced, benchmark breaches, one
active release replaced atomically, and the independence rules (release
author and reviewers, validator and model owner or first author, breach
reviewer and owner). Two releases, two models, four users; each release names
the model versions it adds or changes, and the gate looks at those only (D-058).

Result (20000+ runs per check, random simulation):

| Check | Expected | Result |
|---|---|---|
| `safety` (one active release, reviewed releases, gate held at activation, validator and reviewer independence, no gate refusal without a change) | holds | holds |
| `gate_mutant_no_gate` against `gateHeldAtActivation` | violated | violated |
| `gate_mutant_no_supersede` against `oneActive` | violated | violated |
| `gate_mutant_no_review` against `reviewedProduction` | violated | violated |
| `gate_mutant_all_models` (the gate as before D-058) against `noGateRefusalWithoutChange` | violated | violated |
| witness `notActivated` | violated | violated (a release can be activated) |
| witness `notRefusedByGateAlone` | violated | violated (a release that changes a model can be refused by the gate alone) |

The safety properties follow from the guards in the actions, so they hold
largely by construction; the model's main value here is that it fixes the
semantics (evaluation is atomic and replaces the previous active release in one
step, which is a requirement on the Elixir implementation: check and
activation in one transaction) and that the mutants show each property would
notice the control going missing.

**Design consequence found, then decided (D-058).** With the first version of
the gate, every release carried every model version, so a validation that was
expired, withdrawn or had an open breach blocked every new production release,
including one that changes nothing about models, such as a calendar fix; with
no overrides (NoOverrides) nobody could release it. The user chose to gate only
the model versions a release adds or changes. `gate_mutant_all_models` keeps the
old behaviour as a negative control.

## `calc_graph.qnt`: the calculation graph against its calculation store (spec 02)

Models three requests with two evaluation steps each. Step A depends on the
request's input; step B on A's result. A calculation node's calc_id is its identity: A from
its input, B from A's result hash (early cutoff). Two inputs give the same A
result, so their B steps meet in one calculation node. Covered: binding a ready step (new
calculation node, memo hit, attach to an in-flight calculation node, purged payload, failed calculation node),
dispatch, success, crash and retry, rejection, payload ageing and
rematerialisation, ringfenced step failure, cancellation. Not covered: planning
and expansion, bitemporal resolution, data classes, work queue capacity, wall-clock
time (a timeout is a crash, ageing is nondeterministic), the worker protocol
(see `bundled_dispatch.qnt`). Every action is one atomic calculation store step: the unique
calc_id and the conditional state change happen in one transaction, a
requirement on the Elixir implementation.

Instances: `calc_graph_fixed` is the behaviour (D-062). The
`calc_graph_mutant_*` instances are negative controls: `no_stampede`, and
`dup_remat` and `remat_broken`, which are spec 02 as it was written before
D-062 (the two findings below).

| Check | Expected | Result |
|---|---|---|
| `safety` on `calc_graph_fixed` (attempts bounded, one calculation node per calc_id, one computation in flight, one recomputation in flight, no recomputation of an irreproducible calculation node, done steps sound, ringfence, request states agree) | holds | holds (20000 runs) |
| `calc_graph_mutant_no_stampede` against `oneInFlight` | violated | violated |
| witnesses (unfulfilled request, memo hit, attach to a computing calculation node, rematerialisation, retry then success, failed calculation node) | violated | violated |
| the five scenarios on `calc_graph_fixed` | pass | pass |
| `purgedTwiceTest` on `calc_graph_mutant_dup_remat` | fails | fails |
| `brokenCalcNodeTest` on `calc_graph_mutant_remat_broken` | fails | fails |

Random simulation does not reach the deeper sequences (about 20 specific steps:
a fulfilled request, shared B calculation node, a purged shared calculation node), so those are replayed
by scenarios (`quint test`), not found by chance.

**Findings, adopted by the user (D-062)**; the spec and the model are changed,
the old behaviour stays as the two mutants above:

1. *Stampede control for a purged payload is not enforced.* Every step binding
   to a purged payload raises a recomputation, and the dispatch rule only checks
   that the payload is purged: n waiting steps dispatch n recomputations
   (`purgedTwiceTest`: 2 against 1). The spec text says one.
2. *An irreproducible calculation node still triggers recomputations.* A step binding to a
   calculation node already marked irreproducible is set running and a recomputation is
   dispatched, though the calculation node can no longer serve results
   (`brokenCalcNodeTest`). The step is now abandoned at binding.

**Gap left by adopting finding 1, not yet modelled:** with a single in-flight
recomputation flag, a recomputation that is lost (worker crash, timeout) would
leave the waiting steps waiting for ever. A lost recomputation must clear the
flag and be retried up to `max_attempts`, then fail the waiting steps. Recorded
as a spec 02 open question; the model has no action for it yet.
