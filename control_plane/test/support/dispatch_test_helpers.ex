defmodule Veridian.DispatchTest.Helpers do
  @moduledoc """
  Helpers shared by the dispatch tests: a started dispatch with tickets enqueued,
  and the set-up of a timed-out worker. Test-only.
  """

  alias Veridian.Dispatch

  def started(opts \\ []) do
    {:ok, d} = Dispatch.worker_started(Dispatch.new(opts), "w1", :b1)
    {:ok, d} = Dispatch.worker_ready(d, "w1")
    d
  end

  def add_worker!(d, w) do
    {:ok, d} = Dispatch.worker_started(d, w, :b1)
    {:ok, d} = Dispatch.worker_ready(d, w)
    d
  end

  def enqueue!(d, id, calc_node, priority \\ 0, purpose \\ :computation, payload \\ nil) do
    {:ok, d} = Dispatch.enqueue(d, id, calc_node, purpose, priority, payload)
    d
  end

  # Worker w1 holds tickets 1, 2, 3 (one priority, so seq order). Ticket 1 is
  # started, ticket 2 is reported, ticket 3 is assigned.
  def timed_out_setup do
    d = started(bundle_size: 3) |> enqueue!(1, 1) |> enqueue!(2, 2) |> enqueue!(3, 3)
    {:ok, d, [1, 2, 3]} = Dispatch.take_bundle(d, "w1")
    {:ok, d} = Dispatch.report_started(d, "w1", 1)
    {:ok, d} = Dispatch.report_success(d, "w1", 2, "r2", "h2")
    d
  end
end
