# Tasks marked for later

Tasks the user has asked to keep for a later session. Not decisions: a decision
is recorded in `decisions.md` only after the user answers. An entry is removed
when the task is done and its outcome is recorded elsewhere.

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

## Keep spec and model files short (user rule 2026-11-17)

Allium specs stay under about 400 lines and Quint models under about 500.
Done: spec 02 and the graph model (D-065); specs 07, 20, 04, 19, 01, 21, 06, 13
and 10 (D-070). Every spec file is now under 400 lines and every model under
500 (largest: 02 at 399, `calc_graph.qnt` at 486). The split is by script
(`use` between the parts, `// spec:` tags repointed, gate green). New material
goes into new files instead of growing a large one.

## Alloy 6 trial on separation of duties (marked 2026-11-28)

A time-boxed trial of Alloy 6 as an addition to Allium and Quint, not a
replacement. Not started; no decision to adopt (D-087 stands).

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
- 3b: persist `dispatched_at`, `recompute_started_at` and a ComputationAttempt
  log (a new Ash resource). Also makes the writes idempotent, which closes the
  double charge after a database timeout that follows a real commit.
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
- 5 (next), the local host supervisor and the rest of the worker link:
  - host supervisor: spawning and replacing workers;
  - per-host heartbeat leading to `worker_lost`;
  - Julia parent-pid watchdog: a hung worker dies when the BEAM does;
  - stderr capture for `log_tail` and `log_excerpt`;
  - memory limits (07d `MemoryLimitExceeded`);
  - runtime setting of the Julia project path in releases (`@project` is
    compile-time now);
  - `build` and `result_dir` required outside test.
- 6: Oban, libcluster, simulated Slurm.
- Later:
  - Arrow results after approval (f);
  - e2e cases left for increment 5: protocol error from a real worker, worker
    start timeout, heartbeat loss.

Open questions for the user:
- (a) A crash or memory kill charges every ticket of the worker (worker exit or
  loss is one ledger call). Charge only the running ticket? With "started"
  messages the control plane knows which ticket ran; a lost host points at none.
- (b) Restart recovery of tickets after a control-plane restart: none (default;
  a queued, bundled or reported node is never retried), requeue uncharged (the
  earlier proposal: queue again every computing node that has no ticket), or
  crash.
- (c) Timeout defaults: `start_timeout` 60 s, `compute_timeout` 600 s per node,
  input download included. Confirm.
- (d) Persist "started" at all: one write per node (against D-044)?
- (e) Resolved by D-097: the user approved the 07d/02b spec text (queue-room rule).
- (f) Increment 4 default (D-096): interim result format is canonical-bytes
  files until Arrow.jl is approved, a departure from D-001. Default pending
  the user's answer.
- (g) Increment 4 default (D-096): any model exception is a terminal rejection,
  not retried; OOM, interrupt and I/O errors exit 70 and are charged. Default
  pending the user's answer.
- (h) Increment 4 default (D-096): the job recipe (model, as_of, inputs,
  prerequisites) comes from the caller and is held in memory in the ticket
  payload; persistence is left to the planner, 02d and 3b. Default pending the
  user's answer.
- Dependency upgrades needing approval, both with high advisories: ash 3.37.7
  and db_connection 2.10.2.

Not covered by the replay (unit tests only):
- auto-mode offers
- timer deadline order
- ledger failures and retries
- `worker_exited` (same path as `worker_lost`)
- recomputation and rejections (the model has neither)
- capacity, priorities and recycling
- send and stop failures
- concurrent ledger writers
- restart recovery
- the delayed-commit interleaving

Note (D-097): the `dispatch_ledger` model covers capacity, held-back nodes, send
failure, the crash write and the timers, as its README states. Not in it: time
(deadline order), priorities, recycling, the failed release write (unit tests
only), restart recovery. The other rows above were not checked against it here.

## dispatch_ledger: done and open (marked 2026-12-03, D-097)

Done:
- Model `models/dispatch_ledger.qnt`, with its negative controls.
- Replay through the real Dispatcher: `control_plane/test/veridian/dispatch_ledger_replay_test.exs`
  and the adapter `control_plane/test/support/dispatch_ledger_adapter.ex`.
- Architecture test `control_plane/test/veridian/architecture/call_graph_test.exs`.
- Held-back queue: `QueueRoomFreed` and `HeldBackNodeDispatched`.
- Stop reason `timeout`, per 07d.

Open:
- Bug g (named so in the work notes; not open question (g) above): double charge
  after a lost commit reply, when the database times out after a commit that
  really succeeded. Waits for cpRestart and recover, and for increment 3b
  (idempotent writes). Not in the model.
- Bug g: lost requeue after a dispatcher crash. Waits for cpRestart and recover,
  and for 3b. Not in the model.
- A failed release write is retried by the code; this is covered by unit tests,
  not by the replay.
- `held_back` is in memory and is lost on a restart. Belongs to open question (b),
  restart recovery.
- StreamData message-order test (done): `control_plane/test/veridian/dispatcher_order_property_test.exs`
  with the shared `test/support/timer_contract.ex`; it catches the mutant "start
  timer armed while a ticket runs" (checked by a temporary edit, then reverted).
- `allium check`: 43 warnings are unresolved. They were there before this work
  (reported by the implementer; not re-checked here).

## Regulation traceability front end (user, 2026-11-21)

A web front end (Phoenix LiveView and Ash, in the control plane's stack) to
track and link all correspondences between regulations, specs, models, code
and tests. Starting point: D-084 tags and `tools/reg-trace.sh`; design notes in
`docs/guide/03-from-regulation-to-test.md` ("Toward a web front end").
Decided (user, 2026-11-21): the app is a read model, not editable; the tags in
the repository stay authoritative. `reg-trace.sh --check` is in `veridian-spec-check`. Also open: extract paragraph lists of each
regulation (ids and titles only) so the app can show coverage; tags across
specs 11, 19, 19c, 22. Not started.

