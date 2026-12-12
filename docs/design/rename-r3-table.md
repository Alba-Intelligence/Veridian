# Rename R3: "ticket" to "work item", "queue" to "work queue" (D-123, items 2 and 3)

Stage R3 of the five reviewer-facing renames in D-123. Scope: the dispatcher's
unit of queued work for one calculation (the ticket, D-071) and the dispatcher's
queue of such units. Read with `rename-r2-table.md` (the method),
`vocabulary.md` (glossary rows "ticket", "reap"), `vocabulary-handoff.md`
section 4 item 1, and `spec-and-model-policy.md` sections 0 and 0.1.

Evidence: the inventory of 2026-12-13 (1729 lines in 120 files for "ticket", 1016
lines in 103 files for "queue"). No database column, index, constraint, identity,
snapshot or environment variable carries either word, so there is **no
migration** in R3.

## Decisions (owner of the decision: this table, 2026-12-13)

1. **Verbs and the state stay.** `enqueue`, `requeue`, `requeued` and the phase
   `queued` are the standard words of queueing for the owner of this concept (an
   engineer reading a dispatcher); the noun they act on changes: "enqueue a work
   item onto the work queue", "a queued work item". One name per concept still
   holds: the unit is a *work item*, the queue is the *work queue*.
2. **Error and option names follow the noun**: `:queue_full` becomes
   `:work_queue_full`, `queue_capacity` becomes `work_queue_capacity` (a config
   key). `requeue:` options and answers keep their name (verb).
3. **`tix` (Quint, host_supply) becomes `workItems`**: an abbreviation without a
   Vocabulary entry is not allowed (policy 0.1); the full name is used.
4. **Wire**: the JSON key `"ticket"` becomes `"work_item"` in the job, `started`,
   `succeeded` and `rejected` frames, on both sides and in the golden vectors.
   The protocol version stays 1: no worker is deployed, and an old worker is
   refused loudly (unknown or missing key is `invalid_job` / a worker exit), never
   misread. Record in `worker-wire.md`.
