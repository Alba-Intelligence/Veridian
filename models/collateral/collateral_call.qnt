// -*- mode: Quint -*-
//
// Collateral call lifecycle (spec 32c, D-144; design note
// docs/design/collateral-call-lifecycle-design.md, sections B to D).
//
// Vocabulary (reviewer: collateral operations and settlement operations):
// - collateral call: the collateral call as the collateral system reports it, keyed
//   by its collateral call reference (here CollateralCallId). Veridian's own figure is the computed
//   collateral call of 32b; it is never issued or agreed by Veridian.
// - issued, agreed, disputed, cancelled: the collateral call was sent; accepted in full;
//   contested in part; withdrawn by the source.
// - superseded: Veridian's record of a collateral call replaced by a newer reported
//   collateral call for
//   the same payer and valuation date (operations: "replaced collateral call"). Not cancelled.
// - agreed amount: the amount accepted for settlement: full on agreement, the
//   undisputed part on dispute, the resolved amount after resolution.
// - collateral settlement: one confirmed transfer of collateral for a collateral call. Its
//   status TransferSettled means the transfer is confirmed, NOT protocol
//   completion. No property here uses the bare word "settled" for completion.
// - pending, failed, re-instructed: instructed and awaiting confirmation; reported
//   as failed; instructed again after a failure.
// - confirmation reference (confRef): the source's identifier of one settlement
//   confirmation; the idempotency key.
// - parked confirmation: a confirmation received before its instruction, held
//   until the instruction arrives.
// - collateral balance: cash held under one agreement, counting settled collateral
//   only: pending settlements are not in it and are listed beside it. Derived balance
//   is the opening balance plus the signed settled transfers up to a date; a balance
//   break is a 16 ReconciliationBreak (value_mismatch) between reported and derived.
// - lifecycle exception: a recorded event that no rule can apply. Never dropped.
// - payer: Counterparty (collateral moves to the bank, sign +1) or Bank (sign -1).
//
// Authority (D-055): authoritative for the transition system (handlers, network
// faults, interleavings). The Allium contract 32c states the structure; the
// invariants here are hand-copied from section C of the design note and are
// tagged both ways once the contract compiler exists (policy section 3).
//
// Modelled: one agreement; two valuation dates (0 is the first); two payers;
// three collateral calls; three settlements; amounts in whole rounding units; cash only;
// the events of the back-office collateral management team's feed (D-144 G-2) over an unreliable network (send, deliver, drop, duplicate
// delivery) with a fault budget; balance versions arriving in any order.
// Dropped: collateral call and dispute reference strings, dispute reasons and evidence,
// pools, haircuts, times of day (the end-of-day "unmatched" rule is Allium only).
//
// Open rulings, each marked D-144 G-n in the handlers (design note section G):
// G-4 supersede of an open collateral call; G-6 parked confirmations; G-7 no reversal;
// G-8 bounds of a resolved amount; G-9 re-instruction keeps the record.
// Rulings added while building (not in the note, flagged for the owner):
// R-1 supersede applies to issued and disputed collateral calls only (the graph of section B
//     has no agreed -> superseded edge); an agreed open collateral call with the same key is a
//     duplicate_open_collateral_call exception.
// R-2 a confirmation may settle a failed settlement (section B lists only
//     pending -> settled; G-7 requires pending or failed).
// R-3 re-instruction re-checks the instruction bound (SettledWithinAgreed);
// R-4 an instruction finding a parked confirmation settles it; R-5 a resolution
// may settle the collateral call at once (disputed -> CollateralCallSettled).
//
// Mutants (one MUTANT branch each; the gate's instance has MUTANT = ""):
// count_duplicate (a repeat confirmation is counted again), no_supersede (a new
// collateral call never supersedes), supersede_pending (supersede ignores pending), fail_reverses
// (a late fail reverses a settlement), drop_early_confirmation (a parked
// confirmation is discarded), stale_break (no re-evaluation on confirmation),
// arrival_order (last arrival wins), undisputed_held (nothing settles while
// disputed), over_instruct (no agreed bound on instruction), settle_early (an agreed
// collateral call settles once its settled sum is above 0, before it reaches the agreed amount).

module collateral_call_model {
  import entities.* from "../entities"
  import collateral_call_defs.* from "./collateral_call_defs"

  const MUTANT: str
  const COLLATERAL_CALLS: Set[CollateralCallId]
  const SETTLEMENTS: Set[CollateralSettlementId]
  const DATES: Set[int]                  // valuation day ordinals, 0 first
  const AMOUNTS: Set[int]
  const CONF_REFS: Set[int]
  const BALANCE_VERSIONS: Set[BalVer]
  const OPENING_BALANCE: int
  const MAX_FAULTS: int                  // drops plus duplicate deliveries per run

