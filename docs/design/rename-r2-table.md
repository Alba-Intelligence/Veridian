# Rename R2: "node" to "calculation node" (D-123, item 1)

Stage R2 of the five reviewer-facing renames in D-123. Scope is the
calculation-graph vertex only: its calc_id digest, status, result, attempts
and dispatch. Read with `rename-r1-table.md` (the method), `vocabulary.md`
(glossary row "calculation node") and `spec-and-model-policy.md` section 0.1.

Not in scope: "ticket" (R3 with "work item"), "queue" (R3 "work queue"),
"ledger" and "calculation store" (done in R1), "worker" (R4).

## Mapping

| Form | Old | New |
|---|---|---|
| Elixir module | `Veridian.Store.Node` | `Veridian.Store.CalcNode` |
| Elixir file | `lib/veridian/store/node.ex` | `lib/veridian/store/calc_node.ex` |
| Ash table | `calc_nodes` (already, from R1) | unchanged |
| Ash attribute / DB column | `node_digest` on `calc_steps` and `calc_attempts` | `calc_node_digest` |
| Ash attribute (Step) | `node_scheme` | `calc_node_scheme` |
| Ash identity | `one_running_per_node` on `calc_attempts` | `one_running_per_calc_node` (index `calc_attempts_one_running_per_calc_node_index`) |
| Allium rule (02d) | `OneOpenAttemptPerNode` | `OneOpenAttemptPerCalculationNode` (B2; judgement: "Per" + graph vertex, same rule as the entity name) |
| Allium rules and invariants (B2, final) | see the B2 section at the end of this file | |
| Check constraint (DB name) | `node_is_whole` (calc_steps) | `calc_node_is_whole` |
| Index (DB) | `calc_steps_node_digest_index` | `calc_steps_calc_node_digest_index` |
| Index (DB) | `calc_attempts_one_running_per_node_index` | `calc_attempts_one_running_per_calc_node_index` |
| Index (DB, unchanged column) | `calc_nodes_computing_index`, `calc_nodes_remat_in_flight_index`, `calc_attempts_attempt_identity_index` | unchanged (no "node" word in the name beyond the table) |
| Graph struct field | `nodes` (`Veridian.Graph`) | `calc_nodes` |
| Graph struct key | `node:` in step and request maps | `calc_node:` |
| Graph type | `node_status`, `gnode` | `calc_node_status`, `calc_node` |
| Elixir identifiers (snake) | `node_digest`, `node_status`, `node_of`, `pending_nodes`, `bind_nodes`, `computing_node`, `node_rows`, `node_ref` (graph sense), `prerequisite_nodes`, ... | `calc_node_digest`, `calc_node_status`, `calc_node_of`, `pending_calc_nodes`, `bind_calc_nodes`, `computing_calc_node`, `calc_node_rows`, `calc_node_ref`, `prerequisite_calc_nodes`, ... |
| Julia | graph-node identifiers in `julia/*/src` and tests | `calc_node` / `CalcNode` |
| Quint (model names, universes) | `nodes`, `nodesOf`, `NodeId`, `NO_NODE`, `firstId` helpers, `node` variables | `calcNodes`, `calcNodesOf`, `CalcNodeId`, `NO_CALC_NODE`, `firstCalcNodeId` helpers, `calcNode` variables |
| Quint keys in ITF traces | keys read by the Elixir adapters | renamed on both sides, traces regenerated (never hand-edited) |
| Allium | `node:` fields, rule and comment words for the graph vertex | `calc_node:` fields (snake), entity `CalculationNode` kept |
| Prose, singular | `node` (graph vertex) | `calculation node` |
| Prose, plural | `nodes` (graph vertex) | `calculation nodes` |
| Prose, capital | `Node` (graph vertex, prose) | `Calculation node` |
| Mutant names, expected lists | `*node*` in graph models and spec-check.nix, code-check.nix, devenv.nix | `*calc_node*` |
| Migration | none | `Veridian.Repo.Migrations.RenameNodeColumnsToCalcNode` in `20261212100000_rename_node_columns_to_calc_node.exs` |
| Snapshots | `priv/resource_snapshots/repo/calc_steps/20261211150000.json`, `.../calc_attempts/20261211150000.json` (kept, history) | new `.../calc_steps/20261212100000.json`, `.../calc_attempts/20261212100000.json` |

