# Rename R1: "ledger" to "calculation store" (D-123)

Stage R1 of the five reviewer-facing renames in D-123, item (3). Scope is the
word "ledger" only. "node", "ticket", "worker" and "queue" are renamed in later
stages. Read with `vocabulary.md` (glossary row "calculation store") and
`spec-and-model-policy.md` section 0.1.

Old names are kept only in `decisions.md` historical rows, `docs/dev-log/`,
the old migrations, the old `resource_snapshots/repo/ledger_*` directories and
`spike/` (not renamed; historical).

## Mapping

| Form | Old | New |
|---|---|---|
| Elixir module | `Veridian.Ledger` | `Veridian.CalcStore` |
| Elixir submodules | `Veridian.Ledger.Attempts`, `.Bundle`, `.Items`, `.Rows`, `.Starts` | `Veridian.CalcStore.Attempts`, `.Bundle`, `.Items`, `.Rows`, `.Starts` |
| Elixir files | `lib/veridian/ledger.ex`, `lib/veridian/ledger/` | `lib/veridian/calc_store.ex`, `lib/veridian/calc_store/` |
| Elixir test support and tests (Pascal) | `LedgerFence`, `FlakyLedger`, `DispatchLedgerAdapter`, `LostReplyLedger`, `Veridian.LedgerFenceTest` | `CalcStoreFence`, `FlakyCalcStore`, `DispatchCalcStoreAdapter`, `LostReplyCalcStore`, `Veridian.CalcStoreFenceTest` |
| Elixir identifiers (snake) | `ledger_call`, `ledger_failed`, `ledger_refused`, `ledger_fence`, `ledger_atom`, `ledger_commit_item`, `:ledger` option key | `calc_store_call`, `calc_store_failed`, `calc_store_refused`, `calc_store_fence`, `calc_store_atom`, `calc_store_commit_item`, `:calc_store` option key |
| Model names (Quint) | `dispatch_ledger`, `ledger_fence`, `dispatch_ledger_mutant_*`, `ledger_fence_mutant_*` | `dispatch_calc_store`, `calc_store_fence`, `dispatch_calc_store_mutant_*`, `calc_store_fence_mutant_*` |
| Model files | `models/compute/dispatch_ledger.qnt`, `models/compute/ledger_fence.qnt` | `models/compute/dispatch_calc_store.qnt`, `models/compute/calc_store_fence.qnt` |
| Trace directories | `control_plane/fixtures/traces/dispatch_ledger[_mutants]/`, `control_plane/test/fixtures/traces/ledger_fence[_mutants]/` | `.../dispatch_calc_store[_mutants]/`, `.../calc_store_fence[_mutants]/` |
| Bench scripts | `control_plane/bench/ledger_*.exs` | `control_plane/bench/calc_store_*.exs` |
| Scripts (hyphen) | `veridian-ledger-bench`, `veridian-ledger-bench-durable`, `veridian-ledger-cost`, `ledger-cost`, `dispatch-ledger` | `veridian-calc-store-bench`, `veridian-calc-store-bench-durable`, `veridian-calc-store-cost`, `calc-store-cost`, `dispatch-calc-store` |
| Ecto/Ash tables | `ledger_nodes`, `ledger_requests`, `ledger_steps`, `ledger_attempts` | `calc_nodes`, `calc_requests`, `calc_steps`, `calc_attempts` |
| Index, constraint, fkey names (DB) | `ledger_nodes_computing_index`, `ledger_nodes_remat_in_flight_index`, `ledger_attempts_attempt_identity_index`, `ledger_attempts_one_running_per_node_index`, `ledger_steps_request_id_index`, `ledger_steps_node_digest_index`, `ledger_steps_request_id_fkey`, `ledger_*_pkey` | `calc_nodes_...`, `calc_attempts_...`, `calc_steps_...`, `calc_requests_pkey` etc. (same suffix) |
| DB sequence | `ledger_dispatch_keys` | `calc_dispatch_keys` |
| Ash custom statement | `statement :ledger_dispatch_keys` | `statement :calc_dispatch_keys` |
| Migration | none old-edited; new `20261211150000_rename_ledger_tables_to_calc.exs` | `Veridian.Repo.Migrations.RenameLedgerTablesToCalc` |
| Snapshots | `priv/resource_snapshots/repo/ledger_*/` (kept, history) | new `priv/resource_snapshots/repo/calc_*/20261211150000.json` |
| Prose, singular | `ledger` | `calculation store` |
| Prose, capitalised | `Ledger` | `Calculation store` |
| Prose, compound | `memoization ledger` | `calculation store (memoization)` |
| Allium names | entity, rule, surface names containing `ledger` | same snake or Pascal rule as code |
| Config keys | any `ledger` key in `config/*.exs` | snake rule |

Rules applied in this order, which is why the table is the authority:

1. DB table, index, constraint, fkey and sequence names: `ledger_(nodes|requests|steps|attempts|dispatch_keys)` becomes `calc_...`.
2. Pascal identifiers (`Ledger` followed by a capital or preceded by a lower-case letter or `.`): `CalcStore`.
3. Snake identifiers (`ledger` next to `_` or `.` or `:`): `calc_store`. Hyphen forms: `calc-store`.
4. Prose (a standalone word): `calculation store`.
5. `acknowledger` is a different word and is not touched.
6. `General-ledger` (the accounting term) is kept; see the report.
