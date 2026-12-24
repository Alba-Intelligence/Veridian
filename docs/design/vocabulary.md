# Veridian vocabulary, by reviewer

Consolidated glossary of the terms used in `models/` (Quint) and the specs they
describe. Terms are grouped by who reviews the concept, as required by
`spec-and-model-policy.md` section 0.1. Each line gives the term as it appears in
the files today and what it means there. A **bold** entry names a term another
audience misreads; the last column of `vocabulary-audit.md` lists the planned
rewording. New terms add a line here and in the file's `Vocabulary:` block.

Sources: `models/*/*.qnt` read in full on 2026-12-09. Meanings are those the files
state; where a file does not define a term it is marked *undefined in file*.

## A. Finance, risk and quant reviewers

Concepts they own: positions, curves, scenarios, P&L, limits, valuation.
Devops readers must be taught these; the words are not bent for them.

### Valuation and the calculation plan (`shared_inputs`, `calc_graph`)

| Term | Meaning |
|---|---|
| position | An instrument holding to be valued; in `shared_inputs` the dependent that needs a set of shared inputs. *Its content is undefined in file.* |
| request | One calculation request made of ordered steps. |
| step | One evaluation inside a request; step B needs the result of step A. |
| calculation plan | The set of nodes a request needs. |
| shared input | A calculation node that very many positions depend on, such as the USD swap curve, its fitted discount factors, its bumped curves. Named in configuration by the owners, not counted. |
| stage | Build order of shared inputs: stage 0 is built from market data, each next stage from earlier ones; positions come last. |
| input version / content hash | A particular version of an input and its content fingerprint; identity of a result derives from these. |
| result hash | Fingerprint of a result; downstream identity depends on it. |
| calc_id | Identity of a calculation node: from the code, the as-of date, the input hashes and the result hashes it depends on. |
| unchanged-result reuse (`early cutoff`) | When an upstream result is identical, downstream nodes reuse the existing node instead of recomputing. |
| reproducible / irreproducible | A recomputation gives the same result hash, or does not; an irreproducible node is never rebuilt automatically. |
| scenario, scenario set, version | A set of stress scenarios under governance; versions are Draft, Submitted, Approved, Rejected, Retired. *Content is abstract in the model.* |
| stress run, scheduled version | A run of a scenario version; the scheduled version is the one the daily batch uses (at most one). |

### P&L explain (`pnl_explain`)

| Term | Meaning |
|---|---|
| HPL | Hypothetical P&L, one of the two P&L figures compared. *Not expanded in file.* |
| RTPL | Risk-theoretical P&L, the other figure. *Not expanded in file.* |
| **residual** (`res`) | HPL minus RTPL, the part the explain does not account for. Not the FRTB residual risk add-on. Planned: "unexplained P&L". |
| TOL | Absolute tolerance on the residual (a single bank tolerance, not the FRTB statistical P&L attribution test, and not a CSA threshold). |
| RESP | The person responsible for the book. |
| finding (Within, Open, Accepted) | A day's P&L result: within tolerance, beyond it and unresolved, or beyond it and accepted by someone other than RESP. |
| **restatement** | A corrected re-run replacing the P&L of a day and the next; not a correction of published accounts. |
| first(d) | Day 1 has no prior run, so its P&L is Unavailable. |

### Sensitivities and golden vectors (D-127)

| Term | Reviewer | Meaning |
|---|---|---|
| bump-and-reprice | quant | A sensitivity computed as the change in value under a prescribed shift of one risk factor (finite difference). The reported regulatory sensitivities are of this kind (D-036). |
| automatic differentiation (AD) | quant, engineering | Derivatives computed by the program transformation of the pricing code (forward or reverse mode). Internal only: reconciled to bump-and-reprice within a stated tolerance, never the reported figure. |
| complex-step derivative | quant | f'(x) ≈ Im f(x + ih)/h; no subtractive cancellation. A check on AD and on bumps. |
| golden vector | quant, engineering | A frozen input with its expected output from an independent implementation, for example the QuantLib outputs in `golden/quantlib/` or the canonical-form vectors (D-075). |

