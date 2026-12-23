// -*- mode: Quint -*-
// Types, sentinels and the constant-free helpers of collateral_call (spec 32c, design note
// section D). Split from collateral_call.qnt to keep each file under 500 lines. Nothing
// here reads a model constant, so the model and its scenarios both import it.
// Vocabulary and rulings: see the header of collateral_call.qnt.

module collateral_call_defs {
  import entities.* from "../entities"

  pure val NO_CONFIRMATION: int = -1
  pure val NO_KNOWN_AT: int = -1
  pure val NO_DATE: int = -1
  // "No amount": a collateral call's disputed or agreed amount before it is set, a settlement
  // record before it is instructed. Not 0: 0 is a real amount (the undisputed part of a
  // collateral call can be 0; a settled sum with no transfers is 0). Bounds read it through
  // agreedBound, never directly. Negative, so it never equals a real amount (all are >= 0).
  pure val NO_AMOUNT: int = -1

  type Payer = | Counterparty | Bank
  type CollateralCallStatus = | NotReported | Issued | Agreed | Disputed | CollateralCallSettled | Cancelled | Superseded
  type SettStatus = | NotInstructed | Pending | TransferSettled | Failed

  pure val PAYERS: Set[Payer] = Set(Counterparty, Bank)

  type CollateralCallRec = {
    status: CollateralCallStatus, payer: Payer, valuationDate: int,
    amount: int, disputedAmount: int, agreedAmount: int,
  }
  // instructionCount (spec 32c-b instruction_count, D-146 G-Q6): how many times the
  // settlement was instructed, 1 on the first instruction, + 1 per re-instruction. A count,
  // not an ordinal, so D-121 (0-based ordinals) does not apply; 0 means "not yet
  // instructed" (NONE_SETT), a true count of zero, not a "none" sentinel.
  type SettRec = {
    status: SettStatus, collateralCallId: CollateralCallId, amount: int,
    confRef: int, instructionCount: int, settledOn: int,
  }
  type BalVer = { valuationDate: int, knownAt: int, amount: int }
  type KeyRec = { payer: Payer, valuationDate: int }

  type IssuedMsg = { collateralCallId: CollateralCallId, payer: Payer, valuationDate: int, amount: int }
  type DisputedMsg = { collateralCallId: CollateralCallId, disputedAmount: int }
  type ResolvedMsg = { collateralCallId: CollateralCallId, agreedAmount: int }
  type CollateralCallMsg = { collateralCallId: CollateralCallId }
  type InstructedMsg = { settlementId: CollateralSettlementId, collateralCallId: CollateralCallId, amount: int }
  type ConfirmedMsg = { settlementId: CollateralSettlementId, confRef: int, settledOn: int }
  type SettlementMsg = { settlementId: CollateralSettlementId }

  type Msg =
    | MIssued(IssuedMsg)
    | MAgreed(CollateralCallMsg)
    | MDisputed(DisputedMsg)
    | MResolved(ResolvedMsg)
    | MCancelled(CollateralCallMsg)
    | MInstructed(InstructedMsg)
    | MConfirmed(ConfirmedMsg)
    | MFailed(SettlementMsg)
    | MReinstructed(SettlementMsg)
    | MBalance(BalVer)

  pure val NONE_COLLATERAL_CALL: CollateralCallRec = {
    status: NotReported, payer: Counterparty, valuationDate: NO_DATE,
    amount: NO_AMOUNT, disputedAmount: NO_AMOUNT, agreedAmount: NO_AMOUNT,
  }
  pure val NONE_SETT: SettRec = {
    status: NotInstructed, collateralCallId: NO_COLLATERAL_CALL, amount: NO_AMOUNT,
    confRef: NO_CONFIRMATION, instructionCount: 0, settledOn: NO_DATE,
  }
  // The sentinel for "no message": never in the network, so its delivery is never enabled.
  pure val NO_MSG: Msg = MFailed({ settlementId: NO_SETTLEMENT })

