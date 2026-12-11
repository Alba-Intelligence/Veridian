// -*- mode: Quint -*-
//
// Shared inputs of the plan, spec 02e (D-077).
//
// Vocabulary: a shared input is a calculation node that very many positions
// depend on (a fitted curve, its bumped curves). Shared inputs sit in stages: stage 0 is
// built from market data, each next stage from the stages inside it, and the
// positions form the outer stage. Hosts are the machines that compute.
//
// What is modelled: a plan in two kinds of calculation node. Shared inputs are the calculation nodes that the
// configuration release declares as shared by very many dependents (the USD
// swap curve, its fitted discount factors, its bumped curves), arranged in
// stages: a shared input of a higher stage depends on shared inputs of a lower one. Positions
// are the dependents; each needs a set of shared inputs. Hosts compute shared inputs, keep the
// payloads they hold in a content-addressed cache, fetch a payload they lack
// at most once, and take bundles of positions only when they already hold every
// shared input payload the bundle needs, all positions of a bundle needing the same shared inputs.
//
// What is not modelled: which calculation nodes are declared shared inputs (planning, a
// configuration choice), the fan-in fallback, payload sizes, cache eviction,
// host loss and recomputation after a crash (bundled_dispatch.qnt and
// calc_graph.qnt cover those; a shared input calculation node is an ordinary calculation node for them), the
// calculation store. Cache eviction would allow a second fetch of a payload that was
// dropped: not modelled, so `payloadFetchedOncePerHost` states the property
// while the cache keeps what it holds.
//
// The instance `shared inputs` is the behaviour of spec 02e. Each `inputs_mutant_*`
// removes one control and is a negative control, NOT behaviour of the system:
// the gate requires each to violate the property that guards the control.

module shared_inputs {
  import entities.* from "../entities"

  const SHARED_INPUTS: Set[int]
  const SHARED_INPUT_DEPS: int -> Set[int]     // shared inputs a shared input needs (all of a lower stage)
  const POSITIONS: Set[int]
  const NEEDS: int -> Set[int]        // shared inputs a position needs
  const WORKERS: Set[WorkerId]
  const BUNDLE: int                   // config.bundle_size
  const CHECK_STAGES: bool            // a shared input starts only after its prerequisites, on a host holding them
  const ONE_RUN: bool                 // a shared input is computed once, not once per host
  const WARM_ONLY: bool               // positions go only to hosts holding their shared inputs
  const SAME_SHARED_INPUTS: bool         // a bundle holds positions that need the same shared inputs
  const CACHE_KEPT: bool              // a fetched payload stays on the host

  type SharedInputSt = | InputPending | InputComputing | InputComplete
  type PosSt = | PWaiting | PAssigned | PDone

  var sharedInputSt: int -> SharedInputSt
  var sharedInputHost: int -> str             // host of the latest run, "" before
  var sharedInputRuns: int -> int             // computations started
  var cache: str -> Set[int]          // shared input payloads each host holds
  var fetchLog: List[(str, int)]      // every payload transfer to a host
  var posSt: int -> PosSt
  var posHost: int -> str

  // ------------------------------------------------------------
  // Helpers
  // ------------------------------------------------------------

  def completeSharedInputs: Set[int] = SHARED_INPUTS.filter(h => sharedInputSt.get(h) == InputComplete)

  def assignedTo(w: str): Set[int] =
    POSITIONS.filter(p => posSt.get(p) == PAssigned and posHost.get(p) == w)

  // A payload is worth moving while something unfinished still needs it.
  def wanted(x: int): bool =
    or {
      POSITIONS.exists(p => posSt.get(p) != PDone and NEEDS.get(p).contains(x)),
      SHARED_INPUTS.exists(h => sharedInputSt.get(h) != InputComplete and SHARED_INPUT_DEPS.get(h).contains(x)),
    }

  // ------------------------------------------------------------
  // Actions
  // ------------------------------------------------------------

  action init = all {
    sharedInputSt' = SHARED_INPUTS.mapBy(h => InputPending),
    sharedInputHost' = SHARED_INPUTS.mapBy(h => ""),
    sharedInputRuns' = SHARED_INPUTS.mapBy(h => 0),
    cache' = WORKERS.mapBy(w => Set()),
    fetchLog' = List(),
    posSt' = POSITIONS.mapBy(p => PWaiting),
    posHost' = POSITIONS.mapBy(p => ""),
  }

