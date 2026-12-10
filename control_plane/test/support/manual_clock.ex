defmodule Veridian.Test.ManualClock do
  @moduledoc """
  A clock that moves only when a test says so. It implements `Veridian.Clock`;
  its handle is the pid of an Agent holding the time and the pending timers.

  `advance/2` moves time and sends every pending timer whose deadline is due,
  ordered by deadline then by arming order. Only timers pending when `advance/2`
  is called are considered: a receiver that arms a new timer needs another
  `advance/2`. `fire/2` sends the first pending timer whose message matches,
  without moving time. A cancelled or sent timer is no longer pending.
  """
  @behaviour Veridian.Clock

  @default_start ~U[2026-01-01 00:00:00Z]

  @doc "Starts the clock. Option `:start` is the DateTime at elapsed time 0."
  @spec start_link(keyword()) :: Agent.on_start()
  def start_link(opts \\ []) do
    start = Keyword.get(opts, :start, @default_start)
    Agent.start_link(fn -> %{start: start, elapsed: 0, seq: 0, timers: []} end)
  end

  @doc "The clock value for this manual clock."
  @spec clock(pid()) :: {module(), pid()}
  def clock(pid), do: {__MODULE__, pid}

  @doc "Moves time forward by `ms` and sends the due pending timers."
  @spec advance(pid(), non_neg_integer()) :: :ok
  def advance(pid, ms) do
    Agent.get_and_update(pid, fn s ->
      now = s.elapsed + ms
      {due, rest} = Enum.split_with(s.timers, &(&1.deadline <= now))
      due |> Enum.sort_by(&order/1) |> Enum.each(&send(&1.pid, &1.msg))
      {:ok, %{s | elapsed: now, timers: rest}}
    end)
  end

  @doc "Sends the first pending timer whose message satisfies `pred`, without moving time."
  @spec fire(pid(), (term() -> boolean())) :: :ok | {:error, :no_timer}
  def fire(pid, pred) do
    Agent.get_and_update(pid, fn s ->
      case s.timers |> Enum.sort_by(&order/1) |> Enum.find(&pred.(&1.msg)) do
        nil ->
          {{:error, :no_timer}, s}

        t ->
          send(t.pid, t.msg)
          {:ok, %{s | timers: Enum.reject(s.timers, &(&1.ref == t.ref))}}
      end
    end)
  end

  @doc """
  Sends the first pending timer for `target` whose message satisfies `pred`,
  without moving time (a replay fires one process's timer at a time).
  """
  @spec fire_to(pid(), pid(), (term() -> boolean())) :: :ok | {:error, :no_timer}
  def fire_to(pid, target, pred) do
    Agent.get_and_update(pid, fn s ->
      case s.timers
           |> Enum.sort_by(&order/1)
           |> Enum.find(&(&1.pid == target and pred.(&1.msg))) do
        nil ->
          {{:error, :no_timer}, s}

        t ->
          send(t.pid, t.msg)
          {:ok, %{s | timers: Enum.reject(s.timers, &(&1.ref == t.ref))}}
      end
    end)
  end

  @doc "Moves time forward by `ms` without sending any timer (the pending ones stay pending)."
  @spec move(pid(), non_neg_integer()) :: :ok
  def move(pid, ms), do: Agent.update(pid, &%{&1 | elapsed: &1.elapsed + ms})

  @doc "The pending timers in order, as `{deadline_ms, target_pid, msg}`."
  @spec pending(pid()) :: [{integer(), pid(), term()}]
  def pending(pid) do
    Agent.get(pid, fn s ->
      s.timers
      |> Enum.sort_by(&order/1)
      |> Enum.map(&{&1.deadline, &1.pid, &1.msg})
    end)
  end

  @impl true
  def now_ms(pid), do: Agent.get(pid, & &1.elapsed)

  @impl true
  def utc_now(pid), do: Agent.get(pid, &DateTime.add(&1.start, &1.elapsed, :millisecond))

  @impl true
  def send_after(pid, target, msg, ms) do
    Agent.get_and_update(pid, fn s ->
      ref = make_ref()
      timer = %{ref: ref, deadline: s.elapsed + ms, seq: s.seq, pid: target, msg: msg}
      {ref, %{s | seq: s.seq + 1, timers: [timer | s.timers]}}
    end)
  end

  @impl true
  def cancel(pid, ref) do
    Agent.update(pid, fn s -> %{s | timers: Enum.reject(s.timers, &(&1.ref == ref))} end)
  end

  defp order(t), do: {t.deadline, t.seq}
end
