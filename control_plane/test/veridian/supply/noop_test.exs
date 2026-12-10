defmodule Veridian.Supply.NoopTest do
  # The trivial supply worker: its queue and attempts are explicit, and it runs under
  # Oban.Testing without a queue (testing: :manual in config/test.exs).
  use ExUnit.Case, async: false
  use Oban.Testing, repo: Veridian.Repo

  alias Veridian.Supply.Noop

  test "the job is on the supply queue with explicit max_attempts" do
    job = build_job(Noop, %{})

    assert job.queue == "supply"
    assert job.max_attempts == 3
  end

  test "performing the job succeeds" do
    assert :ok = perform_job(Noop, %{})
  end

  test "the supply queue runs one job at a time" do
    assert [supply: 1] == Application.get_env(:veridian, Oban)[:queues]
  end
end
