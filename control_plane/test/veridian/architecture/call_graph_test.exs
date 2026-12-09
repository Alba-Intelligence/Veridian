defmodule Veridian.Architecture.CallGraphTest do
  @moduledoc """
  Checks the compiled code (BEAM imports), not declarations, that the worker
  link never makes a synchronous call into the Dispatcher.

  Worker.Port reaches the Dispatcher only by casts. Each Dispatcher function is
  classified at run time: a cast returns :ok against a server name that does
  not exist, a call exits (:noproc). No real server is ever contacted.
  """
  use ExUnit.Case, async: false

  @dispatcher Veridian.Dispatcher
  @port Veridian.Worker.Port
  @transport Veridian.Worker.PortTransport

  @monitor Veridian.Host.Monitor

  @process_modules [@dispatcher, @port, @monitor]
  # The modules that run inside the Dispatcher process: their calls are its calls.
  @dispatcher_parts [@dispatcher] ++
                      for(
                        part <- [Enqueue, Work, Failures, HostLoss],
                        do: Module.concat(@dispatcher, part)
                      )
  # Dispatcher -> Worker.Port goes through the Transport behaviour (a dynamic
  # call, not in the BEAM imports), so it is declared here.
  @declared_edges [{@dispatcher, @port}]

  # Host modules run on a host node, possibly a peer (WP1): their calls into the
  # control plane (the Dispatcher and the monitor) are casts only.
  @host_modules [
    Veridian.Host.Agent,
    Veridian.Host.Heartbeat,
    Veridian.Host.Pool,
    Veridian.Host.Supervisor,
    Veridian.Host.MemoryWatch,
    @port
  ]
  @control_plane_targets [@dispatcher, @monitor]

  # Dummy arguments after the server, keyed by {function, total arity}.
  @dummies %{
    {:register_worker, 4} => [:w, :build, "h"],
    {:worker_ready, 2} => [:w],
    {:worker_ready, 3} => [:w, nil],
    {:worker_log, 4} => [:w, :exit, "log"],
    {:enqueue, 2} => [[]],
    {:assign, 2} => [:w],
    {:report_started, 3} => [:w, 1],
    {:report_success, 5} => [:w, 1, "ref", "hash"],
    {:report_rejection, 4} => [:w, 1, "reason"],
    {:worker_exited, 3} => [:w, "exit 1"],
    {:worker_lost, 2} => [:w],
    {:workers_lost, 4} => ["h", [:w], "reason"],
    {:snapshot, 1} => [],
    {:note_worker_pid, 3} => [:w, nil]
  }

  # The monitor's functions a host calls (dummies after the server).
  @monitor_dummies %{
    {:heartbeat, 2} => [:h],
    {:heartbeat, 4} => [:h, 0, nil],
    {:host_joined, 2} => [:h],
    {:host_ready, 2} => [:h],
    {:snapshot, 1} => []
  }

  # Remote calls of `module` into `target`, read from its compiled BEAM imports.
  defp imports(module, target) do
    path = :code.which(module)
    assert is_list(path), "no compiled code for #{inspect(module)}"
    {:ok, {^module, [imports: imports]}} = :beam_lib.chunks(path, [:imports])
    for {^target, f, a} <- imports, do: {f, a}
  end

  # :cast when the call returns :ok against a missing server, :call when it
  # exits (noproc), :unknown otherwise.
  defp classify(target, {f, _a} = key) do
    dummies = if target == @monitor, do: @monitor_dummies, else: @dummies

    case Map.fetch(dummies, key) do
      :error ->
        :unknown

      {:ok, args} ->
        Code.ensure_loaded!(target)

        try do
          case apply(target, f, [:no_such_server | args]) do
            :ok -> :cast
            _other -> :unknown
          end
        catch
          :exit, _reason -> :call
        end
    end
  end

  # Violations of the rule: functions of `target` that `module` imports and that
  # are not casts. The default target is the Dispatcher (the worker link).
  def violations(module, target \\ @dispatcher) do
    for {f, a} <- imports(module, target),
        classify(target, {f, a}) != :cast,
        do: {module, f, a, classify(target, {f, a})}
  end

  # Synchronous edges between the process modules: static calls that are not
  # casts into the Dispatcher, plus the declared edges.
  defp sync_edges do
    static =
      for from <- @process_modules,
          to <- @process_modules,
          from != to,
          module <- parts(from),
          {f, a} <- imports(module, to),
          to != @dispatcher or classify(@dispatcher, {f, a}) == :call,
          do: {from, to}

    Enum.uniq(static ++ @declared_edges)
  end

  defp parts(@dispatcher), do: @dispatcher_parts
  defp parts(module), do: [module]

  # Paths that close back on themselves, as [start, ..., node, next].
  defp cycles(edges) do
    graph = Enum.group_by(edges, &elem(&1, 0), &elem(&1, 1))

    @process_modules
    |> Enum.flat_map(&find_cycles(&1, graph, [&1]))
    |> Enum.uniq()
  end

  defp find_cycles(node, graph, path) do
    graph
    |> Map.get(node, [])
    |> Enum.flat_map(fn next ->
      if next in path,
        do: [Enum.reverse([next | path])],
        else: find_cycles(next, graph, [next | path])
    end)
  end

  describe "worker link and the Dispatcher" do
    test "(a) every Dispatcher function Port and PortTransport call is a cast" do
      port_calls = imports(@port, @dispatcher)
      assert port_calls != []

      calls =
        for m <- [@port, @transport],
            {f, a} <- imports(m, @dispatcher),
            do: {m, f, a, classify(@dispatcher, {f, a})}

      assert [] == Enum.reject(calls, &match?({_, _, _, :cast}, &1))
    end

    test "(b) Worker.Port makes no call into the Dispatcher except casts" do
      assert [] == violations(@port)
    end

    test "(c) no synchronous cycle between the Dispatcher and Worker.Port" do
      assert [] == cycles(sync_edges())
    end

    test "(e) the host monitor makes no call into the Dispatcher except casts" do
      assert imports(@monitor, @dispatcher) != []
      assert [] == violations(@monitor)
    end

    test "(d) negative control: the bad link calling Dispatcher.enqueue/2 is flagged" do
      assert [_ | _] = violations(Veridian.Test.BadLink)
    end

    test "(f) host modules call the Dispatcher and the monitor only by cast (WorkerLinkNeverBlocks)" do
      for host <- @host_modules, target <- @control_plane_targets do
        assert [] == violations(host, target), "#{inspect(host)} -> #{inspect(target)}"
      end
    end

    test "(g) negative control: a host calling Monitor.snapshot/1 is flagged" do
      assert [_ | _] = violations(Veridian.Test.BadLink, @monitor)
    end
  end
end
