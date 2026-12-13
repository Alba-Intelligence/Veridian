// GENERATED FROM ALLIUM: do not edit
// GENERATED from specs/calculation/02-calculation-graph.allium and tools/contract_check/mappings/calc_store_fence.json by tools/contract_check; do not edit.
// Regenerate: elixir tools/contract_check/contract_check.exs generate --mapping tools/contract_check/mappings/calc_store_fence.json
// Observer (spike S2, D-127 ladder step 2): imports calc_store_fence unchanged and checks each
// status change against the Allium transition graphs of specs/calculation/02-calculation-graph.allium through the mapping.
// Run: quint run <this file> --init obsInit --step obsStep --invariants transitionsAllowed terminalStays

module calc_store_fence_transitions {
  import calc_store_fence_model(MUTANT = "none").* from "../compute/calc_store_fence"

  // Ghosts: observed is false in the initial state only; prev<Var> is <Var> in the previous state.
  var observed: bool
  var prevStatus: int -> CalcStoreSt

  action obsInit = all { init, observed' = false, prevStatus' = Map() }
  action obsStep = all { step, observed' = true, prevStatus' = status }

  // CalculationNode.status held by status: complete=LComplete, computing=LComputing, failed=LFailed, pending=LPending
  def allowedStatus(a: CalcStoreSt, b: CalcStoreSt): bool = or {
    a == b,
    Set((LPending, LComputing), (LComputing, LComplete), (LComputing, LPending), (LComputing, LFailed)).contains((a, b)),
  }

  // Every status change is no change, an edge of the Allium graph, or a declared creation.
  val transitionsAllowed = not(observed) or and {
    prevStatus.keys() == status.keys(),
    status.keys().forall(k => allowedStatus(prevStatus.get(k), status.get(k))),
  }

  // A terminal status is never left.
  val terminalStays = not(observed) or and {
    status.keys().forall(k => not(Set(LComplete, LFailed).contains(prevStatus.get(k))) or status.get(k) == prevStatus.get(k)),
  }

  // Per edge: reached_ (a witness for --witnesses) and notReached_ (meant to be violated).
  val reached_CalculationNode_pending_computing = observed and status.keys().exists(k => prevStatus.get(k) == LPending and status.get(k) == LComputing)
  val notReached_CalculationNode_pending_computing = not(reached_CalculationNode_pending_computing)
  val reached_CalculationNode_computing_complete = observed and status.keys().exists(k => prevStatus.get(k) == LComputing and status.get(k) == LComplete)
  val notReached_CalculationNode_computing_complete = not(reached_CalculationNode_computing_complete)
  val reached_CalculationNode_computing_pending = observed and status.keys().exists(k => prevStatus.get(k) == LComputing and status.get(k) == LPending)
  val notReached_CalculationNode_computing_pending = not(reached_CalculationNode_computing_pending)
  val reached_CalculationNode_computing_failed = observed and status.keys().exists(k => prevStatus.get(k) == LComputing and status.get(k) == LFailed)
  val notReached_CalculationNode_computing_failed = not(reached_CalculationNode_computing_failed)
}
