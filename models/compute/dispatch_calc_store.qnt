// -*- mode: Quint -*-
//
// Dispatch of spec 07d against the calculation store of spec 02b, as two
// halves: the CALCULATION STORE (one state per calculation node, its dispatch count, the calculation nodes held
// back for capacity) and the DISPATCHER (the bounded work queue of work items, workers,
// bundles, timeouts). bundled_dispatch.qnt keeps both in one calculation node state; here
// they are separate variables, and computingHasWorkItem joins them.
//
// Vocabulary: "count" is the dispatch sense only: an attempt is counted against a
// work item when a stop counts it (the capital sense is another term). The attributed
// work item is the one a stop is attributed to; every other held work item is an
// unattributed work item, requeued uncounted. attributedStops is a ghost: the counted
// stops per calculation node.
//
// Each action is one event of the code, as in dispatcher.ex: taking a bundle
// also releases held-back calculation nodes into the room it leaves; the last report of a
// bundle also commits it; a count that is retried also requeues the work item.
//
// What is modelled: the work queue with capacity (D-095: a first dispatch is held
// back when the work queue is full, a retry is never held back), bundles of up to
// BUNDLE work items, the start and the report of each work item, a process exit and a
// host loss (each counts an attempt only against its attributed work item, D-094), timeouts that count the
// attributed work item only, a timeout whose calculation store write fails and is retried against the
// epoch it was decided at, a bundle the transport could not send, and one
// control-plane restart (cpRestart): the dispatcher's memory is gone, the calculation store
// is kept, and every computing calculation node is queued again uncounted.
//
// What is not modelled: time (a timeout may fire at any moment), priorities,
// builds, memo hits, recycling, several requests, purged payloads. A failed
// release write (retried by the code) is not modelled; a unit test covers it.
// The crash committed in the calculation store whose requeue was lost (bug g) is reachable
// as crash-then-cpRestart; the double count after a lost commit reply is
// modelled in calc_store_fence.qnt (D-104).
//
// Instance `dispatch_calc_store` is the behaviour. The `dispatch_calc_store_mutant_*`
// instances are negative controls, not behaviour: each removes one control and
// must break the property that guards it (see models/README.md).

module dispatch_calc_store_model {
  import entities.* from "../entities"
  export entities.*

  // The one parameter: "none" is the behaviour; each other value removes one
  // control (see the instances at the bottom).
  const MUTANT: str
  pure val CALC_NODES: Set[CalcNodeId] = calcNodesOf(3)
  pure val WORKERS: Set[WorkerId] = workersOf
  pure val BUNDLE = 2                // config.bundle_size
  pure val MAX_ATTEMPTS = 2          // dispatches a calculation node may take before it fails
  pure val WORK_QUEUE_CAP = 1             // config.work_queue_capacity
  // Capacity checked before the calculation store turns computing (off in mutant no_room).
  val WORK_QUEUE_GUARD = MUTANT != "no_room"
  // Progress clears a pending timeout retry (off in mutant no_guard).
  val GUARD = MUTANT != "no_guard"
  // A failed send counts attempts (on in mutant send_counts only).
  val SEND_COUNTS = MUTANT == "send_counts"
  // Taking a bundle releases held-back calculation nodes (off in mutant no_held_back).
  val DISPATCH_HELD_BACK = MUTANT != "no_held_back"
  // A process exit or host loss counts an attempt against every held work item (on in mutant count_all only).
  val COUNT_ALL = MUTANT == "count_all"
  // A control-plane restart requeues the computing calculation nodes (off in mutant no_recover).
  val RECOVER = MUTANT != "no_recover"

  type CalcStoreSt = | LPending | LComputing | LComplete | LFailed
  type Phase = | NoWorkItem | Queued | Assigned | Reported
  type Timer = | TNone | TStart | TCompute

