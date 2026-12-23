// -*- mode: Quint -*-
// Scenarios of collateral_call (collateral_call.qnt, design note section D): the cases
// that the random runs must reach on purpose. Each scenario sends and delivers
// the source's events in a fixed order and expects the outcome of section B.
// Run: quint test models/collateral/collateral_call_scenarios.qnt --main=collateral_call_tests

module collateral_call_scenarios {
  import entities.* from "../entities"
  import collateral_call_defs.* from "./collateral_call_defs"
  // The same parameters as the instance `collateral_call` in collateral_call.qnt.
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
  ).* from "./collateral_call"

  pure val COLLATERAL_CALL_A = firstId
  pure val COLLATERAL_CALL_B = firstId + 1
  pure val SETT_A = firstId
  pure val DAY_0 = firstId
  pure val DAY_1 = firstId + 1

  pure val msgIssueA: Msg = MIssued({ collateralCallId: COLLATERAL_CALL_A, payer: Counterparty, valuationDate: DAY_0, amount: 2 })
  pure val msgIssueA3: Msg = MIssued({ collateralCallId: COLLATERAL_CALL_A, payer: Counterparty, valuationDate: DAY_0, amount: 3 })
  pure val msgIssueB: Msg = MIssued({ collateralCallId: COLLATERAL_CALL_B, payer: Counterparty, valuationDate: DAY_0, amount: 3 })
  pure val msgIssueBank: Msg = MIssued({ collateralCallId: COLLATERAL_CALL_B, payer: Bank, valuationDate: DAY_0, amount: 1 })
  pure val msgAgreeA: Msg = MAgreed({ collateralCallId: COLLATERAL_CALL_A })
  pure val msgDisputeA: Msg = MDisputed({ collateralCallId: COLLATERAL_CALL_A, disputedAmount: 1 })
  pure val msgResolveA: Msg = MResolved({ collateralCallId: COLLATERAL_CALL_A, agreedAmount: 2 })
  pure val msgInstrS0: Msg = MInstructed({ settlementId: SETT_A, collateralCallId: COLLATERAL_CALL_A, amount: 2 })
  pure val msgInstrS0One: Msg = MInstructed({ settlementId: SETT_A, collateralCallId: COLLATERAL_CALL_A, amount: 1 })
  pure val msgConfS0: Msg = MConfirmed({ settlementId: SETT_A, confRef: 0, settledOn: DAY_0 })
  pure val msgFailS0: Msg = MFailed({ settlementId: SETT_A })
  pure val msgReinstrS0: Msg = MReinstructed({ settlementId: SETT_A })
  pure val msgBalD0K0: Msg = MBalance({ valuationDate: DAY_0, knownAt: 0, amount: 0 })
  pure val msgBalD0K1: Msg = MBalance({ valuationDate: DAY_0, knownAt: 1, amount: 1 })
  pure val msgBalD1K0: Msg = MBalance({ valuationDate: DAY_1, knownAt: 0, amount: 1 })
  pure val msgIssueOne: Msg = MIssued({ collateralCallId: COLLATERAL_CALL_A, payer: Counterparty, valuationDate: DAY_0, amount: 1 })
  pure val msgInstrOne: Msg = MInstructed({ settlementId: SETT_A, collateralCallId: COLLATERAL_CALL_A, amount: 1 })

  // Scenarios.

  // The same confirmation arrives twice: the settlement is counted once.
  run duplicateConfirmationTest =
    init
      .then(sendMsg(msgIssueA)).then(deliver(msgIssueA))
      .then(sendMsg(msgAgreeA)).then(deliver(msgAgreeA))
      .then(sendMsg(msgInstrS0)).then(deliver(msgInstrS0))
      .then(sendMsg(msgConfS0)).then(deliver(msgConfS0)).then(deliver(msgConfS0))
      .expect(settlements.get(SETT_A).status == TransferSettled and countedTimes.get(SETT_A) == 1
        and collateralCalls.get(COLLATERAL_CALL_A).status == CollateralCallSettled and faults == 1 and safety)

  // A confirmation is lost in the network and sent again: it is applied once.
  run lostConfirmationResentTest =
    init
      .then(sendMsg(msgIssueA)).then(deliver(msgIssueA))
      .then(sendMsg(msgAgreeA)).then(deliver(msgAgreeA))
      .then(sendMsg(msgInstrS0)).then(deliver(msgInstrS0))
      .then(sendMsg(msgConfS0)).then(drop(msgConfS0))
      .expect(settlements.get(SETT_A).status == Pending and faults == 1 and safety)
      .then(sendMsg(msgConfS0)).then(deliver(msgConfS0))
      .expect(settlements.get(SETT_A).status == TransferSettled and countedTimes.get(SETT_A) == 1
        and collateralCalls.get(COLLATERAL_CALL_A).status == CollateralCallSettled and safety)

  // A confirmation arrives before its instruction: it is parked, then applied.
  run confirmationBeforeInstructionTest =
    init
      .then(sendMsg(msgIssueA)).then(deliver(msgIssueA))
      .then(sendMsg(msgAgreeA)).then(deliver(msgAgreeA))
      .then(sendMsg(msgConfS0)).then(deliver(msgConfS0))
      .expect(parked.size() == 1 and settlements.get(SETT_A).status == NotInstructed and safety)
      .then(sendMsg(msgInstrS0)).then(deliver(msgInstrS0))
      .expect(settlements.get(SETT_A).status == TransferSettled and parked.size() == 0
        and collateralCalls.get(COLLATERAL_CALL_A).status == CollateralCallSettled and not(notParkedApplied) and safety)

  // A settlement fails, is instructed again, and is then confirmed.
  run failThenRetryTest =
    init
      .then(sendMsg(msgIssueA)).then(deliver(msgIssueA))
      .then(sendMsg(msgAgreeA)).then(deliver(msgAgreeA))
      .then(sendMsg(msgInstrS0)).then(deliver(msgInstrS0))
      .then(sendMsg(msgFailS0)).then(deliver(msgFailS0))
      .expect(settlements.get(SETT_A).status == Failed and safety)
      .then(sendMsg(msgReinstrS0)).then(deliver(msgReinstrS0))
      .expect(settlements.get(SETT_A).status == Pending and settlements.get(SETT_A).instructionCount == 2 and safety)
      .then(sendMsg(msgConfS0)).then(deliver(msgConfS0))
      .expect(settlements.get(SETT_A).status == TransferSettled and collateralCalls.get(COLLATERAL_CALL_A).status == CollateralCallSettled
        and not(notSettledAfterFail) and safety)

  // A fail reported after the confirmation: nothing is reversed.
  run lateFailAfterSettledTest =
    init
      .then(sendMsg(msgIssueA)).then(deliver(msgIssueA))
      .then(sendMsg(msgAgreeA)).then(deliver(msgAgreeA))
      .then(sendMsg(msgInstrS0)).then(deliver(msgInstrS0))
      .then(sendMsg(msgConfS0)).then(deliver(msgConfS0))
      .then(sendMsg(msgFailS0)).then(deliver(msgFailS0))
      .expect(settlements.get(SETT_A).status == TransferSettled and excMsgs.contains(msgFailS0)
        and safety)

  // A new collateral call for the same payer and date supersedes an issued collateral call with no settlement.
  run supersedeOpenCollateralCallTest =
    init
      .then(sendMsg(msgIssueA)).then(deliver(msgIssueA))
      .then(sendMsg(msgIssueB)).then(deliver(msgIssueB))
      .expect(collateralCalls.get(COLLATERAL_CALL_A).status == Superseded and collateralCalls.get(COLLATERAL_CALL_B).status == Issued
        and dupKeys.size() == 0 and safety)

  // A disputed collateral call with a pending settlement is not superseded: the key is a duplicate.
  run supersedeRefusedWhenPendingTest =
    init
      .then(sendMsg(msgIssueA3)).then(deliver(msgIssueA3))
      .then(sendMsg(msgDisputeA)).then(deliver(msgDisputeA))
      .then(sendMsg(msgInstrS0One)).then(deliver(msgInstrS0One))
      .then(sendMsg(msgIssueB)).then(deliver(msgIssueB))
      .expect(collateralCalls.get(COLLATERAL_CALL_A).status == Disputed and collateralCalls.get(COLLATERAL_CALL_B).status == Issued
        and dupKeys.contains({ payer: Counterparty, valuationDate: DAY_0 }) and safety)

  // The undisputed part of a disputed collateral call settles; the collateral call stays disputed until resolved.
  run undisputedMovesTest =
    init
      .then(sendMsg(msgIssueA3)).then(deliver(msgIssueA3))
      .then(sendMsg(msgDisputeA)).then(deliver(msgDisputeA))
      .then(sendMsg(msgInstrS0)).then(deliver(msgInstrS0))
      .then(sendMsg(msgConfS0)).then(deliver(msgConfS0))
      .expect(settlements.get(SETT_A).status == TransferSettled and collateralCalls.get(COLLATERAL_CALL_A).status == Disputed
        and safety)
      .then(sendMsg(msgResolveA)).then(deliver(msgResolveA))
      .expect(collateralCalls.get(COLLATERAL_CALL_A).status == CollateralCallSettled and safety)

  // A version for date 1 and a later correction for date 0 arrive before an older version for date 0.
  run balanceOutOfOrderTest =
    init
      .then(sendMsg(msgBalD1K0)).then(deliver(msgBalD1K0))
      .then(sendMsg(msgBalD0K1)).then(deliver(msgBalD0K1))
      .then(sendMsg(msgBalD0K0)).then(deliver(msgBalD0K0))
      .expect(balApplied.get(DAY_0).knownAt == 1 and breakOpen.get(DAY_0) and breakOpen.get(DAY_1)
        and safety)

  // Witness reachability: the break of a date opens on a reported balance, and clears
  // when the settled transfer makes the derived balance equal it.
  run breakClearedAfterConfirmationTest =
    init
      .then(sendMsg(msgBalD0K1)).then(deliver(msgBalD0K1))
      .expect(breakOpen.get(DAY_0) and safety)
      .then(sendMsg(msgIssueOne)).then(deliver(msgIssueOne))
      .then(sendMsg(msgAgreeA)).then(deliver(msgAgreeA))
      .then(sendMsg(msgInstrOne)).then(deliver(msgInstrOne))
      .then(sendMsg(msgConfS0)).then(deliver(msgConfS0))
      .expect(not(breakOpen.get(DAY_0)) and not(notBreakCleared) and safety)

  // Collateral calls by both payers on one valuation date are both issued.
  run bothPayersOneDayTest =
    init
      .then(sendMsg(msgIssueA)).then(deliver(msgIssueA))
      .then(sendMsg(msgIssueBank)).then(deliver(msgIssueBank))
      .expect(collateralCalls.get(COLLATERAL_CALL_A).status == Issued and collateralCalls.get(COLLATERAL_CALL_B).status == Issued
        and dupKeys.size() == 0 and safety)

  // A part of the agreed amount settles: the collateral call stays agreed until the whole amount is settled.
  run partialSettleStaysAgreedTest =
    init
      .then(sendMsg(msgIssueA3)).then(deliver(msgIssueA3))
      .then(sendMsg(msgAgreeA)).then(deliver(msgAgreeA))
      .then(sendMsg(msgInstrS0One)).then(deliver(msgInstrS0One))
      .then(sendMsg(msgConfS0)).then(deliver(msgConfS0))
      .expect(settlements.get(SETT_A).status == TransferSettled and collateralCalls.get(COLLATERAL_CALL_A).status == Agreed
        and safety)

  // "No amount" is the named sentinel NO_AMOUNT, not 0: an issued collateral call has no agreed or
  // disputed amount yet. A settled sum with no transfer is the real 0 and stays 0.
  run noAmountIsNamedTest =
    init
      .then(sendMsg(msgIssueA)).then(deliver(msgIssueA))
      .expect(collateralCalls.get(COLLATERAL_CALL_A).agreedAmount == NO_AMOUNT and collateralCalls.get(COLLATERAL_CALL_A).disputedAmount == NO_AMOUNT
        and settledSum(settlements, COLLATERAL_CALL_A) == 0 and safety)
}

