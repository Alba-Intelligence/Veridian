// -*- mode: Quint -*-
//
// Idempotent calculation store writes (D-104, increment 3b): each work item carries a fencing
// key, unique for ever, and the calculation node keeps the key of its current work item
// (dispatch_key in spec 02b). A calculation store write may commit while its reply is lost
// (the database answers after the client timed out). The dispatcher then knows
// nothing of the outcome and retries the same write, with the same keys, later.
//
// Vocabulary: "count" is the dispatch sense only: an attempt is counted against a
// work item when a stop counts it (the capital sense is another term). The attributed
// work item is the one a stop is attributed to; every other held work item is an
// unattributed work item, requeued uncounted. attributedStops is a ghost: the counted
// stops per calculation node.
// counts (calc_store_fence) is the calculation store's record of applied counts per fencing key.
//
// The calculation store evaluates each write against the calculation node's key:
//   applied   the write's key is the calculation node's current one: the write takes effect;
//   replayed  the write took effect before (a crash write: the calculation node's key is
//             already the write's next key; a commit: the calculation node is complete with
//             the write's key): nothing changes;
//   stale     any other: nothing changes.
// After every answer the dispatcher follows the calculation store: a work item whose key is
// not the calculation node's is dropped and its worker stopped (a late success is
// discarded); a calculation node still computing gets a queued work item with its current key
// unless it has one. A crash write (process exit or timeout) carries the
// work item's key and the next work item's key, allocated before the write; the key
// allocator is a calculation store sequence, kept across a restart.
//
// What is modelled: the four calculation store writes of the dispatcher that change a
// calculation node (release of a first dispatch, the crash write of a process exit, the
// crash write of a timeout, the commit of a success), each with three replies
// (answered; committed and the reply lost; not committed and the reply lost),
// the retry of a write whose reply was lost, the drop of a pending timeout write
// by progress (the epoch guard of dispatch_calc_store.qnt), and one control-plane
// restart. Bundles hold one work item; work queue capacity, held-back calculation nodes, priorities,
// recomputation, rejections, time and the persisted start are not modelled
// (dispatch_calc_store.qnt covers the bundles, capacity and the timers).
//
// Instance `calc_store_fence` is the behaviour. `calc_store_fence_mutant_no_fence` is a
// negative control, not behaviour: the calculation store ignores the keys, so the retry of
// a committed crash write counts an attempt against the calculation node a second time (countedOncePerKey).

module calc_store_fence_model {
  import entities.* from "../entities"
  export entities.*

  const MUTANT: str
  pure val CALC_NODES: Set[CalcNodeId] = calcNodesOf(2)
  pure val WORKERS: Set[WorkerId] = workersOf
  pure val MAX_ATTEMPTS = 2          // dispatches a calculation node may take before it fails
  // The calculation store compares the write's key with the calculation node's (off in mutant no_fence).
  val FENCE = MUTANT != "no_fence"

  type CalcStoreSt = | LPending | LComputing | LComplete | LFailed
  type Phase = | NoWorkItem | Queued | Running
  // Ok: the dispatcher has the answer. LostCommitted: the calculation store evaluated the
  // write, the reply was lost. LostUncommitted: the write did not commit.
  type Reply = | Ok | LostCommitted | LostUncommitted
  type Answer = | Applied | Replayed | Stale

  // kind: "release" (first dispatch), "count" (crash write), "commit"
  // (success). next: the key of the requeued work item (count only, else NO_KEY).
  // Keys are 0-based (D-121); NO_KEY is the named "no key", never 0.
  type Write = { kind: str, calcNode: int, key: int, next: int }
  pure val NOWRITE: Write = { kind: "none", calcNode: -1, key: NO_KEY, next: NO_KEY }

  // Calculation store (kept across a restart).
  var status: int -> CalcStoreSt
  var attempts: int -> int
  var key: int -> int                // dispatch_key of the calculation node, NO_KEY before any
  var nextKey: int                   // the key sequence: never reused
  var counts: int -> int            // ghost: crash counts applied, per work item key
  var attributedStops: int -> int             // ghost: crash counts applied, per calculation node
  // Dispatcher (lost on a restart).
  var phase: int -> Phase
  var tkey: int -> int               // key of the calculation node's work item, NO_KEY when none
  var holder: int -> str             // worker running the work item, "" when none
  var life: str -> Life
  var pend: Set[Write]               // writes whose reply was lost, to retry
  var restarts: int
  // Ghosts for the witnesses.
  var replayed: bool                 // some write answered replayed
  var staleDiscarded: bool           // a late success of a replaced work item was discarded

