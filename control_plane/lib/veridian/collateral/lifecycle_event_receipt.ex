defmodule Veridian.Collateral.LifecycleEventReceipt do
  @moduledoc """
  The record of one delivered lifecycle event, of any kind, with its payload as
  received and its outcome (spec 32c-b `LifecycleEventReceipt`, D-146 G-Q1): applied (a
  rule changed the state), parked (a confirmation waits for its instruction),
  duplicate (a repeat that changes nothing, R-6, R-7; the core's `:unchanged`),
  exception (a lifecycle exception was recorded). Written in the same transaction as
  the event's effects; append-only: no update action, never deleted. It is the audit
  trail of the intake, and where an exception's payload is kept.

  `payload` holds every field of the event (string keys; amounts as decimal strings,
  dates and times as ISO 8601, atoms as strings). `settlement_ref` is the settlement a
  settlement event names; `confirmation_ref` is set exactly for a confirmation, its
  idempotency key. `agreement_ref` is nil only for an event whose references resolve
  to no agreement (an exception). An event refused at intake (not permitted,
  malformed) gets no receipt.

  `computed_result_linked` is the receipt of `Intake.link_computed_result/5` (D-146
  G-Q4): the spec lists the kind, but no spec rule states the link yet (OPEN, design
  note G-Q4); its payload is the collateral call reference, the calc_id as text and the
  computed amount and payer (null for none).
  """
  use Ash.Resource,
    domain: Veridian.Collateral,
    data_layer: AshPostgres.DataLayer

  @event_kinds [
    :collateral_call_issued,
    :collateral_call_agreed,
    :collateral_call_disputed,
    :dispute_resolved,
    :collateral_call_cancelled,
    :settlement_instructed,
    :settlement_confirmed,
    :settlement_failed,
    :settlement_reinstructed,
    :collateral_balance_reported,
    :computed_result_linked
  ]

  postgres do
    table "collateral_lifecycle_event_receipts"
    repo Veridian.Repo

    check_constraints do
      check_constraint :event_kind, "event_kind_known",
        check:
          "event_kind IN ('collateral_call_issued', 'collateral_call_agreed', 'collateral_call_disputed', 'dispute_resolved', 'collateral_call_cancelled', 'settlement_instructed', 'settlement_confirmed', 'settlement_failed', 'settlement_reinstructed', 'collateral_balance_reported', 'computed_result_linked')",
        message: "unknown lifecycle event kind"

      check_constraint :outcome, "outcome_known",
        check: "outcome IN ('applied', 'parked', 'duplicate', 'exception')",
        message: "unknown lifecycle event outcome"

      check_constraint :confirmation_ref, "confirmation_ref_iff_confirmation",
        check: "(confirmation_ref IS NOT NULL) = (event_kind = 'settlement_confirmed')",
        message: "a receipt has a confirmation reference exactly when it is a confirmation"
    end

    custom_indexes do
      index [:agreement_ref, :received_at]
      # The end-of-day rule links an unmatched exception to its confirmation's receipt.
      index [:settlement_ref, :confirmation_ref]
    end
  end

  attributes do
    uuid_primary_key :id, public?: true
    attribute :agreement_ref, :string, public?: true

    attribute :event_kind, :atom,
      constraints: [one_of: @event_kinds],
      allow_nil?: false,
      public?: true

    attribute :settlement_ref, :string, public?: true
    attribute :confirmation_ref, :string, public?: true
    attribute :payload, :map, allow_nil?: false, public?: true

    attribute :outcome, :atom,
      constraints: [one_of: [:applied, :parked, :duplicate, :exception]],
      allow_nil?: false,
      public?: true

    attribute :source, :string, allow_nil?: false, public?: true
    attribute :received_at, :utc_datetime_usec, allow_nil?: false, public?: true
    attribute :recorded_at, :utc_datetime_usec, allow_nil?: false, public?: true
  end

  actions do
    defaults [:read, create: :*]
  end
end
