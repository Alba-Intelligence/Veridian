// -*- mode: Quint -*-
//
// Bundled dispatch of spec 07 (D-044, D-045) as a transition system.
//
// Vocabulary: "count" is the dispatch sense only: an attempt is counted against a
// work item when a stop counts it (the capital sense is another term). The attributed
// work item is the one a stop is attributed to; every other held work item is an
// unattributed work item, requeued uncounted. attributedStops is a ghost: the counted
// stops per calculation node.
//
// What is modelled: calculation nodes (one calculation per position), the control plane's
// work items and its view of each worker, the worker processes, "started" messages
// and reports in flight, heartbeat-based loss declaration (including a false
// timeout: the process is alive but declared lost), compute and start timeouts
// (D-094), process death, and one calculation store transaction per bundle.
//
// What is not modelled: priorities beyond "lowest id first", build
// compatibility, memo hits, clocks (a timeout may fire at any moment),
// backpressure, host presence, recycling.
// A work item is the same whatever its purpose (D-071): a recomputation work item
// (a purged payload to rebuild, 02c) is held, reported, committed and lost like
// a computation work item; only the event the graph receives at the end differs, and
// that is outside this model.
//
// Three instances at the bottom. `dispatch` is the behaviour of spec 07: when
// a worker is declared lost, its held work items and its reported but uncommitted
// work items return to the work queue (D-056). Only the counted work item loses an attempt:
// on a host loss, the running work item (none if nothing started, then nobody); on
// a process exit, the running work item or, when nothing started, the lowest
// assigned work item, the next due to start. Every other held work item is requeued
// uncounted. When a worker is stopped for a timeout, only the work item that timed
// out is counted (D-094). The other two are NOT behaviour of the system: they are
// negative controls. `dispatch_mutant_no_reap` leaves reported work items behind, so
// that the gate can show that `noOrphanedReport` still detects the stranded-report
// bug the first version of the spec had. `dispatch_mutant_count_all` counts
// every held work item on any stop and must break `unattributedUncounted`.

module bundled_dispatch {
  import entities.* from "../entities"

  const CALC_NODES: Set[CalcNodeId]
  const WORKERS: Set[WorkerId]
  const BUNDLE: int                 // config.bundle_size
  const MAX_ATTEMPTS: int           // crashes a calculation node may take before it fails
  const REAP_UNCOMMITTED: bool      // true in the system; false only in the mutant
  const MAX_FAULTS: int             // process deaths plus loss declarations per run
  const COUNT_ONLY_ATTRIBUTED: bool     // true in the system; false only in a mutant

  type CalcNodeSt = | Queued | Assigned | Reported | Complete | Failed

  // Control plane.
  var calcNodeSt: int -> CalcNodeSt
  var calcNodeWorker: int -> str        // "" when none
  var attempts: int -> int
  var life: str -> Life             // WorkerProcess.lifecycle
  var cpLive: str -> bool           // false once the host is declared lost
  var commits: int -> int           // calculation store commits per calculation node
  var everComplete: Set[int]
  var cpStarted: int -> bool        // the worker reported the work item started
  var attributedStops: int -> int            // ghost: losses the calculation node is counted with

  // Worker side and the wire.
  var procAlive: str -> bool
  var wHeld: str -> Set[int]        // bundle the process still has to run
  var inflight: Set[(str, int)]     // results sent, not yet received
  var wRun: str -> int              // calculation node the process is running, -1 when none
  var startMsgs: Set[(str, int)]    // "started" sent, not yet received

  // ------------------------------------------------------------
  // Helpers
  // ------------------------------------------------------------

  def assignedTo(w: str): Set[int] =
    CALC_NODES.filter(n => calcNodeSt.get(n) == Assigned and calcNodeWorker.get(n) == w)

  def reportedBy(w: str): Set[int] =
    CALC_NODES.filter(n => calcNodeSt.get(n) == Reported and calcNodeWorker.get(n) == w)

  // Faults so far, derived from the state: dead processes plus hosts declared
  // lost. A process exit is both (it also declares the host lost), so it spends
  // two. Bounding them keeps random runs long enough to make progress, and keeps
  // one exit from taking every worker out of the run.
  def faultCount: int =
    WORKERS.filter(w => not(procAlive.get(w))).size() +
    WORKERS.filter(w => not(cpLive.get(w))).size()

