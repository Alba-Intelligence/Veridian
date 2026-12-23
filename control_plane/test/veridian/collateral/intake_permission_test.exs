defmodule Veridian.Collateral.IntakePermissionTest do
  # The permission of the collateral lifecycle intake, scoped per the agreement's
  # counterparty (`permitted?(source, "collateral.lifecycle.record", counterparty)`, specs
  # 32c and 32c-b surface comments; audit finding M2), the permission and receipt of
  # link_computed_result (M3), and malformed agreement terms returned as `{:error, _}`
  # (L8). config/test.exs: "collateral-system-test" may record for COUNTERPARTY-A and
  # COUNTERPARTY-B, "collateral-system-other" for COUNTERPARTY-C only.
  use Veridian.DataCase, async: false

  import ExUnit.CaptureLog

  alias Veridian.Id

  alias Veridian.Collateral.{
    CollateralCall,
    CollateralSettlement,
    Intake,
    LifecycleEventReceipt,
    LifecycleException
  }

  alias Veridian.Test.ManualClock

  @source "collateral-system-test"
  @other "collateral-system-other"
  @day ~D[2026-12-15]
  @start ~U[2026-12-16 18:00:00.000000Z]

  setup do
    {:ok, pid} = ManualClock.start_link(start: @start)
    %{clock: ManualClock.clock(pid)}
  end

  defp amount(text), do: Decimal.new(text)

  defp issued(collateral_call_ref, agreement \\ "AGREEMENT-A") do
    %{
      collateral_call_ref: collateral_call_ref,
      agreement_ref: agreement,
      valuation_date: @day,
      payer: :counterparty,
      amount: amount("20000.0000")
    }
  end

  defp record(context, intake_function, event, source \\ @source),
    do: apply(Intake, intake_function, [source, event, [clock: context.clock]])

  defp count(resource), do: length(Ash.read!(resource))

  defp refused!(fun, log_parts) do
    log = capture_log(fn -> assert {:error, :not_permitted} = fun.() end)
    for part <- log_parts, do: assert(log =~ part, "log lacks #{part}: #{log}")
  end

  # Replaces an application setting for one test.
  defp put_env!(key, value) do
    old = Application.fetch_env!(:veridian, key)
    Application.put_env(:veridian, key, value)
    on_exit(fn -> Application.put_env(:veridian, key, old) end)
  end

  describe "permission per the agreement's counterparty (M2)" do
    test "an event for an agreement whose counterparty the source may not record is refused",
         context do
      refused!(
        fn -> record(context, :collateral_call_issued, issued("CC-C", "AGREEMENT-C")) end,
        [@source, "CollateralCallIssued", "CC-C", "COUNTERPARTY-C"]
      )

      assert count(LifecycleEventReceipt) == 0 and count(CollateralCall) == 0

      assert {:ok, :applied} =
               record(context, :collateral_call_issued, issued("CC-C", "AGREEMENT-C"), @other)
    end

    test "an event naming a collateral call is checked against the counterparty of its agreement",
         context do
      {:ok, :applied} = record(context, :collateral_call_issued, issued("CC-A"))

      refused!(
        fn ->
          record(context, :collateral_call_agreed, %{collateral_call_ref: "CC-A"}, @other)
        end,
        [@other, "CollateralCallAgreed", "COUNTERPARTY-A"]
      )

      assert [%{status: :issued}] = Ash.read!(CollateralCall)
      assert count(LifecycleEventReceipt) == 1
    end

    test "a settlement event is checked against the counterparty of its settlement's agreement",
         context do
      {:ok, :applied} = record(context, :collateral_call_issued, issued("CC-A"))
      {:ok, :applied} = record(context, :collateral_call_agreed, %{collateral_call_ref: "CC-A"})

      {:ok, :applied} =
        record(context, :settlement_instructed, %{
          settlement_ref: "ST-A",
          collateral_call_ref: "CC-A",
          amount: amount("5000.0000")
        })

      refused!(
        fn -> record(context, :settlement_failed, %{settlement_ref: "ST-A"}, @other) end,
        [@other, "SettlementFailed", "ST-A"]
      )

      confirmation = %{
        agreement_ref: "AGREEMENT-A",
        settlement_ref: "ST-A",
        confirmation_ref: "CF-A",
        settled_on: @day
      }

      refused!(fn -> record(context, :settlement_confirmed, confirmation, @other) end, [@other])
      assert [%{status: :pending}] = Ash.read!(CollateralSettlement)
      assert count(LifecycleEventReceipt) == 3
    end

    test "an event of no agreement needs the permission for some counterparty", context do
      event = %{collateral_call_ref: "CC-X"}
      refused!(fn -> record(context, :collateral_call_agreed, event, "unknown-adapter") end, [])
      assert count(LifecycleEventReceipt) == 0

      assert {:ok, {:exception, :event_not_applicable, _}} =
               record(context, :collateral_call_agreed, event, @other)

      assert [%{agreement_ref: nil}] = Ash.read!(LifecycleException)
    end

    test "deny by default: a permission not configured refuses every source", context do
      put_env!(:permissions, %{})
      refused!(fn -> record(context, :collateral_call_issued, issued("CC-A")) end, [@source])
      assert count(LifecycleEventReceipt) == 0
    end
  end

  describe "link_computed_result: permission and receipt (M3)" do
    setup context do
      {:ok, :applied} = record(context, :collateral_call_issued, issued("CC-A"))
      :ok
    end

    defp calc_id, do: Id.new!(:calc, :sha256_v1, :crypto.hash(:sha256, "collateral-check"))

    defp link(context, source, computed),
      do: Intake.link_computed_result(source, "CC-A", calc_id(), computed, clock: context.clock)

    test "a source not permitted for the counterparty is refused and nothing is linked",
         context do
      refused!(
        fn -> link(context, @other, %{amount: nil, payer: nil}) end,
        [@other, "CC-A", "COUNTERPARTY-A"]
      )

      assert [%{check_calc_digest: nil, check_difference: nil}] = Ash.read!(CollateralCall)
      assert count(LifecycleEventReceipt) == 1
    end

    test "a link writes its receipt with the computed result as received", context do
      assert :ok = link(context, @source, %{amount: amount("19999.5000"), payer: :bank})

      [receipt] =
        Enum.filter(Ash.read!(LifecycleEventReceipt), &(&1.event_kind != :collateral_call_issued))

      assert receipt.event_kind == :computed_result_linked and receipt.outcome == :applied
      assert receipt.agreement_ref == "AGREEMENT-A" and receipt.source == @source
      assert receipt.received_at == @start and receipt.settlement_ref == nil

      assert receipt.payload == %{
               "collateral_call_ref" => "CC-A",
               "calc_id" => Id.to_string(calc_id()),
               "computed_amount" => "19999.5000",
               "computed_payer" => "bank"
             }
    end

    test "a computed no collateral call is received as null amount and payer", context do
      assert :ok = link(context, @source, %{amount: nil, payer: nil})

      receipt =
        Enum.find(Ash.read!(LifecycleEventReceipt), &(&1.event_kind == :computed_result_linked))

      assert receipt.payload["computed_amount"] == nil and
               receipt.payload["computed_payer"] == nil
    end
  end

  describe "malformed agreement terms are an error, never a crash (L8)" do
    test "an opening balance with more than 4 decimals", context do
      put_env!(:collateral_agreements, %{
        "AGREEMENT-A" => %{
          counterparty_ref: "COUNTERPARTY-A",
          opening_balance: "1.00001",
          balance_owner_ref: "collateral-operations-test"
        }
      })

      assert {:error, %ArgumentError{}} = record(context, :collateral_call_issued, issued("CC-A"))
      assert count(LifecycleEventReceipt) == 0 and count(CollateralCall) == 0
    end

    test "terms without a counterparty", context do
      put_env!(:collateral_agreements, %{
        "AGREEMENT-A" => %{opening_balance: "0", balance_owner_ref: "collateral-operations-test"}
      })

      assert {:error, %ArgumentError{}} = record(context, :collateral_call_issued, issued("CC-A"))
      assert count(LifecycleEventReceipt) == 0
    end
  end
end