### Collateral management (`collateral-management-plan.md` section 5, `collateral-scenarios.md`)

Planned, not built. Reviewer per row. Terms marked [?] are to check against the source text. ASSUMED values in the scenarios are test values, not rules.

| Term | Reviewer | Meaning |
|---|---|---|
| **netting set** | finance, legal | The trades with one counterparty under one enforceable netting agreement, valued as one amount. Not the FRTB "net sensitivity" (the sum per risk factor, which keeps its name). |
| collateral agreement, CSA | finance, legal | The contract that sets the margin terms between two parties. CSA = ISDA Credit Support Annex. |
| variation margin (VM) | finance | Collateral that covers the current mark-to-market of a netting set. |
| initial margin (IM) | finance | Collateral that covers potential future exposure over a close-out period. Later slice. |
| independent amount | finance [?] | A fixed extra amount in a CSA, separate from VM. [? overlap with IM] |
| **CSA threshold** | finance, legal | The exposure below which no collateral call is made. Always write "CSA threshold", never bare "threshold" in specs. Spec 13's alert kind "threshold" is a different concept. |
| minimum transfer amount (MTA) | finance | The smallest transfer the agreement allows. ASSUMED 500,000 USD in the scenarios. Tested on the absolute value of the net difference D, before rounding, the same in both directions (D-140, Q-02, Q-03). |
| **rounding unit** | finance [?] | The unit to which a delivery or return amount is rounded (also written CSA rounding in the CSA text [?]). Direction is a rule of 32b: delivery rounds up, return rounds down. Not the D-015 rounding of results (half-even). |
| credit support amount | finance [?] | R in 32b: the signed collateral the agreement requires at a valuation date. R above 0: the counterparty must cover the bank (the bank should hold collateral). R below 0: the bank must cover the counterparty (the bank should post). R = max(0, E + IA_c - T_c) - max(0, -E + IA_b - T_b) (D-141). |
| delivery amount | finance [?] | A transfer that builds up collateral in the direction R requires: D and R have the same sign. Made by the counterparty when both are positive, by the bank when both are negative. Rounded up. ASSUMED (D-141, PROPOSED). |
| return amount | finance [?] | A transfer that gives collateral back: D and R do not have the same sign, or R = 0. Made by the bank when D is negative, by the counterparty when D is positive. Rounded down. ASSUMED (D-141, PROPOSED). |
| **collateral call** | finance, operations | A demand for a delivery or return amount on a valuation date, made by the counterparty or the bank (D-141). In 32b it is the computed amount only; Veridian sends no demand (D-139). Always write "collateral call"; "call" alone is a function call or a call option, so it never names the demand (D-145; formerly named "margin call"). In the lifecycle model (32c) it is the call as the collateral system reports it; Veridian's figure is the computed collateral call of 32b. |
| **margin** | finance | Collateral exchanged under a CSA. Use only for collateral; spec 07 `walltime_drain_margin` is a time margin. |
| **credit exposure** | finance | The amount lost if the counterparty defaults now, before collateral. Always qualify. Specs 19d and 22 use "risk exposure amount" for it. |
| valuation date | finance | The date on which exposure and collateral are valued for a collateral call. ASSUMED every USD business day in the scenarios. |
| eligible collateral | finance, legal | An asset the agreement accepts as collateral. |
| eligible collateral schedule | finance, legal | The list of eligible assets with their haircuts. ASSUMED in the scenarios until the agreement is read. |
| haircut | finance | The percentage cut from an asset's market value before it counts as collateral. ASSUMED by asset type in the scenarios. |
| FX haircut | finance | An extra cut on cash not in the agreement's base currency. ASSUMED 8%, added to the asset haircut [?]. |
| concentration limit | finance | A cap on the share of pool value one asset group may count. Excess counts zero and is listed. ASSUMED 25% for IG corporate bonds. |
| pool value | finance, operations | The total value of a collateral pool after haircuts, rounded once at the total (scenarios section 4.1). |
| collateral balance | finance, operations | The cash held under one agreement, in one currency. Extended in 32c and 32b: signed, held positive and posted negative; base-currency cash has haircut 0. |
| collateral inventory | operations | The assets of one side of an agreement, by asset (cash per currency, securities by face amount). An agreement has two: collateral held and collateral posted. |
| collateral held | finance, operations | The collateral the bank has received from the counterparty under one agreement (series `collateral_inventory`). |
| collateral posted | finance, operations | The collateral the bank has delivered to the counterparty, held by the counterparty (series `collateral_inventory_posted`, D-141). |
| `collateral_inventory_posted` | operations | The input series of an agreement's posted collateral, and the item name of the rejection when its version is absent (`missing_input`). |
| collateral position | finance | B in 32b: pool value of the collateral held minus pool value of the collateral posted. Signed. Both pools are valued by the same rules and the same schedule (ASSUMED, D-141). |
| payer (`TransferPayer`) | finance, operations | The party that makes a collateral call transfer: `counterparty` when D is above 0, `bank` when D is below 0. Absent when there is no collateral call or a rejection (D-141). |
| **collateral allocation** | finance, operations | The choice of which assets go to which collateral call. Never the bare word "allocation" for collateral. Not built. |
| **collateral settlement** | finance, operations | The confirmed transfer of collateral. Models use "settled" for protocol completion; collateral files write "collateral settlement". In 32c, status `settled` means the transfer is confirmed, not protocol completion. |
| substitution | operations | Swapping one posted asset for another. Out of the first slice; the scenarios only check that the pool still covers the collateral call. |
| dispute | finance, operations | A disagreement over a collateral call amount. |
| **collateral call reference** | operations | The collateral system's identifier of a collateral call. The key of its lifecycle record. Formerly "call reference" (D-145). |
| issued, agreed, disputed, cancelled | collateral operations | The status of a collateral call: sent; accepted in full; contested in part or in full; withdrawn by the source. Veridian's own computed collateral call is never issued or agreed. |
| **disputed amount**, **undisputed amount** | finance, operations | The contested part of a collateral call, and the rest, which still moves (D-140 Q-07, assumption). |
| **agreed amount** | operations | The amount the parties accept for settlement: the full amount on agreement, the undisputed amount on a dispute, the resolved amount after a dispute is resolved. |
| pending, failed, re-instructed | settlement operations | The status of a collateral settlement: instructed and awaiting confirmation; reported as failed; instructed again after a failure. |
| **confirmation reference** | operations | The source's identifier of one settlement confirmation. The idempotency key of that confirmation. |
| **parked confirmation** | operations | A confirmation received before its instruction, held until the instruction arrives. |
| **derived balance** | operations | The opening balance plus the signed sum of settled collateral settlements up to a date. Veridian's figure, compared with the reported collateral balance. |
| **balance break** | operations | A reconciliation break (spec 16, kind `value_mismatch`) between the reported and the derived collateral balance. Not a separate entity. |
| **lifecycle exception** | operations | A recorded lifecycle event that no rule can apply, for example a duplicate open collateral call, an event for a terminal collateral call, a conflicting settlement event, or an amount above the agreed amount. Recorded, never dropped. |
| **valuation agent** [?] | finance, legal | The party that computes the collateral call. Use the full term. Spec group "valuation" (09, 17, 18) is a different thing. |
| SA-CCR | regulatory | Standardised approach for counterparty credit risk. Later slice. |
| CVA | regulatory | Credit valuation adjustment risk capital. Later slice. |
| bank | finance, legal | The party whose side Veridian takes in an agreement. The other party is the counterparty. |
| counterparty | finance, legal | The other party of an agreement, identified by its key in the parties feed (16, `counterparty_ref`). |
| settlement reference | operations | The source's identifier of one transfer. Global: unique across all agreements, as a collateral call reference is (32c). A settlement reference recorded under another agreement makes the event an exception with its receipt, never a second record (`recorded_under_other_agreement`). Spec 32c-b:28-32. |
| instruction count | operations | How many times a settlement was instructed: 1 on the first instruction, + 1 per re-instruction (D-146 G-Q6; formerly "attempt"). A count, not an ordinal: the 0-based rule for ordinals (D-121) does not apply. Spec 32c-b:42-44. |
| balance contribution | operations | The entry one settled settlement adds to the derived balance (its amount signed by payer), recorded once when the settlement becomes settled, never deleted (D-146 G-Q2). Spec 32c-b:39-41. |
| lifecycle event receipt | operations | The record of one delivered lifecycle event with its payload as received and its outcome (applied, parked, duplicate, exception); append-only, the audit trail of the intake (D-146 G-Q1). Spec 32c-b:45-47. |
| check difference | finance, operations | Reported collateral call amount less the 32b computed amount. Spec 32c:52. |
| `recorded_under_other_agreement` | operations | The reason of the exception when a settlement reference is recorded under another agreement: the settlement's collateral call, or its parked confirmation, belongs to another agreement. The event gets an exception with its receipt, never a second record. Spec 32c-b:30-32. |
| CSA terms | finance, legal | The data record of one agreement version's terms: thresholds, independent amounts, MTA, rounding unit, base currency, CSA collateral rate, valuation calendar, schedule key. A missing term is rejected by name, never defaulted. |
| CSA collateral rate | finance | The interest rate on cash collateral, an explicit input of the agreement. |
| valuation calendar | operations | The calendar whose business days are the valuation dates of an agreement. |
| eligible collateral line | finance, legal | One row of the eligible collateral schedule: an asset class in one currency and one residual maturity band, with its haircut. |
| residual maturity band | finance | The range of years to maturity that an eligible collateral line covers. |
| concentration group | finance | The group a line belongs to for the concentration limit. |
| currency code | operations | An ISO 4217 text code, such as "USD", "EUR" or "CHF". Currencies are data in the agreement files, not the instrument enum of ois-swap. |
| netting set exposure | finance | The net present value of a netting set's trades from the bank's side, positive when the counterparty owes the bank. This is E in 32b. Always qualified. Not "credit exposure" (above, before collateral) and not "risk exposure amount" (19d and 22). |
| pool value before the limit | finance | The exact sum of the assets' values after haircut, before the concentration limit and before rounding. |
| concentration excess | finance | A concentration group's value above its cap. It counts zero and is listed. |
| difference | finance | D = R - B (credit support amount minus collateral position, D-141). Positive: collateral moves to the bank, paid by the counterparty. Negative: collateral moves to the counterparty, paid by the bank. The absolute value of D is compared with the minimum transfer amount, before rounding. |
| no collateral call | finance, operations | No amount is due: the absolute value of D is below the minimum transfer amount, D = 0, or an amount that rounds to 0. Never a collateral call of 0. |
| rejection item | operations | The reason and the named item (term, asset, security, currency pair and date) behind a rejection. |
| collateral form | finance | How a line's market value is read: `cash` (the cash amount) or `security` (face x price / 100). Stated by each holding and by each eligible collateral line; never taken as cash by default. |
| invalid term | operations | A term that is present but unusable: a rounding unit not above 0, a negative MTA, CSA threshold or independent amount, or a currency with no known minor unit. Rejected by name, never replaced by a default. |
| excluded trade | operations | A trade left out of a netting set calculation, with every reason that applies (a set of reasons, one row per trade). Listed on the run and on the collateral call result. Never put in a default netting set. |
| `no_netting_set` | operations | Exclusion reason: the trade's netting set reference is absent. |
| `unresolved_netting_set` | operations | Exclusion reason: the netting set reference names no netting set at the as-of date. Also an unresolved reference break. |
| `counterparty_disagreement` | operations | Exclusion reason: the trade's counterparty is not the netting set's counterparty. |
| `membership_disagreement` | operations | Exclusion reason: the trade is in a netting set's membership but names another netting set, or names one whose membership omits it. |
| market value | finance | The cash amount of a cash line, or face x price / 100 for a security (A-20). |
| FX rate | finance | Units of the base currency for one unit of the asset's currency (A-21). For an asset in the base currency the rate is 1 by definition: it is not read and not required, and a rate row for the base currency is ignored (G-40). |
| netting set membership | finance, legal | The trades a netting set nets, by source trade id (16). |
| trade references | operations | The references a trade carries besides its book and security: trade id, counterparty key, netting set reference (16). |
| asset class | finance [?] | The kind of asset an eligible collateral line covers. Used in 32 but not defined there; the example kinds are in collateral-scenarios.md A-16. |
| base currency | finance, legal | The currency of an agreement's collateral calls and of every value in them (A-02). |
| exposure node | operations | The calculation node that holds the netting set exposure (E in 32b): the sum of the present values of the netting set's included trades, from the bank's side. With no included trade the exposure is 0 (an empty set is a real zero). Absent only when a member's present value is missing. |
| rejected | operations | The outcome of a collateral call check that could not be computed because an input is missing or unusable. The check names the item and issues nothing. |
| `bank_would_post` | finance | RETIRED by D-141 (the bank may post). It was a rejection reason for a collateral call the bank would have had to pay. |
| missing input | operations | An input that is not a CSA term and is absent: the netting set membership version, the held or posted collateral inventory version, or the netting set exposure. (A security with no maturity date is not a missing input: it is an ineligible asset, D-142.) |
| `missing_term` | operations | Rejection reason: a required CSA term, the terms version, the schedule version, the schedule's FX haircut, a security line's lower maturity bound or a concentration limit is absent. Never defaulted. |
| `invalid_term` | operations | Rejection reason: a term is present but unusable: a rounding unit not above 0, a negative MTA, CSA threshold or independent amount, or a currency with no known minor unit (sub-reason `unknown_currency`). Named by the term. |
| `unknown_currency` | operations | Sub-reason of `invalid_term` (not a reason of its own, D-142): the base currency or the currency of an eligible collateral line has no known ISO 4217 minor unit, so amounts in it cannot be rounded. The item names the currency, for example "currency XYZ" (G-42). |
| `missing_input` | operations | Rejection reason: a missing input (above). Items `netting_set_membership`, `collateral_inventory`, `collateral_inventory_posted`, `netting_set_exposure`. Never read as zero. |
| `not_a_valuation_date` | operations | Rejection reason: the date is not a business day of the agreement's valuation calendar. |
| `ineligible_asset` | finance | Rejection reason: no eligible collateral line covers an asset of either pool. A security with no maturity date cannot be placed in a residual maturity band, so it is ineligible too (D-142, G-41). The asset is named by its `asset_ref`. |
| `missing_price` | finance | Rejection reason: a security of either pool has no price at the valuation date. The asset is named by its `asset_ref`. |
| `missing_fx_rate` | finance | Rejection reason: an asset of either pool in a foreign currency has no FX rate to the base currency at the valuation date. Never raised for the base currency. The asset is named by its `asset_ref`. |
| rejection item names | operations | The item of a rejection: a term by its field name (`rounding_unit`), a version (`csa_terms`), an input series (`collateral_inventory_posted`), `eligible_line.<line_ref>.maturity_from`, `concentration_limit.<concentration_group>`, or a currency (`currency <code>`, for `unknown_currency`). |
| asset reference (`asset_ref`) | operations | The id of an asset in either pool. A rejection item carries it for `ineligible_asset`, `missing_price` and `missing_fx_rate`; it is absent for the other items. |
| absent inventory | operations | A collateral inventory version (held or posted) that is absent is a rejection (`missing_input`, item `collateral_inventory` or `collateral_inventory_posted`), never zero collateral. An empty inventory (a version with no holdings) is a real zero. |

