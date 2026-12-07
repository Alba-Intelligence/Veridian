defmodule Veridian.LedgerKeysTest do
  @moduledoc """
  `Veridian.Ledger.new_keys/1`: fencing keys from the `ledger_dispatch_keys`
  sequence (D-104). Keys are unique, and a rolled-back transaction does not
  give its keys back.
  """
  use Veridian.DataCase, async: false

  alias Veridian.Ledger
  alias Veridian.Repo

  test "new_keys(0) is []" do
    assert Ledger.new_keys(0) == []
  end

  test "new_keys(5) gives 5 distinct integers" do
    keys = Ledger.new_keys(5)
    assert length(keys) == 5
    assert Enum.all?(keys, &is_integer/1)
    assert length(Enum.uniq(keys)) == 5
  end

  test "two calls never overlap" do
    first = Ledger.new_keys(10)
    second = Ledger.new_keys(10)
    assert MapSet.disjoint?(MapSet.new(first), MapSet.new(second))
  end

  test "keys are not reused after a rolled-back transaction" do
    {:error, drawn} = Repo.transaction(fn -> Repo.rollback(Ledger.new_keys(3)) end)
    assert length(drawn) == 3

    after_rollback = Ledger.new_keys(3)
    assert MapSet.disjoint?(MapSet.new(drawn), MapSet.new(after_rollback))
  end
end