## Migration (control_plane/priv/repo/migrations/20261212100000_rename_node_columns_to_calc_node.exs)

up:
- `ALTER TABLE calc_steps RENAME COLUMN node_digest TO calc_node_digest`
- `ALTER TABLE calc_steps RENAME COLUMN node_scheme TO calc_node_scheme`
- `ALTER TABLE calc_attempts RENAME COLUMN node_digest TO calc_node_digest`
- `ALTER TABLE calc_steps RENAME CONSTRAINT node_is_whole TO calc_node_is_whole`
- `ALTER INDEX calc_steps_node_digest_index RENAME TO calc_steps_calc_node_digest_index`
- `ALTER INDEX calc_attempts_one_running_per_node_index RENAME TO calc_attempts_one_running_per_calc_node_index`

down: the reverse, in reverse order.

Column renames carry along the indexes and identities that use the column
(the attempt identity `calc_attempts_attempt_identity_index` and the
`calc_steps_request_id_index` reference no node column). The R1 migration
(`20261211150000`) is not edited.

## Snapshot plan

Copy the R1 snapshot (`20261211150000.json`) of each table to
`20261212100000.json` and change only:
- calc_steps: attribute `node_digest` to `calc_node_digest`, `node_scheme` to
  `calc_node_scheme`, check constraint `node_is_whole` to `calc_node_is_whole`,
  index `calc_steps_node_digest_index` to `calc_steps_calc_node_digest_index`.
- calc_attempts: attribute `node_digest` to `calc_node_digest`, identity
  `one_running_per_node` to `one_running_per_calc_node` with its index name.

## KEEP list (do not rename; ambiguous or other meanings)

- Erlang/Elixir distribution: `node()`, `Node.*`, `:nodes`, `Node.connect`,
  `:rpc`, `:net_kernel`, `monitor_node`, `monitor_nodes`, `nodedown`, peer nodes,
  `--sname`, `@127.0.0.1`, cluster and libcluster words, "control-plane node",
  "host node", `host_node`, `node_name` (host or BEAM name), `node_int`.
- Julia and other languages: AST `node`, Arrow tree `node`, `inode`.
- Quint and Allium keywords (any reserved word, not a name).
- Diagram and graph-drawing words in tools/ (diagram nodes).
- Test names about distribution (peer nodes, cluster, host link).
- `node_worker`, `nodeWorker`, `nodeSt` and `node_st`: pending judgement (see
  report) and not renamed until a table decision is made.
- Historical rows of `docs/design/decisions.md`, `docs/dev-log/`, `spike/`
  and old migrations and snapshots (`20261120154708_create_ledger.exs`,
  `20261202212814_recovery_indexes.exs`, `20261207192819_add_dispatch_keys.exs`,
  `20261207210337_add_start_times.exs`, `20261211120000_attempt_sequence_zero_based.exs`,
  `20261211150000_rename_ledger_tables_to_calc.exs`, `priv/resource_snapshots/repo/ledger_*/`).
- Generated trace files (`control_plane/test/fixtures/traces/**`,
  `control_plane/fixtures/traces/**`): regenerated, not hand-edited.
- `golden/quantlib/golden_vectors.json` (data, not prose).
- `devenv.lock`, `control_plane/tmp/`, `.claude/`, `.devenv/`.

## Rules applied in this order

1. Table and index names: `calc_nodes` is already the table; any `node_digest`
   column or index becomes `calc_node_digest` (migration above).
2. Pascal identifiers for the graph vertex (`Node` in `Veridian.Store.Node`,
   `NodeId`, `NodeSt`, `NoNode`, `StepBindsToCalculationNode`): `CalcNode`.
