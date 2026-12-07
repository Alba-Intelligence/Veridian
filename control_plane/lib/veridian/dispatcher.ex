defmodule Veridian.Dispatcher do
  @moduledoc """
  The job dispatcher as a process (specs 07, 07d; D-094). It owns one
  `Veridian.Dispatch` state and works with the ledger, a transport to the workers
  and a clock. The state machine does the decisions; this module does the effects.

  ## Events

    * `register_worker/3` and `worker_ready/2`: a worker starts, then becomes idle.
    * `enqueue/2`: computations are dispatched in the ledger, then queued as tickets.
      A first dispatch with no room is held back (kept in `held_back`, in memory,
      lost on restart) and dispatched when an assignment frees room.
    * `assign/2`: an idle worker takes a bundle of tickets.
    * `report_started/3`: the worker has started a ticket. The start timer is
      replaced by a compute timer for that ticket.
    * `report_success/5` and `report_rejection/4`: a ticket is reported. When the
      worker holds no assigned ticket any more, its bundle is committed.
    * `worker_exited/3` and `worker_lost/2`: the worker is gone. The culprit
      (the running ticket; for an exit with nothing started, the ticket due next)
      is charged and requeued, or failed at its last attempt. The other held
      tickets are requeued with no charge. A loss with nothing started charges
      nobody and makes no ledger call.
    * `{:dispatch_timer, :start, worker, token}`: a busy worker has started nothing
      in time (WorkerStartTimesOut). The culprit is charged, the worker is stopped.
    * `{:dispatch_timer, :compute, worker, token, ticket_id}`: the running ticket is
      past its compute timeout (ComputationTimeoutKillsWorker). The culprit is
      charged, the worker is stopped.
    * `{:retry, key, token}`: a ledger event that failed is run again.

  In `:auto` mode every idle worker is offered work after `worker_ready/2`, after
  `enqueue/2`, and after a commit or a timeout requeues tickets. In `:manual` mode
  nothing is offered without a call. Reports and their commit run in both modes.

  ## Order of operations

  An event computes its new state from the current state, writes the ledger, and
  only then adopts the new state. Then it sends or stops the worker, and last it
  arms or cancels the worker's timer. A bundle is sent before its start timer is
  armed. A ledger failure changes nothing: the event is retried later against the
  then current state, with exponential backoff, and `:alert` is called from the
  `alert_after`-th failure of that event.

  A report is adopted at once, without the ledger. If a started ticket is still
  assigned, its compute timer is kept. Else, if the worker still holds an assigned
  ticket, the start timer is armed for the next one. Otherwise the timer is
  cancelled and the bundle is committed, in one ledger transaction. A commit
  that fails leaves the reported bundle in place; it is retried under the key
  `{:commit, worker}`.

  A requeued ticket keeps the node, priority, purpose and payload of the ticket it
  replaces, and gets a new id from the counter. `:on_settled` is called with
  `{calc_id, :settled}` for each settled answer, after the state is adopted.

  Every timer carries a token. A timer message acts only when its token is the one
  stored for that worker, so a stale message does nothing.

  A timer or a retry of a worker is superseded by a newer timer of that worker, or
  by a report from it: a failed timeout's retry finds nothing to do then.

  A worker that is recycled (`max_jobs_per_worker` reached) is stopped with reason
  `"recycled"` after its commit. That stop is required: a stopped worker process
  must be killed by its supervisor. A stop the transport refuses is logged and
  alerted as `{:stop_worker_failed, worker, result}`; the state stands.

  Known gap: if a database timeout comes after a commit or a crash that really
  succeeded, the retry can charge the same node twice. This is accepted until the
  attempt log (package 3b) makes the writes idempotent.

  ## Recovery after a restart (open question b)

  The state (queued and assigned tickets, held-back items, retries, armed timers)
  dies with the process; the ledger keeps its nodes. With `recover: true` the
  dispatcher reads `Veridian.Ledger.recovery_set/0` before it handles any message
  (`handle_continue/2`). Each computing node is queued again as a computation
  ticket, and each node with a recomputation in flight as a recomputation ticket,
  both with `retry: true`: no ledger write, no attempt counted, capacity not
  applied. The payload and the priority of each come from `recipe`
  (`(calc_id, purpose) -> {:ok, spec, priority} | :error`, `:error` by default; the
  ledger keeps no priority, so the recipe restores it). A `:error` answer holds the
  node in `needs_recipe`; any other answer holds it too and is alerted as
  `{:bad_recipe, calc_id, answer}`. A later `enqueue/2` that brings its spec queues
  it as a retry.
  A ledger failure during recovery crashes the process, so the supervisor restarts
  it (`Veridian.Worker.Group`).

  Ticket ids: with `recover: true` the counter starts at the wall clock in
  milliseconds times 1000, so ids of a new process are above those of the old one
  (below 2^53, as the worker wire carries them as numbers). With `recover: false`
  the counter starts at 0, as the tests expect.

  ## Not covered yet

  Starting this process in the supervision tree (`Veridian.Worker.Group` is the
  unit that does it; the application does not start it yet).
  """

  use GenServer
  require Logger

  alias Veridian.{Clock, Dispatch, Ledger}
  alias Veridian.Dispatcher.{HostLoss, Transport}

  @type key ::
          {:start_timeout, term()}
          | {:compute_timeout, term()}
          | {:commit, term()}
          | {:exit, term()}
          | {:release, :held_back}

  defstruct [
    :core,
    :clock,
    :transport,
    :ledger,
    :mode,
    :start_timeout_ms,
    :compute_timeout_ms,
    :retry_backoff_ms,
    :retry_backoff_max_ms,
    :alert_after,
    :alert,
    :on_settled,
    :validate_spec,
    :recipe,
    next_id: 0,
    next_token: 0,
    # Items refused for capacity, in arrival order: %{calc_id, priority, spec}.
    held_back: [],
    # Recovered nodes with no recipe yet: calc_id => purpose.
    needs_recipe: %{},
    armed: %{},
    failures: %{},
    retries: %{},
    host_loss: %HostLoss{},
    lost_host_retention_ms: 3_600_000
  ]

  # API -------------------------------------------------------------------------

  @doc "Starts the dispatcher. See the moduledoc for the options; `:transport` is required."
  def start_link(opts) do
    {name, opts} = Keyword.pop(opts, :name)
    GenServer.start_link(__MODULE__, opts, if(name, do: [name: name], else: []))
  end

  @doc """
  A worker process has started with the build `build`, on host `host_id` (nil when
  the worker has no host). A cast: the Port never waits for the Dispatcher. A
  refused registration is logged here. A worker of a lost host is refused and
  stopped (see `workers_lost/4`).
  """
  def register_worker(server, worker, build, host_id \\ nil),
    do: GenServer.cast(server, {:register_worker, worker, build, host_id})

  @doc """
  The worker has started and is ready for a bundle. A cast: a refusal is logged
  here.
  """
  def worker_ready(server, worker), do: GenServer.cast(server, {:worker_ready, worker})

  @doc """
  Enqueues `[{calc_id, priority}]` or `[{calc_id, priority, spec}]`, where `spec`
  is the job recipe kept as the ticket payload. Answers one item per node, in order:
  `:ok` (dispatched and queued), `:held_back` (no room: kept until an assignment
  frees room), `{:skipped, reason}` (the ledger refused it) or `{:invalid_spec, reason}`.
  """
  def enqueue(server, items), do: GenServer.call(server, {:enqueue, items})

  @doc "Lets idle worker `worker` take a bundle now."
  def assign(server, worker), do: GenServer.call(server, {:assign, worker})

  @doc "Worker `worker` has started ticket `ticket_id`."
  def report_started(server, worker, ticket_id),
    do: GenServer.cast(server, {:report_started, worker, ticket_id})

  @doc "Worker `worker` reports a result for ticket `ticket_id`."
  def report_success(server, worker, ticket_id, result_ref, result_hash),
    do: GenServer.cast(server, {:report_success, worker, ticket_id, result_ref, result_hash})

  @doc "Worker `worker` reports a rejection of ticket `ticket_id`."
  def report_rejection(server, worker, ticket_id, reason),
    do: GenServer.cast(server, {:report_rejection, worker, ticket_id, reason})

  @doc "The worker process `worker` exited. One ticket is charged (see the moduledoc); the others are requeued."
  def worker_exited(server, worker, reason),
    do: GenServer.cast(server, {:worker_exited, worker, reason})

  @doc "Worker `worker` is lost (its heartbeat timed out). As `worker_exited/3`."
  def worker_lost(server, worker), do: GenServer.cast(server, {:worker_lost, worker})

  @doc """
  Host `host_id` is lost (spec HostLost). Its workers are lost together: the
  workers `refs` named, and every worker this dispatcher registered from the host.
  Each is handled as `worker_lost/2`, then work is offered once. The host id is
  remembered, so a worker of it that registers later is refused.
  """
  def workers_lost(server, host_id, refs, reason),
    do: GenServer.cast(server, {:workers_lost, host_id, refs, reason})

  @doc "The state, the armed timers and the ledger failure counts."
  def snapshot(server), do: GenServer.call(server, :snapshot)

  # Server ----------------------------------------------------------------------

  @impl true
  def init(opts) do
    core = Dispatch.new(Keyword.take(opts, [:bundle_size, :queue_capacity, :max_jobs_per_worker]))
    recover? = Keyword.get(opts, :recover, false)

    s = %__MODULE__{
      core: core,
      clock: Keyword.get(opts, :clock, Clock.system()),
      transport: Keyword.fetch!(opts, :transport),
      ledger: Keyword.get(opts, :ledger, Ledger),
      mode: Keyword.get(opts, :mode, :auto),
      start_timeout_ms: Keyword.get(opts, :start_timeout_ms, 60_000),
      compute_timeout_ms: Keyword.get(opts, :compute_timeout_ms, 600_000),
      retry_backoff_ms: Keyword.get(opts, :retry_backoff_ms, 1_000),
      retry_backoff_max_ms: Keyword.get(opts, :retry_backoff_max_ms, 30_000),
      alert_after: Keyword.get(opts, :alert_after, 3),
      lost_host_retention_ms: Keyword.get(opts, :lost_host_retention_ms, 3_600_000),
      alert: Keyword.get(opts, :alert, &default_alert/1),
      on_settled: Keyword.get(opts, :on_settled, fn _event -> :ok end),
      validate_spec: Keyword.get(opts, :validate_spec, fn _spec -> :ok end),
      recipe: Keyword.get(opts, :recipe, fn _calc_id, _purpose -> :error end),
      next_id: if(recover?, do: System.os_time(:millisecond) * 1000, else: 0)
    }

    if recover?, do: {:ok, s, {:continue, :recover}}, else: {:ok, s}
  end

  # Recovery (see the moduledoc). Runs before any message is handled, so no worker
  # is taken on before the recovered nodes are queued. A ledger failure raises: the
  # process crashes and its supervisor starts it again.
  @impl true
  def handle_continue(:recover, s) do
    case ledger_call(s, :recovery_set, []) do
      %{computing: computing, recomputing: recomputing} ->
        s = Enum.reduce(computing, s, &recover_node(&2, &1, :computation))
        s = Enum.reduce(recomputing, s, &recover_node(&2, &1, :recomputation))
        {:noreply, s}

      other ->
        raise "dispatcher recovery: recovery_set/0 answered #{inspect(other)}"
    end
  end

  @impl true
  def handle_call({:enqueue, items}, _from, s) do
    case enqueue_items(s, items) do
      {:ok, answers, s} -> {:reply, {:ok, answers}, offer_work(s)}
      {:error, _} = error -> {:reply, error, s}
    end
  end

  def handle_call({:assign, worker}, _from, s) do
    {reply, s} = assign_worker(s, worker)
    {:reply, reply, s}
  end

  def handle_call(:snapshot, _from, s) do
    armed = Map.new(s.armed, fn {w, a} -> {w, %{kind: a.kind, token: a.token}} end)

    {:reply,
     %{
       core: s.core,
       armed: armed,
       failures: s.failures,
       held_back: s.held_back,
       needs_recipe: s.needs_recipe,
       retries: s.retries
     }, s}
  end

  @impl true
  def handle_cast({:register_worker, worker, build, host}, s) do
    if HostLoss.lost?(s.host_loss, host) do
      # The host was lost before this worker registered: it never takes work.
      Logger.warning("dispatcher: register_worker #{inspect(worker)} refused: host lost")
      {:noreply, stop_worker_or_alert(s, worker, "host lost")}
    else
      register(s, worker, build, host)
    end
  end

  def handle_cast({:worker_ready, worker}, s) do
    case Dispatch.worker_ready(s.core, worker) do
      {:ok, core} ->
        {:noreply, offer_work(%{s | core: core})}

      {:error, reason} ->
        Logger.error("dispatcher: worker_ready #{inspect(worker)} refused: #{inspect(reason)}")
        {:noreply, s}
    end
  end

  def handle_cast({:report_started, worker, ticket_id}, s),
    do: {:noreply, report_started_event(s, worker, ticket_id)}

  def handle_cast({:report_success, worker, ticket_id, ref, hash}, s),
    do:
      {:noreply,
       report_event(s, worker, Dispatch.report_success(s.core, worker, ticket_id, ref, hash))}

  def handle_cast({:report_rejection, worker, ticket_id, reason}, s),
    do:
      {:noreply,
       report_event(s, worker, Dispatch.report_rejection(s.core, worker, ticket_id, reason))}

  def handle_cast({:worker_exited, worker, reason}, s) do
    Logger.warning("dispatcher: worker #{inspect(worker)} exited: #{reason_text(reason)}")
    {:noreply, exit_event(s, worker, reason, :exit)}
  end

  def handle_cast({:worker_lost, worker}, s) do
    Logger.warning("dispatcher: worker #{inspect(worker)} lost")
    {:noreply, exit_event(s, worker, "lost", :lost)}
  end

  def handle_cast({:workers_lost, host, refs, reason}, s) do
    Logger.warning("dispatcher: host #{inspect(host)} lost (#{reason}); workers #{inspect(refs)}")
    now = Clock.now_ms(s.clock)
    {hl, own} = HostLoss.declare_lost(s.host_loss, host, now)
    s = %{s | host_loss: HostLoss.prune(hl, now, s.lost_host_retention_ms)}
    refs = Enum.uniq(refs ++ own)
    s = Enum.reduce(refs, s, &exit_one(&2, &1, reason, :lost, fn acc -> acc end))
    {:noreply, offer_work(s)}
  end

  @impl true
  def handle_info({:dispatch_timer, :start, worker, token}, s),
    do: {:noreply, fire(s, :start, worker, token, nil)}

  def handle_info({:dispatch_timer, :compute, worker, token, ticket_id}, s),
    do: {:noreply, fire(s, :compute, worker, token, ticket_id)}

  def handle_info({:retry, key, token}, s) do
    case s.retries do
      %{^key => {^token, arg}} ->
        s = %{s | retries: Map.delete(s.retries, key)}
        {:noreply, retry_event(s, key, arg)}

      _ ->
        {:noreply, s}
    end
  end

  def handle_info(_message, s), do: {:noreply, s}

  # Enqueue ---------------------------------------------------------------------

  # A worker registers on a host that is not lost: it is tracked under its host.
  defp register(s, worker, build, host) do
    case Dispatch.worker_started(s.core, worker, build) do
      {:ok, core} ->
        {:noreply, %{s | core: core, host_loss: HostLoss.track(s.host_loss, worker, host)}}

      {:error, reason} ->
        Logger.error("dispatcher: register_worker #{inspect(worker)} refused: #{inspect(reason)}")
        {:noreply, s}
    end
  end

  # Dispatches the items that have room in the ledger (one call), then queues the
  # ones it dispatched. Items without room are held back and never reach the
  # ledger. A fresh item takes no room while an older item is held back.
  defp enqueue_items(s, items) do
    items = Enum.map(items, &normalize_item/1)
    # Recovered nodes with a spec now are queued first: the ledger has them already.
    {pre, s} = Enum.map_reduce(items, s, &attach_recovered/2)
    rest = for {item, nil} <- Enum.zip(items, pre), do: item

    room = if s.held_back == [], do: free_room(s.core), else: 0
    plan = plan_items(s, rest, room)
    now = for {:take, item} <- plan, do: item
    ids = Enum.map(now, &elem(&1, 0))

    case dispatch_each(s, ids) do
      {:ok, answers} when is_list(answers) and length(answers) == length(ids) ->
        {out, s} = queue_plan(plan, answers, s)
        {:ok, merge_answers(pre, out), s}

      {:error, _} = error ->
        error

      other ->
        {:error, {:unexpected, other}}
    end
  end

  # An item for a recovered node that has no recipe yet takes its spec here, and is
  # queued as a retry: the ledger already has the node computing, so no ledger call.
  # `nil` marks an item that goes on to the ledger.
  defp attach_recovered({calc, priority, spec}, s) when spec != nil do
    case Map.fetch(s.needs_recipe, calc) do
      {:ok, purpose} ->
        case s.validate_spec.(spec) do
          :ok ->
            s = %{s | needs_recipe: Map.delete(s.needs_recipe, calc)}
            {:ok, queue_ticket(s, calc, priority, purpose, spec, retry: true)}

          {:error, reason} ->
            {{:invalid_spec, reason}, s}
        end

      :error ->
        {nil, s}
    end
  end

  defp attach_recovered(_item, s), do: {nil, s}

  defp merge_answers([], []), do: []
  defp merge_answers([nil | pre], [answer | out]), do: [answer | merge_answers(pre, out)]
  defp merge_answers([answer | pre], out), do: [answer | merge_answers(pre, out)]

  # Recovery: a node the ledger has in flight is queued again with its recipe, at no
  # charge. Without a usable recipe it waits in `needs_recipe`.
  defp recover_node(s, calc, purpose) do
    case s.recipe.(calc, purpose) do
      {:ok, spec, priority} when spec != nil and is_integer(priority) ->
        recover_with(s, calc, purpose, spec, priority)

      :error ->
        hold_for_recipe(s, calc, purpose)

      other ->
        s
        |> hold_for_recipe(calc, purpose)
        |> alert_event({:bad_recipe, calc, other})
    end
  end

  defp recover_with(s, calc, purpose, spec, priority) do
    case s.validate_spec.(spec) do
      :ok ->
        queue_ticket(s, calc, priority, purpose, spec, retry: true)

      {:error, reason} ->
        s
        |> hold_for_recipe(calc, purpose)
        |> alert_event({:invalid_recipe, calc, reason})
    end
  end

  defp hold_for_recipe(s, calc, purpose),
    do: %{s | needs_recipe: Map.put(s.needs_recipe, calc, purpose)}

  # `{calc_id, priority}` has no spec; `{calc_id, priority, spec}` keeps the spec
  # as the ticket payload, the job recipe the worker runs (worker-wire.md, 7).
  defp normalize_item({calc, priority}), do: {calc, priority, nil}
  defp normalize_item({calc, priority, spec}), do: {calc, priority, spec}

  # Walks the items in order, before the ledger is called. A refused spec is
  # answered `{:invalid_spec, reason}` and takes no place; an accepted item takes a
  # place while there is room, else it is held back.
  defp plan_items(s, items, room) do
    {plan, _left} =
      Enum.map_reduce(items, room, fn {_calc, _priority, spec} = item, left ->
        case s.validate_spec.(spec) do
          :ok when left > 0 -> {{:take, item}, left - 1}
          :ok -> {{:hold, item}, left}
          {:error, reason} -> {{:invalid, reason}, left}
        end
      end)

    plan
  end

  # Queues the taken items the ledger dispatched, and answers every item in order.
  defp queue_plan(plan, answers, s) do
    {out, {s, []}} =
      Enum.map_reduce(plan, {s, answers}, fn
        {:take, {calc, priority, spec}}, {acc, [answer | rest]} ->
          acc =
            if answer == :ok,
              do: queue_ticket(acc, calc, priority, :computation, spec, []),
              else: acc

          {answer, {acc, rest}}

        {:hold, {calc, priority, spec}}, {acc, rest} ->
          {:held_back, {hold(acc, calc, priority, spec), rest}}

        {:invalid, reason}, st ->
          {{:invalid_spec, reason}, st}
      end)

    {out, s}
  end

  defp dispatch_each(_s, []), do: {:ok, []}
  defp dispatch_each(s, ids), do: ledger_call(s, :dispatch_each, [ids])

  # An item refused for capacity waits in `held_back`, behind the older ones.
  defp hold(s, calc, priority, spec),
    do: %{s | held_back: s.held_back ++ [%{calc_id: calc, priority: priority, spec: spec}]}

  # Room that an assignment frees dispatches held-back items: the highest priority
  # first, then the oldest (HeldBackNodeDispatched). The ledger is called before a
  # ticket is queued, as for a fresh item. A refused write keeps them held and is
  # retried; a retry that finds no room or nothing held is dropped.
  defp release_held(s) do
    key = {:release, :held_back}
    room = free_room(s.core)

    if s.held_back == [] or room == 0 do
      forget(s, key)
    else
      {taken, _rest} = s.held_back |> Enum.sort_by(&(-&1.priority)) |> Enum.split(room)
      ids = Enum.map(taken, & &1.calc_id)

      case dispatch_each(s, ids) do
        {:ok, answers} when is_list(answers) and length(answers) == length(ids) ->
          s = %{s | held_back: s.held_back -- taken} |> forget(key)
          taken |> Enum.zip(answers) |> Enum.reduce(s, &release_one/2)

        _failed ->
          ledger_failed(s, key, nil)
      end
    end
  end

  defp release_one({entry, :ok}, s),
    do: queue_ticket(s, entry.calc_id, entry.priority, :computation, entry.spec, [])

  defp release_one({entry, {:skipped, reason}}, s),
    do: alert_event(s, {:ledger_refused, entry.calc_id, reason})

  defp release_one({entry, answer}, s),
    do: alert_event(s, {:ledger_refused, entry.calc_id, answer})

  # The one place where tickets get their ids. Requeued tickets come through here
  # too, with `retry: true`.
  defp queue_ticket(s, calc, priority, purpose, payload, opts) do
    id = s.next_id + 1
    {:ok, core} = Dispatch.enqueue(s.core, id, calc, purpose, priority, payload, opts)
    %{s | core: core, next_id: id}
  end

  defp requeue_ticket(s, t) do
    queue_ticket(s, t.node, t.priority, t.purpose, t.payload, retry: true)
  end

  defp queued_count(core), do: Enum.count(core.tickets, fn {_, t} -> t.phase == :queued end)

  defp free_room(core), do: max(core.queue_capacity - queued_count(core), 0)

  # Assign ----------------------------------------------------------------------

  defp assign_worker(s, worker) do
    case Dispatch.take_bundle(s.core, worker) do
      {:ok, taken, ids} ->
        case Transport.send_bundle(s.transport, worker, build_jobs(taken, ids)) do
          :ok ->
            s = arm(%{s | core: taken}, :start, worker, s.start_timeout_ms)
            {{:ok, ids}, release_held(s)}

          {:error, reason} ->
            {{:error, reason}, send_failed(s, worker)}
        end

      {:error, reason} ->
        {{:error, reason}, s}
    end
  end

  # The bundle never reached the worker: the old state is kept, the worker is
  # stopped, and nothing is charged (it held nothing in the old state).
  defp send_failed(s, worker) do
    {:ok, core, _charged} = Dispatch.worker_gone(s.core, worker, "send failed", :lost)
    s = %{s | core: core}
    stop_worker_or_alert(s, worker, "send failed")
  end

  defp build_jobs(core, ids) do
    Enum.map(ids, fn id ->
      t = Map.fetch!(core.tickets, id)
      %{ticket_id: id, calc_id: t.node, purpose: t.purpose, payload: t.payload}
    end)
  end

  defp offer_work(%{mode: :manual} = s), do: s

  defp offer_work(s) do
    s.core.workers
    |> Enum.filter(fn {_, wk} -> wk.lifecycle == :idle end)
    |> Enum.map(&elem(&1, 0))
    |> Enum.sort()
    |> Enum.reduce(s, fn worker, acc -> elem(assign_worker(acc, worker), 1) end)
  end

  # Reports ---------------------------------------------------------------------

  # The worker has started ticket `ticket_id`: the start timer gives way to the
  # compute timer of that ticket.
  defp report_started_event(s, worker, ticket_id) do
    case Dispatch.report_started(s.core, worker, ticket_id) do
      {:ok, core} -> s |> adopt(core) |> arm(:compute, worker, s.compute_timeout_ms, ticket_id)
      {:ignored, _} -> s
    end
  end

  # A result or a rejection is adopted at once; the ledger waits for the commit.
  defp report_event(s, worker, {:ok, core}) do
    s = adopt(s, core)
    # Only progress on the running ticket supersedes a failed timeout of it.
    s = if running_ticket?(s.core, worker), do: s, else: forget_timeouts(s, worker)
    after_report(s, worker)
  end

  defp report_event(s, _worker, {:ignored, _core}), do: s

  # A started ticket that is still assigned keeps its compute timer. Otherwise the
  # start timer waits for the next ticket, or the bundle is committed.
  defp after_report(s, worker) do
    cond do
      running_ticket?(s.core, worker) ->
        s

      Dispatch.next_to_start(s.core, worker) != nil ->
        arm(s, :start, worker, s.start_timeout_ms)

      true ->
        s = disarm(s, worker)
        if Dispatch.ready_to_commit?(s.core, worker), do: commit(s, worker), else: s
    end
  end

  defp running_ticket?(core, worker) do
    Enum.any?(core.tickets, fn {_id, t} ->
      t.worker == worker and t.phase == :assigned and t.started
    end)
  end

  # Commit -----------------------------------------------------------------------

  defp commit_event(s, worker) do
    key = {:commit, worker}

    if Dispatch.ready_to_commit?(s.core, worker),
      do: commit(s, worker),
      else: forget(s, key)
  end

  # The bundle's outcomes go to the ledger in one transaction. The state is
  # adopted only after the ledger has answered, so a failed write changes nothing.
  defp commit(s, worker) do
    case Dispatch.commit_bundle(s.core, worker) do
      {:ok, core, tickets} ->
        items = Enum.map(tickets, &commit_item/1)

        case ledger_call(s, :commit_bundle, [items, [requeue: true]]) do
          {:ok, answers} when is_list(answers) and length(answers) == length(tickets) ->
            s
            |> forget({:commit, worker})
            |> disarm(worker)
            |> adopt(core)
            |> stop_if_recycled(worker)
            |> apply_answers(Enum.zip(tickets, answers))
            |> offer_work()

          _failed ->
            ledger_failed(s, {:commit, worker}, nil)
        end

      {:error, _} ->
        s
    end
  end

  defp commit_item(%{purpose: :computation, outcome: :succeeded} = t),
    do: {:succeeded, t.node, t.result_hash}

  defp commit_item(%{purpose: :computation, outcome: :rejected} = t), do: {:rejected, t.node}

  defp commit_item(%{purpose: :recomputation, outcome: :succeeded} = t),
    do: {:recomputed, t.node, t.result_hash}

  defp commit_item(%{purpose: :recomputation, outcome: :rejected} = t),
    do: {:recomputation_rejected, t.node}

  defp stop_if_recycled(s, worker) do
    case s.core.workers do
      %{^worker => %{lifecycle: :stopped, stop_reason: reason}} ->
        stop_worker_or_alert(s, worker, reason)

      _ ->
        s
    end
  end

  # Charged items -----------------------------------------------------------------

  # The ledger item that charges a lost ticket: its node, by its purpose.
  defp charge_item(%{purpose: purpose, node: node}), do: {purpose, node}

  # Answers ----------------------------------------------------------------------

  # Applies the ledger's answer to each ticket of a finished event. A requeue is a
  # new ticket; a settled node is reported to `:on_settled`; a skipped item is
  # alerted and never requeued.
  defp apply_answers(s, pairs), do: Enum.reduce(pairs, s, &answer_one/2)

  defp answer_one({t, :requeue}, s), do: requeue_ticket(s, t)

  defp answer_one({t, :settled}, s) do
    s.on_settled.({t.node, :settled})
    s
  end

  defp answer_one({t, {:skipped, reason}}, s),
    do: alert_event(s, {:ledger_refused, t.node, reason})

  # Timeouts --------------------------------------------------------------------

  # Runs the start timeout of `worker` against the current state. The ledger is
  # written before the state is adopted; a failed write changes nothing and is
  # retried.
  defp start_timeout_event(s, worker) do
    key = {:start_timeout, worker}

    case Dispatch.start_timeout(s.core, worker) do
      {:error, _} ->
        forget(s, key)

      {:ok, core, culprit, _requeued} ->
        case ledger_call(s, :crash_bundle, [[charge_item(culprit)], [requeue: true]]) do
          {:ok, [answer]} ->
            s |> forget(key) |> stop_culprit(worker, core, culprit, answer, "start timeout")

          _failed ->
            ledger_failed(s, key, nil)
        end
    end
  end

  # Runs the compute timeout of ticket `ticket_id` of `worker`. A ticket that is
  # not the worker's running ticket is refused: the timer does nothing.
  defp compute_timeout_event(s, worker, ticket_id) do
    key = {:compute_timeout, worker}

    case Dispatch.compute_timeout(s.core, worker, ticket_id) do
      {:error, _} ->
        forget(s, key)

      {:ok, core, culprit, _requeued} ->
        s = disarm(s, worker)

        case ledger_call(s, :crash_bundle, [[charge_item(culprit)], [requeue: true]]) do
          {:ok, [answer]} ->
            s |> forget(key) |> stop_culprit(worker, core, culprit, answer, "timeout")

          _failed ->
            ledger_failed(s, key, ticket_id)
        end
    end
  end

  # The culprit's answer is applied and the worker is stopped; the bystanders were
  # requeued by the core, without a ledger call.
  defp stop_culprit(s, worker, core, culprit, answer, reason) do
    s = %{s | core: core}
    s = stop_worker_or_alert(s, worker, reason)

    s
    |> apply_answers([{culprit, answer}])
    |> offer_work()
  end

  # Exit ------------------------------------------------------------------------

  # The worker is gone. The core charges the culprit only (`mode`: :exit or :lost,
  # D-094) and requeues the other held tickets in place, uncharged. The charged
  # ticket is written in one ledger call, then requeued or failed. With nothing
  # charged there is no ledger call. An unknown or stopped worker is ignored.
  defp exit_event(s, worker, reason, mode),
    do: exit_one(s, worker, reason, mode, &offer_work/1)

  # `then_fun` runs on the new state after a successful charge (offer, or nothing).
  defp exit_one(s, worker, reason, mode, then_fun) do
    key = {:exit, worker}
    s = %{s | host_loss: HostLoss.untrack(s.host_loss, worker)}

    case Dispatch.worker_gone(s.core, worker, reason_text(reason), mode) do
      {:error, _} ->
        # A pending charge of this worker stays: its retry runs alone.
        if Map.has_key?(s.retries, key), do: s, else: forget(s, key)

      {:ok, core, charged} ->
        # Stopped at once, whether or not the charge is written: its reports are
        # refused and it takes no work. Only the charge is retried, with what it held.
        s =
          s
          |> forget_worker(worker)
          |> disarm(worker)
          |> adopt(core)
          |> stop_exited(worker, reason)

        s =
          case charge_exit(s, charged) do
            {:ok, answers} -> apply_answers(s, Enum.zip(charged, answers))
            :failed -> s |> park(charged) |> ledger_failed(key, {:charge, charged})
          end

        then_fun.(s)
    end
  end

  # Until its charge is written, a charged node is still computing in the ledger, so
  # its ticket stays: held by the stopped worker, where no report or offer reaches it.
  defp park(s, charged),
    do: %{
      s
      | core: %{s.core | tickets: Map.merge(s.core.tickets, Map.new(charged, &{&1.id, &1}))}
    }

  defp unpark(s, charged),
    do: %{s | core: %{s.core | tickets: Map.drop(s.core.tickets, Enum.map(charged, & &1.id))}}

  defp charge_exit(_s, []), do: {:ok, []}

  defp charge_exit(s, charged) do
    case ledger_call(s, :crash_bundle, [Enum.map(charged, &charge_item/1), [requeue: true]]) do
      {:ok, answers} when is_list(answers) and length(answers) == length(charged) ->
        {:ok, answers}

      _failed ->
        :failed
    end
  end

  defp stop_exited(s, worker, reason), do: stop_worker_or_alert(s, worker, reason_text(reason))

  defp reason_text(reason) when is_binary(reason), do: reason
  defp reason_text(reason), do: inspect(reason)

  # A stop that the transport refuses is logged and alerted; the state is kept, so
  # the ledger changes and the requeues stand. The worker is already :stopped here.
  defp stop_worker_or_alert(s, worker, reason) do
    # A comparison, not a clause: the transport's callback type names only :ok.
    result = Transport.stop_worker(s.transport, worker, reason)

    if result == :ok do
      s
    else
      Logger.error(
        "dispatcher: stop_worker #{inspect(worker)} (#{reason}) answered #{inspect(result)}"
      )

      alert_event(s, {:stop_worker_failed, worker, result})
    end
  end

  # Failure framework -----------------------------------------------------------

  defp retry_event(s, {:start_timeout, worker}, nil), do: start_timeout_event(s, worker)

  defp retry_event(s, {:compute_timeout, worker}, ticket_id),
    do: compute_timeout_event(s, worker, ticket_id)

  defp retry_event(s, {:commit, worker}, nil), do: commit_event(s, worker)
  # A lost worker's charge that failed: the charge alone is written again. The worker
  # is already stopped; its charged tickets are parked until the write succeeds.
  defp retry_event(s, {:exit, _worker} = key, {:charge, charged}) do
    case charge_exit(s, charged) do
      {:ok, answers} ->
        s
        |> forget(key)
        |> unpark(charged)
        |> apply_answers(Enum.zip(charged, answers))
        |> offer_work()

      :failed ->
        ledger_failed(s, key, {:charge, charged})
    end
  end

  defp retry_event(s, {:release, :held_back}, nil), do: release_held(s)

  # Records a failed ledger write under `key`, with `arg` to run it again.
  defp ledger_failed(s, key, arg) do
    count = Map.get(s.failures, key, 0) + 1
    token = s.next_token + 1
    Clock.send_after(s.clock, self(), {:retry, key, token}, backoff(s, count))

    s = %{
      s
      | next_token: token,
        failures: Map.put(s.failures, key, count),
        retries: Map.put(s.retries, key, {token, arg})
    }

    if count >= s.alert_after, do: alert_event(s, {:ledger_failing, key, count}), else: s
  end

  defp forget(s, key) do
    %{s | failures: Map.delete(s.failures, key), retries: Map.delete(s.retries, key)}
  end

  # A failed timeout of a worker that has made progress must not run later: a new
  # report or a new timer supersedes it.
  defp forget_timeouts(s, worker) do
    s |> forget({:start_timeout, worker}) |> forget({:compute_timeout, worker})
  end

  # Once a worker is gone, no failure or retry of any kind stays pending for it.
  defp forget_worker(s, worker) do
    keep = fn {key, _} -> elem(key, 1) != worker end
    %{s | failures: Map.filter(s.failures, keep), retries: Map.filter(s.retries, keep)}
  end

  defp backoff(s, count) do
    min(s.retry_backoff_ms * Integer.pow(2, count - 1), s.retry_backoff_max_ms)
  end

  defp alert_event(s, event) do
    s.alert.(event)
    s
  end

  defp ledger_call(s, fun, args) do
    apply(s.ledger, fun, args)
  rescue
    e -> {:error, {:raised, e}}
  end

  # Timers ----------------------------------------------------------------------

  # A timer message fires its event only when its token is the one stored for the
  # worker, and of the same kind.
  defp fire(s, kind, worker, token, ticket_id) do
    case s.armed do
      %{^worker => %{kind: ^kind, token: ^token}} -> timer_event(s, kind, worker, ticket_id)
      _ -> s
    end
  end

  defp timer_event(s, :start, worker, nil) do
    s = %{s | armed: Map.delete(s.armed, worker)}
    start_timeout_event(s, worker)
  end

  defp timer_event(s, :compute, worker, ticket_id),
    do: compute_timeout_event(s, worker, ticket_id)

  # At most one timer per worker: arming again cancels the earlier one.
  defp arm(s, kind, worker, ms, ticket_id \\ nil) do
    s = forget_timeouts(s, worker)
    token = s.next_token + 1
    s = disarm(s, worker)
    ref = Clock.send_after(s.clock, self(), timer_message(kind, worker, token, ticket_id), ms)

    %{
      s
      | next_token: token,
        armed: Map.put(s.armed, worker, %{kind: kind, token: token, ref: ref})
    }
  end

  defp timer_message(:start, worker, token, nil), do: {:dispatch_timer, :start, worker, token}

  defp timer_message(:compute, worker, token, ticket_id),
    do: {:dispatch_timer, :compute, worker, token, ticket_id}

  # Cancels the worker's armed timer, if any.
  defp disarm(s, worker) do
    case Map.pop(s.armed, worker) do
      {nil, _} ->
        s

      {%{ref: ref}, armed} ->
        Clock.cancel(s.clock, ref)
        %{s | armed: armed}
    end
  end

  # Helpers ---------------------------------------------------------------------

  defp adopt(s, core), do: %{s | core: core}

  defp default_alert(event), do: Logger.error("dispatcher alert: #{inspect(event)}")
end