  // Calculation nodes returned to the work queue when w is declared lost.
  def hit(w: str, n: int): bool =
    calcNodeWorker.get(n) == w and
    (calcNodeSt.get(n) == Assigned or (REAP_UNCOMMITTED and calcNodeSt.get(n) == Reported))

  // The work item a worker is running: started and still assigned. At most one.
  def runningOf(w: str): Set[int] =
    CALC_NODES.filter(n => calcNodeSt.get(n) == Assigned and calcNodeWorker.get(n) == w and cpStarted.get(n))

  // The work item a stop counts an attempt against (D-094). A host loss counts an attempt against the running work item,
  // if any. A process exit with nothing started counts an attempt against the next work item due to
  // start, the lowest assigned id: a start timeout would have counted it, and
  // counting it keeps an exit with nothing started from looping for ever.
  def attributedOf(w: str, exited: bool): Set[int] =
    if (exited and runningOf(w).size() == 0)
      assignedTo(w).filter(n => assignedTo(w).forall(m => n <= m))
    else
      runningOf(w)

  // The work items a stop counts. The mutant that counts an attempt against every held work item makes
  // this the whole hit set.
  def countedOf(w: str, exited: bool): Set[int] =
    if (COUNT_ONLY_ATTRIBUTED) attributedOf(w, exited) else CALC_NODES.filter(n => hit(w, n))

  // ------------------------------------------------------------
  // Actions
  // ------------------------------------------------------------

  action init = all {
    calcNodeSt' = CALC_NODES.mapBy(n => Queued),
    calcNodeWorker' = CALC_NODES.mapBy(n => ""),
    attempts' = CALC_NODES.mapBy(n => 0),
    life' = WORKERS.mapBy(w => Idle),
    cpLive' = WORKERS.mapBy(w => true),
    commits' = CALC_NODES.mapBy(n => 0),
    everComplete' = Set(),
    procAlive' = WORKERS.mapBy(w => true),
    wHeld' = WORKERS.mapBy(w => Set()),
    inflight' = Set(),
    cpStarted' = CALC_NODES.mapBy(n => false),
    attributedStops' = CALC_NODES.mapBy(n => 0),
    wRun' = WORKERS.mapBy(w => -1),
    startMsgs' = Set(),
  }

  // AssignJob: an idle worker takes up to BUNDLE queued calculation nodes, lowest id first.
  // spec: 07d-job-dispatch#AssignJob, 07-julia-workers#BundledDispatch
  action takeBundle(w: str): bool = {
    val queued = CALC_NODES.filter(n => calcNodeSt.get(n) == Queued)
    val take = queued.filter(n => queued.filter(m => m < n).size() < BUNDLE)
    all {
      cpLive.get(w),
      life.get(w) == Idle,
      take.size() > 0,
      life' = life.set(w, Busy),
      calcNodeSt' = CALC_NODES.mapBy(n => if (take.contains(n)) Assigned else calcNodeSt.get(n)),
      calcNodeWorker' = CALC_NODES.mapBy(n => if (take.contains(n)) w else calcNodeWorker.get(n)),
      wHeld' = wHeld.set(w, take),
      attempts' = attempts, cpLive' = cpLive, commits' = commits,
      everComplete' = everComplete, procAlive' = procAlive, inflight' = inflight,
      cpStarted' = cpStarted, attributedStops' = attributedStops, wRun' = wRun, startMsgs' = startMsgs,
    }
  }

  // The worker starts the next calculation node of its bundle and says so (D-094).
  action workerStarts(w: str, n: int): bool = all {
    procAlive.get(w),
    wRun.get(w) == -1,
    wHeld.get(w).contains(n),
    wHeld.get(w).forall(m => n <= m),
    wRun' = wRun.set(w, n),
    startMsgs' = startMsgs.union(Set((w, n))),
    calcNodeSt' = calcNodeSt, calcNodeWorker' = calcNodeWorker, attempts' = attempts,
    life' = life, cpLive' = cpLive, commits' = commits,
    everComplete' = everComplete, procAlive' = procAlive, wHeld' = wHeld,
    inflight' = inflight, cpStarted' = cpStarted, attributedStops' = attributedStops,
  }

