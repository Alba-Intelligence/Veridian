defmodule Veridian.Test.CollateralCallProjection do
  @moduledoc """
  The contract between `models/collateral/collateral_call.qnt` and the collateral call
  code, shared by the replay adapters (design note collateral-call-records-design.md
  section D) so that two adapters cannot disagree on it. Test support.

    * Value maps: model id or ordinal to the real value, and back. References are
      letters (`"CC-A"`), never digits, so nothing can read them as ordinals; day and
      known-at ordinals map through fixed lists, never by arithmetic (D-121 (2)); an
      amount of n model units is n x 10,000.0000 (exact `Decimal`). Every "none"
      constant of the model (-1: `NO_COLLATERAL_CALL`, `NO_SETTLEMENT`, `NO_DATE`,
      `NO_CONFIRMATION`, `NO_KNOWN_AT`, `NO_AMOUNT`) maps to nil and nil maps back to -1.
      An id outside the model universe raises: it is never read as none.
    * Messages: a decoded model `Msg` (`{:m_issued, %{...}}`) to the real event
      `{event_kind, payload}` the core takes, and back.
    * `model_view/1`: the model variables the projection covers, from a decoded state.
    * `project_state/1`: the same variables from a `Veridian.Collateral.AgreementState`
      (the lifecycle state, without the network, which the adapter keeps).
  """

  @agreement_ref "AGREEMENT-A"
  @collateral_call_refs ["CC-A", "CC-B", "CC-C"]
  @settlement_refs ["ST-A", "ST-B", "ST-C"]
  @confirmation_refs ["CF-A", "CF-B"]
  @valuation_dates [~D[2026-12-15], ~D[2026-12-16]]
  @known_ats [~U[2026-12-16 09:00:00.000000Z], ~U[2026-12-16 17:00:00.000000Z]]
  # The rounding unit of the lifecycle note, section D.
  @amount_unit Decimal.new("10000.0000")

  @collateral_call_ids [0, 1, 2]
  @settlement_ids [0, 1, 2]
  @day_ordinals [0, 1]

  @none -1

  def agreement_ref, do: @agreement_ref
  def collateral_call_ids, do: @collateral_call_ids
  def settlement_ids, do: @settlement_ids
  def day_ordinals, do: @day_ordinals

  # ------------------------------------------------------------------
  # Value maps
  # ------------------------------------------------------------------

  def collateral_call_ref(@none), do: nil

  def collateral_call_ref(id) when id in @collateral_call_ids,
    do: Enum.at(@collateral_call_refs, id)

  def collateral_call_id(nil), do: @none

  def collateral_call_id(ref) when ref in @collateral_call_refs,
    do: index!(@collateral_call_refs, ref)

  def settlement_ref(@none), do: nil
  def settlement_ref(id) when id in @settlement_ids, do: Enum.at(@settlement_refs, id)

  def settlement_id(nil), do: @none
  def settlement_id(ref) when ref in @settlement_refs, do: index!(@settlement_refs, ref)

  def confirmation_ref(@none), do: nil
  def confirmation_ref(id) when id in [0, 1], do: Enum.at(@confirmation_refs, id)

  def confirmation_id(nil), do: @none
  def confirmation_id(ref) when ref in @confirmation_refs, do: index!(@confirmation_refs, ref)

  def valuation_date(@none), do: nil
  def valuation_date(d) when d in @day_ordinals, do: Enum.at(@valuation_dates, d)

  def day_ordinal(nil), do: @none
  def day_ordinal(%Date{} = date), do: index!(@valuation_dates, date)

  def known_at(@none), do: nil
  def known_at(k) when k in [0, 1], do: Enum.at(@known_ats, k)

  def known_at_ordinal(nil), do: @none
  def known_at_ordinal(%DateTime{} = t), do: index!(@known_ats, t)

  @doc "n model units as an exact amount (n x 10,000.0000); NO_AMOUNT (-1) is nil."
  def amount(@none), do: nil
  def amount(n) when is_integer(n) and n >= 0, do: Decimal.mult(Decimal.new(n), @amount_unit)

  @doc "An amount in model units; raises if it is not a whole number of units (no rounding)."
  def amount_units(nil), do: @none

  def amount_units(%Decimal{} = amount) do
    quotient = amount |> Decimal.div(@amount_unit) |> Decimal.normalize()

    if quotient.exp < 0 do
      raise ArgumentError,
            "amount #{amount} is not a whole number of model units of #{@amount_unit}"
    end

    quotient.sign * quotient.coef * Integer.pow(10, quotient.exp)
  end

  def payer(:counterparty), do: :counterparty
  def payer(:bank), do: :bank

  # The position of a value in its fixed list; a value outside the list raises.
  defp index!(list, value) do
    Enum.find_index(list, &(&1 == value)) ||
      raise ArgumentError, "#{inspect(value)} is outside the model universe #{inspect(list)}"
  end

  # Statuses: the model's names (Itf.decode snake_case) to the Allium values.
  @collateral_call_status %{
    issued: :issued,
    agreed: :agreed,
    disputed: :disputed,
    collateral_call_settled: :settled,
    cancelled: :cancelled,
    superseded: :superseded
  }
  @settlement_status %{pending: :pending, transfer_settled: :settled, failed: :failed}

  defp model_collateral_call_status(real), do: model_status!(@collateral_call_status, real)
  defp model_settlement_status(real), do: model_status!(@settlement_status, real)

  defp model_status!(table, real) do
    Enum.find_value(table, fn {model, code} -> if code == real, do: model end) ||
      raise ArgumentError, "unknown status #{inspect(real)}"
  end

  # ------------------------------------------------------------------
  # Messages
  # ------------------------------------------------------------------

  @doc "A decoded model message as the real event `{event_kind, payload}`."
  def event_of({:m_issued, m}) do
    {:collateral_call_issued,
     %{
       collateral_call_ref: collateral_call_ref(m["collateralCallId"]),
       agreement_ref: @agreement_ref,
       valuation_date: valuation_date(m["valuationDate"]),
       payer: payer(m["payer"]),
       amount: amount(m["amount"])
     }}
  end

  def event_of({:m_agreed, m}),
    do:
      {:collateral_call_agreed,
       %{collateral_call_ref: collateral_call_ref(m["collateralCallId"])}}

  def event_of({:m_disputed, m}) do
    {:collateral_call_disputed,
     %{
       collateral_call_ref: collateral_call_ref(m["collateralCallId"]),
       disputed_amount: amount(m["disputedAmount"])
     }}
  end

  def event_of({:m_resolved, m}) do
    {:dispute_resolved,
     %{
       collateral_call_ref: collateral_call_ref(m["collateralCallId"]),
       agreed_amount: amount(m["agreedAmount"])
     }}
  end

  def event_of({:m_cancelled, m}),
    do:
      {:collateral_call_cancelled,
       %{collateral_call_ref: collateral_call_ref(m["collateralCallId"])}}

  def event_of({:m_instructed, m}) do
    {:settlement_instructed,
     %{
       settlement_ref: settlement_ref(m["settlementId"]),
       collateral_call_ref: collateral_call_ref(m["collateralCallId"]),
       amount: amount(m["amount"])
     }}
  end

  def event_of({:m_confirmed, m}) do
    {:settlement_confirmed,
     %{
       agreement_ref: @agreement_ref,
       settlement_ref: settlement_ref(m["settlementId"]),
       confirmation_ref: confirmation_ref(m["confRef"]),
       settled_on: valuation_date(m["settledOn"])
     }}
  end

  def event_of({:m_failed, m}),
    do: {:settlement_failed, %{settlement_ref: settlement_ref(m["settlementId"])}}

  def event_of({:m_reinstructed, m}),
    do: {:settlement_reinstructed, %{settlement_ref: settlement_ref(m["settlementId"])}}

  def event_of({:m_balance, v}) do
    {:collateral_balance_reported,
     %{
       agreement_ref: @agreement_ref,
       valuation_date: valuation_date(v["valuationDate"]),
       known_at: known_at(v["knownAt"]),
       amount: amount(v["amount"])
     }}
  end

  def event_of(other), do: raise(ArgumentError, "not a model message: #{inspect(other)}")

  @doc "A real event back as the decoded model message."
  def message_of(:collateral_call_issued, p) do
    {:m_issued,
     %{
       "collateralCallId" => collateral_call_id(p.collateral_call_ref),
       "payer" => payer(p.payer),
       "valuationDate" => day_ordinal(p.valuation_date),
       "amount" => amount_units(p.amount)
     }}
  end

  def message_of(:collateral_call_agreed, p),
    do: {:m_agreed, %{"collateralCallId" => collateral_call_id(p.collateral_call_ref)}}

  def message_of(:collateral_call_disputed, p) do
    {:m_disputed,
     %{
       "collateralCallId" => collateral_call_id(p.collateral_call_ref),
       "disputedAmount" => amount_units(p.disputed_amount)
     }}
  end

  def message_of(:dispute_resolved, p) do
    {:m_resolved,
     %{
       "collateralCallId" => collateral_call_id(p.collateral_call_ref),
       "agreedAmount" => amount_units(p.agreed_amount)
     }}
  end

  def message_of(:collateral_call_cancelled, p),
    do: {:m_cancelled, %{"collateralCallId" => collateral_call_id(p.collateral_call_ref)}}

  def message_of(:settlement_instructed, p) do
    {:m_instructed,
     %{
       "settlementId" => settlement_id(p.settlement_ref),
       "collateralCallId" => collateral_call_id(p.collateral_call_ref),
       "amount" => amount_units(p.amount)
     }}
  end

  def message_of(:settlement_confirmed, p), do: {:m_confirmed, confirmed_message(p)}

  def message_of(:settlement_failed, p),
    do: {:m_failed, %{"settlementId" => settlement_id(p.settlement_ref)}}

  def message_of(:settlement_reinstructed, p),
    do: {:m_reinstructed, %{"settlementId" => settlement_id(p.settlement_ref)}}

  def message_of(:collateral_balance_reported, p), do: {:m_balance, balance_version(p)}

  defp confirmed_message(p) do
    %{
      "settlementId" => settlement_id(p.settlement_ref),
      "confRef" => confirmation_id(p.confirmation_ref),
      "settledOn" => day_ordinal(p.settled_on)
    }
  end

  defp balance_version(v) do
    %{
      "valuationDate" => day_ordinal(v.valuation_date),
      "knownAt" => known_at_ordinal(v.known_at),
      "amount" => amount_units(v.amount)
    }
  end

  # ------------------------------------------------------------------
  # Projection
  # ------------------------------------------------------------------

  # The lifecycle variables, then the environment variables (compared first by the
  # adapter: a mismatch there is "not schedulable", not a divergence).
  @state_variables ~w(collateralCalls settlements parked excMsgs dupKeys balApplied breakOpen
                      countedTimes everSettled everParked everBroken received
                      prevCollateralCalls prevSettlements)
  @environment_variables ~w(network delivered faults)

  def state_variables, do: @state_variables
  def environment_variables, do: @environment_variables

  @doc "The model variables the projection covers, from a decoded model state."
  def model_view(state), do: Map.take(state, @state_variables ++ @environment_variables)

  @none_collateral_call %{
    "status" => :not_reported,
    "payer" => :counterparty,
    "valuationDate" => -1,
    "amount" => -1,
    "disputedAmount" => -1,
    "agreedAmount" => -1
  }
  @none_settlement %{
    "status" => :not_instructed,
    "collateralCallId" => -1,
    "amount" => -1,
    "confRef" => -1,
    "instructionCount" => 0,
    "settledOn" => -1
  }

  @doc "The model's initial collateralCalls and settlements (every id not yet reported)."
  def none_collateral_calls, do: Map.new(@collateral_call_ids, &{&1, @none_collateral_call})
  def none_settlements, do: Map.new(@settlement_ids, &{&1, @none_settlement})

  @doc """
  The lifecycle variables of the model from an `AgreementState`. `prevCollateralCalls`
  and `prevSettlements` are not here: the adapter keeps them (the projection before the
  step).
  """
  def project_state(state) do
    %{
      "collateralCalls" => collateral_calls(state),
      "settlements" => settlements(state),
      "parked" =>
        for(
          p <- state.parked_confirmations,
          active?(p),
          into: MapSet.new(),
          do: confirmed_message(p)
        ),
      "excMsgs" => MapSet.new(state.lifecycle_exceptions, &message_of(&1.event_kind, &1.payload)),
      "dupKeys" =>
        for(
          e <- state.lifecycle_exceptions,
          e.kind == :duplicate_open_collateral_call,
          into: MapSet.new(),
          do: %{
            "payer" => e.payload.payer,
            "valuationDate" => day_ordinal(e.payload.valuation_date)
          }
        ),
      "balApplied" => Map.new(@day_ordinals, &{&1, applied_balance(state, &1)}),
      "breakOpen" => Map.new(@day_ordinals, &{&1, break_open?(state, &1)}),
      "countedTimes" =>
        Map.new(@settlement_ids, fn s ->
          ref = settlement_ref(s)
          {s, Enum.count(state.balance_contributions, &(&1.settlement_ref == ref))}
        end),
      "everSettled" => MapSet.new(state.balance_contributions, &settlement_id(&1.settlement_ref)),
      "everParked" => MapSet.new(state.parked_confirmations, &settlement_id(&1.settlement_ref)),
      "everBroken" => MapSet.new(state.reconciliation_breaks, &day_ordinal(&1.valuation_date)),
      "received" => MapSet.new(state.balance_versions, &balance_version/1)
    }
  end

  @doc "The collateralCalls variable from an `AgreementState`."
  def collateral_calls(state) do
    Map.new(@collateral_call_ids, fn id ->
      case Map.fetch(state.collateral_calls, collateral_call_ref(id)) do
        :error ->
          {id, @none_collateral_call}

        {:ok, c} ->
          {id,
           %{
             "status" => model_collateral_call_status(c.status),
             "payer" => payer(c.payer),
             "valuationDate" => day_ordinal(c.valuation_date),
             "amount" => amount_units(c.amount),
             "disputedAmount" => amount_units(c.disputed_amount),
             "agreedAmount" => amount_units(c.agreed_amount)
           }}
      end
    end)
  end

  @doc "The settlements variable from an `AgreementState`."
  def settlements(state) do
    Map.new(@settlement_ids, fn id ->
      case Map.fetch(state.settlements, settlement_ref(id)) do
        :error ->
          {id, @none_settlement}

        {:ok, s} ->
          {id,
           %{
             "status" => model_settlement_status(s.status),
             "collateralCallId" => collateral_call_id(s.collateral_call_ref),
             "amount" => amount_units(s.amount),
             "confRef" => confirmation_id(s.confirmation_ref),
             "instructionCount" => s.instruction_count,
             "settledOn" => day_ordinal(s.settled_on)
           }}
      end
    end)
  end

  defp active?(p), do: p.applied_at == nil and not p.unmatched

  defp applied_balance(state, d) do
    case Veridian.Collateral.BalanceLifecycle.reported_balance(state, valuation_date(d)) do
      nil -> %{"valuationDate" => d, "knownAt" => -1, "amount" => -1}
      v -> balance_version(v)
    end
  end

  defp break_open?(state, d) do
    date = valuation_date(d)

    Enum.any?(
      state.reconciliation_breaks,
      &(&1.valuation_date == date and &1.break_state != :cleared)
    )
  end
end
