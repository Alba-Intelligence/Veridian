defmodule Veridian.ObanMigrationTest do
  # The migration that creates Oban's tables: they exist after the normal migrate,
  # and rolling the migration back and forth drops and recreates them. Sync and
  # run alone, so no other test sees the tables missing.
  use ExUnit.Case, async: false
  @moduletag :db

  @version 20_261_210_120_000
  # Relative to this file (test/veridian), not to the working directory: mix test
  # runs in control_plane/, the migration is in control_plane/priv.
  @path Path.expand("../../priv/repo/migrations/20261210120000_add_oban.exs", __DIR__)

  setup_all do
    Code.require_file(@path)
    :ok
  end

  test "the Oban tables exist after the migrations ran" do
    assert oban_table?()
  end

  test "rolling the migration back drops the tables, and forward again restores them" do
    module = Veridian.Repo.Migrations.AddOban

    try do
      # Both directions must actually run (:already_down/:already_up would fail here).
      assert :ok = Ecto.Migrator.down(Veridian.Repo, @version, module, log: false)
      refute oban_table?()

      assert :ok = Ecto.Migrator.up(Veridian.Repo, @version, module, log: false)
      assert oban_table?()
    after
      # Puts the tables back if an assertion failed midway (a no-op on success).
      Ecto.Migrator.up(Veridian.Repo, @version, module, log: false)
    end
  end

  defp oban_table? do
    %{rows: [[exists?]]} =
      Ecto.Adapters.SQL.query!(
        Veridian.Repo,
        "SELECT to_regclass('public.oban_jobs') IS NOT NULL",
        []
      )

    exists?
  end
end
