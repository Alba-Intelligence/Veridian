defmodule Veridian.Clock do
  @moduledoc """
  The time source the control plane reads and waits on, injected so that tests
  can move time by hand.

  A clock is `{module, handle}`: `module` implements this behaviour and `handle`
  is its state (a pid for the test clock, nil for the system clock). The public
  functions here take a clock and delegate to its module.
  """

  @type handle :: term()
  @type t :: {module(), handle()}

  @callback now_ms(handle()) :: integer()
  @callback utc_now(handle()) :: DateTime.t()
  @callback send_after(handle(), pid(), msg :: term(), ms :: non_neg_integer()) :: reference()
  @callback cancel(handle(), reference()) :: :ok

  @doc "The clock of the running node."
  @spec system() :: t()
  def system, do: {Veridian.Clock.System, nil}

  @doc "Monotonic milliseconds."
  @spec now_ms(t()) :: integer()
  def now_ms({mod, handle}), do: mod.now_ms(handle)

  @doc "The current UTC time."
  @spec utc_now(t()) :: DateTime.t()
  def utc_now({mod, handle}), do: mod.utc_now(handle)

  @doc "Sends `msg` to `pid` after `ms` milliseconds of this clock's time."
  @spec send_after(t(), pid(), term(), non_neg_integer()) :: reference()
  def send_after({mod, handle}, pid, msg, ms), do: mod.send_after(handle, pid, msg, ms)

  @doc "Cancels a timer armed by `send_after/4`."
  @spec cancel(t(), reference()) :: :ok
  def cancel({mod, handle}, ref), do: mod.cancel(handle, ref)
end
