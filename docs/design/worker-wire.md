# Worker wire protocol (version 1)

Normative. Governs the messages between the Elixir control plane and the Julia
`VeridianWorker` process (increment 4, D-096). The Elixir side is
`Veridian.Worker.Wire` (codec), `Veridian.Worker.Port` (one process per worker)
and `Veridian.Worker.PortTransport`; the Julia side is the `VeridianWorker`
package. No Allium spec or Quint model changes with this document: the wire is
an implementation of rules that already exist in specs 07, 07b and 07d, and the
ordering it relies on is the one `models/compute/bundled_dispatch.qnt` assumes
(`docs/design/spec-and-model-policy.md`, section 1).

## 1. Framing

- Transport: stdin and stdout of the worker process, opened by Elixir with
  `Port.open({:spawn_executable, julia}, [:binary, {:packet, 4}, :exit_status,
  :use_stdio, args, env])`.
- Launch arguments: `--startup-file=no --history-file=no --color=no
  --project=<package> bin/worker.jl`, with the thread count in
  `JULIA_NUM_THREADS` (`threads`, Worker.Config). Before the package loads,
  `bin/worker.jl` sets PR_SET_PDEATHSIG to SIGKILL on itself (section 6), so a
  model that spins cannot outlive its parent.
- Each frame is a 4-byte big-endian unsigned length followed by that many bytes.
- A frame body is exactly one UTF-8 JSON object. No trailing bytes, no
  newline-delimited JSON, no framing inside the body.
- Maximum frame body: 1 MiB (1,048,576 bytes), in both directions. An oversize
  frame is a protocol error (section 4).
- Every message has `"v": 1` and a `"type"` string. Field names are lower
  snake case. Unknown extra fields are a protocol error (fields are closed).
- Integers are JSON numbers without fraction or exponent. `work_item` is 0 to
  2^53-1 (section 1.1).
- Timestamps: ISO 8601 UTC with exactly six fractional digits,
  `YYYY-MM-DDTHH:MM:SS.ffffffZ` (D-015: microseconds), exactly 27 bytes.

Frame-level EOF: EOF on the worker's stdin means "no more bundles"; the worker
exits 0. EOF in the middle of a frame on either side is a protocol error.

### 1.1 Conventions

- A work item id is an identity, not a count. The Dispatcher assigns it once and
  never reuses it. The first id is 0, and the valid range is 0 to 2^53-1
  (section 2.1). Zero is an ordinary id: it is never "none", and no field uses
  0 to mean "no work item". An absent work item is a missing field or `null`, which
  is refused.
- No ordinal (a rank, sequence number or position) is sent on this wire. The
  messages carry ids and counts only. The order of the jobs in a bundle is the
  order of the `jobs` array: the worker runs them in that order (section 2.2).
- Julia converts an ordinal in exactly one place: the Arrow decoder helper
  (increment B3 of `open-tasks.md`, "0-based ordinals"). Work item ids are not
  converted: Julia carries them unchanged, as read.

## 2. Messages

Direction: C = control plane to worker; W = worker to control plane.

### 2.1 Field bounds (common)

| Field | JSON type | Meaning | Bounds |
|---|---|---|---|
| `v` | integer | protocol version | must be `1` |
| `type` | string | message kind | one of the names below |
| `work_item` | integer | work item id assigned by the Dispatcher; never reused; the first id is 0 (section 1.1) | 0 to 2^53-1 |
| `calc_id` | string | calc_id Id text | `calc/sha256_v1/<64 hex>`, parsed by `Veridian.Id.parse`; exactly 79 bytes |
| `result_hash` | string | result Id text of the canonical result | `result/sha256_v1/<64 hex>`; exactly 81 bytes |
| `result_id` | string | result Id text of a prerequisite | `result/sha256_v1/<64 hex>`; exactly 81 bytes |
| `code_hash` | string | model code identifier | `model_code/sha256_v1/<64 hex>`; exactly 85 bytes |
| `content_id` | string | content identifier of an input | `content/sha256_v1/<64 hex>`; exactly 82 bytes |
| `as_of` | string | valuation instant, UTC, section 1 | exactly 27 bytes |
| `name` | string | input or prerequisite name | 1 to 128 bytes |
| `ref` | string | file URI of a stored object | 1 to 4096 bytes, scheme `file` |

