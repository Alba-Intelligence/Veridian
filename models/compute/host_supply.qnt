// -*- mode: Quint -*-
// Compute hosts and their allocations (increment 6, WP3; specs 07b, 07c, 07d;
// D-102, D-103, D-111 (4), D-112, D-113). A host is a BEAM node on a grid
// allocation; it serves work items while the control plane (CP) keeps it alive.
// Modelled: host lifecycle, heartbeats and replies, self-fence (the host's own
// view), fence orders, loss, rejoin under a new id, allocation capacity and
// release, and one CP restart after which a host of the previous run is declared
// gone only when it is first heard from (D-115: lazy, no list of earlier ids).
// Simplifications (models/README.md): one worker per host; the CP's work item key
// is the calculation store key (lost replies are in calc_store_fence); no counts or attempts;
// in-flight messages have no delay bound; a frozen host fences only when it resumes
// (thaw, D-114); a fence order and a connection loss are obeyed by a running
// host only. Work items are a set of {t, h, k}: h = NO_HOST while queued.
// Instance `host_supply` is the behaviour. Each `host_supply_mutant_*` is a
// negative control that weakens one rule and must violate its gate property.
//
// Vocabulary: "count" is the dispatch sense only: an attempt is counted against a
// work item when a stop counts it (the capital sense is another term). The attributed
// work item is the one a stop is attributed to; every other held work item is an
// unattributed work item, requeued uncounted. attributedStops is a ghost: the counted
// stops per calculation node.

