// GENERATED FROM ALLIUM: do not edit
// GENERATED from specs/calculation/02-calculation-graph.allium and tools/contract_check/mappings/calc_graph.json by tools/contract_check; do not edit.
// Regenerate: elixir tools/contract_check/contract_check.exs generate --mapping tools/contract_check/mappings/calc_graph.json
// Observer (spike S2, D-127 ladder step 2): imports calc_graph_fixed unchanged and checks each
// status change against the Allium transition graphs of specs/calculation/02-calculation-graph.allium through the mapping.
// Run: quint run <this file> --init obsInit --step obsStep --invariants transitionsAllowed terminalStays

module calc_graph_fixed_transitions {
  import entities.* from "../entities"
  import calc_graph(
    REQS = reqsOf(3),
    INPUT = Map(0 -> 1, 1 -> 2, 2 -> 1),  // ordinal-ok: literal request ids (0-based), keyed to input versions
    RESULT = Map(1 -> 7, 2 -> 7),
    MAX_ATTEMPTS = 2,
    VARIANT = "fixed"
  ).* from "../calculation/calc_graph"

  // Ghosts: observed is false in the initial state only; prev<Var> is <Var> in the previous state.
  var observed: bool
  var prevCalcNodeSt: int -> CalcNodeSt
  var prevReqSt: int -> ReqSt
  var prevStepSt: (int, int) -> StepSt

  action obsInit = all { init, observed' = false, prevCalcNodeSt' = Map(), prevReqSt' = Map(), prevStepSt' = Map() }
  action obsStep = all { step, observed' = true, prevCalcNodeSt' = calcNodeSt, prevReqSt' = reqSt, prevStepSt' = stepSt }

  // CalculationNode.status held by calcNodeSt: complete=Complete, computing=Computing, failed=Failed, pending=Pending; none NoCalcNode creates pending
  def allowedCalcNodeSt(a: CalcNodeSt, b: CalcNodeSt): bool = or {
    a == b,
    Set((Pending, Computing), (Computing, Complete), (Computing, Pending), (Computing, Failed)).contains((a, b)),
    (a == NoCalcNode and Set(Pending).contains(b)),
  }

  // CalculationRequest.status held by reqSt: fulfilled=Fulfilled, open=Open, unfulfilled=Unfulfilled; none NoReq creates open
  def allowedReqSt(a: ReqSt, b: ReqSt): bool = or {
    a == b,
    Set((Open, Fulfilled), (Open, Unfulfilled)).contains((a, b)),
    (a == NoReq and Set(Open).contains(b)),
  }

  // PlannedStep.status held by stepSt: abandoned=Abandoned, cancelled=Cancelled, done=Done, running=Running, waiting=Waiting; none NoStep creates waiting
  def allowedStepSt(a: StepSt, b: StepSt): bool = or {
    a == b,
    Set((Waiting, Running), (Waiting, Done), (Waiting, Cancelled), (Waiting, Abandoned), (Running, Done), (Running, Abandoned)).contains((a, b)),
    (a == NoStep and Set(Waiting).contains(b)),
  }

  // Every status change is no change, an edge of the Allium graph, or a declared creation.
  val transitionsAllowed = not(observed) or and {
    prevCalcNodeSt.keys() == calcNodeSt.keys(),
    calcNodeSt.keys().forall(k => allowedCalcNodeSt(prevCalcNodeSt.get(k), calcNodeSt.get(k))),
    prevReqSt.keys() == reqSt.keys(),
    reqSt.keys().forall(k => allowedReqSt(prevReqSt.get(k), reqSt.get(k))),
    prevStepSt.keys() == stepSt.keys(),
    stepSt.keys().forall(k => allowedStepSt(prevStepSt.get(k), stepSt.get(k))),
  }