An identifier field is valid only if it parses under its kind; any other text
is a protocol error.

A field that exceeds its bound is a malformed message (section 4). The sender
must truncate `reason` and `log_excerpt` itself (UTF-8 safe) so that they never
exceed their bounds.

### 2.2 `bundle` (C to W)

Sends jobs to an idle worker. Jobs run in array order, one after another.

| Field | Type | Meaning | Bounds |
|---|---|---|---|
| `jobs` | array of job | the bundle | 1 to 1000 objects; the control plane never sends more than its configured `bundle_size` (D-044, starts at 50) |

Job object:

| Field | Type | Meaning | Bounds |
|---|---|---|---|
| `work_item` | integer | work item of this job | common bounds |
| `purpose` | string | `"computation"` or `"recomputation"` | enum |
| `calc_id` | string | calc_id of the node | common bounds |
| `model` | string | code identifier of the model to run | `code_hash` bounds |
| `as_of` | string | valuation instant | `as_of` bounds |
| `inputs` | array of input | resolved input versions | 0 to 4096 (aggregation nodes, D-039; the 1 MiB frame bounds the total) |
| `prerequisites` | array of prerequisite | results of prerequisite nodes | 0 to 4096 (same) |

Input object: `name` (name bounds), `content_id` (content_id bounds), `ref`
(ref bounds).

Prerequisite object: `name`, `result_id` (result_id bounds), `ref`.

The job recipe (`model`, `as_of`, `inputs`, `prerequisites`) is the `spec`
held in the work item payload (section 7).

### 2.3 `stop` (C to W)

| Field | Type | Meaning | Bounds |
|---|---|---|---|
| `reason` | string | why the worker is asked to stop; for logs only, the worker's behaviour does not depend on it | 1 to 128 bytes |

Values sent today: `recycled`, `start timeout`, `timeout`, `send failed`,
and exit reasons.

On `stop` the worker finishes nothing new: it exits 0 between bundles. A
`stop` that arrives during a job is read after the job's current message (the
worker is single-threaded for job execution). A hung worker never reads `stop`;
the transport kills it (grace 0 for timeouts, 5 s otherwise).

### 2.4 `ready` (W to C)

Must be the first frame the worker writes.

| Field | Type | Meaning | Bounds |
|---|---|---|---|
| `build` | string | build identifier of the VeridianWorker package | 1 to 128 bytes; must equal the control plane's expected build |
| `julia` | string | Julia version | 1 to 32 bytes |
| `threads` | integer | Julia threads available | 1 to 1024 |
| `models` | array of string | code identifiers registered with the worker | 0 to 4096 items, each `code_hash` bounds |
| `reduction_order` | string | version of the fixed reduction order the worker runs jobs with (D-030); additive (D-104), so a worker that does not send it is still accepted, and the control plane records it as unknown. This worker sends `sequential-v1`: jobs run one after another and the worker splits no reduction across threads (not checked inside a model, D-105) | 1 to 32 bytes; optional |

### 2.5 `started` (W to C)

| Field | Type | Meaning | Bounds |
|---|---|---|---|
| `work_item` | integer | the job now running | common bounds |

Written before the inputs are loaded, so a job that crashes while loading
inputs is known to have started.

### 2.6 `succeeded` (W to C)

Written only after the result file is complete on disk (section 5).

| Field | Type | Meaning | Bounds |
|---|---|---|---|
| `work_item` | integer | the job that finished | common bounds |
| `result_ref` | string | file URI of the result file | `ref` bounds |
| `result_hash` | string | result Id text of the canonical result | `result_hash` bounds |
| `compute_us` | integer | model run time in microseconds, measured by the worker | 0 to 2^53-1 |

### 2.7 `rejected` (W to C)

The model could not produce a result, and the failure is deterministic (section 6).

| Field | Type | Meaning | Bounds |
|---|---|---|---|
| `work_item` | integer | the job rejected | common bounds |
| `reason` | string | short human reason, UTF-8 | at most 1024 bytes |
| `log_excerpt` | string | tail of the worker's log for this job | at most 8192 bytes (spec 02d, per the plan) |

## 3. Examples

One example frame per message, shown pretty-printed. On the wire each is a
compact JSON object with the 4-byte length prefix.