module host_supply_model {
  import entities.* from "../entities"
  export entities.*

const MUTANT: str

pure val HOSTS: Set[HostId] = hostsOf(5)
pure val ALLOCS: Set[AllocId] = allocsOf(2)
pure val WORK_ITEMS: Set[WorkItemId] = workItemsOf(2)
// Allocation 0: one host. Allocation 1: an end-of-day array of two hosts.
pure val ARRAY = Map(0 -> 1, 1 -> 2)  // ordinal-ok: literal allocation ids (0-based), keyed to their place counts
pure val CP_TIMEOUT = 5
pure val MAX_TIME = 12
pure val MAX_RESTARTS = 1
// D-116: the grace period after the restart, in ticks (config previous_run_grace).
pure val PREV_GRACE = 3
// D-112 (1): the self-fence (3 ticks) comes before the CP's silence (5 ticks).
val SELF_TIMEOUT = if (MUTANT == "timeout_equal_cp") 5 else 3
pure val LIVE = Set(PJoining, PServing, PRetiring)

type AState = | ANone | ASubmitted | AGranted | ARefused | AReleased
type Pres = | PNone | PJoining | PServing | PRetiring | PGone
type LSt = | LComputing | LComplete
type HProc = | HOff | HRunning | HFenced | HFrozen
type Exec = { t: int, k: int, h: int }
type Msg = { h: int, sent: int }
// A work item of a computing calculation node: h is its host, or NO_HOST while it is queued.
type WorkItem = { t: int, h: int, k: int }
// resumedLost: hosts that were lost and then resumed from a pause (D-114).
type Ghost = { accFromDead: bool, decl: bool, fenced: bool, resumedLost: Set[int] }
// D-116: the grace timer after the restart. released: the hosts it declared gone.
type Grace = { armed: bool, ended: bool, until: int, released: Set[int] }

var aState: int -> AState
var jobRunning: int -> bool
var hAlloc: int -> int
var cpPres: int -> Pres
var leftBecause: int -> str
var lastHb: int -> int
var joinRun: int -> int
var proc: int -> HProc
var lastReply: int -> int
var link: int -> bool
var execs: Set[Exec]
var hbInFlight: Set[Msg]
var ackInFlight: Set[Msg]
var workItems: Set[WorkItem]
var status: int -> LSt
var key: int -> int
var nextKey: int
// accepts: results accepted per calculation node. endedByGrid: allocations the grid ended.
var accepts: int -> int
var endedByGrid: Set[int]
var now: int
var restarts: int
var ghost: Ghost
var grace: Grace

// Helpers: defs read the pre-state; an action uses them for all its updates.
// D-115: a host is known to this run once it has joined in it (joinRun = restarts).
// The control plane keeps no list of earlier ids, so a host of an earlier run is
// recognised only when it is first heard from. Live: known and present.
def known(h: int): bool = joinRun.get(h) == restarts
def isLive(h: int): bool = known(h) and LIVE.contains(cpPres.get(h))
// An earlier host nobody has declared: its place may still be in use.
def unheard(h: int): bool = not(known(h)) and LIVE.contains(cpPres.get(h))
// Gone in the CP's view: declared (leftBecause set) or not known to this run.
def left(h: int): bool = leftBecause.get(h) != "" or not(known(h))
def liveCount(a: int): int = HOSTS.filter(h => hAlloc.get(h) == a and isLive(h)).size()
def retiredCount(a: int): int = HOSTS.filter(h => hAlloc.get(h) == a and leftBecause.get(h) == "retired").size()
// D-119 (07c ReleaseRetiredAllocation): every place is held by a gone host (retired,
// lost, or of an earlier run), and no host of the allocation is live or undeclared.
def allGone(a: int): bool =
  liveCount(a) == 0 and not(HOSTS.exists(h => hAlloc.get(h) == a and unheard(h)))
  and HOSTS.filter(h => hAlloc.get(h) == a and leftBecause.get(h) != "").size() >= ARRAY.get(a)
// Places held: live, unheard, or retired (D-112 (2)).
def placesHeld(a: int): int = HOSTS.filter(h => hAlloc.get(h) == a and (isLive(h) or unheard(h) or leftBecause.get(h) == "retired")).size()
// D-111, D-112 (2). Mutants: count_gone_in_array counts every id ever placed (a
// lost host keeps its place); room_ignores_retired forgets the retired places.
def roomFor(a: int): bool =
  if (MUTANT == "count_gone_in_array") HOSTS.filter(h => hAlloc.get(h) == a).size() < ARRAY.get(a)
  else if (MUTANT == "room_ignores_retired") HOSTS.filter(h => hAlloc.get(h) == a and (isLive(h) or unheard(h))).size() < ARRAY.get(a)
  else placesHeld(a) < ARRAY.get(a)
def thawAllowed(h: int): bool = proc.get(h) == HFrozen and now - lastReply.get(h) < SELF_TIMEOUT
// A running host whose self-fence is due stops itself before any other step (D-114,
// 07b HostFencesWithoutReply): it sends no beat, takes no reply, and does not ready.
def fenceDue(h: int): bool = proc.get(h) == HRunning and now - lastReply.get(h) >= SELF_TIMEOUT
// The guards of selfFence (the mutants that remove a control are switched off here).
def selfFenceAllowed(h: int): bool =
  MUTANT != "no_self_fence" and (MUTANT != "presence_gated_fence" or isLive(h))
  and (MUTANT != "retired_guard" or not(cpPres.get(h) == PGone and leftBecause.get(h) == "retired"))
def started(t: int, h: int): bool = execs.exists(e => e.t == t and e.h == h)
def queuedOf(t: int): Set[WorkItem] = workItems.filter(x => x.t == t and x.h == NO_HOST)
def workItemCount(t: int): int = workItems.filter(x => x.t == t).size()
def cpPresAfter(hs: Set[int]): int -> Pres = HOSTS.mapBy(h => if (hs.contains(h)) PGone else cpPres.get(h))
// D-112 (2): a retiring host that is lost leaves as retired (the mutant: lost).
def leftAfter(hs: Set[int]): int -> str = HOSTS.mapBy(h => if (hs.contains(h))
  (if (cpPres.get(h) == PRetiring and MUTANT != "lost_frees_retiring") "retired" else "lost")
  else leftBecause.get(h))
// A lost host's work items are queued again. A started one gets a fresh key (the
// count is in the spec); otherwise the key stays.
def heldBy(hs: Set[int]): Set[WorkItem] = workItems.filter(x => hs.contains(x.h))
def workItemsAfter(hs: Set[int]): Set[WorkItem] = workItems.filter(x => not(hs.contains(x.h))).union(
  heldBy(hs).map(x => { t: x.t, h: NO_HOST, k: if (started(x.t, x.h)) nextKey + x.t else x.k }))
def keyAfter(hs: Set[int]): int -> int = WORK_ITEMS.mapBy(t =>
  if (heldBy(hs).exists(x => x.t == t and started(t, x.h))) nextKey + t else key.get(t))
def nextKeyAfter(hs: Set[int]): int =
  if (heldBy(hs).exists(x => started(x.t, x.h))) nextKey + WORK_ITEMS.size() else nextKey
def procAfter(offs: Set[int]): int -> HProc = HOSTS.mapBy(h => if (offs.contains(h)) HOff else proc.get(h))
def execsAfter(offs: Set[int]): Set[Exec] = execs.filter(e => not(offs.contains(e.h)))
// D-112 (3), 07b HostSelfFenceOrdersRejoin: a self-fenced host that is still present
// (joining or serving) starts a new incarnation at once, under the lowest unused id,
// in its allocation, when the array has room (the join rule). Otherwise it stays
// fenced; join places a new host later (a refused rejoin is retried). NO_HOST: none.
// D-119: a fenced host that is present, or gone by loss or from an earlier run, rejoins
// the same way, under the lowest unused id in its allocation, when the array has room.
// ownPlace: the host's own place counts (a self-fence keeps it until declared); a host
// declared gone in the same step (a previous-run host, a fence order) frees it first.
// A refused rejoin leaves the host fenced; join places a new host later. NO_HOST: none.
def roomForOther(a: int, h: int): bool =
  val others = HOSTS.filter(x => x != h and hAlloc.get(x) == a)
  if (MUTANT == "count_gone_in_array") others.size() < ARRAY.get(a)
  else if (MUTANT == "room_ignores_retired") others.filter(x => isLive(x) or unheard(x)).size() < ARRAY.get(a)
  else others.filter(x => isLive(x) or unheard(x) or leftBecause.get(x) == "retired").size() < ARRAY.get(a)
def rejoinIdOf(h: int, ownPlace: bool): int =
  if (hAlloc.get(h) == NO_ALLOC) NO_HOST
  else if ((cpPres.get(h) == PJoining or cpPres.get(h) == PServing
            or (cpPres.get(h) == PGone and (leftBecause.get(h) == "lost" or leftBecause.get(h) == "previous_run")))
      and aState.get(hAlloc.get(h)) == AGranted and jobRunning.get(hAlloc.get(h))
      and (if (ownPlace) roomFor(hAlloc.get(h)) else roomForOther(hAlloc.get(h), h)))
    HOSTS.filter(x => hAlloc.get(x) == NO_ALLOC).fold(NO_HOST, (acc, x) => if (acc == NO_HOST or x < acc) x else acc)
  else NO_HOST
def rejoinId(h: int): int = rejoinIdOf(h, true)

// Frames: the variables an action leaves unchanged, by group.
action keepFA = all { aState' = aState, jobRunning' = jobRunning, hAlloc' = hAlloc }
action keepFP = all { cpPres' = cpPres, leftBecause' = leftBecause }
action keepFL = all { lastHb' = lastHb, joinRun' = joinRun, lastReply' = lastReply, link' = link }
action keepFX = all { proc' = proc, execs' = execs }
action keepFT = all { workItems' = workItems, status' = status, key' = key, nextKey' = nextKey, accepts' = accepts }
action keepFM = all { hbInFlight' = hbInFlight, ackInFlight' = ackInFlight }
action keepFK = all { now' = now, restarts' = restarts, ghost' = ghost, endedByGrid' = endedByGrid, grace' = grace }

action init = all {
  aState' = ALLOCS.mapBy(a => ANone), jobRunning' = ALLOCS.mapBy(a => false),
  hAlloc' = HOSTS.mapBy(h => NO_ALLOC), cpPres' = HOSTS.mapBy(h => PNone),
  leftBecause' = HOSTS.mapBy(h => ""), lastHb' = HOSTS.mapBy(h => 0),
  joinRun' = HOSTS.mapBy(h => 0), proc' = HOSTS.mapBy(h => HOff),
  lastReply' = HOSTS.mapBy(h => 0), link' = HOSTS.mapBy(h => false),
  execs' = Set(), hbInFlight' = Set(), ackInFlight' = Set(),
  workItems' = WORK_ITEMS.map(t => { t: t, h: NO_HOST, k: t }),
  status' = WORK_ITEMS.mapBy(t => LComputing), key' = WORK_ITEMS.mapBy(t => t),
  nextKey' = WORK_ITEMS.size(), accepts' = WORK_ITEMS.mapBy(t => 0), endedByGrid' = Set(),
  now' = 0, restarts' = 0, ghost' = { accFromDead: false, decl: false, fenced: false, resumedLost: Set() },
  grace' = { armed: false, ended: false, until: 0, released: Set() },
}

// One allocation step: the grid's state moves from fromS to toS.
action allocMove(a: int, fromS: AState, toS: AState, job: bool): bool = all {
  aState.get(a) == fromS,
  aState' = aState.set(a, toS), jobRunning' = jobRunning.set(a, job), hAlloc' = hAlloc,
  keepFP, keepFL, keepFX, keepFT, keepFM, keepFK,
}

// spec: 07c-host-allocation#SubmitAllocation, 07c-host-allocation#SubmitEodArray
action submit(a: int): bool = allocMove(a, ANone, ASubmitted, false)

// spec: 07c-host-allocation#AllocationGranted
action grant(a: int): bool = allocMove(a, ASubmitted, AGranted, true)

// spec: 07c-host-allocation#AllocationRefused
action refuse(a: int): bool = allocMove(a, ASubmitted, ARefused, false)

// spec: 07b-compute-hosts#AllocatedHostJoins
action join(h: int, a: int): bool = all {
  hAlloc.get(h) == NO_ALLOC, aState.get(a) == AGranted, jobRunning.get(a), roomFor(a),
  hAlloc' = hAlloc.set(h, a), aState' = aState, jobRunning' = jobRunning,
  cpPres' = cpPres.set(h, PJoining), leftBecause' = leftBecause,
  lastHb' = lastHb.set(h, now), joinRun' = joinRun.set(h, restarts),
  lastReply' = lastReply.set(h, now), link' = link.set(h, true),
  proc' = proc.set(h, HRunning), execs' = execs,
  keepFM, keepFT, keepFK,
}

// A presence step of a host in the CP's view (ready: joining to serving).
action presMove(h: int, fromP: Pres, toP: Pres): bool = all {
  known(h), cpPres.get(h) == fromP,
  cpPres' = cpPres.set(h, toP), leftBecause' = leftBecause,
  keepFA, keepFL, keepFX, keepFT, keepFM, keepFK,
}

// spec: 07b-compute-hosts#HostStartsServing
action ready(h: int): bool = all { proc.get(h) == HRunning, not(fenceDue(h)), presMove(h, PJoining, PServing) }

// The CP does not know whether the host has fenced: it assigns anyway. One
// worker per host: a host holds one work item at a time.
action assignWorkItem(t: int, h: int): bool = all {
  status.get(t) == LComputing, isLive(h), cpPres.get(h) == PServing,
  workItems.forall(x => x.h != h), queuedOf(t).size() == 1,
  workItems' = workItems.exclude(queuedOf(t)).union(queuedOf(t).map(x => { t: t, h: h, k: x.k })),
  status' = status, key' = key, nextKey' = nextKey, accepts' = accepts,
  execs' = if (proc.get(h) == HRunning) execs.union(Set({ t: t, k: key.get(t), h: h })) else execs,
  proc' = proc, keepFA, keepFP, keepFL, keepFM, keepFK,
}

// The host reports a result; the CP accepts only from a live, connected host
// that holds the work item with the same key (07d owns the commit).
action report(h: int, t: int, k: int): bool = {
  val acc = isLive(h) and link.get(h) and workItems.exists(x => x.t == t and x.h == h and x.k == k)
  all {
    execs.contains({ t: t, k: k, h: h }), proc.get(h) == HRunning,
    now - lastReply.get(h) < SELF_TIMEOUT,
    execs' = execs.exclude(Set({ t: t, k: k, h: h })), proc' = proc,
    status' = status.set(t, if (acc) LComplete else status.get(t)),
    workItems' = if (acc) workItems.exclude(Set({ t: t, h: h, k: k })) else workItems,
    key' = key, nextKey' = nextKey,
    accepts' = accepts.set(t, accepts.get(t) + (if (acc) 1 else 0)),
    ghost' = { accFromDead: ghost.accFromDead or (acc and leftBecause.get(h) != ""),
               decl: ghost.decl, fenced: ghost.fenced, resumedLost: ghost.resumedLost },
    now' = now, restarts' = restarts, endedByGrid' = endedByGrid, grace' = grace,
    keepFA, keepFP, keepFL, keepFM,
  }
}

action heartbeat(h: int): bool = all {
  proc.get(h) == HRunning, not(fenceDue(h)), link.get(h),
  hbInFlight' = hbInFlight.union(Set({ h: h, sent: now })), ackInFlight' = ackInFlight,
  keepFA, keepFP, keepFL, keepFX, keepFT, keepFK,
}

// A heartbeat from a live host is answered. From a host gone in the CP's view it
// earns a fence order (a self-fence the host has not taken yet). A host of an
// earlier run is declared gone here, at first contact, reason previous_run, counting
// nothing (D-115); a host already gone keeps its reason. The mutant registers a gone
// host again (as live, of this run).
// spec: 07b-compute-hosts#HostHeartbeatReceived, 07b-compute-hosts#LostHostFenced, 07b-compute-hosts#HostObeysFence, 07d-job-dispatch#PreviousRunHostsGone, 07b-compute-hosts#HostSelfFenceOrdersRejoin
action receiveHb(m: Msg): bool = {
  val h = m.h
  val decl = not(known(h))
  val revive = MUTANT == "accept_gone_heartbeat" and cpPres.get(h) == PGone
  val reg = isLive(h) or revive
  val fence = (cpPres.get(h) == PGone or decl) and proc.get(h) == HRunning
    and MUTANT != "presence_gated_fence" and MUTANT != "accept_gone_heartbeat"
  // D-119: a fence order rejoins with a fresh id, as a self-fence does (the host is
  // declared gone in this step, so its own place is freed first).
  val r = if (fence) rejoinIdOf(h, false) else NO_HOST
  all {
    hbInFlight.contains(m), hbInFlight' = hbInFlight.exclude(Set(m)),
    ackInFlight' = if (reg) ackInFlight.union(Set({ h: h, sent: m.sent })) else ackInFlight,
    cpPres' = HOSTS.mapBy(x => if (x == h and revive) PServing else if (x == h and decl) PGone
                               else if (x == r) PJoining else cpPres.get(x)),
    leftBecause' = HOSTS.mapBy(x => if (x == h and decl and not(revive) and leftBecause.get(x) == "") "previous_run" else leftBecause.get(x)),
    joinRun' = HOSTS.mapBy(x => if (x == h and revive) restarts else if (x == r) restarts else joinRun.get(x)),
    lastHb' = HOSTS.mapBy(x => if (x == h and reg) now else if (x == r) now else lastHb.get(x)),
    proc' = HOSTS.mapBy(x => if (x == h and fence) HFenced else if (x == r) HRunning else proc.get(x)),
    execs' = if (fence) execs.filter(e => e.h != h) else execs,
    ghost' = { accFromDead: ghost.accFromDead, decl: ghost.decl, fenced: ghost.fenced or fence,
               resumedLost: ghost.resumedLost },
    aState' = aState, jobRunning' = jobRunning,
    hAlloc' = HOSTS.mapBy(x => if (x == r) hAlloc.get(h) else hAlloc.get(x)),
    lastReply' = HOSTS.mapBy(x => if (x == r) now else lastReply.get(x)),
    link' = HOSTS.mapBy(x => if (x == r) true else link.get(x)),
    keepFT, endedByGrid' = endedByGrid, now' = now, restarts' = restarts, grace' = grace,
  }
}

// D-115: a ready from a host of an earlier run is declared gone at once, as a
// heartbeat is (reason previous_run, with no attempt counted), and fenced.
// spec: 07d-job-dispatch#PreviousRunHostReady, 07b-compute-hosts#HostSelfFenceOrdersRejoin
action readyStale(h: int): bool = {
  // D-119: the fenced previous-run host rejoins with a fresh id, as a self-fence does.
  val r = rejoinIdOf(h, false)
  all {
    not(known(h)), proc.get(h) == HRunning, cpPres.get(h) == PJoining,
    cpPres' = HOSTS.mapBy(x => if (x == h) PGone else if (x == r) PJoining else cpPres.get(x)),
    leftBecause' = leftBecause.set(h, if (leftBecause.get(h) == "") "previous_run" else leftBecause.get(h)),
    proc' = HOSTS.mapBy(x => if (x == h) HFenced else if (x == r) HRunning else proc.get(x)),
    execs' = execs.filter(e => e.h != h),
    ghost' = { accFromDead: ghost.accFromDead, decl: ghost.decl, fenced: true, resumedLost: ghost.resumedLost },
    aState' = aState, jobRunning' = jobRunning,
    hAlloc' = HOSTS.mapBy(x => if (x == r) hAlloc.get(h) else hAlloc.get(x)),
    lastHb' = HOSTS.mapBy(x => if (x == r) now else lastHb.get(x)),
    joinRun' = HOSTS.mapBy(x => if (x == r) restarts else joinRun.get(x)),
    lastReply' = HOSTS.mapBy(x => if (x == r) now else lastReply.get(x)),
    link' = HOSTS.mapBy(x => if (x == r) true else link.get(x)),
    hbInFlight' = hbInFlight, ackInFlight' = ackInFlight,
    workItems' = workItems, status' = status, key' = key, nextKey' = nextKey, accepts' = accepts,
    now' = now, restarts' = restarts, endedByGrid' = endedByGrid, grace' = grace,
  }
}

// The reply counts from the send time of the heartbeat it answers; an older
// reply never moves the clock back (D-112 (1)). The mutant uses arrival time.
// A reply that reaches a running host whose fence is due makes it stop at that
// moment, before the reply is handled: the same self-fence as selfFence (no reply),
// with its atomic rejoin, and the reply has no effect (D-114). The arrival-time
// control keeps its revive instead.
// spec: 07b-compute-hosts#HostReplyReceived, 07b-compute-hosts#HostFencesWithoutReply, 07b-compute-hosts#HostSelfFenceOrdersRejoin
action receiveAck(m: Msg): bool = {
  val fenceAt = fenceDue(m.h) and selfFenceAllowed(m.h) and MUTANT != "reply_at_arrival"
  val r = if (fenceAt) rejoinId(m.h) else NO_HOST
  all {
    ackInFlight.contains(m), ackInFlight' = ackInFlight.exclude(Set(m)), hbInFlight' = hbInFlight,
    lastReply' = HOSTS.mapBy(x => if (fenceAt and x == r) now
      else if (x == m.h and proc.get(x) == HRunning and (MUTANT == "reply_at_arrival" or not(fenceDue(x))))
        (if (MUTANT == "reply_at_arrival") now else if (m.sent > lastReply.get(x)) m.sent else lastReply.get(x))
      else lastReply.get(x)),
    proc' = HOSTS.mapBy(x => if (fenceAt and x == m.h) HFenced else if (fenceAt and x == r) HRunning else proc.get(x)),
    execs' = if (fenceAt) execs.filter(e => e.h != m.h) else execs,
    hAlloc' = HOSTS.mapBy(x => if (fenceAt and x == r) hAlloc.get(m.h) else hAlloc.get(x)),
    cpPres' = HOSTS.mapBy(x => if (fenceAt and x == r) PJoining else cpPres.get(x)),
    leftBecause' = leftBecause,
    joinRun' = HOSTS.mapBy(x => if (fenceAt and x == r) restarts else joinRun.get(x)),
    lastHb' = HOSTS.mapBy(x => if (fenceAt and x == r) now else lastHb.get(x)),
    link' = HOSTS.mapBy(x => if (fenceAt and x == r) true else link.get(x)),
    aState' = aState, jobRunning' = jobRunning,
    keepFT, keepFK,
  }
}