  // State. Ghosts (not in the system): delivered, prevCollateralCalls, prevSettlements,
  // countedTimes, everSettled, everParked, everBroken, received.
  var collateralCalls: CollateralCallId -> CollateralCallRec
  var settlements: CollateralSettlementId -> SettRec
  var network: Set[Msg]                    // sent by the source, not yet dropped
  var delivered: Set[Msg]                  // ghost: every message delivered once
  var faults: int                          // drops plus duplicate deliveries so far
  var parked: Set[ConfirmedMsg]            // confirmations waiting for their instruction
  var excMsgs: Set[Msg]                    // messages that raised a lifecycle exception
  var dupKeys: Set[KeyRec]                 // keys with a duplicate_open_collateral_call exception
  var balApplied: int -> BalVer            // the version applied per date (knownAt NO_KNOWN_AT: none)
  var breakOpen: int -> bool               // the 16 balance break per date
  // countedTimes and everSettled are model bookkeeping, not spec fields (D-146 G-Q2): spec
  // 32c-b stores the derived balance as BalanceContribution rows (one per settled settlement,
  // unique by settlement, never deleted). The replay projects countedTimes(s) from the number
  // of BalanceContribution rows of s, and everSettled from the settlements with such a row.
  var countedTimes: CollateralSettlementId -> int   // ghost: times added to the derived balance
  var everSettled: Set[CollateralSettlementId]      // ghost: settlements ever settled
  var everParked: Set[CollateralSettlementId]       // ghost
  var everBroken: Set[int]                          // ghost: dates whose break was ever open
  var received: Set[BalVer]                         // ghost: every balance version delivered
  var prevCollateralCalls: CollateralCallId -> CollateralCallRec            // ghost: state before the last handler
  var prevSettlements: CollateralSettlementId -> SettRec

  // Helpers that read the model constants (the constant-free ones: collateral_call_defs.qnt).

  def collateralCallOrNone(cs: CollateralCallId -> CollateralCallRec, c: CollateralCallId): CollateralCallRec =
    if (COLLATERAL_CALLS.contains(c)) cs.get(c) else NONE_COLLATERAL_CALL

  def settledSum(ss: CollateralSettlementId -> SettRec, c: CollateralCallId): int =
    SETTLEMENTS.filter(s => ss.get(s).collateralCallId == c and ss.get(s).status == TransferSettled)
      .fold(0, (acc, s) => acc + ss.get(s).amount)

  // Settled or pending: counts against the agreed amount, and blocks cancel and supersede.
  def liveSum(ss: CollateralSettlementId -> SettRec, c: CollateralCallId): int =
    SETTLEMENTS.filter(s => ss.get(s).collateralCallId == c and
      (ss.get(s).status == Pending or ss.get(s).status == TransferSettled))
      .fold(0, (acc, s) => acc + ss.get(s).amount)

  def liveExists(ss: CollateralSettlementId -> SettRec, c: CollateralCallId): bool =
    SETTLEMENTS.exists(s => ss.get(s).collateralCallId == c and
      (ss.get(s).status == Pending or ss.get(s).status == TransferSettled))

  // R-1: supersede applies to issued and disputed collateralCalls with no pending or settled transfer.
  def supersedable(cs: CollateralCallId -> CollateralCallRec, ss: CollateralSettlementId -> SettRec,
                   x: CollateralCallId): bool =
    (cs.get(x).status == Issued or cs.get(x).status == Disputed) and (MUTANT == "supersede_pending" or not(liveExists(ss, x)))

  def signedOf(cs: CollateralCallId -> CollateralCallRec, ss: CollateralSettlementId -> SettRec,
               s: CollateralSettlementId): int =
    signOf(collateralCallOrNone(cs, ss.get(s).collateralCallId).payer) * ss.get(s).amount

  // Derived balance at date d: opening plus the signed settled transfers up to d.
  def derivedAt(cs: CollateralCallId -> CollateralCallRec, ss: CollateralSettlementId -> SettRec, d: int): int =
    SETTLEMENTS.filter(s => ss.get(s).status == TransferSettled and ss.get(s).settledOn <= d)
      .fold(OPENING_BALANCE, (acc, s) => acc + signedOf(cs, ss, s))

  // The same balance counted from the ghost counter (must equal derivedAt).
  def countedAt(cs: CollateralCallId -> CollateralCallRec, ss: CollateralSettlementId -> SettRec,
                ct: CollateralSettlementId -> int, d: int): int =
    SETTLEMENTS.filter(s => ss.get(s).settledOn <= d)
      .fold(OPENING_BALANCE, (acc, s) => acc + ct.get(s) * signedOf(cs, ss, s))

  def breaksOf(cs: CollateralCallId -> CollateralCallRec, ss: CollateralSettlementId -> SettRec,
               ba: int -> BalVer): int -> bool =
    DATES.mapBy(d => ba.get(d).knownAt != NO_KNOWN_AT and ba.get(d).amount != derivedAt(cs, ss, d))

  // Spec 01 resolution: the version with the greatest known_at for the date.
  def specBreak(rs: Set[BalVer], cs: CollateralCallId -> CollateralCallRec,
                ss: CollateralSettlementId -> SettRec, d: int): bool =
    rs.exists(v => v.valuationDate == d and
      rs.forall(w => w.valuationDate != d or w.knownAt <= v.knownAt) and
      v.amount != derivedAt(cs, ss, d))

