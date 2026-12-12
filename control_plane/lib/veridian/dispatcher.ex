defmodule Veridian.Dispatcher do
  @moduledoc """
  The job dispatcher as a process (specs 07, 07d; D-094). It owns one
  `Veridian.Dispatch` state and works with the calculation store, a transport to the workers
  and a clock. The state machine does the decisions; this module does the effects.

  ## Events

    * `register_worker/3` and `worker_ready/2`: a worker starts, then becomes idle.
    * `enqueue/2`: computations are dispatched in the calculation store, then queued as work items.
      A first dispatch with no room is held back (kept in `held_back`, in memory,
      lost on restart) and dispatched when an assignment frees room.
    * `assign/2`: an idle worker takes a bundle of work items.
    * `report_started/3`: the worker has started a work item. The start timer is
      replaced by a compute timer for that work item.
    * `report_success/5` and `report_rejection/4`: a work item is reported. When the
      worker holds no assigned work item any more, its bundle is committed.
    * `worker_exited/3` and `worker_lost/2`: the worker is gone. The attributed
      (the running work item; for an exit with nothing started, the work item due next)
      is counted and requeued, or failed at its last attempt. The other held
      work items are requeued with no count. A loss with nothing started counts
      nobody and makes no calculation store call.
    * `{:dispatch_timer, :start, worker, token}`: a busy worker has started nothing
      in time (WorkerStartTimesOut). The attributed work item is counted, the worker is stopped.
    * `{:dispatch_timer, :compute, worker, token, work_item_id}`: the running work item is
      past its compute timeout (ComputationTimeoutKillsWorker). The attributed work_item
      is counted, the worker is stopped.
    * `{:retry, key, token}`: a calculation store event that failed is run again.

  In `:auto` mode every idle worker is offered work after `worker_ready/2`, after
  `enqueue/2`, and after a commit or a timeout requeues work items. In `:manual` mode
  nothing is offered without a call. Reports and their commit run in both modes.

  ## Order of operations

  An event computes its new state from the current state, writes the calculation store, and
  only then adopts the new state. Then it sends or stops the worker, and last it
  arms or cancels the worker's timer. A bundle is sent before its start timer is
  armed. A calculation store failure changes nothing: the event is retried later against the
  then current state, with exponential backoff, and `:alert` is called from the
  `alert_after`-th failure of that event.

  A report is adopted at once, without the calculation store. If a started work item is still
  assigned, its compute timer is kept. Else, if the worker still holds an assigned
  work item, the start timer is armed for the next one. Otherwise the timer is
  cancelled and the bundle is committed, in one calculation store transaction. A commit
  that fails leaves the reported bundle in place; it is retried under the key
  `{:commit, worker}`.

  A requeued work item keeps the calculation node, priority, purpose and payload of the work item it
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

  ## Fencing keys (D-104)

  Every work item carries its calculation node's fencing key, and every calculation store write carries the
  work item's key (`Veridian.Dispatcher.Fence`). A new computation's key is drawn
  from the calculation store before its dispatch write; a recomputation or a recovered work_item
  uses the key the calculation store keeps for the calculation node. A crash write carries the work item's
  key and the next work item's key, drawn before the write. A database timeout can
  come after a write that committed, so a failed write is retried with the same
  keys: the calculation store answers `{:replayed, :requeue}` or `{:replayed, :settled}` and
  the dispatcher acts as the lost reply would have said, with no attempt counted again.
  A `{:stale, _}` answer is discarded; a stale commit stops its worker (reason
  `"stale work item"`), and the dispatcher follows the calculation store (07d
  WorkItemFollowsCalcStore): a calculation node still computing gets a work item with its current
  key unless one is open. A failure to draw keys is a calculation store failure: nothing is
  written and the event is retried. A work item with no key (a calculation node recovered from
  before D-104) is written unkeyed, as before, and has no fence.

  ## Attempt log (D-104; `Veridian.Dispatcher.Attempts`)

  An assigned bundle opens an attempt for each keyed work item, after the bundle is
  sent, in one calculation store call. A keyed commit or crash closes it, with the reason and
  the log tail of each rejected or crashed calculation node (`details:`). The details are
  captured on the write's first attempt and kept if it fails, so its retry sends
  the same ones. The log is for inspection only: a failing open or log tail is
  alerted and changes no dispatch decision.

  ## Recovery after a restart (open question b)

  The state (queued and assigned work items, held-back items, retries, armed timers)
  dies with the process; the calculation store keeps its calculation nodes. With `recover: true` the
  dispatcher reads `Veridian.CalcStore.recovery_set/0` before it handles any message
  (`handle_continue/2`). Each computing calculation node is queued again as a computation
  work item, and each calculation node with a recomputation in flight as a recomputation work item,
  both with `retry: true`: no calculation store write, no attempt counted, capacity not
  applied. Each takes the key the calculation store keeps for it (one `lookup/1` per calculation node). The payload and the priority of each come from `recipe`
  (`(calc_id, purpose) -> {:ok, spec, priority} | :error`, `:error` by default; the
  calculation store keeps no priority, so the recipe restores it). A `:error` answer holds the
  calculation node in `needs_recipe`; any other answer holds it too and is alerted as
  `{:bad_recipe, calc_id, answer}`. A later `enqueue/2` that brings its spec queues
  it as a retry.
  A calculation store failure during recovery crashes the process, so the supervisor restarts
  it (`Veridian.Worker.Group`).

  Work item ids are 0-based. `next_id` is the id the next work item gets. With
  `recover: true` it starts at the wall clock in milliseconds times 1000, so ids of
  a new process are meant to be above those of the old one (assumed, not checked;
  see `init/1`); the value stays below 2^53, the wire's bound. With `recover: false`
  the first work item gets id 0, as the tests expect.

  ## Not covered yet

  Starting this process in the supervision tree (`Veridian.Worker.Group` is the
  unit that does it; the application does not start it yet).
  """

  use GenServer
  require Logger

  alias Veridian.{Clock, Dispatch, CalcStore}
  alias Veridian.Dispatcher.{HostLoss, Transport}

  @type key ::
          {:start_timeout, term()}
          | {:compute_timeout, term()}
          | {:commit, term()}
          | {:exit, term()}
          | {:release, :held_back}
          | {:dispatch, {:enqueue, integer()}}
          | {:follow, {:work_item, term()}}

  defstruct [
    :core,
    :clock,
    :transport,
    :calc_store,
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
    # The id the next work item gets (0-based; Dispatcher.Enqueue.queue_work_item/6 hands it out).
    next_id: 0,
    next_token: 0,
    # Items refused for capacity, in arrival order: %{calc_id, priority, spec}.
    held_back: [],
    # Recovered calculation nodes with no recipe yet: calc_id => purpose.
    needs_recipe: %{},
    # Their keys, as the calculation store keeps them (nil for a calculation node from before D-104).
    recovered_keys: %{},
    # First-dispatch keys whose write has no answer yet: calc_id => key (D-104).
    dispatch_keys: %{},
    # The release recorded on attempts (the `:release` option; there is no release intake yet, D-105).
    release: "no-release-system",
    # Each worker's handshake (julia, threads, reduction_order), from its ready frame.
    environments: %{},
    # The details of keyed writes that failed, kept for their retry (D-104).
    attempt_details: %{},
    # Log text sent by the workers' Ports, by `{worker, calc_node | :exit}`, until used.
    logs: %{},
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

  @doc "The pid of worker `worker`, sent by its Port before it registers. A cast (WP1)."
  def note_worker_pid(server, worker, pid), do: GenServer.cast(server, {:worker_pid, worker, pid})

  @doc """
  The worker has started and is ready for a bundle. `handshake` is what its `ready`
  frame reported, `%{julia: String.t(), threads: pos_integer(), reduction_order:
  String.t() | nil}`, or nil when it reported nothing. A cast: a refusal is logged
  here. The handshake is the RunEnvironment of the worker's attempts (D-104).
  """
  def worker_ready(server, worker, handshake \\ nil),
    do: GenServer.cast(server, {:worker_ready, worker, handshake})

  @doc """
  Enqueues `[{calc_id, priority}]` or `[{calc_id, priority, spec}]`, where `spec`
  is the job recipe kept as the work item payload. Answers one item per calculation node, in order:
  `:ok` (dispatched and queued), `:held_back` (no room: kept until an assignment
  frees room), `{:retrying, reason}` (the calculation store write failed and may or may not
  have committed: the dispatcher retries it, so the calculation node is taken on),
  `{:skipped, reason}` (the calculation store refused it) or `{:invalid_spec, reason}`.
  `{:error, {:not_accepted, reason}}` for the whole call: nothing was written or
  kept, so the caller must enqueue again (D-105).
  """
  def enqueue(server, items), do: GenServer.call(server, {:enqueue, items})

  @doc "Lets idle worker `worker` take a bundle now."
  def assign(server, worker), do: GenServer.call(server, {:assign, worker})

  @doc "Worker `worker` has started work item `work_item_id`."
  def report_started(server, worker, work_item_id),
    do: GenServer.cast(server, {:report_started, worker, work_item_id})

  @doc "Worker `worker` reports a result for work item `work_item_id`."
  def report_success(server, worker, work_item_id, result_ref, result_hash),
    do: GenServer.cast(server, {:report_success, worker, work_item_id, result_ref, result_hash})

  @doc "Worker `worker` reports a rejection of work item `work_item_id`."
  def report_rejection(server, worker, work_item_id, reason),
    do: GenServer.cast(server, {:report_rejection, worker, work_item_id, reason})

  @doc "Log text for the attempt log: `:exit` before the worker's exit, or a work item id before its rejection."
  def worker_log(server, worker, scope, text),
    do: GenServer.cast(server, {:worker_log, worker, scope, text})

  @doc "The worker process `worker` exited. One work item is counted (see the moduledoc); the others are requeued."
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

  @doc "The state, the armed timers and the calculation store failure counts."
  def snapshot(server), do: GenServer.call(server, :snapshot)

  # Server ----------------------------------------------------------------------

  @impl true
  def init(opts) do
    core =
      Dispatch.new(Keyword.take(opts, [:bundle_size, :work_queue_capacity, :max_jobs_per_worker]))

    recover? = Keyword.get(opts, :recover, false)

    s = %__MODULE__{
      core: core,
      clock: Keyword.get(opts, :clock, Clock.system()),
      transport: Keyword.fetch!(opts, :transport),
      calc_store: Keyword.get(opts, :calc_store, CalcStore),
      mode: Keyword.get(opts, :mode, :auto),
      start_timeout_ms: Keyword.get(opts, :start_timeout_ms, 60_000),
      compute_timeout_ms: Keyword.get(opts, :compute_timeout_ms, 600_000),
      retry_backoff_ms: Keyword.get(opts, :retry_backoff_ms, 1_000),
      retry_backoff_max_ms: Keyword.get(opts, :retry_backoff_max_ms, 30_000),
      alert_after: Keyword.get(opts, :alert_after, 3),
      release: Keyword.get(opts, :release, "no-release-system"),
      lost_host_retention_ms: Keyword.get(opts, :lost_host_retention_ms, 3_600_000),
      alert: Keyword.get(opts, :alert, &default_alert/1),
      on_settled: Keyword.get(opts, :on_settled, fn _event -> :ok end),
      validate_spec: Keyword.get(opts, :validate_spec, fn _spec -> :ok end),
      recipe: Keyword.get(opts, :recipe, fn _calc_id, _purpose -> :error end),
      # A recovered dispatcher starts its ids at the wall clock in ms * 1000. Ids of an
      # earlier dispatcher stay below that when it handed out fewer than 1000 ids per
      # millisecond and the clock did not step back (assumed, not checked).
      next_id: if(recover?, do: System.os_time(:millisecond) * 1000, else: 0)
    }

    if recover?, do: {:ok, s, {:continue, :recover}}, else: {:ok, s}
  end

  # Recovery (see the moduledoc). Runs before any message is handled, so no worker
  # is taken on before the recovered calculation nodes are queued. A calculation store failure raises: the
  # process crashes and its supervisor starts it again.
  @impl true
  def handle_continue(:recover, s) do
    case Veridian.Dispatcher.Failures.calc_store_call(s, :recovery_set, []) do
      %{computing: computing, recomputing: recomputing} ->
        s = Veridian.Dispatcher.Starts.recovered(s)

        s =
          Enum.reduce(
            computing,
            s,
            &Veridian.Dispatcher.Enqueue.recover_calc_node(&2, &1, :computation)
          )

        s =
          Enum.reduce(
            recomputing,
            s,
            &Veridian.Dispatcher.Enqueue.recover_calc_node(&2, &1, :recomputation)
          )

        {:noreply, s}

      other ->
        raise "dispatcher recovery: recovery_set/0 answered #{inspect(other)}"
    end
  end

  @impl true
  def handle_call({:enqueue, items}, _from, s) do
    case Veridian.Dispatcher.Enqueue.enqueue_items(s, items) do
      {:ok, answers, s} -> {:reply, {:ok, answers}, Veridian.Dispatcher.Work.offer_work(s)}
      {:error, reason, s} -> {:reply, {:error, reason}, s}
    end
  end

  def handle_call({:assign, worker}, _from, s) do
    {reply, s} = Veridian.Dispatcher.Work.assign_worker(s, worker)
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
  def handle_cast({:worker_pid, worker, pid}, s) do
    :ok = Transport.note_worker(s.transport, worker, pid)
    {:noreply, s}
  end

  def handle_cast({:register_worker, worker, build, host}, s) do
    if HostLoss.lost?(s.host_loss, host) do
      # The host was lost before this worker registered: it never takes work.
      Logger.warning("dispatcher: register_worker #{inspect(worker)} refused: host lost")
      {:noreply, Veridian.Dispatcher.Failures.stop_worker_or_alert(s, worker, "host lost")}
    else
      Veridian.Dispatcher.Enqueue.register(s, worker, build, host)
    end
  end

  def handle_cast({:worker_ready, worker, handshake}, s) do
    case Dispatch.worker_ready(s.core, worker) do
      {:ok, core} ->
        environments =
          if handshake, do: Map.put(s.environments, worker, handshake), else: s.environments

        s = %{s | core: core, environments: environments}
        {:noreply, Veridian.Dispatcher.Work.offer_work(s)}

      {:error, reason} ->
        Logger.error("dispatcher: worker_ready #{inspect(worker)} refused: #{inspect(reason)}")
        {:noreply, s}
    end
  end

  def handle_cast({:report_started, worker, work_item_id}, s),
    do: {:noreply, Veridian.Dispatcher.Work.report_started_event(s, worker, work_item_id)}

  def handle_cast({:report_success, worker, work_item_id, ref, hash}, s) do
    reply = Dispatch.report_success(s.core, worker, work_item_id, ref, hash)
    s = Veridian.Dispatcher.Starts.reported(s, work_item_id, reply)
    {:noreply, Veridian.Dispatcher.Work.report_event(s, worker, reply)}
  end

  def handle_cast({:report_rejection, worker, work_item_id, reason}, s) do
    reply = Dispatch.report_rejection(s.core, worker, work_item_id, reason)
    s = Veridian.Dispatcher.Starts.reported(s, work_item_id, reply)
    s = Veridian.Dispatcher.Attempts.rejected_unkeyed(s, worker, work_item_id, reply)
    {:noreply, Veridian.Dispatcher.Work.report_event(s, worker, reply)}
  end

  def handle_cast({:worker_exited, worker, reason}, s) do
    Logger.warning(
      "dispatcher: worker #{inspect(worker)} exited: #{Veridian.Dispatcher.Failures.reason_text(reason)}"
    )

    {:noreply, Veridian.Dispatcher.Failures.exit_event(s, worker, reason, :exit)}
  end

  def handle_cast({:worker_log, worker, scope, text}, s),
    do: {:noreply, Veridian.Dispatcher.Attempts.keep_log(s, worker, scope, text)}

  def handle_cast({:worker_lost, worker}, s) do
    Logger.warning("dispatcher: worker #{inspect(worker)} lost")
    {:noreply, Veridian.Dispatcher.Failures.exit_event(s, worker, "lost", :lost)}
  end

  def handle_cast({:workers_lost, host, refs, reason}, s) do
    Logger.warning("dispatcher: host #{inspect(host)} lost (#{reason}); workers #{inspect(refs)}")
    now = Clock.now_ms(s.clock)
    {hl, own} = HostLoss.declare_lost(s.host_loss, host, now)
    s = %{s | host_loss: HostLoss.prune(hl, now, s.lost_host_retention_ms)}
    refs = Enum.uniq(refs ++ own)

    s =
      Enum.reduce(
        refs,
        s,
        &Veridian.Dispatcher.Failures.exit_one(&2, &1, reason, :lost, fn acc -> acc end)
      )

    {:noreply, Veridian.Dispatcher.Work.offer_work(s)}
  end

  @impl true
  def handle_info({:dispatch_timer, :start, worker, token}, s),
    do: {:noreply, fire(s, :start, worker, token, nil)}

  def handle_info({:dispatch_timer, :compute, worker, token, work_item_id}, s),
    do: {:noreply, fire(s, :compute, worker, token, work_item_id)}

  def handle_info({:retry, key, token}, s) do
    case s.retries do
      %{^key => {^token, arg}} ->
        s = %{s | retries: Map.delete(s.retries, key)}
        {:noreply, Veridian.Dispatcher.Failures.retry_event(s, key, arg)}

      _ ->
        {:noreply, s}
    end
  end

  def handle_info(_message, s), do: {:noreply, s}

  # Timers ----------------------------------------------------------------------

  # A timer message fires its event only when its token is the one stored for the
  # worker, and of the same kind.
  defp fire(s, kind, worker, token, work_item_id) do
    case s.armed do
      %{^worker => %{kind: ^kind, token: ^token}} -> timer_event(s, kind, worker, work_item_id)
      _ -> s
    end
  end

  defp timer_event(s, :start, worker, nil) do
    s = %{s | armed: Map.delete(s.armed, worker)}
    Veridian.Dispatcher.Failures.start_timeout_event(s, worker, nil)
  end

  defp timer_event(s, :compute, worker, work_item_id),
    do: Veridian.Dispatcher.Failures.compute_timeout_event(s, worker, {work_item_id, nil})

  # At most one timer per worker: arming again cancels the earlier one.
  @doc false
  def arm(s, kind, worker, ms, work_item_id \\ nil) do
    s = Veridian.Dispatcher.Failures.forget_timeouts(s, worker)
    token = s.next_token + 1
    s = disarm(s, worker)
    ref = Clock.send_after(s.clock, self(), timer_message(kind, worker, token, work_item_id), ms)

    %{
      s
      | next_token: token,
        armed: Map.put(s.armed, worker, %{kind: kind, token: token, ref: ref})
    }
  end

  defp timer_message(:start, worker, token, nil), do: {:dispatch_timer, :start, worker, token}

  defp timer_message(:compute, worker, token, work_item_id),
    do: {:dispatch_timer, :compute, worker, token, work_item_id}

  # Cancels the worker's armed timer, if any.
  @doc false
  def disarm(s, worker) do
    case Map.pop(s.armed, worker) do
      {nil, _} ->
        s

      {%{ref: ref}, armed} ->
        Clock.cancel(s.clock, ref)
        %{s | armed: armed}
    end
  end

  # Helpers ---------------------------------------------------------------------

  @doc false
  def adopt(s, core), do: %{s | core: core}

  defp default_alert(event), do: Logger.error("dispatcher alert: #{inspect(event)}")
end