// The host's own no-reply timer, or the loss of its connection, for a running host.
// A frozen host (its BEAM node is paused) observes neither until it resumes: thaw
// fences it then (D-114 (1)). Not gated on the CP's view.
// The retired_guard mutant re-adds the guard that the spec no longer has.
action selfFence(h: int, loss: bool): bool = {
  val r = rejoinId(h)
  all {
    MUTANT != "no_self_fence",
    MUTANT != "presence_gated_fence" or isLive(h),
    MUTANT != "retired_guard" or not(cpPres.get(h) == PGone and leftBecause.get(h) == "retired"),
    proc.get(h) == HRunning,
    if (loss) not(link.get(h))
    else now - lastReply.get(h) >= SELF_TIMEOUT,
    proc' = HOSTS.mapBy(x => if (x == h) HFenced else if (x == r) HRunning else proc.get(x)),
    execs' = execs.filter(e => e.h != h),
    hAlloc' = HOSTS.mapBy(x => if (x == r) hAlloc.get(h) else hAlloc.get(x)),
    cpPres' = HOSTS.mapBy(x => if (x == r) PJoining else cpPres.get(x)),
    leftBecause' = leftBecause,
    joinRun' = HOSTS.mapBy(x => if (x == r) restarts else joinRun.get(x)),
    lastHb' = HOSTS.mapBy(x => if (x == r) now else lastHb.get(x)),
    lastReply' = HOSTS.mapBy(x => if (x == r) now else lastReply.get(x)),
    link' = HOSTS.mapBy(x => if (x == r) true else link.get(x)),
    aState' = aState, jobRunning' = jobRunning,
    keepFT, keepFM, keepFK,
  }
}

