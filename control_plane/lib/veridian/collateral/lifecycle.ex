defmodule Veridian.Collateral.Lifecycle do
  @moduledoc """
  The collateral call events of spec 32c as a pure state machine: issued, agreed,
  disputed, dispute resolved, cancelled (`specs/collateral/32c-collateral-call-lifecycle.allium`;
  design note `docs/design/collateral-call-records-design.md` section C).

  The Quint model `models/collateral/collateral_call.qnt` is authoritative for this
  behaviour (D-055): each function is one model handler (`hIssued` to `hCancelled`),
  named after its Allium rule family, with the model's guards in the model's order.
  `test/veridian/collateral_call_replay_test.exs` replays the model's traces against it.

  Contract (as `Veridian.Graph`): the state is plain data (`AgreementState`); each
  function is one atomic step `(state, event, now)` and returns `{:ok, new_state,
  outcome}`, outcome `:applied`, `:parked`, `:unchanged` or `{:exception, kind,
  reason}`. A refused event is a lifecycle exception in the new state, never dropped
  and never `{:error, _}`. `{:error, {:invalid, field}}` only for a malformed event
  (wrong shape, more than 4 decimals), which the shell refuses before its transaction.
  Every step ends with the break re-evaluation the model does in every commit
  (`BalanceLifecycle.reevaluate_breaks/2`). No database, clock or process is touched.
  """

  alias Veridian.Collateral.{AgreementState, BalanceLifecycle}

  @issued_fields [
    collateral_call_ref: :reference,
    agreement_ref: :agreement,
    valuation_date: :date,
    payer: :payer,
    amount: :amount
  ]

  @doc "A collateral call reported issued (CollateralCallIssued)."
  @spec record_collateral_call_issued(AgreementState.t(), map(), DateTime.t()) ::
          AgreementState.result()
  def record_collateral_call_issued(state, event, now), do: finish(issued(state, event, now), now)

  defp issued(state, event, now) do
    with :ok <- AgreementState.validate(state, event, @issued_fields) do
      ref = event.collateral_call_ref

      # spec: 32c-collateral-call-lifecycle#RecordCollateralCallIssued
      # model: collateral_call.hIssued (ok)
      ok = not Map.has_key?(state.collateral_calls, ref) and Decimal.gt?(event.amount, 0)

      # model: collateral_call.hIssued (openSame, blocked; R-1 supersedable)
      open_same =
        for {open_ref, collateral_call} <- state.collateral_calls,
            AgreementState.open?(collateral_call.status),
            collateral_call.payer == event.payer and
              collateral_call.valuation_date == event.valuation_date,
            do: open_ref

      blocked = Enum.any?(open_same, &(not supersedable?(state, &1)))

      cond do
        not ok ->
          reason =
            if Map.has_key?(state.collateral_calls, ref),
              do: "collateral call reference already recorded",
              else: "amount not positive"

          # spec: 32c-collateral-call-lifecycle#RecordIssuedException
          exception(
            state,
            event,
            :collateral_call_issued,
            ref,
            :event_not_applicable,
            reason,
            now
          )

        blocked ->
          # spec: 32c-collateral-call-lifecycle#RecordDuplicateOpenCollateralCall
          # model: collateral_call.hIssued (dupRaised: applied and excepted)
          reason =
            "an open collateral call of the same key is agreed or has a live settlement; both stay open"

          state
          |> put_issued(event, now)
          |> exception(
            event,
            :collateral_call_issued,
            ref,
            :duplicate_open_collateral_call,
            reason,
            now
          )

        true ->
          # spec: 32c-collateral-call-lifecycle#SupersedeIssuedCollateralCall
          # spec: 32c-collateral-call-lifecycle#SupersedeDisputedCollateralCall
          state =
            Enum.reduce(open_same, state, fn r, acc ->
              update_in(acc.collateral_calls[r], &%{&1 | status: :superseded})
            end)

          applied(put_issued(state, event, now))
      end
    end
  end

  # R-1: supersede applies to issued and disputed collateral calls with no pending or
  # settled transfer.
  defp supersedable?(state, ref) do
    state.collateral_calls[ref].status in [:issued, :disputed] and
      not AgreementState.live_settlement?(state, ref)
  end

  defp put_issued(state, event, now) do
    collateral_call = %{
      collateral_call_ref: event.collateral_call_ref,
      agreement_ref: event.agreement_ref,
      valuation_date: event.valuation_date,
      payer: event.payer,
      amount: event.amount,
      disputed_amount: nil,
      agreed_amount: nil,
      status: :issued,
      recorded_at: now
    }

    put_in(state.collateral_calls[event.collateral_call_ref], collateral_call)
  end

  @doc "A collateral call reported agreed in full (CollateralCallAgreed)."
  @spec record_collateral_call_agreed(AgreementState.t(), map(), DateTime.t()) ::
          AgreementState.result()
  def record_collateral_call_agreed(state, event, now), do: finish(agreed(state, event, now), now)

  defp agreed(state, event, now) do
    with :ok <- AgreementState.validate(state, event, collateral_call_ref: :reference) do
      ref = event.collateral_call_ref

      # spec: 32c-collateral-call-lifecycle#RecordCollateralCallAgreed
      # model: collateral_call.hAgreed (ok)
      case Map.fetch(state.collateral_calls, ref) do
        {:ok, %{status: :issued} = collateral_call} ->
          applied(
            put_in(state.collateral_calls[ref], %{
              collateral_call
              | status: :agreed,
                agreed_amount: collateral_call.amount
            })
          )

        _ ->
          # spec: 32c-collateral-call-lifecycle#RecordAgreedException
          reason = "no issued collateral call with this reference"

          exception(
            state,
            event,
            :collateral_call_agreed,
            ref,
            :event_not_applicable,
            reason,
            now
          )
      end
    end
  end

  @doc "A collateral call disputed in part or in full (CollateralCallDisputed)."
  @spec record_collateral_call_disputed(AgreementState.t(), map(), DateTime.t()) ::
          AgreementState.result()
  def record_collateral_call_disputed(state, event, now),
    do: finish(disputed(state, event, now), now)

  defp disputed(state, event, now) do
    fields = [collateral_call_ref: :reference, disputed_amount: :amount]

    with :ok <- AgreementState.validate(state, event, fields) do
      ref = event.collateral_call_ref
      disputed = event.disputed_amount

      # spec: 32c-collateral-call-lifecycle#RecordCollateralCallDisputed
      # model: collateral_call.hDisputed (ok)
      case Map.fetch(state.collateral_calls, ref) do
        {:ok, %{status: :issued} = collateral_call} ->
          if Decimal.gt?(disputed, 0) and not Decimal.gt?(disputed, collateral_call.amount) do
            collateral_call = %{
              collateral_call
              | status: :disputed,
                disputed_amount: disputed,
                agreed_amount: Decimal.sub(collateral_call.amount, disputed)
            }

            applied(put_in(state.collateral_calls[ref], collateral_call))
          else
            disputed_exception(state, event, now)
          end

        _ ->
          disputed_exception(state, event, now)
      end
    end
  end

  # spec: 32c-collateral-call-lifecycle#RecordDisputedException
  defp disputed_exception(state, event, now) do
    reason =
      "no issued collateral call with this reference, or disputed amount outside 0 to the collateral call amount"

    exception(
      state,
      event,
      :collateral_call_disputed,
      event.collateral_call_ref,
      :event_not_applicable,
      reason,
      now
    )
  end

  @doc "A dispute resolved with the agreed amount (DisputeResolved)."
  @spec record_dispute_resolved(AgreementState.t(), map(), DateTime.t()) ::
          AgreementState.result()
  def record_dispute_resolved(state, event, now), do: finish(resolved(state, event, now), now)

  defp resolved(state, event, now) do
    fields = [collateral_call_ref: :reference, agreed_amount: :amount]

    with :ok <- AgreementState.validate(state, event, fields) do
      ref = event.collateral_call_ref
      agreed = event.agreed_amount

      # spec: 32c-collateral-call-lifecycle#RecordDisputeResolved
      # spec: 32c-collateral-call-lifecycle#RecordDisputeResolvedSettled
      # model: collateral_call.hResolved (ok; D-144 G-8: settled sum <= agreed <= amount, agreed > 0)
      ok =
        case Map.fetch(state.collateral_calls, ref) do
          {:ok, %{status: :disputed} = collateral_call} ->
            Decimal.gt?(agreed, 0) and not Decimal.gt?(agreed, collateral_call.amount) and
              not Decimal.gt?(AgreementState.settled_sum(state, ref), agreed)

          _ ->
            false
        end

      if ok do
        state
        |> update_in(
          [Access.key(:collateral_calls), ref],
          &%{&1 | status: :agreed, agreed_amount: agreed}
        )
        |> AgreementState.settle_if_done(ref)
        |> applied()
      else
        # spec: 32c-collateral-call-lifecycle#RecordDisputeResolvedException
        reason =
          "no disputed collateral call, or resolved amount outside the settled sum to the collateral call amount"

        exception(state, event, :dispute_resolved, ref, :amount_above_agreed, reason, now)
      end
    end
  end

  @doc "A collateral call withdrawn by the source (CollateralCallCancelled)."
  @spec record_collateral_call_cancelled(AgreementState.t(), map(), DateTime.t()) ::
          AgreementState.result()
  def record_collateral_call_cancelled(state, event, now),
    do: finish(cancelled(state, event, now), now)

  defp cancelled(state, event, now) do
    with :ok <- AgreementState.validate(state, event, collateral_call_ref: :reference) do
      ref = event.collateral_call_ref

      # spec: 32c-collateral-call-lifecycle#RecordCollateralCallCancelled
      # model: collateral_call.hCancelled (ok)
      case Map.fetch(state.collateral_calls, ref) do
        {:ok, %{status: status} = collateral_call} when status in [:issued, :disputed] ->
          if AgreementState.live_settlement?(state, ref) do
            cancelled_exception(state, event, now)
          else
            applied(put_in(state.collateral_calls[ref], %{collateral_call | status: :cancelled}))
          end

        _ ->
          cancelled_exception(state, event, now)
      end
    end
  end

  # spec: 32c-collateral-call-lifecycle#RecordCollateralCallCancelledException
  defp cancelled_exception(state, event, now) do
    reason = "collateral call is not issued or disputed, or a pending or settled transfer exists"

    exception(
      state,
      event,
      :collateral_call_cancelled,
      event.collateral_call_ref,
      :event_not_applicable,
      reason,
      now
    )
  end

  # ------------------------------------------------------------------
  # Shared endings: every step re-evaluates the breaks (model `commit` / `breaksOf`).
  # ------------------------------------------------------------------

  @event_names %{
    collateral_call_issued: "CollateralCallIssued",
    collateral_call_agreed: "CollateralCallAgreed",
    collateral_call_disputed: "CollateralCallDisputed",
    dispute_resolved: "DisputeResolved",
    collateral_call_cancelled: "CollateralCallCancelled",
    settlement_instructed: "SettlementInstructed",
    settlement_confirmed: "SettlementConfirmed",
    settlement_failed: "SettlementFailed",
    settlement_reinstructed: "SettlementReinstructed",
    collateral_balance_reported: "CollateralBalanceReported"
  }

  @doc false
  # The outcome of a step that a recording rule applied (breaks re-evaluated by finish/2).
  def applied(state), do: {:ok, state, :applied}

  @doc false
  # Records a lifecycle exception for `event` (its payload kept for the audit trail).
  def exception(state, event, event_kind, reference, kind, reason, now) do
    AgreementState.record_exception(
      state,
      %{
        event: Map.fetch!(@event_names, event_kind),
        event_kind: event_kind,
        payload: event,
        reference: reference,
        kind: kind,
        reason: reason
      },
      now
    )
  end

  @doc false
  # Ends a step: the breaks of every reported date are re-evaluated (model `breaksOf`).
  def finish({:ok, state, outcome}, now),
    do: {:ok, BalanceLifecycle.reevaluate_breaks(state, now), outcome}

  def finish({:error, _} = error, _now), do: error
end