## B. Devops, SRE and distributed-systems reviewers

Concepts they own: hosts, queues, retries, caches, leases, allocations. Finance
and governance readers must be taught these.

### Compute and dispatch (`bundled_dispatch`, `dispatch_calc_store`, `calc_store_fence`)

| Term | Meaning |
|---|---|
| control plane (CP) | The Elixir coordinator: dispatches work, tracks hosts, keeps the calculation store. |
| worker, host | The process that runs work; the machine (a BEAM node on a grid allocation) it runs on. |
| BEAM | The Erlang virtual machine the control plane and hosts run on. |
| bundle (`BUNDLE`, `bundle_size`) | Up to BUNDLE units of work handed to one worker together and committed to the calculation store in one transaction. Planned: "batch". |
| **node** | A calculation (graph vertex). In `host_supply` the word "host" is used for machines. |
| **work item** (was "ticket") | One queued unit of work for one calculation; the same whatever its purpose (D-071). Done (D-123, R3). Its id is an identity, never an ordinal (D-121). |
| recomputation work item | A work item that rebuilds a purged payload. |
| **work queue** (was "queue") | The dispatcher's queue of pending work items, bounded by `work_queue_capacity`. Not the job runner's queues (Oban). Verbs stay: enqueue, requeue; a work item waiting in it is "queued". |
| Queued, Assigned, Reported, Complete, Failed | Node states: waiting; handed to a worker; result received but not yet committed; committed; given up after MAX_ATTEMPTS. |
| Idle, Busy, Stopped | Worker states. |
| attempts, MAX_ATTEMPTS | Number of dispatches a node may take before it fails (retry budget). |
| **count, counted** (was "charge, charged") | A stop that counts one attempt against a node's retry budget. Not money. Done: "counted attempt". |
| **attributed work item** (was "culprit") | The one work item a stop is attributed to: the running one, or on an exit with nothing started the next one due. Done. |
| **unattributed work item** (was "bystander") | A held work item that was not attributed, so no attempt is counted against it. Done. |
| **reap** (`REAP_UNCOMMITTED`) | When a worker is lost, return reported-but-uncommitted work items to the work queue. Planned: "requeue". |
| declared lost | The control plane marks a worker dead on heartbeat timeout, even if its process lives (a false timeout). |
| heartbeat, inflight | Periodic liveness message and its reply; messages sent but not yet received. |
| held-back node | A node whose first dispatch was refused for capacity and waits for room. |
| WORK_QUEUE_CAP, room, work_queue_full | Capacity of the work queue; a free slot; the answer to a first dispatch with no slot. |
| start timer, compute timer | Limits for "nothing started" and "running too long"; either stops the worker. |
| epoch | Version counter per worker against which a timeout retry is decided. |
| cpRestart | The control plane restarts: its memory is gone, the calculation store is kept, computing nodes are requeued uncounted. |
| fencing key | A unique never-reused number per work item; a calculation store write with a stale key is refused. |
| idempotent write | Repeating a write has the same effect as doing it once. |
| reply lost | The calculation store committed a write but the dispatcher never received the answer. |
| applied, replayed, stale | The calculation store's judgement of a write: took effect; already took effect; superseded. |
| **release** (write) | The calculation store write for a first dispatch. Not the allocation release below. Planned: "dispatch write". |
| commit | A durable calculation store write of results. |

