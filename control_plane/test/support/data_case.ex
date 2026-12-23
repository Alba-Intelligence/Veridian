defmodule Veridian.DataCase do
  @moduledoc """
  Tests that use the calculation store database. They run with real commits, not the SQL
  sandbox: the sandbox puts every process in one transaction, so lock and
  unique-key races (which the calculation store must survive) could not happen and such
  tests would pass falsely. Hence `async: false` and a truncate before each test.
  """
  use ExUnit.CaseTemplate

  using do
    quote do
      @moduletag :db
    end
  end

  setup do
    Ecto.Adapters.SQL.query!(
      Veridian.Repo,
      "TRUNCATE calc_steps, calc_requests, calc_nodes, calc_attempts, input_versions, input_series",
      []
    )

    # The collateral lifecycle tables (Veridian.Collateral, Veridian.Reconciliation).
    Ecto.Adapters.SQL.query!(
      Veridian.Repo,
      """
      TRUNCATE collateral_lifecycle_exceptions, collateral_lifecycle_event_receipts,
        collateral_balance_contributions, collateral_settlements, collateral_calls,
        parked_confirmations, collateral_balance_versions, reconciliation_breaks
      """,
      []
    )

    :ok
  end
end