  def collateralCallExact(cs: CollateralCallId -> CollateralCallRec, ss: CollateralSettlementId -> SettRec, c: CollateralCallId): bool =
    (cs.get(c).status != CollateralCallSettled or
      (settledSum(ss, c) == cs.get(c).agreedAmount and cs.get(c).agreedAmount > 0)) and
    (cs.get(c).status != Agreed or settledSum(ss, c) != cs.get(c).agreedAmount)

  // Initial state

  action init = all {
    collateralCalls' = COLLATERAL_CALLS.mapBy(c => NONE_COLLATERAL_CALL),
    settlements' = SETTLEMENTS.mapBy(s => NONE_SETT),
    network' = Set(),
    delivered' = Set(),
    faults' = 0,
    parked' = Set(),
    excMsgs' = Set(),
    dupKeys' = Set(),
    balApplied' = DATES.mapBy(d => { valuationDate: d, knownAt: NO_KNOWN_AT, amount: NO_AMOUNT }),
    breakOpen' = DATES.mapBy(d => false),
    countedTimes' = SETTLEMENTS.mapBy(s => 0),
    everSettled' = Set(),
    everParked' = Set(),
    everBroken' = Set(),
    received' = Set(),
    prevCollateralCalls' = COLLATERAL_CALLS.mapBy(c => NONE_COLLATERAL_CALL),
    prevSettlements' = SETTLEMENTS.mapBy(s => NONE_SETT),
  }

  // Assigns every state variable (run blocks need a complete assignment).
  action commit(cs: CollateralCallId -> CollateralCallRec, ss: CollateralSettlementId -> SettRec,
                pk: Set[ConfirmedMsg], ex: Set[Msg], dk: Set[KeyRec],
                ba: int -> BalVer, bo: int -> bool, ct: CollateralSettlementId -> int,
                es: Set[CollateralSettlementId], ep: Set[CollateralSettlementId],
                rc: Set[BalVer]): bool = all {
    collateralCalls' = cs, settlements' = ss, parked' = pk, excMsgs' = ex, dupKeys' = dk,
    balApplied' = ba, breakOpen' = bo, countedTimes' = ct, everSettled' = es,
    everParked' = ep, everBroken' = everBroken.union(DATES.filter(d => bo.get(d))),
    received' = rc, prevCollateralCalls' = collateralCalls, prevSettlements' = settlements,
  }

  action keepState: bool = commit(collateralCalls, settlements, parked, excMsgs, dupKeys, balApplied,
    breakOpen, countedTimes, everSettled, everParked, received)

  // ------------------------------------------------------------
  // The network: the source sends; a message stays in the network after delivery
  // (so it can arrive again, at a fault cost); a drop removes it (the source may send again).
  // ------------------------------------------------------------

  action sendMsg(m: Msg): bool = all {
    network' = network.union(Set(m)), faults' = faults, delivered' = delivered, keepState,
  }

  action deliver(m: Msg): bool = all {
    network.contains(m),
    not(delivered.contains(m)) or faults < MAX_FAULTS,
    network' = network,
    faults' = if (delivered.contains(m)) faults + 1 else faults,
    delivered' = delivered.union(Set(m)),
    applyMsg(m),
  }

  action drop(m: Msg): bool = all {
    network.contains(m),
    faults < MAX_FAULTS,
    network' = network.exclude(Set(m)),
    faults' = faults + 1,
    delivered' = delivered,
    keepState,
  }

  action applyMsg(m: Msg): bool = match m {
    | MIssued(r) => hIssued(r)
    | MAgreed(r) => hAgreed(r)
    | MDisputed(r) => hDisputed(r)
    | MResolved(r) => hResolved(r)
    | MCancelled(r) => hCancelled(r)
    | MInstructed(r) => hInstructed(r)
    | MConfirmed(r) => hConfirmed(r)
    | MFailed(r) => hFailed(r)
    | MReinstructed(r) => hReinstructed(r)
    | MBalance(v) => hBalance(v)
  }

  // ------------------------------------------------------------
  // Handlers (section B). Each reads the state and commits it once.
  // ------------------------------------------------------------