  // The control plane receives "started". Ignored from a worker declared lost,
  // for a work item it no longer holds, or while another work item counts as running.
  // spec: 07d-job-dispatch#JobStarted, 07-julia-workers#OrderedReports
  action receiveStarted(w: str, n: int): bool = all {
    startMsgs.contains((w, n)),
    // One ordered stream per worker; within a bundle, id order is send order.
    not(inflight.exists(p => p._1 == w and p._2 < n)),
    startMsgs' = startMsgs.exclude(Set((w, n))),
    cpStarted' =
      if (cpLive.get(w) and calcNodeSt.get(n) == Assigned and calcNodeWorker.get(n) == w
          and assignedTo(w).forall(m => not(cpStarted.get(m))))
        cpStarted.set(n, true)
      else cpStarted,
    calcNodeSt' = calcNodeSt, calcNodeWorker' = calcNodeWorker, attempts' = attempts,
    life' = life, cpLive' = cpLive, commits' = commits,
    everComplete' = everComplete, procAlive' = procAlive, wHeld' = wHeld,
    inflight' = inflight, attributedStops' = attributedStops, wRun' = wRun,
  }

  // The worker process finishes the calculation node it is running and sends the result.
  action workerFinishes(w: str, n: int): bool = all {
    procAlive.get(w),
    wRun.get(w) == n,
    wHeld.get(w).contains(n),
    wRun' = wRun.set(w, -1),
    wHeld' = wHeld.set(w, wHeld.get(w).exclude(Set(n))),
    inflight' = inflight.union(Set((w, n))),
    calcNodeSt' = calcNodeSt, calcNodeWorker' = calcNodeWorker, attempts' = attempts,
    life' = life, cpLive' = cpLive, commits' = commits,
    everComplete' = everComplete, procAlive' = procAlive,
    cpStarted' = cpStarted, attributedStops' = attributedStops, startMsgs' = startMsgs,
  }

  // The control plane receives a result. A result from a worker declared lost,
  // or for a work item it no longer holds, is ignored (LivenessFromHeartbeat).
  // spec: 07d-job-dispatch#JobSucceeds, 07b-compute-hosts#LivenessFromHeartbeat
  // spec: 07-julia-workers#OrderedReports
  action receive(w: str, n: int): bool = {
    val accepted =
      cpLive.get(w) and calcNodeSt.get(n) == Assigned and calcNodeWorker.get(n) == w
    all {
      inflight.contains((w, n)),
      not(startMsgs.exists(p => p._1 == w and p._2 <= n)),
      inflight' = inflight.exclude(Set((w, n))),
      calcNodeSt' = if (accepted) calcNodeSt.set(n, Reported) else calcNodeSt,
      cpStarted' = if (accepted) cpStarted.set(n, false) else cpStarted,
      calcNodeWorker' = calcNodeWorker, attempts' = attempts, life' = life,
      cpLive' = cpLive, commits' = commits, everComplete' = everComplete,
      procAlive' = procAlive, wHeld' = wHeld,
      attributedStops' = attributedStops, wRun' = wRun, startMsgs' = startMsgs,
    }
  }

  // BatchedCalcStoreWrite: once every work item of the bundle is reported, the
  // completions are recorded in one transaction; the worker is then free.
  // spec: 07-julia-workers#BatchedCalcStoreWrite, 07d-job-dispatch#BundleFinished
  // spec: 07d-job-dispatch#BundleCommitted
  action commitBundle(w: str): bool = {
    val batch = reportedBy(w)
    all {
      cpLive.get(w),
      life.get(w) == Busy,
      assignedTo(w).size() == 0,
      batch.size() > 0,
      calcNodeSt' = CALC_NODES.mapBy(n => if (batch.contains(n)) Complete else calcNodeSt.get(n)),
      commits' = CALC_NODES.mapBy(n => if (batch.contains(n)) commits.get(n) + 1 else commits.get(n)),
      everComplete' = everComplete.union(batch),
      life' = life.set(w, Idle),
      calcNodeWorker' = calcNodeWorker, attempts' = attempts, cpLive' = cpLive,
      procAlive' = procAlive, wHeld' = wHeld, inflight' = inflight,
      cpStarted' = cpStarted, attributedStops' = attributedStops, wRun' = wRun, startMsgs' = startMsgs,
    }
  }

  // The worker process exits (crash, out-of-memory kill) and the control plane
  // learns of it at once (WorkerExited): the exit counts an attempt against the attributed work item and
  // requeues the other held work items uncounted. Results already sent stay in flight.
  // spec: 07d-job-dispatch#WorkerExitReported
  action procDies(w: str): bool = {
    val attributed = attributedOf(w, true)
    val counted = countedOf(w, true)
    all {
      procAlive.get(w),
      cpLive.get(w),
      faultCount < MAX_FAULTS,
      stopWith(w, attributed, counted, true),
    }
  }