### Hosts and supply (`host_supply`)

| Term | Meaning |
|---|---|
| **allocation** | A reservation of compute on the grid (a Slurm job) that holds hosts. Not a capital allocation. For collateral, write "collateral allocation" (section A). |
| **EOD array** | An allocation of hosts that runs the end-of-day batch. |
| place | A host slot in an allocation; live plus retired places never exceed the array size. |
| ANone, ASubmitted, AGranted, ARefused, AReleased | Allocation states. |
| **release** (allocation) | Give the allocation back (scancel) once all places retired or the grid ended its job. |
| PJoining, PServing, PRetiring, PGone | Host presence as the control plane sees it: joining; accepting work items; scaling in; dropped. |
| lost / retired | Left by failure / left by planned scale-in (`leftBecause`). |
| **fence**, self-fence, fence order | A host stops serving on its own timer (self-fence) or on the control plane's order; prevents two hosts serving the same work. Planned wording: "stop order". |
| **freeze, thaw** | A host is paused (GC pause) and later resumes. Planned: "resume". |
| partition, heal, link | The network connection between control plane and host goes down and comes back. |
| CP_TIMEOUT, SELF_TIMEOUT | Silence after which the control plane declares a host silent; after which a host fences itself. |

### Shared computation and caching (`shared_inputs`, `ephemeral_tier`, `calc_graph`)

