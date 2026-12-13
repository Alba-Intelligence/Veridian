# GENERATED from specs/calculation/02b-calculation-node-execution.allium and tools/contract_check/mappings/calc_store_fence_contracts_02b.json by tools/contract_check (contracts_elixir.exs); do not edit.
# Regenerate: elixir tools/contract_check/contracts_elixir.exs generate --mapping tools/contract_check/mappings/calc_store_fence_contracts_02b.json
# Rule contracts (spike S3b, D-127 ladder step 3, Elixir back end): the clauses contracts.exs compiles
# (the IR its Quint back end emits) as predicates over (old, new, p). old and new are states in the
# replay adapter's projection (variable => %{object => value}; variants are snake_case atoms, as
# Veridian.Test.Itf decodes them); p holds the rule parameters by name. A clause is checked only in
# its binding context: in_ctx(context_id, action, binding case). Plain Elixir, no dependency.

defmodule ContractCheck.Generated.CalcStoreFenceContracts02b do
  @moduledoc false

  @const_MAX_ATTEMPTS 2
  @const_NO_KEY -1

  # Binding contexts: the (action, binding case) pairs in which a rule or rule sequence is checked.
  @contexts %{
    # DispatchCalculationNode
    "DispatchCalculationNode" => [{"release", "release applied"}, {"retry", "release applied"}],
    # ComputationSucceeds
    "ComputationSucceeds" => [{"report", "commit applied"}, {"retry", "commit applied"}],
    # ComputationCrashes then DispatchCalculationNode
    "ComputationCrashes_then_DispatchCalculationNode" => [{"retry", "count applied, retried"}, {"timeout", "count applied, retried"}, {"workerExits", "count applied, retried"}],
    # ComputationCrashes
    "ComputationCrashes" => [{"retry", "count applied, failed"}, {"timeout", "count applied, failed"}, {"workerExits", "count applied, failed"}],
    # CrashWriteNotCurrent
    "CrashWriteNotCurrent" => [{"retry", "count not applied"}, {"timeout", "count not applied"}, {"workerExits", "count not applied"}]
  }

  def contexts, do: @contexts

  def clauses do
    [
      %{val: "req_DispatchCalculationNode_0", context: "DispatchCalculationNode", context_id: "DispatchCalculationNode", rule: "DispatchCalculationNode", kind: :requires, index: 0, stmt: nil, text: "calculation_node.attempts < graph/config.max_attempts"},
      %{val: "ens_DispatchCalculationNode_0_0", context: "DispatchCalculationNode", context_id: "DispatchCalculationNode", rule: "DispatchCalculationNode", kind: :ensures, index: 0, stmt: 0, text: "calculation_node.status = computing"},
      %{val: "ens_DispatchCalculationNode_0_1", context: "DispatchCalculationNode", context_id: "DispatchCalculationNode", rule: "DispatchCalculationNode", kind: :ensures, index: 0, stmt: 1, text: "calculation_node.attempts = calculation_node.attempts + 1"},
      %{val: "req_ComputationSucceeds_0", context: "ComputationSucceeds", context_id: "ComputationSucceeds", rule: "ComputationSucceeds", kind: :requires, index: 0, stmt: nil, text: "calculation_node.status = computing"},
      %{val: "req_ComputationSucceeds_1", context: "ComputationSucceeds", context_id: "ComputationSucceeds", rule: "ComputationSucceeds", kind: :requires, index: 1, stmt: nil, text: "key = calculation_node.dispatch_key"},
      %{val: "ens_ComputationSucceeds_0_0", context: "ComputationSucceeds", context_id: "ComputationSucceeds", rule: "ComputationSucceeds", kind: :ensures, index: 0, stmt: 0, text: "calculation_node.status = complete"},
      %{val: "req_ComputationCrashes_then_DispatchCalculationNode__ComputationCrashes_0", context: "ComputationCrashes then DispatchCalculationNode", context_id: "ComputationCrashes_then_DispatchCalculationNode", rule: "ComputationCrashes", kind: :requires, index: 0, stmt: nil, text: "calculation_node.status = computing"},
      %{val: "req_ComputationCrashes_then_DispatchCalculationNode__ComputationCrashes_1", context: "ComputationCrashes then DispatchCalculationNode", context_id: "ComputationCrashes_then_DispatchCalculationNode", rule: "ComputationCrashes", kind: :requires, index: 1, stmt: nil, text: "key = calculation_node.dispatch_key"},
      %{val: "ens_ComputationCrashes_then_DispatchCalculationNode__ComputationCrashes_0_0", context: "ComputationCrashes then DispatchCalculationNode", context_id: "ComputationCrashes_then_DispatchCalculationNode", rule: "ComputationCrashes", kind: :ensures, index: 0, stmt: 0, text: "calculation_node.dispatch_key = next_key"},
      %{val: "req_ComputationCrashes_then_DispatchCalculationNode__DispatchCalculationNode_0", context: "ComputationCrashes then DispatchCalculationNode", context_id: "ComputationCrashes_then_DispatchCalculationNode", rule: "DispatchCalculationNode", kind: :requires, index: 0, stmt: nil, text: "calculation_node.attempts < graph/config.max_attempts"},
      %{val: "ens_ComputationCrashes_then_DispatchCalculationNode__DispatchCalculationNode_0_0", context: "ComputationCrashes then DispatchCalculationNode", context_id: "ComputationCrashes_then_DispatchCalculationNode", rule: "DispatchCalculationNode", kind: :ensures, index: 0, stmt: 0, text: "calculation_node.status = computing"},
      %{val: "ens_ComputationCrashes_then_DispatchCalculationNode__DispatchCalculationNode_0_1", context: "ComputationCrashes then DispatchCalculationNode", context_id: "ComputationCrashes_then_DispatchCalculationNode", rule: "DispatchCalculationNode", kind: :ensures, index: 0, stmt: 1, text: "calculation_node.attempts = calculation_node.attempts + 1"},
      %{val: "req_ComputationCrashes_0", context: "ComputationCrashes", context_id: "ComputationCrashes", rule: "ComputationCrashes", kind: :requires, index: 0, stmt: nil, text: "calculation_node.status = computing"},
      %{val: "req_ComputationCrashes_1", context: "ComputationCrashes", context_id: "ComputationCrashes", rule: "ComputationCrashes", kind: :requires, index: 1, stmt: nil, text: "key = calculation_node.dispatch_key"},
      %{val: "ens_ComputationCrashes_0_0", context: "ComputationCrashes", context_id: "ComputationCrashes", rule: "ComputationCrashes", kind: :ensures, index: 0, stmt: 0, text: "calculation_node.dispatch_key = next_key"},
      %{val: "ens_ComputationCrashes_0_5", context: "ComputationCrashes", context_id: "ComputationCrashes", rule: "ComputationCrashes", kind: :ensures, index: 0, stmt: 5, text: "calculation_node.status = pending"},
      %{val: "ens_ComputationCrashes_0_7", context: "ComputationCrashes", context_id: "ComputationCrashes", rule: "ComputationCrashes", kind: :ensures, index: 0, stmt: 7, text: "calculation_node.status = failed"},
      %{val: "req_CrashWriteNotCurrent_0", context: "CrashWriteNotCurrent", context_id: "CrashWriteNotCurrent", rule: "CrashWriteNotCurrent", kind: :requires, index: 0, stmt: nil, text: "key != calculation_node.dispatch_key or calculation_node.status != computing"}
    ]
  end

  def in_ctx(context_id, action, binding_case), do: {action, binding_case} in Map.fetch!(@contexts, context_id)

  # The clause named by its Quint val, on (old, new, p).
  def holds?(val, old, new, p), do: apply(__MODULE__, String.to_existing_atom(val), [old, new, p])

  # DispatchCalculationNode | DispatchCalculationNode requires 0: `calculation_node.attempts < graph/config.max_attempts`
  # Quint: req_DispatchCalculationNode_0 = (old_attempts.get(p_calculation_node) < MAX_ATTEMPTS)
  def req_DispatchCalculationNode_0(old, _new, p), do: (g(old, "attempts", p["calculation_node"]) < @const_MAX_ATTEMPTS)

  # DispatchCalculationNode | DispatchCalculationNode ensures 0.0: `calculation_node.status = computing`
  # Quint: ens_DispatchCalculationNode_0_0 = (status.get(p_calculation_node) == LComputing)
  def ens_DispatchCalculationNode_0_0(_old, new, p), do: (g(new, "status", p["calculation_node"]) == :l_computing)

  # DispatchCalculationNode | DispatchCalculationNode ensures 0.1: `calculation_node.attempts = calculation_node.attempts + 1`
  # Quint: ens_DispatchCalculationNode_0_1 = (attempts.get(p_calculation_node) == (old_attempts.get(p_calculation_node) + 1))
  def ens_DispatchCalculationNode_0_1(old, new, p), do: (g(new, "attempts", p["calculation_node"]) == (g(old, "attempts", p["calculation_node"]) + 1))

  # ComputationSucceeds | ComputationSucceeds requires 0: `calculation_node.status = computing`
  # Quint: req_ComputationSucceeds_0 = (old_status.get(p_calculation_node) == LComputing)
  def req_ComputationSucceeds_0(old, _new, p), do: (g(old, "status", p["calculation_node"]) == :l_computing)

  # ComputationSucceeds | ComputationSucceeds requires 1: `key = calculation_node.dispatch_key`
  # Quint: req_ComputationSucceeds_1 = (p_key == old_key.get(p_calculation_node))
  def req_ComputationSucceeds_1(old, _new, p), do: (p["key"] == g(old, "key", p["calculation_node"]))

  # ComputationSucceeds | ComputationSucceeds ensures 0.0: `calculation_node.status = complete`
  # Quint: ens_ComputationSucceeds_0_0 = (status.get(p_calculation_node) == LComplete)
  def ens_ComputationSucceeds_0_0(_old, new, p), do: (g(new, "status", p["calculation_node"]) == :l_complete)

  # ComputationCrashes then DispatchCalculationNode | ComputationCrashes requires 0: `calculation_node.status = computing`
  # Quint: req_ComputationCrashes_then_DispatchCalculationNode__ComputationCrashes_0 = (old_status.get(p_calculation_node) == LComputing)
  def req_ComputationCrashes_then_DispatchCalculationNode__ComputationCrashes_0(old, _new, p), do: (g(old, "status", p["calculation_node"]) == :l_computing)

  # ComputationCrashes then DispatchCalculationNode | ComputationCrashes requires 1: `key = calculation_node.dispatch_key`
  # Quint: req_ComputationCrashes_then_DispatchCalculationNode__ComputationCrashes_1 = (p_key == old_key.get(p_calculation_node))
  def req_ComputationCrashes_then_DispatchCalculationNode__ComputationCrashes_1(old, _new, p), do: (p["key"] == g(old, "key", p["calculation_node"]))

  # ComputationCrashes then DispatchCalculationNode | ComputationCrashes ensures 0.0: `calculation_node.dispatch_key = next_key`
  # Quint: ens_ComputationCrashes_then_DispatchCalculationNode__ComputationCrashes_0_0 = (not((p_next_key == NO_KEY)) implies (key.get(p_calculation_node) == p_next_key))
  def ens_ComputationCrashes_then_DispatchCalculationNode__ComputationCrashes_0_0(_old, new, p), do: ((not (not (p["next_key"] == @const_NO_KEY))) or (g(new, "key", p["calculation_node"]) == p["next_key"]))

  # ComputationCrashes then DispatchCalculationNode | DispatchCalculationNode requires 0: `calculation_node.attempts < graph/config.max_attempts`
  # Quint: req_ComputationCrashes_then_DispatchCalculationNode__DispatchCalculationNode_0 = (old_attempts.get(p_calculation_node) < MAX_ATTEMPTS)
  def req_ComputationCrashes_then_DispatchCalculationNode__DispatchCalculationNode_0(old, _new, p), do: (g(old, "attempts", p["calculation_node"]) < @const_MAX_ATTEMPTS)

  # ComputationCrashes then DispatchCalculationNode | DispatchCalculationNode ensures 0.0: `calculation_node.status = computing`
  # Quint: ens_ComputationCrashes_then_DispatchCalculationNode__DispatchCalculationNode_0_0 = (status.get(p_calculation_node) == LComputing)
  def ens_ComputationCrashes_then_DispatchCalculationNode__DispatchCalculationNode_0_0(_old, new, p), do: (g(new, "status", p["calculation_node"]) == :l_computing)

  # ComputationCrashes then DispatchCalculationNode | DispatchCalculationNode ensures 0.1: `calculation_node.attempts = calculation_node.attempts + 1`
  # Quint: ens_ComputationCrashes_then_DispatchCalculationNode__DispatchCalculationNode_0_1 = (attempts.get(p_calculation_node) == (old_attempts.get(p_calculation_node) + 1))
  def ens_ComputationCrashes_then_DispatchCalculationNode__DispatchCalculationNode_0_1(old, new, p), do: (g(new, "attempts", p["calculation_node"]) == (g(old, "attempts", p["calculation_node"]) + 1))

  # ComputationCrashes | ComputationCrashes requires 0: `calculation_node.status = computing`
  # Quint: req_ComputationCrashes_0 = (old_status.get(p_calculation_node) == LComputing)
  def req_ComputationCrashes_0(old, _new, p), do: (g(old, "status", p["calculation_node"]) == :l_computing)

  # ComputationCrashes | ComputationCrashes requires 1: `key = calculation_node.dispatch_key`
  # Quint: req_ComputationCrashes_1 = (p_key == old_key.get(p_calculation_node))
  def req_ComputationCrashes_1(old, _new, p), do: (p["key"] == g(old, "key", p["calculation_node"]))

  # ComputationCrashes | ComputationCrashes ensures 0.0: `calculation_node.dispatch_key = next_key`
  # Quint: ens_ComputationCrashes_0_0 = (key.get(p_calculation_node) == p_next_key)
  def ens_ComputationCrashes_0_0(_old, new, p), do: (g(new, "key", p["calculation_node"]) == p["next_key"])

  # ComputationCrashes | ComputationCrashes ensures 0.5: `calculation_node.status = pending` [if (calculation_node.attempts < graph/config.max_attempts)]
  # Quint: ens_ComputationCrashes_0_5 = ((old_attempts.get(p_calculation_node) < MAX_ATTEMPTS) implies (status.get(p_calculation_node) == LPending))
  def ens_ComputationCrashes_0_5(old, new, p), do: ((not (g(old, "attempts", p["calculation_node"]) < @const_MAX_ATTEMPTS)) or (g(new, "status", p["calculation_node"]) == :l_pending))

  # ComputationCrashes | ComputationCrashes ensures 0.7: `calculation_node.status = failed` [if not (calculation_node.attempts < graph/config.max_attempts)]
  # Quint: ens_ComputationCrashes_0_7 = (not((old_attempts.get(p_calculation_node) < MAX_ATTEMPTS)) implies (status.get(p_calculation_node) == LFailed))
  def ens_ComputationCrashes_0_7(old, new, p), do: ((not (not (g(old, "attempts", p["calculation_node"]) < @const_MAX_ATTEMPTS))) or (g(new, "status", p["calculation_node"]) == :l_failed))

  # CrashWriteNotCurrent | CrashWriteNotCurrent requires 0: `key != calculation_node.dispatch_key or calculation_node.status != computing`
  # Quint: req_CrashWriteNotCurrent_0 = ((p_key != old_key.get(p_calculation_node)) or (old_status.get(p_calculation_node) != LComputing))
  def req_CrashWriteNotCurrent_0(old, _new, p), do: ((p["key"] != g(old, "key", p["calculation_node"])) or (g(old, "status", p["calculation_node"]) != :l_computing))

  defp g(state, var, object), do: state |> Map.fetch!(var) |> Map.fetch!(object)
end
