# Veridian vocabulary, by reviewer

Consolidated glossary of the terms used in `models/` (Quint) and the specs they
describe. Terms are grouped by who reviews the concept, as required by
`spec-and-model-policy.md` section 0.1. Each line gives the term as it appears in
the files today and what it means there. A **bold** entry names a term another
audience misreads; the last column of `vocabulary-audit.md` lists the planned
rewording. New terms add a line here and in the file's `Vocabulary:` block.

Sources: `models/*/*.qnt` read in full on 2026-12-09. Meanings are those the files
state; where a file does not define a term it is marked *undefined in file*.

## A. Finance, risk and quant reviewers

Concepts they own: positions, curves, scenarios, P&L, limits, valuation.
Devops readers must be taught these; the words are not bent for them.

### Valuation and the calculation plan (`shared_inputs`, `calc_graph`)

| Term | Meaning |
|---|---|
| position | An instrument holding to be valued; in `shared_inputs` the dependent that needs a set of shared inputs. *Its content is undefined in file.* |
| request | One calculation request made of ordered steps. |
| step | One evaluation inside a request; step B needs the result of step A. |
| calculation plan | The set of nodes a request needs. |
| shared input | A calculation node that very many positions depend on, such as the USD swap curve, its fitted discount factors, its bumped curves. Named in configuration by the owners, not counted. |
| stage | Build order of shared inputs: stage 0 is built from market data, each next stage from earlier ones; positions come last. |
| input version / content hash | A particular version of an input and its content fingerprint; identity of a result derives from these. |
| result hash | Fingerprint of a result; downstream identity depends on it. |
| calc_id | Identity of a calculation node: from the code, the as-of date, the input hashes and the result hashes it depends on. |
| unchanged-result reuse (`early cutoff`) | When an upstream result is identical, downstream nodes reuse the existing node instead of recomputing. |
| reproducible / irreproducible | A recomputation gives the same result hash, or does not; an irreproducible node is never rebuilt automatically. |
| scenario, scenario set, version | A set of stress scenarios under governance; versions are Draft, Submitted, Approved, Rejected, Retired. *Content is abstract in the model.* |
| stress run, scheduled version | A run of a scenario version; the scheduled version is the one the daily batch uses (at most one). |

### P&L explain (`pnl_explain`)

| Term | Meaning |
|---|---|
| HPL | Hypothetical P&L, one of the two P&L figures compared. *Not expanded in file.* |
| RTPL | Risk-theoretical P&L, the other figure. *Not expanded in file.* |
| **residual** (`res`) | HPL minus RTPL, the part the explain does not account for. Not the FRTB residual risk add-on. Planned: "unexplained P&L". |
| TOL | Absolute threshold on the residual (a single bank threshold, not the FRTB statistical P&L attribution test). |
| RESP | The person responsible for the book. |
| finding (Within, Open, Accepted) | A day's P&L result: within tolerance, beyond it and unresolved, or beyond it and accepted by someone other than RESP. |
| **restatement** | A corrected re-run replacing the P&L of a day and the next; not a correction of published accounts. |
| first(d) | Day 1 has no prior run, so its P&L is Unavailable. |

### Sensitivities and golden vectors (D-127)

| Term | Reviewer | Meaning |
|---|---|---|
| bump-and-reprice | quant | A sensitivity computed as the change in value under a prescribed shift of one risk factor (finite difference). The reported regulatory sensitivities are of this kind (D-036). |
| automatic differentiation (AD) | quant, engineering | Derivatives computed by the program transformation of the pricing code (forward or reverse mode). Internal only: reconciled to bump-and-reprice within a stated tolerance, never the reported figure. |
| complex-step derivative | quant | f'(x) ≈ Im f(x + ih)/h; no subtractive cancellation. A check on AD and on bumps. |
| golden vector | quant, engineering | A frozen input with its expected output from an independent implementation, for example the QuantLib outputs in `golden/quantlib/` or the canonical-form vectors (D-075). |

## B. Devops, SRE and distributed-systems reviewers

Concepts they own: hosts, queues, retries, caches, leases, allocations. Finance
and governance readers must be taught these.

### Compute and dispatch (`bundled_dispatch`, `dispatch_calc_store`, `calc_store_fence`)