  // Calculation store.
  var calc_store: int -> CalcStoreSt
  var attempts: int -> int           // dispatches of the calculation node (DispatchCalculationNode)
  var attributedStops: int -> int             // ghost: counts for a crash or timeout of its work item
  // Dispatcher.
  var phase: int -> Phase
  var holder: int -> str             // worker holding the work item, "" when none
  var heldBack: Set[int]             // first dispatch refused for capacity, waiting for room
  var life: str -> Life
  var timer: str -> Timer            // TStart: armed, nothing started; TCompute: armed, a work item started
  var running: str -> bool           // a work item of the bundle has started and not reported
  var epoch: str -> int              // ghost: accepted starts and reports of the worker
  var retry: str -> int              // -1 none, else the epoch of a timeout whose write failed
  var staleCount: bool              // ghost: a timeout counted after the worker progressed
  var refused: bool                  // ghost: some first dispatch was held back for capacity
  var overCounted: bool              // ghost: a stop counted a work item that is not its attributed work item
  var restarts: int                  // control-plane restarts so far (at most one)

  // ------------------------------------------------------------
  // Helpers
  // ------------------------------------------------------------

  def queuedCount: int = CALC_NODES.filter(n => phase.get(n) == Queued).size()

  def room: bool = queuedCount < WORK_QUEUE_CAP

  def assigned(w: str): Set[int] =
    CALC_NODES.filter(n => phase.get(n) == Assigned and holder.get(n) == w)

  def reported(w: str): Set[int] =
    CALC_NODES.filter(n => phase.get(n) == Reported and holder.get(n) == w)

  def held(w: str): Set[int] = assigned(w).union(reported(w))

  // The lowest assigned work item: the one the worker runs next, or is running (the
  // attributed work item of a timeout, and of a process exit).
  def attributedOf(w: str): Set[int] =
    CALC_NODES.filter(n => assigned(w).contains(n) and assigned(w).forall(m => n <= m))

  // The lowest BUNDLE queued work items: what an idle worker takes.
  def nextBundle: Set[int] =
    CALC_NODES.filter(n => phase.get(n) == Queued and
      CALC_NODES.filter(m => m < n and phase.get(m) == Queued).size() < BUNDLE)

  // ------------------------------------------------------------
  // Actions
  // ------------------------------------------------------------

  action init = all {
    calc_store' = CALC_NODES.mapBy(n => LPending),
    attempts' = CALC_NODES.mapBy(n => 0),
    attributedStops' = CALC_NODES.mapBy(n => 0),
    phase' = CALC_NODES.mapBy(n => NoWorkItem),
    holder' = CALC_NODES.mapBy(n => ""),
    heldBack' = Set(),
    life' = WORKERS.mapBy(w => Idle),
    timer' = WORKERS.mapBy(w => TNone),
    running' = WORKERS.mapBy(w => false),
    epoch' = WORKERS.mapBy(w => 0),
    retry' = WORKERS.mapBy(w => -1),
    staleCount' = false,
    refused' = false,
    overCounted' = false,
    restarts' = 0,
  }

  // A first dispatch, with room and no older calculation node held back for capacity
  // (HeldBackCalculationNodeDispatched comes first). Without the capacity guard (mutant
  // no_room) the calculation store turns computing and the work queue refuses the work item: the
  // calculation node computes with no work item.
  // spec: 07d-job-dispatch#EnqueueJob, 02b-calculation-node-execution#DispatchCalculationNode
  action enqueue(n: int): bool = all {
    calc_store.get(n) == LPending,
    attempts.get(n) == 0,
    heldBack.size() == 0,
    room or not(WORK_QUEUE_GUARD),
    calc_store' = calc_store.set(n, LComputing),
    attempts' = attempts.set(n, attempts.get(n) + 1),
    phase' = phase.set(n, if (room) Queued else NoWorkItem),
    attributedStops' = attributedStops, holder' = holder, heldBack' = heldBack, life' = life,
    timer' = timer, running' = running, epoch' = epoch, retry' = retry,
    staleCount' = staleCount, refused' = refused, overCounted' = overCounted,
    restarts' = restarts,
  }

