defmodule Veridian.Collateral.Rows do
  @moduledoc """
  Part of `Veridian.Collateral.Intake`: one agreement's rows loaded into a
  `Veridian.Collateral.AgreementState`, and the difference between two states written
  back (the pattern of `Veridian.CalcStore.Rows`). No rule is decided here.

  Loading gives every list of the state in one canonical order (`canonical/1`): by
  its recorded time, then by its fields. The order of a list carries no meaning for
  the rules (they filter and sum), so a state the core returns and the same state
  reloaded compare equal after `canonical/1`.

  Writing relies on the core's contract: it changes rows in place and appends new
  ones, never reorders or deletes. So the first rows of each list of the new state
  are the loaded rows (updated where they differ) and the rest are inserted. Balance
  contributions, balance versions and lifecycle exceptions are append-only: a change
  to a loaded one raises, which rolls the transaction back.

  A lifecycle exception's payload is not a column: it is the payload of its receipt
  (D-146 G-Q1), decoded by the event kind (`Veridian.Collateral.Events`).
  """

  alias Veridian.Collateral.{
    AgreementState,
    BalanceContribution,
    BalanceLifecycle,
    CollateralBalanceVersion,
    CollateralCall,
    CollateralSettlement,
    Events,
    LifecycleEventReceipt,
    LifecycleException,
    ParkedConfirmation
  }

  alias Veridian.Reconciliation.ReconciliationBreak
  require Ash.Query

  @typedoc "The rows behind a loaded state, to write the difference back."
  @type ids :: %{
          collateral_calls: %{String.t() => Ash.Resource.record()},
          settlements: %{String.t() => Ash.Resource.record()},
          parked_confirmations: [Ash.Resource.record()],
          reconciliation_breaks: [Ash.Resource.record()]
        }

  @typedoc "What a write needs besides the two states."
  @type context :: %{
          now: DateTime.t(),
          balance_owner_ref: String.t() | nil,
          receipt_for: (AgreementState.lifecycle_exception() -> Ecto.UUID.t())
        }

  @doc "No rows: what an event whose references resolve to no agreement is applied to."
  @spec no_rows() :: ids()
  def no_rows,
    do: %{
      collateral_calls: %{},
      settlements: %{},
      parked_confirmations: [],
      reconciliation_breaks: []
    }

  # Rows -> state ------------------------------------------------------------------

  @doc "Loads one agreement's rows into its state, lists in canonical order."
  @spec load(String.t(), Decimal.t()) :: {AgreementState.t(), ids()}
  def load(agreement_ref, opening_balance) do
    collateral_calls =
      read(CollateralCall |> Ash.Query.filter(agreement_ref == ^agreement_ref))

    collateral_call_ids = Enum.map(collateral_calls, & &1.id)
    collateral_call_ref = Map.new(collateral_calls, &{&1.id, &1.collateral_call_ref})

    settlements =
      read(
        CollateralSettlement
        |> Ash.Query.filter(collateral_call_id in ^collateral_call_ids)
      )

    settlement_ref = Map.new(settlements, &{&1.id, &1.settlement_ref})
    parked = read(ParkedConfirmation |> Ash.Query.filter(agreement_ref == ^agreement_ref))

    contributions =
      read(BalanceContribution |> Ash.Query.filter(agreement_ref == ^agreement_ref))

    versions =
      read(CollateralBalanceVersion |> Ash.Query.filter(agreement_ref == ^agreement_ref))

    exceptions =
      read(LifecycleException |> Ash.Query.filter(agreement_ref == ^agreement_ref))

    # A break belongs to the agreement through its scope: one per reported date.
    scope_dates =
      versions
      |> Enum.map(& &1.valuation_date)
      |> Enum.uniq()
      |> Map.new(&{BalanceLifecycle.balance_scope(agreement_ref, &1), &1})

    scopes = Map.keys(scope_dates)

    breaks =
      read(
        ReconciliationBreak
        |> Ash.Query.filter(scope_ref in ^scopes and kind == :value_mismatch)
      )

    parked = Enum.sort_by(parked, &sort_key(to_parked(&1)))
    breaks = Enum.sort_by(breaks, &sort_key(to_break(&1, scope_dates)))

    state = %AgreementState{
      agreement_ref: agreement_ref,
      opening_balance: opening_balance,
      collateral_calls:
        Map.new(collateral_calls, &{&1.collateral_call_ref, to_collateral_call(&1)}),
      settlements:
        Map.new(settlements, &{&1.settlement_ref, to_settlement(&1, collateral_call_ref)}),
      parked_confirmations: Enum.map(parked, &to_parked/1),
      balance_contributions: Enum.map(contributions, &to_contribution(&1, settlement_ref)),
      balance_versions: Enum.map(versions, &to_version/1),
      reconciliation_breaks: Enum.map(breaks, &to_break(&1, scope_dates)),
      lifecycle_exceptions: to_exceptions(exceptions)
    }

    ids = %{
      collateral_calls: Map.new(collateral_calls, &{&1.collateral_call_ref, &1}),
      settlements: Map.new(settlements, &{&1.settlement_ref, &1}),
      parked_confirmations: parked,
      reconciliation_breaks: breaks
    }

    {canonical(state), ids}
  end

  defp read(query), do: Ash.read!(query)

  defp to_collateral_call(row) do
    Map.take(row, [
      :collateral_call_ref,
      :agreement_ref,
      :valuation_date,
      :payer,
      :amount,
      :disputed_amount,
      :agreed_amount,
      :status,
      :recorded_at
    ])
  end

  defp to_settlement(row, collateral_call_ref) do
    row
    |> Map.take([
      :settlement_ref,
      :amount,
      :instruction_count,
      :confirmation_ref,
      :settled_on,
      :status,
      :recorded_at
    ])
    |> Map.put(:collateral_call_ref, Map.fetch!(collateral_call_ref, row.collateral_call_id))
  end

  defp to_parked(row) do
    Map.take(row, [
      :agreement_ref,
      :settlement_ref,
      :confirmation_ref,
      :settled_on,
      :received_at,
      :applied_at,
      :unmatched
    ])
  end

  defp to_contribution(row, settlement_ref) do
    row
    |> Map.take([:agreement_ref, :settled_on, :signed_amount, :recorded_at])
    |> Map.put(:settlement_ref, Map.fetch!(settlement_ref, row.settlement_id))
  end

  defp to_version(row) do
    Map.take(row, [
      :agreement_ref,
      :valuation_date,
      :known_at,
      :amount,
      :arrival_ordinal,
      :recorded_at
    ])
  end

  defp to_break(row, scope_dates) do
    row
    |> Map.take([:scope_ref, :kind, :break_state, :opened_at, :cleared_at])
    |> Map.put(:valuation_date, Map.fetch!(scope_dates, row.scope_ref))
  end

  defp to_exceptions([]), do: []

  defp to_exceptions(rows) do
    receipt_ids = rows |> Enum.map(& &1.event_receipt_id) |> Enum.uniq()

    receipts =
      LifecycleEventReceipt
      |> Ash.Query.filter(id in ^receipt_ids)
      |> read()
      |> Map.new(&{&1.id, &1})

    Enum.map(rows, fn row ->
      receipt = Map.fetch!(receipts, row.event_receipt_id)

      %{
        event: row.event,
        event_kind: receipt.event_kind,
        payload: Events.decode(receipt.event_kind, receipt.payload),
        reference: row.reference,
        kind: row.kind,
        reason: row.reason,
        recorded_at: row.recorded_at
      }
    end)
  end

  # Canonical order ----------------------------------------------------------------

  @doc """
  The state with every list in canonical order: by the row's recorded time (received,
  opened or recorded), then by all its fields. Times compare chronologically.
  """
  @spec canonical(AgreementState.t()) :: AgreementState.t()
  def canonical(%AgreementState{} = state) do
    %{
      state
      | parked_confirmations: Enum.sort_by(state.parked_confirmations, &sort_key/1),
        balance_contributions: Enum.sort_by(state.balance_contributions, &sort_key/1),
        balance_versions: Enum.sort_by(state.balance_versions, &sort_key/1),
        reconciliation_breaks: Enum.sort_by(state.reconciliation_breaks, &sort_key/1),
        lifecycle_exceptions: Enum.sort_by(state.lifecycle_exceptions, &sort_key/1)
    }
  end

  @time_fields [:received_at, :opened_at, :recorded_at]

  defp sort_key(row) do
    time = Enum.find_value(@time_fields, &Map.get(row, &1))
    {comparable(time), comparable(row)}
  end

  defp comparable(%DateTime{} = t), do: {:time, DateTime.to_unix(t, :microsecond)}
  defp comparable(%Date{} = d), do: {:date, Date.to_gregorian_days(d)}
  defp comparable(%Decimal{} = d), do: {:decimal, Decimal.to_string(d, :normal)}

  defp comparable(%{} = map),
    do: map |> Enum.sort() |> Enum.map(fn {k, v} -> {k, comparable(v)} end)

  defp comparable(v), do: v

  # State -> rows: only the difference ---------------------------------------------------

  @doc """
  Writes the difference between the loaded state `before` (with its rows `ids`) and
  the state `after` the core returned. Returns `:ok`; raises on a change the core's
  contract forbids (a deleted or reordered row, a changed append-only row).
  """
  @spec write(AgreementState.t(), ids(), AgreementState.t(), context()) :: :ok
  def write(before, ids, after_state, context) do
    collateral_call_ids = write_collateral_calls(before, ids, after_state, context)
    settlement_ids = write_settlements(before, ids, after_state, collateral_call_ids, context)

    append(:balance_contributions, before, after_state, fn c ->
      Ash.create!(BalanceContribution, %{
        settlement_id: Map.fetch!(settlement_ids, c.settlement_ref),
        agreement_ref: c.agreement_ref,
        settled_on: c.settled_on,
        signed_amount: c.signed_amount,
        recorded_at: c.recorded_at
      })
    end)

    append(:balance_versions, before, after_state, &Ash.create!(CollateralBalanceVersion, &1))

    update_or_insert(
      ids.parked_confirmations,
      before.parked_confirmations,
      after_state.parked_confirmations,
      &Ash.create!(ParkedConfirmation, &1)
    )

    update_or_insert(
      ids.reconciliation_breaks,
      before.reconciliation_breaks,
      after_state.reconciliation_breaks,
      &Ash.create!(ReconciliationBreak, break_attrs(&1, after_state.agreement_ref, context))
    )

    append(:lifecycle_exceptions, before, after_state, fn e ->
      Ash.create!(LifecycleException, %{
        agreement_ref: after_state.agreement_ref,
        event: e.event,
        reference: e.reference,
        kind: e.kind,
        reason: e.reason,
        recorded_at: e.recorded_at,
        event_receipt_id: context.receipt_for.(e)
      })
    end)

    :ok
  end

  defp write_collateral_calls(before, ids, after_state, context) do
    Map.new(after_state.collateral_calls, fn {ref, collateral_call} ->
      row =
        case Map.fetch(ids.collateral_calls, ref) do
          :error ->
            Ash.create!(CollateralCall, Map.put(collateral_call, :updated_at, context.now))

          {:ok, row} ->
            if collateral_call == before.collateral_calls[ref],
              do: row,
              else: Ash.update!(row, collateral_call |> changed_only(row) |> stamp(context.now))
        end

      {ref, row.id}
    end)
  end

  defp write_settlements(before, ids, after_state, collateral_call_ids, context) do
    Map.new(after_state.settlements, fn {ref, settlement} ->
      collateral_call_id = Map.fetch!(collateral_call_ids, settlement.collateral_call_ref)

      attrs =
        settlement
        |> Map.delete(:collateral_call_ref)
        |> Map.put(:collateral_call_id, collateral_call_id)

      row =
        case Map.fetch(ids.settlements, ref) do
          :error ->
            Ash.create!(CollateralSettlement, Map.put(attrs, :updated_at, context.now))

          {:ok, row} ->
            if settlement == before.settlements[ref],
              do: row,
              else: Ash.update!(row, attrs |> changed_only(row) |> stamp(context.now))
        end

      {ref, row.id}
    end)
  end

  # Only the attributes that differ from the row (the reference and creation time never do).
  defp changed_only(attrs, row),
    do: attrs |> Enum.reject(fn {k, v} -> Map.get(row, k) == v end) |> Map.new()

  defp stamp(attrs, now), do: Map.put(attrs, :updated_at, now)

  defp append(list, before, after_state, create) do
    old = Map.fetch!(before, list)
    new = Map.fetch!(after_state, list)
    {kept, added} = Enum.split(new, length(old))

    if kept != old do
      raise ArgumentError, "the core changed or removed a recorded #{list} row (append-only)"
    end

    Enum.each(added, create)
  end

  defp update_or_insert(rows, old, new, create) do
    {kept, added} = Enum.split(new, length(old))

    if length(kept) != length(old) do
      raise ArgumentError, "the core removed a recorded row"
    end

    for {row, {was, now}} <- Enum.zip(rows, Enum.zip(old, kept)), was != now do
      Ash.update!(row, now |> Map.delete(:valuation_date) |> changed_only(row))
    end

    Enum.each(added, create)
  end

  # A balance break as spec 32c-b OpenBalanceBreak creates it (16 ReconciliationBreak).
  defp break_attrs(break, agreement_ref, context) do
    %{
      reconciliation_ref: balance_reconciliation_ref(agreement_ref, break.valuation_date),
      scope_ref: break.scope_ref,
      kind: break.kind,
      detail: "reported and derived collateral balance differ",
      material: true,
      owner_ref: context.balance_owner_ref,
      opened_at: break.opened_at,
      escalated: false,
      cleared_at: break.cleared_at,
      break_state: break.break_state
    }
  end

  @doc "The reconciliation of an agreement's balance on a date (one per agreement and date, D-144 G-2)."
  @spec balance_reconciliation_ref(String.t(), Date.t()) :: String.t()
  def balance_reconciliation_ref(agreement_ref, valuation_date),
    do: "collateral balance reconciliation #{agreement_ref} #{Date.to_iso8601(valuation_date)}"
end
