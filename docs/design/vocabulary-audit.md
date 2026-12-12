# Vocabulary audit of the Quint models (2026-12-09)

Applies the critical rule of `spec-and-model-policy.md` section 0.1: each term is
worded for the person who reviews the concept. First pass by three independent
read-only readers over every file in `models/`; judgements below are marked
*verified* (stated in a file) or *inferred* (reading of standard usage). Nothing
here is renamed yet: renames touch `// spec:` and `-- model:` tags, the replay
traces and the Elixir adapter, so each group below is a decision.

## 1. Terms that a reviewer in another field reads as something else

| Term (file) | Misread as | Means here | Proposal |
|---|---|---|---|
| charge, charged, overCharged, REFUND_BYSTANDERS (dispatch models) | a fee, a billing error, money returned | one counted attempt against a retry budget | Done: "counted attempt" (`count`, `counted`, `overCounted`); `COUNT_ONLY_ATTRIBUTED` (the handoff table name; this row's earlier `UNCOUNTED_BYSTANDERS` was not used) |
| culprit, blamed, bystander | blame language in an audit setting | the work item a stop is attributed to; work items not attributed | Done: "attributed work item", "unattributed work item" (was "attributed ticket"; `attributedStops` for the ghost counter) |
| work item (was ticket) | a trade ticket | one queued unit of work for one calculation | Done: "work item" |
| node | a cluster machine (host_supply) or a lattice node | a calculation (graph vertex) | "calculation node" on first use; "host" for machines |
| release (3 meanings) | let go | first-dispatch calculation store write; allocation give-back; configuration release | `dispatch_write`; "give back the allocation"; keep for configuration release |
| allocation, EOD array | capital allocation | a compute reservation on the grid; an end-of-day batch array | "compute allocation (grid job)"; "end-of-day batch array" |
| settle, settleOnce (ephemeral_tier) | cash settlement | enforce the cap by evicting | `enforceCap` |
| calculation store (calc_graph) | an accounting book | the transactional store of node state | gloss in `Vocabulary:`; consider "calculation store" |
| tier (calc_graph, ephemeral_tier) | capital tier (Tier 1) | storage class: hot/cold, ephemeral/durable | "storage class" |
| Fulfilled / Unfulfilled (calc_graph) | trade fulfilment; cancel also gives Unfulfilled | request completed or failed | Completed / Failed |
| early cutoff | a risk or trading cutoff | reuse downstream results when an upstream result is unchanged | "unchanged-result reuse" |
| ringfenced failure | UK bank ring-fencing | a failed node fails only its own steps | "isolated failure" |
| restatement (pnl_explain) | correcting published accounts | re-running a day's P&L | "P&L re-run (correction)" |
| residual (pnl_explain) | FRTB residual risk add-on | HPL minus RTPL | "unexplained P&L (HPL - RTPL)" |
| closure (ephemeral_tier) | mathematical closure | the node plus two levels of recorded prerequisites | name the depth |
| gate (4 meanings) | an approval gate | model-validation check; impact check; CI spec check | one word per meaning: "model-validation check", "impact check", "spec check" |
| mutant | a bug | a negative control that must fail | "negative control" everywhere |
| witness, ghost | a failing invariant; real state | an expected-violation example; a check-only variable | "reachability example", "check-only variable" |
| fence, self-fence, thaw, reap | (devops fence is fine to devops) | stop order; resume after pause; requeue uncommitted results | define once; "resume", "requeue" |

## 2. Same idea, several names (pick one)

- sign-off role: acceptor (pnl), signer (impact), approver (scenario), reviewer (release).
- "independent": not RESP (pnl); not author (impact, scenario); not owner and not first author (validator); not owner (breach reviewer). One word, four rules: name each rule.
- "Open": finding (pnl), breach (release_gate), open-findings count (impact).
- "current": run not superseded (pnl), run on the active release (impact), validation Current (release_gate).
- supersede / retire / replace / stale / void for "replaced".
- node states Pending/Computing/Complete against step states Waiting/Running/Done.
- worker and host (valuation_cores), dependent and position, payload and result.
- abandoned, cancelled, rejected, failed for stopped work (calc_graph).

## 3. Defects in names (not taste)

- `02e-shared-layers` spec name and tags still say "layers" after the first rename pass.
- `HPending/HComputing/HComplete` in `valuation_cores.qnt` keep the old "hub" prefix.
- ephemeral_tier: spec tag says "Official", model says durable; the LRU comment is wrong (lowest id).
- `HPL`, `RTPL`, `TOL`, `RESP`, `cp`, `tix`, `eph`, `att`: abbreviations never expanded.
- None of the models has a `Vocabulary:` block (policy section 0.1).

## 4. The shared-computation vocabulary (valuation_cores.qnt)

Readers: quants and risk own *what* is shared (the USD curve, its discount
factors, its bumped curves); devops owns *how* it is cached and dispatched. By
the rule the shared thing is named in the quant's words. "Valuation core" reads
as a CPU core to devops; "ring" as a kernel ring (devops) or a bank ring-fence
(finance). Candidates, with "bundle" becoming "batch" and "warm host" becoming
"host holding its inputs":

| Shared node | Build order | For | Against |
|---|---|---|---|
| shared intermediate | stage (stage 0 from market data) | plain; no CPU or kernel clash | "stage" near "step" in calc_graph |
| shared input | stage | what a position sees: an input it shares | a shared input may itself be computed |
| common curve | level | quant-native for the examples | not every node is a curve |

## 5. Not vocabulary but found on the way

- Done (glossary in vocabulary.md): `count`, `attributed work item` (was `attributed ticket`), `unattributed work item`. The attribution rule is itself undefined for a reviewer who is not a dispatcher author; needs a worked example in the `Vocabulary:` block.
- "bug g" in `dispatch_calc_store.qnt` header points to a list not in the files.
- "purged payload" and "fan-in fallback" are used without definition.
