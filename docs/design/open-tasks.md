# Tasks marked for later

Tasks the user has asked to keep for a later session. Not decisions: a decision
is recorded in `decisions.md` only after the user answers. An entry is removed
when the task is done and its outcome is recorded elsewhere.

## Spike: a code-defined DSL for batches and sensitivities (user, 2026-12-11)

Goal: define a batch such as "every day at 9 PM, for the bond positions of book BK,
USD 5-year swap-curve sensitivity for bumps of +/- 1, 5, 10 bp, all results available
by 3 AM next morning" as code in a release (D-012, D-016), in ONE language (no Python).
Plan: see the conversation summary below; deliverable of the spike is a design note
`docs/design/batch-dsl.md`, an Allium delta for 06 (schedule definition: scope,
measures, deadline), a small Julia prototype package and tests, then a decision.
Decided (D-122, user): Julia is the single configuration language, as typed
constructors evaluated at release verification in a sandbox (spec 31), producing a
canonical hashed definition that Elixir only consumes; scope by regulatory perimeter
(desk, book, legal entity; "BD" = bonds of a bond desk); the deadline is hard, with
escalation, and is planned BACKWARD like a Gantt chart (latest start times from the
deadline through the dependency graph, slack, early warning when projected
completion passes the deadline, refusal at release time of a schedule that cannot
fit). The user's Elixir LP DSL (dantzig 0.2.0, MIT, HiGHS 1.9.0 CLI binary from the
Julia artifact, LP-text file exchange) was read, read-only, on 2026-12-11: it supports
continuous, integer and binary variables, but has no solver timeout or options, raw
variable names in the LP text, a compile-time binary download (needs approval),
a stale README, and a global process-dictionary environment. Verdict for us: do NOT
depend on it for v1. Plan the deadline backward with the critical-path method plus
list scheduling (no solver); if a solver is ever needed for host-count optimisation,
use JuMP + HiGHS on the Julia side (one language for models). Revisit after the spike
with real job counts.
Fits: 02e shared inputs (the bumped curves are computed once, stage 1, and shared by
all positions), 03 run instants (Julia), 06 schedules, deadlines and escalation,
05 releases and review, 24 impact.

D-127: the 06 schedule definition goes to Allium entities; the run and deadline protocol goes to the planned 06 model (D-127 section 3, parts 1 and 2).

## 0-based ordinals: state it, enforce it (D-121, user 2026-12-11)

Planned after the restructure lands; one small increment, cheap steps first.
Status: increment A (steps 1 and 2: models, the lint, the adapters' id maps) is implemented on
`worktree-ordinals-zero-based` and awaits the gate. Steps 3 to 6 (wire, Julia, Elixir, adapters'
bijection tests) are open; increment B covers the wire and persisted attempt numbers (D-121).
Increment B, status: B1 done on `worktree-ordinals-b` (awaits the gate): the wire work item id is
0-based (0 to 2^53-1, `worker-wire.md` section 1.1), in Julia (`Messages.jl`) and Elixir
(`Wire`, `Dispatcher.Enqueue.queue_work_item/6`, `Host.Pool` worker refs `host/0`), with the golden
vectors `julia/VeridianWorker/test/fixtures/work_item_vectors.json` read by both test suites.
B2 (persisted attempt numbers) done (`worktree-ordinals-b2`, commit 2be26d8).
B3, status: implemented on `worktree-ordinals-b3`, awaits the gate, tests not run in
this session: the one Julia conversion pair `ordinal_to_index` and `index_to_ordinal`
(`julia/VeridianResults/src/ordinal.jl`) used at the decoder's Arrow sites; the Julia
lint `julia/ordinal_lint.jl` in the three packages' test suites (rules and self-test
controls there); Elixir bijection tests for the calc graph request map, the dispatch
calculation store and calculation store fence node maps (`control_plane/test/veridian/ordinal_bijection_test.exs`);
the convention and grep recipes in `docs/design/ordinal-conventions.md`. Open after B3:
the Arrow list offsets (`decode_untagged`) are not verified against Arrow.jl, and the
Elixir side has review only (no gate).
1. State: D-121 (done), header of `models/entities.qnt`, policy doc, glossary entry
   "ordinal (0-based)" in `vocabulary.md`, a "conventions" section in
   `docs/design/worker-wire.md` listing every ordinal field as 0-based.
2. Models: `firstId`, `lastOf(count)`, `isFirst(id)` in `entities.qnt`; no raw `.to(`
   or `== 0` / `== 1` on an id outside `entities.qnt`; tag the two `1.to(12)` fault-selector
   rolls (`bundled_dispatch.qnt:352`, `dispatch_calc_store.qnt:412`) with `ordinal-ok`: they
   roll a fault, they are neither ids nor attempt counts; a universe invariant (universe equals `idsOf(size)`) in each model whose universe is a
   literal or an instance parameter (seven models; host_supply, dispatch_calc_store and calc_store_fence
   build theirs in a pure val, so the invariant would be a tautology and is not added); lint in the entities gate with an allow tag; two negative controls
   that must fail the gate (a `1.to(n)` universe, `== 1` as first-entity test).
3. Wire: shared golden JSON vectors read by Elixir and Julia, always including
   ordinal 0, each side asserting the first element maps to its own first slot;
   Julia converts in one helper pair only.
4. Julia: lint failing on literal `[0]` / `[1]` indexing in `julia/*/src` without an
   allow tag; prefer `firstindex`, `eachindex`, `begin`, `end`.
5. Elixir: grep and record uses of `Enum.at`, `elem`, `List.first` on ids or ordinals.
6. Adapters: per adapter, a test that the model-to-real id mapping is a bijection and
   model id 0 maps to the first real entity created.
First check which ordinals really cross the wire (the Julia scan so far covered
19 of 34 files and found none; `worker-wire.md` mentions none).

D-127: generated Quint id universes must be 0-based and covered by the ordinal lint (D-127 section 3, part 1, projection).

## Vocabulary rename of core concepts (D-123, user 2026-12-11)

Status: ordinals A and B done; R1 (ledger to calculation store) and R2 (node to
calculation node) done and merged (`rename-r1-table.md`, `rename-r2-table.md`; R2
chunk C, the docs prose pass, is still open). R3 (ticket to work item, the dispatcher's
queue to work queue; `rename-r3-table.md`) applied in chunks A (Elixir, Julia, wire),
B1 (models, nix), B2 (specs, tools), C (docs); gates and audit pending. Remaining: R4
result store and the worker glossary entry. Each stage: table first, one agent,
independent audit, full gates, Veridian port.

