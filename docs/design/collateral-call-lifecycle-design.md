# Collateral call lifecycle: design note for spec 32c and `collateral_call.qnt` (plan step 7)

Status: design note, 2026-12-22, by an advisor agent. Not a decision. The answers to section G are DECIDED by D-144
(each G-n below is marked DECIDED D-144). The rulings of section H stay PROPOSED until the owner confirms or reverses
them. Plan step 7 (specs 32c and 32c-b, model `collateral_call.qnt`) is built; see `open-tasks.md`. It prepares plan step 7 of
`collateral-management-plan.md` (section 4). Marks: [V] verified, with file:line; [I] inferred.

Fixed by the owner, not reopened here: Veridian is an independent check that records the collateral calls it computes,
issues none and makes no external call (D-139 (1), `decisions.md:118` [V]); the bank may receive and post (D-141,
`decisions.md:116` [V]); slice 1 is variation margin, one netting set, one CSA. So every lifecycle event (issued,
agreed, disputed, settlement instructed, confirmed, failed, balance) is a recorded external input, never an action
Veridian takes.

## A. Scope, and what is Quint-modelled versus Allium only

Where the lifecycle starts today [V]:
- The stored result of the `collateral:vm_collateral_call` node is `result_record` (`julia/VeridianCollateral/src/records.jl:128-157`):
  `outcome`, `payer`, `amount`, the figures of 32b and the rejections. It holds no `agreement_ref`, no `valuation_date`
  and no `known_at` (`records.jl:11`): those are the node's inputs (`agreement`, `valuation_date`, as_of;
  `julia/VeridianWorker/src/CollateralModels.jl:17-20`). A lifecycle record therefore links to the node's calc_id and
  takes agreement and valuation date from the node inputs.
- The control plane has no collateral code (as of 2026-12-22, before plan step 8): no file under `control_plane/lib` mentions collateral or margin
  (search, 0 files) [V]. No collateral call record, Ash resource or adapter exists yet.
- No feed can deliver collateral data: spec 32 open question on the feed kind (`32-collateral-agreements.allium:428`) [V].
  Until it is closed, lifecycle events come from fixtures and the replay adapter only.

Split, checked against policy sections 1, 2 and 11 (`spec-and-model-policy.md`):

| Concern | Where | Why |
|---|---|---|
| Collateral call status changes, supersede, cancel | Quint + Allium contract | events from the source interleave, repeat and get lost |
| Collateral settlement: instructed, confirmed (lost, twice, before its instruction), failed, re-instructed | Quint + Allium contract | the plan's cases (`collateral-management-plan.md:89-92`) [V] |
| Dispute RECORDING: disputed amount, undisputed amount that still moves | Quint + Allium contract | see disagreement below |
| Dispute RESOLUTION workflow (reason, evidence, portfolio reconciliation, who signs) | Allium only | linear workflow (policy `:89`, plan `:22`) [V] |
| Collateral balance versions arriving out of order, balance break | Quint + Allium contract | arrival order must not change the result |
| Check difference: reported collateral call amount against Veridian's computed amount (32b) | Allium only | pure function, no interleaving |
| Break ownership, explanation, escalation | spec 16 (`ReconciliationBreak`, `16-trade-and-reference-data.allium:182-204`) [V] | reused, not redefined |

DISAGREEMENT with the plan (`collateral-management-plan.md:92`, "Dispute and reconciliation stay Allium only") [V]: keep the
dispute resolution workflow and portfolio reconciliation in Allium only, but put the dispute's EFFECT in the model. Under
D-140 Q-07 the undisputed part of a disputed collateral call still moves (`decisions.md:117` [V]; assumption only). A dispute
therefore changes how much may settle, and it meets supersede and settlement in the same state. "No transfer counted
twice" and "balance equals the sum of settled transfers" cross it. A model without it cannot check them. Policy section
1 excludes linear workflows only; this part is not linear.

Agreed with policy section 11 [V `spec-and-model-policy.md:380-449`]: structure and contracts (statuses, allowed
transitions, `requires`/`ensures`, invariants) are written once in 32c; the transition system (handlers, network faults,
interleavings) is written once in `collateral_call.qnt`, authoritative for it. Until the contract compiler exists (NOT
BUILT), invariants are hand-copied into Quint and tagged both ways (policy section 3).

## B. The state machine

The tables of this section are superseded by section H where they differ (disputed -> settled is R-5, failed -> settled is R-2, and R-1 narrows "open" to issued and disputed for supersede); the corrected edge tables at the end of H are the ones the model and 32c follow.

Recommended object (owner question G-1, DECIDED D-144): the lifecycle record is the collateral call as the collateral system reports it,
keyed by the source's collateral call reference, linked to Veridian's computed result for comparison. Veridian's own computed collateral call
is never "issued" or "agreed": nobody agreed Veridian's figure.

Two entities, one per audience concept:

