defmodule Veridian.Collateral.SettlementLifecycle do
  @moduledoc """
  The collateral settlement events of spec 32c-b as a pure state machine: instructed,
  confirmed, failed, re-instructed (`specs/collateral/32c-b-collateral-call-settlement.allium`;
  design note `docs/design/collateral-call-records-design.md` section C).

  One function per model handler of `models/collateral/collateral_call.qnt`
  (`hInstructed`, `hConfirmed`, `hFailed`, `hReinstructed`), with the model's guards in
  the model's order; the contract is the one of `Veridian.Collateral.Lifecycle`.
  A settlement that becomes settled records its balance contribution in the same step
  (D-146 G-Q2), and its collateral call is checked for full settlement
  (SettleFullySettledCollateralCall).
  """

  alias Veridian.Collateral.{AgreementState, Lifecycle}

  @doc "A transfer instructed for a collateral call (SettlementInstructed)."
  @spec record_settlement_instructed(AgreementState.t(), map(), DateTime.t()) ::
          AgreementState.result()
  def record_settlement_instructed(state, event, now),
    do: Lifecycle.finish(instructed(state, event, now), now)

  defp instructed(state, event, now) do
    fields = [settlement_ref: :reference, collateral_call_ref: :reference, amount: :amount]

    with :ok <- AgreementState.validate(state, event, fields) do
      s = event.settlement_ref
      collateral_call_ref = event.collateral_call_ref
      current = Map.get(state.settlements, s)
      collateral_call = Map.get(state.collateral_calls, collateral_call_ref)

      # model: collateral_call.hInstructed (known, same: R-6)
      known = current != nil

      same =
        known and current.collateral_call_ref == collateral_call_ref and
          Decimal.equal?(current.amount, event.amount)

      applicable = collateral_call != nil and collateral_call.status in [:agreed, :disputed]

      # spec: 32c-b-collateral-call-settlement#RecordSettlementInstructed
      # model: collateral_call.hInstructed (ok: the amount, with the live sum, within the agreed amount)
      ok =
        not known and applicable and Decimal.gt?(event.amount, 0) and
          not Decimal.gt?(
            event.amount,
            Decimal.sub(
              collateral_call.agreed_amount,
              AgreementState.live_sum(state, collateral_call_ref)
            )
          )

      cond do
        ok ->
          state |> put_instructed(event, now) |> apply_parked(s, now) |> Lifecycle.applied()

        same ->
          {:ok, state, :unchanged}

        true ->
          # spec: 32c-b-collateral-call-settlement#RecordSettlementInstructedException
          kind =
            cond do
              not applicable -> :event_not_applicable
              known -> :conflicting_settlement_event
              true -> :amount_above_agreed
            end

          reason = instruction_exception_reason()
          Lifecycle.exception(state, event, :settlement_instructed, s, kind, reason, now)
      end
    end
  end

  @doc false
  # The reason of RecordSettlementInstructedException, shared with the shell's check of a
  # settlement reference recorded under another agreement (Veridian.Collateral.References).
  def instruction_exception_reason,
    do:
      "instruction not applicable to its collateral call, above the agreed amount, or conflicting with a known settlement"

  defp put_instructed(state, event, now) do
    settlement = %{
      settlement_ref: event.settlement_ref,
      collateral_call_ref: event.collateral_call_ref,
      amount: event.amount,
      instruction_count: 1,
      confirmation_ref: nil,
      settled_on: nil,
      status: :pending,
      recorded_at: now
    }

    put_in(state.settlements[event.settlement_ref], settlement)
  end

  # R-4 (D-144 G-6): a parked confirmation of the settlement (not applied, not unmatched)
  # is applied at once. At most one exists (only the first confirmation is parked).
  defp apply_parked(state, s, now) do
    case Enum.filter(state.parked_confirmations, &(&1.settlement_ref == s and active?(&1))) do
      [] ->
        state

      [parked] ->
        parked_confirmations =
          Enum.map(state.parked_confirmations, fn p ->
            if p == parked, do: %{p | applied_at: now}, else: p
          end)

        %{state | parked_confirmations: parked_confirmations}
        |> settle(s, parked.confirmation_ref, parked.settled_on, now)

      several ->
        raise ArgumentError,
              "#{length(several)} parked confirmations for settlement #{s}: only the first is ever parked"
    end
  end

  defp active?(p), do: p.applied_at == nil and not p.unmatched

  @doc "A transfer confirmed by the source (SettlementConfirmed); the agreement is carried (G-6)."
  @spec record_settlement_confirmed(AgreementState.t(), map(), DateTime.t()) ::
          AgreementState.result()
  def record_settlement_confirmed(state, event, now),
    do: Lifecycle.finish(confirmed(state, event, now), now)

  defp confirmed(state, event, now) do
    fields = [
      agreement_ref: :agreement,
      settlement_ref: :reference,
      confirmation_ref: :reference,
      settled_on: :date
    ]

    with :ok <- AgreementState.validate(state, event, fields) do
      s = event.settlement_ref
      current = Map.get(state.settlements, s)
      collateral_call = current && Map.get(state.collateral_calls, current.collateral_call_ref)
      # Parked rows not yet applied (an unmatched one included: it still holds its key).
      waiting =
        Enum.filter(
          state.parked_confirmations,
          &(&1.settlement_ref == s and &1.applied_at == nil)
        )

      # model: collateral_call.hConfirmed (parkNew, parkSame, settledSame, apply)
      park_new = current == nil and waiting == []

      park_same =
        current == nil and
          Enum.any?(
            waiting,
            &(&1.confirmation_ref == event.confirmation_ref and &1.settled_on == event.settled_on)
          )

      settled_same =
        current != nil and current.status == :settled and
          current.confirmation_ref == event.confirmation_ref

      apply =
        current != nil and current.status in [:pending, :failed] and collateral_call != nil and
          collateral_call.status in [:agreed, :disputed]

      cond do
        apply ->
          # spec: 32c-b-collateral-call-settlement#RecordSettlementConfirmed
          # spec: 32c-b-collateral-call-settlement#RecordConfirmationAfterFailure
          state |> settle(s, event.confirmation_ref, event.settled_on, now) |> Lifecycle.applied()

        park_new ->
          # spec: 32c-b-collateral-call-settlement#ParkSettlementConfirmation
          parked = %{
            agreement_ref: event.agreement_ref,
            settlement_ref: s,
            confirmation_ref: event.confirmation_ref,
            settled_on: event.settled_on,
            received_at: now,
            applied_at: nil,
            unmatched: false
          }

          {:ok, %{state | parked_confirmations: state.parked_confirmations ++ [parked]}, :parked}

        park_same or settled_same ->
          # spec: 32c-b-collateral-call-settlement#RepeatSettlementConfirmed
          {:ok, state, :unchanged}

        true ->
          # spec: 32c-b-collateral-call-settlement#SettlementConfirmedException
          # (A settlement reference under another agreement: Veridian.Collateral.References.)
          reason =
            "transfer settled or parked under another confirmation, or its collateral call is no longer agreed or disputed"

          Lifecycle.exception(
            state,
            event,
            :settlement_confirmed,
            event.confirmation_ref,
            :conflicting_settlement_event,
            reason,
            now
          )
      end
    end
  end

  # The settlement becomes settled: its balance contribution is recorded in the same
  # step (D-146 G-Q2), then its collateral call is checked (SettleFullySettledCollateralCall).
  defp settle(state, s, confirmation_ref, settled_on, now) do
    settlement = Map.fetch!(state.settlements, s)
    collateral_call = Map.fetch!(state.collateral_calls, settlement.collateral_call_ref)

    contribution = %{
      settlement_ref: s,
      agreement_ref: state.agreement_ref,
      settled_on: settled_on,
      signed_amount: AgreementState.signed_amount(collateral_call.payer, settlement.amount),
      recorded_at: now
    }

    settled = %{
      settlement
      | status: :settled,
        confirmation_ref: confirmation_ref,
        settled_on: settled_on
    }

    %{
      state
      | settlements: Map.put(state.settlements, s, settled),
        balance_contributions: state.balance_contributions ++ [contribution]
    }
    |> AgreementState.settle_if_done(settlement.collateral_call_ref)
  end

  @doc "A transfer reported failed (SettlementFailed). Nothing settled is reversed (G-7)."
  @spec record_settlement_failed(AgreementState.t(), map(), DateTime.t()) ::
          AgreementState.result()
  def record_settlement_failed(state, event, now),
    do: Lifecycle.finish(failed(state, event, now), now)

  defp failed(state, event, now) do
    with :ok <- AgreementState.validate(state, event, settlement_ref: :reference) do
      s = event.settlement_ref

      # spec: 32c-b-collateral-call-settlement#RecordSettlementFailed
      # model: collateral_call.hFailed (ok)
      case Map.fetch(state.settlements, s) do
        {:ok, %{status: :pending} = settlement} ->
          Lifecycle.applied(put_in(state.settlements[s], %{settlement | status: :failed}))

        _ ->
          # spec: 32c-b-collateral-call-settlement#RecordSettlementFailedException
          reason = "failure for a transfer that is not pending; nothing reversed"

          Lifecycle.exception(
            state,
            event,
            :settlement_failed,
            s,
            :conflicting_settlement_event,
            reason,
            now
          )
      end
    end
  end

  @doc "A failed transfer instructed again on the same record (SettlementReinstructed, G-9)."
  @spec record_settlement_reinstructed(AgreementState.t(), map(), DateTime.t()) ::
          AgreementState.result()
  def record_settlement_reinstructed(state, event, now),
    do: Lifecycle.finish(reinstructed(state, event, now), now)

  defp reinstructed(state, event, now) do
    with :ok <- AgreementState.validate(state, event, settlement_ref: :reference) do
      s = event.settlement_ref

      failed_settlement =
        case Map.get(state.settlements, s) do
          %{status: :failed} = settlement -> settlement
          _ -> nil
        end

      collateral_call =
        failed_settlement &&
          Map.get(state.collateral_calls, failed_settlement.collateral_call_ref)

      applicable = collateral_call != nil and collateral_call.status in [:agreed, :disputed]

      # spec: 32c-b-collateral-call-settlement#RecordSettlementReinstructed
      # model: collateral_call.hReinstructed (ok; R-3 bound again, R-11 agreed or disputed)
      ok =
        applicable and
          not Decimal.gt?(
            Decimal.add(
              AgreementState.live_sum(state, collateral_call.collateral_call_ref),
              failed_settlement.amount
            ),
            collateral_call.agreed_amount
          )

      if ok do
        settlement = %{
          failed_settlement
          | status: :pending,
            instruction_count: failed_settlement.instruction_count + 1
        }

        Lifecycle.applied(put_in(state.settlements[s], settlement))
      else
        # spec: 32c-b-collateral-call-settlement#RecordSettlementReinstructedException (R-12)
        kind = if applicable, do: :amount_above_agreed, else: :event_not_applicable

        reason =
          "transfer not failed, collateral call not agreed or disputed, or re-instruction above the agreed amount"

        Lifecycle.exception(state, event, :settlement_reinstructed, s, kind, reason, now)
      end
    end
  end
end