| Term | Meaning |
|---|---|
| payload | The stored bytes of a computed result. |
| content-addressed cache | Per-host store of payloads keyed by content hash. |
| warm host / cold host | A host that already holds the shared inputs a position needs / one that does not. |
| fetch, prefetch | Transfer of a complete payload to a host lacking it, at most once while it stays there. |
| ONE_RUN | A shared input is computed once for the whole cluster, not once per host. |
| memoisation (`memo`) | Reuse of a complete node instead of recomputing. |
| **stampede control** (`oneInFlight`) | At most one computation per node at a time; later requests attach to it. |
| **tier**, Hot, Cold, Purged | Storage state of a payload. Not a capital tier. Planned: "storage class". |
| cool, purge | Move a payload Hot to Cold; drop a Cold payload no running step needs. |
| **rematerialise** (`remat`) | Recompute a purged payload, once per purged payload, retried then given up (D-062, D-063). |
| ephemeral, durable | A node made for interactive work that may expire or be evicted; a node kept for official work. |
| promotion, cascade | An ephemeral node becomes durable together with its recorded prerequisites. |
| CAP, evict, **settle** | Maximum ephemeral nodes; remove one over the cap; the re-check after each event. Planned: "enforce cap". |
| **closure** | The node plus two levels of its recorded prerequisites. |
| Waiting, Running, Done, Abandoned, Cancelled | Step states; abandoned means given up because the node failed, is irreproducible or recompute ran out. |
| Pending, Computing, Complete, Failed | Node states. |
| **calculation store** | The transactional store of node state; each action is one transaction. Not an accounting book. |