module collateral_call_tests {
  import collateral_call_scenarios.*
}

// Scenario-level controls for the mutants that random sampling does not reach at the
// gate's 20000 samples (design note D, "Random sampling"). One parameterised module
// (as host_supply_scenarios with SCEN): the test modules below instantiate it with
// their mutant. Each control must fail on its named scenario with QNT508 (expect).
module collateral_call_mutant_scenarios {
  import entities.* from "../entities"
  import collateral_call_defs.* from "./collateral_call_defs"
  const SCEN_MUTANT: str
  import collateral_call_model(
    MUTANT = SCEN_MUTANT,
    COLLATERAL_CALLS = collateralCallsOf(3),
    SETTLEMENTS = settlementsOf(3),
    DATES = idsOf(2),
    AMOUNTS = Set(1, 2, 3),
    CONF_REFS = Set(0, 1),
    BALANCE_VERSIONS = MC_BALANCE_VERSIONS,
    OPENING_BALANCE = 0,
    MAX_FAULTS = 2,
  ).* from "./collateral_call"

  pure val COLLATERAL_CALL_A = firstId
  pure val COLLATERAL_CALL_B = firstId + 1
  pure val SETT_A = firstId
  pure val DAY_0 = firstId
  pure val DAY_1 = firstId + 1
  pure val msgIssueA: Msg = MIssued({ collateralCallId: COLLATERAL_CALL_A, payer: Counterparty, valuationDate: DAY_0, amount: 2 })
  pure val msgIssueA3: Msg = MIssued({ collateralCallId: COLLATERAL_CALL_A, payer: Counterparty, valuationDate: DAY_0, amount: 3 })
  pure val msgIssueB: Msg = MIssued({ collateralCallId: COLLATERAL_CALL_B, payer: Counterparty, valuationDate: DAY_0, amount: 3 })
  pure val msgAgreeA: Msg = MAgreed({ collateralCallId: COLLATERAL_CALL_A })
  pure val msgDisputeA: Msg = MDisputed({ collateralCallId: COLLATERAL_CALL_A, disputedAmount: 1 })
  pure val msgResolveA: Msg = MResolved({ collateralCallId: COLLATERAL_CALL_A, agreedAmount: 2 })
  pure val msgInstrS0: Msg = MInstructed({ settlementId: SETT_A, collateralCallId: COLLATERAL_CALL_A, amount: 2 })
  pure val msgInstrS0One: Msg = MInstructed({ settlementId: SETT_A, collateralCallId: COLLATERAL_CALL_A, amount: 1 })
  pure val msgConfS0: Msg = MConfirmed({ settlementId: SETT_A, confRef: 0, settledOn: DAY_0 })
  pure val msgFailS0: Msg = MFailed({ settlementId: SETT_A })
  pure val msgBalD0K0: Msg = MBalance({ valuationDate: DAY_0, knownAt: 0, amount: 0 })
  pure val msgBalD0K1: Msg = MBalance({ valuationDate: DAY_0, knownAt: 1, amount: 1 })
  pure val msgBalD1K0: Msg = MBalance({ valuationDate: DAY_1, knownAt: 0, amount: 1 })
  pure val msgIssueOne: Msg = MIssued({ collateralCallId: COLLATERAL_CALL_A, payer: Counterparty, valuationDate: DAY_0, amount: 1 })
  pure val msgInstrOne: Msg = MInstructed({ settlementId: SETT_A, collateralCallId: COLLATERAL_CALL_A, amount: 1 })

