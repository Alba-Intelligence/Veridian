defmodule Veridian.Repo.Migrations.RenameLedgerTablesToCalc do
  @moduledoc """
  Renames the ledger tables to calc_* (D-123, stage R1: "ledger" becomes
  "calculation store"). Tables, primary keys, the foreign key, the named
  indexes and the dispatch-key sequence are renamed together, so the database
  matches the renamed Ash resources and their snapshots.

  Earlier migrations are not edited: they keep the old names.
  """

  use Ecto.Migration

  def up do
    rename table(:ledger_nodes), to: table(:calc_nodes)
    rename table(:ledger_requests), to: table(:calc_requests)
    rename table(:ledger_steps), to: table(:calc_steps)
    rename table(:ledger_attempts), to: table(:calc_attempts)

    execute "ALTER TABLE calc_nodes RENAME CONSTRAINT ledger_nodes_pkey TO calc_nodes_pkey"
    execute "ALTER TABLE calc_requests RENAME CONSTRAINT ledger_requests_pkey TO calc_requests_pkey"
    execute "ALTER TABLE calc_steps RENAME CONSTRAINT ledger_steps_pkey TO calc_steps_pkey"
    execute "ALTER TABLE calc_attempts RENAME CONSTRAINT ledger_attempts_pkey TO calc_attempts_pkey"

    execute "ALTER TABLE calc_steps RENAME CONSTRAINT ledger_steps_request_id_fkey TO calc_steps_request_id_fkey"

    execute "ALTER INDEX ledger_steps_request_id_index RENAME TO calc_steps_request_id_index"
    execute "ALTER INDEX ledger_steps_node_digest_index RENAME TO calc_steps_node_digest_index"
    execute "ALTER INDEX ledger_nodes_computing_index RENAME TO calc_nodes_computing_index"
    execute "ALTER INDEX ledger_nodes_remat_in_flight_index RENAME TO calc_nodes_remat_in_flight_index"

    execute "ALTER INDEX ledger_attempts_attempt_identity_index RENAME TO calc_attempts_attempt_identity_index"

    execute "ALTER INDEX ledger_attempts_one_running_per_node_index RENAME TO calc_attempts_one_running_per_node_index"

    execute "ALTER SEQUENCE ledger_dispatch_keys RENAME TO calc_dispatch_keys"
  end

  def down do
    execute "ALTER SEQUENCE calc_dispatch_keys RENAME TO ledger_dispatch_keys"

    execute "ALTER INDEX calc_attempts_one_running_per_node_index RENAME TO ledger_attempts_one_running_per_node_index"

    execute "ALTER INDEX calc_attempts_attempt_identity_index RENAME TO ledger_attempts_attempt_identity_index"

    execute "ALTER INDEX calc_nodes_remat_in_flight_index RENAME TO ledger_nodes_remat_in_flight_index"
    execute "ALTER INDEX calc_nodes_computing_index RENAME TO ledger_nodes_computing_index"
    execute "ALTER INDEX calc_steps_node_digest_index RENAME TO ledger_steps_node_digest_index"
    execute "ALTER INDEX calc_steps_request_id_index RENAME TO ledger_steps_request_id_index"

    execute "ALTER TABLE calc_steps RENAME CONSTRAINT calc_steps_request_id_fkey TO ledger_steps_request_id_fkey"

    execute "ALTER TABLE calc_attempts RENAME CONSTRAINT calc_attempts_pkey TO ledger_attempts_pkey"
    execute "ALTER TABLE calc_steps RENAME CONSTRAINT calc_steps_pkey TO ledger_steps_pkey"
    execute "ALTER TABLE calc_requests RENAME CONSTRAINT calc_requests_pkey TO ledger_requests_pkey"
    execute "ALTER TABLE calc_nodes RENAME CONSTRAINT calc_nodes_pkey TO ledger_nodes_pkey"

    rename table(:calc_attempts), to: table(:ledger_attempts)
    rename table(:calc_steps), to: table(:ledger_steps)
    rename table(:calc_requests), to: table(:ledger_requests)
    rename table(:calc_nodes), to: table(:ledger_nodes)
  end
end
