defmodule Veridian.Collateral.BalanceLifecycle do
  @moduledoc """
  The collateral balance of spec 32c-b as pure functions: balance versions, the
  reported and derived balance, the balance break and the end-of-day rule
  (`specs/collateral/32c-b-collateral-call-settlement.allium`; design note
  `docs/design/collateral-call-records-design.md` section C).

  `record_collateral_balance/3` is the model handler `hBalance` of
  `models/collateral/collateral_call.qnt`; `reevaluate_breaks/2` is the model's
  `breaksOf`, run at the end of every step of every handler; `close_valuation_day/3`
  is Allium only (time is not modelled), built and unit-tested, not replayed.

  The reported balance of a date is the version with the greatest `known_at`, a tie
  going to the later arrival, the greater `arrival_ordinal` (spec 01 resolution, R-10,
  as `hBalance` takes `>=`). The derived balance is the opening balance plus the
  signed amounts of the balance contributions settled on or before the date. A
  balance break (spec 16 ReconciliationBreak, kind value_mismatch) is open exactly
  while the two differ; it is never duplicated and, once cleared, is kept.
  """

  alias Veridian.Collateral.{AgreementState, Lifecycle}

  @doc "A balance version reported by the source (CollateralBalanceReported)."
  @spec record_collateral_balance(AgreementState.t(), map(), DateTime.t()) ::
          AgreementState.result()
  def record_collateral_balance(state, event, now) do
    fields = [
      agreement_ref: :agreement,
      valuation_date: :date,
      known_at: :timestamp,
      amount: :amount
    ]

    with :ok <- AgreementState.validate(state, event, fields) do
      # spec: 32c-b-collateral-call-settlement#RecordCollateralBalance
      # model: collateral_call.hBalance (every version kept; resolution by known_at, then arrival)
      arrival_ordinal =
        Enum.count(state.balance_versions, &(&1.valuation_date == event.valuation_date))

      version = %{
        agreement_ref: event.agreement_ref,
        valuation_date: event.valuation_date,
        known_at: event.known_at,
        amount: event.amount,
        arrival_ordinal: arrival_ordinal,
        recorded_at: now
      }

      Lifecycle.finish(
        {:ok, %{state | balance_versions: state.balance_versions ++ [version]}, :applied},
        now
      )
    end
  end

  @doc "The reported balance version of a date, or nil when none was reported."
  @spec reported_balance(AgreementState.t(), Date.t()) :: AgreementState.balance_version() | nil
  def reported_balance(state, valuation_date) do
    case Enum.filter(state.balance_versions, &(&1.valuation_date == valuation_date)) do
      [] ->
        nil

      versions ->
        Enum.max_by(versions, &{DateTime.to_unix(&1.known_at, :microsecond), &1.arrival_ordinal})
    end
  end

  @doc "Opening balance plus the signed balance contributions settled on or before the date."
  @spec derived_balance(AgreementState.t(), Date.t()) :: Decimal.t()
  def derived_balance(state, valuation_date) do
    state.balance_contributions
    |> Enum.filter(&(Date.compare(&1.settled_on, valuation_date) != :gt))
    |> Enum.reduce(state.opening_balance, &Decimal.add(&1.signed_amount, &2))
  end

  @doc """
  Opens or clears the balance break of every date with a reported balance (model
  `breaksOf`, run in every commit). A date without a reported balance has no break.
  """
  @spec reevaluate_breaks(AgreementState.t(), DateTime.t()) :: AgreementState.t()
  def reevaluate_breaks(state, now) do
    state.balance_versions
    |> Enum.map(& &1.valuation_date)
    |> Enum.uniq()
    |> Enum.reduce(state, &reevaluate_break(&2, &1, now))
  end

  defp reevaluate_break(state, valuation_date, now) do
    mismatch =
      not Decimal.equal?(
        reported_balance(state, valuation_date).amount,
        derived_balance(state, valuation_date)
      )

    open = Enum.find_index(state.reconciliation_breaks, &open_on?(&1, valuation_date))

    cond do
      mismatch and open == nil ->
        # spec: 32c-b-collateral-call-settlement#OpenBalanceBreak
        break = %{
          scope_ref: balance_scope(state.agreement_ref, valuation_date),
          valuation_date: valuation_date,
          kind: :value_mismatch,
          break_state: :unexplained,
          opened_at: now,
          cleared_at: nil
        }

        %{state | reconciliation_breaks: state.reconciliation_breaks ++ [break]}

      not mismatch and open != nil ->
        # spec: 32c-b-collateral-call-settlement#ClearBalanceBreak
        breaks =
          List.update_at(
            state.reconciliation_breaks,
            open,
            &%{&1 | break_state: :cleared, cleared_at: now}
          )

        %{state | reconciliation_breaks: breaks}

      true ->
        state
    end
  end

  defp open_on?(break, valuation_date),
    do: break.valuation_date == valuation_date and break.break_state != :cleared

  @doc "The scope of a balance break: the agreement and the date (16 scope_ref)."
  def balance_scope(agreement_ref, valuation_date),
    do: "collateral balance #{agreement_ref} #{Date.to_iso8601(valuation_date)}"

  @doc """
  End of a valuation day (ValuationDayClosed, Allium only): every parked confirmation
  of that day still without its instruction becomes unmatched, with an unmatched_event
  exception; it is never applied afterwards.
  """
  @spec close_valuation_day(AgreementState.t(), map(), DateTime.t()) :: AgreementState.result()
  def close_valuation_day(state, event, now) do
    with :ok <-
           AgreementState.validate(state, event, agreement_ref: :agreement, valuation_date: :date) do
      # spec: 32c-b-collateral-call-settlement#RecordUnmatchedConfirmation
      unmatched? = fn p ->
        p.applied_at == nil and not p.unmatched and p.settled_on == event.valuation_date
      end

      case Enum.filter(state.parked_confirmations, unmatched?) do
        [] ->
          {:ok, state, :unchanged}

        rows ->
          parked =
            Enum.map(
              state.parked_confirmations,
              &if(unmatched?.(&1), do: %{&1 | unmatched: true}, else: &1)
            )

          state = %{state | parked_confirmations: parked}

          reason =
            "confirmation received before its instruction, none by the end of the valuation day"

          state =
            Enum.reduce(rows, state, fn p, acc ->
              payload =
                Map.take(p, [:agreement_ref, :settlement_ref, :confirmation_ref, :settled_on])

              {:ok, acc, _} =
                Lifecycle.exception(
                  acc,
                  payload,
                  :settlement_confirmed,
                  p.confirmation_ref,
                  :unmatched_event,
                  reason,
                  now
                )

              acc
            end)

          {:ok, state, :applied}
      end
    end
  end
end