  run duplicateConfirmationTest =
    init
      .then(sendMsg(msgIssueA)).then(deliver(msgIssueA))
      .then(sendMsg(msgAgreeA)).then(deliver(msgAgreeA))
      .then(sendMsg(msgInstrS0)).then(deliver(msgInstrS0))
      .then(sendMsg(msgConfS0)).then(deliver(msgConfS0)).then(deliver(msgConfS0))
      .expect(settlements.get(SETT_A).status == TransferSettled and countedTimes.get(SETT_A) == 1
        and collateralCalls.get(COLLATERAL_CALL_A).status == CollateralCallSettled and faults == 1 and safety)

  run supersedeRefusedWhenPendingTest =
    init
      .then(sendMsg(msgIssueA3)).then(deliver(msgIssueA3))
      .then(sendMsg(msgDisputeA)).then(deliver(msgDisputeA))
      .then(sendMsg(msgInstrS0One)).then(deliver(msgInstrS0One))
      .then(sendMsg(msgIssueB)).then(deliver(msgIssueB))
      .expect(collateralCalls.get(COLLATERAL_CALL_A).status == Disputed and collateralCalls.get(COLLATERAL_CALL_B).status == Issued
        and dupKeys.contains({ payer: Counterparty, valuationDate: DAY_0 }) and safety)

