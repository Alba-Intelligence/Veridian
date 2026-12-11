defmodule Veridian.Store.Step do
  @moduledoc """
  A planned step (spec 02 `PlannedStep`). `prerequisite_ids` are the steps it
  needs; `calc_node_digest` is the calculation node it is bound to once bound.
  """
  use Ash.Resource,
    domain: Veridian.Store,
    data_layer: AshPostgres.DataLayer

  postgres do
    table "calc_steps"
    repo Veridian.Repo

    references do
      reference :request, on_delete: :delete
    end

    check_constraints do
      check_constraint :status, "status_known",
        check: "status IN ('waiting', 'running', 'done', 'abandoned', 'cancelled')",
        message: "unknown step status"

      check_constraint :calc_node_digest, "calc_node_is_whole",
        check: "(calc_node_digest IS NULL) = (calc_node_scheme IS NULL)",
        message: "a calculation node reference needs both digest and scheme"
    end

    custom_indexes do
      index [:request_id]
      # Purge looks for steps running on a calculation node (D-063).
      index [:calc_node_digest], where: "calc_node_digest IS NOT NULL"
    end
  end

  attributes do
    # The planner chooses the id: dependent steps name their prerequisites by it.
    uuid_primary_key :id, writable?: true, public?: true

    attribute :prerequisite_ids, {:array, :uuid},
      allow_nil?: false,
      default: [],
      public?: true

    attribute :status, :atom,
      constraints: [one_of: [:waiting, :running, :done, :abandoned, :cancelled]],
      allow_nil?: false,
      default: :waiting,
      public?: true

    attribute :calc_node_digest, :binary, public?: true
    attribute :calc_node_scheme, :string, public?: true
  end

  relationships do
    belongs_to :request, Veridian.Store.Request, allow_nil?: false, public?: true
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]
  end
end
