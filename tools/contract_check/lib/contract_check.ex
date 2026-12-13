# The public API of the S2 status-transition conformance (contract_check.exs), also used by the S4
# invariants and the S3a contracts (read_json, allium_model, instance_imports). Library module of
# tools/contract_check; loaded by lib/load.exs.

defmodule ContractCheck do
  @moduledoc false

  alias ContractCheck.{Inputs, InstanceImports, Transitions}

  # Returns {:ok, ctx} or {:error, [message]}.
  defdelegate load(mapping_path, opts \\ []), to: Transitions.Mapping
  defdelegate read_json(path, what), to: Inputs
  defdelegate allium_model(allium, path, spec), to: Inputs
  # Returns {:ok, text, out_rel} or {:error, [message]}.
  defdelegate generate(mapping_path, opts \\ []), to: Transitions.Observer
  defdelegate instance_imports(ctx), to: InstanceImports
  # Returns {:ok, report}, {:rejected, [message], report} or {:error, [message]}.
  defdelegate check_traces(mapping_path, paths, opts \\ []), to: Transitions.TraceCheck
  defdelegate simulate(mapping_path, opts \\ []), to: Transitions.Simulation
  defdelegate coverage(mappings, opts \\ []), to: Transitions.Simulation
end