  run lateFailAfterSettledTest =
    init
      .then(sendMsg(msgIssueA)).then(deliver(msgIssueA))
      .then(sendMsg(msgAgreeA)).then(deliver(msgAgreeA))
      .then(sendMsg(msgInstrS0)).then(deliver(msgInstrS0))
      .then(sendMsg(msgConfS0)).then(deliver(msgConfS0))
      .then(sendMsg(msgFailS0)).then(deliver(msgFailS0))
      .expect(settlements.get(SETT_A).status == TransferSettled and excMsgs.contains(msgFailS0)
        and safety)

  run breakClearedAfterConfirmationTest =
    init
      .then(sendMsg(msgBalD0K1)).then(deliver(msgBalD0K1))
      .expect(breakOpen.get(DAY_0) and safety)
      .then(sendMsg(msgIssueOne)).then(deliver(msgIssueOne))
      .then(sendMsg(msgAgreeA)).then(deliver(msgAgreeA))
      .then(sendMsg(msgInstrOne)).then(deliver(msgInstrOne))
      .then(sendMsg(msgConfS0)).then(deliver(msgConfS0))
      .expect(not(breakOpen.get(DAY_0)) and not(notBreakCleared) and safety)

  run confirmationBeforeInstructionTest =
    init
      .then(sendMsg(msgIssueA)).then(deliver(msgIssueA))
      .then(sendMsg(msgAgreeA)).then(deliver(msgAgreeA))
      .then(sendMsg(msgConfS0)).then(deliver(msgConfS0))
      .expect(parked.size() == 1 and settlements.get(SETT_A).status == NotInstructed and safety)
      .then(sendMsg(msgInstrS0)).then(deliver(msgInstrS0))
      .expect(settlements.get(SETT_A).status == TransferSettled and parked.size() == 0
        and collateralCalls.get(COLLATERAL_CALL_A).status == CollateralCallSettled and not(notParkedApplied) and safety)