// spec: 07b-compute-hosts#HostFencesWithoutReply, 07b-compute-hosts#HostSelfFenceOrdersRejoin
action selfFenceNoReply(h: int): bool = selfFence(h, false)

// spec: 07b-compute-hosts#HostFencesOnControlPlaneLoss, 07b-compute-hosts#HostSelfFenceOrdersRejoin
action selfFenceOnLoss(h: int): bool = selfFence(h, true)

// A partition drops the messages in flight to and from the host.
action setLink(h: int, up: bool): bool = all {
  link.get(h) != up,
  link' = link.set(h, up),
  hbInFlight' = if (up) hbInFlight else hbInFlight.filter(m => m.h != h),
  ackInFlight' = if (up) ackInFlight else ackInFlight.filter(m => m.h != h),
  lastHb' = lastHb, joinRun' = joinRun, lastReply' = lastReply,
  keepFA, keepFP, keepFX, keepFT, keepFK,
}

action partition(h: int): bool = setLink(h, false)

action heal(h: int): bool = setLink(h, true)

// A host is lost: the CP declares it gone and requeues its work items. why is "disc"
// (connection lost) or "down" (grid, which also stops the process). A silent loss
// is declared by tick.
action lose(h: int, why: str): bool = all {
  isLive(h),
  if (why == "disc") not(link.get(h)) else proc.get(h) != HOff,
  cpPres' = cpPresAfter(Set(h)), leftBecause' = leftAfter(Set(h)),
  workItems' = workItemsAfter(Set(h)), key' = keyAfter(Set(h)), nextKey' = nextKeyAfter(Set(h)),
  proc' = if (why == "down") procAfter(Set(h)) else proc,
  execs' = if (why == "down") execsAfter(Set(h)) else execs,
  ghost' = { accFromDead: ghost.accFromDead, fenced: ghost.fenced,
             decl: ghost.decl,
             resumedLost: ghost.resumedLost },
  status' = status, accepts' = accepts, now' = now, restarts' = restarts,
  endedByGrid' = endedByGrid, grace' = grace,
  aState' = aState, jobRunning' = jobRunning, hAlloc' = hAlloc, lastHb' = lastHb,
  joinRun' = joinRun, lastReply' = lastReply, link' = link, keepFM,
}

