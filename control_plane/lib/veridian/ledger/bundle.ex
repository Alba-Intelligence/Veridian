defmodule Veridian.Ledger.Bundle do
  @moduledoc """
  Part of `Veridian.Ledger`: the bundle engine. One transaction per bundle: locks in lock order, the pure graph folded over the items, changed rows written back.
  """

  alias Veridian.Repo
  alias Veridian.Store.{Node, Request, Step}
  require Ash.Query

  # Bundle engine (D-078) -----------------------------------------------------------
  #
  # One transaction and a constant number of statements per bundle, whatever its
  # size: rows are read and locked once per table (requests shared, then nodes,
  # then steps: the lock order of the module doc, each table in key order, so
  # overlapping bundles cannot deadlock), the pure graph is folded over every item
  # in memory, and the changed rows are written back once per table. The decision
  # logic stays in `Veridian.Graph`; this part only moves rows.
  #
  # `spec`: `steps` are the step ids acted on, `nodes` the nodes acted on,
  # `creates` the `{calc_id, as_of}` a bind may have to create.

  @doc false
  def bundle(spec, fold), do: bundle(spec, fold, 3)

  @doc false
  def bundle(spec, fold, retries) do
    case Veridian.Ledger.Rows.transact(fn -> bundle_in_tx(spec, fold) end) do
      {:error, :stale_step} when retries > 0 -> bundle(spec, fold, retries - 1)
      other -> other
    end
  end

  @doc false
  def bundle_in_tx(spec, fold) do
    steps0 = read_steps!(spec.steps)
    requests = lock_requests_shared!(steps0 |> Enum.map(& &1.request_id) |> Enum.uniq())

    created = create_missing_nodes!(spec.creates)

    wanted =
      Enum.map(spec.creates, fn {id, _} -> id.digest end) ++
        Enum.map(spec.nodes, & &1.digest) ++
        for(s <- steps0, s.node_digest != nil, do: s.node_digest)

    node_rows = lock_nodes!(Enum.uniq(wanted))
    by_digest = Map.new(node_rows, &{&1.calc_digest, &1})

    Enum.each(spec.nodes, fn id ->
      if not is_map_key(by_digest, id.digest), do: Repo.rollback(:unknown_node)
    end)

    # as_of is part of the calc_id: a caller whose as_of disagrees with the row
    # has a different calc_id in mind.
    Enum.each(spec.creates, fn {id, as_of} ->
      if DateTime.compare(by_digest[id.digest].as_of, as_of) != :eq,
        do: Repo.rollback(:as_of_mismatch)
    end)

    locked = lock_steps!(spec.steps)

    # Running steps on the nodes of recomputation items: remat_crash may abandon
    # them, so they join the slice. Locked after the nodes, in one query.
    recomputing = lock_running_on_nodes!(Map.get(spec, :recomputing, []))

    # The nodes were chosen from the unlocked read of the steps. A bind that
    # committed in between changed a step's node: start again.
    before = Map.new(steps0, &{&1.id, &1.node_digest})

    Enum.each(locked, fn s ->
      if s.node_digest != before[s.id], do: Repo.rollback(:stale_step)
    end)

    # Prerequisites are read without a lock: `done` is terminal, so a stale read
    # can only make the graph refuse a step that a moment later would be ready.
    own = MapSet.new(spec.steps)

    prereq_ids =
      locked
      |> Enum.flat_map(& &1.prerequisite_ids)
      |> Enum.uniq()
      |> Enum.reject(&MapSet.member?(own, &1))

    prereqs =
      if prereq_ids == [], do: [], else: Ash.read!(Step |> Ash.Query.filter(id in ^prereq_ids))

    # A node created here is not in the graph, so the graph creates it (the row
    # already holds the same defaults).
    {fresh, existing} = Enum.split_with(node_rows, &is_map_key(created, &1.calc_digest))
    # A step is in the slice once, whichever list found it first.
    steps = Enum.uniq_by(locked ++ recomputing ++ prereqs, & &1.id)
    slice = %{requests: requests, steps: steps, nodes: existing, written: fresh}

    case Veridian.Ledger.Rows.run_graph(slice, fold) do
      {:ok, g2, value} ->
        write_back_bulk(slice, g2)
        value

      {:error, reason} ->
        Repo.rollback(reason)
    end
  end

  # Folds an operation over the items in the given order. Stops at the first
  # refusal, which refuses the whole bundle. Returns the list of its answers.
  @doc false
  def fold_all(graph, items, fun) do
    items
    |> Enum.reduce_while({:ok, graph, []}, fn item, {:ok, g, acc} ->
      case fun.(g, item) do
        {:ok, g2} -> {:cont, {:ok, g2, [:ok | acc]}}
        {:ok, g2, answer} -> {:cont, {:ok, g2, [answer | acc]}}
        {:error, _} = refusal -> {:halt, refusal}
      end
    end)
    |> case do
      {:ok, g, acc} -> {:ok, g, Enum.reverse(acc)}
      refusal -> refusal
    end
  end

  @doc false
  def read_steps!([]), do: []

  def read_steps!(ids) do
    ids = Enum.uniq(ids)
    rows = Ash.read!(Step |> Ash.Query.filter(id in ^ids))
    if length(rows) != length(ids), do: Repo.rollback(:unknown_step)
    rows
  end

  @doc false
  def lock_requests_shared!([]), do: []

  def lock_requests_shared!(ids) do
    rows =
      Request
      |> Ash.Query.filter(id in ^ids)
      |> Ash.Query.sort(id: :asc)
      |> Ash.Query.lock("FOR SHARE")
      |> Ash.read!()

    if length(rows) != length(ids), do: Repo.rollback(:unknown_request)
    rows
  end

  @doc false
  def lock_nodes!([]), do: []

  def lock_nodes!(digests) do
    Node
    |> Ash.Query.filter(calc_digest in ^digests)
    |> Ash.Query.sort(calc_digest: :asc)
    |> Ash.Query.lock(:for_update)
    |> Ash.read!()
  end

  @doc false
  def lock_steps!([]), do: []

  def lock_steps!(ids) do
    ids = Enum.uniq(ids)

    Step
    |> Ash.Query.filter(id in ^ids)
    |> Ash.Query.sort(id: :asc)
    |> Ash.Query.lock(:for_update)
    |> Ash.read!()
  end

  @doc false
  def lock_running_on_nodes!([]), do: []

  def lock_running_on_nodes!(calc_ids) do
    digests = calc_ids |> Enum.map(& &1.digest) |> Enum.uniq()

    Step
    |> Ash.Query.filter(node_digest in ^digests and status == :running)
    |> Ash.Query.sort(id: :asc)
    |> Ash.Query.lock(:for_update)
    |> Ash.read!()
  end

  # Every node a bind may need, in digest order, in one Ash bulk upsert with no
  # fields to update. An existing node is left unchanged (verified: its status
  # and counters stay), so a memo hit changes nothing; the rows inserted by this
  # transaction are told apart from those already there by the upsert metadata.
  @doc false
  def create_missing_nodes!([]), do: %{}

  def create_missing_nodes!(creates) do
    entries =
      creates
      |> Enum.uniq_by(fn {id, _} -> id.digest end)
      |> Enum.sort_by(fn {id, _} -> id.digest end)
      |> Enum.map(fn {id, as_of} ->
        %{calc_digest: id.digest, calc_scheme: Veridian.Ledger.Rows.scheme(id), as_of: as_of}
      end)

    case Ash.bulk_create(entries, Node, :create,
           upsert?: true,
           upsert_fields: [],
           return_records?: true,
           return_errors?: true,
           stop_on_error?: true,
           batch_size: 1000
         ) do
      %Ash.BulkResult{status: :success, records: rows} ->
        # The upsert returns every row, inserted or already there; its metadata
        # says which. Never guess: anything else refuses the bundle.
        (rows || [])
        |> Enum.flat_map(fn row ->
          case row.__metadata__[:upsert_action] do
            :insert -> [{row.calc_digest, true}]
            :update -> []
            unknown -> Repo.rollback({:unknown_upsert_action, unknown})
          end
        end)
        |> Map.new()

      other ->
        Repo.rollback({:ash_bulk_failed, other})
    end
  end

  # The changed rows only, in one Ash bulk upsert per resource (D-079). The rows
  # are all locked by this transaction, so the upsert only ever updates.
  @doc false
  def write_back_bulk(slice, g2) do
    before = Veridian.Ledger.Rows.build_graph(slice)

    # The engine holds requests FOR SHARE, so that the steps of one request run
    # in parallel. No step operation changes a request (only fulfil, fail and
    # cancel do, and they lock it exclusively). If the graph ever did, writing it
    # here would upgrade a share lock, which two bundles of one request would
    # deadlock on: refuse instead of doing it silently.
    if Enum.any?(slice.requests, &(g2.requests[&1.id] != before.requests[&1.id])),
      do: Repo.rollback(:request_changed_under_share_lock)

    step_rows =
      for s <- slice.steps, g2.steps[s.id] != before.steps[s.id] do
        post = g2.steps[s.id]

        %{
          id: s.id,
          request_id: s.request_id,
          prerequisite_ids: s.prerequisite_ids,
          status: post.status,
          node_digest: post.node && post.node.digest,
          node_scheme: post.node && Veridian.Ledger.Rows.scheme(post.node)
        }
      end

    node_rows =
      for row <- slice.written ++ slice.nodes,
          post = g2.nodes[Veridian.Ledger.Rows.node_key(row)],
          post != Veridian.Ledger.Rows.to_gnode(row) do
        before = Veridian.Ledger.Rows.to_gnode(row)
        cycled = Veridian.Ledger.Rows.cycle_key(before, post)

        Map.merge(
          %{calc_digest: row.calc_digest, calc_scheme: row.calc_scheme, as_of: row.as_of},
          Map.merge(
            Veridian.Ledger.Rows.node_attrs(cycled),
            Veridian.Ledger.Starts.write_values(row, before, cycled)
          )
        )
      end

    upsert!(Step, step_rows, [:status, :node_digest, :node_scheme])

    upsert!(Node, node_rows, [
      :status,
      :attempts,
      :result_digest,
      :result_scheme,
      :reproducible,
      :tier,
      :remat_in_flight,
      :remat_attempts,
      :dispatch_key,
      :remat_key,
      :dispatched_at,
      :recompute_started_at
    ])
  end

  @doc false
  def upsert!(_resource, [], _fields), do: :ok

  def upsert!(resource, rows, fields) do
    case Ash.bulk_create(rows, resource, :create,
           upsert?: true,
           upsert_fields: fields,
           return_errors?: true,
           stop_on_error?: true,
           return_records?: false,
           batch_size: 1000
         ) do
      %Ash.BulkResult{status: :success} -> :ok
      other -> Repo.rollback({:bulk_write_failed, other})
    end
  end
end
