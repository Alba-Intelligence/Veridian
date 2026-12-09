// -*- mode: Quint -*-
// Shared entity types and universes (D-117). Every model imports this module
// and none redefines its types. The aliases erase to their base type in ITF
// traces, so the traces are unchanged by the aliases.
//
// No `const` here: a parameterised shared module cannot be re-exported
// (QNT404/QNT500), so each model sizes its universe by calling a builder with
// its own count, `val HOSTS: Set[HostId] = hostsOf(5)`. Quint has no
// int-to-string conversion, so the string universes are literal lists.
//
// Hosts and calc nodes are `int` in the models; the replay adapters map them to
// the real ids (host id "<node>/<nanos>-<uniq>", calc id calc/sha256_v1/<hex>).
// There are no sum-type wrappers (no HostId vs AllocId): an alias is only a name.
//
// Registry, read by the gate in spec-check.nix: each line names a universe that
// a model declares as `NAME: Set[Type]`.
// universe: HOSTS HostId
// universe: ALLOCS AllocId
// universe: TICKETS TicketId
// universe: NODES NodeId
// universe: WORKERS WorkerId
// universe: REQS ReqId
// universe: RELEASES ReleaseId
// universe: USERS UserId
// (USERS and RELEASES are instance constants: each instance sets its own sets.)

module entities {
  type HostId = int
  type NodeId = int
  type TicketId = int
  type AllocId = int
  type FenceKey = int
  type ReqId = int
  type ReleaseId = int
  type WorkerId = str
  type UserId = str

  // Lifecycle of a worker process (shared by the dispatch and ledger models).
  type Life = | Idle | Busy | Stopped

  // Sentinels: a ticket that is queued has no host; a bundle with no worker.
  pure val NO_HOST: HostId = -1
  pure val NO_WORKER: WorkerId = ""

  // Int universes: the ids 0 to count - 1.
  pure def hostsOf(count: int): Set[HostId] = 0.to(count - 1)
  pure def nodesOf(count: int): Set[NodeId] = 0.to(count - 1)
  pure def ticketsOf(count: int): Set[TicketId] = 0.to(count - 1)
  pure def allocsOf(count: int): Set[AllocId] = 0.to(count - 1)
  pure def reqsOf(count: int): Set[ReqId] = 0.to(count - 1)

  // String universe: literal lists.
  pure def workersOf: Set[WorkerId] = Set("w1", "w2")
}
