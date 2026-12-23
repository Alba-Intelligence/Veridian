defmodule Veridian.Collateral.LifecycleTest do
  # One test per rule of specs/collateral/32c-collateral-call-lifecycle.allium, against the
  # pure core (design note collateral-call-records-design.md section C). The guards are
  # the model's (models/collateral/collateral_call.qnt, hIssued to hCancelled).
  use ExUnit.Case, async: true

  alias Veridian.Collateral.{AgreementState, Lifecycle, SettlementLifecycle}

  @agreement "AGREEMENT-A"
  @now ~U[2026-12-16 18:00:00.000000Z]
  @day ~D[2026-12-15]
  @other_day ~D[2026-12-16]

  defp amount(text), do: Decimal.new(text)
  defp new_state, do: AgreementState.new(@agreement, amount("0"))

  defp issued(ref, opts \\ []) do
    %{
      collateral_call_ref: ref,
      agreement_ref: @agreement,
      valuation_date: Keyword.get(opts, :valuation_date, @day),
      payer: Keyword.get(opts, :payer, :counterparty),
      amount: amount(Keyword.get(opts, :amount, "20000.0000"))
    }
  end

  defp ok!({:ok, state, _outcome}), do: state

  defp issue(state, ref, opts \\ []),
    do: ok!(Lifecycle.record_collateral_call_issued(state, issued(ref, opts), @now))

  defp agree(state, ref),
    do: ok!(Lifecycle.record_collateral_call_agreed(state, %{collateral_call_ref: ref}, @now))

  defp dispute(state, ref, disputed) do
    event = %{collateral_call_ref: ref, disputed_amount: amount(disputed)}
    ok!(Lifecycle.record_collateral_call_disputed(state, event, @now))
  end

  defp instruct(state, settlement, ref, value) do
    event = %{settlement_ref: settlement, collateral_call_ref: ref, amount: amount(value)}
    ok!(SettlementLifecycle.record_settlement_instructed(state, event, @now))
  end

  defp confirm(state, settlement, confirmation) do
    event = %{
      agreement_ref: @agreement,
      settlement_ref: settlement,
      confirmation_ref: confirmation,
      settled_on: @day
    }

    ok!(SettlementLifecycle.record_settlement_confirmed(state, event, @now))
  end

  defp status(state, ref), do: state.collateral_calls[ref].status
  defp kinds(state), do: Enum.map(state.lifecycle_exceptions, & &1.kind)

  describe "RecordCollateralCallIssued" do
    # obligation: rule-failure.RecordIssuedException.1
    test "a new collateral call reference with a positive amount is recorded as issued" do
      assert {:ok, state, :applied} =
               Lifecycle.record_collateral_call_issued(new_state(), issued("CC-A"), @now)

      collateral_call = state.collateral_calls["CC-A"]
      assert collateral_call.status == :issued
      assert collateral_call.amount == amount("20000.0000")
      assert collateral_call.disputed_amount == nil and collateral_call.agreed_amount == nil
      assert collateral_call.recorded_at == @now
      assert state.lifecycle_exceptions == []
    end

    test "another payer or another valuation date is independent: no supersede (D-144 G-5)" do
      state =
        new_state()
        |> issue("CC-A")
        |> issue("CC-B", payer: :bank)
        |> issue("CC-C", valuation_date: @other_day)

      assert Enum.map(~w(CC-A CC-B CC-C), &status(state, &1)) == [:issued, :issued, :issued]
      assert state.lifecycle_exceptions == []
    end
  end

  describe "SupersedeIssuedCollateralCall" do
    # obligation: rule-success.SupersedeIssuedCollateralCall
    # obligation: transition-edge.CollateralCall.issued.superseded
    # obligation: rule-failure.RecordDuplicateOpenCollateralCall.3
    test "a new collateral call of the same payer and date supersedes an issued one" do
      state = new_state() |> issue("CC-A") |> issue("CC-B")
      assert status(state, "CC-A") == :superseded
      assert status(state, "CC-B") == :issued
      assert state.lifecycle_exceptions == []
    end
  end

  describe "SupersedeDisputedCollateralCall" do
    # obligation: rule-success.SupersedeDisputedCollateralCall
    # obligation: transition-edge.CollateralCall.disputed.superseded
    test "a disputed collateral call with no live settlement is superseded" do
      state = new_state() |> issue("CC-A") |> dispute("CC-A", "10000.0000") |> issue("CC-B")
      assert status(state, "CC-A") == :superseded
      assert state.collateral_calls["CC-A"].disputed_amount == amount("10000.0000")
    end
  end

  describe "RecordDuplicateOpenCollateralCall" do
    # obligation: rule-success.RecordDuplicateOpenCollateralCall
    # obligation: rule-failure.RecordCollateralCallIssued.3
    test "an agreed collateral call blocks the supersede: both stay open, exception recorded (R-1)" do
      state = new_state() |> issue("CC-A") |> agree("CC-A")

      assert {:ok, state, {:exception, :duplicate_open_collateral_call, reason}} =
               Lifecycle.record_collateral_call_issued(state, issued("CC-B"), @now)

      assert reason != ""
      assert status(state, "CC-A") == :agreed
      assert status(state, "CC-B") == :issued
      assert [exception] = state.lifecycle_exceptions
      assert exception.event == "CollateralCallIssued"
      assert exception.reference == "CC-B"
      assert exception.payload == issued("CC-B")
    end

    test "a disputed collateral call with a pending settlement blocks the supersede" do
      state =
        new_state()
        |> issue("CC-A", amount: "30000.0000")
        |> dispute("CC-A", "10000.0000")
        |> instruct("ST-A", "CC-A", "10000.0000")
        |> issue("CC-B")

      assert status(state, "CC-A") == :disputed
      assert status(state, "CC-B") == :issued
      assert kinds(state) == [:duplicate_open_collateral_call]
    end
  end

  describe "RecordIssuedException" do
    # obligation: rule-success.RecordIssuedException
    # obligation: rule-failure.RecordCollateralCallIssued.1
    test "a collateral call reference already recorded is an event_not_applicable exception" do
      state = issue(new_state(), "CC-A")

      assert {:ok, state,
              {:exception, :event_not_applicable, "collateral call reference already recorded"}} =
               Lifecycle.record_collateral_call_issued(
                 state,
                 issued("CC-A", amount: "30000.0000"),
                 @now
               )

      assert state.collateral_calls["CC-A"].amount == amount("20000.0000")
    end

    # obligation: rule-failure.RecordCollateralCallIssued.2
    test "an amount not above zero is an exception and records no collateral call" do
      assert {:ok, state, {:exception, :event_not_applicable, "amount not positive"}} =
               Lifecycle.record_collateral_call_issued(
                 new_state(),
                 issued("CC-A", amount: "0"),
                 @now
               )

      assert state.collateral_calls == %{}
    end

    test "a repeated refused event is recorded each time (no event dropped)" do
      state = issue(new_state(), "CC-A")
      state = state |> issue("CC-A") |> issue("CC-A")
      assert kinds(state) == [:event_not_applicable, :event_not_applicable]
    end
  end

  describe "RecordCollateralCallAgreed" do
    # obligation: rule-success.RecordCollateralCallAgreed
    # obligation: transition-edge.CollateralCall.issued.agreed
    # obligation: rule-failure.RecordAgreedException.1
    test "an issued collateral call becomes agreed with the full amount" do
      state = issue(new_state(), "CC-A")

      assert {:ok, state, :applied} =
               Lifecycle.record_collateral_call_agreed(
                 state,
                 %{collateral_call_ref: "CC-A"},
                 @now
               )

      assert status(state, "CC-A") == :agreed
      assert state.collateral_calls["CC-A"].agreed_amount == amount("20000.0000")
    end
  end

  describe "RecordAgreedException" do
    # obligation: rule-success.RecordAgreedException
    # obligation: rule-failure.RecordCollateralCallAgreed.1
    test "a second agreement, or an unknown reference, is an event_not_applicable exception" do
      state = new_state() |> issue("CC-A") |> agree("CC-A")

      assert {:ok, state, {:exception, :event_not_applicable, _}} =
               Lifecycle.record_collateral_call_agreed(
                 state,
                 %{collateral_call_ref: "CC-A"},
                 @now
               )

      assert {:ok, state, {:exception, :event_not_applicable, _}} =
               Lifecycle.record_collateral_call_agreed(
                 state,
                 %{collateral_call_ref: "CC-Z"},
                 @now
               )

      assert Enum.map(state.lifecycle_exceptions, & &1.reference) == ["CC-A", "CC-Z"]
    end
  end

  describe "RecordCollateralCallDisputed" do
    # obligation: rule-success.RecordCollateralCallDisputed
    # obligation: transition-edge.CollateralCall.issued.disputed
    # obligation: rule-failure.RecordDisputedException.1
    test "an issued collateral call becomes disputed; the undisputed part is the agreed amount" do
      state = issue(new_state(), "CC-A", amount: "30000.0000")
      event = %{collateral_call_ref: "CC-A", disputed_amount: amount("10000.0000")}

      assert {:ok, state, :applied} =
               Lifecycle.record_collateral_call_disputed(state, event, @now)

      collateral_call = state.collateral_calls["CC-A"]
      assert collateral_call.status == :disputed
      assert collateral_call.disputed_amount == amount("10000.0000")
      assert Decimal.equal?(collateral_call.agreed_amount, amount("20000.0000"))
    end

    test "the whole amount may be disputed (agreed amount 0)" do
      state = new_state() |> issue("CC-A") |> dispute("CC-A", "20000.0000")
      assert Decimal.equal?(state.collateral_calls["CC-A"].agreed_amount, 0)
    end
  end

  describe "RecordDisputedException" do
    # obligation: rule-success.RecordDisputedException
    # obligation: rule-failure.RecordCollateralCallDisputed.1
    # obligation: rule-failure.RecordCollateralCallDisputed.2
    test "a disputed amount of 0, above the collateral call, or on an agreed collateral call is an exception" do
      state = issue(new_state(), "CC-A")

      for disputed <- ["0", "30000.0000"] do
        event = %{collateral_call_ref: "CC-A", disputed_amount: amount(disputed)}

        assert {:ok, _, {:exception, :event_not_applicable, _}} =
                 Lifecycle.record_collateral_call_disputed(state, event, @now)
      end

      agreed = agree(state, "CC-A")
      event = %{collateral_call_ref: "CC-A", disputed_amount: amount("10000.0000")}

      assert {:ok, after_event, {:exception, :event_not_applicable, _}} =
               Lifecycle.record_collateral_call_disputed(agreed, event, @now)

      assert status(after_event, "CC-A") == :agreed
    end
  end

  describe "RecordDisputeResolved" do
    # obligation: rule-success.RecordDisputeResolved
    # obligation: transition-edge.CollateralCall.disputed.agreed
    # obligation: rule-failure.RecordDisputeResolvedException.1
    test "a disputed collateral call becomes agreed with the resolved amount" do
      state = new_state() |> issue("CC-A", amount: "30000.0000") |> dispute("CC-A", "10000.0000")
      event = %{collateral_call_ref: "CC-A", agreed_amount: amount("30000.0000")}
      assert {:ok, state, :applied} = Lifecycle.record_dispute_resolved(state, event, @now)
      collateral_call = state.collateral_calls["CC-A"]
      assert collateral_call.status == :agreed
      assert collateral_call.agreed_amount == amount("30000.0000")
      assert collateral_call.disputed_amount == amount("10000.0000")
    end
  end

  describe "RecordDisputeResolvedSettled" do
    # obligation: rule-success.RecordDisputeResolvedSettled
    # obligation: transition-edge.CollateralCall.disputed.settled
    # obligation: rule-failure.RecordDisputeResolved.3
    # obligation: rule-failure.SettleFullySettledCollateralCall.1
    test "a resolution equal to the settled undisputed part settles the collateral call at once (R-5)" do
      state =
        new_state()
        |> issue("CC-A", amount: "30000.0000")
        |> dispute("CC-A", "10000.0000")
        |> instruct("ST-A", "CC-A", "20000.0000")
        |> confirm("ST-A", "CF-A")

      assert status(state, "CC-A") == :disputed
      event = %{collateral_call_ref: "CC-A", agreed_amount: amount("20000.0000")}
      assert {:ok, state, :applied} = Lifecycle.record_dispute_resolved(state, event, @now)
      assert status(state, "CC-A") == :settled
    end
  end

  describe "RecordDisputeResolvedException" do
    # obligation: rule-success.RecordDisputeResolvedException
    # obligation: rule-failure.RecordDisputeResolved.2
    # obligation: rule-failure.RecordDisputeResolvedSettled.2
    # obligation: rule-failure.RecordDisputeResolvedSettled.3
    test "a resolved amount above the collateral call, below the settled sum, or of 0 is amount_above_agreed" do
      state =
        new_state()
        |> issue("CC-A", amount: "30000.0000")
        |> dispute("CC-A", "10000.0000")
        |> instruct("ST-A", "CC-A", "20000.0000")
        |> confirm("ST-A", "CF-A")

      for resolved <- ["40000.0000", "10000.0000", "0"] do
        event = %{collateral_call_ref: "CC-A", agreed_amount: amount(resolved)}

        assert {:ok, after_event, {:exception, :amount_above_agreed, _}} =
                 Lifecycle.record_dispute_resolved(state, event, @now)

        assert status(after_event, "CC-A") == :disputed
      end
    end

    # obligation: rule-failure.RecordDisputeResolved.1
    test "a resolution of a collateral call that is not disputed is an exception" do
      state = issue(new_state(), "CC-A")
      event = %{collateral_call_ref: "CC-A", agreed_amount: amount("10000.0000")}

      assert {:ok, _, {:exception, :amount_above_agreed, _}} =
               Lifecycle.record_dispute_resolved(state, event, @now)
    end
  end

  describe "RecordCollateralCallCancelled" do
    # obligation: rule-success.RecordCollateralCallCancelled
    # obligation: transition-edge.CollateralCall.issued.cancelled
    # obligation: transition-edge.CollateralCall.disputed.cancelled
    # obligation: rule-failure.RecordCollateralCallCancelledException.1
    test "an issued or disputed collateral call with no live settlement is cancelled" do
      state =
        new_state()
        |> issue("CC-A")
        |> issue("CC-B", payer: :bank)
        |> dispute("CC-B", "10000.0000")

      for ref <- ["CC-A", "CC-B"] do
        assert {:ok, after_event, :applied} =
                 Lifecycle.record_collateral_call_cancelled(
                   state,
                   %{collateral_call_ref: ref},
                   @now
                 )

        assert status(after_event, ref) == :cancelled
      end
    end
  end

  describe "RecordCollateralCallCancelledException" do
    # obligation: rule-success.RecordCollateralCallCancelledException
    # obligation: rule-failure.RecordCollateralCallCancelled.1
    # obligation: rule-failure.RecordCollateralCallCancelled.2
    test "an agreed collateral call, or one with a pending settlement, is not cancelled" do
      agreed = new_state() |> issue("CC-A") |> agree("CC-A")

      assert {:ok, state, {:exception, :event_not_applicable, _}} =
               Lifecycle.record_collateral_call_cancelled(
                 agreed,
                 %{collateral_call_ref: "CC-A"},
                 @now
               )

      assert status(state, "CC-A") == :agreed

      pending =
        new_state()
        |> issue("CC-A", amount: "30000.0000")
        |> dispute("CC-A", "10000.0000")
        |> instruct("ST-A", "CC-A", "10000.0000")

      assert {:ok, state, {:exception, :event_not_applicable, _}} =
               Lifecycle.record_collateral_call_cancelled(
                 pending,
                 %{collateral_call_ref: "CC-A"},
                 @now
               )

      assert status(state, "CC-A") == :disputed
    end
  end

  describe "malformed events are refused, not recorded" do
    test "an amount with more than 4 decimals is refused; nothing is rounded" do
      event = issued("CC-A", amount: "20000.00001")

      assert {:error, {:invalid, :amount}} =
               Lifecycle.record_collateral_call_issued(new_state(), event, @now)
    end

    test "an unknown payer, a missing field, an extra field or another agreement is refused" do
      assert {:error, {:invalid, :payer}} =
               Lifecycle.record_collateral_call_issued(
                 new_state(),
                 %{issued("CC-A") | payer: :broker},
                 @now
               )

      assert {:error, {:invalid, :valuation_date}} =
               Lifecycle.record_collateral_call_issued(
                 new_state(),
                 Map.delete(issued("CC-A"), :valuation_date),
                 @now
               )

      assert {:error, {:invalid, :currency}} =
               Lifecycle.record_collateral_call_issued(
                 new_state(),
                 Map.put(issued("CC-A"), :currency, "EUR"),
                 @now
               )

      assert {:error, {:invalid, :agreement_ref}} =
               Lifecycle.record_collateral_call_issued(
                 new_state(),
                 %{issued("CC-A") | agreement_ref: "AGREEMENT-B"},
                 @now
               )

      assert {:error, {:invalid, :amount}} =
               Lifecycle.record_collateral_call_issued(
                 new_state(),
                 %{issued("CC-A") | amount: 20_000.0},
                 @now
               )
    end
  end
end
