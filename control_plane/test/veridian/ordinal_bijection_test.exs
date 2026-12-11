defmodule Veridian.OrdinalBijectionTest do
  # D-121: model ids are 0-based. An adapter maps model ids to implementation values;
  # for each dense model universe the map must give one distinct, valid value per
  # entity, including the first (0) and the last, and must not treat 0 as none.
  # The negative control at the end proves the assertions can fail.
  use ExUnit.Case, async: true

  alias Veridian.Test.{CalcGraphCalcStoreAdapter, DispatchCalcStoreAdapter, CalcStoreFenceAdapter}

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
