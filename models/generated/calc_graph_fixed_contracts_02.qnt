// GENERATED FROM ALLIUM: do not edit
// GENERATED from specs/calculation/02-calculation-graph.allium and tools/contract_check/mappings/calc_graph_contracts_02.json by tools/contract_check (contracts.exs); do not edit.
// Regenerate: elixir tools/contract_check/contracts.exs generate --mapping tools/contract_check/mappings/calc_graph_contracts_02.json
// Rule contracts (spike S3a, D-127 ladder step 3): imports calc_graph_fixed unchanged, wraps every
// action of its step, records the old values of the mapped variables, the action, the binding case and
// the rule parameters, and checks the requires (old state) and ensures (old and new states) of the bound rules.
// Run: quint run <this file> --init obsInit --step obsStep --invariants contractHolds

module calc_graph_fixed_contracts_02 {
  import entities.* from "../entities"
  import calc_graph(
    REQS = reqsOf(3),
    INPUT = Map(0 -> 1, 1 -> 2, 2 -> 1),  // ordinal-ok: literal request ids (0-based), keyed to input versions
    RESULT = Map(1 -> 7, 2 -> 7),
    MAX_ATTEMPTS = 2,
    VARIANT = "fixed"
  ).* from "../calculation/calc_graph"

  // A rule parameter before any bound action (D-121: a named none).
  pure val S3_NO_PARAM = -1

  // Ghosts: the step's action and binding case, the old values of the mapped variables, the rule parameters.
  var observed: bool
  var lastAction: str
  var lastCase: str
  var old_reproducible: int -> bool
  var old_calcNodeSt: int -> CalcNodeSt
  var old_reqSt: int -> ReqSt
  var old_stepCalcNode: (int, int) -> int
  var old_stepSt: (int, int) -> StepSt
  var p_request: int
  var p_step: (int, int)

  action obsInit = all { init, observed' = false, lastAction' = "init", lastCase' = "init", old_reproducible' = Map(), old_calcNodeSt' = Map(), old_reqSt' = Map(), old_stepCalcNode' = Map(), old_stepSt' = Map(), p_request' = S3_NO_PARAM, p_step' = (S3_NO_PARAM, S3_NO_PARAM) }

  // submit: no binding (no rule of specs/calculation/02-calculation-graph.allium is bound to it)
  action obs_submit(r: int): bool = {
    val s3case = "unbound"
    all {
      submit(r),
      observed' = true,
      lastAction' = "submit",
      lastCase' = s3case,
      old_reproducible' = reproducible,
      old_calcNodeSt' = calcNodeSt,
      old_reqSt' = reqSt,
      old_stepCalcNode' = stepCalcNode,
      old_stepSt' = stepSt,
      p_request' = p_request,
      p_step' = p_step,
    }
  }

  // bindNew: new -> StepBindsToCalculationNode
  action obs_bindNew(r: int, k: int): bool = {
    val s3case = if (true) "new" else "unmatched"
    all {
      bindNew(r, k),
      observed' = true,
      lastAction' = "bindNew",
      lastCase' = s3case,
      old_reproducible' = reproducible,
      old_calcNodeSt' = calcNodeSt,
      old_reqSt' = reqSt,
      old_stepCalcNode' = stepCalcNode,
      old_stepSt' = stepSt,
      p_request' = p_request,
      p_step' = if (s3case == "new") (r, k) else p_step,
    }
  }

  // bindExisting: existing -> StepBindsToCalculationNode
  action obs_bindExisting(r: int, k: int): bool = {
    val s3case = if (true) "existing" else "unmatched"
    all {
      bindExisting(r, k),
      observed' = true,
      lastAction' = "bindExisting",
      lastCase' = s3case,
      old_reproducible' = reproducible,
      old_calcNodeSt' = calcNodeSt,
      old_reqSt' = reqSt,
      old_stepCalcNode' = stepCalcNode,
      old_stepSt' = stepSt,
      p_request' = p_request,
      p_step' = if (s3case == "existing") (r, k) else p_step,
    }
  }