// spec: 07b-compute-hosts#HostDisconnected
action cpSeesDisconnect(h: int): bool = lose(h, "disc")


// spec: 07b-compute-hosts#HostDownReported
action hostDown(h: int): bool = lose(h, "down")

// spec: 07b-compute-hosts#HostRetires, 07c-host-allocation#ScaleIn
action retire(h: int): bool = presMove(h, PServing, PRetiring)

// spec: 07b-compute-hosts#RetiredHostLeaves
action leave(h: int): bool = all {
  known(h), cpPres.get(h) == PRetiring,
  not(execs.exists(e => e.h == h)),
  workItems.forall(x => x.h != h),
  cpPres' = cpPres.set(h, PGone), leftBecause' = leftBecause.set(h, "retired"),
  proc' = procAfter(Set(h)), execs' = execs,
  keepFA, keepFL, keepFT, keepFM, keepFK,
}

// The allocation is given back (scancel) once every place is held by a gone host:
// retired, lost, or of an earlier run (D-119), and none is live or undeclared. The
// mutant releases on zero live hosts (the guard only; the job is still given up).
// spec: 07c-host-allocation#ReleaseRetiredAllocation
action releaseRetired(a: int): bool = all {
  aState.get(a) == AGranted, liveCount(a) == 0,
  MUTANT == "release_on_zero_live" or allGone(a),
  aState' = aState.set(a, AReleased), jobRunning' = jobRunning.set(a, false),
  hAlloc' = hAlloc, keepFP, keepFL, keepFX, keepFT, keepFM, keepFK,
}