  // spec: 32c-collateral-call-lifecycle#RecordCollateralCallIssued, 32c-collateral-call-lifecycle#SupersedeIssuedCollateralCall, 32c-collateral-call-lifecycle#SupersedeDisputedCollateralCall, 32c-collateral-call-lifecycle#RecordDuplicateOpenCollateralCall, 32c-collateral-call-lifecycle#RecordIssuedException
  // D-144 G-4: a new collateral call supersedes an open collateral call of the same payer and date
  // when none has a pending or settled transfer (R-1: issued or disputed only);
  // otherwise both stay open and a duplicate_open_collateral_call exception is recorded.
  action hIssued(r: IssuedMsg): bool = {
    val c = r.collateralCallId
    val ok = collateralCalls.get(c).status == NotReported and r.amount > 0
    val openSame = COLLATERAL_CALLS.filter(x => isOpen(collateralCalls.get(x).status) and
      collateralCalls.get(x).payer == r.payer and collateralCalls.get(x).valuationDate == r.valuationDate)
    val blocked = openSame.exists(x => not(supersedable(collateralCalls, settlements, x)))
    val dupRaised = ok and blocked
    val cs1 = if (ok and not(blocked) and MUTANT != "no_supersede")
        openSame.fold(collateralCalls, (acc, x) => acc.set(x,
          mkCollateralCall(acc.get(x), Superseded, acc.get(x).disputedAmount, acc.get(x).agreedAmount)))
      else collateralCalls
    val cs2 = if (ok) cs1.set(c, { status: Issued, payer: r.payer, valuationDate: r.valuationDate,
      amount: r.amount, disputedAmount: NO_AMOUNT, agreedAmount: NO_AMOUNT }) else collateralCalls
    commit(cs2, settlements, parked, excFor(ok and not(dupRaised), excMsgs, MIssued(r)),
      if (dupRaised) dupKeys.union(Set({ payer: r.payer, valuationDate: r.valuationDate })) else dupKeys,
      balApplied, breaksOf(cs2, settlements, balApplied), countedTimes, everSettled, everParked, received)
  }

  // spec: 32c-collateral-call-lifecycle#RecordCollateralCallAgreed, 32c-collateral-call-lifecycle#RecordAgreedException
  action hAgreed(r: CollateralCallMsg): bool = {
    val c = r.collateralCallId
    val cur = collateralCalls.get(c)
    val ok = cur.status == Issued
    val cs2 = if (ok) collateralCalls.set(c, mkCollateralCall(cur, Agreed, cur.disputedAmount, cur.amount)) else collateralCalls
    commit(cs2, settlements, parked, excFor(ok, excMsgs, MAgreed(r)), dupKeys,
      balApplied, breaksOf(cs2, settlements, balApplied), countedTimes, everSettled, everParked, received)
  }

  // spec: 32c-collateral-call-lifecycle#RecordCollateralCallDisputed, 32c-collateral-call-lifecycle#RecordDisputedException
  action hDisputed(r: DisputedMsg): bool = {
    val c = r.collateralCallId
    val cur = collateralCalls.get(c)
    val ok = cur.status == Issued and r.disputedAmount > 0 and r.disputedAmount <= cur.amount
    val cs2 = if (ok) collateralCalls.set(c, mkCollateralCall(cur, Disputed, r.disputedAmount, cur.amount - r.disputedAmount))
      else collateralCalls
    commit(cs2, settlements, parked, excFor(ok, excMsgs, MDisputed(r)), dupKeys,
      balApplied, breaksOf(cs2, settlements, balApplied), countedTimes, everSettled, everParked, received)
  }

  // spec: 32c-collateral-call-lifecycle#RecordDisputeResolved, 32c-collateral-call-lifecycle#RecordDisputeResolvedSettled, 32c-collateral-call-lifecycle#RecordDisputeResolvedException
  // D-144 G-8: settled sum <= resolved amount <= collateral call amount, and above zero.
  action hResolved(r: ResolvedMsg): bool = {
    val c = r.collateralCallId
    val cur = collateralCalls.get(c)
    val sum = settledSum(settlements, c)
    val ok = cur.status == Disputed and r.agreedAmount > 0 and r.agreedAmount <= cur.amount and
      sum <= r.agreedAmount
    val cs2 = if (ok) collateralCalls.set(c, settleIfDone(mkCollateralCall(cur, Agreed, cur.disputedAmount, r.agreedAmount), sum, MUTANT == "settle_early"))
      else collateralCalls
    commit(cs2, settlements, parked, excFor(ok, excMsgs, MResolved(r)), dupKeys,
      balApplied, breaksOf(cs2, settlements, balApplied), countedTimes, everSettled, everParked, received)
  }

  // spec: 32c-collateral-call-lifecycle#RecordCollateralCallCancelled, 32c-collateral-call-lifecycle#RecordCollateralCallCancelledException
  action hCancelled(r: CollateralCallMsg): bool = {
    val c = r.collateralCallId
    val cur = collateralCalls.get(c)
    val ok = (cur.status == Issued or cur.status == Disputed) and not(liveExists(settlements, c))
    val cs2 = if (ok) collateralCalls.set(c, mkCollateralCall(cur, Cancelled, cur.disputedAmount, cur.agreedAmount)) else collateralCalls
    commit(cs2, settlements, parked, excFor(ok, excMsgs, MCancelled(r)), dupKeys,
      balApplied, breaksOf(cs2, settlements, balApplied), countedTimes, everSettled, everParked, received)
  }

