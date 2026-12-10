defmodule Veridian.Supply.Noop do
  @moduledoc """
  A supply job that does nothing: the trivial Oban worker the tests use to check the
  queue setup (WP7). Real supply chores (host supply, run-level jobs) come later and
  are idempotent, so they need no lifeline. Calculation nodes are never Oban jobs
  (D-111).
  """
  use Oban.Worker, queue: :supply, max_attempts: 3

  @impl Oban.Worker
  def perform(_job), do: :ok
end
