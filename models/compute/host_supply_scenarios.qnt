// -*- mode: Quint -*-
// Scenarios of host_supply_model (host_supply.qnt): the witnesses and the
// scenarios that the random runs cannot settle. The test instances follow.

module host_supply_scenarios {
const SCEN: str
import host_supply_model(MUTANT = SCEN).* from "./host_supply"

// Scenarios.
// Fenced on a lost link and lost, the host's slot is free for a new id.
run rejoinAfterFenceTest =
  init
    .then(submit(0)).then(grant(0))
    .then(join(0, 0)).then(ready(0))
    .then(partition(0)).then(selfFenceOnLoss(0))
    .then(cpSeesDisconnect(0)).then(heal(0))
    .expect(roomFor(firstId))
    .then(join(1, 0)).then(ready(1))
    .expect(cpPres.get(1) == PServing and cpPres.get(firstId) == PGone and proc.get(firstId) == HFenced and safety)

// D-112 (3): a self-fenced host that is still present rejoins at once under a fresh
// id when its array has room (the join rule): the new incarnation (id 1) joins at the
// fence time, with the stamps join gives, and is ready like any joined host.
run selfFenceRejoinsAtOnceTest =
  init
    .then(submit(1)).then(grant(1))
    .then(join(0, 1)).then(ready(0))
    .then(partition(0)).then(selfFenceOnLoss(0))
    .expect(proc.get(firstId) == HFenced and proc.get(1) == HRunning and hAlloc.get(1) == 1
      and cpPres.get(1) == PJoining and joinRun.get(1) == restarts and safety)
    .then(ready(1))
    .expect(cpPres.get(1) == PServing and safety)

// A restart leaves the old host of the previous run, undeclared; its heartbeat, once
// the link is back, declares it gone (previous_run) and fences it (D-115); the
// work item reruns elsewhere.
run restartFencesHostTest =
  init
    .then(submit(0)).then(grant(0))
    .then(join(0, 0)).then(ready(0))
    .then(assignWorkItem(0, 0))
    .then(cpRestart).then(heal(0)).then(heartbeat(0))
    .then(receiveHb({ h: firstId, sent: 0 }))
    .expect(proc.get(firstId) == HFenced and ghost.fenced and proc.get(1) == HRunning and hAlloc.get(1) == 0
      and cpPres.get(1) == PJoining and safety)
    .then(ready(1))
    .then(assignWorkItem(0, 1)).then(report(1, 0, 0))
    .expect(accepts.get(firstId) == 1 and status.get(firstId) == LComplete and safety)

// A host that scaled in and left keeps its place as retired: nothing rejoins.
run scaleInStaysDownTest =
  init
    .then(submit(0)).then(grant(0))
    .then(join(0, 0)).then(ready(0))
    .then(retire(0)).then(leave(0))
    .expect(not(roomFor(firstId)))
    .then(releaseRetired(0))
    .expect(aState.get(firstId) == AReleased and not(jobRunning.get(firstId)) and safety)

// A retiring host that is lost leaves as retired: its place stays taken.
run retiringLostStaysDownTest =
  init
    .then(submit(0)).then(grant(0))
    .then(join(0, 0)).then(ready(0))
    .then(retire(0)).then(partition(0)).then(cpSeesDisconnect(0))
    .expect(leftBecause.get(firstId) == "retired" and not(roomFor(firstId)) and safety)

// A late report is refused: the paused host is declared lost while frozen (the tick
// to 5), and on resuming it fences itself before any other step (D-114); the work item
// is accepted once, from the new host.
run lateReportRejectedTest =
  init
    .then(submit(0)).then(grant(0))
    .then(join(0, 0)).then(ready(0))
    .then(assignWorkItem(0, 0)).then(freeze(0))
    .then(tick).then(tick).then(tick).then(tick).then(tick)
    .expect(not(thawAllowed(firstId)) and workItems.exists(x => x.t == firstId and x.h == NO_HOST and x.k == 2) and accepts.get(firstId) == 0 and safety)
    .then(thaw(0))
    .expect(proc.get(firstId) == HFenced and accepts.get(firstId) == 0 and proc.get(1) == HRunning
      and hAlloc.get(1) == 0 and safety)
    .then(ready(1))
    .then(assignWorkItem(0, 1)).then(report(1, 0, 2))
    .expect(accepts.get(firstId) == 1 and status.get(firstId) == LComplete and safety)


// D-116: a host of the previous run that fenced itself at the restart never speaks.
// Its place is held until the grace ends; then it is declared gone (previous_run)
// and freed, and a new host takes the place.
run graceFreesPlaceTest =
  init
    .then(submit(0)).then(grant(0))
    .then(join(0, 0)).then(ready(0))
    .then(cpRestart).then(selfFenceOnLoss(0))
    .expect(not(roomFor(firstId)) and not(grace.ended) and safety)
    .then(tick).then(tick).then(tick)
    .then(graceEnds)
    .expect(leftBecause.get(firstId) == "previous_run" and cpPres.get(firstId) == PGone and roomFor(firstId)
      and grace.released.contains(firstId) and proc.get(firstId) == HFenced and safety)
    .then(join(1, 0)).then(ready(1))
    .expect(cpPres.get(1) == PServing and cpPres.get(firstId) == PGone and safety)

// D-119 (07b HostObeysFence): a host declared lost while running is fenced by a fence
// order when its beat arrives, and rejoins with a fresh id, as a self-fence does.
run orderFenceRejoinsTest =
  init
    .then(submit(0)).then(grant(0))
    .then(join(0, 0)).then(ready(0))
    .then(partition(0)).then(cpSeesDisconnect(0)).then(heal(0))
    .then(heartbeat(0)).then(receiveHb({ h: firstId, sent: 0 }))
    .expect(proc.get(firstId) == HFenced and ghost.fenced and proc.get(1) == HRunning and hAlloc.get(1) == 0
      and cpPres.get(firstId) == PGone and cpPres.get(1) == PJoining and safety)

// D-119 (07c ReleaseRetiredAllocation): a place held by a host of an earlier run is
// gone once the grace ends; with no live host left, the allocation is released.
run releasedAfterPreviousRunGoneTest =
  init
    .then(submit(0)).then(grant(0))
    .then(join(0, 0)).then(ready(0))
    .then(cpRestart).then(selfFenceOnLoss(0))
    .then(tick).then(tick).then(tick)
    .then(graceEnds)
    .then(releaseRetired(0))
    .expect(aState.get(firstId) == AReleased and not(jobRunning.get(firstId)) and safety)

// D-114 (1): a resumed host whose fence is due stops itself at once.
run resumedDueStopsFirstTest =
  init
    .then(submit(0)).then(grant(0))
    .then(join(0, 0)).then(ready(0))
    .then(freeze(0)).then(tick).then(tick).then(tick)
    .then(thaw(0))
    .expect(proc.get(firstId) == HFenced and safety)

// D-114 (1): a lost host that resumes stops itself before any other step: its
// work item is already re-queued, so the worker it still holds must not run on.
run resumedLostStopsFirstTest =
  init
    .then(submit(0)).then(grant(0))
    .then(join(0, 0)).then(ready(0))
    .then(assignWorkItem(0, 0)).then(freeze(0))
    .then(partition(0)).then(cpSeesDisconnect(0))
    .then(thaw(0))
    .expect(proc.get(firstId) == HFenced and not(execs.exists(e => e.h == firstId)) and safety)

// D-114 (1) with D-112 (2): a retired host that loses its connection while it runs
// and then resumes stops itself; the retired guard must not stop that fence.
run resumedRetiredStopsFirstTest =
  init
    .then(submit(0)).then(grant(0))
    .then(join(0, 0)).then(ready(0))
    .then(assignWorkItem(0, 0)).then(retire(0))
    .then(freeze(0)).then(partition(0)).then(cpSeesDisconnect(0))
    .then(thaw(0))
    .expect(proc.get(firstId) == HFenced and not(execs.exists(e => e.h == firstId)) and safety)
}

module host_supply_tests_thaw_no_fence { import host_supply_scenarios(SCEN = "thaw_no_fence").* }
module host_supply_tests_retired_guard { import host_supply_scenarios(SCEN = "retired_guard").* }
module host_supply_tests { import host_supply_scenarios(SCEN = "none").* }
module host_supply_tests_no_grace_release { import host_supply_scenarios(SCEN = "no_grace_release").* }
module host_supply_tests_count_gone_in_array { import host_supply_scenarios(SCEN = "count_gone_in_array").* }
module host_supply_tests_presence_gated_fence { import host_supply_scenarios(SCEN = "presence_gated_fence").* }
module host_supply_tests_lost_frees_retiring { import host_supply_scenarios(SCEN = "lost_frees_retiring").* }