  // spec: 32c-b-collateral-call-settlement#RecordSettlementInstructed, 32c-collateral-call-lifecycle#SettleFullySettledCollateralCall, 32c-b-collateral-call-settlement#RecordSettlementInstructedException
  // A parked confirmation for the settlement is applied at once (G-6). A repeat of the
  // same instruction changes nothing; a different one is a conflicting_settlement_event.
  action hInstructed(r: InstructedMsg): bool = {
    val s = r.settlementId
    val c = r.collateralCallId
    val cur = settlements.get(s)
    val cc = collateralCalls.get(c)
    val known = cur.status != NotInstructed
    val same = known and cur.collateralCallId == c and cur.amount == r.amount
    // The amount, added to the other settlements not failed, stays within the agreed amount.
    val ok = not(known) and (cc.status == Agreed or (cc.status == Disputed and MUTANT != "undisputed_held")) and
      r.amount > 0 and (MUTANT == "over_instruct" or r.amount <= cc.agreedAmount - liveSum(settlements, c))
    val rec0 = { status: Pending, collateralCallId: c, amount: r.amount, confRef: NO_CONFIRMATION,
      instructionCount: 1, settledOn: NO_DATE }
    val pq = parked.filter(q => q.settlementId == s)
    val applyPq = ok and pq.size() > 0
    val rec1 = if (applyPq) pq.fold(rec0, (acc, q) => confirmedRec(acc, q)) else rec0
    val ss1 = if (ok) settlements.set(s, rec1) else settlements
    val cs2 = if (applyPq) collateralCalls.set(c, settleIfDone(cc, settledSum(ss1, c), MUTANT == "settle_early")) else collateralCalls
    commit(cs2, ss1, if (ok) parked.exclude(pq) else parked, excFor(ok or same, excMsgs, MInstructed(r)),
      dupKeys, balApplied, breaksOf(cs2, ss1, balApplied),
      if (applyPq) countedTimes.set(s, countedTimes.get(s) + 1) else countedTimes,
      if (applyPq) everSettled.union(Set(s)) else everSettled,
      everParked,
      received)
  }

  // spec: 32c-b-collateral-call-settlement#RecordSettlementConfirmed, 32c-b-collateral-call-settlement#RecordConfirmationAfterFailure, 32c-b-collateral-call-settlement#ParkSettlementConfirmation, 32c-b-collateral-call-settlement#RepeatSettlementConfirmed, 32c-collateral-call-lifecycle#SettleFullySettledCollateralCall, 32c-b-collateral-call-settlement#SettlementConfirmedException
  // D-144 G-6: an unknown settlement's confirmation is parked. D-144 G-7: nothing
  // is reversed. R-2: a confirmation may settle a pending or a failed settlement.
  action hConfirmed(r: ConfirmedMsg): bool = {
    val s = r.settlementId
    val cur = settlements.get(s)
    val cc = collateralCallOrNone(collateralCalls, cur.collateralCallId)
    val pq = parked.filter(q => q.settlementId == s)
    val parkNew = cur.status == NotInstructed and pq.size() == 0 and MUTANT != "drop_early_confirmation"
    val parkSame = cur.status == NotInstructed and pq.contains(r)
    val settledSame = cur.status == TransferSettled and cur.confRef == r.confRef
    val apply = (cur.status == Pending or cur.status == Failed) and
      (cc.status == Agreed or cc.status == Disputed)
    val excNow = not(parkNew or parkSame or settledSame or apply) and
      not(MUTANT == "drop_early_confirmation" and cur.status == NotInstructed)
    val ss2 = if (apply) settlements.set(s, confirmedRec(cur, r)) else settlements
    val cs2 = if (apply) collateralCalls.set(cur.collateralCallId, settleIfDone(cc, settledSum(ss2, cur.collateralCallId), MUTANT == "settle_early")) else collateralCalls
    commit(cs2, ss2,
      if (parkNew) parked.union(Set(r)) else parked,
      if (excNow) excMsgs.union(Set(MConfirmed(r))) else excMsgs,
      dupKeys, balApplied, if (MUTANT == "stale_break") breakOpen else breaksOf(cs2, ss2, balApplied),
      if (apply or (MUTANT == "count_duplicate" and cur.status == TransferSettled))
        countedTimes.set(s, countedTimes.get(s) + 1) else countedTimes,
      if (apply) everSettled.union(Set(s)) else everSettled,
      if (parkNew) everParked.union(Set(s)) else everParked,
      received)
  }

  // spec: 32c-b-collateral-call-settlement#RecordSettlementFailed, 32c-b-collateral-call-settlement#RecordSettlementFailedException
  // D-144 G-7: a fail after a confirmation is an exception; nothing is reversed.
  action hFailed(r: SettlementMsg): bool = {
    val s = r.settlementId
    val cur = settlements.get(s)
    val ok = cur.status == Pending or (MUTANT == "fail_reverses" and cur.status == TransferSettled)
    val ss2 = if (ok) settlements.set(s, mkSett(cur, Failed)) else settlements
    commit(collateralCalls, ss2, parked, excFor(ok, excMsgs, MFailed(r)), dupKeys,
      balApplied, breaksOf(collateralCalls, ss2, balApplied), countedTimes, everSettled, everParked, received)
  }

