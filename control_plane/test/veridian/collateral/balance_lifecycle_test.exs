defmodule Veridian.Collateral.BalanceLifecycleTest do
  # The balance rules of specs/collateral/32c-b-collateral-call-settlement.allium
  # (RecordCollateralBalance, OpenBalanceBreak, ClearBalanceBreak, RecordUnmatchedConfirmation)
  # against the pure core (design note collateral-call-records-design.md section C; model
  # collateral_call.qnt hBalance and breaksOf).
  use ExUnit.Case, async: true

  alias Veridian.Collateral.{AgreementState, BalanceLifecycle, Lifecycle, SettlementLifecycle}

  @agreement "AGREEMENT-A"
  @now ~U[2026-12-16 18:00:00.000000Z]
  @day ~D[2026-12-15]
  @next_day ~D[2026-12-16]
  @early ~U[2026-12-16 09:00:00.000000Z]
  @late ~U[2026-12-16 17:00:00.000000Z]

  defp amount(text), do: Decimal.new(text)
  defp ok!({:ok, state, _outcome}), do: state

  defp reported(day, known_at, value) do
    %{agreement_ref: @agreement, valuation_date: day, known_at: known_at, amount: amount(value)}
  end

  defp report(state, day, known_at, value),
    do:
      ok!(BalanceLifecycle.record_collateral_balance(state, reported(day, known_at, value), @now))

  # An agreed collateral call CC-A of 20,000 paid by the counterparty, with ST-A instructed.
  defp instructed_state do
    issued = %{
      collateral_call_ref: "CC-A",
      agreement_ref: @agreement,
      valuation_date: @day,
      payer: :counterparty,
      amount: amount("20000.0000")
    }

    instruction = %{
      settlement_ref: "ST-A",
      collateral_call_ref: "CC-A",
      amount: amount("20000.0000")
    }

    AgreementState.new(@agreement, amount("0"))
    |> then(&ok!(Lifecycle.record_collateral_call_issued(&1, issued, @now)))
    |> then(
      &ok!(Lifecycle.record_collateral_call_agreed(&1, %{collateral_call_ref: "CC-A"}, @now))
    )
    |> then(&ok!(SettlementLifecycle.record_settlement_instructed(&1, instruction, @now)))
  end

  defp confirm(state, settlement, day) do
    event = %{
      agreement_ref: @agreement,
      settlement_ref: settlement,
      confirmation_ref: "CF-A",
      settled_on: day
    }

    ok!(SettlementLifecycle.record_settlement_confirmed(state, event, @now))
  end

  defp open_breaks(state, day),
    do:
      Enum.filter(
        state.reconciliation_breaks,
        &(&1.valuation_date == day and &1.break_state != :cleared)
      )

  describe "RecordCollateralBalance" do
    # obligation: rule-success.RecordCollateralBalance
    test "every version is kept, with a 0-based arrival ordinal per date" do
      state = AgreementState.new(@agreement, amount("0"))

      assert {:ok, state, :applied} =
               BalanceLifecycle.record_collateral_balance(state, reported(@day, @late, "0"), @now)

      state = state |> report(@day, @early, "0") |> report(@next_day, @early, "0")

      assert Enum.map(state.balance_versions, &{&1.valuation_date, &1.arrival_ordinal}) ==
               [{@day, 0}, {@day, 1}, {@next_day, 0}]
    end

    test "the reported balance is the greatest known_at whatever the arrival order (spec 01)" do
      state =
        AgreementState.new(@agreement, amount("0"))
        |> report(@day, @late, "10000.0000")
        |> report(@day, @early, "0")

      assert BalanceLifecycle.reported_balance(state, @day).amount == amount("10000.0000")
      assert BalanceLifecycle.reported_balance(state, @next_day) == nil
    end

    test "a tie on known_at goes to the later arrival (R-10)" do
      state =
        AgreementState.new(@agreement, amount("0"))
        |> report(@day, @early, "0")
        |> report(@day, @early, "10000.0000")

      assert BalanceLifecycle.reported_balance(state, @day).amount == amount("10000.0000")
    end

    test "a signed balance with more than 4 decimals is refused" do
      assert {:error, {:invalid, :amount}} =
               BalanceLifecycle.record_collateral_balance(
                 AgreementState.new(@agreement, amount("0")),
                 reported(@day, @early, "-1.00001"),
                 @now
               )
    end
  end

  describe "OpenBalanceBreak" do
    # obligation: rule-success.OpenBalanceBreak
    # obligation: rule-failure.OpenBalanceBreak.2
    test "a reported balance that differs from the derived one opens one break, not two" do
      state = AgreementState.new(@agreement, amount("0")) |> report(@day, @early, "10000.0000")

      assert [%{kind: :value_mismatch, break_state: :unexplained, opened_at: @now}] =
               open_breaks(state, @day)

      state = report(state, @day, @late, "5000.0000")
      assert length(state.reconciliation_breaks) == 1
    end

    # obligation: rule-failure.OpenBalanceBreak.1
    test "a matching reported balance opens no break" do
      state =
        AgreementState.new(@agreement, amount("1000.0000")) |> report(@day, @early, "1000.0000")

      assert state.reconciliation_breaks == []
    end
  end

  describe "ClearBalanceBreak" do
    # obligation: rule-success.ClearBalanceBreak
    test "a confirmation that makes the derived balance equal the reported one clears the break" do
      state = report(instructed_state(), @day, @early, "20000.0000")
      assert [_] = open_breaks(state, @day)
      state = confirm(state, "ST-A", @day)
      assert open_breaks(state, @day) == []
      assert [%{break_state: :cleared, cleared_at: @now}] = state.reconciliation_breaks
    end

    test "a settlement on a later date is not in the derived balance of an earlier date" do
      state =
        instructed_state()
        |> report(@day, @early, "0")
        |> report(@next_day, @early, "20000.0000")
        |> confirm("ST-A", @next_day)

      assert open_breaks(state, @day) == []
      assert open_breaks(state, @next_day) == []
      assert Decimal.equal?(BalanceLifecycle.derived_balance(state, @day), 0)

      assert Decimal.equal?(
               BalanceLifecycle.derived_balance(state, @next_day),
               amount("20000.0000")
             )
    end
  end

  describe "RecordUnmatchedConfirmation" do
    # obligation: rule-success.RecordUnmatchedConfirmation
    test "a parked confirmation without its instruction by the end of its day becomes unmatched" do
      issued = %{
        collateral_call_ref: "CC-A",
        agreement_ref: @agreement,
        valuation_date: @day,
        payer: :counterparty,
        amount: amount("20000.0000")
      }

      event = %{
        agreement_ref: @agreement,
        settlement_ref: "ST-A",
        confirmation_ref: "CF-A",
        settled_on: @day
      }

      state =
        AgreementState.new(@agreement, amount("0"))
        |> then(&ok!(Lifecycle.record_collateral_call_issued(&1, issued, @now)))
        |> then(
          &ok!(Lifecycle.record_collateral_call_agreed(&1, %{collateral_call_ref: "CC-A"}, @now))
        )
        |> then(&ok!(SettlementLifecycle.record_settlement_confirmed(&1, event, @now)))

      assert {:ok, state, :applied} =
               BalanceLifecycle.close_valuation_day(
                 state,
                 %{agreement_ref: @agreement, valuation_date: @day},
                 @now
               )

      assert [%{unmatched: true, applied_at: nil}] = state.parked_confirmations

      assert [%{kind: :unmatched_event, reference: "CF-A", event: "SettlementConfirmed"}] =
               state.lifecycle_exceptions

      # An instruction does not apply an unmatched parked confirmation.
      instruction = %{
        settlement_ref: "ST-A",
        collateral_call_ref: "CC-A",
        amount: amount("20000.0000")
      }

      assert {:ok, state, :applied} =
               SettlementLifecycle.record_settlement_instructed(state, instruction, @now)

      assert state.settlements["ST-A"].status == :pending
      assert state.balance_contributions == []
    end

    test "closing a day with no parked confirmation of that day changes nothing" do
      state = AgreementState.new(@agreement, amount("0"))

      assert {:ok, ^state, :unchanged} =
               BalanceLifecycle.close_valuation_day(
                 state,
                 %{agreement_ref: @agreement, valuation_date: @day},
                 @now
               )
    end
  end
end
