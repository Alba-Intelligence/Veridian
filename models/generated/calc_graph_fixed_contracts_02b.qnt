// GENERATED FROM ALLIUM: do not edit
// GENERATED from specs/calculation/02b-calculation-node-execution.allium and tools/contract_check/mappings/calc_graph_contracts_02b.json by tools/contract_check (contracts.exs); do not edit.
// Regenerate: elixir tools/contract_check/contracts.exs generate --mapping tools/contract_check/mappings/calc_graph_contracts_02b.json
// Rule contracts (spike S3a, D-127 ladder step 3): imports calc_graph_fixed unchanged, wraps every
// action of its step, records the old values of the mapped variables, the action, the binding case and
// the rule parameters, and checks the requires (old state) and ensures (old and new states) of the bound rules.
// Run: quint run <this file> --init obsInit --step obsStep --invariants contractHolds

module calc_graph_fixed_contracts_02b {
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
  var old_attempts: int -> int
  var old_resultHash: int -> int
  var old_calcNodeSt: int -> CalcNodeSt
  var p_calculation_node: int
  var p_result_hash: int

  action obsInit = all { init, observed' = false, lastAction' = "init", lastCase' = "init", old_attempts' = Map(), old_resultHash' = Map(), old_calcNodeSt' = Map(), p_calculation_node' = NO_CALC_NODE, p_result_hash' = NO_RESULT }

  // submit: no binding (no rule of specs/calculation/02b-calculation-node-execution.allium is bound to it)
  action obs_submit(r: int): bool = {
    val s3case = "unbound"
    all {
      submit(r),
      observed' = true,
      lastAction' = "submit",
      lastCase' = s3case,
      old_attempts' = attempts,
      old_resultHash' = resultHash,
      old_calcNodeSt' = calcNodeSt,
      p_calculation_node' = p_calculation_node,
      p_result_hash' = p_result_hash,
    }
  }

  // bindNew: no binding (no rule of specs/calculation/02b-calculation-node-execution.allium is bound to it)
  action obs_bindNew(r: int, k: int): bool = {
    val s3case = "unbound"
    all {
      bindNew(r, k),
      observed' = true,
      lastAction' = "bindNew",
      lastCase' = s3case,
      old_attempts' = attempts,
      old_resultHash' = resultHash,
      old_calcNodeSt' = calcNodeSt,
      p_calculation_node' = p_calculation_node,
      p_result_hash' = p_result_hash,
    }
  }

  // bindExisting: no binding (no rule of specs/calculation/02b-calculation-node-execution.allium is bound to it)
  action obs_bindExisting(r: int, k: int): bool = {
    val s3case = "unbound"
    all {
      bindExisting(r, k),
      observed' = true,
      lastAction' = "bindExisting",
      lastCase' = s3case,
      old_attempts' = attempts,
      old_resultHash' = resultHash,
      old_calcNodeSt' = calcNodeSt,
      p_calculation_node' = p_calculation_node,
      p_result_hash' = p_result_hash,
    }
  }

  // dispatch: dispatch -> DispatchCalculationNode
  action obs_dispatch(n: int): bool = {
    val s3case = if (true) "dispatch" else "unmatched"
    all {
      dispatch(n),
      observed' = true,
      lastAction' = "dispatch",
      lastCase' = s3case,
      old_attempts' = attempts,
      old_resultHash' = resultHash,
      old_calcNodeSt' = calcNodeSt,
      p_calculation_node' = if (s3case == "dispatch") n else p_calculation_node,
      p_result_hash' = p_result_hash,
    }
  }

  // succeed: succeed -> ComputationSucceeds
  action obs_succeed(n: int): bool = {
    val s3case = if (true) "succeed" else "unmatched"
    all {
      succeed(n),
      observed' = true,
      lastAction' = "succeed",
      lastCase' = s3case,
      old_attempts' = attempts,
      old_resultHash' = resultHash,
      old_calcNodeSt' = calcNodeSt,
      p_calculation_node' = if (s3case == "succeed") n else p_calculation_node,
      p_result_hash' = if (s3case == "succeed") computeResult(n) else p_result_hash,
    }
  }

