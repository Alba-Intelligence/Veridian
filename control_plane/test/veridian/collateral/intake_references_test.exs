defmodule Veridian.Collateral.IntakeReferencesTest do
  # Collateral call and settlement references are global: unique across all agreements
  # (specs 32c and 32c-b Vocabulary; owner, 2026-12-24). An event whose reference is
  # recorded under another agreement is a lifecycle exception with its receipt, filed
  # under the agreement the event belongs to; nothing else is written and nothing is
  # rolled back silently (audit findings H1, H2, M1 of plan step 8).
  use Veridian.DataCase, async: false

  alias Veridian.Collateral.{
    BalanceContribution,
    CollateralCall,
    CollateralSettlement,
    Intake,
    LifecycleEventReceipt,
    LifecycleException,
    ParkedConfirmation
  }

  alias Veridian.Reconciliation.ReconciliationBreak
  alias Veridian.Test.ManualClock

  @a "AGREEMENT-A"
  @b "AGREEMENT-B"
  @source "collateral-system-test"
  @day ~D[2026-12-15]
  @start ~U[2026-12-16 18:00:00.000000Z]
  @other_agreement "settlement reference recorded under another agreement"

  setup do
    {:ok, pid} = ManualClock.start_link(start: @start)
    %{clock: ManualClock.clock(pid)}
  end

  defp amount(text), do: Decimal.new(text)

  defp issued(collateral_call_ref, agreement) do
    %{
      collateral_call_ref: collateral_call_ref,
      agreement_ref: agreement,
      valuation_date: @day,
      payer: :counterparty,
      amount: amount("20000.0000")
    }
  end

  defp instructed(settlement, collateral_call_ref),
    do: %{
      settlement_ref: settlement,
      collateral_call_ref: collateral_call_ref,
      amount: amount("5000.0000")
    }

  defp confirmed(settlement, confirmation, agreement),
    do: %{
      agreement_ref: agreement,
      settlement_ref: settlement,
      confirmation_ref: confirmation,
      settled_on: @day
    }

  defp record(context, intake_function, event),
    do: apply(Intake, intake_function, [@source, event, [clock: context.clock]])

  defp agreed!(context, collateral_call_ref, agreement) do
    {:ok, :applied} =
      record(context, :collateral_call_issued, issued(collateral_call_ref, agreement))

    {:ok, :applied} =
      record(context, :collateral_call_agreed, %{collateral_call_ref: collateral_call_ref})
  end

  defp count(resource), do: length(Ash.read!(resource))

  # The one exception written, with its receipt: both under `agreement`, linked.
  defp only_exception!(agreement) do
    [exception] = Ash.read!(LifecycleException)
    receipt = Ash.get!(LifecycleEventReceipt, exception.event_receipt_id)
    assert exception.agreement_ref == agreement and receipt.agreement_ref == agreement
    assert receipt.outcome == :exception and receipt.source == @source
    {exception, receipt}
  end

  describe "a collateral call reference recorded under another agreement (H1)" do
    test "is an exception with its receipt; the first collateral call is untouched", context do
      {:ok, :applied} = record(context, :collateral_call_issued, issued("CC-A", @a))

      assert {:ok,
              {:exception, :event_not_applicable,
               "collateral call reference already recorded under another agreement"}} =
               record(context, :collateral_call_issued, issued("CC-A", @b))

      {exception, receipt} = only_exception!(@b)
      assert exception.event == "CollateralCallIssued" and exception.reference == "CC-A"
      assert exception.kind == :event_not_applicable
      assert receipt.event_kind == :collateral_call_issued
      assert receipt.payload["agreement_ref"] == @b

      # Nothing else: one collateral call, still under A, still issued.
      assert [%{agreement_ref: @a, status: :issued}] = Ash.read!(CollateralCall)
      assert count(LifecycleEventReceipt) == 2
      {:ok, state_b} = Intake.agreement_state(@b)
      assert state_b.collateral_calls == %{}
      assert [%{reference: "CC-A", kind: :event_not_applicable}] = state_b.lifecycle_exceptions
      {:ok, state_a} = Intake.agreement_state(@a)
      assert state_a.lifecycle_exceptions == []
    end
  end

  describe "a settlement reference recorded under another agreement (H2)" do
    setup context do
      agreed!(context, "CC-A", @a)
      agreed!(context, "CC-B", @b)
      :ok
    end

    test "an instruction for another agreement's collateral call conflicts", context do
      {:ok, :applied} = record(context, :settlement_instructed, instructed("ST-A", "CC-A"))

      assert {:ok, {:exception, :conflicting_settlement_event, _reason}} =
               record(context, :settlement_instructed, instructed("ST-A", "CC-B"))

      {exception, receipt} = only_exception!(@b)
      assert exception.event == "SettlementInstructed" and exception.reference == "ST-A"
      assert receipt.event_kind == :settlement_instructed and receipt.settlement_ref == "ST-A"

      [settlement] = Ash.read!(CollateralSettlement)
      collateral_call = Ash.get!(CollateralCall, settlement.collateral_call_id)
      assert collateral_call.collateral_call_ref == "CC-A" and settlement.status == :pending
      assert count(BalanceContribution) == 0 and count(LifecycleEventReceipt) == 6
    end

    test "for a collateral call not agreed or disputed it is not applicable, as the spec orders",
         context do
      {:ok, :applied} = record(context, :settlement_instructed, instructed("ST-A", "CC-A"))
      # Payer bank: CC-B (counterparty pays, same day) is already open under B, so
      # the same key would be a duplicate open collateral call.
      {:ok, :applied} =
        record(context, :collateral_call_issued, %{issued("CC-C", @b) | payer: :bank})

      assert {:ok, {:exception, :event_not_applicable, _reason}} =
               record(context, :settlement_instructed, instructed("ST-A", "CC-C"))

      assert count(CollateralSettlement) == 1
    end

    # obligation: rule-failure.RecordSettlementInstructed.4
    test "an instruction whose confirmation is parked under another agreement conflicts",
         context do
      {:ok, :parked} = record(context, :settlement_confirmed, confirmed("ST-X", "CF-X", @a))

      assert {:ok, {:exception, :conflicting_settlement_event, _reason}} =
               record(context, :settlement_instructed, instructed("ST-X", "CC-B"))

      only_exception!(@b)
      assert count(CollateralSettlement) == 0 and count(BalanceContribution) == 0

      assert [%{agreement_ref: @a, applied_at: nil, unmatched: false}] =
               Ash.read!(ParkedConfirmation)
    end
  end

  describe "a confirmation naming another agreement than its settlement's (M1)" do
    setup context do
      agreed!(context, "CC-A", @a)
      {:ok, :applied} = record(context, :settlement_instructed, instructed("ST-A", "CC-A"))
      :ok
    end

    defp mismatch!(context, event) do
      assert {:ok, {:exception, :conflicting_settlement_event, @other_agreement}} =
               record(context, :settlement_confirmed, event)

      {exception, receipt} = only_exception!(@b)

      assert exception.event == "SettlementConfirmed" and
               exception.reference == event.confirmation_ref

      assert receipt.settlement_ref == "ST-A" and
               receipt.confirmation_ref == event.confirmation_ref

      # Never parked under the agreement the event names.
      assert count(ParkedConfirmation) == 0
    end

    # obligation: rule-failure.RecordSettlementConfirmed.2
    test "a pending settlement is not settled", context do
      mismatch!(context, confirmed("ST-A", "CF-A", @b))
      assert [%{status: :pending, confirmation_ref: nil}] = Ash.read!(CollateralSettlement)
      assert count(BalanceContribution) == 0
    end

    # obligation: rule-failure.RecordConfirmationAfterFailure.2
    test "a failed settlement is not settled", context do
      {:ok, :applied} = record(context, :settlement_failed, %{settlement_ref: "ST-A"})
      mismatch!(context, confirmed("ST-A", "CF-A", @b))
      assert [%{status: :failed}] = Ash.read!(CollateralSettlement)
      assert count(BalanceContribution) == 0
    end

    # obligation: rule-failure.RepeatSettlementConfirmed.2
    test "the same confirmation of a settled settlement is not a duplicate", context do
      {:ok, :applied} = record(context, :settlement_confirmed, confirmed("ST-A", "CF-A", @a))
      mismatch!(context, confirmed("ST-A", "CF-A", @b))
      assert [%{status: :settled, confirmation_ref: "CF-A"}] = Ash.read!(CollateralSettlement)
      assert count(BalanceContribution) == 1
    end
  end

  test "a confirmation parked under one agreement is not parked again under another", context do
    {:ok, :parked} = record(context, :settlement_confirmed, confirmed("ST-X", "CF-X", @a))

    assert {:ok, {:exception, :conflicting_settlement_event, @other_agreement}} =
             record(context, :settlement_confirmed, confirmed("ST-X", "CF-X", @b))

    only_exception!(@b)
    assert [%{agreement_ref: @a}] = Ash.read!(ParkedConfirmation)
    assert count(ReconciliationBreak) == 0 and count(CollateralSettlement) == 0
  end
end
