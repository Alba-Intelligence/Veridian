defmodule Veridian.CalcStore.Attempts do
  @moduledoc """
  Part of `Veridian.CalcStore`: the ComputationAttempt log (D-104; specs 02b, 02c, 02d).

  `open/1` opens the attempts of work items assigned to workers, in one transaction.
  `closer/1` gives the keyed commit and crash bundles their attempt step: it
  closes the running attempt of each applied keyed item inside that item's
  bundle transaction, so the attempt and the calculation node change together. Unkeyed
  items, replayed items, stale items and refused items change no attempt.

  The graph does not hold attempts, so `Veridian.CalcStore.snapshot/0` is unchanged.
  """

  alias Veridian.{Id, Repo}
  alias Veridian.Store.Attempt
  require Ash.Query

  # Longest log excerpt kept on an attempt, in bytes (02d config max_log_excerpt).
  @max_log_excerpt 8192

  @type environment :: %{
          release: String.t(),
          build_hash: String.t(),
          julia_version: String.t(),
          threads: non_neg_integer(),
          reduction_order: String.t()
        }

  @type assignment :: %{
          calc_id: Id.t(),
          purpose: :computation | :recomputation,
          key: integer(),
          worker: String.t(),
          environment: environment(),
          started_at: DateTime.t()
        }

  @doc """
  Opens the attempts of the work items assigned to workers (02b ComputationStartsOnWorker,
  02c RecomputationStartsOnWorker), in one transaction.

  Per work item, in order: an attempt with the same key and worker already exists, so
  `:replayed` and nothing changes; the work item's key is not current (computation: the
  calculation node's `dispatch_key` while it computes; recomputation: the calculation node's `remat_key`
  while it has a recomputation in flight), so `:stale` and nothing changes;
  otherwise `:opened`: the calculation node's earlier running attempt is closed as crashed,
  reason "requeued", and a running attempt is inserted with sequence = count (0-based: the calculation node's first attempt is sequence 0, D-121).

  Returns one result per assignment, in order. An empty list is `{:ok, []}`. A
  malformed assignment, or a calculation node twice in one call, changes nothing.
  """
  @spec open([assignment()]) ::
          {:ok, [:opened | :replayed | :stale]}
          | {:error, :malformed_item | :duplicate_calc_node | :unknown_calc_node}
  def open([]), do: {:ok, []}

  def open(assignments) do
    cond do
      not Enum.all?(assignments, &valid_assignment?/1) ->
        {:error, :malformed_item}

      length(Enum.uniq_by(assignments, & &1.calc_id.digest)) != length(assignments) ->
        {:error, :duplicate_calc_node}

      true ->
        spec = %{steps: [], calc_nodes: Enum.map(assignments, & &1.calc_id), creates: []}
        Veridian.CalcStore.Bundle.bundle(spec, &open_fold(&1, assignments))
    end
  end

  @doc """
  The `on_applied` hook of `Veridian.CalcStore.Items.items_bundle/5` for a commit or
  crash bundle. `opts` are the bundle's options: `details:` maps a calc_id to
  `%{reason: String.t(), log_excerpt: String.t()}` (both optional), the reason and
  log excerpt of a rejected or crashed attempt. Raises `ArgumentError` for other
  values.
  """
  @spec closer(keyword()) :: (Veridian.Graph.t(), [{tuple(), term()}] -> :ok)
  def closer(opts) do
    details = details_option!(opts)
    fn g, pairs -> close_applied(g, pairs, details) end
  end

  @doc """
  Cuts a log excerpt to the last 8192 bytes, keeping its end and valid UTF-8: a
  cut that starts inside a character drops the partial bytes, and invalid bytes
  are replaced. A short excerpt is kept whole.
  """
  @spec cut_excerpt(String.t() | nil) :: String.t() | nil
  def cut_excerpt(nil), do: nil

  def cut_excerpt(text) when is_binary(text) do
    size = byte_size(text)

    tail =
      if size > @max_log_excerpt,
        do: binary_part(text, size - @max_log_excerpt, @max_log_excerpt),
        else: text

    String.replace_invalid(drop_continuation(tail))
  end

  @doc false
  def details_option!(opts) do
    case Keyword.validate!(opts, requeue: false, details: %{}) |> Keyword.fetch!(:details) do
      %{} = details -> details
      other -> raise ArgumentError, "details: #{inspect(other)}"
    end
  end

  # Open ----------------------------------------------------------------------------

  defp valid_assignment?(%{
         calc_id: %Id{kind: :calc},
         purpose: purpose,
         key: key,
         worker: worker,
         environment: env,
         started_at: %DateTime{}
       })
       when purpose in [:computation, :recomputation] and is_integer(key) and is_binary(worker),
       do: valid_environment?(env)

  defp valid_assignment?(_), do: false

  defp valid_environment?(%{
         release: release,
         build_hash: build,
         julia_version: julia,
         threads: threads,
         reduction_order: order
       })
       when is_binary(release) and is_binary(build) and is_binary(julia) and
              is_integer(threads) and is_binary(order),
       do: true

  defp valid_environment?(_), do: false

  # Runs inside the bundle transaction, with the calculation nodes locked. Returns the graph
  # unchanged: the attempts are rows, not graph state.
  defp open_fold(g, assignments) do
    digests = Enum.map(assignments, & &1.calc_id.digest)

    by_calc_node =
      Attempt
      |> Ash.Query.filter(calc_node_digest in ^digests)
      |> Ash.read!()
      |> Enum.group_by(& &1.calc_node_digest)

    plans = Enum.map(assignments, &plan(g, by_calc_node, &1))
    opened = for {a, :open} <- Enum.zip(assignments, plans), do: a
    now = DateTime.utc_now()

    close_requeued(opened, now)
    insert_opened(opened, by_calc_node)

    {:ok, g, Enum.map(plans, &plan_result/1)}
  end

  defp plan(g, by_calc_node, a) do
    existing = Map.get(by_calc_node, a.calc_id.digest, [])

    cond do
      Enum.any?(existing, &(&1.key == a.key and &1.worker == a.worker)) -> :replayed
      current_key?(Map.get(g.calc_nodes, a.calc_id), a) -> :open
      true -> :stale
    end
  end

  defp current_key?(%{status: :computing, dispatch_key: k}, %{purpose: :computation, key: k}),
    do: true

  defp current_key?(%{remat_in_flight: n, remat_key: k}, %{purpose: :recomputation, key: k})
       when n > 0,
       do: true

  defp current_key?(_calc_node, _assignment), do: false

  defp plan_result(:open), do: :opened
  defp plan_result(other), do: other

  defp close_requeued([], _now), do: :ok

  defp close_requeued(opened, now) do
    digests = Enum.map(opened, & &1.calc_id.digest)

    Repo.query!(
      "UPDATE calc_attempts SET outcome = 'crashed', ended_at = $1, reason = 'requeued' " <>
        "WHERE calc_node_digest = ANY($2::bytea[]) AND outcome = 'running'",
      [now, digests]
    )

    :ok
  end

  defp insert_opened([], _by_calc_node), do: :ok

  defp insert_opened(opened, by_calc_node) do
    rows =
      Enum.map(opened, fn a ->
        digest = a.calc_id.digest
        env = a.environment

        %{
          id: Ecto.UUID.bingenerate(),
          calc_node_digest: digest,
          sequence: length(Map.get(by_calc_node, digest, [])),
          purpose: Atom.to_string(a.purpose),
          key: a.key,
          worker: a.worker,
          release: env.release,
          build_hash: env.build_hash,
          julia_version: env.julia_version,
          threads: env.threads,
          reduction_order: env.reduction_order,
          started_at: a.started_at,
          ended_at: nil,
          outcome: "running",
          result_hash: nil,
          reason: nil,
          log_excerpt: nil
        }
      end)

    # The identity (calculation node, key, worker) makes a retried insert a no-op.
    Repo.insert_all("calc_attempts", rows,
      on_conflict: :nothing,
      conflict_target: [:calc_node_digest, :key, :worker]
    )

    :ok
  end

  # Close --------------------------------------------------------------------------

  defp close_applied(g, pairs, details) do
    closes =
      Enum.flat_map(pairs, fn {item, answer} ->
        if answer in [:ok, :requeue, :settled],
          do: List.wrap(close_of(g, item, details)),
          else: []
      end)

    close_rows(closes)
  end

  # The attempt step of one keyed item: {digest, key, outcome, result_hash, reason, excerpt}.
  # Unkeyed items close nothing.
  defp close_of(_g, {:succeeded, c, r, key}, _details),
    do: {c.digest, key, "succeeded", Id.to_string(r), nil, nil}

  defp close_of(_g, {:rejected, c, key}, details),
    do: failed_close(c, key, "rejected", details)

  defp close_of(g, {:recomputed, c, r, key}, _details) do
    outcome = if r == g.calc_nodes[c].result_hash, do: "succeeded", else: "mismatched"
    {c.digest, key, outcome, Id.to_string(r), nil, nil}
  end

  defp close_of(_g, {:computation, c, key, _next}, details),
    do: failed_close(c, key, "crashed", details)

  defp close_of(_g, {:recomputation, c, key, _next}, details),
    do: failed_close(c, key, "crashed", details)

  defp close_of(_g, {:recomputation_rejected, c, key, _next}, details),
    do: failed_close(c, key, "crashed", details)

  defp close_of(_g, _unkeyed, _details), do: nil

  defp failed_close(c, key, outcome, details) do
    %{reason: reason, log_excerpt: excerpt} =
      Map.merge(%{reason: nil, log_excerpt: nil}, Map.get(details, c, %{}))

    {c.digest, key, outcome, nil, reason, cut_excerpt(excerpt)}
  end

  # One statement for all the closes of a bundle. A row closes only while it runs,
  # so a replayed or stale write that slipped through changes nothing.
  defp close_rows([]), do: :ok

  defp close_rows(closes) do
    [digests, keys, outcomes, results, reasons, excerpts] =
      closes |> Enum.map(&Tuple.to_list/1) |> Enum.zip_with(& &1)

    Repo.query!(
      "UPDATE calc_attempts AS a SET outcome = v.outcome, ended_at = $1, " <>
        "result_hash = v.result_hash, reason = v.reason, log_excerpt = v.log_excerpt " <>
        "FROM unnest($2::bytea[], $3::bigint[], $4::text[], $5::text[], $6::text[], $7::text[]) " <>
        "AS v(calc_node_digest, key, outcome, result_hash, reason, log_excerpt) " <>
        "WHERE a.calc_node_digest = v.calc_node_digest AND a.key = v.key AND a.outcome = 'running'",
      [DateTime.utc_now(), digests, keys, outcomes, results, reasons, excerpts]
    )

    :ok
  end

  defp drop_continuation(<<byte, rest::binary>>) when byte in 0x80..0xBF,
    do: drop_continuation(rest)

  defp drop_continuation(bin), do: bin
end
