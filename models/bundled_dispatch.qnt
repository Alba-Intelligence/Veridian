// -*- mode: Quint -*-
//
// Bundled dispatch of spec 07 (D-044, D-045) as a transition system.
//
// What is modelled: nodes (one calculation per position), the control plane's
// tickets and its view of each worker, the worker processes, "started" messages
// and reports in flight, heartbeat-based loss declaration (including a false
// timeout: the process is alive but declared lost), compute and start timeouts
// (D-094), process death, and one ledger transaction per bundle.
//
// What is not modelled: priorities beyond "lowest id first", build
// compatibility, memo hits, clocks (a timeout may fire at any moment),
// backpressure, host presence, recycling.
// A ticket is the same whatever its purpose (D-071): a recomputation ticket
// (a purged payload to rebuild, 02c) is held, reported, committed and lost like
// a computation ticket; only the event the graph receives at the end differs, and
// that is outside this model.
//
// Three instances at the bottom. `dispatch` is the behaviour of spec 07: when
// a worker is declared lost, its held tickets and its reported but uncommitted
// tickets return to the queue (D-056), and each is charged an attempt; when it
// is stopped for a timeout, only the ticket that timed out is charged (D-094).
// The other two are NOT behaviour of the system: they are negative controls.
// `dispatch_mutant_no_reap` leaves reported tickets behind, so that the gate can
// show that `noOrphanedReport` still detects the stranded-report bug the first
// version of the spec had. `dispatch_mutant_charge_all` charges every ticket on
// a timeout and must break `bystanderUncharged`.

module bundled_dispatch {
  const NODES: Set[int]
  const WORKERS: Set[str]
  const BUNDLE: int                 // config.bundle_size
  const MAX_ATTEMPTS: int           // crashes a node may take before it fails
  const REAP_UNCOMMITTED: bool      // true in the system; false only in the mutant
  const MAX_FAULTS: int             // process deaths plus loss declarations per run
  const REFUND_BYSTANDERS: bool     // true in the system; false only in a mutant

  type NodeSt = | Queued | Assigned | Reported | Complete | Failed
  type Life = | Idle | Busy | Stopped

  // Control plane.
  var nodeSt: int -> NodeSt
  var nodeWorker: int -> str        // "" when none
  var attempts: int -> int
  var life: str -> Life             // WorkerProcess.lifecycle
  var cpLive: str -> bool           // false once the host is declared lost
  var commits: int -> int           // ledger commits per node
  var everComplete: Set[int]
  var cpStarted: int -> bool        // the worker reported the ticket started
  var blamed: int -> int            // ghost: losses the node is charged with

  // Worker side and the wire.
  var procAlive: str -> bool
  var wHeld: str -> Set[int]        // bundle the process still has to run
  var inflight: Set[(str, int)]     // results sent, not yet received
  var wRun: str -> int              // node the process is running, -1 when none
  var startMsgs: Set[(str, int)]    // "started" sent, not yet received

  // ------------------------------------------------------------
  // Helpers
  // ------------------------------------------------------------

  def assignedTo(w: str): Set[int] =
    NODES.filter(n => nodeSt.get(n) == Assigned and nodeWorker.get(n) == w)

  def reportedBy(w: str): Set[int] =
    NODES.filter(n => nodeSt.get(n) == Reported and nodeWorker.get(n) == w)

  // Faults so far, derived from the state: dead processes plus hosts declared
  // lost. Bounding them keeps random runs long enough to make progress.
  def faultCount: int =
    WORKERS.filter(w => not(procAlive.get(w))).size() +
    WORKERS.filter(w => not(cpLive.get(w))).size()

  // Nodes returned to the queue when w is declared lost.
  def hit(w: str, n: int): bool =
    nodeWorker.get(n) == w and
    (nodeSt.get(n) == Assigned or (REAP_UNCOMMITTED and nodeSt.get(n) == Reported))

  // ------------------------------------------------------------
  // Actions
  // ------------------------------------------------------------

  action init = all {
    nodeSt' = NODES.mapBy(n => Queued),
    nodeWorker' = NODES.mapBy(n => ""),
    attempts' = NODES.mapBy(n => 0),
    life' = WORKERS.mapBy(w => Idle),
    cpLive' = WORKERS.mapBy(w => true),
    commits' = NODES.mapBy(n => 0),
    everComplete' = Set(),
    procAlive' = WORKERS.mapBy(w => true),
    wHeld' = WORKERS.mapBy(w => Set()),
    inflight' = Set(),
    cpStarted' = NODES.mapBy(n => false),
    blamed' = NODES.mapBy(n => 0),
    wRun' = WORKERS.mapBy(w => -1),
    startMsgs' = Set(),
  }

