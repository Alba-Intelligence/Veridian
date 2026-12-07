defmodule Veridian.Ledger do
  @moduledoc """
  The calculation ledger in PostgreSQL: `Veridian.Graph`'s rules applied to the
  `Veridian.Store` tables, one transaction per ledger step (D-056, D-061, D-072).

  Each function locks the rows it touches, loads them into a `Veridian.Graph`,
  calls the pure function, and writes the difference back, all in one
  transaction. The decision logic stays in `Veridian.Graph`, which the Quint
  model is replayed against; this module adds only storage and serialisation.

  ## Lock order (no cycles, so no deadlocks)

  request, then node, then step rows.

    * Request-level actions (`cancel/1`, `request_fulfil/1`, `request_fail/1`)
      take the request row exclusively.
    * Step actions (`bind/3`, `step_done/1`, `step_abandon/1`, `step_cancel/1`)
      take the request row *shared*, then the node, then only their own step
      row, and read its prerequisites unlocked (`done` is terminal). So the
      steps of one large request bind concurrently, and a cancel waits only for
      the binds already in flight.
    * Node-only actions take the node row; `remat_crash/1` then takes the steps
      running on it. `purge/1` only reads those steps, which is safe because
      binding a step to a node takes the node row first (D-063).

  Bundles (`bind_bundle/1`, `dispatch_bundle/1`, `complete_bundle/1`,
  `step_done_bundle/1`, ...) and the step actions take the same locks in the same
  order, but in a constant number of statements: each table is read and locked
  once (in key order), the pure graph is folded over every item in memory, and
  only the changed rows are written back, one statement per table (D-078).

  A memo hit through `bind/3` writes nothing to the node: it selects the node
  `FOR UPDATE` first, and only a miss inserts (in a savepoint, so a lost race
  does not abort the transaction).

  Commit and crash bundles (`commit_bundle/1`, `crash_bundle/1`) follow the same
  order and take no request row. After the node locks they take one more query,
  `FOR UPDATE` ordered by id, of the steps with status `running` on the nodes of
  their recomputation items (`{:recomputation_rejected, _}` and
  `{:recomputation, _}`): `Veridian.Graph.remat_crash/2` abandons those steps at
  the attempt cap, so they are in the graph slice and written back, each row once.

  Items carry no attempt number, so a caller must not apply the outcome of an
  attempt that was already ended and redispatched: the late outcome would then
  end the newer attempt. The dispatcher guarantees this: a timeout stops the
  worker holding the ticket, whose later reports are ignored (D-093).

  ## Keys

  Requests and steps are UUIDs. A node is a `Veridian.Id` of kind `:calc`; a
  result hash a `Veridian.Id` of kind `:result`.
  """

  alias Veridian.{Graph, Id, Repo}
  alias Veridian.Store.{Node, Request, Step}
  require Ash.Query

  @type result(t) :: {:ok, t} | {:error, term()}

  # Requests ---------------------------------------------------------------------

  @doc "AcceptCalculationRequest: opens a request with its planned steps (`%{step_id => [prerequisite_step_ids]}`)."
  @spec submit(Ecto.UUID.t(), %{Ecto.UUID.t() => [Ecto.UUID.t()]}) :: result(:ok)
  def submit(request_id, steps) do
    transact(fn ->
      existing_steps = Ash.read!(Step |> Ash.Query.filter(id in ^Map.keys(steps)))

      cond do
        request_exists?(request_id) ->
          Repo.rollback(:request_exists)

        existing_steps != [] ->
          Repo.rollback(:step_exists)

        true ->
          case Graph.submit(Graph.new(max_attempts()), request_id, steps) do
            {:ok, _} ->
              Ash.create!(Request, %{id: request_id})

              # One bulk insert in batches, not a statement per step.
              steps
              |> Enum.map(fn {id, prereqs} ->
                %{id: id, request_id: request_id, prerequisite_ids: prereqs}
              end)
              |> Ash.bulk_create!(Step, :create,
                batch_size: 1000,
                return_errors?: true,
                stop_on_error?: true
              )

              :ok

            {:error, reason} ->
              Repo.rollback(reason)
          end
      end
    end)
  end

  for {name, graph_fun} <- [
        request_fulfil: :request_fulfil,
        request_fail: :request_fail,
        cancel: :cancel
      ] do
    @doc "Applies `Veridian.Graph.#{graph_fun}/2` to a request, atomically."
    @spec unquote(name)(Ecto.UUID.t()) :: result(:ok)
    def unquote(name)(request_id) do
      transact(fn ->
        # Exclusive: waits for step actions in flight (they hold the request
        # FOR SHARE), so the steps read next cannot change under us, except by
        # remat_crash, whose effect is a valid ordering either way.
        req = lock_request!(request_id)
        steps = Ash.read!(Step |> Ash.Query.filter(request_id == ^request_id))
        slice = %{requests: [req], steps: steps, nodes: []}
        apply_graph(slice, &Graph.unquote(graph_fun)(&1, request_id))
      end)
    end
  end

  # Steps ------------------------------------------------------------------------

  @doc """
  StepBindsToNode. Creates the node when no node has this calc_id, otherwise
  meets the existing one. Returns `{:ok, :created | :existing}`.
  """
  @spec bind(Ecto.UUID.t(), Id.t(), DateTime.t()) :: result(:created | :existing)
  def bind(step_id, %Id{kind: :calc} = calc_id, %DateTime{} = as_of) do
    case bind_bundle([{step_id, calc_id, as_of}]) do
      {:ok, [kind]} -> {:ok, kind}
      {:error, _} = refusal -> refusal
    end
  end

  @doc """
  Binds a bundle of steps in one transaction (D-044): `[{step_id, calc_id,
  as_of}]`, returning the list of `:created | :existing` in the order given.
  All or nothing; nodes are taken in digest order so two bundles cannot deadlock.
  """
  @spec bind_bundle([{Ecto.UUID.t(), Id.t(), DateTime.t()}]) ::
          result([:created | :existing])
  def bind_bundle(items) do
    spec = %{
      steps: Enum.map(items, fn {step_id, _, _} -> step_id end),
      nodes: [],
      creates: Enum.map(items, fn {_, calc_id, as_of} -> {calc_id, as_of} end)
    }

    bundle(spec, fn g ->
      fold_all(g, items, fn g, {step_id, calc_id, _} -> Graph.bind(g, step_id, calc_id) end)
    end)
  end

  for {name, graph_fun} <- [
        step_done: :step_done,
        step_abandon: :step_abandon,
        step_cancel: :step_cancel
      ] do
    @doc "Applies `Veridian.Graph.#{graph_fun}/2` to a step, atomically."
    @spec unquote(name)(Ecto.UUID.t()) :: result(:ok)
    def unquote(name)(step_id), do: unit(unquote(:"#{name}_bundle")([step_id]))

    @doc """
    `#{name}/1` for a bundle of steps in one transaction (D-044), all or nothing,
    in a constant number of statements (D-078).
    """
    @spec unquote(:"#{name}_bundle")([Ecto.UUID.t()]) :: result(:ok)
    def unquote(:"#{name}_bundle")(step_ids) do
      bundle(%{steps: step_ids, nodes: [], creates: []}, fn g ->
        fold_all(g, step_ids, fn g, id -> Graph.unquote(graph_fun)(g, id) end)
      end)
      |> unit()
    end
  end

  defp unit({:ok, _}), do: {:ok, :ok}
  defp unit({:error, _} = e), do: e

  @doc "The result hash of the node a step is bound to, for building a dependent step's calc_id."
  @spec step_result_hash(Ecto.UUID.t()) :: result(Id.t())
  def step_result_hash(step_id) do
    with %Step{node_digest: d} when d != nil <- Ash.get!(Step, step_id),
         %Node{result_digest: r, result_scheme: s} when r != nil <- Ash.get!(Node, d) do
      Id.new(:result, String.to_existing_atom(s), r)
    else
      _ -> {:error, :no_result}
    end
  end

  # Nodes ------------------------------------------------------------------------

  for {name, graph_fun} <- [
        dispatch: :dispatch,
        crash: :crash,
        reject: :reject,
        cool: :cool,
        rerun: :rerun
      ] do
    @doc "Applies `Veridian.Graph.#{graph_fun}/2` to a node, atomically."
    @spec unquote(name)(Id.t()) :: result(:ok)
    def unquote(name)(%Id{kind: :calc} = calc_id) do
      transact(fn -> node_action(calc_id, &Graph.unquote(graph_fun)(&1, calc_id)) end)
    end
  end

  @doc """
  Dispatches a bundle of nodes in one transaction (D-044), all or nothing, in
  digest order.
  """
  @spec dispatch_bundle([Id.t()]) :: result(:ok)
  def dispatch_bundle(calc_ids) do
    bundle(%{steps: [], nodes: calc_ids, creates: []}, fn g ->
      fold_all(g, calc_ids, fn g, calc_id -> Graph.dispatch(g, calc_id) end)
    end)
    |> unit()
  end

  @doc """
  Dispatches each node in one transaction, skipping the ones the graph refuses
  (`{:skipped, reason}`). Returns one answer per node, in order. Errors as
  `commit_bundle/1`.
  """
  @spec dispatch_each([Id.t()]) :: result([:ok | {:skipped, atom()}])
  def dispatch_each(calc_ids) do
    items_bundle(Enum.map(calc_ids, &{:dispatch, &1}), &dispatch_item?/1, [], &dispatch_one/2)
  end

  defp dispatch_one(g, {:dispatch, c}), do: Graph.dispatch(g, c)
  defp dispatch_item?({:dispatch, c}), do: calc?(c)
  defp dispatch_item?(_), do: false

  @doc "ComputationSucceeds for one node. Prefer `complete_bundle/1`, the real path (D-056)."
  @spec succeed(Id.t(), Id.t()) :: result(:ok)
  def succeed(%Id{kind: :calc} = calc_id, %Id{kind: :result} = result) do
    transact(fn -> node_action(calc_id, &Graph.succeed(&1, calc_id, result)) end)
  end

  @doc """
  PayloadPurged. Reads the steps running on the node without locking them: a
  binding step takes the node row first, so it cannot slip in between.
  """
  @spec purge(Id.t()) :: result(:ok)
  def purge(%Id{kind: :calc} = calc_id) do
    transact(fn ->
      node = lock_node!(calc_id)
      steps = Ash.read!(Step |> Ash.Query.filter(node_digest == ^calc_id.digest))
      apply_graph(%{requests: [], steps: steps, nodes: [node]}, &Graph.purge(&1, calc_id))
    end)
  end

  @doc """
  A lost recomputation (D-063): retried while attempts remain, then the steps
  waiting for the payload are abandoned. Takes the node row, then those steps.
  """
  @spec remat_crash(Id.t()) :: result(:ok)
  def remat_crash(%Id{kind: :calc} = calc_id) do
    transact(fn ->
      node = lock_node!(calc_id)
      steps = lock_steps_on_node(calc_id)
      apply_graph(%{requests: [], steps: steps, nodes: [node]}, &Graph.remat_crash(&1, calc_id))
    end)
  end

  @doc "RematerialisationSucceeds / MarkNodeIrreproducible: the answer of a recomputation."
  @spec remat_answer(Id.t(), boolean()) :: result(:ok)
  def remat_answer(%Id{kind: :calc} = calc_id, same?) when is_boolean(same?) do
    transact(fn -> node_action(calc_id, &Graph.remat_answer(&1, calc_id, same?)) end)
  end

  @doc """
  A bundle's completions in one transaction (D-056): every node completes, or
  none does. A node is complete only when this transaction commits. `pairs` is
  a list of `{calc_id, result_hash}`.
  """
  @spec complete_bundle([{Id.t(), Id.t()}]) :: result(:ok)
  def complete_bundle(pairs) do
    bundle(%{steps: [], nodes: Enum.map(pairs, &elem(&1, 0)), creates: []}, fn g ->
      fold_all(g, pairs, fn g, {calc_id, result} -> Graph.succeed(g, calc_id, result) end)
    end)
    |> unit()
  end

  # Commit and crash bundles -------------------------------------------------------

  @type commit_item ::
          {:succeeded, Id.t(), Id.t()}
          | {:rejected, Id.t()}
          | {:recomputed, Id.t(), Id.t()}
          | {:recomputation_rejected, Id.t()}

  @type crash_item :: {:computation, Id.t()} | {:recomputation, Id.t()}

  @type answer :: :ok | :requeue | :settled | {:skipped, atom()}

  @doc """
  The outcomes of computations and recomputations, in one transaction (D-078).

  Each item is applied in order with the graph step it names. An item the graph
  refuses changes nothing and is reported as `{:skipped, reason}`; the others
  still commit. `{:recomputed, calc_id, result_id}` is a recomputation's answer:
  it is the same answer when `result_id` is the node's result hash. A
  `{:recomputation_rejected, calc_id}` is a lost recomputation (`remat_crash`).

  Returns `{:ok, results}`, one result per item, or `{:error, reason}` with
  nothing changed: `:unknown_node`, `:duplicate_node` (a node twice in the
  bundle) or `:malformed_item`.

  With `requeue: true` an applied item answers `:requeue` or `:settled` instead
  of `:ok`: a crash answers `:requeue` when its node computes again, a lost
  recomputation when its cycle is still in flight (`Veridian.Graph.retry_crash/2`,
  `retry_remat_crash/2`). The answer is decided in the transaction. On `:requeue`
  the caller must enqueue a new ticket with `retry: true`; a `:settled` or
  `{:skipped, _}` item is never requeued.
  """
  @spec commit_bundle([commit_item()], keyword()) :: result([answer()])
  def commit_bundle(items, opts \\ []) do
    one = if requeue_option!(opts), do: &commit_requeue/2, else: &commit_one/2
    items_bundle(items, &commit_item?/1, [:recomputation_rejected], one)
  end

  @doc """
  The outcomes of computations that crashed and recomputations that were lost,
  in one transaction (D-078). Results and errors as for `commit_bundle/1`, and
  `requeue: true` as there. On `:requeue` the caller must enqueue a new ticket with
  `retry: true`; a `:settled` or `{:skipped, _}` item is never requeued.
  """
  @spec crash_bundle([crash_item()], keyword()) :: result([answer()])
  def crash_bundle(items, opts \\ []) do
    one = if requeue_option!(opts), do: &crash_requeue/2, else: &crash_one/2
    items_bundle(items, &crash_item?/1, [:recomputation], one)
  end

  defp commit_one(g, {:succeeded, c, r}), do: Graph.succeed(g, c, r)
  defp commit_one(g, {:rejected, c}), do: Graph.reject(g, c)

  defp commit_one(g, {:recomputed, c, r}) do
    # Read inside the transaction: the node row is locked by this bundle.
    same? = r == g.nodes[c].result_hash
    Graph.remat_answer(g, c, same?)
  end

  defp commit_one(g, {:recomputation_rejected, c}), do: Graph.remat_crash(g, c)

  defp crash_one(g, {:computation, c}), do: Graph.crash(g, c)
  defp crash_one(g, {:recomputation, c}), do: Graph.remat_crash(g, c)

  # With `requeue: true`: the retry functions decide the answer inside the
  # transaction, from the graph they just changed.
  defp commit_requeue(g, {:recomputation_rejected, c}), do: Graph.retry_remat_crash(g, c)
  defp commit_requeue(g, item), do: settled(commit_one(g, item))

  defp crash_requeue(g, {:computation, c}), do: Graph.retry_crash(g, c)
  defp crash_requeue(g, {:recomputation, c}), do: Graph.retry_remat_crash(g, c)

  defp settled({:ok, g}), do: {:ok, g, :settled}
  defp settled({:error, _} = e), do: e

  defp requeue_option!(opts) do
    opts = Keyword.validate!(opts, requeue: false)

    case Keyword.fetch!(opts, :requeue) do
      b when is_boolean(b) -> b
      other -> raise ArgumentError, "requeue: #{inspect(other)}"
    end
  end

  # The shared shape of commit and crash bundles, and of dispatch_each.
  defp items_bundle([], _shape, _remat_kinds, _one), do: {:ok, []}

  defp items_bundle(items, shape, remat_kinds, one) do
    with :ok <- check_items(items, shape) do
      bundle(
        %{
          steps: [],
          nodes: calc_ids(items),
          creates: [],
          recomputing: remat_ids(items, remat_kinds)
        },
        fn g -> fold_skipping(g, items, one) end
      )
    end
  end

  # Applies each item in order. A refused item changes nothing and is reported.
  defp fold_skipping(graph, items, fun) do
    {g, answers} =
      Enum.reduce(items, {graph, []}, fn item, {g, answers} ->
        case fun.(g, item) do
          {:ok, g2} -> {g2, [:ok | answers]}
          {:ok, g2, answer} -> {g2, [answer | answers]}
          {:error, reason} -> {g, [{:skipped, reason} | answers]}
        end
      end)

    {:ok, g, Enum.reverse(answers)}
  end

  defp check_items(items, shape) do
    cond do
      not Enum.all?(items, shape) -> {:error, :malformed_item}
      length(Enum.uniq(calc_ids(items))) != length(items) -> {:error, :duplicate_node}
      true -> :ok
    end
  end

  defp calc_ids(items), do: Enum.map(items, &elem(&1, 1))

  defp remat_ids(items, kinds),
    do: for(item <- items, elem(item, 0) in kinds, do: elem(item, 1))

  defp calc?(%Id{kind: :calc}), do: true
  defp calc?(_), do: false

  defp result?(%Id{kind: :result}), do: true
  defp result?(_), do: false

  defp commit_item?({kind, c, r}) when kind in [:succeeded, :recomputed],
    do: calc?(c) and result?(r)

  defp commit_item?({kind, c}) when kind in [:rejected, :recomputation_rejected], do: calc?(c)
  defp commit_item?(_), do: false

  defp crash_item?({kind, c}) when kind in [:computation, :recomputation], do: calc?(c)
  defp crash_item?(_), do: false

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

  defp bundle(spec, fold), do: bundle(spec, fold, 3)

  defp bundle(spec, fold, retries) do
    case transact(fn -> bundle_in_tx(spec, fold) end) do
      {:error, :stale_step} when retries > 0 -> bundle(spec, fold, retries - 1)
      other -> other
    end
  end

  defp bundle_in_tx(spec, fold) do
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

    case run_graph(slice, fold) do
      {:ok, g2, value} ->
        write_back_bulk(slice, g2)
        value

      {:error, reason} ->
        Repo.rollback(reason)
    end
  end

  # Folds an operation over the items in the given order. Stops at the first
  # refusal, which refuses the whole bundle. Returns the list of its answers.
  defp fold_all(graph, items, fun) do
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

  defp read_steps!([]), do: []

  defp read_steps!(ids) do
    ids = Enum.uniq(ids)
    rows = Ash.read!(Step |> Ash.Query.filter(id in ^ids))
    if length(rows) != length(ids), do: Repo.rollback(:unknown_step)
    rows
  end

  defp lock_requests_shared!([]), do: []

  defp lock_requests_shared!(ids) do
    rows =
      Request
      |> Ash.Query.filter(id in ^ids)
      |> Ash.Query.sort(id: :asc)
      |> Ash.Query.lock("FOR SHARE")
      |> Ash.read!()

    if length(rows) != length(ids), do: Repo.rollback(:unknown_request)
    rows
  end

  defp lock_nodes!([]), do: []

  defp lock_nodes!(digests) do
    Node
    |> Ash.Query.filter(calc_digest in ^digests)
    |> Ash.Query.sort(calc_digest: :asc)
    |> Ash.Query.lock(:for_update)
    |> Ash.read!()
  end

  defp lock_steps!([]), do: []

  defp lock_steps!(ids) do
    ids = Enum.uniq(ids)

    Step
    |> Ash.Query.filter(id in ^ids)
    |> Ash.Query.sort(id: :asc)
    |> Ash.Query.lock(:for_update)
    |> Ash.read!()
  end

  defp lock_running_on_nodes!([]), do: []

  defp lock_running_on_nodes!(calc_ids) do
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
  defp create_missing_nodes!([]), do: %{}

  defp create_missing_nodes!(creates) do
    entries =
      creates
      |> Enum.uniq_by(fn {id, _} -> id.digest end)
      |> Enum.sort_by(fn {id, _} -> id.digest end)
      |> Enum.map(fn {id, as_of} ->
        %{calc_digest: id.digest, calc_scheme: scheme(id), as_of: as_of}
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
  defp write_back_bulk(slice, g2) do
    before = build_graph(slice)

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
          node_scheme: post.node && scheme(post.node)
        }
      end

    node_rows =
      for row <- slice.written ++ slice.nodes,
          post = g2.nodes[node_key(row)],
          post != to_gnode(row) do
        Map.merge(
          %{calc_digest: row.calc_digest, calc_scheme: row.calc_scheme, as_of: row.as_of},
          node_attrs(post)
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
      :remat_attempts
    ])
  end

  defp upsert!(_resource, [], _fields), do: :ok

  defp upsert!(resource, rows, fields) do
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

  # Reads ------------------------------------------------------------------------

  @doc "The whole ledger as a `Veridian.Graph`. For tests and inspection, not the hot path."
  @spec snapshot() :: Graph.t()
  def snapshot do
    reqs = Ash.read!(Request)
    steps = Ash.read!(Step)
    nodes = Ash.read!(Node)
    build_graph(%{requests: reqs, steps: steps, nodes: nodes})
  end

  @doc "Memo lookup: the node of a calc_id, as a map in `Veridian.Graph.gnode()` shape, or nil."
  @spec lookup(Id.t()) :: Graph.gnode() | nil
  def lookup(%Id{kind: :calc} = calc_id) do
    case Ash.get(Node, calc_id.digest) do
      {:ok, row} -> to_gnode(row)
      _ -> nil
    end
  end

  @doc """
  The nodes a restarted dispatcher must requeue (recovery after a control-plane
  restart): the nodes `computing`, and the nodes with a recomputation in flight
  (`remat_in_flight > 0`). Read only: nothing is written and no attempt is counted.
  Each list is sorted by digest.
  """
  @spec recovery_set() :: %{computing: [Id.t()], recomputing: [Id.t()]}
  def recovery_set do
    %{
      computing: recovery_ids(Node |> Ash.Query.filter(status == :computing)),
      recomputing: recovery_ids(Node |> Ash.Query.filter(remat_in_flight > 0))
    }
  end

  defp recovery_ids(query) do
    query
    |> Ash.Query.sort(calc_digest: :asc)
    |> Ash.read!()
    |> Enum.map(&node_key/1)
  end

  # Internals --------------------------------------------------------------------

  defp max_attempts, do: Application.get_env(:veridian, :max_attempts, 3)

  defp transact(fun) do
    case Repo.transaction(fun) do
      {:ok, value} -> {:ok, value}
      {:error, reason} -> {:error, reason}
    end
  end

  # Most node actions read and change only the node row.
  defp node_action(calc_id, graph_fun) do
    apply_graph(%{requests: [], steps: [], nodes: [lock_node!(calc_id)]}, graph_fun)
  end

  defp apply_graph(slice, graph_fun) do
    case run_graph(slice, graph_fun) do
      {:ok, g2} ->
        write_back(slice, g2)
        :ok

      {:error, reason} ->
        Repo.rollback(reason)
    end
  end

  defp run_graph(slice, graph_fun), do: graph_fun.(build_graph(slice))

  # Rows -> Graph ------------------------------------------------------------------

  defp build_graph(slice) do
    g = Graph.new(max_attempts())

    %{
      g
      | requests: Map.new(slice.requests, &{&1.id, %{status: &1.status}}),
        steps: Map.new(slice.steps, &{&1.id, to_gstep(&1)}),
        nodes: Map.new(slice.nodes, &{node_key(&1), to_gnode(&1)})
    }
  end

  defp to_gstep(%Step{} = s) do
    %{
      request: s.request_id,
      prerequisites: s.prerequisite_ids,
      status: s.status,
      node: s.node_digest && Id.new!(:calc, scheme_atom(s.node_scheme), s.node_digest)
    }
  end

  defp to_gnode(%Node{} = n) do
    %{
      status: n.status,
      attempts: n.attempts,
      result_hash:
        n.result_digest && Id.new!(:result, scheme_atom(n.result_scheme), n.result_digest),
      reproducible: n.reproducible,
      tier: n.tier,
      remat_in_flight: n.remat_in_flight,
      remat_attempts: n.remat_attempts
    }
  end

  defp node_key(%Node{} = n), do: Id.new!(:calc, scheme_atom(n.calc_scheme), n.calc_digest)

  # Graph -> rows: only what changed ---------------------------------------------------

  defp write_back(slice, g2) do
    before = build_graph(slice)

    for req <- slice.requests, g2.requests[req.id] != before.requests[req.id] do
      Ash.update!(req, %{status: g2.requests[req.id].status})
    end

    for step <- slice.steps, g2.steps[step.id] != before.steps[step.id] do
      after_step = g2.steps[step.id]
      node = after_step.node

      Ash.update!(step, %{
        status: after_step.status,
        node_digest: node && node.digest,
        node_scheme: node && scheme(node)
      })
    end

    for row <- Map.get(slice, :written, []) ++ slice.nodes do
      key = node_key(row)
      after_node = g2.nodes[key]
      current = to_gnode(row)

      if after_node != nil and after_node != current do
        Ash.update!(row, node_attrs(after_node))
      end
    end

    :ok
  end

  defp node_attrs(n) do
    %{
      status: n.status,
      attempts: n.attempts,
      result_digest: n.result_hash && n.result_hash.digest,
      result_scheme: n.result_hash && scheme(n.result_hash),
      reproducible: n.reproducible,
      tier: n.tier,
      remat_in_flight: n.remat_in_flight,
      remat_attempts: n.remat_attempts
    }
  end

  # Locked reads -------------------------------------------------------------------

  defp request_exists?(id),
    do: Ash.read_one!(Request |> Ash.Query.filter(id == ^id)) != nil

  defp lock_request!(id) do
    case Request
         |> Ash.Query.filter(id == ^id)
         |> Ash.Query.lock(:for_update)
         |> Ash.read_one!() do
      nil -> Repo.rollback(:unknown_request)
      req -> req
    end
  end

  defp lock_steps_on_node(%Id{digest: d}) do
    Step
    |> Ash.Query.filter(node_digest == ^d and status == :running)
    |> Ash.Query.lock(:for_update)
    |> Ash.read!()
  end

  defp lock_node!(%Id{digest: d}) do
    case lock_node_by_digest(d) do
      nil -> Repo.rollback(:unknown_node)
      node -> node
    end
  end

  defp lock_node_by_digest(d) do
    Node |> Ash.Query.filter(calc_digest == ^d) |> Ash.Query.lock(:for_update) |> Ash.read_one!()
  end

  defp scheme(%Id{scheme: s}), do: Atom.to_string(s)

  defp scheme_atom(text) do
    Enum.find(Id.schemes(), &(Atom.to_string(&1) == text)) ||
      raise ArgumentError, "unknown hash scheme in ledger: #{inspect(text)}"
  end
end