  // ------------------------------------------------------------
  // Helpers
  // ------------------------------------------------------------

  pure def bump(m: int -> int, k: int): int -> int =
    m.put(k, (if (m.keys().contains(k)) m.get(k) else 0) + 1)

  def pendingFor(n: int): bool = pend.exists(x => x.calcNode == n)

  // How the calculation store answers a write in the current state (D-104).
  // spec: 02b-calculation-node-execution#CrashWriteNotCurrent
  def answerOf(wr: Write): Answer = {
    val s = status.get(wr.calcNode)
    val k = key.get(wr.calcNode)
    if (wr.kind == "release")
      if (s == LPending and attempts.get(wr.calcNode) == 0) Applied
      else if (k == wr.key) Replayed else Stale
    else if (wr.kind == "count")
      if (s == LComputing and (k == wr.key or not(FENCE))) Applied
      else if (k == wr.next) Replayed else Stale
    else
      if (s == LComputing and (k == wr.key or not(FENCE))) Applied
      else if (s == LComplete and k == wr.key) Replayed else Stale
  }

  // The calculation node's state after the calculation store evaluates the write.
  def stAfter(wr: Write): CalcStoreSt =
    if (answerOf(wr) != Applied) status.get(wr.calcNode)
    else if (wr.kind == "release") LComputing
    else if (wr.kind == "commit") LComplete
    else if (attempts.get(wr.calcNode) < MAX_ATTEMPTS) LComputing
    else LFailed

  def attAfter(wr: Write): int =
    if (answerOf(wr) != Applied) attempts.get(wr.calcNode)
    else if (wr.kind == "release") 1
    else if (wr.kind == "count" and attempts.get(wr.calcNode) < MAX_ATTEMPTS) attempts.get(wr.calcNode) + 1
    else attempts.get(wr.calcNode)

  // A crash write moves the key to its next key, also when the calculation node fails, so
  // that its retry is recognised as replayed.
  def keyAfter(wr: Write): int =
    if (answerOf(wr) != Applied) key.get(wr.calcNode)
    else if (wr.kind == "release") wr.key
    else if (wr.kind == "count") wr.next
    else key.get(wr.calcNode)

  // ------------------------------------------------------------
  // Actions
  // ------------------------------------------------------------

  action init = all {
    status' = CALC_NODES.mapBy(n => LPending),
    attempts' = CALC_NODES.mapBy(n => 0),
    key' = CALC_NODES.mapBy(n => NO_KEY),
    nextKey' = firstId,
    counts' = Map(),
    attributedStops' = CALC_NODES.mapBy(n => 0),
    phase' = CALC_NODES.mapBy(n => NoWorkItem),
    tkey' = CALC_NODES.mapBy(n => NO_KEY),
    holder' = CALC_NODES.mapBy(n => ""),
    life' = WORKERS.mapBy(w => Idle),
    pend' = Set(),
    restarts' = 0,
    replayed' = false,
    staleDiscarded' = false,
  }

  // One calculation store write and, when the reply arrives (Ok), the dispatcher following
  // the calculation store. With a lost reply the dispatcher keeps its state (D-095) and the
  // write waits in pend for its retry. lifeBase and pendBase are the
  // dispatcher's worker states and pending writes before the answer.
  action evaluate(wr: Write, r: Reply, lifeBase: str -> Life, pendBase: Set[Write]): bool = {
    val n = wr.calcNode
    val evald = r != LostUncommitted
    val ans = answerOf(wr)
    val st2 = if (evald) stAfter(wr) else status.get(n)
    val k2 = if (evald) keyAfter(wr) else key.get(n)
    val counted = evald and ans == Applied and wr.kind == "count"
    val keep = st2 == LComputing and phase.get(n) != NoWorkItem and tkey.get(n) == k2
    val w = holder.get(n)
    val oldRuns = phase.get(n) == Running and not(keep)
    val freed = st2 == LComplete and tkey.get(n) == k2
    all {
      status' = status.set(n, st2),
      attempts' = attempts.set(n, if (evald) attAfter(wr) else attempts.get(n)),
      key' = key.set(n, k2),
      counts' = if (counted) bump(counts, wr.key) else counts,
      attributedStops' = if (counted) attributedStops.set(n, attributedStops.get(n) + 1) else attributedStops,
      if (r == Ok) all {
        phase' = phase.set(n, if (keep) phase.get(n) else if (st2 == LComputing) Queued else NoWorkItem),
        tkey' = tkey.set(n, if (st2 == LComputing) k2 else NO_KEY),
        holder' = holder.set(n, if (keep) holder.get(n) else ""),
        life' = if (not(oldRuns)) lifeBase
                else lifeBase.set(w, if (freed and lifeBase.get(w) == Busy) Idle else Stopped),
        pend' = pendBase.exclude(Set(wr)),
        replayed' = (replayed or ans == Replayed),
        staleDiscarded' = (staleDiscarded or (wr.kind == "commit" and ans == Stale)),
      } else all {
        phase' = phase, tkey' = tkey, holder' = holder, life' = lifeBase,
        pend' = pendBase.union(Set(wr)),
        replayed' = replayed, staleDiscarded' = staleDiscarded,
      },
    }
  }

