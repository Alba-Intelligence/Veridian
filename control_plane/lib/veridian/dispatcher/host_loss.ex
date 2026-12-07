defmodule Veridian.Dispatcher.HostLoss do
  @moduledoc """
  The dispatcher's memory of lost hosts (spec 07b HostLost; D-102). Pure: the
  dispatcher keeps one value of it and calls these functions.

    * `lost`: lost host id => the time it was declared lost. A worker that
      registers from a lost host is refused. A lost id is remembered for
      `:lost_host_retention_ms` (see `prune/3`): a Port of a fenced host registers
      within moments of its spawn, so that is long enough.
    * `workers`: the live worker refs registered from a host => that host. It is
      how a loss that names only the host finds the host's own workers. An entry
      leaves when its worker leaves the dispatcher (`untrack/2`) or its host is lost.
  """

  defstruct lost: %{}, workers: %{}

  @type t :: %__MODULE__{lost: %{term() => integer()}, workers: %{term() => term()}}

  @doc "No lost hosts, no tracked workers."
  @spec new() :: t()
  def new, do: %__MODULE__{}

  @doc "True when host `host` has been declared lost."
  @spec lost?(t(), term()) :: boolean()
  def lost?(%__MODULE__{lost: lost}, host), do: Map.has_key?(lost, host)

  @doc "Tracks worker `ref` as registered from `host` (nil: no host, nothing to track)."
  @spec track(t(), term(), term() | nil) :: t()
  def track(hl, _ref, nil), do: hl
  def track(hl, ref, host), do: %{hl | workers: Map.put(hl.workers, ref, host)}

  @doc "Stops tracking worker `ref`."
  @spec untrack(t(), term()) :: t()
  def untrack(hl, ref), do: %{hl | workers: Map.delete(hl.workers, ref)}

  @doc """
  Declares `host` lost at `now`. Returns the new value and the refs of the tracked
  workers of `host`, which are no longer tracked.
  """
  @spec declare_lost(t(), term(), integer()) :: {t(), [term()]}
  def declare_lost(hl, host, now) do
    refs = for {ref, ^host} <- hl.workers, do: ref

    {%{hl | lost: Map.put(hl.lost, host, now), workers: Map.drop(hl.workers, refs)}, refs}
  end

  @doc "Forgets lost hosts declared more than `retention_ms` before `now`."
  @spec prune(t(), integer(), non_neg_integer()) :: t()
  def prune(hl, now, retention_ms) do
    lost = for {host, at} <- hl.lost, now - at < retention_ms, into: %{}, do: {host, at}
    %{hl | lost: lost}
  end
end
