defmodule Veridian.Collateral.AgreementState do
  @moduledoc """
  The lifecycle state of one collateral agreement as plain data: its collateral calls,
  collateral settlements, parked confirmations, balance contributions, collateral
  balance versions, balance breaks and lifecycle exceptions (specs
  `specs/collateral/32c-collateral-call-lifecycle.allium` and
  `32c-b-collateral-call-settlement.allium`; design note
  `docs/design/collateral-call-records-design.md` sections B and C).

  The pure core (`Veridian.Collateral.Lifecycle`, `SettlementLifecycle`,
  `BalanceLifecycle`) takes and returns this struct; the shell loads it from and writes
  it to the database. Each list holds rows in the order they were recorded; nothing
  is ever deleted from a list (a parked confirmation is marked applied or unmatched, a
  break is marked cleared).

  Money is an exact `Decimal` with at most 4 decimals (D-004), never a float; "none"
  is nil, never 0 or -1. Every amount is in the agreement's base currency (single
  currency in slice 1, D-146 G-Q7).

  Shared helpers here: the sums the rules read (`settled_sum/2`, `live_sum/2`), the
  validation of an event's shape, and the recording of a lifecycle exception.
  """

  @type payer :: :counterparty | :bank
  @type collateral_call_status ::
          :issued | :disputed | :agreed | :settled | :cancelled | :superseded
  @type settlement_status :: :pending | :settled | :failed
  @type exception_kind ::
          :duplicate_open_collateral_call
          | :event_not_applicable
          | :conflicting_settlement_event
          | :amount_above_agreed
          | :unmatched_event
  @type event_kind ::
          :collateral_call_issued
          | :collateral_call_agreed
          | :collateral_call_disputed
          | :dispute_resolved
          | :collateral_call_cancelled
          | :settlement_instructed
          | :settlement_confirmed
          | :settlement_failed
          | :settlement_reinstructed
          | :collateral_balance_reported

  @type collateral_call :: %{
          collateral_call_ref: String.t(),
          agreement_ref: String.t(),
          valuation_date: Date.t(),
          payer: payer(),
          amount: Decimal.t(),
          disputed_amount: Decimal.t() | nil,
          agreed_amount: Decimal.t() | nil,
          status: collateral_call_status(),
          recorded_at: DateTime.t()
        }
  @type settlement :: %{
          settlement_ref: String.t(),
          collateral_call_ref: String.t(),
          amount: Decimal.t(),
          instruction_count: pos_integer(),
          confirmation_ref: String.t() | nil,
          settled_on: Date.t() | nil,
          status: settlement_status(),
          recorded_at: DateTime.t()
        }
  @type parked_confirmation :: %{
          agreement_ref: String.t(),
          settlement_ref: String.t(),
          confirmation_ref: String.t(),
          settled_on: Date.t(),
          received_at: DateTime.t(),
          applied_at: DateTime.t() | nil,
          unmatched: boolean()
        }
  @type balance_contribution :: %{
          settlement_ref: String.t(),
          agreement_ref: String.t(),
          settled_on: Date.t(),
          signed_amount: Decimal.t(),
          recorded_at: DateTime.t()
        }
  @type balance_version :: %{
          agreement_ref: String.t(),
          valuation_date: Date.t(),
          known_at: DateTime.t(),
          amount: Decimal.t(),
          arrival_ordinal: non_neg_integer(),
          recorded_at: DateTime.t()
        }
  @type reconciliation_break :: %{
          scope_ref: String.t(),
          valuation_date: Date.t(),
          kind: :value_mismatch,
          break_state: :unexplained | :explained | :cleared,
          opened_at: DateTime.t(),
          cleared_at: DateTime.t() | nil
        }
  @type lifecycle_exception :: %{
          event: String.t(),
          event_kind: event_kind(),
          payload: map(),
          reference: String.t(),
          kind: exception_kind(),
          reason: String.t(),
          recorded_at: DateTime.t()
        }

  @type outcome :: :applied | :parked | :unchanged | {:exception, exception_kind(), String.t()}
  @type result :: {:ok, t(), outcome()} | {:error, {:invalid, atom()}}

  @type t :: %__MODULE__{
          agreement_ref: String.t(),
          opening_balance: Decimal.t(),
          collateral_calls: %{String.t() => collateral_call()},
          settlements: %{String.t() => settlement()},
          parked_confirmations: [parked_confirmation()],
          balance_contributions: [balance_contribution()],
          balance_versions: [balance_version()],
          reconciliation_breaks: [reconciliation_break()],
          lifecycle_exceptions: [lifecycle_exception()]
        }

  @enforce_keys [:agreement_ref, :opening_balance]
  defstruct agreement_ref: nil,
            opening_balance: nil,
            collateral_calls: %{},
            settlements: %{},
            parked_confirmations: [],
            balance_contributions: [],
            balance_versions: [],
            reconciliation_breaks: [],
            lifecycle_exceptions: []

  @max_decimals 4

  @doc "The empty state of an agreement with its opening balance (32 terms, D-144 G-2)."
  @spec new(String.t(), Decimal.t()) :: t()
  def new(agreement_ref, %Decimal{} = opening_balance) when is_binary(agreement_ref) do
    %__MODULE__{agreement_ref: agreement_ref, opening_balance: opening_balance}
  end

  # ------------------------------------------------------------------
  # Sums the rules read (spec 32c deferred functions; model collateral_call.qnt)
  # ------------------------------------------------------------------

  @doc "The open statuses of a collateral call (model `isOpen`)."
  def open?(status), do: status in [:issued, :agreed, :disputed]

  @doc "Settled transfers of a collateral call (model `settledSum`)."
  @spec settled_sum(t(), String.t()) :: Decimal.t()
  def settled_sum(state, collateral_call_ref), do: sum_of(state, collateral_call_ref, [:settled])

  @doc "Settled or pending transfers; failed ones are outside (model `liveSum`, R-8)."
  @spec live_sum(t(), String.t()) :: Decimal.t()
  def live_sum(state, collateral_call_ref),
    do: sum_of(state, collateral_call_ref, [:pending, :settled])

  @doc "A pending or settled transfer exists (model `liveExists`)."
  def live_settlement?(state, collateral_call_ref) do
    Enum.any?(Map.values(state.settlements), fn s ->
      s.collateral_call_ref == collateral_call_ref and s.status in [:pending, :settled]
    end)
  end

  defp sum_of(state, collateral_call_ref, statuses) do
    state.settlements
    |> Map.values()
    |> Enum.filter(&(&1.collateral_call_ref == collateral_call_ref and &1.status in statuses))
    |> Enum.reduce(Decimal.new(0), &Decimal.add(&1.amount, &2))
  end

  @doc "The amount signed by payer: + for the counterparty, - for the bank (32b sign)."
  @spec signed_amount(payer(), Decimal.t()) :: Decimal.t()
  def signed_amount(:counterparty, amount), do: amount
  def signed_amount(:bank, amount), do: Decimal.negate(amount)

  @doc "The collateral call settles once agreed and its settled sum equals the agreed amount (model `settleIfDone`)."
  def settle_if_done(state, collateral_call_ref) do
    collateral_call = Map.fetch!(state.collateral_calls, collateral_call_ref)
    sum = settled_sum(state, collateral_call_ref)

    # spec: 32c-collateral-call-lifecycle#SettleFullySettledCollateralCall
    # model: collateral_call_defs.settleIfDone
    if collateral_call.status == :agreed and Decimal.equal?(sum, collateral_call.agreed_amount) do
      put_in(state.collateral_calls[collateral_call_ref], %{collateral_call | status: :settled})
    else
      state
    end
  end

  # ------------------------------------------------------------------
  # Lifecycle exceptions (32c LifecycleException; never dropped)
  # ------------------------------------------------------------------

  @doc "Records a lifecycle exception with the event's payload; returns the state and its outcome."
  @spec record_exception(t(), map(), DateTime.t()) :: {:ok, t(), outcome()}
  def record_exception(state, exception, now) do
    row = Map.put(exception, :recorded_at, now)
    state = %{state | lifecycle_exceptions: state.lifecycle_exceptions ++ [row]}
    {:ok, state, {:exception, row.kind, row.reason}}
  end

  # ------------------------------------------------------------------
  # Shape of an event (a malformed event is refused, not an exception)
  # ------------------------------------------------------------------

  @doc """
  Checks an event payload has exactly the given fields, each of its kind:
  `:reference` (a non-empty string), `:amount` (a `Decimal` with at most 4 decimals),
  `:date`, `:timestamp`, `:payer`, `:agreement` (this state's agreement reference).
  Answers `:ok` or `{:error, {:invalid, field}}`; never rounds.
  """
  @spec validate(t(), map(), keyword(atom())) :: :ok | {:error, {:invalid, atom()}}
  def validate(state, payload, fields) when is_map(payload) do
    extra = Map.keys(payload) -- Keyword.keys(fields)

    case extra do
      [field | _] ->
        {:error, {:invalid, field}}

      [] ->
        Enum.find_value(fields, :ok, fn {field, kind} ->
          if valid?(state, kind, Map.get(payload, field)),
            do: nil,
            else: {:error, {:invalid, field}}
        end)
    end
  end

  def validate(_state, _payload, _fields), do: {:error, {:invalid, :payload}}

  defp valid?(_state, :reference, v), do: is_binary(v) and v != ""

  defp valid?(_state, :amount, %Decimal{} = v),
    do: is_integer(v.coef) and max(0, -v.exp) <= @max_decimals

  defp valid?(_state, :date, v), do: is_struct(v, Date)
  defp valid?(_state, :timestamp, v), do: is_struct(v, DateTime)
  defp valid?(_state, :payer, v), do: v in [:counterparty, :bank]
  defp valid?(state, :agreement, v), do: v == state.agreement_ref
  defp valid?(_state, _kind, _v), do: false
end
