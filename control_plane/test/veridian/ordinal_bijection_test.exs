defmodule Veridian.OrdinalBijectionTest do
  # D-121: model ids are 0-based. An adapter maps model ids to implementation values;
  # for each dense model universe the map must give one distinct, valid value per
  # entity, including the first (0) and the last, and must not treat 0 as none.
  # The negative control at the end proves the assertions can fail.
  use ExUnit.Case, async: true

  alias Veridian.Test.{
    CalcGraphCalcStoreAdapter,
    DispatchCalcStoreAdapter,
    CalcStoreFenceAdapter,
    CollateralCallProjection
  }

  # Checks one adapter map over a dense model universe (which must start at 0).
  # `none` is the value that would mean "no entity"; no model id may map to it.
  defp assert_bijection(map_fun, universe, none) do
    assert hd(universe) == 0, "the model universe must start at 0 (D-121)"
    images = Enum.map(universe, map_fun)

    # count: one image per model entity, all distinct
    assert length(Enum.uniq(images)) == length(universe)

    # first: model 0 maps to a real value, never to none, and is distinct from the last
    first = hd(images)
    refute first == none, "model id 0 maps to none"
    refute first == List.last(images), "model id 0 maps to the same value as the last id"

    # last: the last model id maps to a real value
    refute List.last(images) == none, "the last model id maps to none"

    # no skip: every model id, 0 included, is recovered by its image
    for {id, image} <- Enum.zip(universe, images) do
      assert Enum.find(universe, &(map_fun.(&1) == image)) == id
    end
  end

  describe "dispatch calculation store replay: calc/1 over the calculation node universe 0..2" do
    test "model calculation node 0 maps to a valid, distinct calc id; the map is a bijection (first, last, count)" do
      assert_bijection(&DispatchCalcStoreAdapter.calc/1, Enum.to_list(0..2), nil)
    end
  end

  describe "calculation store fence replay: calc/1 over the calculation node universe [0, 1]" do
    test "model calculation node 0 maps to a valid, distinct calc id; the map is a bijection (first, last, count)" do
      assert_bijection(&CalcStoreFenceAdapter.calc/1, [0, 1], nil)
    end
  end

  describe "calc graph calculation store replay: req_uuid/1 over the request universe 0..2" do
    test "model request 0 maps to a valid, distinct uuid; the map is a bijection (first, last, count)" do
      assert_bijection(&CalcGraphCalcStoreAdapter.req_uuid/1, [0, 1, 2], nil)
    end
  end

  # Collateral call replay (design note collateral-call-records-design.md section D): model
  # ids map to letter references (never digits, so nothing reads them as ordinals), day
  # ordinals to fixed dates from a list (never Date.add, D-121 (2)), amounts in units of
  # 10,000.0000; every "none" constant of the model (-1) maps to nil.
  describe "collateral call replay: the maps of CollateralCallProjection" do
    test "collateral call id 0..2 maps to CC-A..CC-C; a bijection; NO_COLLATERAL_CALL (-1) maps to nil" do
      assert_bijection(&CollateralCallProjection.collateral_call_ref/1, [0, 1, 2], nil)

      assert Enum.map(0..2, &CollateralCallProjection.collateral_call_ref/1) ==
               ["CC-A", "CC-B", "CC-C"]

      assert CollateralCallProjection.collateral_call_ref(-1) == nil
      assert CollateralCallProjection.collateral_call_id(nil) == -1

      for id <- 0..2 do
        ref = CollateralCallProjection.collateral_call_ref(id)
        assert CollateralCallProjection.collateral_call_id(ref) == id
      end
    end

    test "settlement id 0..2 maps to ST-A..ST-C; a bijection; NO_SETTLEMENT (-1) maps to nil" do
      assert_bijection(&CollateralCallProjection.settlement_ref/1, [0, 1, 2], nil)

      assert Enum.map(0..2, &CollateralCallProjection.settlement_ref/1) == [
               "ST-A",
               "ST-B",
               "ST-C"
             ]

      assert CollateralCallProjection.settlement_ref(-1) == nil
      assert CollateralCallProjection.settlement_id(nil) == -1

      for id <- 0..2 do
        assert CollateralCallProjection.settlement_id(CollateralCallProjection.settlement_ref(id)) ==
                 id
      end
    end

    test "confirmation reference 0..1 maps to CF-A, CF-B; a bijection; NO_CONFIRMATION (-1) maps to nil" do
      assert_bijection(&CollateralCallProjection.confirmation_ref/1, [0, 1], nil)
      assert Enum.map(0..1, &CollateralCallProjection.confirmation_ref/1) == ["CF-A", "CF-B"]
      assert CollateralCallProjection.confirmation_ref(-1) == nil
      assert CollateralCallProjection.confirmation_id(nil) == -1

      for id <- 0..1 do
        assert CollateralCallProjection.confirmation_id(
                 CollateralCallProjection.confirmation_ref(id)
               ) == id
      end
    end

    test "day ordinal 0..1 maps to the fixed dates 2026-12-15, 2026-12-16; NO_DATE (-1) maps to nil" do
      assert_bijection(&CollateralCallProjection.valuation_date/1, [0, 1], nil)

      assert Enum.map(0..1, &CollateralCallProjection.valuation_date/1) ==
               [~D[2026-12-15], ~D[2026-12-16]]

      assert CollateralCallProjection.valuation_date(-1) == nil
      assert CollateralCallProjection.day_ordinal(nil) == -1

      for d <- 0..1 do
        assert CollateralCallProjection.day_ordinal(CollateralCallProjection.valuation_date(d)) ==
                 d
      end
    end

    test "known-at ordinal 0..1 maps to two fixed, increasing timestamps; NO_KNOWN_AT (-1) maps to nil" do
      assert_bijection(&CollateralCallProjection.known_at/1, [0, 1], nil)
      [first, last] = Enum.map(0..1, &CollateralCallProjection.known_at/1)
      assert DateTime.compare(first, last) == :lt
      assert CollateralCallProjection.known_at(-1) == nil
      assert CollateralCallProjection.known_at_ordinal(nil) == -1

      for k <- 0..1 do
        assert CollateralCallProjection.known_at_ordinal(CollateralCallProjection.known_at(k)) ==
                 k
      end
    end

    test "amount n maps to n x 10,000.0000 (exact Decimal, 4 decimals); 0 is a real amount; NO_AMOUNT (-1) maps to nil" do
      assert_bijection(&CollateralCallProjection.amount/1, [0, 1, 2, 3], nil)
      assert CollateralCallProjection.amount(1) == Decimal.new("10000.0000")
      assert CollateralCallProjection.amount(0) == Decimal.new("0.0000")
      assert CollateralCallProjection.amount(-1) == nil
      assert CollateralCallProjection.amount_units(nil) == -1

      for n <- 0..3 do
        assert CollateralCallProjection.amount_units(CollateralCallProjection.amount(n)) == n
      end

      assert_raise ArgumentError, fn ->
        CollateralCallProjection.amount_units(Decimal.new("15000.0000"))
      end
    end

    test "payers map to :counterparty and :bank, one to one" do
      assert CollateralCallProjection.payer(:counterparty) == :counterparty
      assert CollateralCallProjection.payer(:bank) == :bank

      assert_raise FunctionClauseError, fn ->
        apply(CollateralCallProjection, :payer, [:neither])
      end
    end

    test "an id outside the model universe raises, it is never read as none" do
      assert_raise FunctionClauseError, fn -> CollateralCallProjection.collateral_call_ref(3) end
      assert_raise FunctionClauseError, fn -> CollateralCallProjection.settlement_ref(-2) end
      assert_raise FunctionClauseError, fn -> CollateralCallProjection.valuation_date(2) end

      assert_raise FunctionClauseError, fn ->
        CollateralCallProjection.collateral_call_id("CC-D")
      end
    end
  end

  describe "negative control" do
    test "a map that treats 0 as none is rejected" do
      as_none = fn
        0 -> nil
        n -> "entity-#{n}"
      end

      assert_raise ExUnit.AssertionError, fn ->
        assert_bijection(as_none, [0, 1, 2], nil)
      end
    end

    test "a map that is not one-to-one is rejected" do
      collapse = fn n -> if n == 2, do: "entity-1", else: "entity-#{n}" end

      assert_raise ExUnit.AssertionError, fn ->
        assert_bijection(collapse, [0, 1, 2], nil)
      end
    end

    test "a universe that does not start at 0 is rejected" do
      assert_raise ExUnit.AssertionError, fn ->
        assert_bijection(fn n -> "entity-#{n}" end, [1, 2, 3], nil)
      end
    end
  end
end
