// -*- mode: Quint -*-
//
// Idempotent ledger writes (D-104, increment 3b): each ticket carries a fencing
// key, unique for ever, and the node keeps the key of its current ticket
// (dispatch_key in spec 02b). A ledger write may commit while its reply is lost
// (the database answers after the client timed out). The dispatcher then knows
// nothing of the outcome and retries the same write, with the same keys, later.
//
// Vocabulary: "count" is the dispatch sense only: an attempt is counted against a
// ticket when a stop counts it (the capital sense is another term). The attributed
// ticket is the one a stop is attributed to; every other held ticket is an
// unattributed ticket, requeued uncounted. attributedStops is a ghost: the counted
// stops per node.
// counts (ledger_fence) is the ledger's record of applied counts per fencing key.
//
// The ledger evaluates each write against the node's key:
//   applied   the write's key is the node's current one: the write takes effect;
//   replayed  the write took effect before (a crash write: the node's key is
//             already the write's next key; a commit: the node is complete with
//             the write's key): nothing changes;
//   stale     any other: nothing changes.
// After every answer the dispatcher follows the ledger: a ticket whose key is
// not the node's is dropped and its worker stopped (a late success is
// discarded); a node still computing gets a queued ticket with its current key
// unless it has one. A crash write (process exit or timeout) carries the
// ticket's key and the next ticket's key, allocated before the write; the key
// allocator is a ledger sequence, kept across a restart.
//
// What is modelled: the four ledger writes of the dispatcher that change a
// node (release of a first dispatch, the crash write of a process exit, the
// crash write of a timeout, the commit of a success), each with three replies
// (answered; committed and the reply lost; not committed and the reply lost),
// the retry of a write whose reply was lost, the drop of a pending timeout write
// by progress (the epoch guard of dispatch_ledger.qnt), and one control-plane
// restart. Bundles hold one ticket; queue capacity, held-back nodes, priorities,
// recomputation, rejections, time and the persisted start are not modelled
// (dispatch_ledger.qnt covers the bundles, capacity and the timers).
//
// Instance `ledger_fence` is the behaviour. `ledger_fence_mutant_no_fence` is a
// negative control, not behaviour: the ledger ignores the keys, so the retry of
// a committed crash write counts an attempt against the node a second time (countedOncePerKey).

module ledger_fence_model {
  import entities.* from "../entities"
  export entities.*

  const MUTANT: str
  pure val NODES: Set[NodeId] = nodesOf(2)
  pure val WORKERS: Set[WorkerId] = workersOf
  pure val MAX_ATTEMPTS = 2          // dispatches a node may take before it fails
  // The ledger compares the write's key with the node's (off in mutant no_fence).
  val FENCE = MUTANT != "no_fence"

  type LedgerSt = | LPending | LComputing | LComplete | LFailed
  type Phase = | NoTicket | Queued | Running
  // Ok: the dispatcher has the answer. LostCommitted: the ledger evaluated the
  // write, the reply was lost. LostUncommitted: the write did not commit.
  type Reply = | Ok | LostCommitted | LostUncommitted
  type Answer = | Applied | Replayed | Stale

  // kind: "release" (first dispatch), "count" (crash write), "commit"
  // (success). next: the key of the requeued ticket (count only, else NO_KEY).
  // Keys are 0-based (D-121); NO_KEY is the named "no key", never 0.
  type Write = { kind: str, node: int, key: int, next: int }
  pure val NOWRITE: Write = { kind: "none", node: -1, key: NO_KEY, next: NO_KEY }

  // Ledger (kept across a restart).
  var status: int -> LedgerSt
  var attempts: int -> int
  var key: int -> int                // dispatch_key of the node, NO_KEY before any
  var nextKey: int                   // the key sequence: never reused
  var counts: int -> int            // ghost: crash counts applied, per ticket key
  var attributedStops: int -> int             // ghost: crash counts applied, per node
  // Dispatcher (lost on a restart).
  var phase: int -> Phase
  var tkey: int -> int               // key of the node's ticket, NO_KEY when none
  var holder: int -> str             // worker running the ticket, "" when none
  var life: str -> Life
  var pend: Set[Write]               // writes whose reply was lost, to retry
  var restarts: int
  // Ghosts for the witnesses.
  var replayed: bool                 // some write answered replayed
  var staleDiscarded: bool           // a late success of a replaced ticket was discarded

  // ------------------------------------------------------------
  // Helpers
  // ------------------------------------------------------------

  pure def bump(m: int -> int, k: int): int -> int =
    m.put(k, (if (m.keys().contains(k)) m.get(k) else 0) + 1)