  // A first dispatch (or the release of a held-back calculation node): the key is allocated
  // before the write, which turns the calculation node computing with that key.
  // spec: 02b-calculation-node-execution#DispatchCalculationNode, 02b-calculation-node-execution#HeldBackCalculationNodeDispatched
  action release(n: int, r: Reply): bool = all {
    status.get(n) == LPending,
    attempts.get(n) == 0,
    phase.get(n) == NoWorkItem,
    not(pendingFor(n)),
    nextKey' = nextKey + 1,
    evaluate({ kind: "release", calcNode: n, key: nextKey, next: NO_KEY }, r, life, pend),
    restarts' = restarts,
  }

  // An idle worker takes a queued work item (a bundle of one). No calculation store write.
  action take(w: str, n: int): bool = all {
    life.get(w) == Idle,
    phase.get(n) == Queued,
    phase' = phase.set(n, Running),
    holder' = holder.set(n, w),
    life' = life.set(w, Busy),
    status' = status, attempts' = attempts, key' = key, nextKey' = nextKey,
    counts' = counts, attributedStops' = attributedStops, tkey' = tkey, pend' = pend,
    restarts' = restarts, replayed' = replayed, staleDiscarded' = staleDiscarded,
  }

  // The worker process exits while it runs the work item: the crash write counts
  // the work item and carries the next work item's key. The process is gone whatever
  // the reply.
  // spec: 07d-job-dispatch#WorkerDies, 02b-calculation-node-execution#ComputationCrashes
  // A pending count of the same work item (a timeout's write whose reply was lost)
  // is reused, with its keys; a work item whose commit waits is a reported one, see
  // reportedWorkerExits.
  action workerExits(w: str, n: int, r: Reply): bool = {
    val p = pend.filter(x => x.kind == "count" and x.calcNode == n and x.key == tkey.get(n))
    val fresh: Write = { kind: "count", calcNode: n, key: tkey.get(n), next: nextKey }
    val wr = if (p.size() == 0) fresh else p.getOnlyElement()
    all {
      life.get(w) != Stopped,
      phase.get(n) == Running,
      holder.get(n) == w,
      not(pend.exists(x => x.kind == "commit" and x.calcNode == n and x.key == tkey.get(n))),
      nextKey' = if (p.size() == 0) nextKey + 1 else nextKey,
      evaluate(wr, r, life.set(w, Stopped), pend.exclude(p)),
      restarts' = restarts,
    }
  }

  // A worker exits after it reported its work item: the commit is still pending.
  // The exit writes nothing: the pending commit is dropped, the work item of a
  // computing calculation node is queued again with its current key, and the worker is gone.
  // spec: 07d-job-dispatch#WorkerDies
  action reportedWorkerExits(w: str, n: int): bool = {
    val pc = pend.filter(x => x.kind == "commit" and x.calcNode == n and x.key == tkey.get(n))
    all {
      life.get(w) != Stopped,
      phase.get(n) == Running,
      holder.get(n) == w,
      pend.exists(x => x.kind == "commit" and x.calcNode == n and x.key == tkey.get(n)),
      life' = life.set(w, Stopped),
      status' = status, attempts' = attempts, key' = key, nextKey' = nextKey,
      counts' = counts, attributedStops' = attributedStops,
      phase' = phase.set(n, if (status.get(n) == LComputing) Queued else NoWorkItem),
      tkey' = tkey.set(n, if (status.get(n) == LComputing) key.get(n) else NO_KEY),
      holder' = holder.set(n, ""),
      pend' = pend.exclude(pc),
      restarts' = restarts,
      replayed' = replayed,
      staleDiscarded' = staleDiscarded,
    }
  }

