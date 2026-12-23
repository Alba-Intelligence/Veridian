defmodule Veridian.Collateral.CollateralSchemaTest do
  @moduledoc """
  The collateral lifecycle schema, its Ash resources and specs 32c, 32c-b and 16 say
  the same thing (D-080; the pattern of `Veridian.SchemaModelTraceTest`). Ash owns the
  schema: every check constraint is declared in a resource and the migration is
  generated from the resources (`mix ash.codegen add_collateral_lifecycle`). This test
  ties each constraint and key to what it enforces:

    * a construct or a text of an Allium spec (`specs/collateral/32c-*`, `32c-b-*`,
      `specs/data/16-*`), or the literals of a spec field or enum;
    * a property of `models/collateral/collateral_call.qnt` (a `val` of its safety);
    * a decision of `docs/design/decisions.md` (D-004: 4 decimals; D-121: 0-based);
    * the identifier code (`Veridian.Id`).

  It then checks that the database enforces the main ones: exact money (no rounding),
  positive amounts, one balance contribution per settlement, one parked confirmation
  per settlement, one open break per scope, and append-only receipts.
  """
  use Veridian.DataCase, async: false

  alias Veridian.Collateral.{
    BalanceContribution,
    CollateralBalanceVersion,
    CollateralCall,
    CollateralSettlement,
    LifecycleEventReceipt,
    LifecycleException,
    ParkedConfirmation
  }

  alias Veridian.Reconciliation.ReconciliationBreak

  @root Path.expand("../../../..", __DIR__)
  @model Path.join(@root, "models/collateral/collateral_call.qnt")
  @decisions Path.join(@root, "docs/design/decisions.md")
  @lc "32c-collateral-call-lifecycle"
  @st "32c-b-collateral-call-settlement"
  @vm "32b-variation-margin"
  @ref "16-trade-and-reference-data"

  @mapping %{
    {CollateralCall, "status_known"} => {:spec_field, @lc, "CollateralCall", "status", :status},
    {CollateralCall, "payer_known"} => {:spec_enum, @vm, "TransferPayer", :payer},
    {CollateralCall, "amount_positive"} => {:spec_text, @lc, "requires: amount > 0"},
    {CollateralCall, "amounts_have_at_most_4_decimals"} => {:decision, "D-004"},
    {CollateralCall, "agreed_within_amount"} => {:model_val, "settledWithinAgreed"},
    {CollateralCall, "issued_has_no_dispute_or_agreement"} =>
      {:spec_text, @lc,
       "agreed_amount: Decimal? when status = disputed | agreed | settled | cancelled | superseded"},
    {CollateralCall, "agreed_amount_once_agreed_or_disputed"} =>
      {:spec_text, @lc,
       "agreed_amount: Decimal? when status = disputed | agreed | settled | cancelled | superseded"},
    {CollateralCall, "disputed_amount_positive_when_disputed"} =>
      {:spec, @lc, "RecordCollateralCallDisputed"},
    {CollateralCall, "check_digest_is_32_bytes"} => {:code, Veridian.Id},
    {CollateralCall, "check_result_is_whole"} => {:spec, @lc, "CheckDifferenceShown"},
    {CollateralSettlement, "status_known"} =>
      {:spec_field, @st, "CollateralSettlement", "status", :status},
    {CollateralSettlement, "amount_positive"} => {:spec, @st, "RecordSettlementInstructed"},
    {CollateralSettlement, "amount_has_at_most_4_decimals"} => {:decision, "D-004"},
    {CollateralSettlement, "instruction_count_positive"} =>
      {:spec_text, @st, "A count (1 on the first instruction"},
    {CollateralSettlement, "confirmation_iff_settled"} =>
      {:spec_text, @st, "confirmation_ref: String? when status = settled"},
    {CollateralSettlement, "settled_on_iff_settled"} =>
      {:spec_text, @st, "settled_on: Timestamp? when status = settled"},
    {BalanceContribution, "signed_amount_has_at_most_4_decimals"} => {:decision, "D-004"},
    {ParkedConfirmation, "applied_or_unmatched_not_both"} =>
      {:spec_text, @st, "an instruction applies only parked rows that are not unmatched"},
    {CollateralBalanceVersion, "amount_has_at_most_4_decimals"} => {:decision, "D-004"},
    {CollateralBalanceVersion, "arrival_ordinal_zero_based"} => {:decision, "D-121"},
    {LifecycleException, "kind_known"} => {:spec_field, @lc, "LifecycleException", "kind", :kind},
    {LifecycleException, "exception_named"} => {:spec, @lc, "ExceptionsNamed"},
    {LifecycleEventReceipt, "event_kind_known"} =>
      {:spec_field, @st, "LifecycleEventReceipt", "event_kind", :event_kind},
    {LifecycleEventReceipt, "outcome_known"} =>
      {:spec_field, @st, "LifecycleEventReceipt", "outcome", :outcome},
    {LifecycleEventReceipt, "confirmation_ref_iff_confirmation"} =>
      {:spec_text, @st, "set for settlement_confirmed: the idempotency key"},
    {ReconciliationBreak, "kind_known"} =>
      {:spec_field, @ref, "ReconciliationBreak", "kind", :kind},
    {ReconciliationBreak, "break_state_known"} =>
      {:spec_field, @ref, "ReconciliationBreak", "break_state", :break_state},
    {ReconciliationBreak, "cleared_iff_cleared"} => {:spec, @st, "ClearBalanceBreak"}
  }

  # Identities and partial unique indexes: what each key enforces.
  @keys %{
    {CollateralCall, :unique_collateral_call_ref} => {:spec, @lc, "RecordCollateralCallIssued"},
    {CollateralSettlement, :unique_settlement_ref} =>
      {:spec_text, @lc, "one settlement reference per transfer"},
    {BalanceContribution, :unique_settlement} => {:model_val, "noTransferCountedTwice"},
    {CollateralBalanceVersion, :unique_arrival_ordinal} => {:decision, "D-121"},
    {ParkedConfirmation, "parked_confirmations_one_waiting_index"} =>
      {:spec, @st, "ParkSettlementConfirmation"},
    {ReconciliationBreak, "reconciliation_breaks_one_open_index"} =>
      {:spec, @st, "OpenBalanceBreak"}
  }

  @resources [
    CollateralCall,
    CollateralSettlement,
    BalanceContribution,
    ParkedConfirmation,
    CollateralBalanceVersion,
    LifecycleException,
    LifecycleEventReceipt,
    ReconciliationBreak
  ]

  defp declared do
    for r <- @resources,
        c <- AshPostgres.DataLayer.Info.check_constraints(r),
        into: MapSet.new(),
        do: {r, c.name}
  end

  defp declared_keys do
    identities =
      for r <- @resources, i <- Ash.Resource.Info.identities(r), do: {r, i.name}

    partial =
      for r <- @resources,
          i <- AshPostgres.DataLayer.Info.custom_indexes(r),
          i.unique,
          do: {r, i.name}

    MapSet.new(identities ++ partial)
  end

  defp spec_source(spec) do
    [path] = Path.wildcard(Path.join([@root, "specs", "*", spec <> ".allium"]))
    File.read!(path)
  end

  defp literals(text) do
    text |> String.split("|", trim: true) |> Enum.map(&String.trim/1) |> MapSet.new()
  end

  defp spec_enum(spec, name) do
    [_, body] = Regex.run(~r/enum #{name} \{([^}]*)\}/, spec_source(spec))
    literals(body)
  end

  # The literals of an inline enum field inside `entity Name { ... }`, on one line or
  # continued on lines that start with `|`. A trailing `--` comment is ignored.
  defp spec_field(spec, entity, field) do
    [_, block] = Regex.run(~r/entity #{entity} \{(.*?)\n\}/s, spec_source(spec))
    [_, body] = Regex.run(~r/\n\s+#{field}: ([a-z_ |]+(?:\n\s+\|[a-z_ |]+)*)/, block)
    literals(body)
  end

  defp allowed_values(resource, attribute) do
    resource
    |> Ash.Resource.Info.attribute(attribute)
    |> Map.fetch!(:constraints)
    |> Keyword.fetch!(:one_of)
    |> Enum.map(&Atom.to_string/1)
    |> MapSet.new()
  end

  defp safety_block do
    [_, block] = Regex.run(~r/val safety = and \{(.*?)\}/s, File.read!(@model))
    block
  end

  test "every collateral constraint says what it enforces, and nothing else is mapped" do
    assert declared() == MapSet.new(Map.keys(@mapping))
  end

  test "every collateral key says what it enforces" do
    assert declared_keys() == MapSet.new(Map.keys(@keys))
  end

  test "every target named exists" do
    for {_, target} <- Map.to_list(@mapping) ++ Map.to_list(@keys) do
      case target do
        {:spec, spec, construct} ->
          assert spec_source(spec) =~ ~r/(invariant|rule)\s+#{construct}\b/,
                 "#{spec}.allium has no #{construct}"

        {:spec_text, spec, text} ->
          assert String.contains?(spec_source(spec), text), "#{spec}.allium lacks: #{text}"

        {:model_val, name} ->
          assert File.read!(@model) =~ ~r/val #{name} =/, "collateral_call.qnt has no #{name}"
          assert safety_block() =~ name, "#{name} is not part of collateral_call.qnt safety"

        {:decision, id} ->
          assert File.read!(@decisions) =~ "| #{id} |", "decisions.md has no #{id}"

        _ ->
          :ok
      end
    end
  end

  test "the values an enum column may take are exactly the spec's" do
    for {{resource, _}, target} <- @mapping do
      case target do
        {:spec_enum, spec, name, attribute} ->
          assert allowed_values(resource, attribute) == spec_enum(spec, name),
                 "#{inspect(resource)}.#{attribute} differs from #{spec} enum #{name}"

        {:spec_field, spec, entity, field, attribute} ->
          assert allowed_values(resource, attribute) == spec_field(spec, entity, field),
                 "#{inspect(resource)}.#{attribute} differs from #{spec} #{entity}.#{field}"

        _ ->
          :ok
      end
    end
  end

  test "the database has exactly the declared constraints" do
    tables = Enum.map(@resources, &AshPostgres.DataLayer.Info.table/1)

    %{rows: rows} =
      Ecto.Adapters.SQL.query!(
        Veridian.Repo,
        """
        SELECT t.relname, c.conname FROM pg_constraint c
        JOIN pg_class t ON t.oid = c.conrelid
        WHERE c.contype = 'c' AND t.relname = ANY($1)
        """,
        [tables]
      )

    expected =
      MapSet.new(declared(), fn {r, name} -> {AshPostgres.DataLayer.Info.table(r), name} end)

    assert MapSet.new(rows, fn [table, name] -> {table, name} end) == expected
  end

  test "a receipt, a balance contribution, a balance version and an exception are never updated" do
    for resource <- [
          LifecycleEventReceipt,
          BalanceContribution,
          CollateralBalanceVersion,
          LifecycleException
        ] do
      assert Ash.Resource.Info.actions(resource) |> Enum.map(& &1.type) |> Enum.sort() ==
               [:create, :read],
             "#{inspect(resource)} has an action other than create and read"
    end
  end

  # ------------------------------------------------------------------
  # The database enforces the main constraints (each a negative control).
  # ------------------------------------------------------------------

  @recorded ~U[2026-12-16 18:00:00.000000Z]

  defp collateral_call_attrs(overrides) do
    Map.merge(
      %{
        collateral_call_ref: "CC-A",
        agreement_ref: "AGREEMENT-A",
        valuation_date: ~D[2026-12-15],
        payer: :counterparty,
        amount: Decimal.new("20000.0000"),
        status: :issued,
        payer_differs: false,
        recorded_at: @recorded,
        updated_at: @recorded
      },
      overrides
    )
  end

  defp create(resource, attrs), do: Ash.create(resource, attrs)

  test "an amount with more than 4 decimals is refused, never rounded (D-004)" do
    assert {:error, _} =
             create(CollateralCall, collateral_call_attrs(%{amount: Decimal.new("1.00001")}))

    assert {:ok, collateral_call} =
             create(CollateralCall, collateral_call_attrs(%{amount: Decimal.new("1.0001")}))

    assert Decimal.equal?(collateral_call.amount, Decimal.new("1.0001"))
    assert Ash.read!(CollateralCall) |> Enum.map(&Decimal.to_string(&1.amount)) == ["1.0001"]
  end

  test "an amount that is not positive is refused" do
    assert {:error, _} =
             create(CollateralCall, collateral_call_attrs(%{amount: Decimal.new("0")}))
  end

  test "a collateral call reference is recorded once" do
    assert {:ok, _} = create(CollateralCall, collateral_call_attrs(%{}))
    assert {:error, _} = create(CollateralCall, collateral_call_attrs(%{}))
  end

  test "an issued collateral call has no agreed amount; an agreed one has one" do
    assert {:error, _} =
             create(
               CollateralCall,
               collateral_call_attrs(%{agreed_amount: Decimal.new("1.0000")})
             )

    assert {:error, _} = create(CollateralCall, collateral_call_attrs(%{status: :agreed}))
  end

  defp settlement!(status \\ :settled) do
    {:ok, collateral_call} = create(CollateralCall, collateral_call_attrs(%{}))

    settled = status == :settled

    {:ok, settlement} =
      create(CollateralSettlement, %{
        settlement_ref: "ST-A",
        collateral_call_id: collateral_call.id,
        amount: Decimal.new("100.0000"),
        instruction_count: 1,
        confirmation_ref: if(settled, do: "CF-A"),
        settled_on: if(settled, do: ~D[2026-12-15]),
        status: status,
        recorded_at: @recorded,
        updated_at: @recorded
      })

    settlement
  end

  test "a settled settlement has its confirmation; a pending one has none" do
    {:ok, collateral_call} = create(CollateralCall, collateral_call_attrs(%{}))

    assert {:error, _} =
             create(CollateralSettlement, %{
               settlement_ref: "ST-A",
               collateral_call_id: collateral_call.id,
               amount: Decimal.new("100.0000"),
               instruction_count: 1,
               status: :settled,
               recorded_at: @recorded,
               updated_at: @recorded
             })

    assert {:error, _} =
             create(CollateralSettlement, %{
               settlement_ref: "ST-A",
               collateral_call_id: collateral_call.id,
               amount: Decimal.new("100.0000"),
               instruction_count: 0,
               status: :pending,
               recorded_at: @recorded,
               updated_at: @recorded
             })
  end

  test "a settlement adds at most one balance contribution (NoTransferCountedTwice)" do
    settlement = settlement!()

    contribution = %{
      settlement_id: settlement.id,
      agreement_ref: "AGREEMENT-A",
      settled_on: ~D[2026-12-15],
      signed_amount: Decimal.new("100.0000"),
      recorded_at: @recorded
    }

    assert {:ok, _} = create(BalanceContribution, contribution)
    assert {:error, _} = create(BalanceContribution, contribution)
  end

  test "only one confirmation of a settlement waits; applied and unmatched ones are kept" do
    parked = %{
      agreement_ref: "AGREEMENT-A",
      settlement_ref: "ST-A",
      confirmation_ref: "CF-A",
      settled_on: ~D[2026-12-15],
      received_at: @recorded,
      unmatched: false
    }

    assert {:ok, _} = create(ParkedConfirmation, parked)
    assert {:error, _} = create(ParkedConfirmation, %{parked | confirmation_ref: "CF-B"})
    assert {:ok, _} = create(ParkedConfirmation, %{parked | unmatched: true})
    assert {:ok, _} = create(ParkedConfirmation, Map.put(parked, :applied_at, @recorded))

    assert {:error, _} =
             create(
               ParkedConfirmation,
               Map.merge(parked, %{applied_at: @recorded, unmatched: true})
             )
  end

  test "an open break is not duplicated; a cleared one is kept beside a new one" do
    break = %{
      reconciliation_ref: "collateral balance reconciliation AGREEMENT-A 2026-12-15",
      scope_ref: "collateral balance AGREEMENT-A 2026-12-15",
      kind: :value_mismatch,
      detail: "reported and derived collateral balance differ",
      material: true,
      owner_ref: "collateral-operations-test",
      opened_at: @recorded,
      escalated: false,
      break_state: :unexplained
    }

    assert {:ok, _} = create(ReconciliationBreak, break)
    assert {:error, _} = create(ReconciliationBreak, break)

    assert {:error, _} =
             create(ReconciliationBreak, %{break | break_state: :cleared})

    assert {:ok, _} =
             create(
               ReconciliationBreak,
               Map.merge(break, %{break_state: :cleared, cleared_at: @recorded})
             )
  end

  test "balance versions of an agreement and date have distinct 0-based arrival ordinals" do
    version = %{
      agreement_ref: "AGREEMENT-A",
      valuation_date: ~D[2026-12-15],
      known_at: @recorded,
      amount: Decimal.new("-5.0000"),
      arrival_ordinal: 0,
      recorded_at: @recorded
    }

    assert {:ok, _} = create(CollateralBalanceVersion, version)
    assert {:error, _} = create(CollateralBalanceVersion, version)
    assert {:error, _} = create(CollateralBalanceVersion, %{version | arrival_ordinal: -1})
  end
end