  def pendingFor(n: int): bool = pend.exists(x => x.node == n)

  // How the ledger answers a write in the current state (D-104).
  // spec: 02b-node-execution#CrashWriteNotCurrent
  def answerOf(wr: Write): Answer = {
    val s = status.get(wr.node)
    val k = key.get(wr.node)
    if (wr.kind == "release")
      if (s == LPending and attempts.get(wr.node) == 0) Applied
      else if (k == wr.key) Replayed else Stale
    else if (wr.kind == "count")
      if (s == LComputing and (k == wr.key or not(FENCE))) Applied
      else if (k == wr.next) Replayed else Stale
    else
      if (s == LComputing and (k == wr.key or not(FENCE))) Applied
      else if (s == LComplete and k == wr.key) Replayed else Stale
  }

  // The node's state after the ledger evaluates the write.
  def stAfter(wr: Write): LedgerSt =
    if (answerOf(wr) != Applied) status.get(wr.node)
    else if (wr.kind == "release") LComputing
    else if (wr.kind == "commit") LComplete
    else if (attempts.get(wr.node) < MAX_ATTEMPTS) LComputing
    else LFailed

  def attAfter(wr: Write): int =
    if (answerOf(wr) != Applied) attempts.get(wr.node)
    else if (wr.kind == "release") 1
    else if (wr.kind == "count" and attempts.get(wr.node) < MAX_ATTEMPTS) attempts.get(wr.node) + 1
    else attempts.get(wr.node)

  // A crash write moves the key to its next key, also when the node fails, so
  // that its retry is recognised as replayed.
  def keyAfter(wr: Write): int =
    if (answerOf(wr) != Applied) key.get(wr.node)
    else if (wr.kind == "release") wr.key
    else if (wr.kind == "count") wr.next
    else key.get(wr.node)

  // ------------------------------------------------------------
  // Actions
  // ------------------------------------------------------------

  action init = all {
    status' = NODES.mapBy(n => LPending),
    attempts' = NODES.mapBy(n => 0),
    key' = NODES.mapBy(n => NO_KEY),
    nextKey' = firstId,
    counts' = Map(),
    attributedStops' = NODES.mapBy(n => 0),
    phase' = NODES.mapBy(n => NoTicket),
    tkey' = NODES.mapBy(n => NO_KEY),
    holder' = NODES.mapBy(n => ""),
    life' = WORKERS.mapBy(w => Idle),
    pend' = Set(),
    restarts' = 0,
    replayed' = false,
    staleDiscarded' = false,
  }

