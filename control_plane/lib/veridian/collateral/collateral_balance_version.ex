defmodule Veridian.Collateral.CollateralBalanceVersion do
  @moduledoc """
  One version of the collateral balance of an agreement and valuation date, as the
  back-office collateral management team's feed reports it (spec 32c-b
  `CollateralBalanceVersion`; authoritative, D-144 G-2). Kept in its own table, not the
  spec 01 input series (D-146 G-Q9): the amount is a column, signed (held positive,
  posted negative, 32b), base currency (D-146 G-Q7).

  `known_at` is the source's knowledge time. `arrival_ordinal` is the 0-based order in
  which the versions of one agreement and date arrived (D-121). The reported balance
  of a date is the version with the greatest `known_at`, a tie going to the greater
  `arrival_ordinal` (R-10). Every version is kept; never updated or deleted.
  """
  use Ash.Resource,
    domain: Veridian.Collateral,
    data_layer: AshPostgres.DataLayer

  postgres do
    table "collateral_balance_versions"
    repo Veridian.Repo

    check_constraints do
      check_constraint :amount, "amount_has_at_most_4_decimals",
        check: "scale(amount) <= 4",
        message: "an amount has at most 4 decimals (D-004), never rounded"

      check_constraint :arrival_ordinal, "arrival_ordinal_zero_based",
        check: "arrival_ordinal >= 0",
        message: "an arrival ordinal is 0-based (D-121)"
    end

    custom_indexes do
      # Resolution reads the versions of one agreement and date by knowledge time.
      index [:agreement_ref, :valuation_date, :known_at]
    end
  end

  attributes do
    uuid_primary_key :id, public?: true
    attribute :agreement_ref, :string, allow_nil?: false, public?: true
    attribute :valuation_date, :date, allow_nil?: false, public?: true
    attribute :known_at, :utc_datetime_usec, allow_nil?: false, public?: true
    attribute :amount, :decimal, allow_nil?: false, public?: true
    attribute :arrival_ordinal, :integer, allow_nil?: false, public?: true
    attribute :recorded_at, :utc_datetime_usec, allow_nil?: false, public?: true
  end

  identities do
    identity :unique_arrival_ordinal, [:agreement_ref, :valuation_date, :arrival_ordinal]
  end

  actions do
    defaults [:read, create: :*]
  end
end
