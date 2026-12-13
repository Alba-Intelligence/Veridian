// GENERATED FROM ALLIUM: do not edit
// GENERATED from specs/calculation/02b-calculation-node-execution.allium and tools/contract_check/mappings/calc_store_fence_contracts_02b.json by tools/contract_check (contracts.exs); do not edit.
// Regenerate: elixir tools/contract_check/contracts.exs generate --mapping tools/contract_check/mappings/calc_store_fence_contracts_02b.json
// Rule contracts (spike S3a, D-127 ladder step 3): imports calc_store_fence unchanged, wraps every
// action of its step, records the old values of the mapped variables, the action, the binding case and
// the rule parameters, and checks the requires (old state) and ensures (old and new states) of the bound rules.
// Run: quint run <this file> --init obsInit --step obsStep --invariants contractHolds

module calc_store_fence_contracts_02b {
  import calc_store_fence_model(MUTANT = "none").* from "../compute/calc_store_fence"

  // A rule parameter before any bound action (D-121: a named none).
  pure val S3_NO_PARAM = -1

  // Mapping definitions (trusted base, from tools/contract_check/mappings/calc_store_fence_contracts_02b.json):
  // The write workerExits(w, n, r) evaluates (its local val wr): a pending count of the same work item is reused.
  def s3ExitWrite(n: int): Write = if (pend.filter(x => x.kind == "count" and x.calcNode == n and x.key == tkey.get(n)).size() == 0) { kind: "count", calcNode: n, key: tkey.get(n), next: nextKey } else pend.filter(x => x.kind == "count" and x.calcNode == n and x.key == tkey.get(n)).getOnlyElement()

  // Ghosts: the step's action and binding case, the old values of the mapped variables, the rule parameters.
  var observed: bool
  var lastAction: str
  var lastCase: str
  var old_attempts: int -> int
  var old_key: int -> int
  var old_status: int -> CalcStoreSt
  var p_calculation_node: int
  var p_key: int
  var p_next_key: int

