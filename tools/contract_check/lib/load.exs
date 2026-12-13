# Loads the contract_check library (tools/contract_check/lib/) in dependency order. Paths are
# relative to this file, so the command scripts work from any working directory and from a copy of
# the tree. Code.require_file loads each file once, so loading a group twice is harmless.
#
#   Code.require_file("lib/load.exs", __DIR__)
#   ContractCheck.Lib.load(:contracts)   # :transitions (S2), :invariants (S4) or :contracts (S3a)
#
# A group loads the groups before it: S4 uses the S2 loaders, S3a uses the S4 front end and compiler.

defmodule ContractCheck.Lib do
  @moduledoc false

  @groups [
    transitions: ~w(text inputs instance_imports transitions/mapping transitions/observer
                    transitions/trace_check transitions/simulation contract_check),
    invariants: ~w(quint_run invariants/loader invariants/compiler invariants/emitter
                   invariants/dispositions invariants/observer invariants/check invariants),
    contracts: ~w(contracts/model_source contracts/bindings contracts/loader contracts/states
                  contracts/ensures contracts/compiler contracts/report contracts/observer
                  contracts/check contracts/replay contracts)
  ]

  def load(group) do
    {before, [{^group, files} | _]} = Enum.split_while(@groups, fn {g, _} -> g != group end)
    for {_, fs} <- before ++ [{group, files}], f <- fs, do: Code.require_file(f <> ".ex", __DIR__)
    :ok
  end
end
