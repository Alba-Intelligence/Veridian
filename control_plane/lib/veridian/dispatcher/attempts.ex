defmodule Veridian.Dispatcher.Attempts do
  @moduledoc """
  Part of `Veridian.Dispatcher`: the ComputationAttempt log (D-104; specs 02b, 02c, 02d).

  The log is for inspection only. Opening the attempts of an assigned bundle and
  the details of a keyed write never change a dispatch decision: a failing calculation store
  call or log tail is alerted and nothing else.

    * `open_assigned/3` opens the keyed work items of a bundle the worker was sent, in
      one calculation store call.
    * `details/4` gives a keyed write its `details:` option, the reason and the log
      excerpt of each rejected or crashed calculation node. It is captured on the first attempt
      of the write; `keep/3` stores it when the write fails, so the retry sends the
      same details.
    * `environment/2` is the RunEnvironment of a worker: its handshake, its
      registration build and the configured release. A field nobody reported is
      `"unknown"`, and threads is 0. No value is invented.
  """

  alias Veridian.Clock
  alias Veridian.Dispatcher.{Failures, Transport}

  @unknown "unknown"

  @doc false
  # Opens the attempts of the keyed work items `ids` of `worker` (a bundle just sent).
  @spec open_assigned(map(), term(), [integer()]) :: map()
  def open_assigned(s, worker, ids) do
    assignments =
      ids
      |> Enum.map(&Map.fetch!(s.core.work_items, &1))
      |> Enum.filter(&(&1.key != nil))
      |> Enum.map(&assignment(s, worker, &1))

    if assignments == [] do
      s
    else
      case Failures.calc_store_call(s, :open_attempts, [assignments]) do
        {:ok, results} when is_list(results) and length(results) == length(assignments) ->
          s

        other ->
          Failures.alert_event(s, {:attempts_open_failed, worker, other})
      end
    end
  end

  defp assignment(s, worker, t) do
    %{
      calc_id: t.calc_node,
      purpose: t.purpose,
      key: t.key,
      worker: worker_text(worker),
      environment: environment(s, worker),
      started_at: Clock.utc_now(s.clock)
    }
  end

  # The worker ref as the calculation store keeps it: a string ("<host_id>/<n>").
  defp worker_text(worker) when is_binary(worker), do: worker
  defp worker_text(worker) when is_atom(worker), do: Atom.to_string(worker)
  defp worker_text(worker), do: inspect(worker)

  @doc false
  # The RunEnvironment of `worker`. The handshake is the `ready` frame's fields
  # (`julia`, `threads`, `reduction_order`); the build is the registration's, when
  # it is text; the release is the dispatcher's `:release` option.
  @spec environment(map(), term()) :: map()
  def environment(s, worker) do
    handshake = Map.get(s.environments, worker, %{})

    build =
      case Map.get(s.core.workers, worker) do
        %{build: build} when is_binary(build) -> build
        _ -> @unknown
      end

    %{
      release: s.release,
      build_hash: build,
      julia_version: Map.get(handshake, :julia) || @unknown,
      threads: Map.get(handshake, :threads) || 0,
      reduction_order: Map.get(handshake, :reduction_order) || @unknown
    }
  end

  @doc false
  # The `details:` of a keyed write of `worker`, with `entries_fun` giving
  # `[{calc_id, reason}]` for its keyed rejected or crashed calculation nodes. The first call
  # for `key` captures the log tail once; a retry gets what was kept for `key`.
  @spec details(map(), term(), term(), (-> [{term(), term()}])) :: {map(), map()}
  def details(s, key, worker, entries_fun) do
    case Map.fetch(s.attempt_details, key) do
      {:ok, details} -> {details, s}
      :error -> capture(s, worker, entries_fun.())
    end
  end

  @doc false
  # Stores the details of the write under `key`, after it failed, for its retry.
  def keep(s, key, details),
    do: %{s | attempt_details: Map.put(s.attempt_details, key, details)}

  defp capture(s, _worker, []), do: {%{}, s}

  # A calculation node's own excerpt comes first, then the tail sent before an exit, and only
  # then the transport, which is asked only if some calculation node still has no excerpt.
  defp capture(s, worker, entries) do
    keys = Enum.map(entries, fn {calc_id, _} -> {worker, calc_id} end)
    exit_tail = s.logs[{worker, :exit}]

    {tail, s} =
      if exit_tail || Enum.all?(keys, &s.logs[&1]),
        do: {exit_tail, s},
        else: log_tail(s, worker)

    details =
      Map.new(entries, fn {calc_id, reason} ->
        excerpt = s.logs[{worker, calc_id}] || tail
        {calc_id, %{reason: Failures.reason_text(reason), log_excerpt: excerpt}}
      end)

    {details, %{s | logs: Map.drop(s.logs, keys)}}
  end

  @doc false
  # Keeps log text the worker's Port sent: its tail before an exit (`:exit`), or a
  # job's own excerpt before the rejection of `work_item_id`, kept under its calculation node.
  def keep_log(s, worker, :exit, text), do: put_in(s.logs[{worker, :exit}], text)

  def keep_log(s, worker, work_item_id, text) do
    case s.core.work_items do
      %{^work_item_id => %{calc_node: calc_node}} -> put_in(s.logs[{worker, calc_node}], text)
      _ -> s
    end
  end

  @doc false
  # A rejected work item with no key is never captured by a write, so its kept log
  # text is freed when the rejection is adopted (D-104). A keyed one keeps it for
  # its commit's details.
  def rejected_unkeyed(s, worker, work_item_id, {:ok, _core}) do
    case s.core.work_items do
      %{^work_item_id => %{calc_node: calc_node, key: nil}} ->
        %{s | logs: Map.delete(s.logs, {worker, calc_node})}

      _ ->
        s
    end
  end

  def rejected_unkeyed(s, _worker, _work_item_id, _reply), do: s

  @doc false
  # Drops what is left of a gone worker's log text.
  def drop_logs(s, worker),
    do: %{s | logs: Map.reject(s.logs, fn {{w, _}, _} -> w == worker end)}

  # A failing log tail is alerted; the excerpt is then nil.
  defp log_tail(s, worker) do
    case Transport.log_tail(s.transport, worker) do
      {:ok, text} -> {text, s}
      other -> {nil, Failures.alert_event(s, {:log_tail_failed, worker, other})}
    end
  end
end