  // The running work item times out: the same crash write. The worker is stopped
  // only once the reply arrives; with the reply lost it goes on running, and its
  // timer is disarmed while the write waits.
  // spec: 07d-job-dispatch#WorkerStoppedForTimeout, 02b-calculation-node-execution#ComputationCrashes
  action timeout(w: str, n: int, r: Reply): bool = all {
    life.get(w) == Busy,
    phase.get(n) == Running,
    holder.get(n) == w,
    not(pend.exists(x => x.calcNode == n and x.key == tkey.get(n))),
    not(pend.exists(x => x.kind == "commit" and x.calcNode == n and x.key == tkey.get(n))),
    nextKey' = nextKey + 1,
    evaluate({ kind: "count", calcNode: n, key: tkey.get(n), next: nextKey }, r, life, pend),
    restarts' = restarts,
  }

  // The worker reports success: the commit carries the work item's key. Progress
  // drops a pending timeout write of the same work item (the epoch guard): if that
  // write had committed, the commit is stale and the dispatcher follows the
  // calculation store (the success is discarded, the worker stopped, the requeued work item
  // queued).
  // spec: 07d-job-dispatch#BundleCommitted, 02b-calculation-node-execution#ComputationSucceeds
  action report(w: str, n: int, r: Reply): bool = {
    val k = tkey.get(n)
    all {
      life.get(w) == Busy,
      phase.get(n) == Running,
      holder.get(n) == w,
      not(pend.exists(x => x.kind == "commit" and x.calcNode == n and x.key == k)),
      nextKey' = nextKey,
      evaluate({ kind: "commit", calcNode: n, key: k, next: 0 }, r, life,
               pend.filter(x => not(x.kind == "count" and x.calcNode == n and x.key == k))),
      restarts' = restarts,
    }
  }

  // The retry of a write whose reply was lost: the same write, the same keys.
  // spec: 02b-calculation-node-execution#CrashWriteNotCurrent, 07d-job-dispatch#WorkerStoppedForTimeout
  action retry(wr: Write, r: Reply): bool = all {
    pend.contains(wr),
    nextKey' = nextKey,
    evaluate(wr, r, life, pend),
    restarts' = restarts,
  }

  // A stopped worker that holds no work item is replaced by a new process.
  action respawn(w: str): bool = all {
    life.get(w) == Stopped,
    CALC_NODES.forall(n => not(phase.get(n) == Running and holder.get(n) == w)),
    life' = life.set(w, Idle),
    status' = status, attempts' = attempts, key' = key, nextKey' = nextKey,
    counts' = counts, attributedStops' = attributedStops, phase' = phase, tkey' = tkey,
    holder' = holder, pend' = pend, restarts' = restarts, replayed' = replayed,
    staleDiscarded' = staleDiscarded,
  }

  // The control plane restarts: the dispatcher's memory (work items, pending
  // writes, workers) is gone; the calculation store, its keys and the key sequence are kept.
  // Every computing calculation node is queued again, uncounted, with its current key; a
  // committed write whose reply was lost is found in the calculation store.
  // spec: 07d-job-dispatch#ControlPlaneRecovered
  action cpRestart = all {
    restarts < 1,
    phase' = CALC_NODES.mapBy(n => if (status.get(n) == LComputing) Queued else NoWorkItem),
    tkey' = CALC_NODES.mapBy(n => if (status.get(n) == LComputing) key.get(n) else NO_KEY),
    holder' = CALC_NODES.mapBy(n => ""),
    life' = WORKERS.mapBy(w => Idle),
    pend' = Set(),
    restarts' = restarts + 1,
    status' = status, attempts' = attempts, key' = key, nextKey' = nextKey,
    counts' = counts, attributedStops' = attributedStops, replayed' = replayed,
    staleDiscarded' = staleDiscarded,
  }

  action step = {
    nondet w = WORKERS.oneOf()
    nondet n = CALC_NODES.oneOf()
    nondet r = Set(Ok, LostCommitted, LostUncommitted).oneOf()
    nondet wr = pend.union(Set(NOWRITE)).oneOf()
    any {
      release(n, r),
      take(w, n),
      workerExits(w, n, r),
      reportedWorkerExits(w, n),
      timeout(w, n, r),
      report(w, n, r),
      retry(wr, r),
      respawn(w),
      cpRestart,
    }
  }

  // ------------------------------------------------------------
  // Properties
  // ------------------------------------------------------------