  // crash: crash -> ComputationCrashes
  action obs_crash(n: int): bool = {
    val s3case = if (true) "crash" else "unmatched"
    all {
      crash(n),
      observed' = true,
      lastAction' = "crash",
      lastCase' = s3case,
      old_attempts' = attempts,
      old_resultHash' = resultHash,
      old_calcNodeSt' = calcNodeSt,
      p_calculation_node' = if (s3case == "crash") n else p_calculation_node,
      p_result_hash' = p_result_hash,
    }
  }

  // reject: reject -> ComputationRejects
  action obs_reject(n: int): bool = {
    val s3case = if (true) "reject" else "unmatched"
    all {
      reject(n),
      observed' = true,
      lastAction' = "reject",
      lastCase' = s3case,
      old_attempts' = attempts,
      old_resultHash' = resultHash,
      old_calcNodeSt' = calcNodeSt,
      p_calculation_node' = if (s3case == "reject") n else p_calculation_node,
      p_result_hash' = p_result_hash,
    }
  }

  // cool: no binding (no rule of specs/calculation/02b-calculation-node-execution.allium is bound to it)
  action obs_cool(n: int): bool = {
    val s3case = "unbound"
    all {
      cool(n),
      observed' = true,
      lastAction' = "cool",
      lastCase' = s3case,
      old_attempts' = attempts,
      old_resultHash' = resultHash,
      old_calcNodeSt' = calcNodeSt,
      p_calculation_node' = p_calculation_node,
      p_result_hash' = p_result_hash,
    }
  }

  // purge: no binding (no rule of specs/calculation/02b-calculation-node-execution.allium is bound to it)
  action obs_purge(n: int): bool = {
    val s3case = "unbound"
    all {
      purge(n),
      observed' = true,
      lastAction' = "purge",
      lastCase' = s3case,
      old_attempts' = attempts,
      old_resultHash' = resultHash,
      old_calcNodeSt' = calcNodeSt,
      p_calculation_node' = p_calculation_node,
      p_result_hash' = p_result_hash,
    }
  }

  // rematAnswer: no binding (no rule of specs/calculation/02b-calculation-node-execution.allium is bound to it)
  action obs_rematAnswer(n: int, same: bool): bool = {
    val s3case = "unbound"
    all {
      rematAnswer(n, same),
      observed' = true,
      lastAction' = "rematAnswer",
      lastCase' = s3case,
      old_attempts' = attempts,
      old_resultHash' = resultHash,
      old_calcNodeSt' = calcNodeSt,
      p_calculation_node' = p_calculation_node,
      p_result_hash' = p_result_hash,
    }
  }

  // rematCrash: no binding (no rule of specs/calculation/02b-calculation-node-execution.allium is bound to it)
  action obs_rematCrash(n: int): bool = {
    val s3case = "unbound"
    all {
      rematCrash(n),
      observed' = true,
      lastAction' = "rematCrash",
      lastCase' = s3case,
      old_attempts' = attempts,
      old_resultHash' = resultHash,
      old_calcNodeSt' = calcNodeSt,
      p_calculation_node' = p_calculation_node,
      p_result_hash' = p_result_hash,
    }
  }

  // rerun: no binding (no rule of specs/calculation/02b-calculation-node-execution.allium is bound to it)
  action obs_rerun(n: int): bool = {
    val s3case = "unbound"
    all {
      rerun(n),
      observed' = true,
      lastAction' = "rerun",
      lastCase' = s3case,
      old_attempts' = attempts,
      old_resultHash' = resultHash,
      old_calcNodeSt' = calcNodeSt,
      p_calculation_node' = p_calculation_node,
      p_result_hash' = p_result_hash,
    }
  }

  // stepDone: no binding (no rule of specs/calculation/02b-calculation-node-execution.allium is bound to it)
  action obs_stepDone(r: int, k: int): bool = {
    val s3case = "unbound"
    all {
      stepDone(r, k),
      observed' = true,
      lastAction' = "stepDone",
      lastCase' = s3case,
      old_attempts' = attempts,
      old_resultHash' = resultHash,
      old_calcNodeSt' = calcNodeSt,
      p_calculation_node' = p_calculation_node,
      p_result_hash' = p_result_hash,
    }
  }