  // A host starts a shared input. Stages are respected: every prerequisite shared input is
  // complete and its payload is on this host. Without ONE_RUN a second host may
  // start a shared input that is already computing, each host making its own.
  // spec: 02e-shared-inputs#AssignOnWarmHost
  action computeSharedInput(h: int, w: str): bool = all {
    or {
      sharedInputSt.get(h) == InputPending,
      and { not(ONE_RUN), sharedInputSt.get(h) == InputComputing },
    },
    or {
      not(CHECK_STAGES),
      and { SHARED_INPUT_DEPS.get(h).subseteq(completeSharedInputs), SHARED_INPUT_DEPS.get(h).subseteq(cache.get(w)) },
    },
    sharedInputSt' = sharedInputSt.set(h, InputComputing),
    sharedInputHost' = sharedInputHost.set(h, w),
    sharedInputRuns' = sharedInputRuns.set(h, sharedInputRuns.get(h) + 1),
    cache' = cache, fetchLog' = fetchLog, posSt' = posSt, posHost' = posHost,
  }

  // The shared input is complete and its payload is on the host that computed it.
  // spec: 02e-shared-inputs#SharedInputCompleted
  action finishSharedInput(h: int): bool = all {
    sharedInputSt.get(h) == InputComputing,
    sharedInputSt' = sharedInputSt.set(h, InputComplete),
    cache' = cache.set(sharedInputHost.get(h), cache.get(sharedInputHost.get(h)).union(Set(h))),
    sharedInputHost' = sharedInputHost, sharedInputRuns' = sharedInputRuns, fetchLog' = fetchLog,
    posSt' = posSt, posHost' = posHost,
  }

  // A complete shared input payload moves to a host that lacks it, once.
  // spec: 02e-shared-inputs#PrefetchSharedInputPayload, 02e-shared-inputs#RequestSharedInputWarming
  action fetch(w: str, x: int): bool = all {
    sharedInputSt.get(x) == InputComplete,
    not(cache.get(w).contains(x)),
    wanted(x),
    cache' = cache.set(w, cache.get(w).union(Set(x))),
    fetchLog' = fetchLog.append((w, x)),
    sharedInputSt' = sharedInputSt, sharedInputHost' = sharedInputHost, sharedInputRuns' = sharedInputRuns,
    posSt' = posSt, posHost' = posHost,
  }

  // An idle host takes up to BUNDLE positions, lowest id first. Their shared inputs are
  // complete; unless WARM_ONLY is off, already on this host; and unless
  // SAME_SHARED_INPUTS is off, the same for every position of the bundle.
  // spec: 02e-shared-inputs#AssignOnWarmHost
  action assignBundle(w: str): bool = {
    val ready = POSITIONS.filter(p =>
      and {
        posSt.get(p) == PWaiting,
        NEEDS.get(p).subseteq(completeSharedInputs),
        or { not(WARM_ONLY), NEEDS.get(p).subseteq(cache.get(w)) },
      })
    val lead = ready.filter(p => ready.filter(q => q < p).size() == 0)
    val group = ready.filter(p =>
      or { not(SAME_SHARED_INPUTS), lead.exists(l => NEEDS.get(l) == NEEDS.get(p)) })
    val take = group.filter(p => group.filter(q => q < p).size() < BUNDLE)
    all {
      assignedTo(w).size() == 0,
      take.size() > 0,
      posSt' = POSITIONS.mapBy(p => if (take.contains(p)) PAssigned else posSt.get(p)),
      posHost' = POSITIONS.mapBy(p => if (take.contains(p)) w else posHost.get(p)),
      sharedInputSt' = sharedInputSt, sharedInputHost' = sharedInputHost, sharedInputRuns' = sharedInputRuns,
      cache' = cache, fetchLog' = fetchLog,
    }
  }

  // The host finishes a position. Without CACHE_KEPT the shared input payloads are
  // dropped after use, so the next position fetches them again.
  action finishPosition(p: int): bool = all {
    posSt.get(p) == PAssigned,
    NEEDS.get(p).subseteq(cache.get(posHost.get(p))),
    posSt' = posSt.set(p, PDone),
    cache' = if (CACHE_KEPT) cache
             else cache.set(posHost.get(p), cache.get(posHost.get(p)).exclude(NEEDS.get(p))),
    sharedInputSt' = sharedInputSt, sharedInputHost' = sharedInputHost, sharedInputRuns' = sharedInputRuns,
    fetchLog' = fetchLog, posHost' = posHost,
  }

  action step = {
    nondet w = WORKERS.oneOf()
    nondet h = SHARED_INPUTS.oneOf()
    nondet p = POSITIONS.oneOf()
    nondet x = SHARED_INPUTS.oneOf()
    any {
      computeSharedInput(h, w),
      finishSharedInput(h),
      fetch(w, x),
      assignBundle(w),
      finishPosition(p),
    }
  }