  // dispatch: no binding (no rule of specs/calculation/02-calculation-graph.allium is bound to it)
  action obs_dispatch(n: int): bool = {
    val s3case = "unbound"
    all {
      dispatch(n),
      observed' = true,
      lastAction' = "dispatch",
      lastCase' = s3case,
      old_reproducible' = reproducible,
      old_calcNodeSt' = calcNodeSt,
      old_reqSt' = reqSt,
      old_stepCalcNode' = stepCalcNode,
      old_stepSt' = stepSt,
      p_request' = p_request,
      p_step' = p_step,
    }
  }

  // succeed: no binding (no rule of specs/calculation/02-calculation-graph.allium is bound to it)
  action obs_succeed(n: int): bool = {
    val s3case = "unbound"
    all {
      succeed(n),
      observed' = true,
      lastAction' = "succeed",
      lastCase' = s3case,
      old_reproducible' = reproducible,
      old_calcNodeSt' = calcNodeSt,
      old_reqSt' = reqSt,
      old_stepCalcNode' = stepCalcNode,
      old_stepSt' = stepSt,
      p_request' = p_request,
      p_step' = p_step,
    }
  }

  // crash: no binding (no rule of specs/calculation/02-calculation-graph.allium is bound to it)
  action obs_crash(n: int): bool = {
    val s3case = "unbound"
    all {
      crash(n),
      observed' = true,
      lastAction' = "crash",
      lastCase' = s3case,
      old_reproducible' = reproducible,
      old_calcNodeSt' = calcNodeSt,
      old_reqSt' = reqSt,
      old_stepCalcNode' = stepCalcNode,
      old_stepSt' = stepSt,
      p_request' = p_request,
      p_step' = p_step,
    }
  }

  // reject: no binding (no rule of specs/calculation/02-calculation-graph.allium is bound to it)
  action obs_reject(n: int): bool = {
    val s3case = "unbound"
    all {
      reject(n),
      observed' = true,
      lastAction' = "reject",
      lastCase' = s3case,
      old_reproducible' = reproducible,
      old_calcNodeSt' = calcNodeSt,
      old_reqSt' = reqSt,
      old_stepCalcNode' = stepCalcNode,
      old_stepSt' = stepSt,
      p_request' = p_request,
      p_step' = p_step,
    }
  }

  // cool: no binding (no rule of specs/calculation/02-calculation-graph.allium is bound to it)
  action obs_cool(n: int): bool = {
    val s3case = "unbound"
    all {
      cool(n),
      observed' = true,
      lastAction' = "cool",
      lastCase' = s3case,
      old_reproducible' = reproducible,
      old_calcNodeSt' = calcNodeSt,
      old_reqSt' = reqSt,
      old_stepCalcNode' = stepCalcNode,
      old_stepSt' = stepSt,
      p_request' = p_request,
      p_step' = p_step,
    }
  }

  // purge: no binding (no rule of specs/calculation/02-calculation-graph.allium is bound to it)
  action obs_purge(n: int): bool = {
    val s3case = "unbound"
    all {
      purge(n),
      observed' = true,
      lastAction' = "purge",
      lastCase' = s3case,
      old_reproducible' = reproducible,
      old_calcNodeSt' = calcNodeSt,
      old_reqSt' = reqSt,
      old_stepCalcNode' = stepCalcNode,
      old_stepSt' = stepSt,
      p_request' = p_request,
      p_step' = p_step,
    }
  }

  // rematAnswer: no binding (no rule of specs/calculation/02-calculation-graph.allium is bound to it)
  action obs_rematAnswer(n: int, same: bool): bool = {
    val s3case = "unbound"
    all {
      rematAnswer(n, same),
      observed' = true,
      lastAction' = "rematAnswer",
      lastCase' = s3case,
      old_reproducible' = reproducible,
      old_calcNodeSt' = calcNodeSt,
      old_reqSt' = reqSt,
      old_stepCalcNode' = stepCalcNode,
      old_stepSt' = stepSt,
      p_request' = p_request,
      p_step' = p_step,
    }
  }

  // rematCrash: no binding (no rule of specs/calculation/02-calculation-graph.allium is bound to it)
  action obs_rematCrash(n: int): bool = {
    val s3case = "unbound"
    all {
      rematCrash(n),
      observed' = true,
      lastAction' = "rematCrash",
      lastCase' = s3case,
      old_reproducible' = reproducible,
      old_calcNodeSt' = calcNodeSt,
      old_reqSt' = reqSt,
      old_stepCalcNode' = stepCalcNode,
      old_stepSt' = stepSt,
      p_request' = p_request,
      p_step' = p_step,
    }
  }