// The grid ends the job: the allocation is released, its live hosts are lost,
// and its processes stop.
// spec: 07c-host-allocation#ReleaseAllocation
action jobEnds(a: int): bool = {
  val hs = HOSTS.filter(h => hAlloc.get(h) == a and isLive(h))
  val offs = HOSTS.filter(h => hAlloc.get(h) == a)
  all {
    jobRunning.get(a), aState.get(a) == AGranted,
    aState' = aState.set(a, AReleased), jobRunning' = jobRunning.set(a, false),
    hAlloc' = hAlloc,
    cpPres' = cpPresAfter(hs), leftBecause' = leftAfter(hs),
    workItems' = workItemsAfter(hs), key' = keyAfter(hs), nextKey' = nextKeyAfter(hs),
    proc' = procAfter(offs), execs' = execsAfter(offs), status' = status, accepts' = accepts,
    endedByGrid' = endedByGrid.union(Set(a)),
    keepFL, keepFM, now' = now, restarts' = restarts, ghost' = ghost, grace' = grace,
  }
}

// A long GC pause (frozen). The Julia worker may compute on during the pause,
// which only wastes work: the CP has re-queued the work item under a new key.
action freeze(h: int): bool = all {
  proc.get(h) == HRunning,
  proc' = proc.set(h, HFrozen), execs' = execs,
  keepFA, keepFP, keepFL, keepFT, keepFM, keepFK,
}

// D-114 (1): on resuming, a host that has left, or whose fence is due, stops itself
// before any other step (this one action); otherwise it carries on.
// spec: 07b-compute-hosts#HostResumesStopped, 07b-compute-hosts#HostSelfFenceOrdersRejoin
action thaw(h: int): bool = {
  val stop = left(h) or not(thawAllowed(h))
  val fenceNow = stop and MUTANT != "thaw_no_fence"
    and (MUTANT != "retired_guard" or not(cpPres.get(h) == PGone and leftBecause.get(h) == "retired"))
  val r = if (fenceNow) rejoinId(h) else NO_HOST
  all {
    proc.get(h) == HFrozen,
    proc' = HOSTS.mapBy(x => if (x == h) (if (fenceNow) HFenced else HRunning)
                             else if (x == r) HRunning else proc.get(x)),
    execs' = if (fenceNow) execs.filter(e => e.h != h) else execs,
    ghost' = { accFromDead: ghost.accFromDead, decl: ghost.decl, fenced: ghost.fenced,
               resumedLost: if (left(h)) ghost.resumedLost.union(Set(h)) else ghost.resumedLost },
    workItems' = workItems, status' = status, key' = key, nextKey' = nextKey, accepts' = accepts,
    aState' = aState, jobRunning' = jobRunning,
    hAlloc' = HOSTS.mapBy(x => if (x == r) hAlloc.get(h) else hAlloc.get(x)),
    cpPres' = HOSTS.mapBy(x => if (x == r) PJoining else cpPres.get(x)),
    leftBecause' = leftBecause,
    lastHb' = HOSTS.mapBy(x => if (x == r) now else lastHb.get(x)),
    joinRun' = HOSTS.mapBy(x => if (x == r) restarts else joinRun.get(x)),
    lastReply' = HOSTS.mapBy(x => if (x == r) now else lastReply.get(x)),
    link' = HOSTS.mapBy(x => if (x == r) true else link.get(x)),
    hbInFlight' = hbInFlight, ackInFlight' = ackInFlight,
    now' = now, restarts' = restarts, endedByGrid' = endedByGrid, grace' = grace,
  }
}