  // ------------------------------------------------------------
  // Properties
  // ------------------------------------------------------------

  // A shared input is computed once for the whole cluster, not once per host.
  // spec: 02e-shared-inputs#OneComputationPerSharedInput
  val oneComputationPerSharedInput = SHARED_INPUTS.forall(h => sharedInputRuns.get(h) <= 1)

  // A shared input that has started had its prerequisites complete first (stage order).
  // spec: 02e-shared-inputs#SharedInputAfterPrerequisites
  val sharedInputAfterPrerequisites = SHARED_INPUTS.forall(h =>
    or { sharedInputSt.get(h) == InputPending, SHARED_INPUT_DEPS.get(h).subseteq(completeSharedInputs) })

  // A payload goes to a host at most once.
  // spec: 02e-shared-inputs#PayloadFetchedOncePerHost
  val payloadFetchedOncePerHost =
    fetchLog.indices().forall(i =>
      fetchLog.indices().forall(j => or { i == j, fetchLog[i] != fetchLog[j] }))

  // A position runs only on a host that already holds every shared input it needs.
  // spec: 02e-shared-inputs#DependentsRunOnWarmHosts
  val dependentsRunOnWarmHosts = POSITIONS.forall(p =>
    or {
      posSt.get(p) != PAssigned,
      NEEDS.get(p).subseteq(cache.get(posHost.get(p))),
    })

  // The positions of a bundle need the same shared inputs.
  // spec: 02e-shared-inputs#BundleSharesSharedInputs
  val bundleSharesSharedInputs = WORKERS.forall(w =>
    assignedTo(w).map(p => NEEDS.get(p)).size() <= 1)

  val bundleWithinLimit = WORKERS.forall(w => assignedTo(w).size() <= BUNDLE)

  // A started position has all its shared inputs complete; a cache holds only complete shared inputs.
  val positionAfterSharedInputs = POSITIONS.forall(p =>
    or { posSt.get(p) == PWaiting, NEEDS.get(p).subseteq(completeSharedInputs) })
  val cacheHoldsCompleteSharedInputs = WORKERS.forall(w => cache.get(w).subseteq(completeSharedInputs))

  // The universes are the dense 0-based ids (D-121).
  val universeDense = SHARED_INPUTS == idsOf(SHARED_INPUTS.size())
    and POSITIONS == idsOf(POSITIONS.size())

  val safety = and {
    universeDense,
    oneComputationPerSharedInput, sharedInputAfterPrerequisites, payloadFetchedOncePerHost,
    dependentsRunOnWarmHosts, bundleSharesSharedInputs, bundleWithinLimit,
    positionAfterSharedInputs, cacheHoldsCompleteSharedInputs,
  }

  // Progress witness: every position ends done. Meant to be violated; the
  // violation is the example run that shows the protocol works.
  val notAllDone = not(POSITIONS.forall(p => posSt.get(p) == PDone))
}

// Two currency families: shared inputs 0 and 1 are fitted curves (stage 0), 2 and 3 their
// bumped sets (stage 1). Positions 0-2 use the first family, 3-4 the second,
// 5 both.
module inputs {
  import entities.* from "../entities"
  import shared_inputs(
    SHARED_INPUTS = idsOf(4),
    SHARED_INPUT_DEPS = Map(0 -> Set(), 1 -> Set(), 2 -> Set(0), 3 -> Set(1)),  // ordinal-ok: literal shared-input ids (0-based)
    POSITIONS = idsOf(6),
    NEEDS = Map(
      0 -> Set(0, 2), 1 -> Set(0, 2), 2 -> Set(0, 2),  // ordinal-ok: literal position ids (0-based) of NEEDS
      3 -> Set(1, 3), 4 -> Set(1, 3), 5 -> Set(0, 1, 2, 3)
    ),
    WORKERS = Set("w1", "w2"),
    BUNDLE = 2,
    CHECK_STAGES = true,
    ONE_RUN = true,
    WARM_ONLY = true,
    SAME_SHARED_INPUTS = true,
    CACHE_KEPT = true
  ).*
}