## C. Governance, audit and model-risk reviewers

Concepts they own: release, sign-off, four-eyes, validation, supersede. Terms
are those of control frameworks.

### Configuration release and model validation (`release_gate`, `release_impact`)

| Term | Meaning |
|---|---|
| configuration release | A set of configuration changes submitted, evaluated and activated as one. |
| Received, Active, Superseded, Refused | Release states. Activation makes one release the only active one and supersedes the previous one in the same step. |
| four-eyes | A release needs at least one reviewer who is not the author. The same rule applies to approval of agreement terms (collateral, D-007). |
| model validation (Current, Expired, Withdrawn) | The validation status of a model version. |
| validator, independent | A validator must be neither the model's owner nor the first author of the release that carried it. |
| benchmark breach (Open, Reviewed) | A benchmark result outside tolerance opens a breach; a reviewer other than the owner reviews it. |
| **gate** | The model-validation check on the model versions a release changes (here); also the impact check (`release_impact`) and the CI spec check (`veridian-spec-check`). |
| impact run | A recalculation of figures a release changes, needed before activation if figures change. States: Running, Completed, SignedOff, Rejected, Stale. |
| **stale** | An impact run invalidated because another release activated after it started. |
| **cleared / trulyCleared** | No run needed or run signed off / and still based on the active release. |
| sign-off (**signer**, **acceptor**, **approver**, **reviewer**) | The approving act by someone other than the author. The four names are used for the same control in different files. |
| supersede, retire, replace | An older release, run or scheduled version is replaced by a newer one. For a collateral call (32c), superseded is Veridian's record of a collateral call replaced by a newer reported collateral call for the same agreement, payer and valuation date; operations may say "replaced collateral call". Not cancelled. |

