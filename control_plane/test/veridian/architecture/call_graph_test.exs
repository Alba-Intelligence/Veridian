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
  defp classify({f, _a} = key) do
    case Map.fetch(@dummies, key) do
      :error ->
        :unknown

      {:ok, args} ->
        Code.ensure_loaded!(@dispatcher)

        try do
          case apply(@dispatcher, f, [:no_such_dispatcher_server | args]) do
            :ok -> :cast
            _other -> :unknown
          end
        catch
          :exit, _reason -> :call
        end
    end
  end

  # Violations of the worker-link rule: Dispatcher functions `module` imports
  # that are not casts.
  def violations(module) do
    for {f, a} <- imports(module, @dispatcher),
        classify({f, a}) != :cast,
        do: {module, f, a, classify({f, a})}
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
          to != @dispatcher or classify({f, a}) == :call,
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
            do: {m, f, a, classify({f, a})}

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
  end
end
