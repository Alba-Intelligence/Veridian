// GENERATED FROM ALLIUM: do not edit
// GENERATED from specs/calculation/02-calculation-graph.allium by tools/entity_gen; do not edit.
// Regenerate: elixir tools/entity_gen/entity_gen.exs --spec specs/calculation/02-calculation-graph.allium --mapping tools/entity_gen/mappings/02-calculation-graph.json --out <this file>
// Projection of Allium structure (D-127): Quint types only, no behaviour. Mapping decisions are in the mapping file.

module calculation_graph_types {
  import entities.* from "../entities"

  type NodeStatus = | Pending | Computing | Complete | Failed | NoCalcNode
  type RequestStatus = | Open | Fulfilled | Unfulfilled | NoReq
  type StepStatus = | Waiting | Running | Done | Abandoned | Cancelled | NoStep

  type CalculationRequest = {
    status: RequestStatus
  }
  type PlannedStep = {
    request: ReqId,
    status: StepStatus,
    calculation_node: CalcNodeId,
    memo_hit: bool
  }
  type CalculationNode = {
    attempts: int,
    status: NodeStatus,
    result_hash: int,
    reproducible: bool
  }
}
