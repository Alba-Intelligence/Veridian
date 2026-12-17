defmodule Veridian.Store.CalcNode do
  @moduledoc """
  A calculation node (spec 02 `CalculationCalcNode`), keyed by its calc_id.

  Identifiers are stored as the 32-byte digest plus the scheme name, not as the
  79-byte text form: the primary key index of 100 M calculation nodes was 5.6 GB at about
  190 bytes per calculation node (docs/design/local-measurements.md), and the text form would
  roughly double it. `Veridian.CalcStore` converts to and from `Veridian.Id`.

  `as_of` is on the row because the caller always knows it (it is part of the
  calc_id) and a partition rule may need it (open question, M1).
  """
  use Ash.Resource,
    domain: Veridian.Store,
    data_layer: AshPostgres.DataLayer

  postgres do
    table "calc_nodes"
    repo Veridian.Repo

    # Fencing keys (D-104) are bigints; the sequence feeds `Veridian.CalcStore.new_keys/1`.
    migration_types dispatch_key: :bigint, remat_key: :bigint

    custom_statements do
      statement :calc_dispatch_keys do
        up "CREATE SEQUENCE calc_dispatch_keys AS bigint"
        down "DROP SEQUENCE calc_dispatch_keys"
      end
    end

    check_constraints do
      check_constraint :calc_digest, "digest_is_32_bytes",
        check: "octet_length(calc_digest) = 32",
        message: "a calc_id digest is 32 bytes"

      check_constraint :status, "status_known",
        check: "status IN ('pending', 'computing', 'complete', 'failed')",
        message: "unknown calculation node status"

      check_constraint :tier, "tier_known",
        check: "tier IS NULL OR tier IN ('hot', 'cold', 'purged')",
        message: "unknown payload tier"

      # A calculation node has a result exactly when it is complete, and a complete
      # one has a complete result (digest and scheme) and a payload tier.
      check_constraint :result_digest, "result_iff_complete",
        check: "(status = 'complete') = (result_digest IS NOT NULL)",
        message: "a calculation node has a result exactly when it is complete"

      check_constraint :status, "complete_is_whole",
        check: "status <> 'complete' OR (result_scheme IS NOT NULL AND tier IS NOT NULL)",
        message: "a complete calculation node has a result scheme and a payload tier"

      check_constraint :attempts, "counters_not_negative",
        check: "attempts >= 0 AND remat_in_flight >= 0 AND remat_attempts >= 0",
        message: "counters are never negative"
    end

    custom_indexes do
      # Recovery after a restart reads the computing calculation nodes and those with a
      # recomputation in flight (`Veridian.CalcStore.recovery_set/0`).
      index [:calc_digest],
        where: "status = 'computing'",
        name: "calc_nodes_computing_index"

      index [:calc_digest],
        where: "remat_in_flight > 0",
        name: "calc_nodes_remat_in_flight_index"
    end
  end

  attributes do
    attribute :calc_digest, :binary, primary_key?: true, allow_nil?: false, public?: true
    attribute :calc_scheme, :string, allow_nil?: false, public?: true
    attribute :as_of, :utc_datetime_usec, allow_nil?: false, public?: true

    attribute :status, :atom,
      constraints: [one_of: [:pending, :computing, :complete, :failed]],
      allow_nil?: false,
      default: :pending,
      public?: true

    attribute :attempts, :integer, allow_nil?: false, default: 0, public?: true
    attribute :result_digest, :binary, public?: true
    attribute :result_scheme, :string, public?: true
    attribute :reproducible, :boolean, allow_nil?: false, default: true, public?: true

    attribute :tier, :atom,
      constraints: [one_of: [:hot, :cold, :purged]],
      public?: true

    attribute :remat_in_flight, :integer, allow_nil?: false, default: 0, public?: true
    attribute :remat_attempts, :integer, allow_nil?: false, default: 0, public?: true

    # Fencing keys (D-104): the key of the calculation node's current work item, and of the
    # payload's current recomputation work item. Nil until a work item is issued.
    attribute :dispatch_key, :integer, public?: true
    attribute :remat_key, :integer, public?: true

    # Per-calculation-node starts (D-104 item 4; 02b dispatched_at, 02c recompute_started_at):
    # when the current work item started computing. For inspection only; nil when
    # the work item is not started, reported, or the calculation node has left its state.
    attribute :dispatched_at, :utc_datetime_usec, public?: true
    attribute :recompute_started_at, :utc_datetime_usec, public?: true

    # Completion (02b ComputationSucceeds, ComputationRejects, ComputationCrashes). Set in the
    # bundle transaction that makes the calculation node complete or failed; nil otherwise.
    # `computed_by` is the key of the attempt that succeeded (its calc_attempts key);
    # `failure_reason` is the reason its failed attempt closed with.
    attribute :completed_at, :utc_datetime_usec, public?: true
    attribute :computed_by, :integer, public?: true
    attribute :failed_at, :utc_datetime_usec, public?: true
    attribute :failure_reason, :string, public?: true
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]
  end
end
