defmodule Veridian.Collateral.IntakeTest do
  # The impure shell of the collateral lifecycle on Postgres (design note
  # collateral-call-records-design.md sections B and C, task F-7; D-146): one transaction
  # per event under the agreement's advisory lock, a receipt for every outcome, the
  # permission check before anything is written, and the state the pure core returns
  # persisted exactly.
  use Veridian.DataCase, async: false

  import ExUnit.CaptureLog

  alias Veridian.{Id, Repo}

  alias Veridian.Collateral.{
    AgreementState,
    BalanceContribution,
    BalanceLifecycle,
    CollateralCall,
    CollateralSettlement,
    Events,
    Intake,
    Lifecycle,
    LifecycleEventReceipt,
    LifecycleException,
    ParkedConfirmation,
    Rows,
    SettlementLifecycle
  }

  alias Veridian.Reconciliation.ReconciliationBreak
  alias Veridian.Test.ManualClock

  @agreement "AGREEMENT-A"
  @source "collateral-system-test"
  @day ~D[2026-12-15]
  @next_day ~D[2026-12-16]
  @start ~U[2026-12-16 18:00:00.000000Z]

  setup do
    {:ok, pid} = ManualClock.start_link(start: @start)
    %{clock: ManualClock.clock(pid), clock_pid: pid}
  end

  defp amount(text), do: Decimal.new(text)

  defp issued(ref, value \\ "20000.0000", payer \\ :counterparty) do
    %{
      collateral_call_ref: ref,
      agreement_ref: @agreement,
      valuation_date: @day,
      payer: payer,
      amount: amount(value)
    }
  end

  defp instructed(settlement, value, collateral_call_ref \\ "CC-A"),
    do: %{
      settlement_ref: settlement,
      collateral_call_ref: collateral_call_ref,
      amount: amount(value)
    }

  defp confirmed(settlement, confirmation, day \\ @day) do
    %{
      agreement_ref: @agreement,
      settlement_ref: settlement,
      confirmation_ref: confirmation,
      settled_on: day
    }
  end

  defp balance(value, known_at, day \\ @day) do
    %{agreement_ref: @agreement, valuation_date: day, known_at: known_at, amount: amount(value)}
  end

  defp record(context, intake_function, event, source \\ @source),
    do: apply(Intake, intake_function, [source, event, [clock: context.clock]])

  defp state!, do: elem(Intake.agreement_state(@agreement), 1)

  defp receipts,
    do: LifecycleEventReceipt |> Ash.read!() |> Enum.sort_by(&{&1.event_kind, &1.outcome})

  defp count(resource), do: length(Ash.read!(resource))

  @tables [
    CollateralCall,
    CollateralSettlement,
    BalanceContribution,
    ParkedConfirmation,
    LifecycleException,
    LifecycleEventReceipt,
    ReconciliationBreak
  ]

  defp nothing_written?, do: Enum.all?(@tables, &(count(&1) == 0))

  describe "one event" do
    test "an issued collateral call is recorded with its receipt", context do
      assert {:ok, :applied} = record(context, :collateral_call_issued, issued("CC-A"))

      [collateral_call] = Ash.read!(CollateralCall)
      assert collateral_call.collateral_call_ref == "CC-A" and collateral_call.status == :issued
      assert Decimal.to_string(collateral_call.amount) == "20000.0000"
      assert collateral_call.recorded_at == @start

      [receipt] = receipts()
      assert receipt.event_kind == :collateral_call_issued and receipt.outcome == :applied
      assert receipt.source == @source and receipt.agreement_ref == @agreement
      assert receipt.received_at == @start

      assert receipt.payload == %{
               "collateral_call_ref" => "CC-A",
               "agreement_ref" => @agreement,
               "valuation_date" => "2026-12-15",
               "payer" => "counterparty",
               "amount" => "20000.0000"
             }
    end

    test "a refused event gets a receipt with outcome exception and an exception row linked to it",
         context do
      assert {:ok, :applied} = record(context, :collateral_call_issued, issued("CC-A"))

      assert {:ok, :applied} =
               record(context, :collateral_call_agreed, %{collateral_call_ref: "CC-A"})

      assert {:ok, {:exception, :event_not_applicable, _}} =
               record(context, :collateral_call_agreed, %{collateral_call_ref: "CC-A"})

      [exception] = Ash.read!(LifecycleException)
      assert exception.event == "CollateralCallAgreed" and exception.reference == "CC-A"
      assert exception.agreement_ref == @agreement and exception.reason != ""

      receipt = Ash.get!(LifecycleEventReceipt, exception.event_receipt_id)
      assert receipt.outcome == :exception and receipt.event_kind == :collateral_call_agreed
      assert length(receipts()) == 3
    end

    test "an event naming no known collateral call is recorded as an exception of no agreement",
         context do
      assert {:ok, {:exception, :event_not_applicable, _}} =
               record(context, :collateral_call_cancelled, %{collateral_call_ref: "CC-X"})

      [exception] = Ash.read!(LifecycleException)
      assert exception.agreement_ref == nil and exception.reference == "CC-X"
      [receipt] = receipts()
      assert receipt.agreement_ref == nil and receipt.outcome == :exception
    end

    test "a refused permission returns :not_permitted, writes nothing and is logged", context do
      log =
        capture_log(fn ->
          assert {:error, :not_permitted} =
                   record(context, :collateral_call_issued, issued("CC-A"), "unknown-adapter")
        end)

      assert log =~ "unknown-adapter" and log =~ "CollateralCallIssued" and log =~ "CC-A"
      assert nothing_written?()
    end

    test "a malformed event is refused before any write, never rounded", context do
      assert {:error, {:invalid, :amount}} =
               record(context, :collateral_call_issued, issued("CC-A", "1.00001"))

      assert {:error, {:invalid, :currency}} =
               record(
                 context,
                 :collateral_call_issued,
                 Map.put(issued("CC-A"), :currency, "USD")
               )

      assert nothing_written?()
    end

    test "an amount is stored with its value and scale, never rounded", context do
      assert {:ok, :applied} =
               record(context, :collateral_call_issued, %{issued("CC-A") | amount: amount("2E+4")})

      assert {:ok, :applied} = record(context, :collateral_call_issued, issued("CC-B", "1.5"))

      amounts =
        Ash.read!(CollateralCall) |> Enum.map(&Decimal.to_string(&1.amount)) |> Enum.sort()

      assert amounts == ["1.5", "20000"]
    end

    test "an agreement without terms is refused", context do
      event = %{issued("CC-A") | agreement_ref: "AGREEMENT-UNKNOWN"}
      assert {:error, :unknown_agreement} = record(context, :collateral_call_issued, event)
      assert nothing_written?()
    end

    # A fault the core cannot foresee: a constraint added for this test refuses the
    # collateral call row, written after the receipt. (A reference recorded under another
    # agreement is not such a fault: intake_references_test.exs.)
    test "a database error rolls back everything, the receipt included", context do
      Repo.query!(
        "ALTER TABLE collateral_calls ADD CONSTRAINT intake_test_fault CHECK (collateral_call_ref <> 'CC-FAULT')"
      )

      on_exit(fn ->
        Repo.query!("ALTER TABLE collateral_calls DROP CONSTRAINT IF EXISTS intake_test_fault")
      end)

      assert {:error, _} = record(context, :collateral_call_issued, issued("CC-FAULT"))
      assert nothing_written?()
    end
  end

  describe "settlement" do
    setup context do
      {:ok, :applied} = record(context, :collateral_call_issued, issued("CC-A"))
      {:ok, :applied} = record(context, :collateral_call_agreed, %{collateral_call_ref: "CC-A"})
      :ok
    end

    test "a repeated confirmation is a duplicate by its confirmation reference", context do
      {:ok, :applied} = record(context, :settlement_instructed, instructed("ST-A", "20000.0000"))
      assert {:ok, :applied} = record(context, :settlement_confirmed, confirmed("ST-A", "CF-A"))
      assert {:ok, :unchanged} = record(context, :settlement_confirmed, confirmed("ST-A", "CF-A"))

      assert count(BalanceContribution) == 1
      [collateral_call] = Ash.read!(CollateralCall)
      assert collateral_call.status == :settled

      confirmations = Enum.filter(receipts(), &(&1.event_kind == :settlement_confirmed))
      assert Enum.map(confirmations, & &1.outcome) |> Enum.sort() == [:applied, :duplicate]
      assert Enum.all?(confirmations, &(&1.confirmation_ref == "CF-A"))
      assert Enum.all?(confirmations, &(&1.settlement_ref == "ST-A"))
    end

    test "a confirmation before its instruction is parked, then applied", context do
      assert {:ok, :parked} = record(context, :settlement_confirmed, confirmed("ST-A", "CF-A"))
      [parked] = Ash.read!(ParkedConfirmation)
      assert parked.applied_at == nil and not parked.unmatched

      ManualClock.move(context.clock_pid, 1_000)

      assert {:ok, :applied} =
               record(context, :settlement_instructed, instructed("ST-A", "20000.0000"))

      [parked] = Ash.read!(ParkedConfirmation)
      assert parked.applied_at == DateTime.add(@start, 1, :second)
      [settlement] = Ash.read!(CollateralSettlement)
      assert settlement.status == :settled and settlement.confirmation_ref == "CF-A"
      assert count(BalanceContribution) == 1
    end

    test "end of day: a parked confirmation becomes unmatched, its exception linked to its receipt",
         context do
      assert {:ok, :parked} = record(context, :settlement_confirmed, confirmed("ST-B", "CF-B"))

      assert {:ok, :applied} =
               record(context, :valuation_day_closed, %{
                 agreement_ref: @agreement,
                 valuation_date: @day
               })

      [parked] = Ash.read!(ParkedConfirmation)
      assert parked.unmatched
      [exception] = Ash.read!(LifecycleException)
      assert exception.kind == :unmatched_event and exception.reference == "CF-B"
      receipt = Ash.get!(LifecycleEventReceipt, exception.event_receipt_id)
      assert receipt.event_kind == :settlement_confirmed and receipt.outcome == :parked
      assert [%{payload: %{settlement_ref: "ST-B"}}] = state!().lifecycle_exceptions
    end

    test "a balance break opens with its owner and clears when the balances agree", context do
      assert {:ok, :applied} =
               record(context, :collateral_balance_reported, balance("20000.0000", @start))

      [break] = Ash.read!(ReconciliationBreak)
      assert break.break_state == :unexplained and break.kind == :value_mismatch
      assert break.owner_ref == "collateral-operations-test" and break.material

      {:ok, :applied} = record(context, :settlement_instructed, instructed("ST-A", "20000.0000"))
      {:ok, :applied} = record(context, :settlement_confirmed, confirmed("ST-A", "CF-A"))

      [break] = Ash.read!(ReconciliationBreak)
      assert break.break_state == :cleared and break.cleared_at != nil
    end
  end

  describe "the shell persists exactly the state the pure core returns" do
    @steps [
      {:collateral_call_issued, &Lifecycle.record_collateral_call_issued/3, :issued_a},
      {:collateral_call_issued, &Lifecycle.record_collateral_call_issued/3, :issued_b},
      {:collateral_call_disputed, &Lifecycle.record_collateral_call_disputed/3, :disputed_b},
      {:dispute_resolved, &Lifecycle.record_dispute_resolved/3, :resolved_b},
      {:settlement_instructed, &SettlementLifecycle.record_settlement_instructed/3,
       :instructed_a},
      {:settlement_confirmed, &SettlementLifecycle.record_settlement_confirmed/3, :parked_b},
      {:collateral_balance_reported, &BalanceLifecycle.record_collateral_balance/3,
       :balance_mismatch},
      {:settlement_confirmed, &SettlementLifecycle.record_settlement_confirmed/3, :confirmed_a},
      {:settlement_confirmed, &SettlementLifecycle.record_settlement_confirmed/3, :confirmed_a},
      {:settlement_failed, &SettlementLifecycle.record_settlement_failed/3, :failed_a},
      {:collateral_call_agreed, &Lifecycle.record_collateral_call_agreed/3, :agreed_b},
      {:settlement_instructed, &SettlementLifecycle.record_settlement_instructed/3,
       :instructed_b},
      {:collateral_balance_reported, &BalanceLifecycle.record_collateral_balance/3,
       :balance_later},
      {:collateral_balance_reported, &BalanceLifecycle.record_collateral_balance/3,
       :balance_next_day},
      {:collateral_call_issued, &Lifecycle.record_collateral_call_issued/3, :issued_c_bank},
      {:collateral_call_cancelled, &Lifecycle.record_collateral_call_cancelled/3, :cancelled_c},
      {:settlement_reinstructed, &SettlementLifecycle.record_settlement_reinstructed/3,
       :reinstructed_a}
    ]

    defp event(:issued_a), do: issued("CC-A", "20000.0000")
    defp event(:issued_b), do: issued("CC-B", "30000.0000")
    defp event(:disputed_b), do: %{collateral_call_ref: "CC-B", disputed_amount: amount("5000")}
    defp event(:resolved_b), do: %{collateral_call_ref: "CC-B", agreed_amount: amount("25000.5")}
    defp event(:instructed_a), do: instructed("ST-A", "10000.0000", "CC-B")
    defp event(:parked_b), do: confirmed("ST-B", "CF-B", @next_day)
    defp event(:balance_mismatch), do: balance("10000.0000", ~U[2026-12-15 20:00:00.123456Z])
    defp event(:confirmed_a), do: confirmed("ST-A", "CF-A")
    defp event(:failed_a), do: %{settlement_ref: "ST-A"}
    defp event(:agreed_b), do: %{collateral_call_ref: "CC-B"}
    defp event(:instructed_b), do: instructed("ST-B", "15000.5000", "CC-B")
    defp event(:balance_later), do: balance("10000.0000", ~U[2026-12-15 21:00:00Z])

    defp event(:balance_next_day),
      do: balance("25000.5000", ~U[2026-12-16 21:00:00Z], @next_day)

    defp event(:issued_c_bank),
      do: %{issued("CC-C", "700.0000", :bank) | valuation_date: @next_day}

    defp event(:cancelled_c), do: %{collateral_call_ref: "CC-C"}
    defp event(:reinstructed_a), do: %{settlement_ref: "ST-A"}

    test "after every step, the rows reload to the core's state", context do
      for {intake_function, core_function, name} <- @steps do
        before = state!()
        now = Veridian.Clock.utc_now(context.clock)
        # The core sees the event as the shell stores it (times at microsecond precision).
        {:ok, expected, outcome} = core_function.(before, Events.normalise(event(name)), now)

        assert {:ok, ^outcome} = record(context, intake_function, event(name)), "step #{name}"
        assert state!() == Rows.canonical(expected), "state differs after step #{name}"

        ManualClock.move(context.clock_pid, 1_500)
      end

      assert count(LifecycleEventReceipt) == length(@steps)
      assert Enum.any?(receipts(), &(&1.outcome == :duplicate))
      assert Enum.any?(receipts(), &(&1.outcome == :exception))
      assert Enum.any?(receipts(), &(&1.outcome == :parked))
    end
  end

  test "the intake waits for the agreement's advisory lock", context do
    parent = self()

    holder =
      Task.async(fn ->
        Repo.transaction(fn ->
          Repo.query!("SELECT pg_advisory_xact_lock($1)", [Intake.lock_key(@agreement)])
          send(parent, :locked)

          receive do
            :release -> :ok
          end
        end)
      end)

    assert_receive :locked, 5_000
    intake = Task.async(fn -> record(context, :collateral_call_issued, issued("CC-A")) end)
    assert Task.yield(intake, 500) == nil
    assert count(CollateralCall) == 0

    send(holder.pid, :release)
    Task.await(holder)
    assert {:ok, :applied} = Task.await(intake)
  end

  describe "link_computed_result (D-146 G-Q4)" do
    setup context do
      {:ok, :applied} = record(context, :collateral_call_issued, issued("CC-A", "20000.0000"))
      :ok
    end

    defp calc_id, do: Id.new!(:calc, :sha256_v1, :crypto.hash(:sha256, "collateral-check"))

    defp link(context, ref, computed),
      do: Intake.link_computed_result(@source, ref, calc_id(), computed, clock: context.clock)

    # obligation: invariant.CheckDifferenceShown
    test "stores the calc_id, the check difference and whether the payer differs", context do
      assert :ok = link(context, "CC-A", %{amount: amount("19999.5000"), payer: :bank})

      [collateral_call] = Ash.read!(CollateralCall)

      assert collateral_call.check_calc_digest == calc_id().digest and
               collateral_call.check_calc_scheme == "sha256_v1"

      assert Decimal.to_string(collateral_call.check_difference) == "0.5000"
      assert collateral_call.payer_differs
      assert state!().collateral_calls["CC-A"].status == :issued
    end

    # obligation: invariant.CheckDifferenceShown
    test "a computed no collateral call counts as 0 and has no payer to differ", context do
      assert :ok = link(context, "CC-A", %{amount: nil, payer: nil})
      [collateral_call] = Ash.read!(CollateralCall)
      assert Decimal.equal?(collateral_call.check_difference, amount("20000.0000"))
      refute collateral_call.payer_differs
    end

    test "an unknown collateral call or a malformed computed amount is refused", context do
      assert {:error, :unknown_collateral_call} =
               link(context, "CC-X", %{amount: nil, payer: nil})

      assert {:error, {:invalid, :amount}} =
               link(context, "CC-A", %{amount: amount("1.00001"), payer: :bank})

      assert [%{check_calc_digest: nil}] = Ash.read!(CollateralCall)
    end
  end

  test "the state of a known agreement starts empty with its opening balance" do
    assert {:ok, %AgreementState{} = state} = Intake.agreement_state(@agreement)
    assert state == AgreementState.new(@agreement, amount("0.0000"))
    assert {:error, :unknown_agreement} = Intake.agreement_state("AGREEMENT-UNKNOWN")
  end
end