  // AssignJob: an idle worker takes up to BUNDLE queued nodes, lowest id first.
  // spec: 07d-job-dispatch#AssignJob, 07-julia-workers#BundledDispatch
  action takeBundle(w: str): bool = {
    val queued = NODES.filter(n => nodeSt.get(n) == Queued)
    val take = queued.filter(n => queued.filter(m => m < n).size() < BUNDLE)
    all {
      cpLive.get(w),
      life.get(w) == Idle,
      take.size() > 0,
      life' = life.set(w, Busy),
      nodeSt' = NODES.mapBy(n => if (take.contains(n)) Assigned else nodeSt.get(n)),
      nodeWorker' = NODES.mapBy(n => if (take.contains(n)) w else nodeWorker.get(n)),
      wHeld' = wHeld.set(w, take),
      attempts' = attempts, cpLive' = cpLive, commits' = commits,
      everComplete' = everComplete, procAlive' = procAlive, inflight' = inflight,
      cpStarted' = cpStarted, blamed' = blamed, wRun' = wRun, startMsgs' = startMsgs,
    }
  }

  // The worker starts the next node of its bundle and says so (D-094).
  action workerStarts(w: str, n: int): bool = all {
    procAlive.get(w),
    wRun.get(w) == -1,
    wHeld.get(w).contains(n),
    wHeld.get(w).forall(m => n <= m),
    wRun' = wRun.set(w, n),
    startMsgs' = startMsgs.union(Set((w, n))),
    nodeSt' = nodeSt, nodeWorker' = nodeWorker, attempts' = attempts,
    life' = life, cpLive' = cpLive, commits' = commits,
    everComplete' = everComplete, procAlive' = procAlive, wHeld' = wHeld,
    inflight' = inflight, cpStarted' = cpStarted, blamed' = blamed,
  }

  // The control plane receives "started". Ignored from a worker declared lost,
  // for a ticket it no longer holds, or while another ticket counts as running.
  // spec: 07d-job-dispatch#JobStarted, 07-julia-workers#OrderedReports
  action receiveStarted(w: str, n: int): bool = all {
    startMsgs.contains((w, n)),
    // One ordered stream per worker; within a bundle, id order is send order.
    not(inflight.exists(p => p._1 == w and p._2 < n)),
    startMsgs' = startMsgs.exclude(Set((w, n))),
    cpStarted' =
      if (cpLive.get(w) and nodeSt.get(n) == Assigned and nodeWorker.get(n) == w
          and assignedTo(w).forall(m => not(cpStarted.get(m))))
        cpStarted.set(n, true)
      else cpStarted,
    nodeSt' = nodeSt, nodeWorker' = nodeWorker, attempts' = attempts,
    life' = life, cpLive' = cpLive, commits' = commits,
    everComplete' = everComplete, procAlive' = procAlive, wHeld' = wHeld,
    inflight' = inflight, blamed' = blamed, wRun' = wRun,
  }

  // The worker process finishes the node it is running and sends the result.
  action workerFinishes(w: str, n: int): bool = all {
    procAlive.get(w),
    wRun.get(w) == n,
    wHeld.get(w).contains(n),
    wRun' = wRun.set(w, -1),
    wHeld' = wHeld.set(w, wHeld.get(w).exclude(Set(n))),
    inflight' = inflight.union(Set((w, n))),
    nodeSt' = nodeSt, nodeWorker' = nodeWorker, attempts' = attempts,
    life' = life, cpLive' = cpLive, commits' = commits,
    everComplete' = everComplete, procAlive' = procAlive,
    cpStarted' = cpStarted, blamed' = blamed, startMsgs' = startMsgs,
  }

  // The control plane receives a result. A result from a worker declared lost,
  // or for a ticket it no longer holds, is ignored (LivenessFromHeartbeat).
  // spec: 07d-job-dispatch#JobSucceeds, 07b-compute-hosts#LivenessFromHeartbeat
  // spec: 07-julia-workers#OrderedReports
  action receive(w: str, n: int): bool = {
    val accepted =
      cpLive.get(w) and nodeSt.get(n) == Assigned and nodeWorker.get(n) == w
    all {
      inflight.contains((w, n)),
      not(startMsgs.exists(p => p._1 == w and p._2 <= n)),
      inflight' = inflight.exclude(Set((w, n))),
      nodeSt' = if (accepted) nodeSt.set(n, Reported) else nodeSt,
      cpStarted' = if (accepted) cpStarted.set(n, false) else cpStarted,
      nodeWorker' = nodeWorker, attempts' = attempts, life' = life,
      cpLive' = cpLive, commits' = commits, everComplete' = everComplete,
      procAlive' = procAlive, wHeld' = wHeld,
      blamed' = blamed, wRun' = wRun, startMsgs' = startMsgs,
    }
  }

