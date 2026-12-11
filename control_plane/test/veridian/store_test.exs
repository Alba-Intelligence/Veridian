defmodule Veridian.StoreTest do
  use Veridian.DataCase, async: false

  alias Veridian.Store.{CalcNode, Request, Step}

  @digest :binary.copy(<<7>>, 32)

  defp calc_node_attrs(extra \\ %{}) do
    Map.merge(
      %{
        calc_digest: @digest,
        calc_scheme: "sha256_v1",
        as_of: ~U[2026-11-20 00:00:00.000001Z]
      },
      extra
    )
  end

  test "a calculation node round-trips through Ash with its defaults" do
    calc_node = Ash.create!(CalcNode, calc_node_attrs())
    assert calc_node.status == :pending and calc_node.attempts == 0 and calc_node.reproducible

    [read] = Ash.read!(CalcNode)
    assert read.calc_digest == @digest
    assert read.as_of == ~U[2026-11-20 00:00:00.000001Z]
    assert read.tier == nil
  end

  test "a request, a step and its calculation node binding round-trip" do
    req = Ash.create!(Request, %{})
    assert req.status == :open
    step = Ash.create!(Step, %{request_id: req.id})
    assert step.status == :waiting and step.prerequisite_ids == []

    bound =
      Ash.update!(step, %{
        status: :running,
        calc_node_digest: @digest,
        calc_node_scheme: "sha256_v1"
      })

    assert bound.calc_node_digest == @digest
  end

  test "the database refuses a digest of the wrong size" do
    assert {:error, _} = Ash.create(CalcNode, calc_node_attrs(%{calc_digest: <<1, 2, 3>>}))
  end

  test "the database refuses a complete calculation node without a result, and a result without completion" do
    assert {:error, _} = Ash.create(CalcNode, calc_node_attrs(%{status: :complete}))

    assert {:error, _} =
             Ash.create(
               CalcNode,
               calc_node_attrs(%{result_digest: @digest, result_scheme: "sha256_v1"})
             )

    assert {:ok, _} =
             Ash.create(
               CalcNode,
               calc_node_attrs(%{
                 status: :complete,
                 result_digest: @digest,
                 result_scheme: "sha256_v1",
                 tier: :hot
               })
             )
  end

  test "one calculation node per calc_id" do
    Ash.create!(CalcNode, calc_node_attrs())
    assert {:error, _} = Ash.create(CalcNode, calc_node_attrs())
  end
end
