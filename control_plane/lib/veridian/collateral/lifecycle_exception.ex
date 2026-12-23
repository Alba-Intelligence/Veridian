defmodule Veridian.Collateral.LifecycleException do
  @moduledoc """
  A recorded event that no rule can apply (spec 32c `LifecycleException`): never
  dropped. It names its event (the Allium event name), its reference, its kind and a
  reason (ExceptionsNamed). The event's payload is on its receipt
  (`event_receipt_id`, D-146 G-Q1): for an unmatched confirmation raised at the end of
  the valuation day, that is the receipt of the confirmation that was parked.

  `agreement_ref` is copied from the event's agreement; nil only when the event's
  references resolve to no agreement. Append-only: no update action, never deleted.
  """
  use Ash.Resource,
    domain: Veridian.Collateral,
    data_layer: AshPostgres.DataLayer

  postgres do
    table "collateral_lifecycle_exceptions"
    repo Veridian.Repo

    references do
      reference :event_receipt, on_delete: :restrict
    end

    check_constraints do
      check_constraint :kind, "kind_known",
        check:
          "kind IN ('duplicate_open_collateral_call', 'event_not_applicable', 'conflicting_settlement_event', 'amount_above_agreed', 'unmatched_event')",
        message: "unknown lifecycle exception kind"

      check_constraint :reason, "exception_named",
        check: "event <> '' AND reference <> '' AND reason <> ''",
        message: "a lifecycle exception names its event, reference and reason"
    end

    custom_indexes do
      index [:agreement_ref, :kind]
      index [:event_receipt_id]
    end
  end

  attributes do
    uuid_primary_key :id, public?: true
    attribute :agreement_ref, :string, public?: true
    attribute :event, :string, allow_nil?: false, public?: true
    attribute :reference, :string, allow_nil?: false, public?: true

    attribute :kind, :atom,
      constraints: [
        one_of: [
          :duplicate_open_collateral_call,
          :event_not_applicable,
          :conflicting_settlement_event,
          :amount_above_agreed,
          :unmatched_event
        ]
      ],
      allow_nil?: false,
      public?: true

    attribute :reason, :string, allow_nil?: false, public?: true
    attribute :recorded_at, :utc_datetime_usec, allow_nil?: false, public?: true
  end

  relationships do
    belongs_to :event_receipt, Veridian.Collateral.LifecycleEventReceipt,
      allow_nil?: false,
      public?: true
  end

  actions do
    defaults [:read, create: :*]
  end
end
