defmodule Veridian.Test.CollateralCallAdapter do
  @moduledoc """
  Drives the pure collateral call core with the actions of
  `models/collateral/collateral_call.qnt` (design note collateral-call-records-design.md
  section D). Test support. The value maps, message maps and projection are in
  `Veridian.Test.CollateralCallProjection`, shared with the store adapter.

  Action mapping:

    * `sendMsg(m)`: no call (the source has sent, Veridian has not received); m is
      added to the adapter's `network`. m is taken from the model's `network` after the
      step minus before (the `--mbt` picks do not say which kind was sent); a send of a
      message already in the network changes nothing.
    * `deliver(m)`: the core function of m's kind (`CollateralCallProjection.event_of/1`
      gives the event); a message already delivered is a duplicate and costs one fault.
    * `drop(m)`: no call; m leaves the network, one fault.

  Traces of `quint test` carry no action names: the action is read from the change of
  the model's environment (`network`, `delivered`, `faults`). A duplicate delivery
  names no message there; the delivered message whose application differs from the
  model on the fewest variables is taken (an exact match when there is one).

  `replay/2` compares the environment first: a mismatch is `{:not_schedulable, info}`,
  never a divergence. Then every lifecycle variable: a difference is `{:diverged,
  info}` with the differing variables. The `Veridian.Test.Replay` contract (`init/0`,
  `apply_action!/3`, `try_action/3`, `project/1`, `model_view/1`, `candidates/0`) is
  provided too.
  """

  alias Veridian.Collateral.{AgreementState, BalanceLifecycle, Lifecycle, SettlementLifecycle}
  alias Veridian.Test.CollateralCallProjection, as: Projection
  alias Veridian.Test.{Itf, Replay}

  # The instance constants of `collateral_call` (collateral_call.qnt :504-520).
  @max_faults 2
  @opening_balance Decimal.new("0.0000")
  @payers [:counterparty, :bank]
  @amounts [1, 2, 3]
  @confirmation_ids [0, 1]
  @balance_versions [
    %{"valuationDate" => 0, "knownAt" => 0, "amount" => 0},
    %{"valuationDate" => 0, "knownAt" => 1, "amount" => 1},
    %{"valuationDate" => 1, "knownAt" => 0, "amount" => 1}
  ]
  # The time of every step: the projection reads no time.
  @now ~U[2026-12-16 18:00:00.000000Z]

  @handlers %{
    collateral_call_issued: {Lifecycle, :record_collateral_call_issued},
    collateral_call_agreed: {Lifecycle, :record_collateral_call_agreed},
    collateral_call_disputed: {Lifecycle, :record_collateral_call_disputed},
    dispute_resolved: {Lifecycle, :record_dispute_resolved},
    collateral_call_cancelled: {Lifecycle, :record_collateral_call_cancelled},
    settlement_instructed: {SettlementLifecycle, :record_settlement_instructed},
    settlement_confirmed: {SettlementLifecycle, :record_settlement_confirmed},
    settlement_failed: {SettlementLifecycle, :record_settlement_failed},
    settlement_reinstructed: {SettlementLifecycle, :record_settlement_reinstructed},
    collateral_balance_reported: {BalanceLifecycle, :record_collateral_balance}
  }

  # ------------------------------------------------------------------
  # Replay contract
  # ------------------------------------------------------------------

  def init do
    %{
      core: AgreementState.new(Projection.agreement_ref(), @opening_balance),
      network: MapSet.new(),
      delivered: MapSet.new(),
      faults: 0,
      previous_collateral_calls: Projection.none_collateral_calls(),
      previous_settlements: Projection.none_settlements(),
      last_delivery: nil
    }
  end

  def project(s) do
    s.core
    |> Projection.project_state()
    |> Map.merge(%{
      "prevCollateralCalls" => s.previous_collateral_calls,
      "prevSettlements" => s.previous_settlements,
      "network" => s.network,
      "delivered" => s.delivered,
      "faults" => s.faults
    })
  end

  def model_view(state), do: Projection.model_view(state)

  def apply_action!(s, action, picks) do
    case step(s, action, Map.get(picks, :m)) do
      {:ok, s2} -> s2
      {:error, reason} -> raise ArgumentError, "#{action} not enabled: #{reason}"
    end
  end

  def try_action(s, action, picks) do
    case step(s, action, Map.get(picks, :m)) do
      {:ok, s2} -> {:ok, project(s2)}
      {:error, _} -> :error
    end
  end

  @doc "Every send, delivery and drop over the model's message universe (108 messages)."
  def candidates do
    for m <- messages(), action <- ["sendMsg", "deliver", "drop"], do: {action, %{m: m}}
  end

  @doc "The model's message universe (instance `collateral_call`)."
  def messages do
    calls = Projection.collateral_call_ids()
    settlements = Projection.settlement_ids()
    days = Projection.day_ordinals()

    Enum.concat([
      for(
        c <- calls,
        p <- @payers,
        d <- days,
        a <- @amounts,
        do:
          {:m_issued,
           %{"collateralCallId" => c, "payer" => p, "valuationDate" => d, "amount" => a}}
      ),
      for(c <- calls, do: {:m_agreed, %{"collateralCallId" => c}}),
      for(
        c <- calls,
        a <- @amounts,
        do: {:m_disputed, %{"collateralCallId" => c, "disputedAmount" => a}}
      ),
      for(
        c <- calls,
        a <- @amounts,
        do: {:m_resolved, %{"collateralCallId" => c, "agreedAmount" => a}}
      ),
      for(c <- calls, do: {:m_cancelled, %{"collateralCallId" => c}}),
      for(
        s <- settlements,
        c <- calls,
        a <- @amounts,
        do: {:m_instructed, %{"settlementId" => s, "collateralCallId" => c, "amount" => a}}
      ),
      for(
        s <- settlements,
        k <- @confirmation_ids,
        d <- days,
        do: {:m_confirmed, %{"settlementId" => s, "confRef" => k, "settledOn" => d}}
      ),
      for(s <- settlements, do: {:m_failed, %{"settlementId" => s}}),
      for(s <- settlements, do: {:m_reinstructed, %{"settlementId" => s}}),
      for(v <- @balance_versions, do: {:m_balance, v})
    ])
  end

  @doc """
  One model action on the adapter state: `{:ok, state}` or `{:error, reason}` when the
  action is not enabled. `m` nil is a send of a message already in the network (it
  changes nothing but the previous-state ghosts). Used by the store adapter to keep
  the environment and to infer the actions of the store replay (design note D).
  """
  def step(s, action, m) do
    s = %{
      s
      | previous_collateral_calls: Projection.collateral_calls(s.core),
        previous_settlements: Projection.settlements(s.core),
        last_delivery: nil
    }

    case action do
      "sendMsg" when m == nil ->
        {:ok, s}

      "sendMsg" ->
        {:ok, %{s | network: MapSet.put(s.network, m)}}

      "deliver" ->
        duplicate = MapSet.member?(s.delivered, m)

        cond do
          not MapSet.member?(s.network, m) ->
            {:error, "message not in the network"}

          duplicate and s.faults >= @max_faults ->
            {:error, "duplicate delivery beyond the fault budget"}

          true ->
            {:ok, deliver(s, m, duplicate)}
        end

      "drop" ->
        cond do
          not MapSet.member?(s.network, m) -> {:error, "message not in the network"}
          s.faults >= @max_faults -> {:error, "drop beyond the fault budget"}
          true -> {:ok, %{s | network: MapSet.delete(s.network, m), faults: s.faults + 1}}
        end

      other ->
        {:error, "unknown model action #{inspect(other)}"}
    end
  end

  defp deliver(s, m, duplicate) do
    {kind, event} = Projection.event_of(m)
    {module, function} = Map.fetch!(@handlers, kind)

    case apply(module, function, [s.core, event, @now]) do
      {:ok, core, outcome} ->
        %{
          s
          | core: core,
            delivered: MapSet.put(s.delivered, m),
            faults: if(duplicate, do: s.faults + 1, else: s.faults),
            last_delivery: {kind, outcome}
        }

      {:error, reason} ->
        raise ArgumentError,
              "the core refused the model message #{inspect(m)} as malformed: #{inspect(reason)}"
    end
  end

  # ------------------------------------------------------------------
  # Replay with the environment checked first
  # ------------------------------------------------------------------

  @doc """
  Replays a trace. Answers `{:ok, report}`, `{:diverged, info}` (lifecycle variables
  differ: `info.variables`, `info.step`, `info.action`, `info.details`) or
  `{:not_schedulable, info}` (`info.reason`). Option `extra_fault: true` starts with one
  fault too many (the negative control of the environment check).
  """
  def replay(path, opts \\ []) do
    [initial | states] = Itf.load!(path)
    s0 = init()
    s0 = if opts[:extra_fault], do: %{s0 | faults: 1}, else: s0
    report = %{steps: 0, actions: [], deliveries: []}

    with :ok <- check(s0, initial, 0, :init) do
      states
      |> Enum.with_index(1)
      |> Enum.reduce_while({:ok, s0, initial, report}, fn {state, i}, {:ok, s, before, r} ->
        case replay_step(s, before, state, i) do
          {:ok, s2, action} ->
            deliveries =
              if s2.last_delivery, do: [s2.last_delivery | r.deliveries], else: r.deliveries

            r = %{r | steps: i, actions: [action | r.actions], deliveries: deliveries}
            {:cont, {:ok, s2, state, r}}

          failure ->
            {:halt, failure}
        end
      end)
      |> case do
        {:ok, _s, _state, r} ->
          {:ok, %{r | actions: Enum.reverse(r.actions), deliveries: Enum.reverse(r.deliveries)}}

        failure ->
          failure
      end
    end
  end

  defp replay_step(s, before, state, i) do
    with {:ok, action, m} <- action_of(s, before, state, i),
         {:ok, s2} <- schedule(s, action, m, i),
         :ok <- check(s2, state, i, {action, m}) do
      {:ok, s2, {action, m}}
    end
  end

  @doc """
  The model action of step `i` (`before` and `state` decoded model states): named
  (`--mbt`), or read from the environment change. `{:ok, action, m}` or
  `{:not_schedulable, info}`. Shared with the store adapter, so one inference serves
  both replays (design note D).
  """
  def action_of(s, before, state, i) do
    added = MapSet.difference(state["network"], before["network"])
    removed = MapSet.difference(before["network"], state["network"])
    newly_delivered = MapSet.difference(state["delivered"], before["delivered"])

    case Map.fetch(state, "actionTaken") do
      {:ok, "sendMsg"} ->
        send_of(added, i)

      {:ok, action} when action in ["deliver", "drop"] ->
        {:ok, action, Map.fetch!(Replay.picks(state), :m)}

      {:ok, other} ->
        not_schedulable(i, "unknown model action #{inspect(other)}")

      :error ->
        inferred(s, state, added, removed, newly_delivered, i)
    end
  end

  defp send_of(added, i) do
    case MapSet.to_list(added) do
      [] ->
        {:ok, "sendMsg", nil}

      [m] ->
        {:ok, "sendMsg", m}

      several ->
        not_schedulable(i, "#{length(several)} messages added to the network in one step")
    end
  end

  defp inferred(s, state, added, removed, newly_delivered, i) do
    case {MapSet.to_list(added), MapSet.to_list(removed), MapSet.to_list(newly_delivered)} do
      {[m], [], []} -> {:ok, "sendMsg", m}
      {[], [m], []} -> {:ok, "drop", m}
      {[], [], [m]} -> {:ok, "deliver", m}
      {[], [], []} -> duplicate_or_resend(s, state, i)
      _ -> not_schedulable(i, "the environment changed in a way no single action explains")
    end
  end

  # No message added, removed or newly delivered: a send of a message already in the
  # network, or a duplicate delivery (one more fault).
  defp duplicate_or_resend(s, state, i) do
    if state["faults"] == s.faults + 1 do
      target = model_view(state)

      ranked =
        for m <- Enum.sort(MapSet.to_list(MapSet.intersection(s.delivered, s.network))),
            {:ok, s2} <- [step(s, "deliver", m)],
            do: {length(differing(project(s2), target, Projection.state_variables())), m}

      case Enum.min_by(ranked, &elem(&1, 0), fn -> nil end) do
        nil -> not_schedulable(i, "a duplicate delivery with no delivered message in the network")
        {_count, m} -> {:ok, "deliver", m}
      end
    else
      {:ok, "sendMsg", nil}
    end
  end

  defp schedule(s, action, m, i) do
    case step(s, action, m) do
      {:ok, s2} -> {:ok, s2}
      {:error, reason} -> not_schedulable(i, "#{action} #{inspect(m)}: #{reason}")
    end
  end

  # Environment first (a mismatch is not schedulable), then the lifecycle variables.
  defp check(s, state, i, action) do
    code = project(s)
    model = model_view(state)

    case differing(code, model, Projection.environment_variables()) do
      [] ->
        case differing(code, model, Projection.state_variables()) do
          [] ->
            :ok

          variables ->
            details =
              Enum.map_join(variables, "\n", fn v ->
                "  #{v}: model #{inspect(model[v])}\n  #{String.duplicate(" ", String.length(v))}  code  #{inspect(code[v])}"
              end)

            {:diverged, %{step: i, action: action, variables: variables, details: details}}
        end

      variables ->
        not_schedulable(
          i,
          "environment differs on #{Enum.join(variables, ", ")}: model " <>
            inspect(Map.take(model, variables)) <> ", code " <> inspect(Map.take(code, variables))
        )
    end
  end

  defp differing(code, model, variables), do: Enum.filter(variables, &(code[&1] != model[&1]))

  defp not_schedulable(i, reason), do: {:not_schedulable, %{step: i, reason: reason}}
end