`bundle` (C to W):

```json
{
  "v": 1,
  "type": "bundle",
  "jobs": [
    {
      "work_item": 123,
      "purpose": "computation",
      "calc_id": "calc/sha256_v1/4f1c9a0e7b2d3c5f8a1e6d0b9c4f7a2e5d8b1c3f6a9e0d4b7c2f5a8e1d3b6c90",
      "model": "model_code/sha256_v1/9d2e4b1a7c03f5e86b2a9d1c4e7f0a3b8c5d2e9f1a6b4c7d3e0f8a2b5c9d1e6f",
      "as_of": "2026-11-20T00:00:00.000000Z",
      "inputs": [
        {
          "name": "usd_ois_curve",
          "content_id": "content/sha256_v1/aa01c3f9e7d2b8c45f0a1e9d3b7c6a2f8d4e0c1b9a5f3e7d2c6b8a0f4e1d9c3b",
          "ref": "file:///var/lib/veridian/inputs/content/sha256_v1/aa01c3f9e7d2b8c45f0a1e9d3b7c6a2f8d4e0c1b9a5f3e7d2c6b8a0f4e1d9c3b"
        }
      ],
      "prerequisites": []
    }
  ]
}
```

`stop` (C to W):

```json
{
  "v": 1,
  "type": "stop",
  "reason": "recycled"
}
```

`ready` (W to C):

```json
{
  "v": 1,
  "type": "ready",
  "build": "veridian-worker-0.1.0+b41",
  "julia": "1.11.2",
  "threads": 4,
  "models": [
    "model_code/sha256_v1/9d2e4b1a7c03f5e86b2a9d1c4e7f0a3b8c5d2e9f1a6b4c7d3e0f8a2b5c9d1e6f",
    "model_code/sha256_v1/77b0e2f4a1c93d5e8b6f0c2a4d7e1b9f3a5c8e0d6f2b4a7c9e1d3f5b0a8c6e2d"
  ]
}
```

`started` (W to C):

```json
{
  "v": 1,
  "type": "started",
  "work_item": 123
}
```

`succeeded` (W to C):

```json
{
  "v": 1,
  "type": "succeeded",
  "work_item": 123,
  "result_ref": "file:///var/lib/veridian/results/sha256_v1/0c7e51a2d9f4b6e83a1c5d7f9b2e4a6c8f0d1b3e5a7c9e2d4b6f8a0c1e3d5b7f",
  "result_hash": "result/sha256_v1/0c7e51a2d9f4b6e83a1c5d7f9b2e4a6c8f0d1b3e5a7c9e2d4b6f8a0c1e3d5b7f",
  "compute_us": 1840
}
```

`rejected` (W to C):

```json
{
  "v": 1,
  "type": "rejected",
  "work_item": 124,
  "reason": "unknown model model_code/sha256_v1/1a2b3c4d5e6f7a8b9c0d1e2f3a4b5c6d7e8f9a0b1c2d3e4f5a6b7c8d9e0f1a2b",
  "log_excerpt": "ERROR: no model registered for code identifier model_code/sha256_v1/1a2b3c4d5e6f7a8b9c0d1e2f3a4b5c6d7e8f9a0b1c2d3e4f5a6b7c8d9e0f1a2b\n"
}
```

## 4. Errors

