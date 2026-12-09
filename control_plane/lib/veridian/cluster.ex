defmodule Veridian.Cluster do
  @moduledoc """
  Node discovery for compute hosts, by libcluster (increment 6, WP4, D-107).

  A host connects out to the control plane and to no other node. The topology has
  one member, the control plane node, reached with `Cluster.Strategy.Epmd`. The
  control plane runs no topology: it accepts the connections.

  Hosts never connect to each other because they run with the kernel parameter
  `connect_all` set to false (`-kernel connect_all false` in the host's VM
  arguments). With the default true, the global name service meshes every node it
  knows, so two hosts would connect as soon as both reached the control plane.
  That parameter is read when the kernel starts, so it cannot be set from here.
  `prevent_overlapping_partitions` is left at its OTP default: this code does not
  use `global`.

  Settings, read from `:veridian, :cluster` (absent on the control plane):

    * `:control_plane` (required): the control plane's node name.
    * `:timeout` (default 5000 ms): how often a host that is not connected to the
      control plane dials it again. The strategy only redials when idle for this
      long, so a lost connection is retried within this time.
  """

  @default_timeout_ms 5_000

  @doc """
  The child specs to start in a host's application: the libcluster supervisor when
  `:veridian, :cluster` is set, none otherwise.
  """
  @spec children() :: [{Cluster.Supervisor, list()}]
  def children do
    case Application.get_env(:veridian, :cluster) do
      nil -> []
      opts -> [{Cluster.Supervisor, [topologies(opts), [name: Veridian.ClusterSupervisor]]}]
    end
  end

  @doc "The libcluster topologies for `opts`: one topology, the control plane only."
  @spec topologies(keyword()) :: keyword()
  def topologies(opts) do
    [
      control_plane: [
        strategy: Cluster.Strategy.Epmd,
        config: [
          hosts: [Keyword.fetch!(opts, :control_plane)],
          timeout: Keyword.get(opts, :timeout, @default_timeout_ms)
        ]
      ]
    ]
  end
end