  // rerun: no binding (no rule of specs/calculation/02-calculation-graph.allium is bound to it)
  action obs_rerun(n: int): bool = {
    val s3case = "unbound"
    all {
      rerun(n),
      observed' = true,
      lastAction' = "rerun",
      lastCase' = s3case,
      old_reproducible' = reproducible,
      old_calcNodeSt' = calcNodeSt,
      old_reqSt' = reqSt,
      old_stepCalcNode' = stepCalcNode,
      old_stepSt' = stepSt,
      p_request' = p_request,
      p_step' = p_step,
    }
  }

  // stepDone: done -> StepCompletesWithCalculationNode
  action obs_stepDone(r: int, k: int): bool = {
    val s3case = if (true) "done" else "unmatched"
    all {
      stepDone(r, k),
      observed' = true,
      lastAction' = "stepDone",
      lastCase' = s3case,
      old_reproducible' = reproducible,
      old_calcNodeSt' = calcNodeSt,
      old_reqSt' = reqSt,
      old_stepCalcNode' = stepCalcNode,
      old_stepSt' = stepSt,
      p_request' = p_request,
      p_step' = if (s3case == "done") (r, k) else p_step,
    }
  }

  // stepAbandon: no binding (no rule of specs/calculation/02-calculation-graph.allium is bound to it)
  action obs_stepAbandon(r: int, k: int): bool = {
    val s3case = "unbound"
    all {
      stepAbandon(r, k),
      observed' = true,
      lastAction' = "stepAbandon",
      lastCase' = s3case,
      old_reproducible' = reproducible,
      old_calcNodeSt' = calcNodeSt,
      old_reqSt' = reqSt,
      old_stepCalcNode' = stepCalcNode,
      old_stepSt' = stepSt,
      p_request' = p_request,
      p_step' = p_step,
    }
  }

  // requestFulfil: no binding (no rule of specs/calculation/02-calculation-graph.allium is bound to it)
  action obs_requestFulfil(r: int): bool = {
    val s3case = "unbound"
    all {
      requestFulfil(r),
      observed' = true,
      lastAction' = "requestFulfil",
      lastCase' = s3case,
      old_reproducible' = reproducible,
      old_calcNodeSt' = calcNodeSt,
      old_reqSt' = reqSt,
      old_stepCalcNode' = stepCalcNode,
      old_stepSt' = stepSt,
      p_request' = p_request,
      p_step' = p_step,
    }
  }

  // requestFail: fail -> RequestFails
  action obs_requestFail(r: int): bool = {
    val s3case = if (true) "fail" else "unmatched"
    all {
      requestFail(r),
      observed' = true,
      lastAction' = "requestFail",
      lastCase' = s3case,
      old_reproducible' = reproducible,
      old_calcNodeSt' = calcNodeSt,
      old_reqSt' = reqSt,
      old_stepCalcNode' = stepCalcNode,
      old_stepSt' = stepSt,
      p_request' = if (s3case == "fail") r else p_request,
      p_step' = p_step,
    }
  }

  // cancel: no binding (no rule of specs/calculation/02-calculation-graph.allium is bound to it)
  action obs_cancel(r: int): bool = {
    val s3case = "unbound"
    all {
      cancel(r),
      observed' = true,
      lastAction' = "cancel",
      lastCase' = s3case,
      old_reproducible' = reproducible,
      old_calcNodeSt' = calcNodeSt,
      old_reqSt' = reqSt,
      old_stepCalcNode' = stepCalcNode,
      old_stepSt' = stepSt,
      p_request' = p_request,
      p_step' = p_step,
    }
  }

  // stepCancel: no binding (no rule of specs/calculation/02-calculation-graph.allium is bound to it)
  action obs_stepCancel(r: int, k: int): bool = {
    val s3case = "unbound"
    all {
      stepCancel(r, k),
      observed' = true,
      lastAction' = "stepCancel",
      lastCase' = s3case,
      old_reproducible' = reproducible,
      old_calcNodeSt' = calcNodeSt,
      old_reqSt' = reqSt,
      old_stepCalcNode' = stepCalcNode,
      old_stepSt' = stepSt,
      p_request' = p_request,
      p_step' = p_step,
    }
  }