### Records and traceability

| Term | Meaning |
|---|---|
| D-nnn | An entry of `docs/design/decisions.md`. |
| spec tag (`// spec:`, `-- model:`) | Two-way link between a model element and the spec rule it implements; checked by `models/trace_check.sh`. |
| authority | For the behaviour a model covers, the model decides and the spec describes it (D-055). |
| open question | A point a spec leaves undecided for the user. |

## D. Verification vocabulary (model authors and anyone reading a model file)

| Term | Meaning |
|---|---|
| Quint | The state-machine modelling language of `models/`. |
| Allium | The behavioural specification language of `specs/`. |
| simulation | The models are checked by random runs, not exhaustive proof; passing is evidence, not proof. |
| invariant / `safety` | A property that must hold in every reachable state. |
| **mutant** (`*_mutant_*`) | A copy of the model with one control removed that must violate the property guarding it; proves the check can detect the bug. Not system behaviour. Planned: "negative control". |
| **witness** (`notAllDone`, `notAllSettled`) | A property meant to be violated; its violation is an example run showing the protocol can finish. Planned: "reachability example". |
| **ghost** variable | Bookkeeping used only by checks, not system state. Planned: "check-only variable". |
| scenario / `*Test` | A scripted run with expected values at fixed points. |
| **ordinal (0-based)** | A rank, sequence number or entity id counted from 0: the first is 0. Every id universe in `models/` is 0-based (`idsOf`); "none" is a named negative constant (`NO_HOST`, `NO_KEY`, ...), never 0 (D-121). Not "index" or "position" where an ordinal is meant. |
| gate (CI) | `devenv shell -- veridian-spec-check`, which must pass before a commit touching `specs/` or `models/`. |

