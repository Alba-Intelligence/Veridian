// -*- mode: Quint -*-
// Shared entity types and universes (D-117). Every model imports this module
// and none redefines its types. The aliases erase to their base type in ITF
// traces, so the traces are unchanged by the aliases.
//
// Counting convention (D-121, amended 2026-12-11), enforced by the lint in the
// entities gate (spec-check.nix):
// - Ordinals and entity ids are 0-based: the first id is 0. Every dense id
//   universe is built by idsOf(count) (or a typed wrapper such as hostsOf), never
//   a literal Set(...) in an instance and never 1.to(n).
// - "none" is a named negative constant (NO_HOST, NO_CALC_NODE, NO_KEY: -1). Zero
//   NEVER means "none": 0 is always the first entity.
// - A first or last id is tested only through firstId, lastOf(count) and
//   isFirst(id), never `== 0` or `== 1` on an id.
// - The lint rejects a violation unless its line carries the allow tag
//   `// ordinal-ok: <reason>`. Tags are for counts, attempts, epochs, times and
//   fault-selector rolls, which are not ids.
//
// No `const` here: a parameterised shared module cannot be re-exported
// (QNT404/QNT500), so each model sizes its universe by calling a builder with
// its own count, `val HOSTS: Set[HostId] = hostsOf(5)`. Quint has no
// int-to-string conversion, so the string universes are literal lists.
//
// Hosts and calculation nodes are `int` in the models; the replay adapters map them to
// the real ids (host id "<node>/<nanos>-<uniq>", calc id calc/sha256_v1/<hex>).
// There are no sum-type wrappers (no HostId vs AllocId): an alias is only a name.
//
// Registry, read by the gate in spec-check.nix: each line names a universe that
// a model declares as `NAME: Set[Type]`.
// universe: HOSTS HostId
// universe: ALLOCS AllocId
// universe: WORK_ITEMS WorkItemId
// universe: CALC_NODES CalcNodeId
// universe: WORKERS WorkerId
// universe: REQS ReqId
// universe: RELEASES ReleaseId
// universe: USERS UserId
// universe: COLLATERAL_CALLS CollateralCallId
// universe: SETTLEMENTS CollateralSettlementId
// (USERS and RELEASES are instance constants: each instance sets its own sets.)

module entities {
  type HostId = int
  type CalcNodeId = int
  type WorkItemId = int
  type AllocId = int
  type FenceKey = int
  type ReqId = int
  type ReleaseId = int
  type VersionId = int
  type CollateralCallId = int
  type CollateralSettlementId = int
  type WorkerId = str
  type UserId = str

  // Lifecycle of a worker process (shared by the dispatch and calculation store models).
  type Life = | Idle | Busy | Stopped

  // The first id, and the id of the last of `count` entities.
  pure val firstId: int = 0
  pure def lastOf(count: int): int = count - 1
  pure def isFirst(id: int): bool = id == firstId

  // Sentinels: "none" is a negative constant, never 0. A work item that is queued
  // has no host; a bundle with no worker; a step with no calculation node; a fence with no key.
  pure val NO_HOST: HostId = -1
  pure val NO_CALC_NODE: CalcNodeId = -1
  pure val NO_KEY: FenceKey = -1
  pure val NO_ALLOC: AllocId = -1      // a host not yet placed in an allocation
  pure val NO_WORK_ITEM: WorkItemId = -1    // a host record that names no work item
  pure val NO_WORKER: WorkerId = ""
  pure val NO_COLLATERAL_CALL: CollateralCallId = -1    // no collateral call (a settlement not yet instructed; a named negative id, D-121)
  pure val NO_SETTLEMENT: CollateralSettlementId = -1    // an event that names no settlement

  // The dense universe of the ids 0 to count - 1. Every builder below is this.
  pure def idsOf(count: int): Set[int] = 0.to(lastOf(count))

  // Int universes, typed. Each is idsOf(count).
  pure def hostsOf(count: int): Set[HostId] = idsOf(count)
  pure def calcNodesOf(count: int): Set[CalcNodeId] = idsOf(count)
  pure def workItemsOf(count: int): Set[WorkItemId] = idsOf(count)
  pure def allocsOf(count: int): Set[AllocId] = idsOf(count)
  pure def reqsOf(count: int): Set[ReqId] = idsOf(count)
  pure def releasesOf(count: int): Set[ReleaseId] = idsOf(count)
  pure def versionsOf(count: int): Set[VersionId] = idsOf(count)
  pure def collateralCallsOf(count: int): Set[CollateralCallId] = idsOf(count)
  pure def settlementsOf(count: int): Set[CollateralSettlementId] = idsOf(count)

  // String universe: literal lists.
  pure def workersOf: Set[WorkerId] = Set("w1", "w2")
}
