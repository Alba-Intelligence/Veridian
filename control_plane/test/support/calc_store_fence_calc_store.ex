defmodule Veridian.Test.CalcStoreFenceCalcStore do
  @moduledoc """
  The calculation store the replayed dispatcher of `Veridian.Test.CalcStoreFenceAdapter` uses
  (D-104). It is `Veridian.CalcStore` with three test hooks:

    * `arm(op, reply)`: the next call of `op` answers as the model's write does.
      `:ok` runs the write and answers; `:lost_committed` runs the write and
      answers `{:error, :timeout}` (committed, reply lost); `:lost_uncommitted`
      answers `{:error, :timeout}` without running the write.
    * `mode: :ignore_keys` (negative control): the fencing keys of the items are
      dropped before they reach `Veridian.CalcStore`, so the calculation store ignores them.
    * Recording, for the projection: the crash counts applied (per fencing key
      and per calculation node), and whether a write was answered `replayed` or a commit
      `stale`. Recording reads the keys the dispatcher sent, whatever the mode.

  Test support, not production code.
  """

  alias Veridian.{Id, CalcStore}

  def start_link(opts) do
    Agent.start_link(
      fn ->
        %{
          mode: Keyword.get(opts, :mode, :fenced),
          arms: %{},
          counts: %{},
          attributedStops: %{},
          replayed: false,
          stale_discarded: false
        }
      end,
      name: __MODULE__
    )
  end

  @doc "Arms the next call of `op` with `reply` (`:ok`, `:lost_committed` or `:lost_uncommitted`)."
  def arm(op, reply), do: Agent.update(__MODULE__, &%{&1 | arms: Map.put(&1.arms, op, reply)})

  @doc "True while a reply armed for `op` has not been used."
  def armed?(op), do: Agent.get(__MODULE__, &Map.has_key?(&1.arms, op))

  @doc "Recorded effects: `counts` (applied, by fencing key), `attributedStops` (applied, by calc id), `replayed`, `stale_discarded`."
  def snapshot,
    do:
      Agent.get(
        __MODULE__,
        &Map.take(&1, [:counts, :attributedStops, :replayed, :stale_discarded])
      )

  # Writes -----------------------------------------------------------------------

  def dispatch_each(items) do
    reply(:dispatch_each, fn ->
      replayed? = Enum.any?(items, &dispatch_replay?/1)
      result = CalcStore.dispatch_each(strip(items))
      if replayed? and match?({:ok, _}, result), do: note(:replayed)
      result
    end)
  end

  def commit_bundle(items, opts) do
    reply(:commit_bundle, fn ->
      result = CalcStore.commit_bundle(strip(items), opts)
      with {:ok, answers} <- result, do: record(items, answers, :commit)
      result
    end)
  end

  def crash_bundle(items, opts) do
    reply(:crash_bundle, fn ->
      result = CalcStore.crash_bundle(strip(items), opts)
      with {:ok, answers} <- result, do: record(items, answers, :crash)
      result
    end)
  end

  # Reads and the rest of the calculation store interface, passed through -------------------

  def open_attempts(assignments), do: CalcStore.open_attempts(assignments)
  def recovery_set, do: CalcStore.recovery_set()
  def new_keys(n), do: CalcStore.new_keys(n)
  def lookup(calc_id), do: CalcStore.lookup(calc_id)

  def start_work_item(calc_id, purpose, key, at),
    do: CalcStore.start_work_item(calc_id, purpose, key, at)

  def clear_start(calc_id, purpose, key), do: CalcStore.clear_start(calc_id, purpose, key)
  def clear_recovered_starts, do: CalcStore.clear_recovered_starts()

  # Helpers ----------------------------------------------------------------------

  # The armed reply is taken before the write runs; an unarmed call passes. The
  # witnesses (`replayed`, `stale_discarded`) count an answer the dispatcher
  # receives: a lost reply restores them, as the model does (its ghosts move only
  # on a delivered reply).
  defp reply(op, run) do
    case take_arm(op) do
      reply when reply in [nil, :ok] ->
        run.()

      :lost_committed ->
        before = Agent.get(__MODULE__, &Map.take(&1, [:replayed, :stale_discarded]))
        _ = run.()
        Agent.update(__MODULE__, &Map.merge(&1, before))
        {:error, :timeout}

      :lost_uncommitted ->
        {:error, :timeout}
    end
  end

  defp take_arm(op) do
    Agent.get_and_update(__MODULE__, fn st ->
      case Map.pop(st.arms, op) do
        {nil, _} -> {nil, st}
        {reply, arms} -> {reply, %{st | arms: arms}}
      end
    end)
  end

  defp strip(items) do
    if Agent.get(__MODULE__, & &1.mode) == :ignore_keys,
      do: Enum.map(items, &unkey/1),
      else: items
  end

  defp unkey({p, c, _k, _n}) when p in [:computation, :recomputation, :recomputation_rejected],
    do: {p, c}

  defp unkey({p, c, r, _k}) when p in [:succeeded, :recomputed], do: {p, c, r}
  defp unkey({p, c, _k}) when p == :rejected, do: {p, c}
  defp unkey({%Id{} = c, _k}), do: c
  defp unkey(other), do: other

  # A dispatch item of a calculation node already computing with the same key is a replay (the
  # calculation store answers :ok for it, so the answer does not show it).
  defp dispatch_replay?({%Id{} = calc, key}) do
    case CalcStore.lookup(calc) do
      %{status: :computing, dispatch_key: ^key} -> true
      _ -> false
    end
  end

  defp dispatch_replay?(_item), do: false

  defp record(items, answers, kind) do
    Agent.update(__MODULE__, fn st ->
      items
      |> Enum.zip(answers)
      |> Enum.reduce(st, fn {item, ans}, acc -> effect(acc, item, ans, kind) end)
    end)
  end

  defp effect(st, item, ans, :crash) when ans in [:requeue, :settled] do
    %{
      st
      | counts: bump(st.counts, count_key(item)),
        attributedStops: bump(st.attributedStops, elem(item, 1))
    }
  end

  defp effect(st, _item, {:replayed, _}, _kind), do: %{st | replayed: true}
  defp effect(st, _item, {:stale, _}, :commit), do: %{st | stale_discarded: true}
  defp effect(st, _item, _ans, _kind), do: st

  defp count_key({_p, _c, k, _n}), do: k
  defp count_key({_p, c}), do: {:unkeyed, c}

  defp bump(map, k), do: Map.update(map, k, 1, &(&1 + 1))

  defp note(:replayed), do: Agent.update(__MODULE__, &%{&1 | replayed: true})
end
