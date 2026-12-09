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
end