  action obsStep = {
    nondet r = REQS.oneOf()
    nondet k = idsOf(2).oneOf()
    nondet n = CALC_NODES.oneOf()
    nondet same = Set(true, false).oneOf()
    any {
      obs_submit(r),
      obs_bindNew(r, k),
      obs_bindExisting(r, k),
      obs_dispatch(n),
      obs_succeed(n),
      obs_crash(n),
      obs_reject(n),
      obs_cool(n),
      obs_purge(n),
      obs_rematAnswer(n, same),
      obs_rematCrash(n),
      obs_rerun(n),
      obs_stepDone(r, k),
      obs_stepAbandon(r, k),
      obs_requestFulfil(r),
      obs_requestFail(r),
      obs_cancel(r),
      obs_stepCancel(r, k),
    }
  }

  // Binding contexts: the rule or rule sequence an action implements in a case.
  // StepBindsToCalculationNode
  val inCtx_StepBindsToCalculationNode = observed and ((lastAction == "bindExisting" and lastCase == "existing") or (lastAction == "bindNew" and lastCase == "new"))
  // RequestFails
  val inCtx_RequestFails = observed and ((lastAction == "requestFail" and lastCase == "fail"))
  // StepCompletesWithCalculationNode
  val inCtx_StepCompletesWithCalculationNode = observed and ((lastAction == "stepDone" and lastCase == "done"))