Rename as one increment, like vocabulary steps 1 and 2 (table, one Haiku agent,
independent audit against the table, gates, traces regenerated, never hand-edited):
node to calculation node (`calc_node`, `calcNode`); the dispatcher's queue to work
work queue (done in R3 with "ticket" to "work item", vocabulary group 1);
calculation store to calculation store (specs 02b/02c/07d, models `dispatch_calc_store`,
`calc_store_fence`, `calc_store.ex`, adapters, tests, file and module names, mutant names);
result files named result store; worker defined in the glossary with host and
allocation. Heavy: `calc_store` appears in many file names, so plan the file renames
(`git mv`) and the trace and fixture directory names together with the Veridian
port. Sequence: after the 0-based ordinals increments A and B.

## Next increments after the vocabulary step 2 (D-120, 2026-12-10)

1. Done (D-120): `models/` and `specs/` restructured into chapter subdirectories.
2. Documentation spike: key principles (the principle of minimum surprise, D-124, first, with
   reviewer-first vocabulary and 0-based numbering shown as its consequences), architecture, whys and why-nots per area (mine D-001 to D-120; mark gaps), generated API docs, `veridian-docs` local script before commit.
3. Vocabulary groups 1 to 6 (see `vocabulary-handoff.md` section 4); follow-ups out of step 2's scope: `julia/VeridianWorker/src/Loop.jl:6` docstring "charges", `tools/test/fixtures/two_terminals/order.allium`, `tools/test/spec_diagrams_test.exs`, and the docs worker-wire, bcbs239-mapping, data-sources, representativeness, test-plan, guide/01.
4. Veridian port of the vocabulary steps 1 and 2 is waiting on the lean-ctx copy guard (user to lift or run the copy).

## Gap review against a regulated financial institution's internal platform (marked 2026-11-17)

Use the advisor model and its knowledge of a regulated financial institution's internal platform
environment to identify major gaps in the current specs (`specs/`, source of
design intent: `veridian_research.md`). Then discuss with the user what to
specify on our side; nothing is added to the specs before that discussion.

How to run it:
- Hand the advisor the spec list and the design summary, and ask for gaps by
  area (risk model, data, orchestration, user tools, controls, operations),
  each with a reason and how that platform handles it.
- Treat its knowledge of that platform as public-source hypotheses, not facts about that
  institution's internal system: mark each claim as known, inferred or unsure, and
  check material ones before any spec depends on them.
- Output: a ranked gap list for the user to discuss; no spec edits, no
  decision entries, until the user chooses what to specify.

Status 2026-11-18: the list is written, `gap-review-2026-11-18.md` (12 gaps,
checked against the specs). The discussion with the user is still to come;
this task stays open until the user has chosen what to specify.

## Spec and model file size (user rule, D-101)

All spec files (Allium, Quint, Alloy if adopted) target between 300 and 500
lines. This replaces the earlier upper limits of D-065 and D-070. On 2026-12-07:
38 of 58 Allium specs and 6 of 11 Quint files are under 300;
`dispatch_calc_store.qnt` (558) and `bundled_dispatch.qnt` (535) are over 500.
Bring files into range together with the reorganisation task below, merging
small files by subject. Do not pad a file, or join unrelated subjects, to reach
the lower bound. New material goes into a new file rather than pushing one over.

D-127: modelled protocols' Allium text shrinks (D-127 section 3, part 2), so splitting those specs is wasted. Split the models first, since the generator emits their types; split only non-modelled specs.

## Alloy 6 trial on separation of duties (marked 2026-11-28)

A time-boxed trial of Alloy 6 as an addition to Allium and Quint, not a
replacement. Not started; no decision to adopt (D-087 stands). Parked by D-127 (revisit condition in the design document, alternative 3).

Scope: one Alloy model of users, service identity ownership, role grants and the
four-eyes rules (specs 04, 04b and the approval rules of 05, 06b, 13, 21, 29b,
30b). Question: can one person control both sides of any approval? Not for the
protocols (Quint) or for amounts and numerics.

Adopt only if it finds a real defect beyond the two below, or checks the rules
cleanly at a useful size and stays small enough to maintain. Record the result
by a decision entry either way. Adopting needs: an authority rule against
Allium (extends D-055), tags in `trace_check.sh`, a gate step, and a correction
to D-087's reason (Alloy 6 has mutable state and temporal logic, so it can
express concurrency and failure; there it would duplicate Quint).

Answered (D-091): a service identity's owner may approve a grant to it; a
schedule's owner may not sign off the runs the schedule requested.

Design questions still open, found by reading the specs, not tool-checked
(role configuration might block them):
1. The owner of a schedule's service identity (04) may differ from the schedule
   owner (06) and is not barred from signing off its runs. Should they be?
2. `AccessAdministrator` (04) may be a service identity. With a privileged role,
   approved by its owner, it could approve that owner's own requests, if a
   service can pass `freshly_authenticated` (not defined for services). Should
   approvers have to be persons?
3. An operator rerun is open to sign-off by the schedule's owner. Intended?

## Dispatcher: increments and open questions (marked 2026-12-02, D-094, D-095)

