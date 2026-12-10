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

  @doc "Hash of the model files now (and entities.qnt, D-117); the traces are valid for exactly these."
  def current_models_hash do
    Path.expand("../../../models", __DIR__)
    |> Path.join("{calc_graph*,entities}.qnt")
    |> Path.wildcard()
    |> Enum.sort()
    |> Enum.map_join(&File.read!/1)
    |> then(&:crypto.hash(:sha256, &1))
    |> Base.encode16(case: :lower)
  end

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
  def current_dispatch_models_hash do
    Path.expand("../../../models", __DIR__)
    |> Path.join("{bundled_dispatch,entities}.qnt")
    |> Path.wildcard()
    |> Enum.sort()
    |> Enum.map_join(&File.read!/1)
    |> then(&:crypto.hash(:sha256, &1))
    |> Base.encode16(case: :lower)
  end

  def recorded_dispatch_models_hash do
    @dir |> Path.join("bundled_dispatch.models.sha256") |> File.read!() |> String.trim()
  end

  # Host supply (increment 6, WP6; D-102 to D-116). Every action of the model
  # except `init` and the `step` wrapper.
  @host_supply_actions ~w(submit grant refuse join ready assignTicket report heartbeat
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
  def current_host_supply_models_hash do
    Path.expand("../../../models", __DIR__)
    |> Path.join("{host_supply,host_supply_scenarios,entities}.qnt")
    |> Path.wildcard()
    |> Enum.sort()
    |> Enum.map_join(&File.read!/1)
    |> then(&:crypto.hash(:sha256, &1))
    |> Base.encode16(case: :lower)
  end

  def recorded_host_supply_models_hash do
    @dir |> Path.join("host_supply.models.sha256") |> File.read!() |> String.trim()
  end

  @doc """
  The `.then(...)` actions of a run of `models/host_supply_scenarios.qnt`, in
  order, as `{action, [int_args]}`.
  """
  def scenario_actions(name) do
    src = File.read!(Path.expand("../../../models/host_supply_scenarios.qnt", __DIR__))

    [_, block] = Regex.run(~r/^run #{name} =(.*?)(?=^run |\z)/ms, src)

    ~r/\.then\(\s*([A-Za-z]+)\s*(?:\(([^)]*)\))?\s*\)/
    |> Regex.scan(block)
    |> Enum.map(fn
      [_, action] ->
        {action, []}

      [_, action, ""] ->
        {action, []}

      # A record literal, as receiveHb({ h: 0, sent: 0 }): one map argument, keyed as the ITF record.
      [_, action, "{" <> rest] ->
        fields =
          rest
          |> String.trim_trailing("}")
          |> String.split(",")
          |> Map.new(fn field ->
            [k, v] = String.split(field, ":")
            {String.trim(k), v |> String.trim() |> String.to_integer()}
          end)

        {action, [fields]}

      [_, action, args] ->
        {action,
         args |> String.split(",") |> Enum.map(&(&1 |> String.trim() |> String.to_integer()))}
    end)
  end
end
