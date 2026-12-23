defmodule Veridian.Reconciliation do
  @moduledoc """
  The reconciliation Ash domain (spec `specs/data/16-trade-and-reference-data.allium`):
  so far only `ReconciliationBreak`, the subset of spec 16 that the collateral balance
  break needs (D-146 G-Q3). The trades reconciliation of spec 16 reuses it later.
  """
  use Ash.Domain

  resources do
    resource Veridian.Reconciliation.ReconciliationBreak
  end
end
