defmodule Veridian.Collateral.Intake do
  @moduledoc """
  The impure shell of the collateral lifecycle: one public function per event of the
  intake surfaces of specs 32c (`CollateralCallIntake`) and 32c-b (`SettlementIntake`),
  plus `link_computed_result/5` (D-146 G-Q4, `Veridian.Collateral.ComputedResultLink`).
  Design note `docs/design/collateral-call-records-design.md` section C. Veridian
  records these events; it issues none and calls nothing outside (D-139).

  Each event function takes `(source_adapter, event, opts)`, `opts` carrying `:clock`
  (a `Veridian.Clock`), and does, in order:

    1. checks the event's shape: exactly its fields, amounts with at most 4 decimals,
       never rounded; a malformed event returns `{:error, {:invalid, field}}`. A field
       the event does not have (a currency, say: base currency only, D-146 G-Q7) is
       malformed;
    2. finds the event's agreement (named by the event, or through the collateral call
       or settlement it names: `Veridian.Collateral.References`) and its terms
       (`config :veridian, :collateral_agreements`); an agreement without terms returns
       `{:error, :unknown_agreement}`, nothing recorded;
    3. checks the permission `collateral.lifecycle.record` for the agreement's
       counterparty (`permitted?/3`, data/permitted of specs 32c and 32c-b; deny by
       default, D-146 G-Q5). A refusal is access control, not a lifecycle exception: it
       is written to the application log (adapter, event, reference, agreement,
       counterparty), returned as `{:error, :not_permitted}`, and nothing is recorded;
    4. in one transaction: takes the agreement's advisory lock, loads its state
       (`Veridian.Collateral.Rows`), checks that the event's reference is not recorded
       under another agreement (`References.foreign_reference/4`: if it is, the event
       is a lifecycle exception), else calls the pure core; writes one
       `LifecycleEventReceipt` with the event's payload and outcome, and the
       difference from the loaded state. Returns `{:ok, outcome}`.

  A database error rolls back everything, the receipt included, and returns `{:error,
  reason}`: the source sees the failure and sends again, so nothing is half-recorded.
  Malformed configuration (terms, permissions) returns `{:error, %ArgumentError{}}`,
  nothing recorded.

  ## Locks

  `pg_advisory_xact_lock` on a 64-bit hash of `"collateral:" <> agreement_ref`, taken
  first in the transaction and held to its end: every event of one agreement is applied
  alone, because the rules read several collateral calls and settlements of the
  agreement and an insert is a phantom for row locks. There is no agreement row to
  lock (spec 32 agreements are not stored yet), hence the advisory lock, a pattern new
  to this code base (the input series row `FOR UPDATE` is the other one).

  ## Events of no agreement

  An event naming a collateral call or settlement that no agreement has (an agreed
  event for an unknown reference, say) has no counterparty: it is permitted to a source
  that holds the permission for some counterparty. It is applied to an empty state:
  the core records its lifecycle exception, stored with no agreement (`agreement_ref`
  nil) beside its receipt. Nothing else can change, so no lock is taken.

  ## Outcomes and receipts

  The receipt's outcome is the core's: applied, parked, duplicate (the core's
  `:unchanged`: a repeated instruction, a repeated or already-applied confirmation by
  its confirmation reference, R-6, R-7) or exception. `valuation_day_closed/3` is not a
  delivered event (no receipt kind in spec 32c-b): it writes no receipt, and the
  unmatched_event exception of each parked confirmation is linked to the receipt of
  that confirmation.
  """

  require Logger
  require Ash.Query

  alias Veridian.{Clock, Repo}

  alias Veridian.Collateral.{
    AgreementState,
    ComputedResultLink,
    Events,
    LifecycleEventReceipt,
    References,
    Rows
  }

  @permission "collateral.lifecycle.record"

  @type outcome :: AgreementState.outcome()
  @type result ::
          {:ok, outcome()}
          | {:error, :not_permitted | :unknown_agreement | {:invalid, atom()} | term()}

  @doc "CollateralCallIssued (32c RecordCollateralCallIssued and its rule family)."
  @spec collateral_call_issued(String.t(), map(), keyword()) :: result()
  def collateral_call_issued(source, event, opts),
    do: record(:collateral_call_issued, source, event, opts)

  @doc "CollateralCallAgreed (32c RecordCollateralCallAgreed)."
  @spec collateral_call_agreed(String.t(), map(), keyword()) :: result()
  def collateral_call_agreed(source, event, opts),
    do: record(:collateral_call_agreed, source, event, opts)

  @doc "CollateralCallDisputed (32c RecordCollateralCallDisputed)."
  @spec collateral_call_disputed(String.t(), map(), keyword()) :: result()
  def collateral_call_disputed(source, event, opts),
    do: record(:collateral_call_disputed, source, event, opts)

  @doc "DisputeResolved (32c RecordDisputeResolved)."
  @spec dispute_resolved(String.t(), map(), keyword()) :: result()
  def dispute_resolved(source, event, opts), do: record(:dispute_resolved, source, event, opts)

  @doc "CollateralCallCancelled (32c RecordCollateralCallCancelled)."
  @spec collateral_call_cancelled(String.t(), map(), keyword()) :: result()
  def collateral_call_cancelled(source, event, opts),
    do: record(:collateral_call_cancelled, source, event, opts)

  @doc "SettlementInstructed (32c-b RecordSettlementInstructed)."
  @spec settlement_instructed(String.t(), map(), keyword()) :: result()
  def settlement_instructed(source, event, opts),
    do: record(:settlement_instructed, source, event, opts)

  @doc "SettlementConfirmed (32c-b RecordSettlementConfirmed, ParkSettlementConfirmation)."
  @spec settlement_confirmed(String.t(), map(), keyword()) :: result()
  def settlement_confirmed(source, event, opts),
    do: record(:settlement_confirmed, source, event, opts)

  @doc "SettlementFailed (32c-b RecordSettlementFailed)."
  @spec settlement_failed(String.t(), map(), keyword()) :: result()
  def settlement_failed(source, event, opts), do: record(:settlement_failed, source, event, opts)

  @doc "SettlementReinstructed (32c-b RecordSettlementReinstructed)."
  @spec settlement_reinstructed(String.t(), map(), keyword()) :: result()
  def settlement_reinstructed(source, event, opts),
    do: record(:settlement_reinstructed, source, event, opts)

  @doc "CollateralBalanceReported (32c-b RecordCollateralBalance, balance breaks)."
  @spec collateral_balance_reported(String.t(), map(), keyword()) :: result()
  def collateral_balance_reported(source, event, opts),
    do: record(:collateral_balance_reported, source, event, opts)

  @doc "ValuationDayClosed (32c-b RecordUnmatchedConfirmation); writes no receipt."
  @spec valuation_day_closed(String.t(), map(), keyword()) :: result()
  def valuation_day_closed(source, event, opts),
    do: record(:valuation_day_closed, source, event, opts)

  @doc "Links a collateral call to its computed result: `Veridian.Collateral.ComputedResultLink`."
  defdelegate link_computed_result(source, collateral_call_ref, calc_id, computed, opts),
    to: ComputedResultLink,
    as: :link

  @doc """
  The state of an agreement as stored, lists in canonical order (`Rows.canonical/1`);
  `{:error, :unknown_agreement}` for an agreement without configured terms. Reads
  without the lock: a consistent snapshot only between events.
  """
  @spec agreement_state(String.t()) :: {:ok, AgreementState.t()} | {:error, :unknown_agreement}
  def agreement_state(agreement_ref) do
    with {:ok, terms} <- terms(agreement_ref) do
      {state, _ids} = Rows.load(agreement_ref, terms.opening_balance)
      {:ok, state}
    end
  end

  # One event ----------------------------------------------------------------------

  defp record(kind, source, event, opts) do
    clock = Keyword.fetch!(opts, :clock)

    with :ok <- Events.check_shape(kind, event),
         agreement_ref = References.agreement_of(kind, event),
         {:ok, terms} <- terms_of(agreement_ref),
         :ok <-
           permit(source, Events.name(kind), Events.reference(kind, event), agreement_ref, terms) do
      event = Events.normalise(event)
      now = Events.usec(Clock.utc_now(clock))
      transact(fn -> apply_event(kind, source, event, {agreement_ref, terms}, now) end)
    end
  rescue
    error in ArgumentError -> {:error, error}
  end

  defp terms_of(nil), do: {:ok, nil}
  defp terms_of(agreement_ref), do: terms(agreement_ref)

  @doc false
  # Refuses, with a log line, a source not permitted for the agreement's counterparty
  # (an event of no agreement: for any counterparty).
  @spec permit(String.t(), String.t(), String.t(), String.t() | nil, map() | nil) ::
          :ok | {:error, :not_permitted}
  def permit(source, event_name, reference, agreement_ref, terms) do
    counterparty = terms && terms.counterparty_ref

    permitted =
      if terms,
        do: permitted?(source, @permission, counterparty),
        else: permitted_for_some_counterparty?(source, @permission)

    if permitted do
      :ok
    else
      Logger.warning(
        "collateral lifecycle event refused, not permitted (#{@permission}): " <>
          "adapter=#{inspect(source)} event=#{event_name} reference=#{inspect(reference)} " <>
          "agreement=#{inspect(agreement_ref)} counterparty=#{inspect(counterparty)}"
      )

      {:error, :not_permitted}
    end
  end

  @doc """
  Whether the source adapter holds the permission for the scope (data/permitted(actor,
  permission, scope); for `collateral.lifecycle.record` the scope is the agreement's
  counterparty_ref). Reads the configured allow-list `config :veridian, :permissions`,
  `%{permission => %{scope => [source]}}`; deny by default. A malformed list raises
  `ArgumentError`.
  """
  @spec permitted?(String.t(), String.t(), String.t()) :: boolean()
  def permitted?(source, permission, scope),
    do: permission |> scopes() |> Map.get(scope, []) |> Enum.member?(source)

  defp permitted_for_some_counterparty?(source, permission),
    do: permission |> scopes() |> Map.values() |> Enum.any?(&Enum.member?(&1, source))

  defp scopes(permission) do
    scopes = :veridian |> Application.fetch_env!(:permissions) |> Map.get(permission, %{})

    valid =
      is_map(scopes) and
        Enum.all?(scopes, fn {scope, sources} ->
          is_binary(scope) and is_list(sources) and Enum.all?(sources, &is_binary/1)
        end)

    if valid,
      do: scopes,
      else: raise(ArgumentError, "malformed permissions for #{permission}: #{inspect(scopes)}")
  end

  defp apply_event(kind, source, event, {agreement_ref, terms}, now) do
    {state, ids, owner_ref} =
      case agreement_ref do
        nil ->
          {%AgreementState{agreement_ref: nil, opening_balance: Decimal.new(0)}, Rows.no_rows(),
           nil}

        agreement_ref ->
          lock!(agreement_ref)
          {state, ids} = Rows.load(agreement_ref, terms.opening_balance)
          {state, ids, terms.balance_owner_ref}
      end

    step =
      case References.foreign_reference(kind, event, state, now) do
        :none ->
          {module, function} = Events.core(kind)
          apply(module, function, [state, event, now])

        exception ->
          exception
      end

    case step do
      {:ok, new_state, outcome} ->
        receipt_for = receipt_for(kind, source, event, state.agreement_ref, outcome, now)
        context = %{now: now, balance_owner_ref: owner_ref, receipt_for: receipt_for}
        :ok = Rows.write(state, ids, new_state, context)
        outcome

      {:error, reason} ->
        Repo.rollback(reason)
    end
  end

  # The receipt of a delivered event, written before its exceptions (which link to it).
  defp receipt_for(:valuation_day_closed, _source, _event, agreement_ref, _outcome, _now),
    do: &parked_receipt_id(agreement_ref, &1)

  defp receipt_for(kind, source, event, agreement_ref, outcome, now) do
    receipt =
      Ash.create!(LifecycleEventReceipt, %{
        agreement_ref: agreement_ref,
        event_kind: kind,
        settlement_ref: Map.get(event, :settlement_ref),
        confirmation_ref: Map.get(event, :confirmation_ref),
        payload: Events.encode(event),
        outcome: receipt_outcome(outcome),
        source: source,
        received_at: now,
        recorded_at: now
      })

    fn _exception -> receipt.id end
  end

  defp receipt_outcome(:applied), do: :applied
  defp receipt_outcome(:parked), do: :parked
  defp receipt_outcome(:unchanged), do: :duplicate
  defp receipt_outcome({:exception, _kind, _reason}), do: :exception

  # An unmatched confirmation's exception belongs to the confirmation that was parked:
  # exactly one receipt parked it (a repeat is a duplicate, a second one an exception).
  defp parked_receipt_id(agreement_ref, %{kind: :unmatched_event, payload: payload}) do
    settlement_ref = payload.settlement_ref
    confirmation_ref = payload.confirmation_ref

    receipts =
      LifecycleEventReceipt
      |> Ash.Query.filter(
        agreement_ref == ^agreement_ref and event_kind == :settlement_confirmed and
          outcome == :parked and settlement_ref == ^settlement_ref and
          confirmation_ref == ^confirmation_ref
      )
      |> Ash.read!()

    case receipts do
      [receipt] ->
        receipt.id

      other ->
        raise ArgumentError,
              "#{length(other)} parked receipts for confirmation #{confirmation_ref} of settlement #{settlement_ref}"
    end
  end

  # Agreement terms ----------------------------------------------------------------

  @doc false
  # The configured terms of an agreement; malformed terms raise ArgumentError.
  @spec terms(String.t()) :: {:ok, map()} | {:error, :unknown_agreement}
  def terms(agreement_ref) do
    case Map.fetch(Application.fetch_env!(:veridian, :collateral_agreements), agreement_ref) do
      {:ok, %{counterparty_ref: counterparty, opening_balance: opening, balance_owner_ref: owner}}
      when is_binary(counterparty) and counterparty != "" and is_binary(opening) and
             is_binary(owner) and owner != "" ->
        balance = Decimal.new(opening)

        if max(0, -balance.exp) > 4,
          do:
            raise(ArgumentError, "opening balance of #{agreement_ref} has more than 4 decimals"),
          else:
            {:ok,
             %{
               counterparty_ref: counterparty,
               opening_balance: balance,
               balance_owner_ref: owner
             }}

      {:ok, other} ->
        raise ArgumentError,
              "malformed terms for collateral agreement #{agreement_ref}: #{inspect(other)}"

      :error ->
        {:error, :unknown_agreement}
    end
  end

  # Transaction and lock -------------------------------------------------------------

  @doc false
  # Runs `fun` in one transaction; a database error is returned, never raised.
  @spec transact((-> term())) :: {:ok, term()} | {:error, term()}
  def transact(fun) do
    case Repo.transaction(fun) do
      {:ok, value} -> {:ok, value}
      {:error, reason} -> {:error, reason}
    end
  rescue
    error in [Ash.Error.Invalid, Ash.Error.Unknown, Postgrex.Error, DBConnection.ConnectionError] ->
      {:error, error}
  end

  @doc false
  # Takes the agreement's advisory lock until the end of the transaction.
  @spec lock!(String.t()) :: :ok
  def lock!(agreement_ref) do
    Repo.query!("SELECT pg_advisory_xact_lock($1)", [lock_key(agreement_ref)])
    :ok
  end

  @doc false
  # The advisory lock key of an agreement: the first 64 bits of a SHA-256, signed.
  @spec lock_key(String.t()) :: integer()
  def lock_key(agreement_ref) do
    <<key::signed-integer-64, _::binary>> = :crypto.hash(:sha256, "collateral:" <> agreement_ref)
    key
  end
end