  // Clauses: requires over the old state; ensures: new == f(old), guards over the state before the rule (guard_state pre).
  // StepBindsToCalculationNode | StepBindsToCalculationNode requires 0: `step.status = waiting`
  val req_StepBindsToCalculationNode_0 = not(inCtx_StepBindsToCalculationNode) or (old_stepSt.get(p_step) == Waiting)
  // StepBindsToCalculationNode | StepBindsToCalculationNode requires 1: `step.request.status = open`
  val req_StepBindsToCalculationNode_1 = not(inCtx_StepBindsToCalculationNode) or (old_reqSt.get(p_step._1) == Open)
  // StepBindsToCalculationNode | StepBindsToCalculationNode ensures 0.0: `step.calc_id = id` [if (exists existing)]
  //   refused: reads let existing, which does not compile; unsupported (outside the compiled fragment): JoinLookup at `CalculationNode{calc_id: id}`; graph/PlannedStep.calc_id dropped: calc_graph keeps no calc_id per step: the step's calculation node (stepCalcNode) is its calc_id (DP3)
  // StepBindsToCalculationNode | StepBindsToCalculationNode ensures 0.1: `step.calculation_node = existing` [if (exists existing)]
  //   refused: reads let existing, which does not compile; unsupported (outside the compiled fragment): JoinLookup at `CalculationNode{calc_id: id}`
  // StepBindsToCalculationNode | StepBindsToCalculationNode ensures 0.2: `step.memo_hit = true` [if (exists existing)]
  //   refused: reads let existing, which does not compile; unsupported (outside the compiled fragment): JoinLookup at `CalculationNode{calc_id: id}`; graph/PlannedStep.memo_hit dropped: calc_graph keeps memo hits as one global ghost (memoHit), not per step (DP3)
  // StepBindsToCalculationNode | StepBindsToCalculationNode ensures 0.3: `step.status = abandoned` [if (exists existing) and (existing.status = complete and not existing.reproducible)]
  //   refused: unsupported (outside the compiled fragment): allium parse artefact: an `else` is attached to an `if` at another indentation (dangling else; branch columns 12, 12, 8); reads let existing, which does not compile; unsupported (outside the compiled fragment): JoinLookup at `CalculationNode{calc_id: id}`
  // StepBindsToCalculationNode | StepBindsToCalculationNode ensures 0.4: `step.status = running` [if (exists existing) and not (existing.status = complete and not existing.reproducible) and (existing.status = complete and existing.payload?.tier = purged)]
  //   refused: unsupported (outside the compiled fragment): allium parse artefact: an `else` is attached to an `if` at another indentation (dangling else; branch columns 12, 12, 8); reads let existing, which does not compile; unsupported (outside the compiled fragment): JoinLookup at `CalculationNode{calc_id: id}`; unsupported (outside the compiled fragment): OptionalAccess at `existing.payload?.tier`
  // StepBindsToCalculationNode | StepBindsToCalculationNode ensures 0.5: `existing.payload.recomputing = true` [if (exists existing) and not (existing.status = complete and not existing.reproducible) and (existing.status = complete and existing.payload?.tier = purged) and (not existing.payload.recomputing)]
  //   refused: unsupported (outside the compiled fragment): allium parse artefact: an `else` is attached to an `if` at another indentation (dangling else; branch columns 12, 12, 8); unsupported (outside the compiled fragment): allium parse artefact: an `else` is attached to an `if` at another indentation (dangling else; branch columns 16, 12, 12, 12); reads let existing, which does not compile; unsupported (outside the compiled fragment): JoinLookup at `CalculationNode{calc_id: id}`; unsupported (outside the compiled fragment): OptionalAccess at `existing.payload?.tier`
  // StepBindsToCalculationNode | StepBindsToCalculationNode ensures 0.6: `existing.payload.recompute_attempts = 1` [if (exists existing) and not (existing.status = complete and not existing.reproducible) and (existing.status = complete and existing.payload?.tier = purged) and (not existing.payload.recomputing)]
  //   refused: unsupported (outside the compiled fragment): allium parse artefact: an `else` is attached to an `if` at another indentation (dangling else; branch columns 12, 12, 8); unsupported (outside the compiled fragment): allium parse artefact: an `else` is attached to an `if` at another indentation (dangling else; branch columns 16, 12, 12, 12); reads let existing, which does not compile; unsupported (outside the compiled fragment): JoinLookup at `CalculationNode{calc_id: id}`; unsupported (outside the compiled fragment): OptionalAccess at `existing.payload?.tier`
  // StepBindsToCalculationNode | StepBindsToCalculationNode ensures 0.7: `existing.payload.remat_key = exec/new_dispatch_key()` [if (exists existing) and not (existing.status = complete and not existing.reproducible) and (existing.status = complete and existing.payload?.tier = purged) and (not existing.payload.recomputing)]
  //   refused: unsupported (outside the compiled fragment): allium parse artefact: an `else` is attached to an `if` at another indentation (dangling else; branch columns 12, 12, 8); unsupported (outside the compiled fragment): allium parse artefact: an `else` is attached to an `if` at another indentation (dangling else; branch columns 16, 12, 12, 12); reads let existing, which does not compile; unsupported (outside the compiled fragment): JoinLookup at `CalculationNode{calc_id: id}`; unsupported (outside the compiled fragment): OptionalAccess at `existing.payload?.tier`
  // StepBindsToCalculationNode | StepBindsToCalculationNode ensures 0.8: `RematerialisationRequested(payload: existing.payload)` [if (exists existing) and not (existing.status = complete and not existing.reproducible) and (existing.status = complete and existing.payload?.tier = purged) and (not existing.payload.recomputing)]
  //   refused: trigger emission RematerialisationRequested: a trigger for spec 02c (rematerialisation), outside this mapping; unsupported (outside the compiled fragment): allium parse artefact: an `else` is attached to an `if` at another indentation (dangling else; branch columns 12, 12, 8); unsupported (outside the compiled fragment): allium parse artefact: an `else` is attached to an `if` at another indentation (dangling else; branch columns 16, 12, 12, 12)
  // StepBindsToCalculationNode | StepBindsToCalculationNode ensures 0.9: `step.status = done` [if (exists existing) and not (existing.status = complete and not existing.reproducible) and (existing.status = complete and existing.payload?.tier = purged) and not (not existing.payload.recomputing) and (existing.status = complete)]
  //   refused: unsupported (outside the compiled fragment): allium parse artefact: an `else` is attached to an `if` at another indentation (dangling else; branch columns 12, 12, 8); unsupported (outside the compiled fragment): allium parse artefact: an `else` is attached to an `if` at another indentation (dangling else; branch columns 16, 12, 12, 12); reads let existing, which does not compile; unsupported (outside the compiled fragment): JoinLookup at `CalculationNode{calc_id: id}`; unsupported (outside the compiled fragment): OptionalAccess at `existing.payload?.tier`
  // StepBindsToCalculationNode | StepBindsToCalculationNode ensures 0.10: `step.status = abandoned` [if (exists existing) and not (existing.status = complete and not existing.reproducible) and (existing.status = complete and existing.payload?.tier = purged) and not (not existing.payload.recomputing) and not (existing.status = complete) and (existing.status = failed)]
  //   refused: unsupported (outside the compiled fragment): allium parse artefact: an `else` is attached to an `if` at another indentation (dangling else; branch columns 12, 12, 8); unsupported (outside the compiled fragment): allium parse artefact: an `else` is attached to an `if` at another indentation (dangling else; branch columns 16, 12, 12, 12); reads let existing, which does not compile; unsupported (outside the compiled fragment): JoinLookup at `CalculationNode{calc_id: id}`; unsupported (outside the compiled fragment): OptionalAccess at `existing.payload?.tier`
  // StepBindsToCalculationNode | StepBindsToCalculationNode ensures 0.11: `step.status = running` [if (exists existing) and not (existing.status = complete and not existing.reproducible) and (existing.status = complete and existing.payload?.tier = purged) and not (not existing.payload.recomputing) and not (existing.status = complete) and not (existing.status = failed)]
  //   refused: unsupported (outside the compiled fragment): allium parse artefact: an `else` is attached to an `if` at another indentation (dangling else; branch columns 12, 12, 8); unsupported (outside the compiled fragment): allium parse artefact: an `else` is attached to an `if` at another indentation (dangling else; branch columns 16, 12, 12, 12); reads let existing, which does not compile; unsupported (outside the compiled fragment): JoinLookup at `CalculationNode{calc_id: id}`; unsupported (outside the compiled fragment): OptionalAccess at `existing.payload?.tier`
  // StepBindsToCalculationNode | StepBindsToCalculationNode ensures 0.12: `CalculationNode.created( calc_id: id, model: step.model, as_of: step.request.as_of, inputs: step.inputs, prerequisite_calculation_nodes: prerequisite_calculation_nodes(step.prerequisites), data_class: node_class_of(step), created_at: now, attempts: 0, dispatched_at: null, dispatch_key: null, status: pending, reproducible: true )` [if (exists existing) and not (existing.status = complete and not existing.reproducible) and not (existing.status = complete and existing.payload?.tier = purged)]
  //   refused: creation of graph/CalculationNode: bindNew creates it as NoCalcNode -> Pending at idOf(r, k); its calc_id (calc_id_of) is a black box, so the created object cannot be named (DP4); unsupported (outside the compiled fragment): allium parse artefact: an `else` is attached to an `if` at another indentation (dangling else; branch columns 12, 12, 8)
  // StepBindsToCalculationNode | StepBindsToCalculationNode ensures 0.13: `step.status = running` [if (exists existing) and not (existing.status = complete and not existing.reproducible) and not (existing.status = complete and existing.payload?.tier = purged)]
  //   refused: unsupported (outside the compiled fragment): allium parse artefact: an `else` is attached to an `if` at another indentation (dangling else; branch columns 12, 12, 8); reads let existing, which does not compile; unsupported (outside the compiled fragment): JoinLookup at `CalculationNode{calc_id: id}`; unsupported (outside the compiled fragment): OptionalAccess at `existing.payload?.tier`
  // StepBindsToCalculationNode | StepBindsToCalculationNode ensures 0.14: `step.calc_id = id` [if (exists existing) and not (existing.status = complete and not existing.reproducible) and not (existing.status = complete and existing.payload?.tier = purged)]
  //   refused: unsupported (outside the compiled fragment): allium parse artefact: an `else` is attached to an `if` at another indentation (dangling else; branch columns 12, 12, 8); reads let existing, which does not compile; unsupported (outside the compiled fragment): JoinLookup at `CalculationNode{calc_id: id}`; unsupported (outside the compiled fragment): OptionalAccess at `existing.payload?.tier`; graph/PlannedStep.calc_id dropped: calc_graph keeps no calc_id per step: the step's calculation node (stepCalcNode) is its calc_id (DP3)
  // StepBindsToCalculationNode | StepBindsToCalculationNode ensures 0.15: `step.calculation_node = calculation_node` [if (exists existing) and not (existing.status = complete and not existing.reproducible) and not (existing.status = complete and existing.payload?.tier = purged)]
  //   refused: unsupported (outside the compiled fragment): allium parse artefact: an `else` is attached to an `if` at another indentation (dangling else; branch columns 12, 12, 8); reads let existing, which does not compile; unsupported (outside the compiled fragment): JoinLookup at `CalculationNode{calc_id: id}`; unsupported (outside the compiled fragment): OptionalAccess at `existing.payload?.tier`; reads calculation_node, an entity created in the ensures (graph/CalculationNode)
  // StepBindsToCalculationNode | StepBindsToCalculationNode ensures 0.16: `step.memo_hit = false` [if (exists existing) and not (existing.status = complete and not existing.reproducible) and not (existing.status = complete and existing.payload?.tier = purged)]
  //   refused: unsupported (outside the compiled fragment): allium parse artefact: an `else` is attached to an `if` at another indentation (dangling else; branch columns 12, 12, 8); reads let existing, which does not compile; unsupported (outside the compiled fragment): JoinLookup at `CalculationNode{calc_id: id}`; unsupported (outside the compiled fragment): OptionalAccess at `existing.payload?.tier`; graph/PlannedStep.memo_hit dropped: calc_graph keeps memo hits as one global ghost (memoHit), not per step (DP3)
  // RequestFails | RequestFails requires 0: `request.status = open`
  val req_RequestFails_0 = not(inCtx_RequestFails) or (old_reqSt.get(p_request) == Open)
  // RequestFails | RequestFails ensures 0.0: `request.status = unfulfilled`
  val ens_RequestFails_0_0 = not(inCtx_RequestFails) or (reqSt.get(p_request) == Unfulfilled)
  // RequestFails | RequestFails ensures 0.1: `request.completed_at = now`
  //   skipped: graph/CalculationRequest.completed_at dropped: calc_graph has no time (DP3)
  // RequestFails | RequestFails ensures 0.2: `request.failure_reason = "calculation step abandoned"`
  //   skipped: graph/CalculationRequest.failure_reason dropped: calc_graph holds no failure reasons (DP3)
  // StepCompletesWithCalculationNode | StepCompletesWithCalculationNode requires 0: `step.status = running`
  val req_StepCompletesWithCalculationNode_0 = not(inCtx_StepCompletesWithCalculationNode) or (old_stepSt.get(p_step) == Running)
  // StepCompletesWithCalculationNode | StepCompletesWithCalculationNode requires 1: `not step.node_failed`
  val req_StepCompletesWithCalculationNode_1 = not(inCtx_StepCompletesWithCalculationNode) or not(((old_calcNodeSt.get(old_stepCalcNode.get(p_step)) == Failed) or not(old_reproducible.get(old_stepCalcNode.get(p_step)))))
  // StepCompletesWithCalculationNode | StepCompletesWithCalculationNode ensures 0.0: `step.status = done`
  val ens_StepCompletesWithCalculationNode_0_0 = not(inCtx_StepCompletesWithCalculationNode) or (stepSt.get(p_step) == Done)

  // Every bound action took a case.
  val bindingTotal = not(observed) or lastCase != "unmatched"
  val contractHolds = and {
    bindingTotal,
    req_StepBindsToCalculationNode_0,
    req_StepBindsToCalculationNode_1,
    req_RequestFails_0,
    ens_RequestFails_0_0,
    req_StepCompletesWithCalculationNode_0,
    req_StepCompletesWithCalculationNode_1,
    ens_StepCompletesWithCalculationNode_0_0,
  }

  // Witnesses: a binding case was taken.
  val fired_bindExisting__existing = observed and lastAction == "bindExisting" and lastCase == "existing"
  val fired_bindNew__new = observed and lastAction == "bindNew" and lastCase == "new"
  val fired_requestFail__fail = observed and lastAction == "requestFail" and lastCase == "fail"
  val fired_stepDone__done = observed and lastAction == "stepDone" and lastCase == "done"
}