  // One ledger write and, when the reply arrives (Ok), the dispatcher following
  // the ledger. With a lost reply the dispatcher keeps its state (D-095) and the
  // write waits in pend for its retry. lifeBase and pendBase are the
  // dispatcher's worker states and pending writes before the answer.
  action evaluate(wr: Write, r: Reply, lifeBase: str -> Life, pendBase: Set[Write]): bool = {
    val n = wr.node
    val evald = r != LostUncommitted
    val ans = answerOf(wr)
    val st2 = if (evald) stAfter(wr) else status.get(n)
    val k2 = if (evald) keyAfter(wr) else key.get(n)
    val counted = evald and ans == Applied and wr.kind == "count"
    val keep = st2 == LComputing and phase.get(n) != NoTicket and tkey.get(n) == k2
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
        phase' = phase.set(n, if (keep) phase.get(n) else if (st2 == LComputing) Queued else NoTicket),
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

  // A first dispatch (or the release of a held-back node): the key is allocated
  // before the write, which turns the node computing with that key.
  // spec: 02b-node-execution#DispatchNode, 02b-node-execution#HeldBackNodeDispatched
  action release(n: int, r: Reply): bool = all {
    status.get(n) == LPending,
    attempts.get(n) == 0,
    phase.get(n) == NoTicket,
    not(pendingFor(n)),
    nextKey' = nextKey + 1,
    evaluate({ kind: "release", node: n, key: nextKey, next: NO_KEY }, r, life, pend),
    restarts' = restarts,
  }

  // An idle worker takes a queued ticket (a bundle of one). No ledger write.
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

  // The worker process exits while it runs the ticket: the crash write counts
  // the ticket and carries the next ticket's key. The process is gone whatever
  // the reply.
  // spec: 07d-job-dispatch#WorkerDies, 02b-node-execution#ComputationCrashes
  // A pending count of the same ticket (a timeout's write whose reply was lost)
  // is reused, with its keys; a ticket whose commit waits is a reported one, see
  // reportedWorkerExits.
  action workerExits(w: str, n: int, r: Reply): bool = {
    val p = pend.filter(x => x.kind == "count" and x.node == n and x.key == tkey.get(n))
    val fresh: Write = { kind: "count", node: n, key: tkey.get(n), next: nextKey }
    val wr = if (p.size() == 0) fresh else p.getOnlyElement()
    all {
      life.get(w) != Stopped,
      phase.get(n) == Running,
      holder.get(n) == w,
      not(pend.exists(x => x.kind == "commit" and x.node == n and x.key == tkey.get(n))),
      nextKey' = if (p.size() == 0) nextKey + 1 else nextKey,
      evaluate(wr, r, life.set(w, Stopped), pend.exclude(p)),
      restarts' = restarts,
    }
  }

  // A worker exits after it reported its ticket: the commit is still pending.
  // The exit writes nothing: the pending commit is dropped, the ticket of a
  // computing node is queued again with its current key, and the worker is gone.
  // spec: 07d-job-dispatch#WorkerDies
  action reportedWorkerExits(w: str, n: int): bool = {
    val pc = pend.filter(x => x.kind == "commit" and x.node == n and x.key == tkey.get(n))
    all {
      life.get(w) != Stopped,
      phase.get(n) == Running,
      holder.get(n) == w,
      pend.exists(x => x.kind == "commit" and x.node == n and x.key == tkey.get(n)),
      life' = life.set(w, Stopped),
      status' = status, attempts' = attempts, key' = key, nextKey' = nextKey,
      counts' = counts, attributedStops' = attributedStops,
      phase' = phase.set(n, if (status.get(n) == LComputing) Queued else NoTicket),
      tkey' = tkey.set(n, if (status.get(n) == LComputing) key.get(n) else NO_KEY),
      holder' = holder.set(n, ""),
      pend' = pend.exclude(pc),
      restarts' = restarts,
      replayed' = replayed,
      staleDiscarded' = staleDiscarded,
    }
  }

  // The running ticket times out: the same crash write. The worker is stopped
  // only once the reply arrives; with the reply lost it goes on running, and its
  // timer is disarmed while the write waits.
  // spec: 07d-job-dispatch#WorkerStoppedForTimeout, 02b-node-execution#ComputationCrashes
  action timeout(w: str, n: int, r: Reply): bool = all {
    life.get(w) == Busy,
    phase.get(n) == Running,
    holder.get(n) == w,
    not(pend.exists(x => x.node == n and x.key == tkey.get(n))),
    not(pend.exists(x => x.kind == "commit" and x.node == n and x.key == tkey.get(n))),
    nextKey' = nextKey + 1,
    evaluate({ kind: "count", node: n, key: tkey.get(n), next: nextKey }, r, life, pend),
    restarts' = restarts,
  }

  // The worker reports success: the commit carries the ticket's key. Progress
  // drops a pending timeout write of the same ticket (the epoch guard): if that
  // write had committed, the commit is stale and the dispatcher follows the
  // ledger (the success is discarded, the worker stopped, the requeued ticket
  // queued).
  // spec: 07d-job-dispatch#BundleCommitted, 02b-node-execution#ComputationSucceeds
  action report(w: str, n: int, r: Reply): bool = {
    val k = tkey.get(n)
    all {
      life.get(w) == Busy,
      phase.get(n) == Running,
      holder.get(n) == w,
      not(pend.exists(x => x.kind == "commit" and x.node == n and x.key == k)),
      nextKey' = nextKey,
      evaluate({ kind: "commit", node: n, key: k, next: 0 }, r, life,
               pend.filter(x => not(x.kind == "count" and x.node == n and x.key == k))),
      restarts' = restarts,
    }
  }

  // The retry of a write whose reply was lost: the same write, the same keys.
  // spec: 02b-node-execution#CrashWriteNotCurrent, 07d-job-dispatch#WorkerStoppedForTimeout
  action retry(wr: Write, r: Reply): bool = all {
    pend.contains(wr),
    nextKey' = nextKey,
    evaluate(wr, r, life, pend),
    restarts' = restarts,
  }

  // A stopped worker that holds no ticket is replaced by a new process.
  action respawn(w: str): bool = all {
    life.get(w) == Stopped,
    NODES.forall(n => not(phase.get(n) == Running and holder.get(n) == w)),
    life' = life.set(w, Idle),
    status' = status, attempts' = attempts, key' = key, nextKey' = nextKey,
    counts' = counts, attributedStops' = attributedStops, phase' = phase, tkey' = tkey,
    holder' = holder, pend' = pend, restarts' = restarts, replayed' = replayed,
    staleDiscarded' = staleDiscarded,
  }

  // The control plane restarts: the dispatcher's memory (tickets, pending
  // writes, workers) is gone; the ledger, its keys and the key sequence are kept.
  // Every computing node is queued again, uncounted, with its current key; a
  // committed write whose reply was lost is found in the ledger.
  // spec: 07d-job-dispatch#ControlPlaneRecovered
  action cpRestart = all {
    restarts < 1,
    phase' = NODES.mapBy(n => if (status.get(n) == LComputing) Queued else NoTicket),
    tkey' = NODES.mapBy(n => if (status.get(n) == LComputing) key.get(n) else NO_KEY),
    holder' = NODES.mapBy(n => ""),
    life' = WORKERS.mapBy(w => Idle),
    pend' = Set(),
    restarts' = restarts + 1,
    status' = status, attempts' = attempts, key' = key, nextKey' = nextKey,
    counts' = counts, attributedStops' = attributedStops, replayed' = replayed,
    staleDiscarded' = staleDiscarded,
  }

  action step = {
    nondet w = WORKERS.oneOf()
    nondet n = NODES.oneOf()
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

  // A ticket is counted at most once, however often its crash write is retried.
  // spec: 02b-node-execution#ComputationCrashes, 02b-node-execution#CrashWriteNotCurrent
  val countedOncePerKey = counts.keys().forall(k => counts.get(k) <= 1)

  // Attempts move only with a dispatch and a count.
  val attemptsMatchCounts = NODES.forall(n =>
    attempts.get(n) == attributedStops.get(n) +
      (if (status.get(n) == LComputing or status.get(n) == LComplete) 1 else 0))

  // No node is left computing without a ticket: the dispatcher holds one, or a
  // write of the node waits for its retry and will follow the ledger.
  // spec: 07d-job-dispatch#TicketFollowsLedger
  val computingHasTicket = NODES.forall(n =>
    status.get(n) == LComputing implies (phase.get(n) != NoTicket or pendingFor(n)))

  // A worker runs a replaced ticket only while a write of its node waits for a
  // retry: the dispatcher does not know yet, and the next answer stops it.
  // spec: 07d-job-dispatch#TicketFollowsLedger, 07d-job-dispatch#BundleCommitted
  val staleTicketResolving = NODES.forall(n =>
    (phase.get(n) == Running and tkey.get(n) != key.get(n)) implies pendingFor(n))

  // Keys are never reused: every key in use is below the sequence.
  val keysFromSequence = NODES.forall(n => key.get(n) < nextKey and tkey.get(n) < nextKey)

  val safety = and {
    countedOncePerKey, attemptsMatchCounts, computingHasTicket,
    staleTicketResolving, keysFromSequence,
  }

  // Witnesses, meant to be violated: every node settles; a retry is answered
  // replayed; a late success of a replaced ticket is discarded.
  val notAllSettled = not(NODES.forall(n =>
    status.get(n) == LComplete or status.get(n) == LFailed))
  val notReplayed = not(replayed)
  val notStaleDiscarded = not(staleDiscarded)

  // Scenario: a crash write commits and its reply is lost; the retry answers
  // replayed and counts no attempt. Node 0 has one attempt left: a second count
  // (mutant no_fence) fails it.
  run lostCrashReplyTest =
    init
      .then(release(0, Ok))
      .then(take("w1", 0))
      .then(workerExits("w1", 0, LostCommitted))
      .expect(attempts.get(firstId) == 2 and key.get(firstId) == 1 and phase.get(firstId) == Running
              and pend.size() == 1)
      .then(retry({ kind: "count", node: firstId, key: firstId, next: 1 }, Ok))
      .expect(status.get(firstId) == LComputing and attempts.get(firstId) == 2 and replayed
              and phase.get(firstId) == Queued and tkey.get(firstId) == 1 and pend == Set()
              and safety)

  // Scenario: a timeout's crash write commits, the reply is lost, and the old
  // worker reports success before the retry fires. The commit is stale: the
  // success is discarded, the worker stopped, the requeued ticket queued; it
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
  // before the retry: recovery finds the requeue in the ledger (bug g).
  run lostReplyRestartTest =
    init
      .then(release(0, Ok))
      .then(take("w1", 0))
      .then(workerExits("w1", 0, LostCommitted))
      .then(cpRestart)
      .expect(phase.get(firstId) == Queued and tkey.get(firstId) == 1 and attempts.get(firstId) == 2
              and pend == Set() and safety)
}

// The behaviour: the ledger fences every write by its key.
module ledger_fence {
  import ledger_fence_model(MUTANT = "none").*
}

// Negative control: the ledger ignores the keys.
module ledger_fence_mutant_no_fence {
  import ledger_fence_model(MUTANT = "no_fence").*
}
