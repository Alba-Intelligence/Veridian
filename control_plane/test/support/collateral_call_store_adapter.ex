defmodule Veridian.Test.CollateralCallStoreAdapter do
  @moduledoc """
  Drives `Veridian.Collateral.Intake` on Postgres with the actions of
  `models/collateral/collateral_call.qnt` (design note collateral-call-records-design.md
  section D, task F-8). Test support; the test module uses `Veridian.DataCase`.

  The action mapping is the pure adapter's (`Veridian.Test.CollateralCallAdapter`):

    * `sendMsg(m)` and `drop(m)` call nothing (the message has not reached Veridian);
    * `deliver(m)` calls the `Intake` function of m's kind (a duplicate delivery calls
      it again with the same payload), as the source adapter granted
      `collateral.lifecycle.record` in the test configuration (D-146 G-Q5, not faked).

  The store adapter does not infer actions on its own: it keeps a pure adapter state
  beside the database and asks `CollateralCallAdapter.action_of/4` for each step's
  action, so one inference serves both replays (design note D). The pure state also
  keeps the environment (`network`, `delivered`, `faults`, test bookkeeping, not code
  under test) and decides whether an action is enabled.

  The lifecycle variables are projected from the database after every step:
  `Intake.agreement_state/1` loads the agreement's rows (`Veridian.Collateral.Rows`),
  and `excMsgs` and `dupKeys` read every `LifecycleException` row through its receipt,
  those of no agreement included (an event naming an unknown collateral call is stored
  with no agreement). The projection is `CollateralCallProjection.project_state/1`, the
  same as the pure replay's. `prevCollateralCalls` and `prevSettlements` are the
  database's projection before the step.

  Besides the model's variables, the outcome `Intake` returns for a delivery is compared
  with the pure core's for the same message (variable `"outcome"`), so the receipt's
  outcome cannot drift from the core's.

  Fakes: only the clock (`Veridian.Test.ManualClock`), advanced one second per delivery,
  so `recorded_at` is deterministic and strictly increasing.
  """

  alias Veridian.Collateral.{Events, Intake, LifecycleEventReceipt, LifecycleException}
  alias Veridian.Test.CollateralCallAdapter, as: PureAdapter
  alias Veridian.Test.CollateralCallProjection, as: Projection
  alias Veridian.Test.{Itf, ManualClock}

  require Ash.Query

  # The source adapter granted collateral.lifecycle.record in config/test.exs.
  @source "collateral-system-test"
  @start ~U[2026-12-16 18:00:00.000000Z]
  @delivery_ms 1_000

  @intake_functions ~w(collateral_call_issued collateral_call_agreed collateral_call_disputed
                       dispute_resolved collateral_call_cancelled settlement_instructed
                       settlement_confirmed settlement_failed settlement_reinstructed
                       collateral_balance_reported)a

  @collateral_tables """
  TRUNCATE collateral_lifecycle_exceptions, collateral_lifecycle_event_receipts,
    collateral_balance_contributions, collateral_settlements, collateral_calls,
    parked_confirmations, collateral_balance_versions, reconciliation_breaks
  """

  # ------------------------------------------------------------------
  # Replay contract (init/0, apply_action!/3, project/1, model_view/1). There is no
  # try_action/3 or candidates/0: the store replays the pure adapter's inference.
  # ------------------------------------------------------------------

  @doc """
  Empties the collateral tables and starts a clock. Option `lose_deliveries: true`
  never calls `Intake` (the negative control: a store that loses every event).
  """
  def init(opts \\ []) do
    Ecto.Adapters.SQL.query!(Veridian.Repo, @collateral_tables, [])
    {:ok, clock_pid} = ManualClock.start_link(start: @start)

    %{
      pure: PureAdapter.init(),
      clock: ManualClock.clock(clock_pid),
      clock_pid: clock_pid,
      lose_deliveries: Keyword.get(opts, :lose_deliveries, false),
      previous_collateral_calls: Projection.none_collateral_calls(),
      previous_settlements: Projection.none_settlements(),
      last_delivery: nil
    }
  end

  def project(s) do
    state = stored_state()

    state
    |> Projection.project_state()
    |> Map.merge(%{
      "prevCollateralCalls" => s.previous_collateral_calls,
      "prevSettlements" => s.previous_settlements,
      "network" => s.pure.network,
      "delivered" => s.pure.delivered,
      "faults" => s.pure.faults
    })
  end

  def model_view(state), do: Projection.model_view(state)

  def apply_action!(s, action, picks) do
    case step(s, action, Map.get(picks, :m)) do
      {:ok, s2} -> s2
      {:error, reason} -> raise ArgumentError, "#{action} not enabled: #{reason}"
    end
  end

  # The agreement's rows as an AgreementState, with every lifecycle exception stored.
  defp stored_state do
    {:ok, state} = Intake.agreement_state(Projection.agreement_ref())
    %{state | lifecycle_exceptions: stored_exceptions()}
  end

  # Every LifecycleException row (of the agreement or of none), with its receipt's
  # payload decoded by the event kind, as the projection reads them.
  defp stored_exceptions do
    exceptions = Ash.read!(LifecycleException)
    receipt_ids = exceptions |> Enum.map(& &1.event_receipt_id) |> Enum.uniq()

    receipts =
      LifecycleEventReceipt
      |> Ash.Query.filter(id in ^receipt_ids)
      |> Ash.read!()
      |> Map.new(&{&1.id, &1})

    Enum.map(exceptions, fn exception ->
      receipt = Map.fetch!(receipts, exception.event_receipt_id)

      %{
        event_kind: receipt.event_kind,
        payload: Events.decode(receipt.event_kind, receipt.payload),
        kind: exception.kind
      }
    end)
  end

  # One model action: the pure state decides whether it is enabled and keeps the
  # environment; a delivery is then recorded through Intake.
  defp step(s, action, m) do
    before = stored_state()

    with {:ok, pure} <- PureAdapter.step(s.pure, action, m) do
      s = %{
        s
        | pure: pure,
          previous_collateral_calls: Projection.collateral_calls(before),
          previous_settlements: Projection.settlements(before),
          last_delivery: nil
      }

      if action == "deliver", do: {:ok, deliver(s, m)}, else: {:ok, s}
    end
  end

  defp deliver(%{lose_deliveries: true} = s, _m), do: s

  defp deliver(s, m) do
    :ok = ManualClock.advance(s.clock_pid, @delivery_ms)
    {kind, event} = Projection.event_of(m)

    unless kind in @intake_functions do
      raise ArgumentError, "no Intake function for the event kind #{inspect(kind)}"
    end

    case apply(Intake, kind, [@source, event, [clock: s.clock]]) do
      {:ok, outcome} ->
        %{s | last_delivery: {kind, outcome}}

      {:error, reason} ->
        raise ArgumentError,
              "Intake refused the model message #{inspect(m)}: #{inspect(reason)}"
    end
  end

  # ------------------------------------------------------------------
  # Replay with the environment checked first
  # ------------------------------------------------------------------

  @doc """
  Replays a trace on the database. Answers `{:ok, report}`, `{:diverged, info}`
  (`info.variables`, `info.step`, `info.action`, `info.details`) or
  `{:not_schedulable, info}` (`info.reason`), as `CollateralCallAdapter.replay/2`.
  Options: `extra_fault: true` starts with one fault too many (negative control of the
  environment check); `lose_deliveries: true` (see `init/1`).
  """
  def replay(path, opts \\ []) do
    [initial | states] = Itf.load!(path)
    s0 = init(opts)
    s0 = if opts[:extra_fault], do: put_in(s0.pure.faults, 1), else: s0

    try do
      with :ok <- check(s0, initial, 0, :init) do
        states
        |> Enum.with_index(1)
        |> Enum.reduce_while({:ok, s0, initial, %{steps: 0, deliveries: []}}, fn
          {state, i}, {:ok, s, before, report} ->
            case replay_step(s, before, state, i) do
              {:ok, s2} ->
                deliveries =
                  if s2.last_delivery,
                    do: [s2.last_delivery | report.deliveries],
                    else: report.deliveries

                {:cont, {:ok, s2, state, %{report | steps: i, deliveries: deliveries}}}

              failure ->
                {:halt, failure}
            end
        end)
        |> case do
          {:ok, _s, _state, report} ->
            {:ok, %{report | deliveries: Enum.reverse(report.deliveries)}}

          failure ->
            failure
        end
      end
    after
      Agent.stop(s0.clock_pid)
    end
  end

  defp replay_step(s, before, state, i) do
    with {:ok, action, m} <- PureAdapter.action_of(s.pure, before, state, i),
         {:ok, s2} <- schedule(s, action, m, i),
         :ok <- check(s2, state, i, {action, m}) do
      {:ok, s2}
    end
  end

  defp schedule(s, action, m, i) do
    case step(s, action, m) do
      {:ok, s2} -> {:ok, s2}
      {:error, reason} -> not_schedulable(i, "#{action} #{inspect(m)}: #{reason}")
    end
  end

  # Environment first (a mismatch is not schedulable), then the lifecycle variables and
  # the outcome of the delivery.
  defp check(s, state, i, action) do
    code = s |> project() |> Map.put("outcome", s.last_delivery)
    model = state |> model_view() |> Map.put("outcome", s.pure.last_delivery)
    environment = Projection.environment_variables()

    case differing(code, model, environment) do
      [] ->
        case differing(code, model, Projection.state_variables() ++ ["outcome"]) do
          [] -> :ok
          variables -> {:diverged, divergence(i, action, variables, code, model)}
        end

      variables ->
        not_schedulable(
          i,
          "environment differs on #{Enum.join(variables, ", ")}: model " <>
            inspect(Map.take(model, variables)) <> ", code " <> inspect(Map.take(code, variables))
        )
    end
  end

  defp divergence(i, action, variables, code, model) do
    details =
      Enum.map_join(variables, "\n", fn v ->
        pad = String.duplicate(" ", String.length(v))
        "  #{v}: model #{inspect(model[v])}\n  #{pad}  store #{inspect(code[v])}"
      end)

    %{step: i, action: action, variables: variables, details: details}
  end

  defp differing(code, model, variables), do: Enum.filter(variables, &(code[&1] != model[&1]))

  defp not_schedulable(i, reason), do: {:not_schedulable, %{step: i, reason: reason}}
end
