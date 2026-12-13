# Run from the repository root:
#   elixir tools/test/entity_gen_test.exs
# Needs `allium` and `quint` (0.33.1) on PATH.
System.put_env("ENTITY_GEN_LIB", "1")
Code.require_file(Path.expand("../entity_gen/entity_gen.exs", __DIR__))
ExUnit.start()

defmodule EntityGenTest do
  use ExUnit.Case, async: false

  @root Path.expand("../..", __DIR__)
  @fixtures Path.expand("fixtures/entity_gen", __DIR__)
  @spec_fixture Path.join(@fixtures, "order.allium")
  @map_fixture Path.join(@fixtures, "order.mapping.json")
  @script Path.join(@root, "tools/entity_gen/entity_gen.exs")
  @map_02 "tools/entity_gen/mappings/02-calculation-graph.json"
  @spec_02 "specs/calculation/02-calculation-graph.allium"
  @gen_02 "models/generated/calculation_graph_types.qnt"

  # A copy of the fixture mapping with `edit` applied to its decoded JSON.
  defp mapping(edit) do
    {:ok, map} = JSON.decode(File.read!(@map_fixture))
    dir = Path.join(System.tmp_dir!(), "entity_gen_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    path = Path.join(dir, "mapping.json")
    File.write!(path, JSON.encode!(edit.(map)))
    path
  end

  defp put_in_fixture(map, [entity, field], value) do
    put_in(map, ["entities", entity, "fields", field], value)
  end

  defp errors!(result) do
    assert {:error, msgs} = result
    Enum.join(msgs, "\n")
  end

  # Runs quint typecheck on text written to a temp file (no imports).
  defp typecheck_text(text) do
    dir = Path.join(System.tmp_dir!(), "entity_gen_tc_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    path = Path.join(dir, "order_types.qnt")
    File.write!(path, text)
    System.cmd("quint", ["typecheck", path], stderr_to_stdout: true)
  end

  test "happy path: fixture generates typed records and enums that typecheck" do
    assert {:ok, text, summary} = EntityGen.generate(@spec_fixture, @map_fixture)

    assert text =~ ~r/^\/\/ GENERATED from .*order\.allium by tools\/entity_gen; do not edit\./m
    assert text =~ "type OrderStatus = | Open | Paid | Cancelled | NoOrder"
    assert text =~ "customer: int"
    assert text =~ "status: OrderStatus"
    refute text =~ "amount"
    refute text =~ "note"
    assert summary =~ "entities: 2 projected, 0 excluded"
    assert summary =~ "fields: 3 kept, 2 dropped, 0 unmapped"

    {tc, status} = typecheck_text(text)
    assert status == 0, tc
  end

  test "generation is deterministic" do
    assert {:ok, a, _} = EntityGen.generate(@spec_fixture, @map_fixture)
    assert {:ok, b, _} = EntityGen.generate(@spec_fixture, @map_fixture)
    assert a == b
  end

  test "silent field drop is refused, naming entity and field" do
    path = mapping(&update_in(&1, ["entities", "Order", "fields"], fn f -> Map.delete(f, "amount") end))
    msg = errors!(EntityGen.generate(@spec_fixture, path))
    assert msg =~ "entity Order field amount"
    assert msg =~ "neither kept"

    {out, status} =
      System.cmd("elixir", [@script, "--spec", @spec_fixture, "--mapping", path],
        stderr_to_stdout: true, env: [{"ENTITY_GEN_LIB", nil}])

    assert status != 0
    assert out =~ "entity Order field amount"
  end

  test "a drop without a reason is refused" do
    path = mapping(&put_in_fixture(&1, ["Order", "amount"], %{"drop" => ""}))
    msg = errors!(EntityGen.generate(@spec_fixture, path))
    assert msg =~ "entity Order field amount is dropped without a reason"
  end

  test "a field the spec does not declare is refused" do
    path = mapping(&put_in_fixture(&1, ["Order", "bogus"], %{"keep" => "int"}))
    msg = errors!(EntityGen.generate(@spec_fixture, path))
    assert msg =~ "mapping names field bogus"
    assert msg =~ "Order"
  end

  test "an entity the spec does not declare is refused" do
    path = mapping(&put_in(&1, ["entities", "Ghost"], %{"quint" => "Ghost", "fields" => %{}}))
    msg = errors!(EntityGen.generate(@spec_fixture, path))
    assert msg =~ "mapping names entity Ghost"
  end

  test "a spec entity that the mapping does not mention is refused" do
    path = mapping(&Map.update!(&1, "entities", fn e -> Map.delete(e, "Customer") end))
    msg = errors!(EntityGen.generate(@spec_fixture, path))
    assert msg =~ "spec entity Customer is neither projected nor excluded"
  end

  test "an enum value missing from the mapping is refused" do
    path = mapping(&update_in(&1, ["enums", "OrderStatus", "variants"], fn v -> Map.delete(v, "paid") end))
    msg = errors!(EntityGen.generate(@spec_fixture, path))
    assert msg =~ "spec value paid has no variant in the mapping"
  end

  test "a variant the spec does not declare is refused" do
    path = mapping(&put_in(&1, ["enums", "OrderStatus", "variants", "shipped"], "Shipped"))
    msg = errors!(EntityGen.generate(@spec_fixture, path))
    assert msg =~ "mapping variant shipped is not a value"
  end

  test "real spec 02: generated types typecheck together with models/entities.qnt" do
    {out, status} =
      System.cmd("elixir",
        [@script, "--spec", @spec_02, "--mapping", @map_02, "--out", @gen_02],
        cd: @root, stderr_to_stdout: true, env: [{"ENTITY_GEN_LIB", nil}])

    assert status == 0, out
    assert out =~ "entities: 3 projected, 1 excluded"

    {tc, tc_status} = System.cmd("quint", ["typecheck", Path.join(@root, @gen_02)], cd: @root, stderr_to_stdout: true)
    assert tc_status == 0, tc
  end
end
