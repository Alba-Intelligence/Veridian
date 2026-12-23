defmodule Veridian.Collateral.Events do
  @moduledoc """
  The lifecycle events the intake accepts, as data: for each event kind its Allium
  event name (specs 32c and 32c-b surfaces), the pure core function that applies it,
  and its fields with their kinds (as `Veridian.Collateral.AgreementState.validate/3`
  reads them). Used by `Veridian.Collateral.Intake` (shape check before any write) and
  `Veridian.Collateral.Rows` (a receipt's payload decoded back into the event the core
  saw).

  Payload encoding, for the receipt's jsonb column: string keys; an amount as its
  decimal string, exactly as given (`"20000.0000"` stays `"20000.0000"`); a date or a
  time as ISO 8601; a payer as its name. Decoding is the inverse, by the event kind's
  fields, so the decoded event equals the event the core saw.
  """

  alias Veridian.Collateral.{AgreementState, BalanceLifecycle, Lifecycle, SettlementLifecycle}

  @type kind :: AgreementState.event_kind() | :valuation_day_closed

  @events %{
    collateral_call_issued:
      {"CollateralCallIssued", {Lifecycle, :record_collateral_call_issued},
       [
         collateral_call_ref: :reference,
         agreement_ref: :agreement,
         valuation_date: :date,
         payer: :payer,
         amount: :amount
       ]},
    collateral_call_agreed:
      {"CollateralCallAgreed", {Lifecycle, :record_collateral_call_agreed},
       [collateral_call_ref: :reference]},
    collateral_call_disputed:
      {"CollateralCallDisputed", {Lifecycle, :record_collateral_call_disputed},
       [collateral_call_ref: :reference, disputed_amount: :amount]},
    dispute_resolved:
      {"DisputeResolved", {Lifecycle, :record_dispute_resolved},
       [collateral_call_ref: :reference, agreed_amount: :amount]},
    collateral_call_cancelled:
      {"CollateralCallCancelled", {Lifecycle, :record_collateral_call_cancelled},
       [collateral_call_ref: :reference]},
    settlement_instructed:
      {"SettlementInstructed", {SettlementLifecycle, :record_settlement_instructed},
       [settlement_ref: :reference, collateral_call_ref: :reference, amount: :amount]},
    settlement_confirmed:
      {"SettlementConfirmed", {SettlementLifecycle, :record_settlement_confirmed},
       [
         agreement_ref: :agreement,
         settlement_ref: :reference,
         confirmation_ref: :reference,
         settled_on: :date
       ]},
    settlement_failed:
      {"SettlementFailed", {SettlementLifecycle, :record_settlement_failed},
       [settlement_ref: :reference]},
    settlement_reinstructed:
      {"SettlementReinstructed", {SettlementLifecycle, :record_settlement_reinstructed},
       [settlement_ref: :reference]},
    collateral_balance_reported:
      {"CollateralBalanceReported", {BalanceLifecycle, :record_collateral_balance},
       [agreement_ref: :agreement, valuation_date: :date, known_at: :timestamp, amount: :amount]},
    valuation_day_closed:
      {"ValuationDayClosed", {BalanceLifecycle, :close_valuation_day},
       [agreement_ref: :agreement, valuation_date: :date]}
  }

  @doc "Every event kind the intake accepts."
  @spec kinds() :: [kind()]
  def kinds, do: Map.keys(@events)

  @doc "The Allium event name of a kind (`\"CollateralCallIssued\"`)."
  @spec name(kind()) :: String.t()
  def name(kind), do: kind |> spec() |> elem(0)

  @doc "The pure core function `{module, function}` that applies a kind."
  @spec core(kind()) :: {module(), atom()}
  def core(kind), do: kind |> spec() |> elem(1)

  @doc "The fields of a kind with their kinds."
  @spec fields(kind()) :: keyword(atom())
  def fields(kind), do: kind |> spec() |> elem(2)

  defp spec(kind), do: Map.fetch!(@events, kind)

  @doc """
  Checks the shape of an event before any write: exactly the kind's fields, each of its
  kind, amounts with at most 4 decimals (never rounded). The agreement is checked only
  as a reference here; the core checks it is the state's agreement.
  """
  @spec check_shape(kind(), term()) :: :ok | {:error, {:invalid, atom()}}
  def check_shape(kind, event) do
    fields =
      Enum.map(fields(kind), fn
        {field, :agreement} -> {field, :reference}
        other -> other
      end)

    AgreementState.validate(AgreementState.new("", Decimal.new(0)), event, fields)
  end

  @doc "The first reference an event names, for the log line of a refusal."
  @spec reference(kind(), map()) :: String.t()
  def reference(kind, event) do
    {field, _} = Enum.find(fields(kind), fn {_, k} -> k in [:reference, :agreement] end)
    Map.fetch!(event, field)
  end

  @doc """
  The event as it is stored: every time at microsecond precision (what the
  database keeps), every amount with no positive exponent (`1E+2` as `100`). Values
  are unchanged; only their representation is fixed, so the state the core returns
  reloads equal.
  """
  @spec normalise(map()) :: map()
  def normalise(event), do: Map.new(event, fn {k, v} -> {k, normalise_value(v)} end)

  defp normalise_value(%DateTime{} = t), do: usec(t)

  defp normalise_value(%Decimal{exp: exp} = d) when is_integer(exp) and exp > 0,
    do: %{d | coef: d.coef * Integer.pow(10, exp), exp: 0}

  defp normalise_value(v), do: v

  @doc "A time at microsecond precision (the precision of a `utc_datetime_usec` column)."
  @spec usec(DateTime.t()) :: DateTime.t()
  def usec(%DateTime{microsecond: {value, _}} = t), do: %{t | microsecond: {value, 6}}

  @doc "The event's payload for its receipt (jsonb): string keys, values as text."
  @spec encode(map()) :: map()
  def encode(event), do: Map.new(event, fn {k, v} -> {Atom.to_string(k), encode_value(v)} end)

  defp encode_value(%Decimal{} = d), do: Decimal.to_string(d, :normal)
  defp encode_value(%Date{} = d), do: Date.to_iso8601(d)
  defp encode_value(%DateTime{} = t), do: DateTime.to_iso8601(t)
  defp encode_value(v) when is_atom(v), do: Atom.to_string(v)
  defp encode_value(v) when is_binary(v), do: v

  @doc "A receipt's payload decoded back into the event of that kind."
  @spec decode(kind(), map()) :: map()
  def decode(kind, payload) do
    Map.new(fields(kind), fn {field, field_kind} ->
      {field, decode_value(field_kind, Map.fetch!(payload, Atom.to_string(field)))}
    end)
  end

  defp decode_value(:amount, text), do: Decimal.new(text)
  defp decode_value(:date, text), do: Date.from_iso8601!(text)

  defp decode_value(:timestamp, text) do
    {:ok, t, 0} = DateTime.from_iso8601(text)
    t
  end

  defp decode_value(:payer, "counterparty"), do: :counterparty
  defp decode_value(:payer, "bank"), do: :bank
  defp decode_value(kind, text) when kind in [:reference, :agreement], do: text
end
