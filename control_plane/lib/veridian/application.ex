defmodule Veridian.Application do
  @moduledoc false
  use Application

  @impl true
  def start(_type, _args) do
    # Only the test environment has a database configured so far; starting the
    # Repo without one would crash `iex -S mix` in dev.
    # The worker processes (Veridian.Worker.Port) are registered in the Registry and
    # run under the DynamicSupervisor. The Dispatcher is not started here.
    worker_children = [
      {Registry, keys: :unique, name: Veridian.Worker.Registry},
      {DynamicSupervisor, strategy: :one_for_one, name: Veridian.Worker.Supervisor}
    ]

    repo = if Application.get_env(:veridian, Veridian.Repo), do: [Veridian.Repo], else: []
    children = repo ++ worker_children
    Supervisor.start_link(children, strategy: :one_for_one, name: Veridian.Supervisor)
  end
end
