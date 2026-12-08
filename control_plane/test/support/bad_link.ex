defmodule Veridian.Test.BadLink do
  @moduledoc """
  Negative control for `Veridian.Architecture.CallGraphTest`. It makes a
  synchronous call into the Dispatcher, which the architecture test must flag.
  Test support only (compiled in :test), never called by the application.
  """

  @doc "Synchronous call into the Dispatcher: a forbidden edge for a worker link."
  def bad_link(dispatcher), do: Veridian.Dispatcher.enqueue(dispatcher, [])

  @doc "Synchronous call into the monitor from a host: a forbidden edge for a host."
  def bad_host_call(monitor), do: Veridian.Host.Monitor.snapshot(monitor)
end
