defmodule Veridian.Reconciliation.ReconciliationBreak do
  @moduledoc """
  A difference found by a reconciliation (spec 16 `ReconciliationBreak`), the subset
  the collateral balance break needs (D-146 G-Q3). A collateral balance break is a
  break of kind value_mismatch whose reconciliation and scope are one agreement and
  valuation date (D-144 G-2), opened while the reported and derived balances differ
  and cleared when they agree (spec 32c-b OpenBalanceBreak, ClearBalanceBreak).

  Not yet here: the `Reconciliation` entity (`reconciliation_ref` names it), the owner
  as a user (`owner_ref` is a string reference until identities exist, spec 04),
  `explained_by`, and escalation: `escalate_at` stays nil (no business calendar yet)
  and `escalated` false. An open break of one reconciliation, scope and kind is never
  duplicated (partial unique index); a cleared one is kept. Never deleted.
  """
  use Ash.Resource,
    domain: Veridian.Reconciliation,
    data_layer: AshPostgres.DataLayer

  postgres do
    table "reconciliation_breaks"
    repo Veridian.Repo

    check_constraints do
      check_constraint :kind, "kind_known",
        check:
          "kind IN ('missing_in_veridian', 'missing_in_source', 'value_mismatch', 'unresolved_reference', 'intragroup_unmatched')",
        message: "unknown reconciliation break kind"

      check_constraint :break_state, "break_state_known",
        check: "break_state IN ('unexplained', 'explained', 'cleared')",
        message: "unknown reconciliation break state"

      check_constraint :cleared_at, "cleared_iff_cleared",
        check: "(cleared_at IS NOT NULL) = (break_state = 'cleared')",
        message: "a break has a clearing time exactly when it is cleared"
    end

    custom_indexes do
      index [:reconciliation_ref, :scope_ref, :kind],
        unique: true,
        where: "break_state <> 'cleared'",
        name: "reconciliation_breaks_one_open_index"

      index [:scope_ref]
    end
  end

  attributes do
    uuid_primary_key :id, public?: true
    attribute :reconciliation_ref, :string, allow_nil?: false, public?: true
    attribute :scope_ref, :string, allow_nil?: false, public?: true

    attribute :kind, :atom,
      constraints: [
        one_of: [
          :missing_in_veridian,
          :missing_in_source,
          :value_mismatch,
          :unresolved_reference,
          :intragroup_unmatched
        ]
      ],
      allow_nil?: false,
      public?: true

    attribute :detail, :string, allow_nil?: false, public?: true
    attribute :material, :boolean, allow_nil?: false, public?: true
    attribute :owner_ref, :string, allow_nil?: false, public?: true
    attribute :opened_at, :utc_datetime_usec, allow_nil?: false, public?: true
    attribute :escalate_at, :utc_datetime_usec, public?: true
    attribute :escalated, :boolean, allow_nil?: false, default: false, public?: true
    attribute :explanation, :string, public?: true
    attribute :cleared_at, :utc_datetime_usec, public?: true

    attribute :break_state, :atom,
      constraints: [one_of: [:unexplained, :explained, :cleared]],
      allow_nil?: false,
      public?: true
  end

  actions do
    defaults [:read, create: :*, update: :*]
  end
end
