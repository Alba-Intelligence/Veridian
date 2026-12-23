defmodule Veridian.Collateral.References do
  @moduledoc """
  Part of `Veridian.Collateral.Intake`: the agreement an event belongs to, and the
  check that the collateral call or settlement reference it names is not recorded under
  another agreement.

  Collateral call and settlement references are global: unique across all agreements
  (specs 32c and 32c-b Vocabulary, `recorded_under_other_agreement` of 32c-b; owner,
  2026-12-24). The pure core sees one agreement's state only, so the shell asks here,
  before the core runs, whether the event's reference belongs to another agreement. If
  it does, the event is a lifecycle exception of the agreement the event belongs to,
  written with its receipt like any other exception (`Rows.write/4`), and nothing else
  changes: never a second row, never a silent rollback.

  Reads take no lock: a collateral call's agreement, a settlement's collateral call
  and a parked confirmation's agreement never change, and no row is deleted, so what
  is read stays true. Two agreements recording the same new reference at once both
  pass this check; the unique index then refuses the second insert, that event is
  rolled back and returns `{:error, _}`, and its next delivery is this exception.
  """

  require Ash.Query

  alias Veridian.Collateral.{
    AgreementState,
    CollateralCall,
    CollateralSettlement,
    Events,
    Lifecycle,
    ParkedConfirmation,
    SettlementLifecycle
  }

  @collateral_call_reason "collateral call reference already recorded under another agreement"
  @settlement_reason "settlement reference recorded under another agreement"

  @doc """
  The agreement of an event: the one it names, else the one of the collateral call it
  names, else (an instruction for an unknown collateral call, or an event naming only a
  settlement) the one of the settlement it names; nil when they resolve to none.
  """
  @spec agreement_of(Events.kind(), map()) :: String.t() | nil
  def agreement_of(_kind, %{agreement_ref: agreement_ref}), do: agreement_ref

  def agreement_of(kind, event) do
    by_collateral_call = event |> Map.get(:collateral_call_ref) |> collateral_call_agreement()

    cond do
      by_collateral_call != nil ->
        by_collateral_call

      kind == :settlement_instructed or not Map.has_key?(event, :collateral_call_ref) ->
        settlement_agreement(Map.get(event, :settlement_ref))

      true ->
        nil
    end
  end

  @doc "The agreement of a collateral call reference; nil when no collateral call has it."
  @spec collateral_call_agreement(String.t() | nil) :: String.t() | nil
  def collateral_call_agreement(nil), do: nil

  def collateral_call_agreement(collateral_call_ref) do
    query = CollateralCall |> Ash.Query.filter(collateral_call_ref == ^collateral_call_ref)

    case Ash.read_one!(query) do
      nil -> nil
      collateral_call -> collateral_call.agreement_ref
    end
  end

  defp settlement_agreement(nil), do: nil

  defp settlement_agreement(settlement_ref) do
    query =
      CollateralSettlement
      |> Ash.Query.filter(settlement_ref == ^settlement_ref)
      |> Ash.Query.load(:collateral_call)

    case Ash.read_one!(query) do
      nil -> nil
      settlement -> settlement.collateral_call.agreement_ref
    end
  end

  @doc """
  The lifecycle exception of an event whose reference is recorded under another
  agreement than `state`'s, as the core returns a step (`{:ok, new_state, outcome}`);
  `:none` when the reference is free or `state`'s own (the core then applies the event).

    * CollateralCallIssued: the collateral call reference under another agreement:
      event_not_applicable (32c RecordIssuedException).
    * SettlementInstructed: the settlement reference under another agreement (its
      settlement, or a parked confirmation): conflicting_settlement_event when the
      collateral call is agreed or disputed; otherwise `:none`, and the core records
      event_not_applicable and writes nothing else (32c-b
      RecordSettlementInstructedException orders the kinds so).
    * SettlementConfirmed: the settlement reference under another agreement than the
      one the confirmation names: conflicting_settlement_event, never parked (32c-b
      SettlementConfirmedException).

  The other events name no reference that another agreement could hold: their
  agreement is found through the reference itself.
  """
  @spec foreign_reference(Events.kind(), map(), AgreementState.t(), DateTime.t()) ::
          {:ok, AgreementState.t(), AgreementState.outcome()} | :none
  def foreign_reference(:collateral_call_issued, event, state, now) do
    if other_agreement?(collateral_call_agreement(event.collateral_call_ref), state) do
      Lifecycle.exception(
        state,
        event,
        :collateral_call_issued,
        event.collateral_call_ref,
        :event_not_applicable,
        @collateral_call_reason,
        now
      )
    else
      :none
    end
  end

  def foreign_reference(:settlement_instructed, event, state, now) do
    collateral_call = Map.get(state.collateral_calls, event.collateral_call_ref)
    applicable = collateral_call != nil and collateral_call.status in [:agreed, :disputed]

    if applicable and settlement_under_other_agreement?(event.settlement_ref, state) do
      Lifecycle.exception(
        state,
        event,
        :settlement_instructed,
        event.settlement_ref,
        :conflicting_settlement_event,
        SettlementLifecycle.instruction_exception_reason(),
        now
      )
    else
      :none
    end
  end

  def foreign_reference(:settlement_confirmed, event, state, now) do
    if settlement_under_other_agreement?(event.settlement_ref, state) do
      Lifecycle.exception(
        state,
        event,
        :settlement_confirmed,
        event.confirmation_ref,
        :conflicting_settlement_event,
        @settlement_reason,
        now
      )
    else
      :none
    end
  end

  def foreign_reference(_kind, _event, _state, _now), do: :none

  # 32c-b recorded_under_other_agreement: the settlement of the reference belongs to
  # another agreement, or (with no settlement) a parked confirmation of it does.
  defp settlement_under_other_agreement?(settlement_ref, state) do
    case settlement_agreement(settlement_ref) do
      nil ->
        ParkedConfirmation
        |> Ash.Query.filter(settlement_ref == ^settlement_ref)
        |> Ash.read!()
        |> Enum.any?(&other_agreement?(&1.agreement_ref, state))

      agreement_ref ->
        other_agreement?(agreement_ref, state)
    end
  end

  defp other_agreement?(nil, _state), do: false
  defp other_agreement?(agreement_ref, state), do: agreement_ref != state.agreement_ref
end