  run balanceOutOfOrderTest =
    init
      .then(sendMsg(msgBalD1K0)).then(deliver(msgBalD1K0))
      .then(sendMsg(msgBalD0K1)).then(deliver(msgBalD0K1))
      .then(sendMsg(msgBalD0K0)).then(deliver(msgBalD0K0))
      .expect(balApplied.get(DAY_0).knownAt == 1 and breakOpen.get(DAY_0) and breakOpen.get(DAY_1)
        and safety)

  run undisputedMovesTest =
    init
      .then(sendMsg(msgIssueA3)).then(deliver(msgIssueA3))
      .then(sendMsg(msgDisputeA)).then(deliver(msgDisputeA))
      .then(sendMsg(msgInstrS0)).then(deliver(msgInstrS0))
      .then(sendMsg(msgConfS0)).then(deliver(msgConfS0))
      .expect(settlements.get(SETT_A).status == TransferSettled and collateralCalls.get(COLLATERAL_CALL_A).status == Disputed
        and safety)
      .then(sendMsg(msgResolveA)).then(deliver(msgResolveA))
      .expect(collateralCalls.get(COLLATERAL_CALL_A).status == CollateralCallSettled and safety)

  // A part of the agreed amount settles: the collateral call stays agreed until the whole amount is settled.
  run partialSettleStaysAgreedTest =
    init
      .then(sendMsg(msgIssueA3)).then(deliver(msgIssueA3))
      .then(sendMsg(msgAgreeA)).then(deliver(msgAgreeA))
      .then(sendMsg(msgInstrS0One)).then(deliver(msgInstrS0One))
      .then(sendMsg(msgConfS0)).then(deliver(msgConfS0))
      .expect(settlements.get(SETT_A).status == TransferSettled and collateralCalls.get(COLLATERAL_CALL_A).status == Agreed
        and safety)
}

// The test modules the gate runs: one per scenario-level mutant.
module collateral_call_tests_drop_early_confirmation {
  import entities.* from "../entities"
  import collateral_call_defs.* from "./collateral_call_defs"
  import collateral_call_mutant_scenarios(SCEN_MUTANT = "drop_early_confirmation", COLLATERAL_CALLS = collateralCallsOf(3),
    SETTLEMENTS = settlementsOf(3), DATES = idsOf(2), AMOUNTS = Set(1, 2, 3), CONF_REFS = Set(0, 1),
    BALANCE_VERSIONS = MC_BALANCE_VERSIONS, OPENING_BALANCE = 0, MAX_FAULTS = 2).*
}