// Time stops while a running host is due to fence (the mutant lets it pass). The
// clock advances and, in the same step, the CP declares lost every present host
// whose silence has reached the timeout at the new time (07b HostSilent: last beat
// + timeout <= now, judged at each tick by monitor.ex judge/2). The declaration has
// the effects of a silent loss (see lose).
// spec: 07b-compute-hosts#HostSilent, 07b-compute-hosts#HostLost
action tick = {
  val t2 = now + 1
  val silent = HOSTS.filter(h => isLive(h) and lastHb.get(h) + CP_TIMEOUT <= t2)
  all {
    now < MAX_TIME,
    MUTANT == "no_self_fence" or HOSTS.forall(h =>
      not(proc.get(h) == HRunning and now - lastReply.get(h) >= SELF_TIMEOUT)),
    not(grace.armed and now >= grace.until),
    now' = t2,
    cpPres' = cpPresAfter(silent), leftBecause' = leftAfter(silent),
    workItems' = workItemsAfter(silent), key' = keyAfter(silent), nextKey' = nextKeyAfter(silent),
    status' = status, accepts' = accepts,
    ghost' = { accFromDead: ghost.accFromDead, fenced: ghost.fenced, resumedLost: ghost.resumedLost,
               decl: ghost.decl or silent.exists(h => proc.get(h) == HRunning) },
    restarts' = restarts, endedByGrid' = endedByGrid, grace' = grace,
    keepFA, keepFL, keepFX, keepFM,
  }
}

// The CP restarts (D-115): no host is marked gone here. A host of the previous run
// is declared gone when it is first heard from (receiveHb, readyStale). Its
// connection drops, and each computing calculation node gets one queued work item unless one is
// already queued (assigned work items of the old run are finished).
// Mutants: duplicate_restart_work_item omits the queued check and mints a fresh
// key; restart_keeps_assign keeps the old assignments.
// spec: 07d-job-dispatch#ControlPlaneRecovered
action cpRestart = {
  val queued = workItems.filter(x => x.h == NO_HOST)
  val keep = if (MUTANT == "restart_keeps_assign") workItems else queued
  val fresh = WORK_ITEMS.filter(t => status.get(t) == LComputing and (
    if (MUTANT == "duplicate_restart_work_item") true
    else if (MUTANT == "restart_keeps_assign") not(workItems.exists(x => x.t == t))
    else not(queued.exists(x => x.t == t))))
  all {
    restarts < MAX_RESTARTS,
    cpPres' = cpPres, leftBecause' = leftBecause,
    workItems' = keep.union(fresh.map(t => { t: t, h: NO_HOST,
      k: if (MUTANT == "duplicate_restart_work_item") nextKey + t else key.get(t) })),
    nextKey' = if (MUTANT == "duplicate_restart_work_item") nextKey + WORK_ITEMS.size() else nextKey,
    hbInFlight' = Set(), ackInFlight' = Set(), link' = HOSTS.mapBy(h => false),
    restarts' = restarts + 1,
    accepts' = accepts, status' = status, key' = key,
    aState' = aState, jobRunning' = jobRunning, hAlloc' = hAlloc, lastHb' = lastHb,
    joinRun' = joinRun, proc' = proc, lastReply' = lastReply, execs' = execs,
    now' = now, ghost' = ghost, endedByGrid' = endedByGrid,
    grace' = { armed: restarts < MAX_RESTARTS, ended: false, until: now + PREV_GRACE, released: Set() },
  }
}

// D-116: the grace period after the restart ends. Every place still held by a host
// that has not spoken since the restart is declared gone (previous_run, counting
// nothing) and so freed; the hosts so declared are recorded in grace.released.
// The mutant ends the grace without that release.
// spec: 07d-job-dispatch#PreviousRunGraceEnds
action graceEnds: bool = {
  val unheardNow = HOSTS.filter(h => unheard(h))
  val release = if (MUTANT == "no_grace_release") Set() else unheardNow
  all {
    grace.armed, now >= grace.until,
    grace' = { armed: false, ended: true, until: grace.until, released: release },
    aState' = aState, jobRunning' = jobRunning, hAlloc' = hAlloc,
    cpPres' = HOSTS.mapBy(h => if (release.contains(h)) PGone else cpPres.get(h)),
    leftBecause' = HOSTS.mapBy(h => if (release.contains(h)) "previous_run" else leftBecause.get(h)),
    lastHb' = lastHb, joinRun' = joinRun, proc' = proc,
    lastReply' = lastReply, link' = link, execs' = execs,
    workItems' = workItems, status' = status, key' = key, nextKey' = nextKey, accepts' = accepts,
    hbInFlight' = hbInFlight, ackInFlight' = ackInFlight,
    endedByGrid' = endedByGrid, now' = now, restarts' = restarts, ghost' = ghost,
  }
}

action step = {
  nondet a = ALLOCS.oneOf()
  nondet h = HOSTS.oneOf()
  nondet t = WORK_ITEMS.oneOf()
  nondet e = execs.union(Set({ t: NO_WORK_ITEM, k: NO_KEY, h: NO_HOST })).oneOf()
  nondet m = hbInFlight.union(Set({ h: NO_HOST, sent: -1 })).oneOf()
  nondet n = ackInFlight.union(Set({ h: NO_HOST, sent: -1 })).oneOf()
  any {
    submit(a), grant(a), refuse(a), join(h, a), ready(h), assignWorkItem(t, h),
    report(e.h, e.t, e.k), heartbeat(h), receiveHb(m), receiveAck(n),
    selfFenceNoReply(h), selfFenceOnLoss(h), partition(h), heal(h), readyStale(h),
    cpSeesDisconnect(h), hostDown(h), retire(h), leave(h),
    releaseRetired(a), jobEnds(a), freeze(h), thaw(h), tick, cpRestart, graceEnds,
  }
}