  // The work queue is full: the first dispatch is answered work_queue_full and keeps no
  // work item; the calculation node waits in heldBack for room. Only with the capacity guard.
  // spec: 07d-job-dispatch#EnqueueJob, 02b-calculation-node-execution#DispatchCalculationNode
  action refuseFresh(n: int): bool = all {
    WORK_QUEUE_GUARD,
    calc_store.get(n) == LPending,
    attempts.get(n) == 0,
    not(room),
    not(heldBack.contains(n)),
    heldBack' = heldBack.union(Set(n)),
    refused' = true,
    calc_store' = calc_store, attempts' = attempts, attributedStops' = attributedStops, phase' = phase,
    holder' = holder, life' = life, timer' = timer, running' = running,
    epoch' = epoch, retry' = retry, staleCount' = staleCount,
    overCounted' = overCounted, restarts' = restarts,
  }

  // An idle worker takes the next bundle. The work items it takes leave the work queue,
  // and the room they leave releases the oldest held-back calculation nodes that now fit
  // (HeldBackCalculationNodeDispatched, WorkQueueRoomFreed).
  // spec: 07d-job-dispatch#AssignJob, 02b-calculation-node-execution#HeldBackCalculationNodeDispatched
  // spec: 07d-job-dispatch#WorkQueueRoomFreed
  action takeBundle(w: str): bool = {
    val taken = nextBundle
    val slots = WORK_QUEUE_CAP - (queuedCount - taken.size())
    val released = heldBack.filter(n =>
      DISPATCH_HELD_BACK and heldBack.filter(m => m < n).size() < slots)
    all {
      life.get(w) == Idle,
      taken.size() > 0,
      life' = life.set(w, Busy),
      phase' = CALC_NODES.mapBy(n =>
        if (taken.contains(n)) Assigned
        else if (released.contains(n)) Queued
        else phase.get(n)),
      holder' = CALC_NODES.mapBy(n => if (taken.contains(n)) w else holder.get(n)),
      calc_store' = CALC_NODES.mapBy(n => if (released.contains(n)) LComputing else calc_store.get(n)),
      attempts' = CALC_NODES.mapBy(n =>
        if (released.contains(n)) attempts.get(n) + 1 else attempts.get(n)),
      heldBack' = heldBack.exclude(released),
      timer' = timer.set(w, TStart),
      attributedStops' = attributedStops, running' = running, epoch' = epoch, retry' = retry,
      staleCount' = staleCount, refused' = refused, overCounted' = overCounted,
      restarts' = restarts,
    }
  }

  // The transport cannot send the bundle: nothing ran, so nothing is counted;
  // the work items stay queued and the worker stops. With SEND_COUNTS (mutant
  // only) the send counts an attempt to each work item it tried to send.
  // spec: 07d-job-dispatch#BundleNotDelivered
  action takeBundleSendFails(w: str): bool = all {
    life.get(w) == Idle,
    nextBundle.size() > 0,
    life' = life.set(w, Stopped),
    timer' = timer.set(w, TNone),
    attempts' = CALC_NODES.mapBy(n =>
      if (SEND_COUNTS and nextBundle.contains(n)) attempts.get(n) + 1 else attempts.get(n)),
    calc_store' = calc_store, attributedStops' = attributedStops, phase' = phase, holder' = holder,
    heldBack' = heldBack, running' = running, epoch' = epoch, retry' = retry,
    staleCount' = staleCount, refused' = refused, overCounted' = overCounted,
    restarts' = restarts,
  }

  // The worker says its work item has started; the compute timeout runs from here.
  // Progress clears a pending timeout retry (code: forget_timeouts).
  // spec: 07d-job-dispatch#JobStarted
  action started(w: str): bool = all {
    life.get(w) == Busy,
    timer.get(w) == TStart,
    not(running.get(w)),
    timer' = timer.set(w, TCompute),
    running' = running.set(w, true),
    epoch' = epoch.set(w, epoch.get(w) + 1),
    retry' = if (GUARD) retry.set(w, -1) else retry,
    calc_store' = calc_store, attempts' = attempts, attributedStops' = attributedStops, phase' = phase,
    holder' = holder, heldBack' = heldBack, life' = life,
    staleCount' = staleCount, refused' = refused, overCounted' = overCounted,
    restarts' = restarts,
  }

  // The running (lowest assigned) work item reports its result. When it is the
  // last work item of the bundle, the bundle is committed in the same event: every
  // reported work item completes and the worker is free. Otherwise the next work item
  // is armed and waits to start. Progress clears a pending timeout retry.
  // spec: 07d-job-dispatch#JobSucceeds, 07d-job-dispatch#BundleCommitted
  // spec: 07d-job-dispatch#BundleFinished
  action reportSuccess(w: str, n: int): bool = {
    val last = assigned(w).size() == 1
    val batch = reported(w).union(Set(n))
    all {
      running.get(w),
      phase.get(n) == Assigned,
      holder.get(n) == w,
      assigned(w).forall(m => n <= m),
      phase' = CALC_NODES.mapBy(m =>
        if (last and batch.contains(m)) NoWorkItem
        else if (m == n) Reported
        else phase.get(m)),
      calc_store' = CALC_NODES.mapBy(m => if (last and batch.contains(m)) LComplete else calc_store.get(m)),
      holder' = CALC_NODES.mapBy(m => if (last and batch.contains(m)) "" else holder.get(m)),
      life' = if (last) life.set(w, Idle) else life,
      timer' = timer.set(w, if (last) TNone else TStart),
      running' = running.set(w, false),
      epoch' = epoch.set(w, epoch.get(w) + 1),
      retry' = if (GUARD) retry.set(w, -1) else retry,
      attempts' = attempts, attributedStops' = attributedStops, heldBack' = heldBack,
      staleCount' = staleCount, refused' = refused, overCounted' = overCounted,
      restarts' = restarts,
    }
  }

  // The worker stops. The work items in `counted` are counted: each is requeued
  // with one more attempt (the calculation store stays computing), or, at the attempt cap,
  // failed. The others it holds return to the work queue uncounted. `ruleAttributed` is
  // the work item the rule names: counting anything else over-counts (ghost). The
  // caller sets retry, staleCount and restarts.
  action stopAndCount(w: str, counted: Set[int], ruleAttributed: Set[int]): bool = all {
    life' = life.set(w, Stopped),
    timer' = timer.set(w, TNone),
    running' = running.set(w, false),
    calc_store' = CALC_NODES.mapBy(n =>
      if (counted.contains(n) and attempts.get(n) >= MAX_ATTEMPTS) LFailed
      else calc_store.get(n)),
    attempts' = CALC_NODES.mapBy(n =>
      if (counted.contains(n) and attempts.get(n) < MAX_ATTEMPTS) attempts.get(n) + 1
      else attempts.get(n)),
    attributedStops' = CALC_NODES.mapBy(n => if (counted.contains(n)) attributedStops.get(n) + 1 else attributedStops.get(n)),
    phase' = CALC_NODES.mapBy(n =>
      if (counted.contains(n) and attempts.get(n) >= MAX_ATTEMPTS) NoWorkItem
      else if (held(w).contains(n)) Queued
      else phase.get(n)),
    holder' = CALC_NODES.mapBy(n => if (held(w).contains(n)) "" else holder.get(n)),
    heldBack' = heldBack, epoch' = epoch,
    overCounted' = (overCounted or counted.exists(n => not(ruleAttributed.contains(n)))),
  }

  // A process exit: the worker process is gone and the control plane learns of
  // it at once. The attributed work item is the running work item or, when nothing started, the
  // work item due next (the lowest assigned); the other held work items are requeued
  // uncounted (D-094).
  // spec: 07d-job-dispatch#WorkerExitReported
  action workerExits(w: str): bool = {
    val counted = if (COUNT_ALL) held(w) else attributedOf(w)
    all {
      life.get(w) != Stopped,
      stopAndCount(w, counted, attributedOf(w)),
      retry' = retry.set(w, -1), staleCount' = staleCount, refused' = refused,
      restarts' = restarts,
    }
  }

  // A host loss: the heartbeat timed out. The attributed work item is the running work item only;
  // with nothing started and no timeout write pending nobody is counted, and every
  // held work item is requeued. A pending timeout write is completed (D-104): its
  // attributed work item is counted.
  // spec: 07d-job-dispatch#WorkerDies
  action hostLost(w: str): bool = {
    val rule = attributedOf(w).filter(n => running.get(w) or retry.get(w) == epoch.get(w))
    val counted = if (COUNT_ALL) held(w) else rule
    all {
      life.get(w) != Stopped,
      stopAndCount(w, counted, rule),
      retry' = retry.set(w, -1), staleCount' = staleCount, refused' = refused,
      restarts' = restarts,
    }
  }

  // The running work item is past its timeout, or nothing started in time: the
  // worker is stopped and only the attributed work item is counted; unattributed work items are uncounted
  // (D-094).
  // spec: 07d-job-dispatch#WorkerStoppedForTimeout, 07d-job-dispatch#ComputationTimeoutKillsWorker
  // spec: 07d-job-dispatch#WorkerStartTimesOut
  action timeout(w: str): bool = all {
    timer.get(w) != TNone,
    stopAndCount(w, attributedOf(w), attributedOf(w)),
    retry' = retry.set(w, -1), staleCount' = staleCount, refused' = refused,
    restarts' = restarts,
  }

  // The calculation store write of a timeout fails: nothing is counted; the timeout is
  // disarmed and is evaluated again, against the epoch it was decided at.
  // spec: 07d-job-dispatch#WorkerStoppedForTimeout
  action timeoutWriteFails(w: str): bool = all {
    timer.get(w) != TNone,
    retry.get(w) == -1,
    retry' = retry.set(w, epoch.get(w)),
    timer' = timer.set(w, TNone),
    calc_store' = calc_store, attempts' = attempts, attributedStops' = attributedStops, phase' = phase,
    holder' = holder, heldBack' = heldBack, life' = life, running' = running,
    epoch' = epoch, staleCount' = staleCount, refused' = refused,
    overCounted' = overCounted, restarts' = restarts,
  }

  // The retry of a timeout whose write failed. Progress since then has cleared
  // the retry (GUARD), so a retry that fires has no progress to contradict it;
  // without GUARD (mutant no_guard) the stale timeout stops the worker.
  // spec: 07d-job-dispatch#WorkerStoppedForTimeout
  action retryFires(w: str): bool = all {
    retry.get(w) >= 0,
    life.get(w) != Stopped,
    stopAndCount(w, attributedOf(w), attributedOf(w)),
    retry' = retry.set(w, -1),
    staleCount' = (staleCount or (epoch.get(w) != retry.get(w))),
    refused' = refused,
    restarts' = restarts,
  }

  // The control plane restarts, as one event before any message is taken: the
  // dispatcher's memory is gone (no work item, no held-back calculation node, no worker timer,
  // no retry, no running work item; every worker is a new process and idle), and the
  // calculation store is kept. Held-back calculation nodes stay pending: the planner offers them again.
  // With RECOVER every computing calculation node is queued again, uncounted: the calculation store and
  // the attempts are unchanged, and no start is assumed. Recovery bypasses the
  // capacity check, as a retry does. Without RECOVER (mutant no_recover) the
  // computing calculation nodes have no work item.
  // spec: 07d-job-dispatch#ControlPlaneRecovered
  action cpRestart = all {
    restarts < 1,
    phase' = CALC_NODES.mapBy(n =>
      if (RECOVER and calc_store.get(n) == LComputing) Queued else NoWorkItem),
    holder' = CALC_NODES.mapBy(n => ""),
    heldBack' = Set(),
    life' = WORKERS.mapBy(w => Idle),
    timer' = WORKERS.mapBy(w => TNone),
    running' = WORKERS.mapBy(w => false),
    retry' = WORKERS.mapBy(w => -1),
    restarts' = restarts + 1,
    calc_store' = calc_store, attempts' = attempts, attributedStops' = attributedStops,
    epoch' = epoch, staleCount' = staleCount, refused' = refused,
    overCounted' = overCounted,
  }

  action step = {
    nondet w = WORKERS.oneOf()
    nondet n = CALC_NODES.oneOf()
    any {
      enqueue(n),
      refuseFresh(n),
      takeBundle(w),
      takeBundleSendFails(w),
      started(w),
      reportSuccess(w, n),
      workerExits(w),
      hostLost(w),
      timeout(w),
      timeoutWriteFails(w),
      retryFires(w),
      cpRestart,
    }
  }

  // The same actions with rarer faults (a send failure, a process exit, a host
  // loss, a timeout, a control-plane restart). Random runs of `step` lose both
  // workers before three calculation nodes settle; the progress witness is checked with this
  // step. Replay traces use `step`.
  action deepStep = {
    nondet w = WORKERS.oneOf()
    nondet n = CALC_NODES.oneOf()
    nondet k = 1.to(12).oneOf()  // ordinal-ok: fault-selector roll 1..12, not an id or an attempt count
    any {
      enqueue(n),
      refuseFresh(n),
      takeBundle(w),
      started(w),
      reportSuccess(w, n),
      retryFires(w),
      all { k == 1, takeBundleSendFails(w) },
      all { k == 1, workerExits(w) },
      all { k == 1, hostLost(w) },
      all { k <= 6, timeout(w) },
      all { k <= 6, timeoutWriteFails(w) },
      all { k == 1, cpRestart },
    }
  }

  // ------------------------------------------------------------
  // Properties
  // ------------------------------------------------------------

  // A calculation node is computing exactly when it has a work item: the calculation store and the work queue
  // agree (the capacity check is made before the calculation store turns computing).
  // spec: 07d-job-dispatch#EnqueueJob, 02b-calculation-node-execution#DispatchCalculationNode
  val computingHasWorkItem = CALC_NODES.forall(n =>
    (calc_store.get(n) == LComputing) == (phase.get(n) != NoWorkItem))

  // A held-back calculation node is pending with no dispatch yet.
  val heldBackPending = heldBack.forall(n =>
    calc_store.get(n) == LPending and attempts.get(n) == 0)

  // A timeout whose write failed is not applied after the worker has progressed.
  // spec: 07d-job-dispatch#WorkerStoppedForTimeout
  val noStaleCount = not(staleCount)

  // A lost or exited worker counts an attempt only against its attributed work item; its other work items are
  // requeued uncounted.
  // spec: 07d-job-dispatch#WorkerDies
  val countsOnlyAttributed = not(overCounted)

  // A worker's timer is armed, or a timeout retry is pending, exactly while it
  // is busy with work items it has not finished. Which work item runs is checked by the
  // Dispatcher message-order property test.
  // spec: 07d-job-dispatch#WorkerStartTimesOut, 07d-job-dispatch#JobStarted
  val timerMatchesState = WORKERS.forall(w =>
    (timer.get(w) != TNone or retry.get(w) >= 0) == (life.get(w) == Busy and assigned(w).size() > 0))

  // Attempts move only with a dispatch (and a count for the one dispatch in
  // flight): a send that fails, or an unattributed work item of a timeout, is not counted.
  // spec: 07d-job-dispatch#BundleNotDelivered
  val attemptsMatchCounts = CALC_NODES.forall(n =>
    attempts.get(n) == attributedStops.get(n) +
      (if (calc_store.get(n) == LComputing or calc_store.get(n) == LComplete) 1 else 0))

  val safety = and {
    computingHasWorkItem, heldBackPending, noStaleCount, countsOnlyAttributed,
    timerMatchesState, attemptsMatchCounts,
  }

  // Progress witness: every calculation node ends Complete or Failed. Meant to be violated:
  // the violation is an example run in which the graph settles.
  val notAllSettled = not(CALC_NODES.forall(n =>
    calc_store.get(n) == LComplete or calc_store.get(n) == LFailed))

  // Progress through a refusal: a calculation node was held back for capacity and every calculation node
  // settles without a restart (a restart re-offers held calculation nodes through the
  // planner). The system violates it. The mutant without the release never
  // settles a held-back calculation node, so this holds there: the held-back gap.
  val notRefusedSettled = not(refused and restarts == 0 and CALC_NODES.forall(n =>
    calc_store.get(n) == LComplete or calc_store.get(n) == LFailed))

  // Scenario: calculation node 1 is refused for capacity while calculation node 0 is queued; taking the
  // bundle of calculation node 0 releases calculation node 1; both complete.
  run heldBackTest =
    init
      .then(enqueue(0))
      .then(refuseFresh(1))
      .expect(heldBack == Set(1) and calc_store.get(1) == LPending)
      .then(takeBundle("w1"))
      .expect(phase.get(1) == Queued and heldBack == Set())
      .then(started("w1"))
      .then(reportSuccess("w1", 0))
      .then(takeBundle("w2"))
      .then(started("w2"))
      .then(reportSuccess("w2", 1))
      .expect(calc_store.get(firstId) == LComplete and calc_store.get(1) == LComplete and safety)

  // Scenario: a process exit with a running work item counts that work item only. Calculation node
  // 0 was timed out and requeued; both calculation nodes then sit in one bundle of w2; calculation node 0
  // runs and w2 exits: calculation node 0 is counted (at its cap, so it fails), calculation node 1 is
  // requeued uncounted.
  run exitThenRequeueTest =
    init
      .then(enqueue(0))
      .then(takeBundle("w1"))
      .then(enqueue(1))
      .then(timeout("w1"))
      .then(takeBundle("w2"))
      .then(started("w2"))
      .then(workerExits("w2"))
      .expect(calc_store.get(firstId) == LFailed and phase.get(1) == Queued
              and attempts.get(1) == 1 and attributedStops.get(1) == 0 and safety)

  // Scenario: a host loss with nothing started counts no attempt; the one work item
  // of the bundle goes back to the work queue with its attempt intact.
  run hostLostNothingStartedTest =
    init
      .then(enqueue(0))
      .then(takeBundle("w1"))
      .then(hostLost("w1"))
      .expect(calc_store.get(firstId) == LComputing and phase.get(firstId) == Queued
              and attempts.get(firstId) == 1 and attributedStops.get(firstId) == 0 and safety)

  // Scenario: a crash is counted and requeued, then the control plane restarts.
  // The restart work queues the computing calculation node again without a count: the attempt
  // count is the one the crash left.
  run crashThenRestartTest =
    init
      .then(enqueue(0))
      .then(takeBundle("w1"))
      .then(started("w1"))
      .then(workerExits("w1"))
      .expect(attempts.get(firstId) == 2 and attributedStops.get(firstId) == 1 and phase.get(firstId) == Queued)
      .then(cpRestart)
      .expect(calc_store.get(firstId) == LComputing and phase.get(firstId) == Queued
              and attempts.get(firstId) == 2 and attributedStops.get(firstId) == 1 and safety)

  // D-104: a timeout's calculation store write failed and is pending; the host is lost
  // before the retry. The pending write is completed, so its attributed work item is counted.
  run hostLostAfterFailedTimeoutWriteTest =
    init
      .then(enqueue(0))
      .then(takeBundle("w1"))
      .then(timeoutWriteFails("w1"))
      .then(hostLost("w1"))
      .expect(attempts.get(firstId) == 2 and attributedStops.get(firstId) == 1 and phase.get(firstId) == Queued
              and safety)
}

// The behaviour is MUTANT "none": capacity 1, two workers, bundles of two, two
// dispatches per calculation node. Each mutant passes only its own control.
module dispatch_calc_store {
  import dispatch_calc_store_model(MUTANT = "none").*
}

module dispatch_calc_store_mutant_no_room {
  import dispatch_calc_store_model(MUTANT = "no_room").*
}

module dispatch_calc_store_mutant_no_guard {
  import dispatch_calc_store_model(MUTANT = "no_guard").*
}

module dispatch_calc_store_mutant_send_counts {
  import dispatch_calc_store_model(MUTANT = "send_counts").*
}

module dispatch_calc_store_mutant_no_held_back {
  import dispatch_calc_store_model(MUTANT = "no_held_back").*
}

module dispatch_calc_store_mutant_count_all {
  import dispatch_calc_store_model(MUTANT = "count_all").*
}

module dispatch_calc_store_mutant_no_recover {
  import dispatch_calc_store_model(MUTANT = "no_recover").*
}