| Condition | Detected by | Action | Reported to Dispatcher |
|---|---|---|---|
| `v` other than 1 on any frame, from either side | control plane | kill the worker | `worker_exited(server, worker, "protocol version")` |
| A second `ready` (after `ready`) | control plane | protocol error: kill the worker | `worker_exited(..., "protocol error")` |
| Unknown `type` after `ready` | control plane | log, raise an alert, drop the frame, no reply; the stream stays trusted | none |
| Unknown `type` before `ready` (first frame is not `ready`) | control plane | protocol error | `worker_exited(..., "protocol error")` |
| Malformed JSON, unknown field, field out of bounds, or frame over 1 MiB, from either side | both | the stream is untrusted: worker exits 3; control plane kills the worker | `worker_exited(..., "protocol error")` |
| Exit status seen after a terminal event was already reported | Port process | ignored | none |
| Worker killed by SIGKILL because its parent died (PR_SET_PDEATHSIG, section 6) | none: the Port belongs to the dead parent, and a SIGKILL writes no exit status | none | none; no exit status 71 exists |
| Exit status n (no stop sent, no error seen) | Port `exit_status` | stop the Port process | `worker_exited(..., "exit n")` |
| Exit status 70 (crash, see section 6) | Port `exit_status` | as above | `worker_exited(..., "exit 70")`: a crash. Per D-095 and 07d `WorkerDies`, every work item the worker held or had reported without commit is charged. Each is requeued while attempts remain, otherwise its node fails. Whether only the running work item should be charged is open question (a). |
| Exit 0 without a `stop` sent | Port `exit_status` | an unexpected exit is a crash (as exit 70) | `worker_exited(..., "exit 0")` |
| No `ready` within `worker_start_timeout` (2 minutes, 07-julia-workers.allium:268) | Port timer | kill the worker | `worker_exited(..., "start timeout")` (07 `WorkerFailsToStart`) |
| `ready` with a `build` other than the expected one | control plane | kill the worker | `worker_exited(..., "build mismatch")` |
| Dead port on send | PortTransport | returns `{:error, :closed}` to the Dispatcher | the Dispatcher handles it as a send failure (D-095) |
| Send call does not answer within 5 s | PortTransport | returns `{:error, :timeout}` to the Dispatcher | a send failure (D-095): the worker is stopped, nothing is charged, the work items stay queued |

The `reason` strings are the ones the Dispatcher's `worker_exited/3` receives.
Protocol errors are never retried on the same stream: the worker is gone.

The Port process reports exactly one `worker_exited` per worker, for its first
terminal event; later exit statuses are ignored. After a `stop`, the exit is
still reported once; the Dispatcher ignores it for a stopped worker.

## 5. Result files and the write-before-report rule

- Location: `$VERIDIAN_RESULT_DIR/<scheme>/<64 hex>.arrow`, the scheme and digest
  of `result_hash` (for example `sha256_v1/0c7e....arrow`). The scheme directory keeps
  files of different schemes apart.
- Content: an Arrow file in layout `veridian_arrow_v1` (`julia/VeridianResults`,
  D-108). The hash is over the canonical bytes of the value, not over the file:
  a file is valid when the value read from it has that `result_id`. Files written
  before D-108 hold canonical bytes, have no suffix and are not read.
- Procedure: write to a temporary file in the same directory, flush, read it back
  and check its `result_id`, rename to the final name. A file already there is
  kept only if it reads as that `result_id`. The final name is content-addressed: writing the same result
  twice is idempotent.
- Order: the file is complete and renamed before `succeeded` is written. A
  worker that dies before `succeeded` leaves at most a temporary file, which
  is never referenced.
- A write failure (I/O error, full disk, read-back mismatch) is not a rejection:
  exit 70 (section 6). A value Arrow cannot hold exactly (for example money beyond
  decimal128) is a rejection.
- A prerequisite file is read and its `result_id` checked before the model gets
  the value. Missing, unreadable or mismatching: exit 70, since the calculation
  is not at fault (D-108).

## 6. Rejections, crashes and the job outcome

- Any exception thrown by a model function is a `rejected` for that work item,
  including an unregistered `model` code identifier. Rejections are
  deterministic: a fixed model gets a new code hash and so a new calc_id
  (D-096; open question (g)).
- An input that loads but cannot be decoded or validated is a `rejected`
  (invalid inputs, 02b rule ComputationRejects).
- `OutOfMemoryError`, `InterruptException`, and `SystemError` or `IOError` while
  loading inputs or writing the result: the worker exits 70 without a
  `rejected`. This is a crash: every work item it held or had reported without
  commit is charged, as in section 4. Only I/O failures while loading or
  writing are crashes.
- Parent death (D-099): on Linux, `bin/worker.jl` calls
  `prctl(PR_SET_PDEATHSIG, SIGKILL)` before the package loads, and an unsuccessful
  call is a loud error. The kernel then kills the worker with SIGKILL when its
  parent dies, also while a model spins without yielding. A SIGKILL writes no exit
  status, and the parent that owned the Port is gone, so nothing reports it; there
  is no exit status 71 and no polling. A polling watchdog was built first and
  replaced after review (polling latency, the wrong exception rethrown, a possible
  deadlock on GC).
