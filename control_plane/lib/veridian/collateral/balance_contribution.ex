defmodule Veridian.Collateral.BalanceContribution do
  @moduledoc """
  The entry one settled settlement adds to the derived collateral balance (spec 32c-b
  `BalanceContribution`, D-146 G-Q2): its amount signed by payer (+ counterparty,
  - bank, 32b sign), recorded in the same transaction that settles the settlement.

  Unique by settlement, so no transfer is counted twice by construction
  (NoTransferCountedTwice); never updated or deleted, so a settlement once settled
  stays visible (SettlementNeverReversed). The model's ghosts `countedTimes` and
  `everSettled` (`collateral_call.qnt`) project from these rows. The derived balance of
  a date is the agreement's opening balance plus the signed amounts settled on or
  before it. Base currency only (D-146 G-Q7).
  """
  use Ash.Resource,
    domain: Veridian.Collateral,
    data_layer: AshPostgres.DataLayer

  postgres do
    table "collateral_balance_contributions"
    repo Veridian.Repo

    references do
      reference :settlement, on_delete: :restrict
    end

    check_constraints do
      check_constraint :signed_amount, "signed_amount_has_at_most_4_decimals",
        check: "scale(signed_amount) <= 4",
        message: "an amount has at most 4 decimals (D-004), never rounded"
    end

    custom_indexes do
      # The derived balance of a date sums one agreement's contributions.
      index [:agreement_ref, :settled_on]
    end
  end

  attributes do
    uuid_primary_key :id, public?: true
    attribute :agreement_ref, :string, allow_nil?: false, public?: true
    attribute :settled_on, :date, allow_nil?: false, public?: true
    attribute :signed_amount, :decimal, allow_nil?: false, public?: true
    attribute :recorded_at, :utc_datetime_usec, allow_nil?: false, public?: true
  end

  relationships do
    belongs_to :settlement, Veridian.Collateral.CollateralSettlement,
      allow_nil?: false,
      public?: true
  end

  identities do
    identity :unique_settlement, [:settlement_id]
  end

  actions do
    defaults [:read, create: :*]
  end
end