3. Snake identifiers for the graph vertex (`node` next to `_`, `.`, `:` or as
   a standalone identifier in a calc-graph context): `calc_node`.
4. Prose (a standalone word meaning the vertex): `calculation node`.
5. `inode`, `anode`, `nodes_` in a distribution context: not touched.
6. Where the sense is ambiguous, the hit is not renamed and is listed in the
   report with file:line and reason.

## B2: Allium specs (final mappings)

Stem (file rename, git mv): `specs/calculation/02b-node-execution.allium` ->
`specs/calculation/02b-calculation-node-execution.allium`. Every `use` path,
`-- model:`-free mention, `// spec:` tag in models/ and doc quote is updated.

Rules and invariants (old -> new, all in specs/ and in models/ `// spec:` tags):

| Old | New | File |
|---|---|---|
| OneNodePerCalcId | OneCalcNodePerCalcId | 02b |
| OneOpenAttemptPerNode | OneOpenAttemptPerCalculationNode | 02d |
| StepBindsToNode | StepBindsToCalculationNode | 02 |
| StepFailsWithNode | StepFailsWithCalculationNode | 02 |
| StepCompletesWithNode | StepCompletesWithCalculationNode | 02 |
| DispatchNode | DispatchCalculationNode | 02b |
| HeldBackNodeDispatched | HeldBackCalculationNodeDispatched | 07d, 02b |
| MarkNodeIrreproducible | MarkCalculationNodeIrreproducible | 02c |
| NoRecomputationOfIrreproducibleNode | NoRecomputationOfIrreproducibleCalculationNode | 02c |
| CompleteNodeHasRecipe | CompleteCalculationNodeHasRecipe | 02d |
| NodeInputsShareDataClass | CalculationNodeInputsShareDataClass | 02b |
| NodeInspection | CalculationNodeInspection | 02d |
| EphemeralNode (entity) | EphemeralCalculationNode | 23 |
| ExpireEphemeralNode | ExpireEphemeralCalculationNode | 23 |
| ClassifyNewNode | ClassifyNewCalculationNode | 23 |
| PromoteNode | PromoteCalculationNode | 23 |
| DurableNodesHaveDurablePrerequisites | DurableCalculationNodesHaveDurablePrerequisites | 23 |
| DurableRequestsUseDurableNodes | DurableRequestsUseDurableCalculationNodes | 23 |
| ImpactNodesAreEphemeral | ImpactCalculationNodesAreEphemeral | 24 |
| AdoptImpactNode | AdoptImpactCalculationNode | 24 |
| ProductionNodesAreNotRecomputed | ProductionCalculationNodesAreNotRecomputed | 31 |
| FailedNodeDetail | FailedCalculationNodeDetail | 12 |

Model elements named in `-- model:` tags (spec side) follow B1: oneNodePerCalcId ->
oneCalcNodePerCalcId, nodeSt -> calcNodeSt, stepNode -> stepCalcNode, and so on.

Spec fields and prose (bare `node`/`nodes` meaning the graph vertex): `node` ->
`calculation_node`, `nodes` -> `calculation_nodes`, `prerequisite_nodes` ->
`prerequisite_calculation_nodes`, `next_held_back_node` -> `next_held_back_calculation_node`,
`run_node` -> `run_calculation_node`, `cost_centre_of_node` -> `cost_centre_of_calculation_node`,
`pnl_nodes` -> `pnl_calculation_nodes`, `priority_of(node)` -> `priority_of(calculation_node)`.
Prose: "node" -> "calculation node".

KEEP (not renamed): BEAM/host/grid/Slurm/control-plane nodes (07, 07b, 11 grid line, 24 none),
limit and P&L hierarchy nodes (`limit_node`, `limit_nodes`, `node_ref`, hierarchy in 25b, 26, 30, 30b),
replay hash seeds and `hash(:node, n)` in the Elixir adapters, host id text `<node>/`.