  // stepAbandon: no binding (no rule of specs/calculation/02b-calculation-node-execution.allium is bound to it)
  action obs_stepAbandon(r: int, k: int): bool = {
    val s3case = "unbound"
    all {
      stepAbandon(r, k),
      observed' = true,
      lastAction' = "stepAbandon",
      lastCase' = s3case,
      old_attempts' = attempts,
      old_resultHash' = resultHash,
      old_calcNodeSt' = calcNodeSt,
      p_calculation_node' = p_calculation_node,
      p_result_hash' = p_result_hash,
    }
  }

  // requestFulfil: no binding (no rule of specs/calculation/02b-calculation-node-execution.allium is bound to it)
  action obs_requestFulfil(r: int): bool = {
    val s3case = "unbound"
    all {
      requestFulfil(r),
      observed' = true,
      lastAction' = "requestFulfil",
      lastCase' = s3case,
      old_attempts' = attempts,
      old_resultHash' = resultHash,
      old_calcNodeSt' = calcNodeSt,
      p_calculation_node' = p_calculation_node,
      p_result_hash' = p_result_hash,
    }
  }

  // requestFail: no binding (no rule of specs/calculation/02b-calculation-node-execution.allium is bound to it)
  action obs_requestFail(r: int): bool = {
    val s3case = "unbound"
    all {
      requestFail(r),
      observed' = true,
      lastAction' = "requestFail",
      lastCase' = s3case,
      old_attempts' = attempts,
      old_resultHash' = resultHash,
      old_calcNodeSt' = calcNodeSt,
      p_calculation_node' = p_calculation_node,
      p_result_hash' = p_result_hash,
    }
  }

  // cancel: no binding (no rule of specs/calculation/02b-calculation-node-execution.allium is bound to it)
  action obs_cancel(r: int): bool = {
    val s3case = "unbound"
    all {
      cancel(r),
      observed' = true,
      lastAction' = "cancel",
      lastCase' = s3case,
      old_attempts' = attempts,
      old_resultHash' = resultHash,
      old_calcNodeSt' = calcNodeSt,
      p_calculation_node' = p_calculation_node,
      p_result_hash' = p_result_hash,
    }
  }