module inputs_mutant_no_stages {
  import entities.* from "../entities"
  import shared_inputs(
    SHARED_INPUTS = idsOf(4),
    SHARED_INPUT_DEPS = Map(0 -> Set(), 1 -> Set(), 2 -> Set(0), 3 -> Set(1)),  // ordinal-ok: literal shared-input ids (0-based)
    POSITIONS = idsOf(6),
    NEEDS = Map(
      0 -> Set(0, 2), 1 -> Set(0, 2), 2 -> Set(0, 2),  // ordinal-ok: literal position ids (0-based) of NEEDS
      3 -> Set(1, 3), 4 -> Set(1, 3), 5 -> Set(0, 1, 2, 3)
    ),
    WORKERS = Set("w1", "w2"),
    BUNDLE = 2,
    CHECK_STAGES = false,
    ONE_RUN = true,
    WARM_ONLY = true,
    SAME_SHARED_INPUTS = true,
    CACHE_KEPT = true
  ).*
}

module inputs_mutant_every_host_computes {
  import entities.* from "../entities"
  import shared_inputs(
    SHARED_INPUTS = idsOf(4),
    SHARED_INPUT_DEPS = Map(0 -> Set(), 1 -> Set(), 2 -> Set(0), 3 -> Set(1)),  // ordinal-ok: literal shared-input ids (0-based)
    POSITIONS = idsOf(6),
    NEEDS = Map(
      0 -> Set(0, 2), 1 -> Set(0, 2), 2 -> Set(0, 2),  // ordinal-ok: literal position ids (0-based) of NEEDS
      3 -> Set(1, 3), 4 -> Set(1, 3), 5 -> Set(0, 1, 2, 3)
    ),
    WORKERS = Set("w1", "w2"),
    BUNDLE = 2,
    CHECK_STAGES = true,
    ONE_RUN = false,
    WARM_ONLY = true,
    SAME_SHARED_INPUTS = true,
    CACHE_KEPT = true
  ).*
}

module inputs_mutant_cold_hosts {
  import entities.* from "../entities"
  import shared_inputs(
    SHARED_INPUTS = idsOf(4),
    SHARED_INPUT_DEPS = Map(0 -> Set(), 1 -> Set(), 2 -> Set(0), 3 -> Set(1)),  // ordinal-ok: literal shared-input ids (0-based)
    POSITIONS = idsOf(6),
    NEEDS = Map(
      0 -> Set(0, 2), 1 -> Set(0, 2), 2 -> Set(0, 2),  // ordinal-ok: literal position ids (0-based) of NEEDS
      3 -> Set(1, 3), 4 -> Set(1, 3), 5 -> Set(0, 1, 2, 3)
    ),
    WORKERS = Set("w1", "w2"),
    BUNDLE = 2,
    CHECK_STAGES = true,
    ONE_RUN = true,
    WARM_ONLY = false,
    SAME_SHARED_INPUTS = true,
    CACHE_KEPT = true
  ).*
}

module inputs_mutant_mixed_bundles {
  import entities.* from "../entities"
  import shared_inputs(
    SHARED_INPUTS = idsOf(4),
    SHARED_INPUT_DEPS = Map(0 -> Set(), 1 -> Set(), 2 -> Set(0), 3 -> Set(1)),  // ordinal-ok: literal shared-input ids (0-based)
    POSITIONS = idsOf(6),
    NEEDS = Map(
      0 -> Set(0, 2), 1 -> Set(0, 2), 2 -> Set(0, 2),  // ordinal-ok: literal position ids (0-based) of NEEDS
      3 -> Set(1, 3), 4 -> Set(1, 3), 5 -> Set(0, 1, 2, 3)
    ),
    WORKERS = Set("w1", "w2"),
    BUNDLE = 2,
    CHECK_STAGES = true,
    ONE_RUN = true,
    WARM_ONLY = true,
    SAME_SHARED_INPUTS = false,
    CACHE_KEPT = true
  ).*
}

module inputs_mutant_no_cache {
  import entities.* from "../entities"
  import shared_inputs(
    SHARED_INPUTS = idsOf(4),
    SHARED_INPUT_DEPS = Map(0 -> Set(), 1 -> Set(), 2 -> Set(0), 3 -> Set(1)),  // ordinal-ok: literal shared-input ids (0-based)
    POSITIONS = idsOf(6),
    NEEDS = Map(
      0 -> Set(0, 2), 1 -> Set(0, 2), 2 -> Set(0, 2),  // ordinal-ok: literal position ids (0-based) of NEEDS
      3 -> Set(1, 3), 4 -> Set(1, 3), 5 -> Set(0, 1, 2, 3)
    ),
    WORKERS = Set("w1", "w2"),
    BUNDLE = 2,
    CHECK_STAGES = true,
    ONE_RUN = true,
    WARM_ONLY = true,
    SAME_SHARED_INPUTS = true,
    CACHE_KEPT = false
  ).*
}