| Term | Meaning |
|---|---|
| control plane (CP) | The Elixir coordinator: dispatches work, tracks hosts, keeps the calculation store. |
| worker, host | The process that runs work; the machine (a BEAM node on a grid allocation) it runs on. |
| BEAM | The Erlang virtual machine the control plane and hosts run on. |
| bundle (`BUNDLE`, `bundle_size`) | Up to BUNDLE units of work handed to one worker together and committed to the calculation store in one transaction. Planned: "batch". |
| **node** | A calculation (graph vertex). In `host_supply` the word "host" is used for machines. |
| **work item** (was "ticket") | One queued unit of work for one calculation; the same whatever its purpose (D-071). Done (D-123, R3). Its id is an identity, never an ordinal (D-121). |
| recomputation work item | A work item that rebuilds a purged payload. |
| **work queue** (was "queue") | The dispatcher's queue of pending work items, bounded by `work_queue_capacity`. Not the job runner's queues (Oban). Verbs stay: enqueue, requeue; a work item waiting in it is "queued". |
| Queued, Assigned, Reported, Complete, Failed | Node states: waiting; handed to a worker; result received but not yet committed; committed; given up after MAX_ATTEMPTS. |
| Idle, Busy, Stopped | Worker states. |
| attempts, MAX_ATTEMPTS | Number of dispatches a node may take before it fails (retry budget). |
| **count, counted** (was "charge, charged") | A stop that counts one attempt against a node's retry budget. Not money. Done: "counted attempt". |
| **attributed work item** (was "culprit") | The one work item a stop is attributed to: the running one, or on an exit with nothing started the next one due. Done. |
| **unattributed work item** (was "bystander") | A held work item that was not attributed, so no attempt is counted against it. Done. |
| **reap** (`REAP_UNCOMMITTED`) | When a worker is lost, return reported-but-uncommitted work items to the work queue. Planned: "requeue". |
| declared lost | The control plane marks a worker dead on heartbeat timeout, even if its process lives (a false timeout). |
| heartbeat, inflight | Periodic liveness message and its reply; messages sent but not yet received. |
| held-back node | A node whose first dispatch was refused for capacity and waits for room. |
| WORK_QUEUE_CAP, room, work_queue_full | Capacity of the work queue; a free slot; the answer to a first dispatch with no slot. |
| start timer, compute timer | Limits for "nothing started" and "running too long"; either stops the worker. |
| epoch | Version counter per worker against which a timeout retry is decided. |
| cpRestart | The control plane restarts: its memory is gone, the calculation store is kept, computing nodes are requeued uncounted. |
| fencing key | A unique never-reused number per work item; a calculation store write with a stale key is refused. |
| idempotent write | Repeating a write has the same effect as doing it once. |
| reply lost | The calculation store committed a write but the dispatcher never received the answer. |
| applied, replayed, stale | The calculation store's judgement of a write: took effect; already took effect; superseded. |
| **release** (write) | The calculation store write for a first dispatch. Not the allocation release below. Planned: "dispatch write". |
| commit | A durable calculation store write of results. |

### Hosts and supply (`host_supply`)

| Term | Meaning |
|---|---|
| **allocation** | A reservation of compute on the grid (a Slurm job) that holds hosts. Not a capital allocation. |
| **EOD array** | An allocation of hosts that runs the end-of-day batch. |
| place | A host slot in an allocation; live plus retired places never exceed the array size. |
| ANone, ASubmitted, AGranted, ARefused, AReleased | Allocation states. |
| **release** (allocation) | Give the allocation back (scancel) once all places retired or the grid ended its job. |
| PJoining, PServing, PRetiring, PGone | Host presence as the control plane sees it: joining; accepting work items; scaling in; dropped. |
| lost / retired | Left by failure / left by planned scale-in (`leftBecause`). |
| **fence**, self-fence, fence order | A host stops serving on its own timer (self-fence) or on the control plane's order; prevents two hosts serving the same work. Planned wording: "stop order". |
| **freeze, thaw** | A host is paused (GC pause) and later resumes. Planned: "resume". |
| partition, heal, link | The network connection between control plane and host goes down and comes back. |
| CP_TIMEOUT, SELF_TIMEOUT | Silence after which the control plane declares a host silent; after which a host fences itself. |

### Shared computation and caching (`shared_inputs`, `ephemeral_tier`, `calc_graph`)

| Term | Meaning |
|---|---|
| payload | The stored bytes of a computed result. |
| content-addressed cache | Per-host store of payloads keyed by content hash. |
| warm host / cold host | A host that already holds the shared inputs a position needs / one that does not. |
| fetch, prefetch | Transfer of a complete payload to a host lacking it, at most once while it stays there. |
| ONE_RUN | A shared input is computed once for the whole cluster, not once per host. |
| memoisation (`memo`) | Reuse of a complete node instead of recomputing. |
| **stampede control** (`oneInFlight`) | At most one computation per node at a time; later requests attach to it. |
| **tier**, Hot, Cold, Purged | Storage state of a payload. Not a capital tier. Planned: "storage class". |
| cool, purge | Move a payload Hot to Cold; drop a Cold payload no running step needs. |
| **rematerialise** (`remat`) | Recompute a purged payload, once per purged payload, retried then given up (D-062, D-063). |
| ephemeral, durable | A node made for interactive work that may expire or be evicted; a node kept for official work. |
| promotion, cascade | An ephemeral node becomes durable together with its recorded prerequisites. |
| CAP, evict, **settle** | Maximum ephemeral nodes; remove one over the cap; the re-check after each event. Planned: "enforce cap". |
| **closure** | The node plus two levels of its recorded prerequisites. |
| Waiting, Running, Done, Abandoned, Cancelled | Step states; abandoned means given up because the node failed, is irreproducible or recompute ran out. |
| Pending, Computing, Complete, Failed | Node states. |
| **calculation store** | The transactional store of node state; each action is one transaction. Not an accounting book. |

