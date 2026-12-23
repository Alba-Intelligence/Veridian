defmodule Veridian.Test.Traces do
  @moduledoc "Where the committed Quint traces are, and what they must cover. Test support."

  @dir Path.expand("../../fixtures/traces", __DIR__)

  # Every action of the model except `init`.
  @all_actions ~w(submit bindNew bindExisting dispatch succeed crash reject cool purge
                  rematAnswer rematCrash rerun stepDone stepAbandon requestFulfil
                  requestFail cancel stepCancel)

  def all_actions, do: @all_actions

  def random, do: wildcard("calc_graph/*.itf.json")
  def scenarios, do: wildcard("calc_graph_scenarios/*.itf.json")

  defp wildcard(pattern), do: @dir |> Path.join(pattern) |> Path.wildcard() |> Enum.sort()

  # Model files under models/, by path relative to it (D-120). The same lists, in
  # the same bytewise order, as code-check.nix hashes; entities.qnt is D-117.
  @calc_graph_models ~w(calculation/calc_graph.qnt calculation/calc_graph_instances.qnt
                        calculation/calc_graph_scenarios.qnt entities.qnt)

  defp models_hash(files) do
    root = Path.expand("../../../models", __DIR__)

    files
    |> Enum.sort()
    |> Enum.map_join(&File.read!(Path.join(root, &1)))
    |> then(&:crypto.hash(:sha256, &1))
    |> Base.encode16(case: :lower)
  end

  @doc "Hash of the model files now (and entities.qnt, D-117); the traces are valid for exactly these."
  def current_models_hash, do: models_hash(@calc_graph_models)

  def recorded_models_hash do
    @dir |> Path.join("calc_graph.models.sha256") |> File.read!() |> String.trim()
  end

  @dispatch_actions ~w(takeBundle workerStarts receiveStarted workerFinishes receive
                       commitBundle procDies declareLost computeTimeout startTimeout)

  def dispatch_actions, do: @dispatch_actions

  def dispatch_traces, do: wildcard("bundled_dispatch/*.itf.json")
  def dispatch_mutant_traces, do: wildcard("bundled_dispatch_mutant/*.itf.json")
  def dispatch_scenarios, do: wildcard("bundled_dispatch_scenarios/*.itf.json")

  @doc "Hash of the dispatch model file and entities.qnt now (D-117); the dispatch traces are valid for exactly these."
  def current_dispatch_models_hash, do: models_hash(~w(compute/bundled_dispatch.qnt entities.qnt))

  def recorded_dispatch_models_hash do
    @dir |> Path.join("bundled_dispatch.models.sha256") |> File.read!() |> String.trim()
  end

  # Host supply (increment 6, WP6; D-102 to D-116). Every action of the model
  # except `init` and the `step` wrapper.
  @host_supply_actions ~w(submit grant refuse join ready assignWorkItem report heartbeat
                          receiveHb receiveAck selfFenceNoReply selfFenceOnLoss partition
                          heal cpSeesDisconnect hostDown retire leave
                          releaseRetired jobEnds freeze thaw tick cpRestart graceEnds readyStale)

  def host_supply_actions, do: @host_supply_actions

  @doc "The random runs of `host_supply`, by fixed seed (veridian-traces)."
  def host_supply_traces, do: wildcard("host_supply/*.itf.json")

  @doc "The scenario runs of `host_supply_scenarios.qnt` (quint test), named after their run."
  def host_supply_scenario_traces, do: wildcard("host_supply_scenarios/*.itf.json")

  @doc "One violating run per gated mutant, as `{mutant_name, path}`."
  def host_supply_mutant_traces do
    @dir
    |> Path.join("host_supply_mutants/*.itf.json")
    |> Path.wildcard()
    |> Enum.sort()
    |> Enum.map(&{Path.basename(&1, ".itf.json"), &1})
  end

  @doc "Hash of the host_supply model file and entities.qnt now; the host_supply traces are valid for exactly these."
  def current_host_supply_models_hash,
    do: models_hash(~w(compute/host_supply.qnt compute/host_supply_scenarios.qnt entities.qnt))

  def recorded_host_supply_models_hash do
    @dir |> Path.join("host_supply.models.sha256") |> File.read!() |> String.trim()
  end

  # Collateral call lifecycle (spec 32c, 32c-b; D-144). The same list, in the same
  # bytewise order, as code-check.nix hashes; entities.qnt is D-117.
  @collateral_call_models ~w(collateral/collateral_call.qnt collateral/collateral_call_defs.qnt
                             collateral/collateral_call_scenarios.qnt entities.qnt)

  @doc "Hash of the collateral_call model files and entities.qnt now; the traces are valid for exactly these."
  def current_collateral_call_models_hash, do: models_hash(@collateral_call_models)

  @doc "The random runs of `collateral_call`, by fixed seed (veridian-traces, `--mbt`)."
  def collateral_call_traces, do: wildcard("collateral_call/*.itf.json")

  @doc "The scenario runs of `collateral_call_scenarios.qnt` (quint test), named after their run."
  def collateral_call_scenario_traces, do: wildcard("collateral_call_scenarios/*.itf.json")

  @doc "One violating run per mutant, as `{mutant_name, path}`."
  def collateral_call_mutant_traces do
    "collateral_call_mutants/*.itf.json"
    |> wildcard()
    |> Enum.map(&{Path.basename(&1, ".itf.json"), &1})
  end

  def recorded_collateral_call_models_hash do
    @dir |> Path.join("collateral_call.models.sha256") |> File.read!() |> String.trim()
  end

  # The named constants of models/entities.qnt that a scenario may pass as an
  # argument. Mirrors entities.qnt: firstId = 0, NO_* = -1. An unknown word raises:
  # it is never read as 0.
  @named_constants %{
    "firstId" => 0,
    "NO_HOST" => -1,
    "NO_CALC_NODE" => -1,
    "NO_KEY" => -1,
    "NO_ALLOC" => -1,
    "NO_WORK_ITEM" => -1
  }

  defp int!(text) do
    text = String.trim(text)

    case Integer.parse(text) do
      {n, ""} ->
        n

      _ ->
        case Map.fetch(@named_constants, text) do
          {:ok, n} ->
            n

          :error ->
            raise ArgumentError,
                  "scenario argument #{inspect(text)} is neither an integer nor a " <>
                    "named constant of entities.qnt"
        end
    end
  end

  @doc """
  The `.then(...)` actions of a run of `models/compute/host_supply_scenarios.qnt`, in
  order, as `{action, [int_args]}`. Arguments are integers or named constants
  (see `int!/1`).
  """
  def scenario_actions(name) do
    src = File.read!(Path.expand("../../../models/compute/host_supply_scenarios.qnt", __DIR__))

    [_, block] = Regex.run(~r/^run #{name} =(.*?)(?=^run |\z)/ms, src)

    ~r/\.then\(\s*([A-Za-z]+)\s*(?:\(([^)]*)\))?\s*\)/
    |> Regex.scan(block)
    |> Enum.map(fn
      [_, action] ->
        {action, []}

      [_, action, ""] ->
        {action, []}

      # A record literal, as receiveHb({ h: firstId, sent: 0 }): one map argument.
      [_, action, "{" <> rest] ->
        fields =
          rest
          |> String.trim_trailing("}")
          |> String.split(",")
          |> Map.new(fn field ->
            [k, v] = String.split(field, ":")
            {String.trim(k), int!(v)}
          end)

        {action, [fields]}

      [_, action, args] ->
        {action, args |> String.split(",") |> Enum.map(&int!/1)}
    end)
  end
end
