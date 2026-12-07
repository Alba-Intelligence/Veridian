defmodule Veridian.Test.FakeTransport do
  @moduledoc """
  A transport that records what it is asked to do. Its handle is the pid of an
  Agent holding the sent bundles, the stopped workers and a one-shot send failure.
  """
  @behaviour Veridian.Dispatcher.Transport

  @doc "Starts the recorder with nothing sent, nothing stopped, no failure armed."
  @spec start_link() :: Agent.on_start()
  def start_link,
    do:
      Agent.start_link(fn ->
        %{sent: [], stopped: [], fail: false, fail_stop: false, tails: %{}, fail_tail: false}
      end)

  @doc "The transport value to pass to the dispatcher."
  @spec transport(pid()) :: {module(), pid()}
  def transport(pid), do: {__MODULE__, pid}

  @doc "The bundles sent so far, as `{worker_ref, jobs}`, in send order."
  @spec sent(pid()) :: [{term(), [map()]}]
  def sent(pid), do: Agent.get(pid, &Enum.reverse(&1.sent))

  @doc "The workers stopped so far, as `{worker_ref, reason}`, in stop order."
  @spec stopped(pid()) :: [{term(), String.t()}]
  def stopped(pid), do: Agent.get(pid, &Enum.reverse(&1.stopped))

  @doc "The next `send_bundle/3` answers `{:error, :unreachable}`; only that one."
  @spec fail_next_send(pid()) :: :ok
  def fail_next_send(pid), do: Agent.update(pid, &%{&1 | fail: true})

  @impl true
  def send_bundle(pid, worker_ref, jobs) do
    Agent.get_and_update(pid, fn
      %{fail: true} = s ->
        {{:error, :unreachable}, %{s | fail: false}}

      s ->
        {:ok, %{s | sent: [{worker_ref, jobs} | s.sent]}}
    end)
  end

  @doc "The next `stop_worker/3` is recorded and answers `{:error, :unreachable}`; only that one."
  @spec fail_next_stop(pid()) :: :ok
  def fail_next_stop(pid), do: Agent.update(pid, &%{&1 | fail_stop: true})

  @impl true
  def stop_worker(pid, worker_ref, reason) do
    Agent.get_and_update(pid, fn s ->
      answer = if s.fail_stop, do: {:error, :unreachable}, else: :ok
      {answer, %{s | stopped: [{worker_ref, reason} | s.stopped], fail_stop: false}}
    end)
  end

  @doc "The log tail that `log_tail/2` answers for `worker_ref` (nil when none is set)."
  @spec set_log_tail(pid(), term(), String.t()) :: :ok
  def set_log_tail(pid, worker_ref, text),
    do: Agent.update(pid, &%{&1 | tails: Map.put(&1.tails, worker_ref, text)})

  @doc "The next `log_tail/2` answers `{:error, :unreachable}`; only that one."
  @spec fail_next_log_tail(pid()) :: :ok
  def fail_next_log_tail(pid), do: Agent.update(pid, &%{&1 | fail_tail: true})

  @impl true
  def log_tail(pid, worker_ref) do
    Agent.get_and_update(pid, fn s ->
      if s.fail_tail,
        do: {{:error, :unreachable}, %{s | fail_tail: false}},
        else: {{:ok, Map.get(s.tails, worker_ref)}, s}
    end)
  end
end
