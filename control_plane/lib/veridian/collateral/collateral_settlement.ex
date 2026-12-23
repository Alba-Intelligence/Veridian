defmodule Veridian.Collateral.CollateralSettlement do
  @moduledoc """
  One transfer of collateral for a collateral call (spec 32c-b `CollateralSettlement`),
  created by its instruction and keyed by its settlement reference. Status settled
  means confirmed by the collateral system, not protocol completion. A failed transfer
  is re-instructed on the same row (D-144 G-9): `instruction_count` is a count, 1 on
  the first instruction and + 1 per re-instruction, not an ordinal (D-146 G-Q6).

  The amount is in the agreement's base currency (D-146 G-Q7), exact, at most 4
  decimals (D-004). Written only by `Veridian.Collateral.Intake`; never deleted.
  """
  use Ash.Resource,
    domain: Veridian.Collateral,
    data_layer: AshPostgres.DataLayer

  postgres do
    table "collateral_settlements"
    repo Veridian.Repo

    references do
      reference :collateral_call, on_delete: :restrict
    end

    check_constraints do
      check_constraint :status, "status_known",
        check: "status IN ('pending', 'settled', 'failed')",
        message: "unknown collateral settlement status"

      check_constraint :amount, "amount_positive",
        check: "amount > 0",
        message: "a settlement amount is positive"

      check_constraint :amount, "amount_has_at_most_4_decimals",
        check: "scale(amount) <= 4",
        message: "an amount has at most 4 decimals (D-004), never rounded"

      check_constraint :instruction_count, "instruction_count_positive",
        check: "instruction_count >= 1",
        message: "a settlement was instructed at least once"

      check_constraint :confirmation_ref, "confirmation_iff_settled",
        check: "(confirmation_ref IS NOT NULL) = (status = 'settled')",
        message: "a settlement has a confirmation reference exactly when it is settled"

      check_constraint :settled_on, "settled_on_iff_settled",
        check: "(settled_on IS NOT NULL) = (status = 'settled')",
        message: "a settlement has a settlement date exactly when it is settled"
    end

    custom_indexes do
      index [:collateral_call_id]
    end
  end

  attributes do
    uuid_primary_key :id, public?: true
    attribute :settlement_ref, :string, allow_nil?: false, public?: true
    attribute :amount, :decimal, allow_nil?: false, public?: true
    attribute :instruction_count, :integer, allow_nil?: false, public?: true
    attribute :confirmation_ref, :string, public?: true
    attribute :settled_on, :date, public?: true

    attribute :status, :atom,
      constraints: [one_of: [:pending, :settled, :failed]],
      allow_nil?: false,
      public?: true

    attribute :recorded_at, :utc_datetime_usec, allow_nil?: false, public?: true
    attribute :updated_at, :utc_datetime_usec, allow_nil?: false, public?: true
  end

  relationships do
    belongs_to :collateral_call, Veridian.Collateral.CollateralCall,
      allow_nil?: false,
      public?: true
  end

  identities do
    # One settlement reference per transfer (D-144 G-9).
    identity :unique_settlement_ref, [:settlement_ref]
  end

  actions do
    defaults [:read, create: :*, update: :*]
  end
end
