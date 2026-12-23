defmodule Veridian.Collateral.CollateralCall do
  @moduledoc """
  A collateral call as the collateral system reports it, keyed by its collateral call
  reference (spec 32c `CollateralCall`, D-144 G-1). Veridian's own figure is the
  computed collateral call of 32b; `link_computed_result` (D-146 G-Q4) stores its
  calc_id (`check_calc_digest`, `check_calc_scheme`, as `CalcNode`), the check
  difference (reported amount less the computed amount) and whether the payer differs.
  Until linked, the three check columns are nil.

  Amounts are in the agreement's base currency (D-146 G-Q7), exact, at most 4 decimals
  (D-004). An agreed or disputed collateral call keeps its agreed and disputed amounts
  when it is later cancelled or superseded (as the model `collateral_call.qnt` does).
  Written only by `Veridian.Collateral.Intake`; never deleted.
  """
  use Ash.Resource,
    domain: Veridian.Collateral,
    data_layer: AshPostgres.DataLayer

  postgres do
    table "collateral_calls"
    repo Veridian.Repo

    # Each constraint names what it enforces: see Veridian.Collateral.CollateralSchemaTest.
    check_constraints do
      check_constraint :status, "status_known",
        check: "status IN ('issued', 'disputed', 'agreed', 'settled', 'cancelled', 'superseded')",
        message: "unknown collateral call status"

      check_constraint :payer, "payer_known",
        check: "payer IN ('counterparty', 'bank')",
        message: "unknown payer"

      check_constraint :amount, "amount_positive",
        check: "amount > 0",
        message: "a collateral call amount is positive"

      check_constraint :amount, "amounts_have_at_most_4_decimals",
        check:
          "scale(amount) <= 4 AND coalesce(scale(disputed_amount), 0) <= 4 AND coalesce(scale(agreed_amount), 0) <= 4 AND coalesce(scale(check_difference), 0) <= 4",
        message: "an amount has at most 4 decimals (D-004), never rounded"

      check_constraint :agreed_amount, "agreed_within_amount",
        check: "agreed_amount IS NULL OR (agreed_amount >= 0 AND agreed_amount <= amount)",
        message: "an agreed amount lies between 0 and the collateral call amount"

      check_constraint :status, "issued_has_no_dispute_or_agreement",
        check: "status <> 'issued' OR (disputed_amount IS NULL AND agreed_amount IS NULL)",
        message: "an issued collateral call has no disputed or agreed amount"

      check_constraint :agreed_amount, "agreed_amount_once_agreed_or_disputed",
        check: "status NOT IN ('disputed', 'agreed', 'settled') OR agreed_amount IS NOT NULL",
        message: "a disputed, agreed or settled collateral call has an agreed amount"

      check_constraint :disputed_amount, "disputed_amount_positive_when_disputed",
        check:
          "(disputed_amount IS NULL OR disputed_amount > 0) AND (status <> 'disputed' OR disputed_amount IS NOT NULL)",
        message: "a disputed amount is positive and a disputed collateral call has one"

      check_constraint :check_calc_digest, "check_digest_is_32_bytes",
        check: "check_calc_digest IS NULL OR octet_length(check_calc_digest) = 32",
        message: "a calc_id digest is 32 bytes"

      check_constraint :check_calc_digest, "check_result_is_whole",
        check:
          "(check_calc_digest IS NULL) = (check_calc_scheme IS NULL) AND (check_calc_digest IS NULL) = (check_difference IS NULL) AND (check_calc_digest IS NOT NULL OR NOT payer_differs)",
        message:
          "a linked check has its calc_id and difference; an unlinked one has no payer difference"
    end

    custom_indexes do
      # The supersede check reads the open collateral calls of one key.
      index [:agreement_ref, :payer, :valuation_date]
    end
  end

  attributes do
    uuid_primary_key :id, public?: true
    attribute :collateral_call_ref, :string, allow_nil?: false, public?: true
    attribute :agreement_ref, :string, allow_nil?: false, public?: true
    attribute :valuation_date, :date, allow_nil?: false, public?: true

    attribute :payer, :atom,
      constraints: [one_of: [:counterparty, :bank]],
      allow_nil?: false,
      public?: true

    attribute :amount, :decimal, allow_nil?: false, public?: true
    attribute :disputed_amount, :decimal, public?: true
    attribute :agreed_amount, :decimal, public?: true

    attribute :status, :atom,
      constraints: [one_of: [:issued, :disputed, :agreed, :settled, :cancelled, :superseded]],
      allow_nil?: false,
      public?: true

    attribute :check_calc_digest, :binary, public?: true
    attribute :check_calc_scheme, :string, public?: true
    attribute :check_difference, :decimal, public?: true
    attribute :payer_differs, :boolean, allow_nil?: false, default: false, public?: true
    attribute :recorded_at, :utc_datetime_usec, allow_nil?: false, public?: true
    attribute :updated_at, :utc_datetime_usec, allow_nil?: false, public?: true
  end

  identities do
    # RecordCollateralCallIssued requires that no collateral call has the reference.
    identity :unique_collateral_call_ref, [:collateral_call_ref]
  end

  actions do
    defaults [:read, create: :*, update: :*]
  end
end
