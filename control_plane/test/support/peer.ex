defmodule Veridian.Test.Peer do
  @moduledoc """
  Loopback BEAM nodes for the `:distributed` tests (test support only, never called
  by the application).

  The test node and its peers run with long names on 127.0.0.1. Distribution
  listens on 127.0.0.1 only (`inet_dist_use_interface`), epmd is started with
  `ERL_EPMD_ADDRESS=127.0.0.1`, and the cookie is random per run. A peer runs the
  `:veridian` application (the worker registry and supervisor) and can hold a
  `Veridian.Host.Agent`.
  """

  @loopback {127, 0, 0, 1}
  @loopback_text "{127,0,0,1}"
  @epmd_env [{"ERL_EPMD_ADDRESS", "127.0.0.1"}]
  # Every remote call is bounded: a hung peer fails the test instead of hanging it.
  @call_timeout 60_000

  @doc """
  Makes the test node alive on loopback, with a random cookie. Returns the run's
  info, for `stop_distribution/1`: the cookie and whether this run started epmd.
  """
  def start_distribution! do
    if Node.alive?() do
      %{cookie: Atom.to_string(:erlang.get_cookie()), epmd_started: false}
    else
      epmd_started = ensure_epmd!()
      Application.put_env(:kernel, :inet_dist_use_interface, @loopback)

      {:ok, _} =
        Node.start(:"veridian_test_#{System.unique_integer([:positive])}@127.0.0.1", :longnames)

      cookie = Base.encode16(:crypto.strong_rand_bytes(16), case: :lower)
      true = Node.set_cookie(String.to_atom(cookie))
      %{cookie: cookie, epmd_started: epmd_started}
    end
  end

  @doc "Stops distribution on the test node and kills an epmd this run started."
  def stop_distribution(%{epmd_started: epmd_started}) do
    if Node.alive?(), do: :net_kernel.stop()
    if epmd_started, do: System.cmd("epmd", ["-kill"], env: @epmd_env)
    :ok
  end

  @doc """
  Starts a peer node `name@127.0.0.1` with this run's cookie and code path, and
  starts its `:veridian` application. Returns `{peer, node}`.

  The peer runs with `connect_all` false, so it never connects to another peer on
  its own (WP4): a host reaches the control plane, and only that.

  Option `:cluster` (keyword: `:control_plane`, `:timeout`) is the peer's
  `:veridian, :cluster` setting: the peer joins the control plane by libcluster.
  """
  def start_peer!(info, name, opts \\ [])

  def start_peer!(%{cookie: cookie}, name, opts) do
    args = [
      ~c"-kernel",
      ~c"inet_dist_use_interface",
      String.to_charlist(@loopback_text),
      ~c"-kernel",
      ~c"connect_all",
      ~c"false",
      ~c"-setcookie",
      String.to_charlist(cookie)
    ]

    # Setup goes over the standard_io channel (:peer.call), not over distribution:
    # the test node must not connect to the peer before the peer's own libcluster
    # does (the join test depends on it).
    {:ok, peer, node} =
      :peer.start_link(%{
        name: name,
        host: ~c"127.0.0.1",
        longnames: true,
        args: args,
        connection: :standard_io
      })

    :ok = call(peer, :code, :add_pathsa, [:code.get_path()])
    {:ok, _} = call(peer, :application, :ensure_all_started, [:elixir])

    # A host reads the worker settings (Veridian.Worker.Config) from its own
    # application env, which a bare peer does not have: copy the test node's.
    for {key, value} <- [
          env: Application.get_env(:veridian, :env),
          worker: Application.get_env(:veridian, :worker, []),
          cluster: Keyword.get(opts, :cluster)
        ],
        value != nil do
      :ok = call(peer, Application, :put_env, [:veridian, key, value])
    end

    {:ok, _} = call(peer, :application, :ensure_all_started, [:veridian])
    {peer, node}
  end

  defp call(peer, m, f, a), do: :peer.call(peer, m, f, a, @call_timeout)

  @doc "Stops a peer started by `start_peer!/2`. A peer already gone is not an error."
  def stop_peer(peer) do
    :peer.stop(peer)
    :ok
  catch
    :exit, _reason -> :ok
  end

  @doc """
  Starts a `Veridian.Host.Agent` with `opts` on `node`, held by a process on that
  node, so it outlives the call. Returns `{:ok, agent_pid}`.
  """
  def start_agent!(node, opts),
    do: :erpc.call(node, __MODULE__, :hold_agent, [opts], @call_timeout)

  @doc false
  def hold_agent(opts) do
    caller = self()
    ref = make_ref()

    spawn(fn ->
      # Trapping exits: a failing agent init must come back as {:error, reason}, not
      # kill this holder before it reports.
      Process.flag(:trap_exit, true)

      result =
        try do
          Veridian.Host.Agent.start_link(opts)
        catch
          kind, reason -> {:holder_crashed, kind, reason, __STACKTRACE__}
        end

      send(caller, {ref, result})

      receive do
        :never -> :ok
      end
    end)

    receive do
      {^ref, result} -> result
    end
  end

  # epmd listens on loopback only. Returns whether this call started it.
  defp ensure_epmd! do
    case System.cmd("epmd", ["-names"], env: @epmd_env, stderr_to_stdout: true) do
      {_out, 0} ->
        false

      _ ->
        {_out, 0} = System.cmd("epmd", ["-daemon"], env: @epmd_env)
        true
    end
  end
end
