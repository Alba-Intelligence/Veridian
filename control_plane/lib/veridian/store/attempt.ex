defmodule Veridian.Store.Attempt do
  @moduledoc """
  One dispatch of a computation or a recomputation (spec 02d `ComputationAttempt`,
  D-064, D-104). Opened when the work item is assigned to a worker
  (`Veridian.CalcStore.Attempts.open/1`) and closed by the keyed commit and crash
  writes. Identified by calculation node, key and worker: writing the same attempt
  twice inserts it once. At most one attempt per calculation node is running.

  The run environment (02d `RunEnvironment`) is stored flat on the attempt, not in
  a table of its own: each attempt carries its five fields, so a rerun can compare
  them without a join. Attempts are written with `Ecto` `insert_all` by
  `Veridian.CalcStore.Attempts`, which sets `on_conflict: :nothing` on the identity.
  """
  use Ash.Resource,
    domain: Veridian.Store,
    data_layer: AshPostgres.DataLayer

  postgres do
    table "calc_attempts"
    repo Veridian.Repo

    migration_types key: :bigint

    # The partial unique index of the running attempt of a calculation node (02d OneOpenAttemptPerCalculationCalcNode).
    identity_wheres_to_sql one_running_per_calc_node: "outcome = 'running'"

    check_constraints do
      check_constraint :outcome, "outcome_known",
        check: "outcome IN ('running', 'succeeded', 'mismatched', 'rejected', 'crashed')",
        message: "unknown attempt outcome"

      # An attempt has an end exactly when it is no longer running.
      check_constraint :ended_at, "ended_iff_finished",
        check: "(outcome = 'running') = (ended_at IS NULL)",
        message: "an attempt ends exactly when it is not running"
    end
  end

  attributes do
    uuid_primary_key :id, public?: true

    attribute :calc_node_digest, :binary, allow_nil?: false, public?: true
    attribute :sequence, :integer, allow_nil?: false, public?: true

    attribute :purpose, :atom,
      constraints: [one_of: [:computation, :recomputation]],
      allow_nil?: false,
      public?: true

    attribute :key, :integer, allow_nil?: false, public?: true
    attribute :worker, :string, allow_nil?: false, public?: true

    # RunEnvironment (02d), flat.
    attribute :release, :string, allow_nil?: false, public?: true
    attribute :build_hash, :string, allow_nil?: false, public?: true
    attribute :julia_version, :string, allow_nil?: false, public?: true
    attribute :threads, :integer, allow_nil?: false, public?: true
    attribute :reduction_order, :string, allow_nil?: false, public?: true

    attribute :started_at, :utc_datetime_usec, allow_nil?: false, public?: true
    attribute :ended_at, :utc_datetime_usec, public?: true

    attribute :outcome, :atom,
      constraints: [one_of: [:running, :succeeded, :mismatched, :rejected, :crashed]],
      allow_nil?: false,
      default: :running,
      public?: true

    # The text form of the result id (succeeded, mismatched) or nil.
    attribute :result_hash, :string, public?: true
    attribute :reason, :string, public?: true
    attribute :log_excerpt, :string, public?: true
  end

  identities do
    # Writing the same attempt twice inserts once (spec 02d: id is key and worker).
    identity :attempt_identity, [:calc_node_digest, :key, :worker]

    # At most one running attempt per calculation node (spec 02d OneOpenAttemptPerCalculationCalcNode).
    identity :one_running_per_calc_node, [:calc_node_digest], where: expr(outcome == :running)
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]
  end
end