  // spec: 32c-b-collateral-call-settlement#RecordSettlementReinstructed, 32c-b-collateral-call-settlement#RecordSettlementReinstructedException
  // D-144 G-9: the same record, instruction count + 1 (D-146 G-Q6). R-3: the instruction bound is checked again.
  // R-11 (PROPOSED): only an agreed or disputed collateral call is re-instructed (the guard below).
  action hReinstructed(r: SettlementMsg): bool = {
    val s = r.settlementId
    val cur = settlements.get(s)
    val cc = collateralCallOrNone(collateralCalls, cur.collateralCallId)
    val ok = cur.status == Failed and (cc.status == Agreed or cc.status == Disputed) and
      liveSum(settlements, cur.collateralCallId) + cur.amount <= cc.agreedAmount
    val ss2 = if (ok) settlements.set(s, reinstructedRec(cur)) else settlements
    commit(collateralCalls, ss2, parked, excFor(ok, excMsgs, MReinstructed(r)), dupKeys,
      balApplied, breaksOf(collateralCalls, ss2, balApplied), countedTimes, everSettled, everParked, received)
  }

  // spec: 32c-b-collateral-call-settlement#RecordCollateralBalance, 32c-b-collateral-call-settlement#OpenBalanceBreak, 32c-b-collateral-call-settlement#ClearBalanceBreak
  // Spec 01 resolution: the version with the greatest known_at for its date wins,
  // whatever the arrival order. The break of each date is then re-evaluated.
  action hBalance(v: BalVer): bool = {
    val d = v.valuationDate
    val take = MUTANT == "arrival_order" or v.knownAt >= balApplied.get(d).knownAt
    val ba2 = if (take) balApplied.set(d, v) else balApplied
    commit(collateralCalls, settlements, parked, excMsgs, dupKeys, ba2, breaksOf(collateralCalls, settlements, ba2),
      countedTimes, everSettled, everParked, received.union(Set(v)))
  }

  // The environment: any source event, or a delivery or drop of a message in the network.

  action step = {
    nondet m = network.union(Set(NO_MSG)).oneOf()
    nondet c = COLLATERAL_CALLS.oneOf()
    nondet s = SETTLEMENTS.oneOf()
    nondet p = PAYERS.oneOf()
    nondet d = DATES.oneOf()
    nondet a = AMOUNTS.oneOf()
    nondet k = CONF_REFS.oneOf()
    nondet v = BALANCE_VERSIONS.oneOf()
    any {
      sendMsg(MIssued({ collateralCallId: c, payer: p, valuationDate: d, amount: a })),
      sendMsg(MAgreed({ collateralCallId: c })),
      sendMsg(MDisputed({ collateralCallId: c, disputedAmount: a })),
      sendMsg(MResolved({ collateralCallId: c, agreedAmount: a })),
      sendMsg(MCancelled({ collateralCallId: c })),
      sendMsg(MInstructed({ settlementId: s, collateralCallId: c, amount: a })),
      sendMsg(MConfirmed({ settlementId: s, confRef: k, settledOn: d })),
      sendMsg(MFailed({ settlementId: s })),
      sendMsg(MReinstructed({ settlementId: s })),
      sendMsg(MBalance(v)),
      deliver(m),
      drop(m),
    }
  }

  // ------------------------------------------------------------
  // Invariants (section C). Each is a val; safety is their conjunction.
  // ------------------------------------------------------------

  // spec: 32c-b-collateral-call-settlement#NoTransferCountedTwice
  val noTransferCountedTwice = SETTLEMENTS.forall(s =>
    countedTimes.get(s) <= 1 and
    ((countedTimes.get(s) == 1) == (settlements.get(s).status == TransferSettled)))

  // spec: 32c-b-collateral-call-settlement#BalanceIsSumOfSettled
  val balanceIsSumOfSettled = DATES.forall(d =>
    countedAt(collateralCalls, settlements, countedTimes, d) == derivedAt(collateralCalls, settlements, d))

  // spec: 32c-collateral-call-lifecycle#OneOpenCollateralCallPerKey
  val oneOpenCollateralCallPerKey = PAYERS.forall(p => DATES.forall(d =>
    COLLATERAL_CALLS.filter(c => isOpen(collateralCalls.get(c).status) and collateralCalls.get(c).payer == p and
      collateralCalls.get(c).valuationDate == d).size() <= 1
    or dupKeys.contains({ payer: p, valuationDate: d })))

  // spec: 32c-b-collateral-call-settlement#SettledWithinAgreed
  val settledWithinAgreed = COLLATERAL_CALLS.forall(c =>
    liveSum(settlements, c) <= agreedBound(collateralCalls.get(c).agreedAmount) and
    (collateralCalls.get(c).agreedAmount == NO_AMOUNT or collateralCalls.get(c).agreedAmount <= collateralCalls.get(c).amount))

  // spec: 32c-collateral-call-lifecycle#CollateralCallSettledExactly
  val collateralCallSettledExactly = COLLATERAL_CALLS.forall(c => collateralCallExact(collateralCalls, settlements, c))