## C. Governance, audit and model-risk reviewers

Concepts they own: release, sign-off, four-eyes, validation, supersede. Terms
are those of control frameworks.

### Configuration release and model validation (`release_gate`, `release_impact`)

| Term | Meaning |
|---|---|
| configuration release | A set of configuration changes submitted, evaluated and activated as one. |
| Received, Active, Superseded, Refused | Release states. Activation makes one release the only active one and supersedes the previous one in the same step. |
| four-eyes | A release needs at least one reviewer who is not the author. |
| model validation (Current, Expired, Withdrawn) | The validation status of a model version. |
| validator, independent | A validator must be neither the model's owner nor the first author of the release that carried it. |
| benchmark breach (Open, Reviewed) | A benchmark result outside tolerance opens a breach; a reviewer other than the owner reviews it. |
| **gate** | The model-validation check on the model versions a release changes (here); also the impact check (`release_impact`) and the CI spec check (`veridian-spec-check`). |
| impact run | A recalculation of figures a release changes, needed before activation if figures change. States: Running, Completed, SignedOff, Rejected, Stale. |
| **stale** | An impact run invalidated because another release activated after it started. |
| **cleared / trulyCleared** | No run needed or run signed off / and still based on the active release. |
| sign-off (**signer**, **acceptor**, **approver**, **reviewer**) | The approving act by someone other than the author. The four names are used for the same control in different files. |
| supersede, retire, replace | An older release, run or scheduled version is replaced by a newer one. |

### Records and traceability

| Term | Meaning |
|---|---|
| D-nnn | An entry of `docs/design/decisions.md`. |
| spec tag (`// spec:`, `-- model:`) | Two-way link between a model element and the spec rule it implements; checked by `models/trace_check.sh`. |
| authority | For the behaviour a model covers, the model decides and the spec describes it (D-055). |
| open question | A point a spec leaves undecided for the user. |

## D. Verification vocabulary (model authors and anyone reading a model file)

| Term | Meaning |
|---|---|
| Quint | The state-machine modelling language of `models/`. |
| Allium | The behavioural specification language of `specs/`. |
| simulation | The models are checked by random runs, not exhaustive proof; passing is evidence, not proof. |
| invariant / `safety` | A property that must hold in every reachable state. |
| **mutant** (`*_mutant_*`) | A copy of the model with one control removed that must violate the property guarding it; proves the check can detect the bug. Not system behaviour. Planned: "negative control". |
| **witness** (`notAllDone`, `notAllSettled`) | A property meant to be violated; its violation is an example run showing the protocol can finish. Planned: "reachability example". |
| **ghost** variable | Bookkeeping used only by checks, not system state. Planned: "check-only variable". |
| scenario / `*Test` | A scripted run with expected values at fixed points. |
| **ordinal (0-based)** | A rank, sequence number or entity id counted from 0: the first is 0. Every id universe in `models/` is 0-based (`idsOf`); "none" is a named negative constant (`NO_HOST`, `NO_KEY`, ...), never 0 (D-121). Not "index" or "position" where an ordinal is meant. |
| gate (CI) | `devenv shell -- veridian-spec-check`, which must pass before a commit touching `specs/` or `models/`. |

### Single sourcing and assurance (D-127)

| Term | Reviewer | Meaning |
|---|---|---|
| structure | engineering, domain | Entities, their fields, status values (enums), relations between entities, and the vocabulary that names them. Defined once, in Allium (D-127 part 1). |
| behaviour | engineering | Actions, guards and effects, interleavings, fault rules, safety and progress properties. Defined once, in Quint where a model exists (D-127 part 1). |
| single source of truth | engineering | Each fact is written in exactly one file; every other copy is generated from it and checked for staleness. |
| projection (of an entity) | engineering | The Quint type derived from an Allium entity: ids as bounded integers, fields the protocol does not read dropped, by a declared mapping. `models/entities.qnt` is still hand-written (policy section 11). |
| model | engineering | A Quint state machine in `models/` (policy section 1). |
| spec | all | An Allium file in `specs/`. |
| obligation | engineering | One test obligation produced by `allium plan`, one per `requires` clause and per rule (policy section 10). |
| conformance evidence | engineering, audit | Tests that show the Elixir or Julia code follows a model or spec on the cases run. Not a proof of the code. |
| trace replay | engineering | A model trace driven through the real code by an adapter (policy section 7). |
| trace validation | engineering | The reverse of replay: events recorded from a real run are checked against the model's step relation. Planned, not built (D-127 part 6). |
| runtime monitor | engineering | A model invariant evaluated as an assertion over the projected real state during a test run. Planned, not built (D-127 part 6). |
| exhaustive check | engineering | Every reachable state of a bounded instance visited (TLC, Apalache, Veil), as opposed to random simulation. Not in the default gate (policy section 5). |
| inductive invariant | engineering | An invariant that holds initially and is preserved by every step; proves safety for all depths of the instance. Not yet tried in this repository (D-127 section 1.1). |
| canonical encoding | engineering | One byte string per value, so equal values hash equal across implementations. `VeridianCanonical` (`sha256_v1`, D-075). |