  // BatchedLedgerWrite: once every ticket of the bundle is reported, the
  // completions are recorded in one transaction; the worker is then free.
  // spec: 07-julia-workers#BatchedLedgerWrite, 07d-job-dispatch#BundleFinished
  // spec: 07d-job-dispatch#BundleCommitted
  action commitBundle(w: str): bool = {
    val batch = reportedBy(w)
    all {
      cpLive.get(w),
      life.get(w) == Busy,
      assignedTo(w).size() == 0,
      batch.size() > 0,
      nodeSt' = NODES.mapBy(n => if (batch.contains(n)) Complete else nodeSt.get(n)),
      commits' = NODES.mapBy(n => if (batch.contains(n)) commits.get(n) + 1 else commits.get(n)),
      everComplete' = everComplete.union(batch),
      life' = life.set(w, Idle),
      nodeWorker' = nodeWorker, attempts' = attempts, cpLive' = cpLive,
      procAlive' = procAlive, wHeld' = wHeld, inflight' = inflight,
      cpStarted' = cpStarted, blamed' = blamed, wRun' = wRun, startMsgs' = startMsgs,
    }
  }

  // The worker process exits (crash, out-of-memory kill). Results already sent
  // stay in flight.
  // spec: 07d-job-dispatch#WorkerExitReported
  action procDies(w: str): bool = all {
    procAlive.get(w),
    faultCount < MAX_FAULTS,
    procAlive' = procAlive.set(w, false),
    wHeld' = wHeld.set(w, Set()),
    wRun' = wRun.set(w, -1),
    nodeSt' = nodeSt, nodeWorker' = nodeWorker, attempts' = attempts,
    life' = life, cpLive' = cpLive, commits' = commits,
    everComplete' = everComplete, inflight' = inflight,
    cpStarted' = cpStarted, blamed' = blamed, startMsgs' = startMsgs,
  }