Increments (the dispatcher is in `control_plane/lib/veridian/dispatcher.ex`):
- 3a: done (D-095). The Dispatcher process; start times kept in memory.
- 3b: done (2026-12-08). Persist `dispatched_at`, `recompute_started_at` and a ComputationAttempt
  log (a new Ash resource). Also makes the writes idempotent, which closes the
  double count after a database timeout that follows a real commit.
  Done (D-104, 2026-12-08): fencing keys specified (02b, 02c, 02d, 07, 07d),
  modelled (`models/compute/calc_store_fence.qnt`) and implemented in the calculation store and the
  Dispatcher, so the writes are idempotent. The start times are persisted
  (`test/veridian/start_times_test.exs`); a failed start write is alerted and
  changes nothing else. The ComputationAttempt log is written at assignment and
  closed inside the keyed commit or crash (`test/veridian/attempt_log_test.exs`,
  `test/veridian/dispatcher_attempts_test.exs`).
  Left open by the implementation: (i) closed by D-105; (ii) a node
  that was computing before D-104 has no key and is written unfenced; (iii) the
  lost-reply paths of a recomputation have no Dispatcher test of their own;
  (iv) closed: `calc_store_fence_replay_test.exs` replays the model (6 of 20 traces
  are excluded, where the model's takes cannot be set by priority); (v) attempts record release
  `no-release-system` until release intake (spec 05) is implemented and supplies
  the `:release` option; (vi) nothing checks that a model keeps the reduction
  order the worker reports (`sequential-v1`), including BLAS threads; (vii) the build hash is the build the worker registered with;
  (viii) the run environment is stored on each attempt row, not shared.
  Found by the 2026-12-08 review, not implemented: a failed attempt open is
  alerted, not retried (02b and 02c say it is written at once); no node stores
  `computed_by`, and no `ReproducibilityBreachDetected` or environment comparison
  exists (02b, 02c); nothing reads `dispatched_at`, so the 07d timeout branch for
  a node with no work item is absent; the specs give the recomputation start events
  no key, while the code fences them by `remat_key` (spec to be updated).
- 4: done. Julia VeridianWorker with `{:packet, 4}` and JSON wire encoding (D-096,
  `docs/design/worker-wire.md`); tested by the gates `veridian-test`,
  `veridian-julia-test` and `veridian-dialyzer`, and by the end-to-end tests in
  `control_plane/test/veridian/worker/julia_e2e_test.exs`. Work packages:
  1. D-096 and `worker-wire.md` (advisor review).
  2. Worker.Wire codec and tests (gate `veridian-test`).
  3. VeridianWorker package and tests (gate `veridian-julia-test`, both Julia packages).
  4. Port process, PortTransport, Registry and DynamicSupervisor, enqueue with spec, fake worker, tests (gate `veridian-test` and `veridian-dialyzer`).
  5. End-to-end tests and precompile step in code-check.nix (gate `veridian-test`).
  JSON and Arrow downloads need approval; Arrow is not approved, so D-096 uses
  canonical-bytes result files meanwhile.
- 5: done (2026-12-07), the local host supervisor and the rest of the worker link
  (end-to-end failure cases: `julia_e2e_failures_test.exs`):
  - done: the per-host worker pool, `Veridian.Host.Pool` (`lib/veridian/host/pool.ex`):
    fills to `max_workers`, replaces every worker that goes down under a new ref
    (`"<host_id>/<n>"`, never reused), frees a slot only on the Port's `:DOWN`, and
    backs off 1 s doubling to 60 s on failed starts, alerting at 5 in a row. `fence/1`
    stops all workers with zero grace and exits normally. Tested by
    `test/veridian/host/pool_test.exs` (fake worker, manual clock);
  - done: host liveness, `Veridian.Host.Monitor` (`lib/veridian/host/monitor.ex`): a
    silent host (joining, serving or retiring) for 5 s is lost once: presence `gone`,
    one `Dispatcher.workers_lost/4` cast naming the host and its refs, then a fence. A message from a
    gone host (heartbeat, ready, spawn) never revives it: its refs are reported lost
    and it is fenced again. Tested by `test/veridian/host/monitor_test.exs` (manual
    clock). Per-host heartbeat: `Veridian.Host.Heartbeat` casts the pool's refs every
    1 s and stops when its pool is gone;
  - done: `Veridian.Host.Supervisor` (`rest_for_one`): join (announces joining, then
    ready), heartbeat, pool. The pool and the join are `:temporary`, the heartbeat is
    `:transient`, so a fence leaves no child and nothing restarts under the old host
    id; a fenced host rejoins by starting a new supervisor with a new id. Tested by
    `test/veridian/host/supervisor_test.exs`;
  - done: `Dispatcher.workers_lost/4`: each ref is handled as `worker_lost/2`, and work
    is offered once after all of them (HostLost is atomic). Tested by
    `test/veridian/dispatcher_host_loss_test.exs`; the monitor is in the call graph
    test (casts only);
  - done (D-103): the application wiring of the Dispatcher group, the monitor and the
    local host agent (`Veridian.Host.Agent`) under `start_group: true` (not in the
    test environment by default). The monitor's `:on_fence` casts to the agent; the
    agent fences the pool, waits for its `:DOWN`, and joins as a new host id. Tested by
    `agent_test.exs` and `application_control_plane_test.exs`;
  - done: the heartbeat, loss and host-pool settings come from `:control_plane` config
    (`max_workers`, `heartbeat_interval`, `heartbeat_timeout`);
  - not yet: a host that is cut off from the control plane fences itself (increment 6);
  - done (D-099): parent death kills the Julia worker: `prctl(PR_SET_PDEATHSIG,
    SIGKILL)` first thing in `bin/worker.jl` (Linux only; no exit status, no
    polling). Tested by `parent_death_test.exs`. A production system-call filter
    (D-030) must allow `prctl`;
  - done: stderr capture for `log_tail` (worker-wire.md, section 8): each worker's
    stderr goes to `log_dir` through an exec wrapper (same OS pid), `Port.log_tail/1`
    returns the tail, the tail is logged at a terminal event, a clean recycle removes
    the file. Tested by `stderr_log_test.exs`, `port_stderr_test.exs` and the e2e
    test. Persisting the tail into `log_excerpt` waits for 3b;
  - done (D-102, increment 5 work package 4): memory limit (07d
    `MemoryLimitExceeded`). Each host's `Veridian.Host.MemoryWatch` samples its
    workers' VmRSS every `memory_sample_interval_ms` (1 s) and kills an over-limit
    worker, idle or busy, with `Port.kill_for/2` ("memory limit", reported once by the
    Port's failure path). The Julia launch carries `--heap-size-hint` at 80% of the
    limit. The same watch cuts each stderr file over 16 MiB to its last 8 KiB. At host
    start `Veridian.Worker.LogDir` refuses a symlink, a non-directory, a directory not
    owned or not writable (logged error), creates it 0700, and keeps the newest 100
    `*.stderr.log` files. Not yet: cgroup limits (increment 6);
  - done (D-099): runtime setting of the Julia project path: no compile-time
    default outside dev and test; a release sets `VERIDIAN_JULIA_PROJECT`;
  - done: `build` and `result_dir` required outside test (`Worker.Config`).
- 6: Oban, libcluster, simulated Slurm.
  - a host cut off from the control plane must fence itself when heartbeats go
    unacknowledged (not in the spec yet);
  - host lifecycle model must cover registration after loss (the dispatcher refuses a
    worker of a lost host; `models/` does not yet show it).
- Later:
  - Arrow results after approval (f);

Open questions for the user (a, b, c, e, g, h answered 2026-12-03, D-098):
- (a) Done (D-098): only the attributed work item is counted. Still to confirm: with
  nothing started, a process exit counts an attempt against the next work item due and a host loss
  counts no attempt.
- (b) Done (D-098): requeue every computing node without a work item, uncounted.
  Open: the production recipe (rebuild the spec and priority from the planner,
  with 3b). `Worker.Group` is wired into the Application under `start_group: true` (D-103).
- (c) Confirmed: `start_timeout` 60 s, `compute_timeout` 600 s.
- (d) Answered (user, 2026-12-08, D-104): the start is persisted when the node
  starts (`dispatched_at`, `recompute_started_at`), one write per node, against
  D-044's per-bundle writes. Default: recovery clears it and assumes no start.
- (e) Resolved by D-097: the user approved the 07d/02b spec text (work-queue-room rule).
- (f) Increment 4 default (D-096): interim result format is canonical-bytes
  files until Arrow.jl is approved, a departure from D-001. Default pending
  the user's answer.
- (g) Increment 4 default (D-096): any model exception is a terminal rejection,
  not retried; OOM, interrupt and I/O errors exit 70 and are counted. Default
  pending the user's answer.
- (h) Increment 4 default (D-096): the job recipe (model, as_of, inputs,
  prerequisites) comes from the caller and is held in memory in the work item
  payload; persistence is left to the planner, 02d and 3b. Default pending the
  user's answer.
- Dependency upgrades: approved (D-100).
- (f) is settled: Arrow.jl approved (D-100). Arrow results are a task below.

Not covered by the replay (unit tests only):
- auto-mode offers
- timer deadline order
- calculation store failures and retries
- `worker_exited` (same path as `worker_lost`)
- recomputation and rejections (the model has neither)
- capacity, priorities and recycling
- send and stop failures
- concurrent calculation store writers
- restart recovery
- the delayed-commit interleaving

Note (D-097): the `dispatch_calc_store` model covers capacity, held-back nodes, send
failure, the crash write and the timers, as its README states. Not in it: time
(deadline order), priorities, recycling, the failed release write (unit tests
only), restart recovery. The other rows above were not checked against it here.

## dispatch_calc_store: done and open (marked 2026-12-03, D-097)

Done:
- Model `models/compute/dispatch_calc_store.qnt`, with its negative controls.
- Replay through the real Dispatcher: `control_plane/test/veridian/dispatch_calc_store_replay_test.exs`
  and the adapter `control_plane/test/support/dispatch_calc_store_adapter.ex`.
- Architecture test `control_plane/test/veridian/architecture/call_graph_test.exs`.
- Held-back queue: `WorkQueueRoomFreed` and `HeldBackCalculationNodeDispatched`.
- Stop reason `timeout`, per 07d.

Open:
- Bug g (named so in the work notes; not open question (g) above): double count
  after a lost commit reply, when the database times out after a commit that
  really succeeded. Fixed (D-104, fencing keys; `models/compute/calc_store_fence.qnt`,
  `test/veridian/dispatcher_fence_test.exs`).
- Bug g: lost requeue after a dispatcher crash. Reachable in `dispatch_calc_store.qnt`
  as crash-then-cpRestart; with a lost reply, `calc_store_fence.lostReplyRestartTest`.
  Partly closed by 3b (review, 2026-12-08): the calculation store keeps the requeue and
  recovery queues the node with its stored key, but only with a `:recipe`. The
  application passes none, so recovered nodes wait in `needs_recipe`, computing
  with no work item, until enqueued again, and nothing in `lib/` does that. Needs the
  planner's recipe.
  D-127: BLOCKED-BY the planner (3b); D-127 does not unblock it.
- A node answered `{:retrying, _}` by enqueue (D-105) is held in memory: if the
  write had not committed and the control plane restarts, the node stays pending
  and nothing dispatches it. Same class as `held_back` below.
- A failed release write is retried by the code; this is covered by unit tests,
  not by the replay.
- `held_back` is in memory and is lost on a restart. Belongs to open question (b),
  restart recovery.
- StreamData message-order test (done): `control_plane/test/veridian/dispatcher_order_property_test.exs`
  with the shared `test/support/timer_contract.ex`; it catches the mutant "start
  timer armed while a work item runs" (checked by a temporary edit, then reverted).
- `allium check` warnings: see "Review the Allium diagnostics" below.

D-127: this model is the target of D-127 stage 2 (TLC and inductive invariant) and stage 3 (trace validation); settle its open behaviour first.

## Arrow results (D-100, after increment 5)

Done 2026-12-08 (D-108): result files are Arrow (`julia/VeridianResults`), hashes
unchanged. Open: worker start-up time with Arrow loaded is not measured; the
reader assumes dense union type ids equal child positions (its own files do;
the hash check guards foreign ones); a Pkg "manifest not resolved" warning.

## Intermittent test (2026-12-09)

`julia_e2e_test.exs:233` (SIGKILL mid-job) has failed twice on the 5 s
`Dispatcher.enqueue` call timeout (once with two failures in that file), both times
with other work loading the machine; alone, the file passes. Find out whether
enqueue can really take that long. Diagnosis 2026-12-09: not reproduced in 11
runs (enqueue 6 to 38 ms, also under load 25; heavy load instead starves the
worker, a different symptom). Unproven guess: a Postgres row-lock wait in the
calculation store write (the repo timeout is 300 s, with no `lock_timeout`). Next: on any
enqueue exit dump `pg_stat_activity`; if lock waits show, give the dispatch
transactions a `lock_timeout` so they fail into the existing retry path. Do not
raise the test timeout.

## Increment 6, work package 5 (host liveness, 2026-12-09)

Open points from the implementation:
- Design question for the user: spec 07d/D-112 says the previous run's hosts are
  marked gone "at start" (model: eager). The code is lazy: a heartbeat from an id
  this run never joined is fenced at once, reason "previous run", no count. Safety
  is the same. Either reword the spec to lazy, or keep a durable list and go eager.
- Self-fence is checked on each heartbeat (1 s), so it can come up to 1 s after
  the 3 s mark; the margin to the control plane's silence limit is 2 s. Arm a
  dedicated timer if the margin shrinks.
- A real host node runs no Agent yet (only the control plane does): fence orders
  and rejoin reach none outside tests. WP7 to WP9.
- No partition-then-reconnect test: the lost `host_joined` after a partition is
  recovered only through the control plane's next fence order.
- The model blocks time while a fence is due; the code checks on every message.
- Remote `send_bundle` and `stop` are now casts; the pids table forgets dead
  entries (WP1 leftovers closed).

## Future task (user, 2026-12-10): alternative backends for Quint

Investigate other checking backends for the Quint models: Veil and Lean (and
whatever else turns up). Questions to answer, as a short report with evidence
from our own models (host_supply, dispatch_calc_store, calc_store_fence, calc_graph):
- What does each backend prove that `quint run` (random simulation, rust
  backend) does not: unbounded or bounded proofs, liveness, inductive
  invariants? Today the gates only simulate; Apalache 0.63.0 (`quint verify`)
  runs on host_supply with the int id aliases (21 s, bounded).
- Can our models be translated or reused (Quint to Veil, Quint to Lean), by
  tool or by hand? Cost per model, what features block it (sets of records,
  `str` universes, nondeterministic `any`, ghost variables, scenarios).
- Does it keep the properties we rely on: the id types of D-117, the negative
  controls and witnesses, the trace replay (ITF)?
- Licensing, maintenance state, install route through devenv (downloads need
  the user's approval).
Status 2026-12-12 (D-125, `veil-spike.md`): started with the user's go-ahead. Done:
gate profile (78% of `veridian-spec-check` is `quint run`), the Veil toolchain
builds through `veridian-lean-build`, and a pilot on `shared_inputs` `safety` (87,657
states exhaustive, 13 s once compiled, against 61 s simulated). Survey done (`veil-spike.md`): of five models only `shared_inputs` runs as is;
`host_supply` and `bundled_dispatch` are refused (assignments reading other state
through a definition), `calc_graph_fixed` is too large for an exhaustive search
(29 min, 9.8 GB, stopped), `pnl_explain` fails in Lean elaboration. To do, in order:
(1) decide whether to restructure `host_supply` and `bundled_dispatch` for Veil
(a model change that the specs and traces follow) or keep them on the simulator;
(2) decide which properties are proven so their simulation is skipped;
(3) cheaper levers on the simulator in parallel: a fixed seed or a small sample
count for negative controls (they stop at the first violation), a fast tier before
commits, a content-hash cache; (4) a gate stage `veridian-veil-check`, run before
merges, not on every commit (first compile of a changed spec is about 8 minutes).

D-127: item (1) waits for the stage 2 measurements (TLC and inductive spike, D-127 section 5); item (2) is settled by stage 2 (policy sections 5 and 8 rewritten from results); item (3) feeds the gate-cost argument of D-127 section 4, alternative 6 (commits f76d23a, 44fa521 and 00796a5 cover part of it; not verified in code).

## Work package 6 (host_supply replay) done; open points (2026-12-10)

- Replay (`host_supply_replay_test.exs`, adapter `host_supply_adapter.ex`) runs 20
  random runs (seed 3), 10 scenario runs and 9 mutant runs. Its exact lists:
  one known divergence (graceFreesPlaceTest step 11 join) and seven "eager
  rejoins the model does not make". Both come from the code rejoining a host
  at once, with no place gating, until WP8 (HostAllocation): then the Agent
  must wait for a place and these lists must become empty.
- Mutants not observable through Monitor and Agent (accept_gone_heartbeat,
  no_self_fence and the work item and allocation mutants) are listed with reasons in
  the test; they need the dispatcher and allocation records (WP8, WP9).
- Question for the user: should the order-fence path (a gone host's beat answered
  with a fence order) and a previous-run host's ready also rejoin, as a
  self-fence does (D-112)? The model does not; the code does.
- `host_supply.qnt` is over the 500-line rule (see the entities section).

## Shared entities (D-117) done; open points (2026-12-10)

- Model files over the 500-line rule: dispatch_calc_store.qnt 573 (558 before),
  host_supply.qnt 561, bundled_dispatch.qnt 536 (535 before), calc_graph.qnt 501.
  Split them (a Quint file's basename must equal its tag prefix, so split by
  moving scenarios and mutant instances out, as host_supply does).
- `quint verify` (Apalache 0.63.0, command `apalache`) works on host_supply with
  the id aliases (`--invariant=withinArray --max-steps=2`, 21 s). Not in the gate;
  consider a bounded Apalache check of the key safety properties.
  D-127: belongs in D-127 stage 2 (exhaustive spike, section 5), not as a separate gate step.
- Regenerated random traces expose old model gaps: after any model change,
  read replay diffs before blaming the code.

## Grace period (D-116) built; gaps (2026-12-10)

- No durable place records exist yet (no `HostAllocation`, WP8): the Monitor's
  `previous_run_places` defaults to none, so the grace frees nothing in production
  until WP8 supplies it.
- The grace arms at the Monitor's start, not the control plane's: a Monitor
  restart alone would re-arm it. Fix when WP8 lands.
- Question for the user (not urgent, WP9): when every place of an allocation is
  previous-run gone, should the grid allocation be released? 07c
  `ReleaseRetiredAllocation` counts retired places only (same open point as 07b).
- `Monitor.host_joined` accepts any unknown id as a new joining host. That is
  right: a rejoining host always has a fresh id. No previous-run check is needed
  there.

## Lazy previous-run rule (D-115): capacity gap (closed by D-116)

After a control-plane restart, hosts self-fence and rejoin with fresh ids; the old
ids never speak, so under the lazy rule their places stay taken (model witness
`notStaleFencedPlaceFreed`, reachable; no safety property fails). Options put to
the user: (A, recommended) a configurable grace period after restart, then places
held by unheard hosts are freed; (B) the restarted control plane asks connected
hosts for their ids. Also: the Julia e2e enqueue timeout and a 60 s
`DispatchCalcStoreReplayTest` timeout each failed once at load about 15; both pass on
rerun.

## Increment 6, work package 4 (libcluster, 2026-12-09)

- libcluster 3.6.1 is in. The host VM must start with `-kernel connect_all false`
  (the test peers do); the host release does not set it yet.
- `Monitor` finds a host's node by the prefix of its host id; the spec does not
  state that id format.
- `ash` upgraded to 3.40.1 (and its dependency `spark` to 2.7.12) for advisory
  EEF-CVE-2026-118894 (user approved 2026-12-09); the audit reports none.
`increment6-plan.md` also still describes the deleted restart counter (D-113).

## Increment 6, left from work package 1 (audit, 2026-12-09)

- The plan asks for casts only on the worker link, but `send_bundle` to a remote
  Port is still a call with a 5 s timeout. A late delivery after the timeout can
  run work items already reverted, and a partitioned host blocks the Dispatcher 5 s
  per worker. Settle with host-down on disconnect (D-111 (4)), in WP2 and WP5.
- The pid table keeps entries of workers that have gone.
- The peer test's cookie is visible in `ps`; an epmd already running is not forced
  to loopback.

## Split oversize code files (D-100, after increment 5)

Elixir and Julia files stay under about 500 lines, tests included.
Done 2026-12-08: `dispatcher.ex`, `calc_store.ex` and the oversize test and test
support files were split. Keep new files under the limit.

## Mermaid diagrams generated from the specs and models (user, 2026-12-08)

Document the formal specs with Mermaid state diagrams, sequence diagrams and
swimlane diagrams. Required: each diagram is locked to the spec, so that the
documentation is itself formally defined. Not started.

Starting plan, to be checked before building:
- No diagram is drawn by hand. A generator writes them, the files are committed,
  and `veridian-spec-check` regenerates them and fails on any difference.
- State diagrams: from the Allium specs, using the CLI's structured output
  (`allium model` or `allium parse`, both print structured data): status values
  as states, the rules that move between them as transitions.
- Sequence diagrams: from the named scenario runs of the Quint models (their ITF
  traces), so each diagram is a run the model checker has executed.
- Swimlane diagrams: the same traces, one lane per actor (dispatcher, calculation store,
  worker). Needs a declared mapping from model actions to actors, checked for
  completeness by the gate.
- To check first: what the Allium output really holds about transitions, which
  Mermaid version and which renderers (GitHub included) support swimlanes, and
  how large a diagram can be before it must be split.

D-127: state diagrams still come from Allium status enums; transitions of modelled protocols move to Quint (D-127 section 3, part 1), so the sources change. Depends on the Allium diagnostics item below.

## Review the Allium diagnostics: CRITICAL (user, 2026-12-08)

**Requirement (user, 2026-12-08): `allium check` must be completely clean.**
Review every warning and plan its correction. A list of accepted warnings is not
an acceptable end state.

Done 2026-12-08 (D-109): 45 warnings and 36 notes cleared, and
`veridian-spec-check` now fails on any diagnostic or finding. The table records
what there was. Open: report the checker's cross-file typing limit upstream;
extend `scenario_register.qnt` with closing a scenario set (and a mutant without
the "none submitted or approved" guard); spec 05 should refuse a release whose
quality rules or shared layers overlap.

| Count | Code | What it may mean |
|---|---|---|
| 33 | `field.unused` | dead field, or a rule or surface that should use it is missing |
| 16 | `status.unwitnessedTransition` | declared transition that no rule produces |
| 11 | `status.unreachableValue` | status value that no `ensures` ever assigns |
| 8 | `status.noExit` | status with no way out: a final state not said, or a missing rule |
| 4 | `reference.unknownName` | all `core/WorkItems.none(...)` in 07d: false positives, see below |
| 4 | `surface.unusedBinding` | actor or context bound and not used |
| 3 | `rule.unreachableTrigger` | rule whose trigger nothing provides or emits |
| 1 | `entity.unused` | entity referenced nowhere in its spec |
| 1 | `definition.unused` | value type referenced nowhere |

Checked 2026-12-08 with two small specs (allium-cli 3.7.2):
- `alias/Plural.none(...)` is reported unknown even when `Plural` is the valid
  collection of an imported entity. The four 07d references are correct.
- `for x in alias/Anything:` is not checked at all: a misspelt collection there
  passes. Imported `for` collections need checking by eye or another check.

Plan:
1. Classify each item as a real defect (missing rule, stimulus or surface), an
   intended gap (outside the spec's scope, said in a comment), dead text to
   remove, or a checker limitation. Start with `reference.unknownName` and
   `rule.unreachableTrigger`: a rule built on them may never apply.
2. Then the three status codes together, entity by entity. A fix may need a
   design decision: ask before adding behaviour.
3. Where a fix changes behaviour a Quint model covers, change the model first.
4. End state: no warnings, and the gate fails on any. For the informational
   notes, plan to clear them too, and confirm with the user if one cannot be.
5. A checker limitation still has to go: rewrite the construct so that it checks
   (without weakening what it says), or fix the checker upstream. Bring any case
   where neither works to the user.

The Mermaid diagram task depends on the status results: a state diagram drawn
from a spec with missing transitions is wrong.

## Reorganise the Allium specs (user, 2026-12-07): done (D-120)

Done: `specs/` and `models/` are grouped by chapter into subdirectories, file
stems unchanged and unique. The relative `use` paths, the `// spec:` tags, and
the gate globs (`spec-check.nix` checks `specs/*/*.allium` in one call, and
guards against loose files and duplicate stems) follow the move.

## Regulation traceability front end (user, 2026-11-21)

A web front end (Phoenix LiveView and Ash, in the control plane's stack) to
track and link all correspondences between regulations, specs, models, code
and tests. Starting point: D-084 tags and `tools/reg-trace.sh`; design notes in
`docs/guide/03-from-regulation-to-test.md` ("Toward a web front end").
Decided (user, 2026-11-21): the app is a read model, not editable; the tags in
the repository stay authoritative. `reg-trace.sh --check` is in `veridian-spec-check`. Also open: extract paragraph lists of each
regulation (ids and titles only) so the app can show coverage; tags across
specs 11, 19, 19c, 22. Not started.

## D-127 follow-up tasks

Tasks created by the D-127 decision (`docs/design/structure-and-behaviour-single-sourcing.md`). Stages are its section 5; "part" means its section 3. None started.

NEXT PRIORITIES (owner, 2026-12-13: "Plan de-risking spikes for steps 2, 3 and 4 as a matter of next priorities"). Plan: `docs/design/contract-compiler-spikes.md` (planned, not run). Ladder steps are section 11.2 of the D-127 document. Recommended order: S2, then S4, then S3; S2 and the S4 front end may run in parallel. None needs the TLC spike (blocked); only the "exhaustive on the instance" strength does.

- Spike S2, status transitions (ladder step 2): an observer module generated from `allium model` `transition_graphs` and a status mapping checks every status change of `calc_graph` and `calc_store_fence` against spec 02's graph, in simulation and on the committed ITF fixtures; reports which edges each model reaches; five negative controls. Depends on: the step 1 mapping format (`tools/entity_gen`). Not on the expression compiler or stage 0.
- Spike S4, invariants to Quint `val`s (ladder step 4): builds the shared front end (multi-file Allium loader, symbol table, repair of the division parse artefact of `alias/fn()`, Quint emitter); compiles the 5 invariants of 02b; equivalence with the hand-written `val`s; vacuity detection (`OneCalcNodePerCalcId`); waivers. Depends on: the step 1 mapping format; S2's observer module if the `val`s go there. Not on stage 0.
- Spike S3, rule contracts to pre- and post-checks (ladder step 3), Quint and Elixir back ends: two-state `ensures`, rule bindings (sequences and conditional bindings, as fence's count write and `retry` need), differential check of the two back ends on the 20 fence fixtures; five negative controls including the existing `calc_store_fence_mutant_no_fence`. Depends on: S2; the S4 front end; owner answers to decision points 0 to 4 of the plan.
- Owner decision points of the plan (section 6): rule bindings, transition coverage per model or over all models, frame, projection gaps, black boxes and time, library home, vacuous invariants, order against stage 0, the parse artefact. Depends on: none; points 0 to 4 are needed before S3.

- Structure generator: generate Quint types from Allium entities; spike on the 02b entities. Stage: part 1; spike after stage 0. Depends on: stage 0.
- Projection mapping per entity (kept, renamed, dropped with a reason), and a negative control that fails on a silent drop. Stage: part 1, mandatory (section 7, risk 4). Depends on: the structure generator.
- Regenerate and diff the generated Quint types in `veridian-spec-check`. Stage: part 1. Depends on: the structure generator.
- Generated names replace abbreviations (`AState`, `Pres`, `LSt`); traces, fixtures and pinned seeds change; migrate model by model. Stage: part 1, section 7 risk 2. Depends on: generated types; seed handling of D-125.
- Allium-to-Quint translation of guards and effects: spike only. Stage: spikes after stage 0 (open item 3). Depends on: stage 0.
- Semantic tag check: each tagged Allium invariant maps to a Quint `val` or a waiver, with a negative control. Stage: part 6. Depends on: none.
- Covered-by-nothing list per spec (no model tag, no obligation test, no golden vector). Stage: open item 2. Depends on: none.
- Shrink Allium rule text of modelled protocols to a domain paragraph and model pointers. Stage: part 2, step 3; open item 4. Depends on: user answer Q2.
- Update policy sections 1, 5, 6 and 8 after the owner confirms D-127. Stage: section 8. Depends on: owner confirmation; the decision entry below.
- Paste the D-127 entry into `docs/design/decisions.md` (it ends at D-126). Stage: section 9. Depends on: none.
- Trace validation: check events recorded from real runs against the model's step relation, first on `dispatch_calc_store`. Stage: 3 (part 6). Depends on: stage 2.
- Runtime monitors: model invariants as assertions over the projected real state in integration, property and chaos tests. Stage: 3 (part 6). Depends on: stage 2; the adapter race fixed first.
- Exhaustive spike: TLC and `--inductive-invariant` on `calc_store_fence` and `dispatch_calc_store`, compared with Veil. Stage: 2. Depends on: stage 0; D-125 open sizes and caching are part of it.
- Canonical key encoding: keep `sha256_v1`, or add RFC 8949 or RFC 8785 as a new scheme (D-041), with cross-language vectors. Stage: 1. Depends on: user answer Q7.
- Coverage gate for obligations: `# obligation:` tags on the StreamData tests, coverage as a gate step with a negative control (closes that gap). Stage: 0. Depends on: none.
- Numerical robustness: BigFloat reference for one formula chain, IntervalArithmetic.jl bounds, metamorphic properties. Stage: 4. Depends on: the primary MAR21 text (not in the repo; D-039).
- AD reconciliation spec: tolerance, non-differentiable cases, the four checks. Stage: 4, part 4. Depends on: user answer Q11; the primary MAR21 text (D-039).
- Optional Lean file on FRTB aggregation over the reals. Stage: 5, part 7. Depends on: the owner asking for it.
- Elixir mutation testing. Stage: open item 5. Depends on: a tool choice; tool maturity uncertain.

Added by D-128 (owner answers, 2026-12-13):

- Structure generators in check mode first: compare the Allium structure data (`allium model` JSON) with the Ash and Julia types, then generate Quint types, Elixir types or an Ash check, Julia structs with JSON schema, and status transition tables. Depends on: D-128 Q1; the structure generator spike.
- Amend D-018 (Julia owns instrument types) and D-080 (Ash owns schema) by a later decision entry, PENDING; generating Ash resources needs its own decision. Depends on: the check-mode results.
- Cancel authorisation, option B: the caller checks the permission; the store records who cancelled (`cancelled_by`); a test that every caller path checks; the permission wording moves to the access spec. Depends on: spec 04 (D-082) for a user table.
- Build the three calculation node fields `completed_at`, `computed_by` and `failure_reason`; until then they stay the open question in spec 02b. Depends on: none.
- Exact input types for kinds that lose information under the 6-decimal rate rounding (bond prices in 32nds, volumes): a scheme-level ruling and spec, extending the frozen encoding (D-041, D-082). Depends on: stage 1 scheme ruling (`sha256_v1` kept, D-128 Q7).
- Run cut-off and resume model (spec 06 `StartScheduledRun`, `RunCompletes`, `RunFails`, `DeadlineMissed`; spec 20 `ResumeFromCalcStore`; properties `SameCutoffAndAsOf`, `NoLoss`). Written after the TLC and inductive-invariant spike; the rest of 06 and 20 stay Allium-only. Depends on: stage 2 spike.
- Autodiff reconciliation spec with the D-128 Q11 defaults: tolerance (0.01 percent or 0.01 in reporting currency, per risk class; an assistant proposal, not a regulatory figure), keep the prescribed bump and alert on mismatch, "autodiff not eligible" flag per node, central difference stays the default (D-039). Depends on: the primary MAR21 text (D-039); stage 4, part 4.
- Q2 experiment: shrink the Allium text of `calc_store_fence` to a domain paragraph plus model pointers, then have protocol reviewers judge it. Depends on: none; gates the shrinking of other protocol specs.


## Swaption prototype (user, 2026-12-15; after the IRS demonstration, D-129)

Build the test of `composed-instruments.md` section 6.

## Independent libraries for cross-checking (user, 2026-12-15, D-135)

Look for libraries similar to QuantLib to cross-check each other and to add to the validation process
(golden values, model validation, spec 21). QuantLib is the first. For each candidate: what it
covers (swaps, curves, bonds, options, FRTB or sensitivities), licence, how it is run offline and
reproducibly (Nix), whether it is independent of QuantLib code, and which of our cases it can
reference. Candidates to evaluate, named from memory and not checked: FinanceModels.jl (already our
stack), Open Source Risk Engine, OpenGamma Strata. Rule: no cloud or API-key calls.

## IRS demonstration: where it stands (2026-12-15, D-129)

Done: instrument definition from Allium; pricing incl. started swaps, spread and forward start; QuantLib cases (5, accepted D-135);
GIRR delta (one-sided) and charge (`julia/VeridianFRTB`, spec 11b); book netting (`VeridianIRSBook`); batch definition and
backward planner (`VeridianBatch`); worker models `irs:price_chunk` and `irs:charge`; distributed run test (20 chunks on 4 workers,
3 tests pass); report with the FRTB charge and EBA MKR_6/16/19 over invented denominators (`VeridianReport`).
Run: `devenv shell -- veridian-demo-irs [n_positions] [output.md]` (one process, prints the report).
Also done (later the same day): the distributed run builds the report (`irs:value_chunk`, `build_report_from_chunks`, test
`irs_report_test.exs`: byte for byte equal to the single-process report); the speed-up measured (see the distributed run entry);
root README, generated spec index (`tools/spec-index.sh`, checked by the gate).
Next: (1) stage 0 (adapter race, 15 untested obligations of spec 02b); (2) decide on warming workers before `ready`.
(Done 2026-12-16: `build_report_from_chunks` takes the decoded rows, `Money` in USD and `YearFraction`.)
Open for the owner: reduced GIRR risk weights (MAR21.44, off by default); inflation and cross-currency basis factors (out of scope);
whether MKR_6 row 0540 is the right cell under FRTB (it may be the older standardised approach).

## Result codec: records containing Money (2026-12-15)

`VeridianResults` cannot read back a record with a Money field when JSON is loaded
(`JSONArrowExt._convert`, "Cannot convert ... to MoneyWire"). Fix with a failing round-trip
test first; then the IRS results can become records. Until then they are row vectors.

## Distributed IRS run: runs, 3 tests pass (2026-12-15)

`control_plane/test/veridian/worker/irs_distributed_test.exs` (helpers `test/support/irs_e2e.ex`,
`read_result.jl`): 20 chunk nodes on 4 real Julia workers, then the charge node (equals the
single-process charge within 1e-9); rerun is all memo hits; a rejected chunk. Run with
`devenv up` (Postgres), then `cd control_plane && MIX_ENV=test mix test --only julia test/veridian/worker/irs_distributed_test.exs`
inside `devenv shell` (setup script: create and migrate the test database first).
MEASURED (2026-12-15, `irs_scaling_test.exs`, run with `--only scaling`; one laptop, ready workers, timer from enqueue):
a worker's first job takes about 20 s (compilation of the pricer and the result codec), and each later 50-swap chunk
about 43 ms (pricing 50 swaps warm is 19 ms in one process; generating the 1000-swap book 11 ms). 100 chunks:
1 worker 24.9 s (first result 20.6 s), 4 workers 23.0 s (first result 21.5 s), a 1.08x speed-up. So at this size the
time is the one-off warm-up of each worker, not the work, and 4 workers cannot help. A speed-up shows only when the work
per worker is well above 20 s (on the order of 10^5 swaps per worker at today's speed) or when the warm-up is removed
(workers that warm up before reporting `ready`, or a precompiled image). Do not claim a distributed speed-up from the
1000-swap demonstration. Decision for the owner: leave as is (honest), or warm workers up before `ready`.
Gap found by reading (control plane, not changed): when a prerequisite fails, the dependent
charge bind returns `{:error, :not_ready}` and records no reason naming the failed chunk. The
test asserts what is observed. Decide whether a failed prerequisite should be recorded on the dependent.
Also: no Elixir reader for Arrow results; the test reads the charge through Julia.

## Impose Simplified Technical English (user, 2026-12-16; planned, not started)

All prose we write follows Simplified Technical English. Exceptions: the README, which is exempt and may state that
the rule is in use, and regulatory texts, which are never rewritten.

- Source (user, 2026-12-16): free use of ASD-STE100 without a licence is not confirmed (asd-ste100.org refused the
  fetch), so use the Hermes "Simple English" skill instead:
  https://hermesagent.com/docs/user-guide/skills/optional/creative/creative-simple-english
  Its page states MIT, unofficial, rules paraphrased from ASD-STE100 Issue 9, no ASD dictionary included; upstream
  https://github.com/AminBlg/SimpleEnglish (not read). Claim no ASD conformance and commit no ASD text.
- Before use: read the upstream files and confirm their licence. Nothing is installed yet.
- Scope to confirm when the task starts: docs, spec and model comments, code comments and docstrings, messages a user
  or operator reads, generated report text (golden files change with it).
- Domain terms stay as the vocabulary rule (spec-and-model-policy section 0.1) chooses them: register them as
  technical names and technical verbs rather than replacing them.
- Enforcement: a checker in the gate, with a negative control. If one is needed, ask the user to include it in
  `devenv.nix`. Candidate, not evaluated: Vale with our own style and term list. No cloud or API-key calls.

## Worker warm-up before `ready` (2026-12-16)

Built (`julia/VeridianWorker/src/WarmUp.jl`; the owner decided to warm up). Measured on one laptop, 100 chunks of 50,
timer from enqueue, ready workers: 1 worker 6.4 s, 4 workers 2.0 s, speed-up 3.2x (before: 24.9 s, 23.0 s, 1.08x).
The warm-up itself took 31.5 s for one worker at nice 10. It makes every real worker start slower, and the code gate
went from about 9 to 28 minutes. The test harnesses now start workers with `VERIDIAN_WARM_UP=0` (owner, 2026-12-17); the gate tests then took 15.5 minutes (27.7 with the warm-up).

## Code gate duration (investigated 2026-12-17)

The scaling measurement (`irs_scaling_test.exs`) ran in every gate, although it was meant for `--only scaling`; with
warmed workers it took 210 s. It is now excluded by default. Not explained: the rest of the difference from the one
earlier run of 9 minutes; machine load (up to 20 on 8 cores during the timed run) affects these tests, and one
5 s call timed out under it. Idea, not tried: precompile the worker loop (about 8 s of every worker start).