### Single sourcing and assurance (D-127)

| Term | Reviewer | Meaning |
|---|---|---|
| structure | engineering, domain | Entities, their fields, status values (enums), relations between entities, and the vocabulary that names them. Defined once, in Allium (D-127 part 1). |
| behaviour | engineering | Actions, guards and effects, interleavings, fault rules, safety and progress properties. Defined once, in Quint where a model exists (D-127 part 1). |
| single source of truth | engineering | Each fact is written in exactly one file; every other copy is generated from it and checked for staleness. |
| projection (of an entity) | engineering | The Quint type derived from an Allium entity: ids as bounded integers, fields the protocol does not read dropped, by a declared mapping. `models/entities.qnt` is still hand-written (policy section 11). |
| model | engineering | A Quint state machine in `models/` (policy section 1). |
| spec | all | An Allium file in `specs/`. |
| obligation | engineering | One test obligation produced by `allium plan`, one per `requires` clause and per rule (policy section 10). |
| conformance evidence | engineering, audit | Tests that show the Elixir or Julia code follows a model or spec on the cases run. Not a proof of the code. |
| trace replay | engineering | A model trace driven through the real code by an adapter (policy section 7). |
| trace validation | engineering | The reverse of replay: events recorded from a real run are checked against the model's step relation. Planned, not built (D-127 part 6). |
| runtime monitor | engineering | A model invariant evaluated as an assertion over the projected real state during a test run. Planned, not built (D-127 part 6). |
| exhaustive check | engineering | Every reachable state of a bounded instance visited (TLC, Apalache, Veil), as opposed to random simulation. Not in the default gate (policy section 5). |
| inductive invariant | engineering | An invariant that holds initially and is preserved by every step; proves safety for all depths of the instance. Not yet tried in this repository (D-127 section 1.1). |
| canonical encoding | engineering | One byte string per value, so equal values hash equal across implementations. `VeridianCanonical` (`sha256_v1`, D-075). |