  // spec: 32c-b-collateral-call-settlement#SettlementNeverReversed
  val settlementNeverReversed = everSettled.forall(s => settlements.get(s).status == TransferSettled)

  // spec: 32c-collateral-call-lifecycle#SupersededLeavesNoTransfer
  val supersededLeavesNoTransfer = COLLATERAL_CALLS.forall(c =>
    not(collateralCalls.get(c).status == Superseded or collateralCalls.get(c).status == Cancelled) or
    not(liveExists(settlements, c)))

  // spec: 32c-collateral-call-lifecycle#UndisputedAmountMoves
  val undisputedAmountMoves = COLLATERAL_CALLS.forall(c =>
    collateralCalls.get(c).status != Disputed or
    settledSum(settlements, c) <= collateralCalls.get(c).amount - collateralCalls.get(c).disputedAmount)

  // spec: 32c-b-collateral-call-settlement#ConfirmationNeverLost
  val confirmationNeverLost = delivered.forall(m => confAccounted(m, parked, excMsgs, settlements))

  // spec: 32c-b-collateral-call-settlement#BalanceBreakIffMismatch
  val balanceBreakIffMismatch = DATES.forall(d =>
    breakOpen.get(d) == specBreak(received, collateralCalls, settlements, d))

  // spec: 32c-collateral-call-lifecycle#StatusTransitionsAllowed
  val statusTransitionsAllowed =
    COLLATERAL_CALLS.forall(c => collateralCallEdgeOk(prevCollateralCalls.get(c).status, collateralCalls.get(c).status)) and
    SETTLEMENTS.forall(s => settEdgeOk(prevSettlements.get(s).status, settlements.get(s).status))

  val safety = and {
    noTransferCountedTwice, balanceIsSumOfSettled, oneOpenCollateralCallPerKey, settledWithinAgreed,
    collateralCallSettledExactly, settlementNeverReversed, supersededLeavesNoTransfer,
    undisputedAmountMoves, confirmationNeverLost, balanceBreakIffMismatch,
    statusTransitionsAllowed,
  }

  // ------------------------------------------------------------
  // Witnesses: each must be violated (the situation is reachable).
  // ------------------------------------------------------------

  val notCollateralSettled = not(COLLATERAL_CALLS.exists(c => collateralCalls.get(c).status == CollateralCallSettled))
  val notSuperseded = not(COLLATERAL_CALLS.exists(c => collateralCalls.get(c).status == Superseded))
  val notSettledAfterFail = not(SETTLEMENTS.exists(s =>
    settlements.get(s).instructionCount > 1 and settlements.get(s).status == TransferSettled))
  val notParkedApplied = not(everParked.exists(s => settlements.get(s).status == TransferSettled))
  val notBreakCleared = not(DATES.exists(d => everBroken.contains(d) and not(breakOpen.get(d))))
  val notBothPayersOneDay = not(DATES.exists(d =>
    COLLATERAL_CALLS.exists(c => collateralCalls.get(c).valuationDate == d and
      collateralCalls.get(c).payer == Counterparty and collateralCalls.get(c).status != NotReported) and
    COLLATERAL_CALLS.exists(c => collateralCalls.get(c).valuationDate == d and
      collateralCalls.get(c).payer == Bank and collateralCalls.get(c).status != NotReported)))
}

// Instance: the model as the gate runs it (no mutant).
module collateral_call {
  import entities.* from "../entities"
  import collateral_call_model(
    MUTANT = "",
    COLLATERAL_CALLS = collateralCallsOf(3),
    SETTLEMENTS = settlementsOf(3),
    DATES = idsOf(2),
    AMOUNTS = Set(1, 2, 3),
    CONF_REFS = Set(0, 1),
    BALANCE_VERSIONS = Set(
      { valuationDate: firstId, knownAt: 0, amount: 0 },
      { valuationDate: firstId, knownAt: 1, amount: 1 },
      { valuationDate: firstId + 1, knownAt: 0, amount: 1 }),
    OPENING_BALANCE = 0,
    MAX_FAULTS = 2,
  ).*
}

// Mutant instances (D, negative controls): each removes one control, see the header.
module collateral_call_mutant_count_duplicate {
  import entities.* from "../entities"
  import collateral_call_defs.* from "./collateral_call_defs"
  import collateral_call_model(MUTANT = "count_duplicate", COLLATERAL_CALLS = collateralCallsOf(3), SETTLEMENTS = settlementsOf(3),
    DATES = idsOf(2), AMOUNTS = Set(1, 2, 3), CONF_REFS = Set(0, 1), BALANCE_VERSIONS = MC_BALANCE_VERSIONS,
    OPENING_BALANCE = 0, MAX_FAULTS = 2).*
}

