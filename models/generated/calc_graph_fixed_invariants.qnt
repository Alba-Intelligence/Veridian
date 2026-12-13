// GENERATED FROM ALLIUM: do not edit
// GENERATED from specs/calculation/02b-calculation-node-execution.allium and tools/contract_check/mappings/calc_graph_invariants.json by tools/contract_check; do not edit.
// Regenerate: elixir tools/contract_check/invariants.exs generate --mapping tools/contract_check/mappings/calc_graph_invariants.json
// Invariants (spike S4, D-127 ladder step 4): imports calc_graph_fixed unchanged and states the
// invariants of specs/calculation/02b-calculation-node-execution.allium compiled through the mapping, next to the hand-written vals they are tagged with.
// Check: elixir tools/contract_check/invariants.exs check --mapping tools/contract_check/mappings/calc_graph_invariants.json

module calc_graph_fixed_invariants {
  import entities.* from "../entities"
  import calc_graph(
    REQS = reqsOf(3),
    INPUT = Map(0 -> 1, 1 -> 2, 2 -> 1),  // ordinal-ok: literal request ids (0-based), keyed to input versions
    RESULT = Map(1 -> 7, 2 -> 7),
    MAX_ATTEMPTS = 2,
    VARIANT = "fixed"
  ).* from "../calculation/calc_graph"

  // OneCalcNodePerCalcId: VACUOUS on calc_graph, waived, not checked as a pass (DP6). Allium: for a in graph/CalculationNodes: for b in graph/CalculationNodes: a != b implies a.calc_id != b.calc_id
  //   the compiled val simplifies to true after the mapping: no state of calc_graph can violate it
  //   waived: calc_graph identifies a calculation node by its calc_id, so two distinct calculation nodes never share one: the literal translation is true in every state (DP6: reported vacuous and waived, never a pass)
  //   abstraction it would need: map the set of calculation nodes to a multiset counted by the ghost created (calc_graph.oneCalcNodePerCalcId); not taken as the translation (DP6)
  val OneCalcNodePerCalcId = CALC_NODES.filter(n => calcNodeSt.get(n) != NoCalcNode).forall(a => CALC_NODES.filter(n => calcNodeSt.get(n) != NoCalcNode).forall(b => ((a != b) implies (a != b))))
  val violated_OneCalcNodePerCalcId = not(OneCalcNodePerCalcId)
  val violatedHand_OneCalcNodePerCalcId = not(oneCalcNodePerCalcId)

  // CalculationNodeInputsShareDataClass: skipped. graph/CalculationNode.inputs dropped: calc_graph does not model input versions: an A calculation node's calc_id stands for its input (model header: bitemporal resolution not modelled) (DP3); graph/CalculationNode.data_class dropped: calc_graph does not model data classes (model header: What is not modelled ... data classes) (DP3)

  // WhatifNeverLeaks: skipped. graph/CalculationNode.data_class dropped: calc_graph does not model data classes (model header: What is not modelled ... data classes) (DP3); graph/CalculationNode.prerequisite_calculation_nodes dropped: calc_graph holds no prerequisite set: the B step's dependency on A is in idOf, not on the calculation node (DP3)

  // ProductionUsesReviewedModels: skipped. graph/CalculationNode.data_class dropped: calc_graph does not model data classes (model header: What is not modelled ... data classes) (DP3); black box released_for_production (DP4: not compiled); graph/CalculationNode.model dropped: calc_graph does not hold the model version a calculation node runs, nor model releases (DP3)

  // AttemptsBounded: compiled. Allium: for n in graph/CalculationNodes: n.attempts <= graph/config.max_attempts
  val AttemptsBounded = CALC_NODES.filter(n => calcNodeSt.get(n) != NoCalcNode).forall(n => (attempts.get(n) <= MAX_ATTEMPTS))
  val violated_AttemptsBounded = not(AttemptsBounded)
  val violatedHand_AttemptsBounded = not(attemptsBounded)
  // Agreement with the hand-written calc_graph.attemptsBounded (tag), checked as invariants:
  val noCompiledOnlyFailure_AttemptsBounded = AttemptsBounded or not(attemptsBounded)
  val noHandOnlyFailure_AttemptsBounded = attemptsBounded or not(AttemptsBounded)

}