5. **Oban queues stay** (`queues: [supply: 1]`, `queue: :supply`): a different
   queue (a job runner's), not the dispatcher's. `spike/` is an experiment and is
   not touched. `docs/design/decisions.md` rows and `docs/dev-log/` are history and
   keep the old words; glossary and audit rows are updated.
6. **The Allium entity `JobTicket` becomes `WorkItem`** (the entity is the work
   item, not a job's ticket; no entity of that name exists).
7. Ticket **ids** stay identities (range 0 to 2^53-1, D-121); `ticket_id` becomes
   `work_item_id`, `NO_TICKET` becomes `NO_WORK_ITEM`.

## Mapping

| Form | Old | New |
|---|---|---|
| Prose, singular / plural | ticket / tickets | work item / work items |
| Prose, capital | Ticket | Work item |
| Prose | the queue (dispatcher) | the work queue |
| Elixir snake | `ticket`, `tickets`, `ticket_id`, `tickets_of`, `start_ticket`, `queued_tickets`, `max_ticket`, `check_ticket`, `ticket_entry`, `ticket_exists`, `ticket_moved?`, `invalid_ticket` ... | `work_item`, `work_items`, `work_item_id`, `work_items_of`, `start_work_item`, `queued_work_items`, `max_work_item`, `check_work_item`, `work_item_entry`, `work_item_exists`, `work_item_moved?`, `invalid_work_item` ... (every `ticket` inside an identifier becomes `work_item`) |
| Elixir atoms | `:ticket`, `:ticket_exists`, `:queue_full` | `:work_item`, `:work_item_exists`, `:work_queue_full` |
| Elixir module attribute | `@max_ticket` | `@max_work_item` |
| Elixir config key and option | `queue_capacity` | `work_queue_capacity` |
| Elixir test module | `Veridian.Test.TicketVectors`, `TicketVectorsTest` | `Veridian.Test.WorkItemVectors`, `WorkItemVectorsTest` |
| Elixir queue identifiers | `queue_plan`, `queue_first`, `queue_current`, `queue_like`, `queue_has_room` | `work_queue_plan`, `work_queue_first`, `work_queue_current`, `work_queue_like`, `work_queue_has_room` |
| Julia | `ticket`, `MAX_TICKET`, `check_ticket` | `work_item`, `MAX_WORK_ITEM`, `check_work_item` |
| Wire (JSON keys, 4 frames) | `"ticket"` | `"work_item"` |
| Julia exception text | `ticket out of bounds` | `work item out of bounds` |
| Quint camel | `ticketsOf`, `ticketCount`, `assignTicket`, `computingHasTicket`, `noTicketOnDeadId`, `oneOpenTicket`, `oneAcceptPerTicket`, `staleTicketResolving` | `workItemsOf`, `workItemCount`, `assignWorkItem`, `computingHasWorkItem`, `noWorkItemOnDeadId`, `oneOpenWorkItem`, `oneAcceptPerWorkItem`, `staleWorkItemResolving` |
| Quint types and constants | `TicketId`, `TICKETS`, `NO_TICKET`, `QUEUE_CAP`, `QUEUE_GUARD` | `WorkItemId`, `WORK_ITEMS`, `NO_WORK_ITEM`, `WORK_QUEUE_CAP`, `WORK_QUEUE_GUARD` |
| Quint variable | `tix` | `workItems` |
| Quint mutant strings | `duplicate_restart_ticket` | `duplicate_restart_work_item` (file `duplicate_restart_work_item.itf.json` regenerated) |
| ITF key read by adapters | `NO_TICKET` | `NO_WORK_ITEM` |
| Allium entity and namespace use | `JobTicket`, `workers/JobTicket` | `WorkItem`, `workers/WorkItem` |
| Allium fields and bindings | `ticket:`, `for ticket in tickets` | `work_item:`, `for work_item in work_items` |
| Allium rules | `QueuedTicketOffered`, `TicketFollowsCalcStore`, `QueueRoomFreed`, `QueueRoomAvailable`, `QueuePressureObserved`, `queue_has_room()` | `QueuedWorkItemOffered`, `WorkItemFollowsCalcStore`, `WorkQueueRoomFreed`, `WorkQueueRoomAvailable`, `WorkQueuePressureObserved`, `work_queue_has_room()` |
| Model `// spec:` tags | the above rule names | renamed on both sides (checked both ways) |
| Nix | `TICKETS` in the universe regex, `ticket` in `ol_names`, mutant and property names | `WORK_ITEMS`, `workItem|wi`, renamed names |
| Files (`git mv`) | `control_plane/test/support/ticket_vectors.ex`; `control_plane/test/veridian/worker/ticket_vectors_test.exs`; `julia/VeridianWorker/test/fixtures/ticket_vectors.json`; `tools/test/fixtures/keywords/ticket.allium` | `work_item_vectors.ex`; `work_item_vectors_test.exs`; `work_item_vectors.json`; `tools/test/fixtures/keywords/work_item.allium` (after checking `tools/spec_diagrams_labels.exs:12`) |
| Docs | `worker-wire.md`, `vocabulary.md` (rows), `vocabulary-audit.md`, `ordinal-conventions.md`, diagrams, `open-tasks.md`, `release/PORTING.md` | prose follows the table; `vocabulary.md` row becomes "work item" with the ticket word shown once as the former name |

## KEEP list (do not rename)

- `enqueue`, `Enqueue`, `EnqueueJob`, `enqueued_at`, `enqueue.ex`, `requeue` in all
  forms (verbs), `queued`, `queued_count`, `queued_calc_nodes`, `queued_ids`
  (state of a work item, see decision 1). Test names containing `Requeue`
  (`exitThenRequeueTest`) keep the verb.
- Oban `queues:` / `queue: :supply` (class ii), the database pool keys `queue_target` and `queue_interval` (`config/test.exs`, Postgrex), `spike/`.
- A governance "ticket" in `specs/risk/30b-limit-exceptions.allium:66` ("committee
  minute, ticket": a record reference, not the dispatcher's unit) and the Slurm
  "grid queue" in `specs/batch/06-batch-scheduling.allium:130`.
- `docs/design/decisions.md` rows and `docs/dev-log/`; `rename-r1-table.md` and
  `rename-r2-table.md` (history of those stages).
- `control_plane/priv/` (no hit; do not touch), `devenv.lock`, `.devenv/`.
- Generated trace files (`control_plane/test/fixtures/traces/**`,
  `control_plane/fixtures/traces/**`): regenerated by `veridian-traces`, never
  hand-edited. The mutant trace file named `duplicate_restart_ticket.itf.json` is
  regenerated under its new name; the old file is removed.
- Where the sense is ambiguous, do not rename; list it in the report with
  file:line and reason.

## Rules applied in this order

1. Wire and ITF keys (both sides together), file names (`git mv`).
2. Pascal identifiers: `Ticket` to `WorkItem`, `JobTicket` to `WorkItem`.
3. Snake and camel identifiers: `ticket` to `work_item` / `workItem` wherever it
   is a word part of the identifier; `queue` to `work_queue` only for the list in
   the mapping (dispatcher queue), never inside `enqueue` or `requeue`.
4. UPPER: `TICKET` to `WORK_ITEM`, `QUEUE_` to `WORK_QUEUE_` for the two constants.
5. Prose: `ticket` to `work item`, dispatcher "queue" to `work queue`.
6. Order in the code: 0-based ordinal and `NO_*` rules (D-121) are untouched.

## Stages and checks

- Chunk A: Elixir `lib/`, tests, support, Julia `src/` and tests, the golden
  vector file and its two readers. Gate: `veridian-test`, `veridian-dialyzer`,
  `veridian-julia-test`, `mix ash_postgres.generate_migrations --check` (must stay
  clean: no migration).
- Chunk B1: Quint models, ITF key readers, nix mutant and property names, ordinal
  lint names; traces regenerated by `veridian-traces`.
- Chunk B2: Allium specs, tags both ways, tools fixtures and goldens, diagrams.
- Chunk C: docs prose, glossary, audit, worker-wire.md, open-tasks.md.
- Audit by a second agent against this table, not against the tests. Gates, then
  `grep -ri 'ticket'` outside the KEEP list must find nothing.