  // The balance versions of the gate's instance (shared by the mutant instances).
  pure val MC_BALANCE_VERSIONS: Set[BalVer] = Set(
    { valuationDate: firstId, knownAt: 0, amount: 0 },
    { valuationDate: firstId, knownAt: 1, amount: 1 },
    { valuationDate: firstId + 1, knownAt: 0, amount: 1 })

  def isOpen(s: CollateralCallStatus): bool = s == Issued or s == Agreed or s == Disputed

  def mkCollateralCall(r: CollateralCallRec, s: CollateralCallStatus, d: int, a: int): CollateralCallRec = {
    status: s, payer: r.payer, valuationDate: r.valuationDate,
    amount: r.amount, disputedAmount: d, agreedAmount: a,
  }

  def mkSett(r: SettRec, s: SettStatus): SettRec = {
    status: s, collateralCallId: r.collateralCallId, amount: r.amount,
    confRef: r.confRef, instructionCount: r.instructionCount, settledOn: r.settledOn,
  }

  def confirmedRec(r: SettRec, m: ConfirmedMsg): SettRec = {
    status: TransferSettled, collateralCallId: r.collateralCallId, amount: r.amount,
    confRef: m.confRef, instructionCount: r.instructionCount, settledOn: m.settledOn,
  }

  // A re-instructed settlement: same record, instruction count + 1 (G-9, D-146 G-Q6).
  def reinstructedRec(r: SettRec): SettRec = {
    status: Pending, collateralCallId: r.collateralCallId, amount: r.amount,
    confRef: r.confRef, instructionCount: r.instructionCount + 1, settledOn: r.settledOn,
  }

  // The bound that a collateral call's agreed amount puts on its settled and pending sum. While no
  // amount is agreed (NO_AMOUNT) the bound is 0: no transfer may be counted.
  def agreedBound(a: int): int = if (a == NO_AMOUNT) 0 else a

  // A collateral call that is Agreed becomes CollateralCallSettled once its settled sum equals the agreed amount.
  // early is true only in the settle_early mutant: any sum above 0 settles the collateral call.
  def settleIfDone(r: CollateralCallRec, sum: int, early: bool): CollateralCallRec =
    if (r.status == Agreed and (sum == r.agreedAmount or (early and sum > 0)))
      mkCollateralCall(r, CollateralCallSettled, r.disputedAmount, r.agreedAmount)
    else r

  def signOf(p: Payer): int = if (p == Counterparty) 1 else -1

  // An exception is recorded unless the event was accepted (ok).
  def excFor(ok: bool, ex: Set[Msg], m: Msg): Set[Msg] = if (ok) ex else ex.union(Set(m))

  def applied(ss: CollateralSettlementId -> SettRec, q: ConfirmedMsg): bool =
    ss.get(q.settlementId).status == TransferSettled and ss.get(q.settlementId).confRef == q.confRef

  // Every delivered confirmation is applied, parked, or an exception (ConfirmationNeverLost).
  def confAccounted(m: Msg, pk: Set[ConfirmedMsg], ex: Set[Msg],
                    ss: CollateralSettlementId -> SettRec): bool =
    match m {
      | MConfirmed(q) => applied(ss, q) or pk.contains(q) or ex.contains(m)
      | _ => true
    }

  // Status edges of section B, plus R-1, R-2 and R-5 (disputed -> CollateralCallSettled on resolution;
  // see the header of collateral_call.qnt).
  def collateralCallEdgeOk(a: CollateralCallStatus, b: CollateralCallStatus): bool =
    a == b or
    (a == NotReported and b == Issued) or
    (a == Issued and (b == Agreed or b == Disputed or b == Cancelled or b == Superseded)) or
    (a == Disputed and (b == Agreed or b == CollateralCallSettled or b == Cancelled or b == Superseded)) or
    (a == Agreed and b == CollateralCallSettled)

  // R-4: an instruction that finds a parked confirmation moves the settlement at once.
  def settEdgeOk(a: SettStatus, b: SettStatus): bool =
    a == b or
    (a == NotInstructed and (b == Pending or b == TransferSettled)) or
    (a == Pending and (b == TransferSettled or b == Failed)) or
    (a == Failed and (b == Pending or b == TransferSettled))
}