- Limits: (a) Linux only; elsewhere a worker outlives a dead parent until its
  stdin ends. (b) If the parent dies before the call runs, PDEATHSIG never fires;
  the end of stdin (exit 0) covers that, and only while no model is running. (c) A
  production system-call filter (D-030) must allow `prctl`.
- Models run inline on the main thread, as before the watchdog: a spinning model
  is ended by the kernel signal, not by the worker itself.
- After a `rejected` or `succeeded`, the worker takes the next job of the
  bundle; the bundle ends after its last job, and the worker waits for the next
  frame.

## 7. Job recipe in the work item payload

- `enqueue` takes `{calc_id, priority, spec}`, where `spec` is
  `%{model, as_of, inputs, prerequisites}` (the `bundle` job fields above).
- `enqueue` answers `{:invalid_spec, reason}` for an item whose spec fails
  `Veridian.Worker.Wire.validate_spec/1` (the same checks as the bundle encoding).
  That item is refused before the calculation store is called: it is not dispatched and its
  node is untouched.
- The spec is stored in the work item payload, in memory, in increment 4. It is
  persisted by increment 3b (`dispatched_at`, attempt log) or by Oban in
  increment 6. `requeue_work_item` keeps the payload.
- Current code: `Veridian.Dispatcher.enqueue/2` takes `[{calc_id, priority}]`
  (`control_plane/lib/veridian/dispatcher.ex:118-119`); the 3-tuple form is
  increment 4 work package 4. `Veridian.Dispatch.enqueue/7` already takes a
  `payload` argument (`control_plane/lib/veridian/dispatch.ex:139`).

## 8. Stdout and stderr

- stdout is the wire only. At startup the worker keeps the stdout handle as
  `wire`, then calls `redirect_stdout(stderr)`. Any `print` from a model goes to
  stderr (test model `test:print` checks this).
- stderr is never merged into stdout and never parsed. The Port launches the
  worker through `sh -c 'f=$1; shift; exec "$@" 2>>"$f"' sh <logfile> <exe>
  <args...>` (`Veridian.Worker.Port`). The shell appends stderr to the log file,
  then execs the worker, so the OS pid is the worker's: `os_pid`, `kill` and the
  parent-death signal (section 6) are unchanged. Arguments are passed
  positionally and never interpolated into the script.
- Log file: `<log_dir>/<name>.stderr.log`, with `Veridian.Worker.StderrLog.path/2`.
  The worker reference is inspected and reduced to `[A-Za-z0-9_-]`, with a 12-hex
  digest of the inspected text appended, so the name stays in `log_dir` and two
  references never share a file. `log_dir` is `VERIDIAN_WORKER_LOG_DIR` (required
  outside test, as `result_dir`). It is prepared at host start
  (`Veridian.Worker.LogDir`): created with mode 0700 when missing; refused, with a
  logged error and no host start, when it is a symlink, not a directory, not owned by
  the user running the host, or not writable. The sweep keeps the newest 100
  `*.stderr.log` regular files and deletes the rest; symlinks are never counted,
  deleted or followed. The test default is per user under the system temp directory.
- Size: the host's memory watch (`Veridian.Host.MemoryWatch`, every
  `memory_sample_interval_ms`, 1 s by default) cuts a file over `stderr_max_bytes`
  (16 MiB) to its last `stderr_keep_bytes` (8 KiB). The file keeps its inode and the
  shell's append mode, so the worker's later writes land at the new end. Bytes the
  worker writes during the cut itself may be lost (best effort).
- Julia buffers stderr when it is a file, so the worker flushes its log before
  each `succeeded` and `rejected` frame (`Loop.jl`). A job's output is therefore
  in the tail once the job is reported. Output of a job that is killed while it
  runs may be lost with the buffer.
- `log_tail` is the last 8192 bytes of the file (`StderrLog.tail/2`): valid UTF-8,
  a partial first line and a partial character dropped, invalid bytes replaced by
  U+FFFD. It is `nil` when the file is missing or empty.
- At a terminal event the Port logs the tail with the worker's reference. The one
  exception is a clean recycle (a `stop` with reason `recycled`, then exit 0): the
  file is removed and nothing is logged. Any other end keeps the file.
- The attempt log (increment 3b) keeps it in `log_excerpt`. For a rejection the
  Port sends the Dispatcher the frame's own `log_excerpt` (else the tail is
  used); before it reports an exit it sends the tail, since it stops right after.