  // A terminal status is never left.
  val terminalStays = not(observed) or and {
    calcNodeSt.keys().forall(k => not(Set(Complete, Failed).contains(prevCalcNodeSt.get(k))) or calcNodeSt.get(k) == prevCalcNodeSt.get(k)),
    reqSt.keys().forall(k => not(Set(Fulfilled, Unfulfilled).contains(prevReqSt.get(k))) or reqSt.get(k) == prevReqSt.get(k)),
    stepSt.keys().forall(k => not(Set(Done, Abandoned, Cancelled).contains(prevStepSt.get(k))) or stepSt.get(k) == prevStepSt.get(k)),
  }

  // Per edge: reached_ (a witness for --witnesses) and notReached_ (meant to be violated).
  val reached_CalculationNode_pending_computing = observed and calcNodeSt.keys().exists(k => prevCalcNodeSt.get(k) == Pending and calcNodeSt.get(k) == Computing)
  val notReached_CalculationNode_pending_computing = not(reached_CalculationNode_pending_computing)
  val reached_CalculationNode_computing_complete = observed and calcNodeSt.keys().exists(k => prevCalcNodeSt.get(k) == Computing and calcNodeSt.get(k) == Complete)
  val notReached_CalculationNode_computing_complete = not(reached_CalculationNode_computing_complete)
  val reached_CalculationNode_computing_pending = observed and calcNodeSt.keys().exists(k => prevCalcNodeSt.get(k) == Computing and calcNodeSt.get(k) == Pending)
  val notReached_CalculationNode_computing_pending = not(reached_CalculationNode_computing_pending)
  val reached_CalculationNode_computing_failed = observed and calcNodeSt.keys().exists(k => prevCalcNodeSt.get(k) == Computing and calcNodeSt.get(k) == Failed)
  val notReached_CalculationNode_computing_failed = not(reached_CalculationNode_computing_failed)
  val reached_CalculationRequest_open_fulfilled = observed and reqSt.keys().exists(k => prevReqSt.get(k) == Open and reqSt.get(k) == Fulfilled)
  val notReached_CalculationRequest_open_fulfilled = not(reached_CalculationRequest_open_fulfilled)
  val reached_CalculationRequest_open_unfulfilled = observed and reqSt.keys().exists(k => prevReqSt.get(k) == Open and reqSt.get(k) == Unfulfilled)
  val notReached_CalculationRequest_open_unfulfilled = not(reached_CalculationRequest_open_unfulfilled)
  val reached_PlannedStep_waiting_running = observed and stepSt.keys().exists(k => prevStepSt.get(k) == Waiting and stepSt.get(k) == Running)
  val notReached_PlannedStep_waiting_running = not(reached_PlannedStep_waiting_running)
  val reached_PlannedStep_waiting_done = observed and stepSt.keys().exists(k => prevStepSt.get(k) == Waiting and stepSt.get(k) == Done)
  val notReached_PlannedStep_waiting_done = not(reached_PlannedStep_waiting_done)
  val reached_PlannedStep_waiting_cancelled = observed and stepSt.keys().exists(k => prevStepSt.get(k) == Waiting and stepSt.get(k) == Cancelled)
  val notReached_PlannedStep_waiting_cancelled = not(reached_PlannedStep_waiting_cancelled)
  val reached_PlannedStep_waiting_abandoned = observed and stepSt.keys().exists(k => prevStepSt.get(k) == Waiting and stepSt.get(k) == Abandoned)
  val notReached_PlannedStep_waiting_abandoned = not(reached_PlannedStep_waiting_abandoned)
  val reached_PlannedStep_running_done = observed and stepSt.keys().exists(k => prevStepSt.get(k) == Running and stepSt.get(k) == Done)
  val notReached_PlannedStep_running_done = not(reached_PlannedStep_running_done)
  val reached_PlannedStep_running_abandoned = observed and stepSt.keys().exists(k => prevStepSt.get(k) == Running and stepSt.get(k) == Abandoned)
  val notReached_PlannedStep_running_abandoned = not(reached_PlannedStep_running_abandoned)
}