  // A work item is counted at most once, however often its crash write is retried.
  // spec: 02b-calculation-node-execution#ComputationCrashes, 02b-calculation-node-execution#CrashWriteNotCurrent
  val countedOncePerKey = counts.keys().forall(k => counts.get(k) <= 1)

  // Attempts move only with a dispatch and a count.
  val attemptsMatchCounts = CALC_NODES.forall(n =>
    attempts.get(n) == attributedStops.get(n) +
      (if (status.get(n) == LComputing or status.get(n) == LComplete) 1 else 0))

  // No calculation node is left computing without a work item: the dispatcher holds one, or a
  // write of the calculation node waits for its retry and will follow the calculation store.
  // spec: 07d-job-dispatch#WorkItemFollowsCalcStore
  val computingHasWorkItem = CALC_NODES.forall(n =>
    status.get(n) == LComputing implies (phase.get(n) != NoWorkItem or pendingFor(n)))

  // A worker runs a replaced work item only while a write of its calculation node waits for a
  // retry: the dispatcher does not know yet, and the next answer stops it.
  // spec: 07d-job-dispatch#WorkItemFollowsCalcStore, 07d-job-dispatch#BundleCommitted
  val staleWorkItemResolving = CALC_NODES.forall(n =>
    (phase.get(n) == Running and tkey.get(n) != key.get(n)) implies pendingFor(n))

  // Keys are never reused: every key in use is below the sequence.
  val keysFromSequence = CALC_NODES.forall(n => key.get(n) < nextKey and tkey.get(n) < nextKey)

  val safety = and {
    countedOncePerKey, attemptsMatchCounts, computingHasWorkItem,
    staleWorkItemResolving, keysFromSequence,
  }

  // Witnesses, meant to be violated: every calculation node settles; a retry is answered
  // replayed; a late success of a replaced work item is discarded.
  val notAllSettled = not(CALC_NODES.forall(n =>
    status.get(n) == LComplete or status.get(n) == LFailed))
  val notReplayed = not(replayed)
  val notStaleDiscarded = not(staleDiscarded)

  // Scenario: a crash write commits and its reply is lost; the retry answers
  // replayed and counts no attempt. Calculation node 0 has one attempt left: a second count
  // (mutant no_fence) fails it.
  run lostCrashReplyTest =
    init
      .then(release(0, Ok))
      .then(take("w1", 0))
      .then(workerExits("w1", 0, LostCommitted))
      .expect(attempts.get(firstId) == 2 and key.get(firstId) == 1 and phase.get(firstId) == Running
              and pend.size() == 1)
      .then(retry({ kind: "count", calcNode: firstId, key: firstId, next: 1 }, Ok))
      .expect(status.get(firstId) == LComputing and attempts.get(firstId) == 2 and replayed
              and phase.get(firstId) == Queued and tkey.get(firstId) == 1 and pend == Set()
              and safety)

  // Scenario: a timeout's crash write commits, the reply is lost, and the old
  // worker reports success before the retry fires. The commit is stale: the
  // success is discarded, the worker stopped, the requeued work item queued; it
  // then completes on another worker.
  run lateSuccessTest =
    init
      .then(release(0, Ok))
      .then(take("w1", 0))
      .then(timeout("w1", 0, LostCommitted))
      .expect(key.get(firstId) == 1 and life.get("w1") == Busy and phase.get(firstId) == Running)
      .then(report("w1", 0, Ok))
      .expect(status.get(firstId) == LComputing and staleDiscarded and phase.get(firstId) == Queued
              and tkey.get(firstId) == 1 and life.get("w1") == Stopped and pend == Set()
              and attempts.get(firstId) == 2 and safety)
      .then(take("w2", 0))
      .then(report("w2", 0, Ok))
      .expect(status.get(firstId) == LComplete and attempts.get(firstId) == 2 and safety)

  // Scenario: the reply of a crash write is lost and the control plane restarts
  // before the retry: recovery finds the requeue in the calculation store (bug g).
  run lostReplyRestartTest =
    init
      .then(release(0, Ok))
      .then(take("w1", 0))
      .then(workerExits("w1", 0, LostCommitted))
      .then(cpRestart)
      .expect(phase.get(firstId) == Queued and tkey.get(firstId) == 1 and attempts.get(firstId) == 2
              and pend == Set() and safety)
}

// The behaviour: the calculation store fences every write by its key.
module calc_store_fence {
  import calc_store_fence_model(MUTANT = "none").*
}

// Negative control: the calculation store ignores the keys.
module calc_store_fence_mutant_no_fence {
  import calc_store_fence_model(MUTANT = "no_fence").*
}
