defmodule Veridian.Collateral.SettlementLifecycleTest do
  # One test per settlement rule of specs/collateral/32c-b-collateral-call-settlement.allium
  # (and SettleFullySettledCollateralCall of 32c), against the pure core (design note
  # collateral-call-records-design.md section C; model collateral_call.qnt hInstructed,
  # hConfirmed, hFailed, hReinstructed).
  use ExUnit.Case, async: true

  alias Veridian.Collateral.{AgreementState, Lifecycle, SettlementLifecycle}

  @agreement "AGREEMENT-A"
  @now ~U[2026-12-16 18:00:00.000000Z]
  @day ~D[2026-12-15]

  defp amount(text), do: Decimal.new(text)
  defp ok!({:ok, state, _outcome}), do: state

  # An agreed collateral call CC-A of 20,000 paid by `payer`.
  defp agreed_state(payer \\ :counterparty, value \\ "20000.0000") do
    issued = %{
      collateral_call_ref: "CC-A",
      agreement_ref: @agreement,
      valuation_date: @day,
      payer: payer,
      amount: amount(value)
    }

    AgreementState.new(@agreement, amount("0"))
    |> then(&ok!(Lifecycle.record_collateral_call_issued(&1, issued, @now)))
    |> then(
      &ok!(Lifecycle.record_collateral_call_agreed(&1, %{collateral_call_ref: "CC-A"}, @now))
    )
  end

  defp instructed(settlement, value, ref \\ "CC-A"),
    do: %{settlement_ref: settlement, collateral_call_ref: ref, amount: amount(value)}

  defp confirmed(settlement, confirmation, day \\ @day) do
    %{
      agreement_ref: @agreement,
      settlement_ref: settlement,
      confirmation_ref: confirmation,
      settled_on: day
    }
  end

  defp instruct(state, settlement, value),
    do:
      ok!(
        SettlementLifecycle.record_settlement_instructed(
          state,
          instructed(settlement, value),
          @now
        )
      )

  defp confirm(state, settlement, confirmation),
    do:
      ok!(
        SettlementLifecycle.record_settlement_confirmed(
          state,
          confirmed(settlement, confirmation),
          @now
        )
      )

  defp fail(state, settlement),
    do:
      ok!(
        SettlementLifecycle.record_settlement_failed(state, %{settlement_ref: settlement}, @now)
      )

  defp settlement(state, ref), do: state.settlements[ref]
  defp collateral_call_status(state), do: state.collateral_calls["CC-A"].status

  describe "RecordSettlementInstructed" do
    # obligation: rule-success.RecordSettlementInstructed
    # obligation: rule-failure.RecordSettlementInstructedException.1
    test "an instruction for an agreed collateral call creates a pending settlement, instruction count 1" do
      assert {:ok, state, :applied} =
               SettlementLifecycle.record_settlement_instructed(
                 agreed_state(),
                 instructed("ST-A", "20000.0000"),
                 @now
               )

      s = settlement(state, "ST-A")
      assert s.status == :pending and s.instruction_count == 1
      assert s.confirmation_ref == nil and s.settled_on == nil
      assert state.balance_contributions == []
    end

    test "the undisputed part of a disputed collateral call moves (Q-07)" do
      state = AgreementState.new(@agreement, amount("0"))

      issued = %{
        collateral_call_ref: "CC-A",
        agreement_ref: @agreement,
        valuation_date: @day,
        payer: :counterparty,
        amount: amount("30000.0000")
      }

      state = ok!(Lifecycle.record_collateral_call_issued(state, issued, @now))
      event = %{collateral_call_ref: "CC-A", disputed_amount: amount("10000.0000")}
      state = ok!(Lifecycle.record_collateral_call_disputed(state, event, @now))

      assert {:ok, _, :applied} =
               SettlementLifecycle.record_settlement_instructed(
                 state,
                 instructed("ST-A", "20000.0000"),
                 @now
               )

      assert {:ok, _, {:exception, :amount_above_agreed, _}} =
               SettlementLifecycle.record_settlement_instructed(
                 state,
                 instructed("ST-A", "30000.0000"),
                 @now
               )
    end

    test "an instruction that finds a parked confirmation is settled at once (R-4)" do
      state = agreed_state()

      assert {:ok, state, :parked} =
               SettlementLifecycle.record_settlement_confirmed(
                 state,
                 confirmed("ST-A", "CF-A"),
                 @now
               )

      assert {:ok, state, :applied} =
               SettlementLifecycle.record_settlement_instructed(
                 state,
                 instructed("ST-A", "20000.0000"),
                 @now
               )

      s = settlement(state, "ST-A")
      assert s.status == :settled and s.confirmation_ref == "CF-A" and s.settled_on == @day
      assert [%{applied_at: @now, unmatched: false}] = state.parked_confirmations
      assert [%{settlement_ref: "ST-A"}] = state.balance_contributions
      assert collateral_call_status(state) == :settled
    end
  end

  describe "RecordSettlementInstructedException" do
    # obligation: rule-failure.RecordSettlementInstructed.3
    test "a repeat of the same instruction changes nothing and records no exception (R-6)" do
      state = instruct(agreed_state(), "ST-A", "10000.0000")

      assert {:ok, ^state, :unchanged} =
               SettlementLifecycle.record_settlement_instructed(
                 state,
                 instructed("ST-A", "10000.0000"),
                 @now
               )
    end

    # obligation: rule-success.RecordSettlementInstructedException
    test "a different instruction for a known settlement is a conflicting_settlement_event" do
      state = instruct(agreed_state(), "ST-A", "10000.0000")

      assert {:ok, state, {:exception, :conflicting_settlement_event, _}} =
               SettlementLifecycle.record_settlement_instructed(
                 state,
                 instructed("ST-A", "5000.0000"),
                 @now
               )

      assert settlement(state, "ST-A").amount == amount("10000.0000")
      assert [%{event: "SettlementInstructed", reference: "ST-A"}] = state.lifecycle_exceptions
    end

    # obligation: rule-failure.RecordSettlementInstructed.2
    test "an instruction above the agreed amount less the live sum is amount_above_agreed (R-8)" do
      state = instruct(agreed_state(), "ST-A", "15000.0000")

      assert {:ok, state, {:exception, :amount_above_agreed, _}} =
               SettlementLifecycle.record_settlement_instructed(
                 state,
                 instructed("ST-B", "10000.0000"),
                 @now
               )

      refute Map.has_key?(state.settlements, "ST-B")
    end

    test "a failed settlement is outside the live sum (R-8)" do
      state = agreed_state() |> instruct("ST-A", "20000.0000") |> fail("ST-A")

      assert {:ok, _, :applied} =
               SettlementLifecycle.record_settlement_instructed(
                 state,
                 instructed("ST-B", "20000.0000"),
                 @now
               )
    end

    # obligation: rule-failure.RecordSettlementInstructed.1
    test "an instruction for a collateral call not agreed or disputed is event_not_applicable" do
      state = AgreementState.new(@agreement, amount("0"))

      assert {:ok, _, {:exception, :event_not_applicable, _}} =
               SettlementLifecycle.record_settlement_instructed(
                 state,
                 instructed("ST-A", "10000.0000"),
                 @now
               )
    end
  end

  describe "RecordSettlementConfirmed" do
    # obligation: rule-success.RecordSettlementConfirmed
    # obligation: transition-edge.CollateralSettlement.pending.settled
    # obligation: rule-failure.ParkSettlementConfirmation.1
    test "a pending settlement becomes settled; its balance contribution is recorded once, signed by payer" do
      for {payer, signed} <- [counterparty: "20000.0000", bank: "-20000.0000"] do
        state = agreed_state(payer) |> instruct("ST-A", "20000.0000")

        assert {:ok, state, :applied} =
                 SettlementLifecycle.record_settlement_confirmed(
                   state,
                   confirmed("ST-A", "CF-A"),
                   @now
                 )

        assert settlement(state, "ST-A").status == :settled
        assert [contribution] = state.balance_contributions
        assert contribution.signed_amount == amount(signed)
        assert contribution.settled_on == @day
      end
    end
  end

  describe "SettleFullySettledCollateralCall" do
    # obligation: rule-success.SettleFullySettledCollateralCall
    # obligation: rule-failure.SettleFullySettledCollateralCall.2
    # obligation: transition-edge.CollateralCall.agreed.settled
    test "the collateral call settles when the settled sum reaches the agreed amount, not before" do
      state = agreed_state() |> instruct("ST-A", "5000.0000") |> instruct("ST-B", "15000.0000")
      state = confirm(state, "ST-A", "CF-A")
      assert collateral_call_status(state) == :agreed
      state = confirm(state, "ST-B", "CF-B")
      assert collateral_call_status(state) == :settled
    end
  end

  describe "RecordConfirmationAfterFailure" do
    # obligation: rule-success.RecordConfirmationAfterFailure
    # obligation: transition-edge.CollateralSettlement.failed.settled
    test "a confirmation of a failed settlement settles it (R-2)" do
      state = agreed_state() |> instruct("ST-A", "20000.0000") |> fail("ST-A")

      assert {:ok, state, :applied} =
               SettlementLifecycle.record_settlement_confirmed(
                 state,
                 confirmed("ST-A", "CF-A"),
                 @now
               )

      assert settlement(state, "ST-A").status == :settled
      assert collateral_call_status(state) == :settled
    end
  end

  describe "ParkSettlementConfirmation" do
    # obligation: rule-success.ParkSettlementConfirmation
    test "a confirmation before its instruction is parked" do
      assert {:ok, state, :parked} =
               SettlementLifecycle.record_settlement_confirmed(
                 agreed_state(),
                 confirmed("ST-A", "CF-A"),
                 @now
               )

      assert [
               %{
                 settlement_ref: "ST-A",
                 confirmation_ref: "CF-A",
                 applied_at: nil,
                 unmatched: false
               }
             ] =
               state.parked_confirmations

      assert state.settlements == %{}
    end
  end

  describe "RepeatSettlementConfirmed" do
    # obligation: rule-success.RepeatSettlementConfirmed
    # obligation: rule-failure.RecordSettlementConfirmed.1
    # obligation: rule-failure.SettlementConfirmedException.1
    test "the same confirmation again changes nothing: one contribution (R-7)" do
      state = agreed_state() |> instruct("ST-A", "20000.0000") |> confirm("ST-A", "CF-A")

      assert {:ok, ^state, :unchanged} =
               SettlementLifecycle.record_settlement_confirmed(
                 state,
                 confirmed("ST-A", "CF-A"),
                 @now
               )
    end

    test "the same parked confirmation again changes nothing" do
      state = confirm(agreed_state(), "ST-A", "CF-A")

      assert {:ok, ^state, :unchanged} =
               SettlementLifecycle.record_settlement_confirmed(
                 state,
                 confirmed("ST-A", "CF-A"),
                 @now
               )
    end
  end

  describe "SettlementConfirmedException" do
    # obligation: rule-success.SettlementConfirmedException
    # obligation: rule-failure.RepeatSettlementConfirmed.1
    test "another confirmation of a settled transfer is conflicting; nothing is reversed (G-7)" do
      state = agreed_state() |> instruct("ST-A", "20000.0000") |> confirm("ST-A", "CF-A")

      assert {:ok, state, {:exception, :conflicting_settlement_event, _}} =
               SettlementLifecycle.record_settlement_confirmed(
                 state,
                 confirmed("ST-A", "CF-B"),
                 @now
               )

      assert settlement(state, "ST-A").confirmation_ref == "CF-A"
      assert length(state.balance_contributions) == 1
      assert [%{event: "SettlementConfirmed", reference: "CF-B"}] = state.lifecycle_exceptions
    end

    # obligation: rule-failure.ParkSettlementConfirmation.2
    test "another confirmation of a parked transfer is conflicting; only the first is parked" do
      state = confirm(agreed_state(), "ST-A", "CF-A")

      assert {:ok, state, {:exception, :conflicting_settlement_event, _}} =
               SettlementLifecycle.record_settlement_confirmed(
                 state,
                 confirmed("ST-A", "CF-B"),
                 @now
               )

      assert length(state.parked_confirmations) == 1
    end

    # obligation: rule-failure.RecordConfirmationAfterFailure.1
    test "a confirmation of a failed transfer whose collateral call is cancelled is an exception (R-9)" do
      issued = %{
        collateral_call_ref: "CC-A",
        agreement_ref: @agreement,
        valuation_date: @day,
        payer: :counterparty,
        amount: amount("30000.0000")
      }

      state =
        AgreementState.new(@agreement, amount("0"))
        |> then(&ok!(Lifecycle.record_collateral_call_issued(&1, issued, @now)))
        |> then(
          &ok!(
            Lifecycle.record_collateral_call_disputed(
              &1,
              %{collateral_call_ref: "CC-A", disputed_amount: amount("10000.0000")},
              @now
            )
          )
        )
        |> instruct("ST-A", "10000.0000")
        |> fail("ST-A")
        |> then(
          &ok!(
            Lifecycle.record_collateral_call_cancelled(&1, %{collateral_call_ref: "CC-A"}, @now)
          )
        )

      assert {:ok, state, {:exception, :conflicting_settlement_event, _}} =
               SettlementLifecycle.record_settlement_confirmed(
                 state,
                 confirmed("ST-A", "CF-A"),
                 @now
               )

      assert settlement(state, "ST-A").status == :failed
      assert state.balance_contributions == []
    end
  end

  describe "RecordSettlementFailed" do
    # obligation: rule-success.RecordSettlementFailed
    # obligation: transition-edge.CollateralSettlement.pending.failed
    # obligation: rule-failure.RecordSettlementFailedException.1
    test "a pending settlement becomes failed" do
      state = instruct(agreed_state(), "ST-A", "20000.0000")

      assert {:ok, state, :applied} =
               SettlementLifecycle.record_settlement_failed(
                 state,
                 %{settlement_ref: "ST-A"},
                 @now
               )

      assert settlement(state, "ST-A").status == :failed
    end
  end

  describe "RecordSettlementFailedException" do
    # obligation: rule-success.RecordSettlementFailedException
    # obligation: rule-failure.RecordSettlementFailed.1
    test "a failure after the confirmation is conflicting and reverses nothing (G-7)" do
      state = agreed_state() |> instruct("ST-A", "20000.0000") |> confirm("ST-A", "CF-A")

      assert {:ok, state, {:exception, :conflicting_settlement_event, _}} =
               SettlementLifecycle.record_settlement_failed(
                 state,
                 %{settlement_ref: "ST-A"},
                 @now
               )

      assert settlement(state, "ST-A").status == :settled
      assert length(state.balance_contributions) == 1
    end
  end

  describe "RecordSettlementReinstructed" do
    # obligation: rule-success.RecordSettlementReinstructed
    # obligation: transition-edge.CollateralSettlement.failed.pending
    # obligation: rule-failure.RecordSettlementReinstructedException.1
    test "a failed settlement is instructed again on the same record, instruction count 2 (G-9)" do
      state = agreed_state() |> instruct("ST-A", "20000.0000") |> fail("ST-A")

      assert {:ok, state, :applied} =
               SettlementLifecycle.record_settlement_reinstructed(
                 state,
                 %{settlement_ref: "ST-A"},
                 @now
               )

      s = settlement(state, "ST-A")
      assert s.status == :pending and s.instruction_count == 2
    end
  end

  describe "RecordSettlementReinstructedException" do
    # obligation: rule-success.RecordSettlementReinstructedException
    # obligation: rule-failure.RecordSettlementReinstructed.3
    test "a re-instruction above the agreed amount is amount_above_agreed (R-3, R-12)" do
      state =
        agreed_state()
        |> instruct("ST-A", "20000.0000")
        |> fail("ST-A")
        |> instruct("ST-B", "20000.0000")

      assert {:ok, state, {:exception, :amount_above_agreed, _}} =
               SettlementLifecycle.record_settlement_reinstructed(
                 state,
                 %{settlement_ref: "ST-A"},
                 @now
               )

      assert settlement(state, "ST-A").status == :failed
    end

    # obligation: rule-failure.RecordSettlementReinstructed.1
    test "a re-instruction of a settlement that is not failed is event_not_applicable" do
      state = instruct(agreed_state(), "ST-A", "20000.0000")

      assert {:ok, _, {:exception, :event_not_applicable, _}} =
               SettlementLifecycle.record_settlement_reinstructed(
                 state,
                 %{settlement_ref: "ST-A"},
                 @now
               )

      assert {:ok, _, {:exception, :event_not_applicable, _}} =
               SettlementLifecycle.record_settlement_reinstructed(
                 state,
                 %{settlement_ref: "ST-Z"},
                 @now
               )
    end
  end

  describe "malformed settlement events are refused" do
    test "an amount with 5 decimals, a missing confirmation reference or another agreement is refused" do
      assert {:error, {:invalid, :amount}} =
               SettlementLifecycle.record_settlement_instructed(
                 agreed_state(),
                 instructed("ST-A", "1.00001"),
                 @now
               )

      assert {:error, {:invalid, :confirmation_ref}} =
               SettlementLifecycle.record_settlement_confirmed(
                 agreed_state(),
                 confirmed("ST-A", ""),
                 @now
               )

      assert {:error, {:invalid, :agreement_ref}} =
               SettlementLifecycle.record_settlement_confirmed(
                 agreed_state(),
                 %{confirmed("ST-A", "CF-A") | agreement_ref: "AGREEMENT-B"},
                 @now
               )
    end
  end
end