module collateral_call_tests_arrival_order {
  import entities.* from "../entities"
  import collateral_call_defs.* from "./collateral_call_defs"
  import collateral_call_mutant_scenarios(SCEN_MUTANT = "arrival_order", COLLATERAL_CALLS = collateralCallsOf(3),
    SETTLEMENTS = settlementsOf(3), DATES = idsOf(2), AMOUNTS = Set(1, 2, 3), CONF_REFS = Set(0, 1),
    BALANCE_VERSIONS = MC_BALANCE_VERSIONS, OPENING_BALANCE = 0, MAX_FAULTS = 2).*
}

module collateral_call_tests_undisputed_held {
  import entities.* from "../entities"
  import collateral_call_defs.* from "./collateral_call_defs"
  import collateral_call_mutant_scenarios(SCEN_MUTANT = "undisputed_held", COLLATERAL_CALLS = collateralCallsOf(3),
    SETTLEMENTS = settlementsOf(3), DATES = idsOf(2), AMOUNTS = Set(1, 2, 3), CONF_REFS = Set(0, 1),
    BALANCE_VERSIONS = MC_BALANCE_VERSIONS, OPENING_BALANCE = 0, MAX_FAULTS = 2).*
}

module collateral_call_tests_settle_early {
  import entities.* from "../entities"
  import collateral_call_defs.* from "./collateral_call_defs"
  import collateral_call_mutant_scenarios(SCEN_MUTANT = "settle_early", COLLATERAL_CALLS = collateralCallsOf(3),
    SETTLEMENTS = settlementsOf(3), DATES = idsOf(2), AMOUNTS = Set(1, 2, 3), CONF_REFS = Set(0, 1),
    BALANCE_VERSIONS = MC_BALANCE_VERSIONS, OPENING_BALANCE = 0, MAX_FAULTS = 2).*
}

module collateral_call_tests_count_duplicate {
  import entities.* from "../entities"
  import collateral_call_defs.* from "./collateral_call_defs"
  import collateral_call_mutant_scenarios(SCEN_MUTANT = "count_duplicate", COLLATERAL_CALLS = collateralCallsOf(3),
    SETTLEMENTS = settlementsOf(3), DATES = idsOf(2), AMOUNTS = Set(1, 2, 3), CONF_REFS = Set(0, 1),
    BALANCE_VERSIONS = MC_BALANCE_VERSIONS, OPENING_BALANCE = 0, MAX_FAULTS = 2).*
}

module collateral_call_tests_supersede_pending {
  import entities.* from "../entities"
  import collateral_call_defs.* from "./collateral_call_defs"
  import collateral_call_mutant_scenarios(SCEN_MUTANT = "supersede_pending", COLLATERAL_CALLS = collateralCallsOf(3),
    SETTLEMENTS = settlementsOf(3), DATES = idsOf(2), AMOUNTS = Set(1, 2, 3), CONF_REFS = Set(0, 1),
    BALANCE_VERSIONS = MC_BALANCE_VERSIONS, OPENING_BALANCE = 0, MAX_FAULTS = 2).*
}

module collateral_call_tests_fail_reverses {
  import entities.* from "../entities"
  import collateral_call_defs.* from "./collateral_call_defs"
  import collateral_call_mutant_scenarios(SCEN_MUTANT = "fail_reverses", COLLATERAL_CALLS = collateralCallsOf(3),
    SETTLEMENTS = settlementsOf(3), DATES = idsOf(2), AMOUNTS = Set(1, 2, 3), CONF_REFS = Set(0, 1),
    BALANCE_VERSIONS = MC_BALANCE_VERSIONS, OPENING_BALANCE = 0, MAX_FAULTS = 2).*
}

module collateral_call_tests_stale_break {
  import entities.* from "../entities"
  import collateral_call_defs.* from "./collateral_call_defs"
  import collateral_call_mutant_scenarios(SCEN_MUTANT = "stale_break", COLLATERAL_CALLS = collateralCallsOf(3),
    SETTLEMENTS = settlementsOf(3), DATES = idsOf(2), AMOUNTS = Set(1, 2, 3), CONF_REFS = Set(0, 1),
    BALANCE_VERSIONS = MC_BALANCE_VERSIONS, OPENING_BALANCE = 0, MAX_FAULTS = 2).*
}
