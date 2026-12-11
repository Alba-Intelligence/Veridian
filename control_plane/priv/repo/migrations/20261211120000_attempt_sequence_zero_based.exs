defmodule Veridian.Repo.Migrations.AttemptSequenceZeroBased do
  @moduledoc """
  D-121: ordinals are 0-based. The attempt sequence of a node started at 1; it now
  starts at 0. Existing rows are shifted down by one (no index or constraint
  involves the sequence, so the shift is safe in one statement).
  """

  use Ecto.Migration

  def up do
    execute "UPDATE ledger_attempts SET sequence = sequence - 1"
  end

  def down do
    execute "UPDATE ledger_attempts SET sequence = sequence + 1"
  end
end