  action obsInit = all { init, observed' = false, lastAction' = "init", lastCase' = "init", old_attempts' = Map(), old_key' = Map(), old_status' = Map(), p_calculation_node' = NO_CALC_NODE, p_key' = NO_KEY, p_next_key' = NO_KEY }

  // release: not committed -> no rule (the write did not commit: the calculation store does not change, no rule fires); release applied -> DispatchCalculationNode; release not applied -> no rule (a replayed or stale release changes nothing (D-104); 02b has no rule for it (see HeldBackCalculationNodeDispatched's comment))
  action obs_release(n: int, r: Reply): bool = {
    val s3R = r
    val s3W = { kind: "release", calcNode: n, key: nextKey, next: NO_KEY }
    val s3case = if (s3R == LostUncommitted) "not committed" else if (s3W.kind == "release" and answerOf(s3W) == Applied) "release applied" else if (s3W.kind == "release") "release not applied" else "unmatched"
    all {
      release(n, r),
      observed' = true,
      lastAction' = "release",
      lastCase' = s3case,
      old_attempts' = attempts,
      old_key' = key,
      old_status' = status,
      p_calculation_node' = if (s3case == "release applied") s3W.calcNode else p_calculation_node,
      p_key' = p_key,
      p_next_key' = p_next_key,
    }
  }

  // take: no binding (no rule of specs/calculation/02b-calculation-node-execution.allium is bound to it)
  action obs_take(w: str, n: int): bool = {
    val s3case = "unbound"
    all {
      take(w, n),
      observed' = true,
      lastAction' = "take",
      lastCase' = s3case,
      old_attempts' = attempts,
      old_key' = key,
      old_status' = status,
      p_calculation_node' = p_calculation_node,
      p_key' = p_key,
      p_next_key' = p_next_key,
    }
  }

  // workerExits: not committed -> no rule (the write did not commit: the calculation store does not change, no rule fires); count applied, retried -> ComputationCrashes then DispatchCalculationNode; count applied, failed -> ComputationCrashes; count not applied -> CrashWriteNotCurrent
  action obs_workerExits(w: str, n: int, r: Reply): bool = {
    val s3R = r
    val s3W = s3ExitWrite(n)
    val s3case = if (s3R == LostUncommitted) "not committed" else if (s3W.kind == "count" and answerOf(s3W) == Applied and attempts.get(s3W.calcNode) < MAX_ATTEMPTS) "count applied, retried" else if (s3W.kind == "count" and answerOf(s3W) == Applied) "count applied, failed" else if (s3W.kind == "count") "count not applied" else "unmatched"
    all {
      workerExits(w, n, r),
      observed' = true,
      lastAction' = "workerExits",
      lastCase' = s3case,
      old_attempts' = attempts,
      old_key' = key,
      old_status' = status,
      p_calculation_node' = if (s3case == "count applied, retried") s3W.calcNode else if (s3case == "count applied, failed") s3W.calcNode else if (s3case == "count not applied") s3W.calcNode else p_calculation_node,
      p_key' = if (s3case == "count applied, retried") s3W.key else if (s3case == "count applied, failed") s3W.key else if (s3case == "count not applied") s3W.key else p_key,
      p_next_key' = if (s3case == "count applied, retried") s3W.next else if (s3case == "count applied, failed") s3W.next else if (s3case == "count not applied") s3W.next else p_next_key,
    }
  }

  // reportedWorkerExits: no binding (no rule of specs/calculation/02b-calculation-node-execution.allium is bound to it)
  action obs_reportedWorkerExits(w: str, n: int): bool = {
    val s3case = "unbound"
    all {
      reportedWorkerExits(w, n),
      observed' = true,
      lastAction' = "reportedWorkerExits",
      lastCase' = s3case,
      old_attempts' = attempts,
      old_key' = key,
      old_status' = status,
      p_calculation_node' = p_calculation_node,
      p_key' = p_key,
      p_next_key' = p_next_key,
    }
  }

  // timeout: not committed -> no rule (the write did not commit: the calculation store does not change, no rule fires); count applied, retried -> ComputationCrashes then DispatchCalculationNode; count applied, failed -> ComputationCrashes; count not applied -> CrashWriteNotCurrent
  action obs_timeout(w: str, n: int, r: Reply): bool = {
    val s3R = r
    val s3W = { kind: "count", calcNode: n, key: tkey.get(n), next: nextKey }
    val s3case = if (s3R == LostUncommitted) "not committed" else if (s3W.kind == "count" and answerOf(s3W) == Applied and attempts.get(s3W.calcNode) < MAX_ATTEMPTS) "count applied, retried" else if (s3W.kind == "count" and answerOf(s3W) == Applied) "count applied, failed" else if (s3W.kind == "count") "count not applied" else "unmatched"
    all {
      timeout(w, n, r),
      observed' = true,
      lastAction' = "timeout",
      lastCase' = s3case,
      old_attempts' = attempts,
      old_key' = key,
      old_status' = status,
      p_calculation_node' = if (s3case == "count applied, retried") s3W.calcNode else if (s3case == "count applied, failed") s3W.calcNode else if (s3case == "count not applied") s3W.calcNode else p_calculation_node,
      p_key' = if (s3case == "count applied, retried") s3W.key else if (s3case == "count applied, failed") s3W.key else if (s3case == "count not applied") s3W.key else p_key,
      p_next_key' = if (s3case == "count applied, retried") s3W.next else if (s3case == "count applied, failed") s3W.next else if (s3case == "count not applied") s3W.next else p_next_key,
    }
  }

  // report: not committed -> no rule (the write did not commit: the calculation store does not change, no rule fires); commit applied -> ComputationSucceeds; commit not applied -> no rule (a stale or replayed commit changes nothing in the calculation store; 07d BundleCommitted discards it (no rule of 02b))
  action obs_report(w: str, n: int, r: Reply): bool = {
    val s3R = r
    val s3W = { kind: "commit", calcNode: n, key: tkey.get(n), next: 0 }
    val s3case = if (s3R == LostUncommitted) "not committed" else if (s3W.kind == "commit" and answerOf(s3W) == Applied) "commit applied" else if (s3W.kind == "commit") "commit not applied" else "unmatched"
    all {
      report(w, n, r),
      observed' = true,
      lastAction' = "report",
      lastCase' = s3case,
      old_attempts' = attempts,
      old_key' = key,
      old_status' = status,
      p_calculation_node' = if (s3case == "commit applied") s3W.calcNode else p_calculation_node,
      p_key' = if (s3case == "commit applied") s3W.key else p_key,
      p_next_key' = p_next_key,
    }
  }

  // retry: not committed -> no rule (the write did not commit: the calculation store does not change, no rule fires); release applied -> DispatchCalculationNode; release not applied -> no rule (a replayed or stale release changes nothing (D-104); 02b has no rule for it (see HeldBackCalculationNodeDispatched's comment)); count applied, retried -> ComputationCrashes then DispatchCalculationNode; count applied, failed -> ComputationCrashes; count not applied -> CrashWriteNotCurrent; commit applied -> ComputationSucceeds; commit not applied -> no rule (a stale or replayed commit changes nothing in the calculation store; 07d BundleCommitted discards it (no rule of 02b))
  action obs_retry(wr: Write, r: Reply): bool = {
    val s3R = r
    val s3W = wr
    val s3case = if (s3R == LostUncommitted) "not committed" else if (s3W.kind == "release" and answerOf(s3W) == Applied) "release applied" else if (s3W.kind == "release") "release not applied" else if (s3W.kind == "count" and answerOf(s3W) == Applied and attempts.get(s3W.calcNode) < MAX_ATTEMPTS) "count applied, retried" else if (s3W.kind == "count" and answerOf(s3W) == Applied) "count applied, failed" else if (s3W.kind == "count") "count not applied" else if (s3W.kind == "commit" and answerOf(s3W) == Applied) "commit applied" else if (s3W.kind == "commit") "commit not applied" else "unmatched"
    all {
      retry(wr, r),
      observed' = true,
      lastAction' = "retry",
      lastCase' = s3case,
      old_attempts' = attempts,
      old_key' = key,
      old_status' = status,
      p_calculation_node' = if (s3case == "release applied") s3W.calcNode else if (s3case == "count applied, retried") s3W.calcNode else if (s3case == "count applied, failed") s3W.calcNode else if (s3case == "count not applied") s3W.calcNode else if (s3case == "commit applied") s3W.calcNode else p_calculation_node,
      p_key' = if (s3case == "count applied, retried") s3W.key else if (s3case == "count applied, failed") s3W.key else if (s3case == "count not applied") s3W.key else if (s3case == "commit applied") s3W.key else p_key,
      p_next_key' = if (s3case == "count applied, retried") s3W.next else if (s3case == "count applied, failed") s3W.next else if (s3case == "count not applied") s3W.next else p_next_key,
    }
  }

  // respawn: no binding (no rule of specs/calculation/02b-calculation-node-execution.allium is bound to it)
  action obs_respawn(w: str): bool = {
    val s3case = "unbound"
    all {
      respawn(w),
      observed' = true,
      lastAction' = "respawn",
      lastCase' = s3case,
      old_attempts' = attempts,
      old_key' = key,
      old_status' = status,
      p_calculation_node' = p_calculation_node,
      p_key' = p_key,
      p_next_key' = p_next_key,
    }
  }

  // cpRestart: no binding (no rule of specs/calculation/02b-calculation-node-execution.allium is bound to it)
  action obs_cpRestart = {
    val s3case = "unbound"
    all {
      cpRestart,
      observed' = true,
      lastAction' = "cpRestart",
      lastCase' = s3case,
      old_attempts' = attempts,
      old_key' = key,
      old_status' = status,
      p_calculation_node' = p_calculation_node,
      p_key' = p_key,
      p_next_key' = p_next_key,
    }
  }

  action obsStep = {
    nondet w = WORKERS.oneOf()
    nondet n = CALC_NODES.oneOf()
    nondet r = Set(Ok, LostCommitted, LostUncommitted).oneOf()
    nondet wr = pend.union(Set(NOWRITE)).oneOf()
    any {
      obs_release(n, r),
      obs_take(w, n),
      obs_workerExits(w, n, r),
      obs_reportedWorkerExits(w, n),
      obs_timeout(w, n, r),
      obs_report(w, n, r),
      obs_retry(wr, r),
      obs_respawn(w),
      obs_cpRestart,
    }
  }

  // Binding contexts: the rule or rule sequence an action implements in a case.
  // DispatchCalculationNode
  val inCtx_DispatchCalculationNode = observed and ((lastAction == "release" and lastCase == "release applied") or (lastAction == "retry" and lastCase == "release applied"))
  // ComputationSucceeds
  val inCtx_ComputationSucceeds = observed and ((lastAction == "report" and lastCase == "commit applied") or (lastAction == "retry" and lastCase == "commit applied"))
  // ComputationCrashes then DispatchCalculationNode
  val inCtx_ComputationCrashes_then_DispatchCalculationNode = observed and ((lastAction == "retry" and lastCase == "count applied, retried") or (lastAction == "timeout" and lastCase == "count applied, retried") or (lastAction == "workerExits" and lastCase == "count applied, retried"))
  // ComputationCrashes
  val inCtx_ComputationCrashes = observed and ((lastAction == "retry" and lastCase == "count applied, failed") or (lastAction == "timeout" and lastCase == "count applied, failed") or (lastAction == "workerExits" and lastCase == "count applied, failed"))
  // CrashWriteNotCurrent
  val inCtx_CrashWriteNotCurrent = observed and ((lastAction == "retry" and lastCase == "count not applied") or (lastAction == "timeout" and lastCase == "count not applied") or (lastAction == "workerExits" and lastCase == "count not applied"))

  // Clauses: requires over the old state; ensures: new == f(old), guards over the state before the rule (guard_state pre).
  // DispatchCalculationNode | DispatchCalculationNode requires 0: `calculation_node.attempts < graph/config.max_attempts`
  val req_DispatchCalculationNode_0 = not(inCtx_DispatchCalculationNode) or (old_attempts.get(p_calculation_node) < MAX_ATTEMPTS)
  // DispatchCalculationNode | DispatchCalculationNode requires 1: `calculation_node.attempts > 0 or disp/work_queue_has_room()`
  //   skipped: black box disp/work_queue_has_room (DP4: not compiled)
  // DispatchCalculationNode | DispatchCalculationNode ensures 0.0: `calculation_node.status = computing`
  val ens_DispatchCalculationNode_0_0 = not(inCtx_DispatchCalculationNode) or (status.get(p_calculation_node) == LComputing)
  // DispatchCalculationNode | DispatchCalculationNode ensures 0.1: `calculation_node.attempts = calculation_node.attempts + 1`
  val ens_DispatchCalculationNode_0_1 = not(inCtx_DispatchCalculationNode) or (attempts.get(p_calculation_node) == (old_attempts.get(p_calculation_node) + 1))
  // DispatchCalculationNode | DispatchCalculationNode ensures 0.2: `calculation_node.dispatch_key = new_dispatch_key()` [if (calculation_node.dispatch_key = null)]
  //   skipped: black box new_dispatch_key (DP4: not compiled)
  // DispatchCalculationNode | DispatchCalculationNode ensures 0.3: `ComputationDispatched(calculation_node: calculation_node)`
  //   skipped: trigger emission ComputationDispatched: a trigger for the worker protocol (07): the queued work item (phase), not checked in S3a
  // ComputationSucceeds | ComputationSucceeds requires 0: `calculation_node.status = computing`
  val req_ComputationSucceeds_0 = not(inCtx_ComputationSucceeds) or (old_status.get(p_calculation_node) == LComputing)
  // ComputationSucceeds | ComputationSucceeds requires 1: `key = calculation_node.dispatch_key`
  val req_ComputationSucceeds_1 = not(inCtx_ComputationSucceeds) or (p_key == old_key.get(p_calculation_node))
  // ComputationSucceeds | ComputationSucceeds ensures 0.0: `calculation_node.status = complete`
  val ens_ComputationSucceeds_0_0 = not(inCtx_ComputationSucceeds) or (status.get(p_calculation_node) == LComplete)
  // ComputationSucceeds | ComputationSucceeds ensures 0.1: `calculation_node.result_hash = result_hash`
  //   skipped: graph/CalculationNode.result_hash dropped: calc_store_fence holds no results (DP3)
  // ComputationSucceeds | ComputationSucceeds ensures 0.2: `calculation_node.completed_at = now`
  //   skipped: graph/CalculationNode.completed_at dropped: calc_store_fence has no time (DP3)
  // ComputationSucceeds | ComputationSucceeds ensures 0.3: `calculation_node.dispatched_at = null`
  //   skipped: graph/CalculationNode.dispatched_at dropped: calc_store_fence has no time (model header: time and the persisted start not modelled) (DP3)
  // ComputationSucceeds | ComputationSucceeds ensures 0.4: `a.outcome = succeeded` [if (a.outcome = running)]
  //   skipped: graph/CalculationNode.attempt_log dropped: calc_store_fence does not model attempt records (DP3)
  // ComputationSucceeds | ComputationSucceeds ensures 0.5: `a.ended_at = now` [if (a.outcome = running)]
  //   skipped: graph/CalculationNode.attempt_log dropped: calc_store_fence does not model attempt records (DP3)
  // ComputationSucceeds | ComputationSucceeds ensures 0.6: `a.result_hash = result_hash` [if (a.outcome = running)]
  //   skipped: graph/CalculationNode.attempt_log dropped: calc_store_fence does not model attempt records (DP3)
  // ComputationSucceeds | ComputationSucceeds ensures 0.7: `calculation_node.computed_by = a` [if (a.outcome = running)]
  //   skipped: graph/CalculationNode.attempt_log dropped: calc_store_fence does not model attempt records (DP3); graph/CalculationNode.computed_by dropped: calc_store_fence does not model attempt records (DP3)
  // ComputationSucceeds | ComputationSucceeds ensures 0.8: `ret/ResultPayload.created(calculation_node: calculation_node, tier: hot, tier_since: now, result_ref: result_ref, recomputing: false, recompute_attempts: 0, recompute_started_at: null)`
  //   skipped: creation of ret/ResultPayload: calc_store_fence holds no results or payloads
  // ComputationCrashes then DispatchCalculationNode | ComputationCrashes requires 0: `calculation_node.status = computing`
  val req_ComputationCrashes_then_DispatchCalculationNode__ComputationCrashes_0 = not(inCtx_ComputationCrashes_then_DispatchCalculationNode) or (old_status.get(p_calculation_node) == LComputing)
  // ComputationCrashes then DispatchCalculationNode | ComputationCrashes requires 1: `key = calculation_node.dispatch_key`
  val req_ComputationCrashes_then_DispatchCalculationNode__ComputationCrashes_1 = not(inCtx_ComputationCrashes_then_DispatchCalculationNode) or (p_key == old_key.get(p_calculation_node))
  // ComputationCrashes then DispatchCalculationNode | ComputationCrashes ensures 0.0: `calculation_node.dispatch_key = next_key`
  val ens_ComputationCrashes_then_DispatchCalculationNode__ComputationCrashes_0_0 = not(inCtx_ComputationCrashes_then_DispatchCalculationNode) or (not((p_next_key == NO_KEY)) implies (key.get(p_calculation_node) == p_next_key))
  // ComputationCrashes then DispatchCalculationNode | ComputationCrashes ensures 0.1: `a.outcome = crashed` [if (a.outcome = running)]
  //   skipped: graph/CalculationNode.attempt_log dropped: calc_store_fence does not model attempt records (DP3)
  // ComputationCrashes then DispatchCalculationNode | ComputationCrashes ensures 0.2: `a.ended_at = now` [if (a.outcome = running)]
  //   skipped: graph/CalculationNode.attempt_log dropped: calc_store_fence does not model attempt records (DP3)
  // ComputationCrashes then DispatchCalculationNode | ComputationCrashes ensures 0.3: `a.reason = reason` [if (a.outcome = running)]
  //   skipped: graph/CalculationNode.attempt_log dropped: calc_store_fence does not model attempt records (DP3)
  // ComputationCrashes then DispatchCalculationNode | ComputationCrashes ensures 0.4: `a.log_excerpt = bounded(log_excerpt, insp/config.max_log_excerpt)` [if (a.outcome = running)]
  //   skipped: graph/CalculationNode.attempt_log dropped: calc_store_fence does not model attempt records (DP3)
  // ComputationCrashes then DispatchCalculationNode | ComputationCrashes ensures 0.5: `calculation_node.status = pending` [if (calculation_node.attempts < graph/config.max_attempts)]
  //   superseded: set again by rule 2 of the sequence (ComputationCrashes then DispatchCalculationNode)
  // ComputationCrashes then DispatchCalculationNode | ComputationCrashes ensures 0.6: `calculation_node.dispatched_at = null` [if (calculation_node.attempts < graph/config.max_attempts)]
  //   skipped: graph/CalculationNode.dispatched_at dropped: calc_store_fence has no time (model header: time and the persisted start not modelled) (DP3)
  // ComputationCrashes then DispatchCalculationNode | ComputationCrashes ensures 0.7: `calculation_node.status = failed` [if not (calculation_node.attempts < graph/config.max_attempts)]
  //   superseded: set again by rule 2 of the sequence (ComputationCrashes then DispatchCalculationNode)
  // ComputationCrashes then DispatchCalculationNode | ComputationCrashes ensures 0.8: `calculation_node.failure_reason = reason` [if not (calculation_node.attempts < graph/config.max_attempts)]
  //   skipped: graph/CalculationNode.failure_reason dropped: calc_store_fence holds no failure reasons (DP3)
  // ComputationCrashes then DispatchCalculationNode | ComputationCrashes ensures 0.9: `calculation_node.failed_at = now` [if not (calculation_node.attempts < graph/config.max_attempts)]
  //   skipped: graph/CalculationNode.failed_at dropped: calc_store_fence has no time (DP3)
  // ComputationCrashes then DispatchCalculationNode | ComputationCrashes ensures 0.10: `calculation_node.dispatched_at = null` [if not (calculation_node.attempts < graph/config.max_attempts)]
  //   skipped: graph/CalculationNode.dispatched_at dropped: calc_store_fence has no time (model header: time and the persisted start not modelled) (DP3)
  // ComputationCrashes then DispatchCalculationNode | DispatchCalculationNode requires 0: `calculation_node.attempts < graph/config.max_attempts`
  val req_ComputationCrashes_then_DispatchCalculationNode__DispatchCalculationNode_0 = not(inCtx_ComputationCrashes_then_DispatchCalculationNode) or (old_attempts.get(p_calculation_node) < MAX_ATTEMPTS)
  // ComputationCrashes then DispatchCalculationNode | DispatchCalculationNode requires 1: `calculation_node.attempts > 0 or disp/work_queue_has_room()`
  //   skipped: black box disp/work_queue_has_room (DP4: not compiled)
  // ComputationCrashes then DispatchCalculationNode | DispatchCalculationNode ensures 0.0: `calculation_node.status = computing`
  val ens_ComputationCrashes_then_DispatchCalculationNode__DispatchCalculationNode_0_0 = not(inCtx_ComputationCrashes_then_DispatchCalculationNode) or (status.get(p_calculation_node) == LComputing)
  // ComputationCrashes then DispatchCalculationNode | DispatchCalculationNode ensures 0.1: `calculation_node.attempts = calculation_node.attempts + 1`
  val ens_ComputationCrashes_then_DispatchCalculationNode__DispatchCalculationNode_0_1 = not(inCtx_ComputationCrashes_then_DispatchCalculationNode) or (attempts.get(p_calculation_node) == (old_attempts.get(p_calculation_node) + 1))
  // ComputationCrashes then DispatchCalculationNode | DispatchCalculationNode ensures 0.2: `calculation_node.dispatch_key = new_dispatch_key()` [if (calculation_node.dispatch_key = null)]
  //   skipped: black box new_dispatch_key (DP4: not compiled)
  // ComputationCrashes then DispatchCalculationNode | DispatchCalculationNode ensures 0.3: `ComputationDispatched(calculation_node: calculation_node)`
  //   skipped: trigger emission ComputationDispatched: a trigger for the worker protocol (07): the queued work item (phase), not checked in S3a
  // ComputationCrashes | ComputationCrashes requires 0: `calculation_node.status = computing`
  val req_ComputationCrashes_0 = not(inCtx_ComputationCrashes) or (old_status.get(p_calculation_node) == LComputing)
  // ComputationCrashes | ComputationCrashes requires 1: `key = calculation_node.dispatch_key`
  val req_ComputationCrashes_1 = not(inCtx_ComputationCrashes) or (p_key == old_key.get(p_calculation_node))
  // ComputationCrashes | ComputationCrashes ensures 0.0: `calculation_node.dispatch_key = next_key`
  val ens_ComputationCrashes_0_0 = not(inCtx_ComputationCrashes) or (key.get(p_calculation_node) == p_next_key)
  // ComputationCrashes | ComputationCrashes ensures 0.1: `a.outcome = crashed` [if (a.outcome = running)]
  //   skipped: graph/CalculationNode.attempt_log dropped: calc_store_fence does not model attempt records (DP3)
  // ComputationCrashes | ComputationCrashes ensures 0.2: `a.ended_at = now` [if (a.outcome = running)]
  //   skipped: graph/CalculationNode.attempt_log dropped: calc_store_fence does not model attempt records (DP3)
  // ComputationCrashes | ComputationCrashes ensures 0.3: `a.reason = reason` [if (a.outcome = running)]
  //   skipped: graph/CalculationNode.attempt_log dropped: calc_store_fence does not model attempt records (DP3)
  // ComputationCrashes | ComputationCrashes ensures 0.4: `a.log_excerpt = bounded(log_excerpt, insp/config.max_log_excerpt)` [if (a.outcome = running)]
  //   skipped: graph/CalculationNode.attempt_log dropped: calc_store_fence does not model attempt records (DP3)
  // ComputationCrashes | ComputationCrashes ensures 0.5: `calculation_node.status = pending` [if (calculation_node.attempts < graph/config.max_attempts)]
  val ens_ComputationCrashes_0_5 = not(inCtx_ComputationCrashes) or ((old_attempts.get(p_calculation_node) < MAX_ATTEMPTS) implies (status.get(p_calculation_node) == LPending))
  // ComputationCrashes | ComputationCrashes ensures 0.6: `calculation_node.dispatched_at = null` [if (calculation_node.attempts < graph/config.max_attempts)]
  //   skipped: graph/CalculationNode.dispatched_at dropped: calc_store_fence has no time (model header: time and the persisted start not modelled) (DP3)
  // ComputationCrashes | ComputationCrashes ensures 0.7: `calculation_node.status = failed` [if not (calculation_node.attempts < graph/config.max_attempts)]
  val ens_ComputationCrashes_0_7 = not(inCtx_ComputationCrashes) or (not((old_attempts.get(p_calculation_node) < MAX_ATTEMPTS)) implies (status.get(p_calculation_node) == LFailed))
  // ComputationCrashes | ComputationCrashes ensures 0.8: `calculation_node.failure_reason = reason` [if not (calculation_node.attempts < graph/config.max_attempts)]
  //   skipped: graph/CalculationNode.failure_reason dropped: calc_store_fence holds no failure reasons (DP3)
  // ComputationCrashes | ComputationCrashes ensures 0.9: `calculation_node.failed_at = now` [if not (calculation_node.attempts < graph/config.max_attempts)]
  //   skipped: graph/CalculationNode.failed_at dropped: calc_store_fence has no time (DP3)
  // ComputationCrashes | ComputationCrashes ensures 0.10: `calculation_node.dispatched_at = null` [if not (calculation_node.attempts < graph/config.max_attempts)]
  //   skipped: graph/CalculationNode.dispatched_at dropped: calc_store_fence has no time (model header: time and the persisted start not modelled) (DP3)
  // CrashWriteNotCurrent | CrashWriteNotCurrent requires 0: `key != calculation_node.dispatch_key or calculation_node.status != computing`
  val req_CrashWriteNotCurrent_0 = not(inCtx_CrashWriteNotCurrent) or ((p_key != old_key.get(p_calculation_node)) or (old_status.get(p_calculation_node) != LComputing))
  // CrashWriteNotCurrent | CrashWriteNotCurrent ensures 0.0: `disp/CalcStoreWriteNotApplied(calculation_node: calculation_node, purpose: computation)`
  //   skipped: trigger emission disp/CalcStoreWriteNotApplied: a trigger for spec 07d (the dispatcher follows the calculation store), not checked in S3a

  // Every bound action took a case.
  val bindingTotal = not(observed) or lastCase != "unmatched"
  val contractHolds = and {
    bindingTotal,
    req_DispatchCalculationNode_0,
    ens_DispatchCalculationNode_0_0,
    ens_DispatchCalculationNode_0_1,
    req_ComputationSucceeds_0,
    req_ComputationSucceeds_1,
    ens_ComputationSucceeds_0_0,
    req_ComputationCrashes_then_DispatchCalculationNode__ComputationCrashes_0,
    req_ComputationCrashes_then_DispatchCalculationNode__ComputationCrashes_1,
    ens_ComputationCrashes_then_DispatchCalculationNode__ComputationCrashes_0_0,
    req_ComputationCrashes_then_DispatchCalculationNode__DispatchCalculationNode_0,
    ens_ComputationCrashes_then_DispatchCalculationNode__DispatchCalculationNode_0_0,
    ens_ComputationCrashes_then_DispatchCalculationNode__DispatchCalculationNode_0_1,
    req_ComputationCrashes_0,
    req_ComputationCrashes_1,
    ens_ComputationCrashes_0_0,
    ens_ComputationCrashes_0_5,
    ens_ComputationCrashes_0_7,
    req_CrashWriteNotCurrent_0,
  }

  // Witnesses: a binding case was taken.
  val fired_release__not_committed = observed and lastAction == "release" and lastCase == "not committed"
  val fired_release__release_applied = observed and lastAction == "release" and lastCase == "release applied"
  val fired_release__release_not_applied = observed and lastAction == "release" and lastCase == "release not applied"
  val fired_report__not_committed = observed and lastAction == "report" and lastCase == "not committed"
  val fired_report__commit_applied = observed and lastAction == "report" and lastCase == "commit applied"
  val fired_report__commit_not_applied = observed and lastAction == "report" and lastCase == "commit not applied"
  val fired_retry__not_committed = observed and lastAction == "retry" and lastCase == "not committed"
  val fired_retry__release_applied = observed and lastAction == "retry" and lastCase == "release applied"
  val fired_retry__release_not_applied = observed and lastAction == "retry" and lastCase == "release not applied"
  val fired_retry__count_applied_retried = observed and lastAction == "retry" and lastCase == "count applied, retried"
  val fired_retry__count_applied_failed = observed and lastAction == "retry" and lastCase == "count applied, failed"
  val fired_retry__count_not_applied = observed and lastAction == "retry" and lastCase == "count not applied"
  val fired_retry__commit_applied = observed and lastAction == "retry" and lastCase == "commit applied"
  val fired_retry__commit_not_applied = observed and lastAction == "retry" and lastCase == "commit not applied"
  val fired_timeout__not_committed = observed and lastAction == "timeout" and lastCase == "not committed"
  val fired_timeout__count_applied_retried = observed and lastAction == "timeout" and lastCase == "count applied, retried"
  val fired_timeout__count_applied_failed = observed and lastAction == "timeout" and lastCase == "count applied, failed"
  val fired_timeout__count_not_applied = observed and lastAction == "timeout" and lastCase == "count not applied"
  val fired_workerExits__not_committed = observed and lastAction == "workerExits" and lastCase == "not committed"
  val fired_workerExits__count_applied_retried = observed and lastAction == "workerExits" and lastCase == "count applied, retried"
  val fired_workerExits__count_applied_failed = observed and lastAction == "workerExits" and lastCase == "count applied, failed"
  val fired_workerExits__count_not_applied = observed and lastAction == "workerExits" and lastCase == "count not applied"
}
