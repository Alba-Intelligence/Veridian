defmodule Veridian.Collateral do
  @moduledoc """
  The collateral lifecycle's Ash domain: collateral calls as the collateral system
  reports them, their collateral settlements, parked confirmations, balance
  contributions, collateral balance versions, lifecycle exceptions and the receipt of
  every delivered event (specs `specs/collateral/32c-collateral-call-lifecycle.allium`
  and `32c-b-collateral-call-settlement.allium`; D-144, D-146; design note
  `docs/design/collateral-call-records-design.md` section B).

  Veridian records these events and issues none (D-139). The rules live in the pure
  core (`Veridian.Collateral.Lifecycle`, `SettlementLifecycle`, `BalanceLifecycle`);
  `Veridian.Collateral.Intake` applies them to these tables, one transaction per event.
  Balance breaks are `Veridian.Reconciliation.ReconciliationBreak` rows (spec 16).

  Every amount is in the agreement's base currency (single currency in slice 1, D-146
  G-Q7); money is an unconstrained `numeric` with a check of at most 4 decimals, never
  rounded (D-004). Nothing is deleted (D-146 G-Q8).
  """
  use Ash.Domain

  resources do
    resource Veridian.Collateral.CollateralCall
    resource Veridian.Collateral.CollateralSettlement
    resource Veridian.Collateral.BalanceContribution
    resource Veridian.Collateral.ParkedConfirmation
    resource Veridian.Collateral.CollateralBalanceVersion
    resource Veridian.Collateral.LifecycleException
    resource Veridian.Collateral.LifecycleEventReceipt
  end
end