// Properties.
// Restates the accept guard (a live, connected host holding the work item). The
// accept_gone_heartbeat control does not violate it, so it has no control.
// spec: 07b-compute-hosts#LivenessFromHeartbeat
val noAcceptFromDead = not(ghost.accFromDead)
val oneAcceptPerWorkItem = WORK_ITEMS.forall(t => accepts.get(t) <= 1)
// A computing calculation node has one open work item; a finished calculation node has none.
// spec: 07d-job-dispatch#ControlPlaneRecovered
val oneOpenWorkItem = WORK_ITEMS.forall(t => workItemCount(t) == (if (status.get(t) == LComputing) 1 else 0))
// A lost host (or one declared gone for the previous run) never serves again.
// spec: 07b-compute-hosts#LostHostFenced
val goneNeverServes = HOSTS.forall(h => leftBecause.get(h) != "" implies not(isLive(h)))
// A host declared gone for the previous run (at first contact) never serves again.
// spec: 07d-job-dispatch#PreviousRunHostsGone
val oldRunNeverServes = HOSTS.forall(h => leftBecause.get(h) == "previous_run" implies not(isLive(h)))
val noWorkItemOnDeadId = workItems.filter(x => x.h != NO_HOST).forall(x => isLive(x.h))
// A host takes a place (live or retired) in its array only while one is free.
// spec: 07b-compute-hosts#AllocatedHostJoins
val withinArray = ALLOCS.forall(a => placesHeld(a) <= ARRAY.get(a))
// An allocation is released only once the grid ended its job or every place retired.
// spec: 07c-host-allocation#ReleaseAllocation
val releasedOnlyWhenJobEnded = ALLOCS.forall(a => aState.get(a) == AReleased implies
  (endedByGrid.contains(a) or allGone(a)))
// D-114: a lost host that has resumed from a pause runs no worker while running.
// spec: 07b-compute-hosts#StoppedWorkerKilled
val noExecOnGoneAfterDue = execs.forall(e =>
  not(ghost.resumedLost.contains(e.h) and proc.get(e.h) == HRunning))

// D-116: once the grace has ended, no place is held by a host that has not spoken
// since the restart: the unheard places are freed.
// spec: 07d-job-dispatch#UnheardPlacesFreedAfterGrace
val unheardFreedAfterGrace = not(grace.ended and HOSTS.exists(h => unheard(h)))

val safety = and {
  noAcceptFromDead, oneAcceptPerWorkItem, oneOpenWorkItem, goneNeverServes,
  oldRunNeverServes, noWorkItemOnDeadId, withinArray, releasedOnlyWhenJobEnded,
  unheardFreedAfterGrace,
}

// Checked alone: the CP never declares silent a host whose process runs unfrozen.
val selfFenceFirst = not(ghost.decl)

// Witnesses, meant to be violated: a host rejoins under a later id after a loss;
// an array serves with two hosts; an allocation is released; a host of the new
// run serves; a host is fenced by a fence order.
val notRejoined = not(HOSTS.exists(h1 => HOSTS.exists(h2 =>
  h1 < h2 and leftBecause.get(h1) == "lost" and hAlloc.get(h1) == hAlloc.get(h2) and isLive(h2))))
val notArrayServing = not(HOSTS.filter(h => hAlloc.get(h) == 1 and cpPres.get(h) == PServing).size() == 2)
val notReleased = not(ALLOCS.exists(a => aState.get(a) == AReleased))
val notRestartedAndServing = not(restarts == 1 and HOSTS.exists(h => joinRun.get(h) == 1 and cpPres.get(h) == PServing))
val notFencedByOrder = not(ghost.fenced)
// Witness, meant to be violated (D-116; restates the D-115 finding): a host of the
// previous run that fenced itself at the restart (its connection dropped) never
// speaks again, so only the grace frees its place. Violated: the grace released it.
val notStaleFencedPlaceFreed = not(grace.released.exists(h => proc.get(h) == HFenced))
// Witness, meant to be violated (D-116): a place freed by the grace takes a new host.
val notRefilledAfterGrace = not(restarts == 1 and HOSTS.exists(h => joinRun.get(h) == 1 and
  HOSTS.exists(s => grace.released.contains(s) and hAlloc.get(s) == hAlloc.get(h))))

}

// The behaviour.
module host_supply { import host_supply_model(MUTANT = "none").* }

// Negative controls.
module host_supply_mutant_accept_gone_heartbeat { import host_supply_model(MUTANT = "accept_gone_heartbeat").* }
module host_supply_mutant_no_self_fence { import host_supply_model(MUTANT = "no_self_fence").* }
module host_supply_mutant_presence_gated_fence { import host_supply_model(MUTANT = "presence_gated_fence").* }
module host_supply_mutant_lost_frees_retiring { import host_supply_model(MUTANT = "lost_frees_retiring").* }
module host_supply_mutant_count_gone_in_array { import host_supply_model(MUTANT = "count_gone_in_array").* }
module host_supply_mutant_room_ignores_retired { import host_supply_model(MUTANT = "room_ignores_retired").* }
module host_supply_mutant_release_on_zero_live { import host_supply_model(MUTANT = "release_on_zero_live").* }
module host_supply_mutant_duplicate_restart_work_item { import host_supply_model(MUTANT = "duplicate_restart_work_item").* }
module host_supply_mutant_restart_keeps_assign { import host_supply_model(MUTANT = "restart_keeps_assign").* }
module host_supply_mutant_retired_guard { import host_supply_model(MUTANT = "retired_guard").* }
module host_supply_mutant_thaw_no_fence { import host_supply_model(MUTANT = "thaw_no_fence").* }
module host_supply_mutant_timeout_equal_cp { import host_supply_model(MUTANT = "timeout_equal_cp").* }
module host_supply_mutant_reply_at_arrival { import host_supply_model(MUTANT = "reply_at_arrival").* }
module host_supply_mutant_no_grace_release { import host_supply_model(MUTANT = "no_grace_release").* }
