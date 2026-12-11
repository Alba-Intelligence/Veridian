defmodule Veridian.Repo.Migrations.RenameNodeColumnsToCalcNode do
  @moduledoc """
  Renames the calculation-node columns, constraint and indexes to calc_node
  (D-123, stage R2: "node" becomes "calculation node"). The columns, the check
  constraint and the indexes are renamed together, so the database matches the
  renamed Ash resources and their snapshots.

  Earlier migrations are not edited: they keep the old names.
  """

  use Ecto.Migration

  def up do
    execute "ALTER TABLE calc_steps RENAME COLUMN node_digest TO calc_node_digest"
    execute "ALTER TABLE calc_steps RENAME COLUMN node_scheme TO calc_node_scheme"
    execute "ALTER TABLE calc_attempts RENAME COLUMN node_digest TO calc_node_digest"

    execute "ALTER TABLE calc_steps RENAME CONSTRAINT node_is_whole TO calc_node_is_whole"

    execute "ALTER INDEX calc_steps_node_digest_index RENAME TO calc_steps_calc_node_digest_index"

    execute "ALTER INDEX calc_attempts_one_running_per_node_index RENAME TO calc_attempts_one_running_per_calc_node_index"
  end

  def down do
    execute "ALTER INDEX calc_attempts_one_running_per_calc_node_index RENAME TO calc_attempts_one_running_per_node_index"

    execute "ALTER INDEX calc_steps_calc_node_digest_index RENAME TO calc_steps_node_digest_index"

    execute "ALTER TABLE calc_steps RENAME CONSTRAINT calc_node_is_whole TO node_is_whole"

    execute "ALTER TABLE calc_attempts RENAME COLUMN calc_node_digest TO node_digest"
    execute "ALTER TABLE calc_steps RENAME COLUMN calc_node_scheme TO node_scheme"
    execute "ALTER TABLE calc_steps RENAME COLUMN calc_node_digest TO node_digest"
  end
end