  // Heartbeat timeout: the worker is declared lost. A loss counts an attempt against the running
  // work item only, or nobody if nothing started; the other held work items are
  // requeued uncounted. Enabled whether or not the process is really alive
  // (false timeout).
  // spec: 07b-compute-hosts#HostSilent, 07b-compute-hosts#HostLost
  // spec: 07d-job-dispatch#WorkerDies
  action declareLost(w: str): bool = {
    val attributed = attributedOf(w, false)
    val counted = countedOf(w, false)
    all {
      cpLive.get(w),
      faultCount < MAX_FAULTS,
      stopWith(w, attributed, counted, false),
    }
  }

  // The effect of stopping a worker: the counted work items lose an attempt and
  // return to the work queue, or fail at their last attempt; every other work item the
  // worker holds (assigned or, with the reap, reported) returns uncounted. The
  // attributed work item is the work item the rule names, for the ghost `attributedStops`. `dead` says the
  // process has exited; a stop by timeout leaves the process as it is.
  action stopWith(w: str, attributed: Set[int], counted: Set[int], dead: bool): bool = all {
    cpLive' = cpLive.set(w, false),
    life' = life.set(w, Stopped),
    procAlive' = if (dead) procAlive.set(w, false) else procAlive,
    wHeld' = if (dead) wHeld.set(w, Set()) else wHeld,
    wRun' = if (dead) wRun.set(w, -1) else wRun,
    calcNodeSt' = CALC_NODES.mapBy(n =>
      if (counted.contains(n))
        (if (attempts.get(n) + 1 >= MAX_ATTEMPTS) Failed else Queued)
      else if (hit(w, n)) Queued
      else calcNodeSt.get(n)),
    attempts' = CALC_NODES.mapBy(n =>
      if (counted.contains(n)) attempts.get(n) + 1 else attempts.get(n)),
    attributedStops' = CALC_NODES.mapBy(n =>
      if (attributed.contains(n)) attributedStops.get(n) + 1 else attributedStops.get(n)),
    calcNodeWorker' = CALC_NODES.mapBy(n => if (hit(w, n)) "" else calcNodeWorker.get(n)),
    cpStarted' = CALC_NODES.mapBy(n => if (hit(w, n)) false else cpStarted.get(n)),
    commits' = commits, everComplete' = everComplete,
    inflight' = inflight, startMsgs' = startMsgs,
  }

  // A timeout stops the worker (D-093). The work item that timed out, c, is counted;
  // every other work item it hits returns to the work queue uncounted (D-094).
  action stopFor(w: str, c: int): bool = {
    val attributed = Set(c)
    val counted = if (COUNT_ONLY_ATTRIBUTED) attributed else CALC_NODES.filter(n => hit(w, n))
    stopWith(w, attributed, counted, false)
  }

  // The running work item is past compute_timeout.
  // spec: 07d-job-dispatch#ComputationTimeoutKillsWorker
  // spec: 07d-job-dispatch#RecomputationTimeoutKillsWorker
  // spec: 07d-job-dispatch#WorkerStoppedForTimeout
  action computeTimeout(w: str, c: int): bool = all {
    cpLive.get(w),
    faultCount < MAX_FAULTS,
    calcNodeSt.get(c) == Assigned,
    calcNodeWorker.get(c) == w,
    cpStarted.get(c),
    stopFor(w, c),
  }

  // Nothing started within start_timeout: the work item due next is counted.
  // spec: 07d-job-dispatch#WorkerStartTimesOut
  // spec: 07d-job-dispatch#WorkerStoppedForTimeout
  action startTimeout(w: str, c: int): bool = all {
    cpLive.get(w),
    faultCount < MAX_FAULTS,
    life.get(w) == Busy,
    assignedTo(w).contains(c),
    assignedTo(w).forall(m => c <= m),
    assignedTo(w).forall(m => not(cpStarted.get(m))),
    stopFor(w, c),
  }

  action step = {
    nondet w = WORKERS.oneOf()
    nondet n = CALC_NODES.oneOf()
    any {
      takeBundle(w),
      workerStarts(w, n),
      receiveStarted(w, n),
      workerFinishes(w, n),
      receive(w, n),
      commitBundle(w),
      procDies(w),
      declareLost(w),
      computeTimeout(w, n),
      startTimeout(w, n),
    }
  }

  // The same actions with rarer faults: runs stay long enough for a loss to
  // meet a held report. For the spec gate only; replay traces use `step`.
  action deepStep = {
    nondet w = WORKERS.oneOf()
    nondet n = CALC_NODES.oneOf()
    nondet k = 1.to(12).oneOf()  // ordinal-ok: fault-selector roll 1..12, not an id or an attempt count
    any {
      takeBundle(w),
      workerStarts(w, n),
      receiveStarted(w, n),
      workerFinishes(w, n),
      receive(w, n),
      commitBundle(w),
      all { k == 1, procDies(w) },
      all { k == 1, declareLost(w) },
      all { k <= 6, computeTimeout(w, n) },
      all { k <= 6, startTimeout(w, n) },
    }
  }

  // ------------------------------------------------------------
  // Properties
  // ------------------------------------------------------------

  // BundleWithinLimit (spec 07).
  // spec: 07d-job-dispatch#BundleWithinLimit
  val bundleWithinLimit =
    WORKERS.forall(w => assignedTo(w).size() <= BUNDLE)

  // A completed calculation node never leaves Complete, and is recorded once.
  val completeStaysComplete = everComplete.forall(n => calcNodeSt.get(n) == Complete)
  // spec: 07-julia-workers#BatchedCalcStoreWrite
  val committedOnce = CALC_NODES.forall(n => commits.get(n) <= 1)

  // A work item is only held by a worker the control plane considers alive.
  val assignedToLive = CALC_NODES.forall(n =>
    if (calcNodeSt.get(n) == Assigned) cpLive.get(calcNodeWorker.get(n)) else true)

  // The workers run a bundle one calculation node at a time (BundledDispatch).
  val oneRunning = WORKERS.forall(w =>
    assignedTo(w).filter(n => cpStarted.get(n)).size() <= 1)

  // The calculation node universe is the dense 0-based ids (D-121).
  val universeDense = CALC_NODES == calcNodesOf(CALC_NODES.size())

  val safety = and {
    universeDense,
    bundleWithinLimit, completeStaysComplete, committedOnce, assignedToLive,
    oneRunning,
  }

  // A calculation node is counted only when it is the attributed work item of a stop: the running work item
  // of a timeout (D-094), of a host loss, or of an exit (attributedOf). `attributedStops`
  // counts an attempt against the attributed work item by the rule; `attempts` moves by the counts applied.
  // spec: 07d-job-dispatch#WorkerStoppedForTimeout
  val unattributedUncounted = CALC_NODES.forall(n => attempts.get(n) == attributedStops.get(n))

  // No calculation node is stuck waiting for a calculation store commit that cannot happen.
  val noOrphanedReport = CALC_NODES.forall(n =>
    if (calcNodeSt.get(n) == Reported) cpLive.get(calcNodeWorker.get(n)) else true)

  // Progress witness: every calculation node ends Complete or Failed. This is meant to be
  // violated; the violation is the example run that shows the protocol works.
  val notAllSettled = not(CALC_NODES.forall(n =>
    calcNodeSt.get(n) == Complete or calcNodeSt.get(n) == Failed))

  // ------------------------------------------------------------
  // Scenarios
  // ------------------------------------------------------------

  // D-056: a worker is lost holding one reported and one assigned calculation node; both
  // return to the work queue and another worker completes them. Random runs rarely
  // reach this (faults tend to come before any report), so it is stated here.
  // It must fail in the mutant without the reap.
  run lossWithReportTest =
    init
      .then(takeBundle("w1"))
      .then(workerStarts("w1", 0))
      .then(receiveStarted("w1", 0))
      .then(workerFinishes("w1", 0))
      .then(receive("w1", 0))
      .then(declareLost("w1"))
      .expect(calcNodeSt.get(firstId) == Queued and calcNodeSt.get(1) == Queued)
      .then(takeBundle("w2"))
      .then(workerStarts("w2", 0))
      .then(receiveStarted("w2", 0))
      .then(workerFinishes("w2", 0))
      .then(receive("w2", 0))
      .then(workerStarts("w2", 1))
      .then(receiveStarted("w2", 1))
      .then(workerFinishes("w2", 1))
      .then(receive("w2", 1))
      .then(commitBundle("w2"))
      .expect(safety and noOrphanedReport)

  // D-094: the second calculation node hangs after the first is reported. Only the second is
  // counted; both return to the work queue and another worker completes them.
  run timeoutWithReportTest =
    init
      .then(takeBundle("w1"))
      .then(workerStarts("w1", 0))
      .then(receiveStarted("w1", 0))
      .then(workerFinishes("w1", 0))
      .then(receive("w1", 0))
      .then(workerStarts("w1", 1))
      .then(receiveStarted("w1", 1))
      .then(computeTimeout("w1", 1))
      .expect(calcNodeSt.get(firstId) == Queued and attempts.get(firstId) == 0 and attempts.get(1) == 1)
      .then(takeBundle("w2"))
      .then(workerStarts("w2", 0))
      .then(receiveStarted("w2", 0))
      .then(workerFinishes("w2", 0))
      .then(receive("w2", 0))
      .then(workerStarts("w2", 1))
      .then(receiveStarted("w2", 1))
      .then(workerFinishes("w2", 1))
      .then(receive("w2", 1))
      .then(commitBundle("w2"))
      .expect(safety and noOrphanedReport and unattributedUncounted)

  // D-094: nothing starts, so the first calculation node is counted and the second is not.
  run startTimeoutTest =
    init
      .then(takeBundle("w1"))
      .then(startTimeout("w1", 0))
      .expect(attempts.get(firstId) == 1 and attempts.get(1) == 0 and calcNodeSt.get(1) == Queued)

  // A process exit with a running work item counts that work item only; the next
  // work item of the bundle is requeued uncounted.
  run exitRunningTest =
    init
      .then(takeBundle("w1"))
      .then(workerStarts("w1", 0))
      .then(receiveStarted("w1", 0))
      .then(procDies("w1"))
      .expect(attempts.get(firstId) == 1 and attempts.get(1) == 0 and calcNodeSt.get(firstId) == Queued
              and calcNodeSt.get(1) == Queued and unattributedUncounted)

  // A process exit with nothing started counts an attempt against the work item due next (the lowest).
  run exitNothingStartedTest =
    init
      .then(takeBundle("w1"))
      .then(procDies("w1"))
      .expect(attempts.get(firstId) == 1 and attempts.get(1) == 0 and calcNodeSt.get(1) == Queued
              and unattributedUncounted)

  // A host loss with a running work item counts that work item only.
  run lossRunningTest =
    init
      .then(takeBundle("w1"))
      .then(workerStarts("w1", 0))
      .then(receiveStarted("w1", 0))
      .then(declareLost("w1"))
      .expect(attempts.get(firstId) == 1 and attempts.get(1) == 0 and calcNodeSt.get(1) == Queued
              and unattributedUncounted)

  // A host loss with nothing started counts no attempt: both work items are requeued.
  run lossNothingStartedTest =
    init
      .then(takeBundle("w1"))
      .then(declareLost("w1"))
      .expect(attempts.get(firstId) == 0 and attempts.get(1) == 0 and calcNodeSt.get(firstId) == Queued
              and calcNodeSt.get(1) == Queued and unattributedUncounted)
}

module dispatch_mutant_no_reap {
  import entities.* from "../entities"
  import bundled_dispatch(
    CALC_NODES = calcNodesOf(5),
    WORKERS = Set("w1", "w2"),
    BUNDLE = 2,
    MAX_ATTEMPTS = 2,
    REAP_UNCOMMITTED = false,
    MAX_FAULTS = 2,
    COUNT_ONLY_ATTRIBUTED = true
  ).*
}

module dispatch {
  import entities.* from "../entities"
  import bundled_dispatch(
    CALC_NODES = calcNodesOf(5),
    WORKERS = Set("w1", "w2"),
    BUNDLE = 2,
    MAX_ATTEMPTS = 2,
    REAP_UNCOMMITTED = true,
    MAX_FAULTS = 2,
    COUNT_ONLY_ATTRIBUTED = true
  ).*
}

module dispatch_mutant_count_all {
  import entities.* from "../entities"
  import bundled_dispatch(
    CALC_NODES = calcNodesOf(5),
    WORKERS = Set("w1", "w2"),
    BUNDLE = 2,
    MAX_ATTEMPTS = 2,
    REAP_UNCOMMITTED = true,
    MAX_FAULTS = 2,
    COUNT_ONLY_ATTRIBUTED = false
  ).*
}