## 9. Ordering guarantee

- One stream per worker: one Port per worker, and frames are delivered to the
  control plane in the order the worker wrote them.
- One forwarding process: the Port GenServer of that worker is the only process
  that reads its frames, decodes them, and forwards them. Frames of one worker
  are therefore forwarded in order.
- `register_worker`, `worker_ready`, `report_started`, `report_success`,
  `report_rejection` and `worker_exited` are casts into the Dispatcher. The
  Port process never calls the Dispatcher. A refused registration or ready is
  logged by the Dispatcher, since a cast has no reply.
- The Dispatcher calls the Port process: `send_bundle` (5 s) and `stop`. A send
  call that does not answer in 5 s is `{:error, :timeout}`, a send failure
  (section 4).
- No cycle: every call goes from the Dispatcher to the Port process, and the Port
  process only casts, so the call graph has no cycle and no deadlock.
- The order of one worker's messages is the order of the Dispatcher's events
  for that worker, which the model's calculation store commit depends on (D-095; 07
  `OrderedReports`, 07-julia-workers.allium:117; D-094).

## 10. Mapping to the Dispatcher and to the specs

| Message or event | Elixir call | Spec rule |
|---|---|---|
| worker spawned | `Dispatcher.register_worker(server, worker, build)` (cast) | 07 `WorkerStarts` (07-julia-workers.allium:303) |
| `ready` | `Dispatcher.worker_ready(server, worker)` (cast) | 07 `WorkerReady` (`07-julia-workers.allium:320`), 07d `JobChannel` `WorkerReady` (`07d-job-dispatch.allium:328`) |
| `started` | `Dispatcher.report_started(server, worker, work_item)` (cast) | 07d `WorkerReportsStarted` (`07d-job-dispatch.allium:97`, `:329`) |
| `succeeded` | `report_success(server, worker, work_item, result_ref, Id.parse!(result_hash))` (cast) | 07d `WorkerReportsSuccess` (`07d-job-dispatch.allium:114`, `:330`) |
| `rejected` | `Dispatcher.report_rejection(server, worker, work_item, reason)` (cast) | 07d `WorkerReportsRejection` (`07d-job-dispatch.allium:134`, `:331`) |
| start timeout | `Dispatcher.worker_exited(server, worker, "start timeout")` (cast) | 07 `WorkerFailsToStart` (`07-julia-workers.allium:326`) |
| kill after stop or timeout | `PortTransport.stop_worker` (`stop` frame, then `kill -KILL`) | 07b `StoppedWorkerKilled` (`07b-compute-hosts.allium:56`) |
| any other exit or protocol error | `Dispatcher.worker_exited(server, worker, reason)` (cast) | 07d (worker loss charges held work items; D-095) |
| any terminal event except a clean recycle | `Logger.error` with the stderr tail (`Port.log_tail/1`) | 07 `log_tail(worker)` (`07-julia-workers.allium:379`); not persisted before 3b |
| heartbeat loss | `Dispatcher.worker_lost(server, worker)` (cast) | deferred to increment 5 (no frame in increment 4) |

Spec rule references were checked by search in `specs/`; the bodies of
`WorkerFailsToStart` and `StoppedWorkerKilled` were not read in full for this
document.

## 11. Deferred to increment 5

- Host supervisor that spawns and replaces workers (done in increment 5).
- Per-host heartbeat and `worker_lost` frames from the host side (done in
  increment 5).
- Memory-limit kills: done in increment 5 (D-102, section 8 and the memory watch);
  cgroup limits wait for increment 6.
- Restart recovery of work items (open question (b) in `open-tasks.md`).

## 12. Version policy

- The current version is `v` = 1.
- A change of any field (name, type, meaning or bounds) is a new version. A
  new version is a new protocol number in `v`, a new decision entry, and both
  sides upgrade together in one release. A version mismatch at `ready` is
  refused (section 4), never negotiated.
- The `v` field is checked before any other field is interpreted.
- Rename R3 (D-123) renamed the key `ticket` to `work_item` in the four frames
  without a new version: no worker is deployed, and an old worker is refused
  loudly (an unknown or missing key is `invalid_job` or a worker exit), never
  misread.
