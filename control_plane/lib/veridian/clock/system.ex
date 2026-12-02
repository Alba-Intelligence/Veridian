defmodule Veridian.Clock.System do
  @moduledoc "The clock of the running node: monotonic milliseconds, UTC, and real timers."
  @behaviour Veridian.Clock

  # Inside this module `System` is this module; the Elixir one is written out.

  @impl true
  def now_ms(_handle), do: Elixir.System.monotonic_time(:millisecond)

  @impl true
  def utc_now(_handle), do: DateTime.utc_now()

  @impl true
  def send_after(_handle, pid, msg, ms), do: Process.send_after(pid, msg, ms)

  @impl true
  def cancel(_handle, ref) do
    Process.cancel_timer(ref)
    :ok
  end
end
