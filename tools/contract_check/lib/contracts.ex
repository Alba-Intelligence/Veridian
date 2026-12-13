# The public API of the S3a rule-contract compiler (contracts.exs), also used by the S3b Elixir
# back end (contracts_elixir.exs: compile, replay_verdicts). Library module of tools/contract_check;
# loaded by lib/load.exs.

defmodule ContractCheck.Contracts do
  @moduledoc false

  alias ContractCheck.Contracts.{Bindings, Check, Compiler, Loader, Observer, Replay, Report, States}

  defdelegate load(mapping_path, opts \\ []), to: Loader
  defdelegate cases(ctx, action), to: Bindings
  # Returns {:ok, %{clauses, contexts, ctx}} or {:error, [message]}.
  defdelegate compile(mapping_path, opts \\ []), to: Compiler
  defdelegate at(ir, st, sx), to: States
  defdelegate finalize(ir), to: States
  defdelegate report_lines(result), to: Report
  defdelegate generate(mapping_path, opts \\ []), to: Observer
  defdelegate fired_name(a, c), to: Observer
  # Returns {:ok, rep}, {:rejected, [message], rep} or {:error, [message]}.
  defdelegate check(mapping_path, opts \\ []), to: Check
  defdelegate replay(mapping_path, paths, opts \\ []), to: Replay
  defdelegate replay_verdicts(mapping_path, paths, opts \\ []), to: Replay
  defdelegate literal(v), to: Replay
end