`CollateralCall.status` (reviewer: collateral operations):
```
issued    -> agreed | disputed | cancelled | superseded
disputed  -> agreed | cancelled | superseded
agreed    -> settled
terminal: settled, cancelled, superseded
```
`CollateralSettlement.status` (reviewer: collateral and settlement operations):
```
pending -> settled | failed
failed  -> pending          (re-instructed)
terminal: settled
```
"Open" collateral call = status in {issued, disputed, agreed}. A disputed collateral call keeps status `disputed` while its undisputed part
settles; it moves to `agreed` when the dispute is resolved with an agreed amount.

Events. Every external event is emitted by the collateral system adapter (actor `CollateralSystemAdapter`, permission
`collateral.lifecycle.record`, by analogy with `collateral.reference.record` in `32-collateral-agreements.allium:351`
[V]; the permission name is [I], new). Veridian emits nothing. Each event has a recording rule (happy path) AND an
exception rule: an event whose guard fails is recorded as a lifecycle exception, never dropped (no silent fallback).

| Event (Allium trigger) | Allium rule: `requires` / `ensures` | Quint action |
|---|---|---|
| `CollateralCallIssued(collateral_call_ref, agreement, valuation_date, payer, amount)` | requires no CollateralCall with collateral_call_ref; amount > 0. ensures CollateralCall created `issued`, linked to the 32b result of (agreement, valuation_date) at the latest known_at, if any. If an open collateral call has the same (agreement, payer, valuation_date): ensures it `superseded` when no settlement of it is pending or settled, else the new collateral call is also created `issued`, both stay open, and a `duplicate_open_collateral_call` exception is recorded (G-4) | `recordIssued` |
| `CollateralCallAgreed(collateral_call_ref)` | requires status = issued. ensures status = agreed, agreed_amount = amount | `recordAgreed` |
| `CollateralCallDisputed(collateral_call_ref, disputed_amount)` | requires status = issued; 0 < disputed_amount <= amount. ensures status = disputed, agreed_amount = amount - disputed_amount (Q-07: may settle) | `recordDisputed` |
| `DisputeResolved(collateral_call_ref, agreed_amount)` | requires status = disputed; settled sum <= agreed_amount <= amount (G-8). ensures status = agreed, agreed_amount set; status = settled at once when the settled sum equals it | `recordResolved` |
| `CollateralCallCancelled(collateral_call_ref)` | requires status in {issued, disputed}; no settlement pending or settled. ensures status = cancelled | `recordCancelled` |
| `SettlementInstructed(settlement_ref, collateral_call_ref, amount)` | requires collateral call status in {agreed, disputed}; amount > 0; amount <= agreed_amount - sum of its non-failed settlements. ensures CollateralSettlement created `pending`; applies a parked confirmation for settlement_ref | `recordInstructed` |
| `SettlementConfirmed(agreement, settlement_ref, confirmation_ref, settlement_date)` (the agreement is carried for the parked row, G-6) | requires settlement `pending` or `failed` (G-7). ensures status = settled, settled_on set; the collateral call becomes `settled` when its status is agreed and the settled sum = agreed_amount. Unknown settlement_ref: parked (G-6). Already settled with the same confirmation_ref: no change (idempotent) | `recordConfirmed` |
| `SettlementFailed(settlement_ref)` | requires status = pending. ensures status = failed. On a settled settlement: `conflicting_settlement_event` exception, nothing reversed (G-7) | `recordFailed` |
| `SettlementReinstructed(settlement_ref)` | requires status = failed and collateral call status agreed or disputed (R-11). ensures status = pending, instruction_count + 1 (G-9; named `attempt` until D-146 G-Q6) | `recordReinstructed` |
| `CollateralBalanceReported(agreement, effective date, known_at, amount)` | ensures an input version (spec 01); the balance break of each affected date re-evaluated | `recordBalance` |
| internal, after each rule above | ensures 16 `ReconciliationBreak` kind `value_mismatch` open exactly while reported and derived balances differ | part of each handler |

Vocabulary block for 32c and the model (reviewer, meaning; NEW unless noted):
- collateral call (finance, operations; existing, `vocabulary.md:75` [V]): here the collateral call as reported by the collateral
  system. Veridian's figure is the "computed collateral call" of 32b.
- collateral call reference (operations): the collateral system's identifier of a collateral call.
- issued, agreed, disputed, cancelled (collateral operations): the collateral call was sent; accepted in full; contested in part
  or in full; withdrawn by the source.
- superseded (governance; existing, `vocabulary.md:239` [V]): Veridian's record of a collateral call replaced by a newer reported
  collateral call for the same agreement, payer and valuation date. Operations term: "replaced collateral call". Not "cancelled".
- disputed amount, undisputed amount (finance, operations): the contested part; the rest, which still moves (Q-07).
- agreed amount (operations): the amount the parties accept for settlement: full on agreement, undisputed on a dispute,
  the resolved amount after resolution.
- collateral settlement (finance, operations; existing, `vocabulary.md:93` [V]): one confirmed transfer of collateral
  for a collateral call. Its status `settled` means the transfer is confirmed, NOT protocol completion (other models' witnesses
  `notAllSettled`, `vocabulary.md:259` [V]). In `collateral_call.qnt` no property uses bare "settled" for completion.