  // stepCancel: no binding (no rule of specs/calculation/02b-calculation-node-execution.allium is bound to it)
  action obs_stepCancel(r: int, k: int): bool = {
    val s3case = "unbound"
    all {
      stepCancel(r, k),
      observed' = true,
      lastAction' = "stepCancel",
      lastCase' = s3case,
      old_attempts' = attempts,
      old_resultHash' = resultHash,
      old_calcNodeSt' = calcNodeSt,
      p_calculation_node' = p_calculation_node,
      p_result_hash' = p_result_hash,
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
  // ComputationCrashes
  val inCtx_ComputationCrashes = observed and ((lastAction == "crash" and lastCase == "crash"))
  // DispatchCalculationNode
  val inCtx_DispatchCalculationNode = observed and ((lastAction == "dispatch" and lastCase == "dispatch"))
  // ComputationRejects
  val inCtx_ComputationRejects = observed and ((lastAction == "reject" and lastCase == "reject"))
  // ComputationSucceeds
  val inCtx_ComputationSucceeds = observed and ((lastAction == "succeed" and lastCase == "succeed"))

  // Clauses: requires over the old state; ensures: new == f(old), guards over the state before the rule (guard_state pre).
  // ComputationCrashes | ComputationCrashes requires 0: `calculation_node.status = computing`
  val req_ComputationCrashes_0 = not(inCtx_ComputationCrashes) or (old_calcNodeSt.get(p_calculation_node) == Computing)
  // ComputationCrashes | ComputationCrashes requires 1: `key = calculation_node.dispatch_key`
  //   skipped: trigger parameter key is not modelled: calc_graph has no fencing keys: D-104 is modelled in calc_store_fence; graph/CalculationNode.dispatch_key dropped: calc_graph has no fencing keys: D-104 is modelled in calc_store_fence (DP3)
  // ComputationCrashes | ComputationCrashes ensures 0.0: `calculation_node.dispatch_key = next_key`
  //   skipped: graph/CalculationNode.dispatch_key dropped: calc_graph has no fencing keys: D-104 is modelled in calc_store_fence (DP3)
  // ComputationCrashes | ComputationCrashes ensures 0.1: `a.outcome = crashed` [if (a.outcome = running)]
  //   skipped: graph/CalculationNode.attempt_log dropped: calc_graph does not model attempt records (model header: attempt records not modelled) (DP3)
  // ComputationCrashes | ComputationCrashes ensures 0.2: `a.ended_at = now` [if (a.outcome = running)]
  //   skipped: graph/CalculationNode.attempt_log dropped: calc_graph does not model attempt records (model header: attempt records not modelled) (DP3)
  // ComputationCrashes | ComputationCrashes ensures 0.3: `a.reason = reason` [if (a.outcome = running)]
  //   skipped: graph/CalculationNode.attempt_log dropped: calc_graph does not model attempt records (model header: attempt records not modelled) (DP3)
  // ComputationCrashes | ComputationCrashes ensures 0.4: `a.log_excerpt = bounded(log_excerpt, insp/config.max_log_excerpt)` [if (a.outcome = running)]
  //   skipped: graph/CalculationNode.attempt_log dropped: calc_graph does not model attempt records (model header: attempt records not modelled) (DP3)
  // ComputationCrashes | ComputationCrashes ensures 0.5: `calculation_node.status = pending` [if (calculation_node.attempts < graph/config.max_attempts)]
  val ens_ComputationCrashes_0_5 = not(inCtx_ComputationCrashes) or ((old_attempts.get(p_calculation_node) < MAX_ATTEMPTS) implies (calcNodeSt.get(p_calculation_node) == Pending))
  // ComputationCrashes | ComputationCrashes ensures 0.6: `calculation_node.dispatched_at = null` [if (calculation_node.attempts < graph/config.max_attempts)]
  //   skipped: graph/CalculationNode.dispatched_at dropped: calc_graph has no time (model header: wall-clock time not modelled) (DP3)
  // ComputationCrashes | ComputationCrashes ensures 0.7: `calculation_node.status = failed` [if not (calculation_node.attempts < graph/config.max_attempts)]
  val ens_ComputationCrashes_0_7 = not(inCtx_ComputationCrashes) or (not((old_attempts.get(p_calculation_node) < MAX_ATTEMPTS)) implies (calcNodeSt.get(p_calculation_node) == Failed))
  // ComputationCrashes | ComputationCrashes ensures 0.8: `calculation_node.failure_reason = reason` [if not (calculation_node.attempts < graph/config.max_attempts)]
  //   skipped: graph/CalculationNode.failure_reason dropped: calc_graph holds no failure reasons (DP3)
  // ComputationCrashes | ComputationCrashes ensures 0.9: `calculation_node.failed_at = now` [if not (calculation_node.attempts < graph/config.max_attempts)]
  //   skipped: graph/CalculationNode.failed_at dropped: calc_graph has no time (DP3)
  // ComputationCrashes | ComputationCrashes ensures 0.10: `calculation_node.dispatched_at = null` [if not (calculation_node.attempts < graph/config.max_attempts)]
  //   skipped: graph/CalculationNode.dispatched_at dropped: calc_graph has no time (model header: wall-clock time not modelled) (DP3)
  // DispatchCalculationNode | DispatchCalculationNode requires 0: `calculation_node.attempts < graph/config.max_attempts`
  val req_DispatchCalculationNode_0 = not(inCtx_DispatchCalculationNode) or (old_attempts.get(p_calculation_node) < MAX_ATTEMPTS)
  // DispatchCalculationNode | DispatchCalculationNode requires 1: `calculation_node.attempts > 0 or disp/work_queue_has_room()`
  //   skipped: black box disp/work_queue_has_room (DP4: not compiled)
  // DispatchCalculationNode | DispatchCalculationNode ensures 0.0: `calculation_node.status = computing`
  val ens_DispatchCalculationNode_0_0 = not(inCtx_DispatchCalculationNode) or (calcNodeSt.get(p_calculation_node) == Computing)
  // DispatchCalculationNode | DispatchCalculationNode ensures 0.1: `calculation_node.attempts = calculation_node.attempts + 1`
  val ens_DispatchCalculationNode_0_1 = not(inCtx_DispatchCalculationNode) or (attempts.get(p_calculation_node) == (old_attempts.get(p_calculation_node) + 1))
  // DispatchCalculationNode | DispatchCalculationNode ensures 0.2: `calculation_node.dispatch_key = new_dispatch_key()` [if (calculation_node.dispatch_key = null)]
  //   skipped: graph/CalculationNode.dispatch_key dropped: calc_graph has no fencing keys: D-104 is modelled in calc_store_fence (DP3)
  // DispatchCalculationNode | DispatchCalculationNode ensures 0.3: `ComputationDispatched(calculation_node: calculation_node)`
  //   skipped: trigger emission ComputationDispatched: a trigger for the worker protocol (07), which calc_graph does not model
  // ComputationRejects | ComputationRejects requires 0: `calculation_node.status = computing`
  val req_ComputationRejects_0 = not(inCtx_ComputationRejects) or (old_calcNodeSt.get(p_calculation_node) == Computing)
  // ComputationRejects | ComputationRejects requires 1: `key = calculation_node.dispatch_key`
  //   skipped: trigger parameter key is not modelled: calc_graph has no fencing keys: D-104 is modelled in calc_store_fence; graph/CalculationNode.dispatch_key dropped: calc_graph has no fencing keys: D-104 is modelled in calc_store_fence (DP3)
  // ComputationRejects | ComputationRejects ensures 0.0: `a.outcome = rejected` [if (a.outcome = running)]
  //   skipped: graph/CalculationNode.attempt_log dropped: calc_graph does not model attempt records (model header: attempt records not modelled) (DP3)
  // ComputationRejects | ComputationRejects ensures 0.1: `a.ended_at = now` [if (a.outcome = running)]
  //   skipped: graph/CalculationNode.attempt_log dropped: calc_graph does not model attempt records (model header: attempt records not modelled) (DP3)
  // ComputationRejects | ComputationRejects ensures 0.2: `a.reason = reason` [if (a.outcome = running)]
  //   skipped: graph/CalculationNode.attempt_log dropped: calc_graph does not model attempt records (model header: attempt records not modelled) (DP3)
  // ComputationRejects | ComputationRejects ensures 0.3: `a.log_excerpt = bounded(log_excerpt, insp/config.max_log_excerpt)` [if (a.outcome = running)]
  //   skipped: graph/CalculationNode.attempt_log dropped: calc_graph does not model attempt records (model header: attempt records not modelled) (DP3)
  // ComputationRejects | ComputationRejects ensures 0.4: `calculation_node.status = failed`
  val ens_ComputationRejects_0_4 = not(inCtx_ComputationRejects) or (calcNodeSt.get(p_calculation_node) == Failed)
  // ComputationRejects | ComputationRejects ensures 0.5: `calculation_node.failure_reason = reason`
  //   skipped: graph/CalculationNode.failure_reason dropped: calc_graph holds no failure reasons (DP3)
  // ComputationRejects | ComputationRejects ensures 0.6: `calculation_node.failed_at = now`
  //   skipped: graph/CalculationNode.failed_at dropped: calc_graph has no time (DP3)
  // ComputationRejects | ComputationRejects ensures 0.7: `calculation_node.dispatched_at = null`
  //   skipped: graph/CalculationNode.dispatched_at dropped: calc_graph has no time (model header: wall-clock time not modelled) (DP3)
  // ComputationSucceeds | ComputationSucceeds requires 0: `calculation_node.status = computing`
  val req_ComputationSucceeds_0 = not(inCtx_ComputationSucceeds) or (old_calcNodeSt.get(p_calculation_node) == Computing)
  // ComputationSucceeds | ComputationSucceeds requires 1: `key = calculation_node.dispatch_key`
  //   skipped: trigger parameter key is not modelled: calc_graph has no fencing keys: D-104 is modelled in calc_store_fence; graph/CalculationNode.dispatch_key dropped: calc_graph has no fencing keys: D-104 is modelled in calc_store_fence (DP3)
  // ComputationSucceeds | ComputationSucceeds ensures 0.0: `calculation_node.status = complete`
  val ens_ComputationSucceeds_0_0 = not(inCtx_ComputationSucceeds) or (calcNodeSt.get(p_calculation_node) == Complete)
  // ComputationSucceeds | ComputationSucceeds ensures 0.1: `calculation_node.result_hash = result_hash`
  val ens_ComputationSucceeds_0_1 = not(inCtx_ComputationSucceeds) or (resultHash.get(p_calculation_node) == p_result_hash)
  // ComputationSucceeds | ComputationSucceeds ensures 0.2: `calculation_node.completed_at = now`
  //   skipped: graph/CalculationNode.completed_at dropped: calc_graph has no time (DP3)
  // ComputationSucceeds | ComputationSucceeds ensures 0.3: `calculation_node.dispatched_at = null`
  //   skipped: graph/CalculationNode.dispatched_at dropped: calc_graph has no time (model header: wall-clock time not modelled) (DP3)
  // ComputationSucceeds | ComputationSucceeds ensures 0.4: `a.outcome = succeeded` [if (a.outcome = running)]
  //   skipped: graph/CalculationNode.attempt_log dropped: calc_graph does not model attempt records (model header: attempt records not modelled) (DP3)
  // ComputationSucceeds | ComputationSucceeds ensures 0.5: `a.ended_at = now` [if (a.outcome = running)]
  //   skipped: graph/CalculationNode.attempt_log dropped: calc_graph does not model attempt records (model header: attempt records not modelled) (DP3)
  // ComputationSucceeds | ComputationSucceeds ensures 0.6: `a.result_hash = result_hash` [if (a.outcome = running)]
  //   skipped: graph/CalculationNode.attempt_log dropped: calc_graph does not model attempt records (model header: attempt records not modelled) (DP3)
  // ComputationSucceeds | ComputationSucceeds ensures 0.7: `calculation_node.computed_by = a` [if (a.outcome = running)]
  //   skipped: graph/CalculationNode.attempt_log dropped: calc_graph does not model attempt records (model header: attempt records not modelled) (DP3); graph/CalculationNode.computed_by dropped: calc_graph does not model attempt records (DP3)
  // ComputationSucceeds | ComputationSucceeds ensures 0.8: `ret/ResultPayload.created(calculation_node: calculation_node, tier: hot, tier_since: now, result_ref: result_ref, recomputing: false, recompute_attempts: 0, recompute_started_at: null)`
  //   skipped: creation of ret/ResultPayload: calc_graph holds the payload as its tier (Hot on success), not as a record; the creation is not checked in S3a

  // Every bound action took a case.
  val bindingTotal = not(observed) or lastCase != "unmatched"
  val contractHolds = and {
    bindingTotal,
    req_ComputationCrashes_0,
    ens_ComputationCrashes_0_5,
    ens_ComputationCrashes_0_7,
    req_DispatchCalculationNode_0,
    ens_DispatchCalculationNode_0_0,
    ens_DispatchCalculationNode_0_1,
    req_ComputationRejects_0,
    ens_ComputationRejects_0_4,
    req_ComputationSucceeds_0,
    ens_ComputationSucceeds_0_0,
    ens_ComputationSucceeds_0_1,
  }

  // Witnesses: a binding case was taken.
  val fired_crash__crash = observed and lastAction == "crash" and lastCase == "crash"
  val fired_dispatch__dispatch = observed and lastAction == "dispatch" and lastCase == "dispatch"
  val fired_reject__reject = observed and lastAction == "reject" and lastCase == "reject"
  val fired_succeed__succeed = observed and lastAction == "succeed" and lastCase == "succeed"
}
