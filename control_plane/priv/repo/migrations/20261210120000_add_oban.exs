defmodule Veridian.Repo.Migrations.AddOban do
  @moduledoc """
  Oban's tables (oban_jobs, oban_peers and their indexes). Oban owns this schema, not an
  Ash resource, so Ash's snapshots do not know it and `mix ash.codegen --check` leaves it
  alone. Oban runs its own versioned migrations through `Oban.Migrations`.
  """

  use Ecto.Migration

  def up, do: Oban.Migrations.up()

  def down, do: Oban.Migrations.down()
end
