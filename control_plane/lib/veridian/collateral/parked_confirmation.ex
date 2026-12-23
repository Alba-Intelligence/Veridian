defmodule Veridian.Collateral.ParkedConfirmation do
  @moduledoc """
  A settlement confirmation received before its instruction, held (spec 32c-b
  `ParkedConfirmation`, D-144 G-6). Only the first confirmation of a settlement is
  parked (R-7): while one waits (not applied, not unmatched) no second one is held,
  enforced by a partial unique index. The instruction applies it (`applied_at`); at
  the end of its valuation day without an instruction it becomes unmatched, with an
  unmatched_event lifecycle exception, and is never applied afterwards.

  Rows are never deleted. The confirmation carries its agreement (D-144 G-6), so the
  end-of-day rule is scoped by agreement.
  """
  use Ash.Resource,
    domain: Veridian.Collateral,
    data_layer: AshPostgres.DataLayer

  postgres do
    table "parked_confirmations"
    repo Veridian.Repo

    check_constraints do
      check_constraint :applied_at, "applied_or_unmatched_not_both",
        check: "applied_at IS NULL OR NOT unmatched",
        message: "an unmatched confirmation is never applied"
    end

    custom_indexes do
      index [:agreement_ref, :settlement_ref],
        unique: true,
        where: "applied_at IS NULL AND NOT unmatched",
        name: "parked_confirmations_one_waiting_index"
    end
  end

  attributes do
    uuid_primary_key :id, public?: true
    attribute :agreement_ref, :string, allow_nil?: false, public?: true
    attribute :settlement_ref, :string, allow_nil?: false, public?: true
    attribute :confirmation_ref, :string, allow_nil?: false, public?: true
    attribute :settled_on, :date, allow_nil?: false, public?: true
    attribute :received_at, :utc_datetime_usec, allow_nil?: false, public?: true
    attribute :applied_at, :utc_datetime_usec, public?: true
    attribute :unmatched, :boolean, allow_nil?: false, default: false, public?: true
  end

  actions do
    defaults [:read, create: :*, update: :*]
  end
end