  // Heartbeat timeout: the worker is declared lost, and every ticket it hits is
  // charged. Enabled whether or not the process is really dead (false timeout).
  // spec: 07b-compute-hosts#HostSilent, 07b-compute-hosts#HostLost
  // spec: 07d-job-dispatch#WorkerDies
  action declareLost(w: str): bool = all {
    cpLive.get(w),
    faultCount < MAX_FAULTS,
    cpLive' = cpLive.set(w, false),
    life' = life.set(w, Stopped),
    nodeSt' = NODES.mapBy(n =>
      if (hit(w, n))
        (if (attempts.get(n) + 1 >= MAX_ATTEMPTS) Failed else Queued)
      else nodeSt.get(n)),
    attempts' = NODES.mapBy(n => if (hit(w, n)) attempts.get(n) + 1 else attempts.get(n)),
    nodeWorker' = NODES.mapBy(n => if (hit(w, n)) "" else nodeWorker.get(n)),
    cpStarted' = NODES.mapBy(n => if (hit(w, n)) false else cpStarted.get(n)),
    blamed' = NODES.mapBy(n => if (hit(w, n)) blamed.get(n) + 1 else blamed.get(n)),
    commits' = commits, everComplete' = everComplete,
    procAlive' = procAlive, wHeld' = wHeld, inflight' = inflight,
    wRun' = wRun, startMsgs' = startMsgs,
  }

  // A timeout stops the worker (D-093). The ticket that timed out, c, is charged;
  // every other ticket it hits returns to the queue uncharged (D-094).
  action stopFor(w: str, c: int): bool = {
    val charged = NODES.filter(n => hit(w, n) and (n == c or not(REFUND_BYSTANDERS)))
    all {
      cpLive' = cpLive.set(w, false),
      life' = life.set(w, Stopped),
      nodeSt' = NODES.mapBy(n =>
        if (charged.contains(n))
          (if (attempts.get(n) + 1 >= MAX_ATTEMPTS) Failed else Queued)
        else if (hit(w, n)) Queued
        else nodeSt.get(n)),
      attempts' = NODES.mapBy(n =>
        if (charged.contains(n)) attempts.get(n) + 1 else attempts.get(n)),
      blamed' = blamed.set(c, blamed.get(c) + 1),
      nodeWorker' = NODES.mapBy(n => if (hit(w, n)) "" else nodeWorker.get(n)),
      cpStarted' = NODES.mapBy(n => if (hit(w, n)) false else cpStarted.get(n)),
      commits' = commits, everComplete' = everComplete, procAlive' = procAlive,
      wHeld' = wHeld, wRun' = wRun, inflight' = inflight, startMsgs' = startMsgs,
    }
  }

  // The running ticket is past compute_timeout.
  // spec: 07d-job-dispatch#ComputationTimeoutKillsWorker
  // spec: 07d-job-dispatch#RecomputationTimeoutKillsWorker
  // spec: 07d-job-dispatch#WorkerStoppedForTimeout
  action computeTimeout(w: str, c: int): bool = all {
    cpLive.get(w),
    faultCount < MAX_FAULTS,
    nodeSt.get(c) == Assigned,
    nodeWorker.get(c) == w,
    cpStarted.get(c),
    stopFor(w, c),
  }

  // Nothing started within start_timeout: the ticket due next is charged.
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
    nondet n = NODES.oneOf()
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
    nondet n = NODES.oneOf()
    nondet k = 1.to(12).oneOf()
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

  // A completed node never leaves Complete, and is recorded once.
  val completeStaysComplete = everComplete.forall(n => nodeSt.get(n) == Complete)
  // spec: 07-julia-workers#BatchedLedgerWrite
  val committedOnce = NODES.forall(n => commits.get(n) <= 1)

  // A ticket is only held by a worker the control plane considers alive.
  val assignedToLive = NODES.forall(n =>
    if (nodeSt.get(n) == Assigned) cpLive.get(nodeWorker.get(n)) else true)

  // The workers run a bundle one node at a time (BundledDispatch).
  val oneRunning = WORKERS.forall(w =>
    assignedTo(w).filter(n => cpStarted.get(n)).size() <= 1)

  val safety = and {
    bundleWithinLimit, completeStaysComplete, committedOnce, assignedToLive,
    oneRunning,
  }

  // A node is charged only for its own timeouts and for lost workers (D-094).
  // spec: 07d-job-dispatch#WorkerStoppedForTimeout
  val bystanderUncharged = NODES.forall(n => attempts.get(n) == blamed.get(n))

  // No node is stuck waiting for a ledger commit that cannot happen.
  val noOrphanedReport = NODES.forall(n =>
    if (nodeSt.get(n) == Reported) cpLive.get(nodeWorker.get(n)) else true)

  // Progress witness: every node ends Complete or Failed. This is meant to be
  // violated; the violation is the example run that shows the protocol works.
  val notAllSettled = not(NODES.forall(n =>
    nodeSt.get(n) == Complete or nodeSt.get(n) == Failed))

  // ------------------------------------------------------------
  // Scenarios
  // ------------------------------------------------------------

  // D-056: a worker is lost holding one reported and one assigned node; both
  // return to the queue and another worker completes them. Random runs rarely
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
      .expect(nodeSt.get(0) == Queued and nodeSt.get(1) == Queued)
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

  // D-094: the second node hangs after the first is reported. Only the second is
  // charged; both return to the queue and another worker completes them.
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
      .expect(nodeSt.get(0) == Queued and attempts.get(0) == 0 and attempts.get(1) == 1)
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
      .expect(safety and noOrphanedReport and bystanderUncharged)

  // D-094: nothing starts, so the first node is charged and the second is not.
  run startTimeoutTest =
    init
      .then(takeBundle("w1"))
      .then(startTimeout("w1", 0))
      .expect(attempts.get(0) == 1 and attempts.get(1) == 0 and nodeSt.get(1) == Queued)
}

module dispatch_mutant_no_reap {
  import bundled_dispatch(
    NODES = Set(0, 1, 2, 3, 4),
    WORKERS = Set("w1", "w2"),
    BUNDLE = 2,
    MAX_ATTEMPTS = 2,
    REAP_UNCOMMITTED = false,
    MAX_FAULTS = 2,
    REFUND_BYSTANDERS = true
  ).*
}

module dispatch {
  import bundled_dispatch(
    NODES = Set(0, 1, 2, 3, 4),
    WORKERS = Set("w1", "w2"),
    BUNDLE = 2,
    MAX_ATTEMPTS = 2,
    REAP_UNCOMMITTED = true,
    MAX_FAULTS = 2,
    REFUND_BYSTANDERS = true
  ).*
}

module dispatch_mutant_charge_all {
  import bundled_dispatch(
    NODES = Set(0, 1, 2, 3, 4),
    WORKERS = Set("w1", "w2"),
    BUNDLE = 2,
    MAX_ATTEMPTS = 2,
    REAP_UNCOMMITTED = true,
    MAX_FAULTS = 2,
    REFUND_BYSTANDERS = false
  ).*
}
