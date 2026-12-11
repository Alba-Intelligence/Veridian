defmodule Veridian.Worker.Group do
  @moduledoc """
  The dispatcher and the worker processes it drives, as one supervision unit
  (D-094, open question b).

  The children, in start order, under a `:rest_for_one` supervisor:

    1. `Veridian.Dispatcher`, which holds the workers' state;
    2. the worker registry;
    3. the worker `DynamicSupervisor`, which runs the `Veridian.Worker.Port`s.

  When the Dispatcher dies, the children after it are stopped first, so every
  Port (and so every OS worker process) is gone before the new Dispatcher starts
  and recovers from the calculation store. The other children are not restarted by a worker
  crash; a worker is a temporary child of the DynamicSupervisor.

  Options:

    * `:dispatcher`: the keyword options of `Veridian.Dispatcher.start_link/1`
      (required). Give it a `:name` so the Ports can reach it after a restart.
    * `:registry`: the registry name (default `Veridian.Worker.Registry`).
    * `:supervisor`: the DynamicSupervisor name (default
      `Veridian.Worker.Supervisor`).

  Not started by `Veridian.Application` yet.
  """
  use Supervisor

  alias Veridian.Dispatcher

  @doc "Starts the group. See the moduledoc for the options."
  def start_link(opts) do
    Supervisor.start_link(__MODULE__, opts)
  end

  @impl true
  def init(opts) do
    {dispatcher, opts} = Keyword.pop!(opts, :dispatcher)
    registry = Keyword.get(opts, :registry, Veridian.Worker.Registry)
    supervisor = Keyword.get(opts, :supervisor, Veridian.Worker.Supervisor)

    children = [
      {Dispatcher, dispatcher},
      {Registry, keys: :unique, name: registry},
      {DynamicSupervisor, strategy: :one_for_one, name: supervisor}
    ]

    Supervisor.init(children, strategy: :rest_for_one)
  end
end