module collateral_call_mutant_no_supersede {
  import entities.* from "../entities"
  import collateral_call_defs.* from "./collateral_call_defs"
  import collateral_call_model(MUTANT = "no_supersede", COLLATERAL_CALLS = collateralCallsOf(3), SETTLEMENTS = settlementsOf(3),
    DATES = idsOf(2), AMOUNTS = Set(1, 2, 3), CONF_REFS = Set(0, 1), BALANCE_VERSIONS = MC_BALANCE_VERSIONS,
    OPENING_BALANCE = 0, MAX_FAULTS = 2).*
}

module collateral_call_mutant_supersede_pending {
  import entities.* from "../entities"
  import collateral_call_defs.* from "./collateral_call_defs"
  import collateral_call_model(MUTANT = "supersede_pending", COLLATERAL_CALLS = collateralCallsOf(3), SETTLEMENTS = settlementsOf(3),
    DATES = idsOf(2), AMOUNTS = Set(1, 2, 3), CONF_REFS = Set(0, 1), BALANCE_VERSIONS = MC_BALANCE_VERSIONS,
    OPENING_BALANCE = 0, MAX_FAULTS = 2).*
}

module collateral_call_mutant_fail_reverses {
  import entities.* from "../entities"
  import collateral_call_defs.* from "./collateral_call_defs"
  import collateral_call_model(MUTANT = "fail_reverses", COLLATERAL_CALLS = collateralCallsOf(3), SETTLEMENTS = settlementsOf(3),
    DATES = idsOf(2), AMOUNTS = Set(1, 2, 3), CONF_REFS = Set(0, 1), BALANCE_VERSIONS = MC_BALANCE_VERSIONS,
    OPENING_BALANCE = 0, MAX_FAULTS = 2).*
}

module collateral_call_mutant_drop_early_confirmation {
  import entities.* from "../entities"
  import collateral_call_defs.* from "./collateral_call_defs"
  import collateral_call_model(MUTANT = "drop_early_confirmation", COLLATERAL_CALLS = collateralCallsOf(3), SETTLEMENTS = settlementsOf(3),
    DATES = idsOf(2), AMOUNTS = Set(1, 2, 3), CONF_REFS = Set(0, 1), BALANCE_VERSIONS = MC_BALANCE_VERSIONS,
    OPENING_BALANCE = 0, MAX_FAULTS = 2).*
}

module collateral_call_mutant_stale_break {
  import entities.* from "../entities"
  import collateral_call_defs.* from "./collateral_call_defs"
  import collateral_call_model(MUTANT = "stale_break", COLLATERAL_CALLS = collateralCallsOf(3), SETTLEMENTS = settlementsOf(3),
    DATES = idsOf(2), AMOUNTS = Set(1, 2, 3), CONF_REFS = Set(0, 1), BALANCE_VERSIONS = MC_BALANCE_VERSIONS,
    OPENING_BALANCE = 0, MAX_FAULTS = 2).*
}

module collateral_call_mutant_arrival_order {
  import entities.* from "../entities"
  import collateral_call_defs.* from "./collateral_call_defs"
  import collateral_call_model(MUTANT = "arrival_order", COLLATERAL_CALLS = collateralCallsOf(3), SETTLEMENTS = settlementsOf(3),
    DATES = idsOf(2), AMOUNTS = Set(1, 2, 3), CONF_REFS = Set(0, 1), BALANCE_VERSIONS = MC_BALANCE_VERSIONS,
    OPENING_BALANCE = 0, MAX_FAULTS = 2).*
}

module collateral_call_mutant_undisputed_held {
  import entities.* from "../entities"
  import collateral_call_defs.* from "./collateral_call_defs"
  import collateral_call_model(MUTANT = "undisputed_held", COLLATERAL_CALLS = collateralCallsOf(3), SETTLEMENTS = settlementsOf(3),
    DATES = idsOf(2), AMOUNTS = Set(1, 2, 3), CONF_REFS = Set(0, 1), BALANCE_VERSIONS = MC_BALANCE_VERSIONS,
    OPENING_BALANCE = 0, MAX_FAULTS = 2).*
}

module collateral_call_mutant_settle_early {
  import entities.* from "../entities"
  import collateral_call_defs.* from "./collateral_call_defs"
  import collateral_call_model(MUTANT = "settle_early", COLLATERAL_CALLS = collateralCallsOf(3), SETTLEMENTS = settlementsOf(3),
    DATES = idsOf(2), AMOUNTS = Set(1, 2, 3), CONF_REFS = Set(0, 1), BALANCE_VERSIONS = MC_BALANCE_VERSIONS,
    OPENING_BALANCE = 0, MAX_FAULTS = 2).*
}

module collateral_call_mutant_over_instruct {
  import entities.* from "../entities"
  import collateral_call_defs.* from "./collateral_call_defs"
  import collateral_call_model(MUTANT = "over_instruct", COLLATERAL_CALLS = collateralCallsOf(3), SETTLEMENTS = settlementsOf(3),
    DATES = idsOf(2), AMOUNTS = Set(1, 2, 3), CONF_REFS = Set(0, 1), BALANCE_VERSIONS = MC_BALANCE_VERSIONS,
    OPENING_BALANCE = 0, MAX_FAULTS = 2).*
}