- pending, failed, re-instructed (settlement operations): instructed and awaiting confirmation; reported as failed;
  instructed again after a fail.
- confirmation reference (operations): the source's identifier of one settlement confirmation; the idempotency key.
- parked confirmation (operations): a confirmation received before its instruction, held until the instruction arrives.
- collateral balance (finance, operations; existing, `vocabulary.md:85` [V], "cash held under one agreement, in one
  currency"): extended to signed cash, held positive, posted negative, as B in 32b with haircut 0 for base-currency cash.
- derived balance (operations): opening balance plus the signed sum of settled collateral settlements up to a date.
- balance break (operations): a 16 `ReconciliationBreak` of kind `value_mismatch` between the reported and the derived
  balance. Not a new break entity.
- lifecycle exception (operations): a recorded event that no rule can apply (duplicate open collateral call, event for a terminal
  collateral call, conflicting settlement event, amount above the agreed amount).
- payer (existing, `vocabulary.md:91` [V]): replaces the plan's "direction" in every key. One name per concept.

Clashes [V]: "settled" (above); "allocation" (`vocabulary.md:92,185`): not used, collateral allocation is out of scope;
"threshold": not used in 32c (CSA threshold stays in 32b); "pending" also names a P&L run state (`pnl_explain.qnt`, type
`PSt`) [V]: different file, qualified by the entity; "supersede" means the same as in release and P&L models.

## C. Invariants

Notation: open(c) = c.status in {issued, disputed, agreed}; settled_sum(c) = sum of amounts of c's settlements with
status settled; sign(payer) = +1 for counterparty (collateral moves to the bank), -1 for bank.

| Name | Statement | Allium | Quint |
|---|---|---|---|
| `NoTransferCountedTwice` | each settlement is added to the derived balance at most once, and exactly once iff its status is settled (ghost `countedTimes`) | invariant | val |
| `BalanceIsSumOfSettled` | derived balance = opening + sum over settled settlements of sign(payer) x amount | invariant | val |
| `OneOpenCollateralCallPerKey` | for each (agreement, payer, valuation_date): at most one open collateral call, OR a `duplicate_open_collateral_call` exception is recorded for that key | invariant | val |
| `SettledWithinAgreed` | for every collateral call: sum of non-failed settlement amounts <= agreed_amount <= amount | invariant | val |
| `CollateralCallSettledExactly` | two implications: settled implies agreed_amount > 0 and settled_sum(c) = agreed_amount; agreed implies settled_sum(c) != agreed_amount. A disputed collateral call whose settled sum equals its undisputed amount stays disputed (D-140 Q-07) | invariant | val |
| `SettlementNeverReversed` | a settlement once settled stays settled (ghost set `everSettled` contained in settled) | invariant | val |
| `SupersededLeavesNoTransfer` | a superseded or cancelled collateral call has no pending and no settled settlement | invariant | val |
| `UndisputedAmountMoves` | a disputed collateral call may have settled settlements; their sum <= amount - disputed_amount | invariant | val (with the mutant of D) |
| `ConfirmationNeverLost` | every delivered confirmation is applied, parked, or an exception (ghost `delivered`) | invariant | val |
| `BalanceBreakIffMismatch` | for each date with a reported balance: a balance break is open iff the reported balance resolved by spec 01 (`resolve_version`, `01-bitemporal-data.allium:365-368` [V]) differs from the derived balance at that date, whatever the arrival order | invariant | val |
| `StatusTransitionsAllowed` | every status change is an edge of the two graphs of B | `transitions` blocks | step property via ghost previous status; ladder step 2, `spec-and-model-policy.md:409` [V] (until built, hand-written) |
| `CheckDifferenceShown` | a collateral call linked to a computed result carries amount - computed amount, and the payers match or a difference is listed | invariant | none (no interleaving) |
| `ExceptionsNamed` | every lifecycle exception names the event, the reference and the reason | invariant | none |

Added by this note (not in the plan): `SettledWithinAgreed`, `SupersededLeavesNoTransfer`, `ConfirmationNeverLost`,
`SettlementNeverReversed`, `BalanceBreakIffMismatch` (replaces a literal "balance equals the sum of settled transfers"
if G-2 keeps the feed authoritative: Veridian does not own the balance, so the equality is a reconciliation, not a
law).

## D. The Quint model `models/collateral/collateral_call.qnt`

Header: Vocabulary block as in B, authority line, what is and is not modelled, mutant list (house style of
`models/risk/pnl_explain.qnt:1-23` [V]). One module `collateral_call` with `const MUTANT: str`, instances below.

Projection (declared in the header until the generator exists, policy `:382-388` [V]): one agreement (the two demo books
are two agreements that share nothing, so one suffices [I]); amounts in whole rounding units (10,000 USD); cash only;
dropped: collateral call reference strings, dispute reasons, pools, haircuts, known_at except for balance versions.

Id universes (0-based, D-121). Add to `models/entities.qnt` (pattern of `entities.qnt:43-82` [V]):
`type CollateralCallId = int`, `type CollateralSettlementId = int`, `pure val NO_COLLATERAL_CALL = -1`,
`pure val NO_SETTLEMENT = -1`, `collateralCallsOf(count)`, `settlementsOf(count)`, registry lines
`// universe: COLLATERAL_CALLS CollateralCallId` and `// universe: SETTLEMENTS CollateralSettlementId`.
Valuation dates are day ordinals `VALUATION_DATES = idsOf(2)` (0 is the first day). Name id variables `collateralCallId`,
`settlementId` so the lint's camelCase `Id` rule sees them (`spec-check.nix:239-240` [V]).

Types: `Payer = Counterparty | Bank` (32b `TransferPayer`, `32b-variation-margin.allium:103` [V]);
`CollateralCallStatus = NotReported | Issued | Agreed | Disputed | CollateralCallSettled | Cancelled | Superseded`;
`SettlementStatus = NotInstructed | Pending | TransferSettled | Failed`. The two "settled" constructors are qualified
because constructor names are assumed unique within a module [I]; the header maps them to the Allium value `settled`.
`NotReported` and `NotInstructed` are model-only values (before the first event), declared in the header.

State:
- `collateralCalls: CollateralCallId -> { status, payer, valuationDate, amount, disputedAmount, agreedAmount }`.
- `settlements: CollateralSettlementId -> { status, collateralCallId, amount, settledOn, instructionCount }` (`collateralCallId: NO_COLLATERAL_CALL`
  before instruction).
- `network: Set[Event]`: events the source has sent. Delivery keeps the event (so it can arrive twice); `drop` removes
  it (lost); the source may send again. Fault budget `MAX_FAULTS` counts drops and duplicate deliveries.
- `parked: Set[CollateralSettlementId]`, `balanceVersions: Set[{ valuationDate, knownAt, amount }]`,
  `breakOpen: int -> bool` (by date), `exceptions: Set[{ kind, key }]`.
- ghosts: `countedTimes: CollateralSettlementId -> int`, `everSettled`, `delivered`, `prevStatus`.

Actions (`nondet` picks, so traces replay, policy section 6 step 5): source side `sendIssued`, `sendAgreed`,
`sendDisputed`, `sendResolved`, `sendCancelled`, `sendInstructed`, `sendConfirmed`, `sendFailed`, `sendReinstructed`,
`sendBalance`; network `deliver(e)` (dispatches to the handler of B), `drop(e)`; `step` = any of them. Handlers carry the
`// spec:` tags; the source actions carry none (they are the environment).

Instance parameters: `MUTANT`, `OPENING_BALANCE` (0), `MAX_AMOUNT` (3 units), `MAX_FAULTS` (2), sizes
`collateralCallsOf(3)`, `settlementsOf(3)`. Expected size under 500 lines with the scenarios in a separate file
(file size caps: policy section 8, known gap 2, models about 500 lines).

Witnesses (must be violated): `notCollateralSettled` (some collateral call reaches settled), `notSuperseded`,
`notSettledAfterFail` (a failed settlement later settles), `notParkedApplied`, `notBreakCleared` (a balance break opens,
then clears after a late confirmation), `notBothPayersOneDay` (collateral calls by both payers on one valuation date).

Scenarios (`models/collateral/collateral_call_scenarios.qnt`, module `collateral_call_tests` importing the model with
`MUTANT = ""`, plus one module per scenario-only mutant), each one `quint test` run:
`duplicateConfirmationTest`, `lostConfirmationResentTest`, `confirmationBeforeInstructionTest`, `failThenRetryTest`,
`lateFailAfterSettledTest`, `supersedeOpenCollateralCallTest`, `supersedeRefusedWhenPendingTest`, `undisputedMovesTest`,
`balanceOutOfOrderTest` (version for date 1 arrives before date 0's correction), `bothPayersOneDayTest` (story S-08,
S-09 of `collateral-scenarios.md:249-252` [V]).

Negative controls (each `collateral_call_mutant_<name>` is an instance with `MUTANT = "<name>"`; each removes one control):

| Mutant | Change | Must fail |
|---|---|---|
| `count_duplicate` | confirmation applied again on a settled settlement | `noTransferCountedTwice` |
| `no_supersede` | a new collateral call never supersedes | `oneOpenCollateralCallPerKey` |
| `supersede_pending` | supersede ignores pending settlements | `supersededLeavesNoTransfer` |
| `fail_reverses` | a late fail returns settled to failed | `settlementNeverReversed` |
| `drop_early_confirmation` | a confirmation with no instruction is discarded | `confirmationNeverLost`; scenario `confirmationBeforeInstructionTest` |
| `stale_break` | the break is not re-evaluated on a confirmation | `balanceBreakIffMismatch` |
| `arrival_order` | the balance version arriving last wins, not spec 01 resolution | `balanceBreakIffMismatch`; scenario `balanceOutOfOrderTest` |
| `undisputed_held` | nothing settles while disputed (the opposite of Q-07) | scenario `undisputedMovesTest` |
| `over_instruct` | the instruction guard on the agreed amount is removed | `settledWithinAgreed` |

How the gate registers them [V `spec-check.nix:103-144, 320-322, 360-371, 505-513`]: `model_path` finds
`models/*/<stem>.qnt`, so the new group directory `models/collateral/` needs no change there. Every `.qnt` is
typechecked by the loop at `:320-322`. Lines to add to `veridian-quint-check`, before `echo "models: all checks as
expected"` (`:515`):
```
# Collateral call lifecycle (spec 32c, D-144). Each mutant removes one control.
must_hold collateral_call collateral_call safety
must_fail collateral_call collateral_call_mutant_count_duplicate noTransferCountedTwice
must_fail collateral_call collateral_call_mutant_no_supersede oneOpenCollateralCallPerKey
must_fail collateral_call collateral_call_mutant_supersede_pending supersededLeavesNoTransfer
must_fail collateral_call collateral_call_mutant_fail_reverses settlementNeverReversed
must_fail collateral_call collateral_call_mutant_drop_early_confirmation confirmationNeverLost
must_fail collateral_call collateral_call_mutant_stale_break balanceBreakIffMismatch
must_fail collateral_call collateral_call_mutant_arrival_order balanceBreakIffMismatch
must_fail collateral_call collateral_call_mutant_over_instruct settledWithinAgreed
must_fail collateral_call collateral_call notCollateralSettled
(one must_fail per remaining witness)
must_pass_tests collateral_call_scenarios collateral_call_tests
must_fail_test collateral_call_scenarios collateral_call_tests_drop_early_confirmation confirmationBeforeInstructionTest
must_fail_test collateral_call_scenarios collateral_call_tests_arrival_order balanceOutOfOrderTest
must_fail_test collateral_call_scenarios collateral_call_tests_undisputed_held undisputedMovesTest
```
`must_fail` passes only on a printed `[violation]` (`:109-117`); `must_fail_test` only on QNT508 (`:135-144`); any other
error fails the gate. A control that random runs miss gets a fixed `--seed=` (with `--backend=rust`, as host_supply,
`:484-504`), found by the implementer and rerun three times before it is committed.

Other gate edits [V]:
- `spec-check.nix:189` `entities_migrated`: add `collateral_call` (the scenario file imports entities through the model).
- `spec-check.nix:262` ordinal lint, `universe` rule: the universe names are a fixed list, not read from the registry;
  add `COLLATERAL_CALLS|SETTLEMENTS`. Its self-test (`:286-318`) needs no new control (rule class unchanged).
- Format: `alejandra spec-check.nix` (project rules).

Commands (from the worktree root, one at a time) and expected result:
```
nice -n 10 devenv shell -- quint typecheck models/collateral/collateral_call.qnt          # no error
nice -n 10 devenv shell -- quint run models/collateral/collateral_call.qnt --main=collateral_call \
  --invariant=safety --max-samples=20000 --max-steps=60                                # [ok] no violation
nice -n 10 devenv shell -- quint run models/collateral/collateral_call.qnt \
  --main=collateral_call_mutant_count_duplicate --invariant=noTransferCountedTwice \
  --max-samples=20000 --max-steps=60                                                   # [violation]
nice -n 10 devenv shell -- quint test models/collateral/collateral_call_scenarios.qnt --main=collateral_call_tests  # N passing
nice -n 10 models/trace_check.sh                                                       # consistent both ways
nice -n 10 devenv shell -- veridian-spec-check                                         # ends "models: all checks as expected"
```

## E. Spec `specs/collateral/32c-collateral-call-lifecycle.allium` (outline)

Stem: 32d reserves "32c for the collateral call lifecycle" (`32d-collateral-call-rejections.allium:5-6` [V]); the plan's title
"32c collateral calls" (`collateral-management-plan.md:86`) is the same file. Header as in 32b: Scope, Includes, Excludes
(the computed collateral call: 32b; rejections: 32d; pool value: 32e; terms and inventories: 32; break handling: 16), Dependencies
(01, 16, 32, 32b), ASSUMED (Q-07, D-140), Decision trail (D-139, D-141, D-144), Vocabulary block of B.

Imports: `use "./32b-variation-margin.allium" as vm` (for `vm/VariationMarginResult`, `vm/TransferPayer`),
`use "./32-collateral-agreements.allium" as agr`, `use "../data/16-trade-and-reference-data.allium" as ref`,
`use "../data/01-bitemporal-data.allium" as data`. Nothing of 32b, 32d or 32e is restated: 32c reads the result and
names its fields.

Entities: `CollateralCall` (collateral_call_ref, agreement, valuation_date, payer: vm/TransferPayer, amount, disputed_amount?,
agreed_amount?, check_result: vm/VariationMarginResult?, check_difference: Decimal?, status, `transitions status` as
in B, recorded_at); `CollateralSettlement` (settlement_ref, collateral_call, amount, instruction_count, confirmation_ref?,
settled_on?, status, `transitions status`); `LifecycleException` (event, reference, kind: duplicate_open_collateral_call |
event_for_terminal_collateral_call | conflicting_settlement_event | amount_above_agreed | unmatched_event, recorded_at). Value:
`CollateralBalanceVersion` content of the balance input series (01). The balance break is a 16 `ReconciliationBreak`
(`kind: value_mismatch`, `16-trade-and-reference-data.allium:185` [V]).

Rules (each covered one carries `-- model: collateral_call.<action>`; the model action carries
`// spec: 32c-collateral-call-lifecycle#<Rule>`): `RecordCollateralCallIssued` (`recordIssued`), `RecordCollateralCallAgreed`,
`RecordCollateralCallDisputed`, `RecordDisputeResolved`, `RecordCollateralCallCancelled`, `RecordSettlementInstructed`,
`RecordSettlementConfirmed`, `RecordSettlementFailed`, `RecordSettlementReinstructed`, `RecordCollateralBalance`,
`ReevaluateBalanceBreak`; and one exception rule per event (`RecordLifecycleException`, `requires` the negation of the
happy guard). Rules no model covers: `LinkComputedResult`, `ShowCheckDifference`, the dispute resolution workflow
(reason, evidence, owner).

Invariants: those of C, each with its `-- model:` tag where the Quint column has one. Surface:
`CollateralCallLifecycleIntake` facing `CollateralSystemAdapter` (provides the events of B). Open questions: the
unanswered items of G, and the feed kind (32 `:428`).

Ripple edits after 32c exists [V]: `tools/spec-index.sh` regenerates `docs/spec-index.md` (checked by the gate,
`spec-check.nix:558`); 32c declares `transitions`, so `elixir tools/spec_diagrams.exs` writes a new diagram under
`docs/diagrams/` (checked, `spec-check.nix:559, 576-591`); the comment at `32-collateral-agreements.allium:329-330`
("Changed by collateral settlement in 32c") must follow G-2; policy section 1 table gets a row, `models/README.md` a
section, `decisions.md` D-144 (policy section 6 step 4).

## F. Build order (one Haiku agent per task; tests and controls first; `nice -n 10` everywhere)

0. Main agent, after the owner answers G: D-144 in `decisions.md`; this note amended.
1. Vocabulary. Edits: `docs/design/vocabulary.md` (collateral section). Adds the terms of B; no other file.
2. Entities. Edits: `models/entities.qnt`, `spec-check.nix` (lint universe list `:262` only). Run
   `devenv shell -- quint typecheck models/entities.qnt` and `veridian-quint-check` up to the lint (expect clean).
3. Model skeleton and controls first. Edits: `models/collateral/collateral_call.qnt` (types, state, init, invariants,
   witnesses, instance modules, handlers as stubs that never fire), `models/collateral/collateral_call_scenarios.qnt`.
   Expect: typecheck passes; every scenario FAILS (shown in the report).
4. Handlers. Edits: the two model files. Expect: scenarios pass; `safety` holds at 20000 runs; witnesses violated.
5. Mutants and gate. Edits: the model files (MUTANT branches), `spec-check.nix` (lines of D, `entities_migrated`).
   Expect: each `must_fail` prints `expected violation`; seeds recorded. `alejandra spec-check.nix`.
6. Spec 32c. Edits: `specs/collateral/32c-collateral-call-lifecycle.allium`, the `// spec:` tags in `collateral_call.qnt`.
   Run `devenv shell -- allium check specs/*/*.allium` (no diagnostic) and `models/trace_check.sh` (consistent).
7. Ripple. Edits: `docs/spec-index.md` (by the script), `docs/diagrams/` (by the script),
   `specs/collateral/32-collateral-agreements.allium:329-330`, `docs/design/spec-and-model-policy.md` section 1 table,
   `models/README.md`. Run the two generators, then the full `veridian-spec-check`.
8. Independent audit (not the author of 3 to 7): model against 32c against this note and D-144; report verified versus
   inferred. Main agent: final gate, commit, merge.
Plan step 8 (control-plane records, adapter, trace replay with mutant traces, policy section 7) follows, not in step 7.

## G. Open design questions for the owner

Status: G-1 to G-10 are DECIDED by D-144 (the answer recorded there; the default text below is the recommendation that the
build used). Already decided, not asked: the undisputed part of a disputed collateral call still moves (D-140 Q-07, assumption,
`decisions.md:117` [V]). The model encodes it; mutant `undisputed_held` keeps the alternative as a control.

- G-1 DECIDED D-144. What is the lifecycle record? [Default: the collateral call as the collateral system reports it, keyed by its collateral call
  reference, linked to Veridian's computed result (32b) by agreement and valuation date (latest known_at); the amount
  difference is shown and the payer is compared (`payer_differs`), not a state.] Consequence: Veridian needs a lifecycle feed (32 open question, feed kind); until then the
  lifecycle is driven by fixtures only. The alternative (Veridian's computed collateral call goes through agreed and settled)
  would record agreement with a figure nobody was sent.
- G-2 DECIDED D-144. Is the collateral balance the received feed, or derived from recorded settlements? [Default: the feed is
  authoritative (D-042: Veridian is never the system of record); Veridian keeps a derived balance and raises a 16
  balance break when they differ.] Consequence: "balance equals sum of settled transfers" becomes `BalanceBreakIffMismatch`;
  the comment `32-collateral-agreements.allium:329-330` changes; 32b keeps reading the inventory feed.
- G-3 DECIDED D-144. Does the balance (inventory) feed include collateral in transit (instructed, not confirmed)? [Default: settled
  only; pending settlements listed beside the next day's check, not netted.] Consequence: the next day's computed collateral call
  can repeat a pending amount; the statement shows it. [I]: market feeds differ.
- G-4 DECIDED D-144. Supersede rule for a new collateral call with the same agreement, payer and valuation date. [Default: it supersedes an open
  collateral call with no pending or settled settlement; otherwise both stay and a `duplicate_open_collateral_call` exception is recorded.]
  Consequence: `OneOpenCollateralCallPerKey` allows two open collateral calls only with the exception recorded.
- G-5 DECIDED D-144. A collateral call for a later valuation date while an earlier one is open (a different key). [Default: independent; no
  automatic supersede; the source cancels if it wants.] Consequence: two open collateral calls for one agreement are normal; an
  automatic rule would act for the source.
- G-6 DECIDED D-144. Who is the source of a settlement confirmation, and what if it arrives before its instruction? [Default: the
  collateral system feed (it carries custodian and payment confirmations; Veridian reads no custodian or payment system,
  D-047); an early confirmation is parked and applied on the instruction; still unmatched at the end of the valuation day,
  an `unmatched_event` exception.] Consequence: time is not modelled, so the end-of-day rule is Allium only. The confirmation event carries its agreement, so the parked row is scoped by agreement; an instruction applies only parked rows that are not unmatched.
- G-7 DECIDED D-144. A failure reported after a confirmation (or a second confirmation with another confirmation reference).
  [Default: nothing is reversed; a `conflicting_settlement_event` exception; a reversal needs its own event, not in
  slice 1.] Consequence: `SettlementNeverReversed` holds.
- G-8 DECIDED D-144. Bounds of a resolved dispute amount. [Default: settled sum <= agreed amount <= collateral call amount; outside, an
  `amount_above_agreed` exception.] Consequence: a resolution above the collateral call needs a new collateral call.
- G-9 DECIDED D-144. Retry after a fail: same settlement record re-instructed, or a new settlement? [Default: same record, its
  instruction count increased by 1 (`instruction_count`, a count, not an ordinal; named "attempt" until D-146 G-Q6),
  one settlement reference per transfer.] Consequence: `NoTransferCountedTwice` keys on the settlement.
- G-10 DECIDED D-144. Two legs or one net transfer (32b open question, `32b-variation-margin.allium:421` [V]) changes how many collateral calls
  share a valuation date. [Default: keep one net transfer in 32b; the lifecycle key includes payer anyway, so split
  legs need no change here.] Consequence: the witness `notBothPayersOneDay` is reached through supersede or two collateral calls.

## Not verified

- Whether Quint allows the same constructor name in two sum types of one module (assumed not; names qualified) [I].
- Run time of the new checks; seeds for the controls are unknown until run.
- Market practice behind every default of G is [I]; no CSA or operations text is in the repository.
- `allium` syntax for an optional field guarded by status (`when status = ...`) is taken from
  `specs/access/04b-break-glass.allium:29-38` [V], not tried for 32c.
- How the replay adapter of plan step 8 will feed lifecycle events (no feed kind exists): not designed here.

## H. Rulings made while building

Made by the author of `models/collateral/collateral_call.qnt` (task 5 of section F). Each is PROPOSED: the owner
confirms or reverses it. Sections A to G are unchanged; where a ruling changes a table of section B, the corrected
table is below and replaces the one in B for the model.

- PROPOSED R-1 Supersede applies only to issued and disputed collateral calls with no pending or settled settlement. An agreed open
  collateral call with the same agreement, payer and valuation date is not superseded: the new collateral call is recorded and a
  `duplicate_open_collateral_call` exception is raised (G-4 narrowed). Reason: section B has no agreed -> superseded edge.
- PROPOSED R-2 A confirmation may settle a failed settlement (`failed -> settled`), as G-7 requires "pending or failed".
  Section B listed only `pending -> settled`.
- PROPOSED R-3 Re-instruction (`reinstructed`) checks the instruction bound again: the live sum (pending and settled,
  failed excluded) plus the settlement's amount must stay within the agreed amount. Otherwise an `amount_above_agreed`
  exception and the settlement stays failed.
- PROPOSED R-4 An instruction that finds a parked confirmation for its settlement applies it at once: the settlement
  becomes settled, and the collateral call becomes settled if the settled sum equals the agreed amount.
- PROPOSED R-5 A dispute resolution whose settled sum already equals the resolved agreed amount moves the collateral call straight
  from disputed to settled (`disputed -> settled`), not through agreed.
- PROPOSED R-6 A repeat of an instruction for the same settlement, collateral call and amount changes nothing and raises no
  exception. A different instruction for a known settlement is a `conflicting_settlement_event` exception.
- PROPOSED R-7 A repeat of a parked confirmation (same settlement and confirmation reference) changes nothing and raises
  no exception. A second, different confirmation for a parked settlement is an exception, and only the first is parked.
- PROPOSED R-8 A failed settlement is not counted in the live sum, so it frees room under the agreed amount (G-9).
- PROPOSED R-9 A confirmation for a failed or pending settlement whose collateral call is no longer agreed or disputed (cancelled or
  superseded after the fail) is an exception and is not applied. Section B does not say this; the owner decides whether
  a late confirmation should instead be applied and raise a break.
- PROPOSED R-10 A balance version for a date with the same known_at as the applied one replaces it (ties go to the later
  arrival). Spec 01 is silent on ties; the owner confirms or names a tie rule.
- PROPOSED R-11 A re-instruction (`reinstructed`) is accepted only when the collateral call is still agreed or disputed (the model's
  `hReinstructed` guard; 32c-b `RecordSettlementReinstructed`). A failed settlement whose collateral call was cancelled or superseded
  is not re-instructed.
- PROPOSED R-12 The exception kind for an instruction or re-instruction whose collateral call is not agreed or disputed is
  `event_not_applicable`. A bound failure on an agreed or disputed collateral call keeps `amount_above_agreed`, and a conflicting
  instruction for a known settlement keeps `conflicting_settlement_event`. The model records only accept or refuse, so the
  kinds are a spec ruling on the same handler.

Corrected edge tables (PROPOSED; the model's `collateralCallEdgeOk` and `settEdgeOk` in `collateral_call_defs.qnt` implement these):

```
CollateralCall.status (created as issued by the first event)
issued    -> agreed | disputed | cancelled | superseded
disputed  -> agreed | settled (R-5) | cancelled | superseded
agreed    -> settled
terminal: settled, cancelled, superseded

CollateralSettlement.status
(created) -> pending | settled (R-4: a parked confirmation applied at instruction)
pending   -> settled | failed
failed    -> pending (re-instructed) | settled (R-2)
terminal: settled
```

Mutant semantics chosen for the ten controls (section D; each is one branch on `MUTANT`, so the reader can check it):
- `count_duplicate`: a repeat delivery of a settled settlement's confirmation adds it to the derived balance again.
- `no_supersede`: a new collateral call never supersedes; the earlier open collateral call stays open with no exception recorded.
- `supersede_pending`: supersede ignores pending settlements (a disputed collateral call with a pending transfer is superseded).
- `fail_reverses`: a fail reported after settlement sets the settlement to failed.
- `drop_early_confirmation`: a confirmation with no instruction is discarded with no parking and no exception.
- `stale_break`: the balance break of each date is not re-evaluated when a confirmation changes the derived balance.
- `arrival_order`: the balance version that arrives last is applied, not the greatest known_at.
- `undisputed_held`: a disputed collateral call's settlement cannot be instructed (the opposite of Q-07).
- `over_instruct`: the instruction bound on the agreed amount is not checked.

Of the ten mutants, four are caught by random runs at the gate's settings (`no_supersede`,
`drop_early_confirmation`, `arrival_order`, `over_instruct`; `must_fail`). Six are caught by a scenario only
(`count_duplicate`, `supersede_pending`, `fail_reverses`, `stale_break`, `undisputed_held`, `settle_early`; `must_fail_test`),
because random runs (20000 samples, 60 steps, no seed) do not reach them reliably: `settle_early` (a collateral call settles once its
settled sum is above 0, before the agreed amount) was caught in two of three runs. `notCollateralSettled` is reached by random
runs only in some runs, so the gate fixes `--seed=1` for it. "No amount" is the named sentinel `NO_AMOUNT` (-1), never 0; a
settled sum with no transfer stays 0.

## I. Open after the audit

Found by the independent audit of 2026-12-22 and not fixed in this round. Each is for the owner or a later task.

- `UndisputedAmountMoves` (32c, model `undisputedAmountMoves`) is only an upper bound: settled sum <= amount less
  disputed amount. Rename to `UndisputedAmountBounded` when convenient (Allium and Quint together, one name per concept).
- Tie rule for balance versions with the same known_at (R-10, owner: the owner of the rulings in H). The model takes the
  later arrival (`hBalance`, `>=`), while `specBreak` accepts any tied version. Make them match; the owner names the rule.
- Model abbreviations violate the no-private-coinage rule: handler prefix `h*` (`hIssued`, ...), `excFor`, `dupKeys`,
  `cs`, `ss`, `ct`, `es`, `ep`, `rc`, `pk`, `ex`, `ba`, `bo`, `sr`, `prevCalls`. Rename to full words in a later task.
- Naming split: Allium `settled` (collateral call and settlement status) against Quint `CollateralCallSettled` and `TransferSettled`. The Quint
  names assume constructor uniqueness within a module [I]; keep the Vocabulary entry that says so.
