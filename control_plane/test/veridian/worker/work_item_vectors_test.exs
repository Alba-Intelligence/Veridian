defmodule Veridian.Worker.WorkItemVectorsTest do
  @moduledoc """
  The wire work item id against the shared golden vectors
  (`julia/VeridianWorker/test/fixtures/work_item_vectors.json`, also read by the Julia
  worker test). Work item ids are 0-based identities: 0 is the first, and 0 is accepted
  and echoed back unchanged.
  """
  use ExUnit.Case, async: true

  import Veridian.Worker.WireTest.Helpers

  alias Veridian.Test.WorkItemVectors
  alias Veridian.Worker.Wire

  test "the first work item id is 0 and 0 is a valid vector" do
    assert WorkItemVectors.first() == 0
    assert 0 in WorkItemVectors.valid()
  end

  for v <- WorkItemVectors.valid() do
    test "work item #{inspect(v)} is accepted and echoed back unchanged" do
      v = unquote(v)

      assert {:ok, %{type: :started, work_item: ^v}} =
               Wire.decode(Jason.encode!(%{"v" => 1, "type" => "started", "work_item" => v}))

      assert {:ok, body} = Wire.encode_bundle([job(%{work_item_id: v})])
      assert [%{"work_item" => ^v}] = Jason.decode!(body)["jobs"]
    end
  end

  for v <- WorkItemVectors.invalid() do
    test "work item #{inspect(v)} is refused" do
      v = unquote(v)

      assert {:error, _} =
               Wire.decode(Jason.encode!(%{"v" => 1, "type" => "started", "work_item" => v}))

      assert {:error, {:invalid_job, _, :work_item}} =
               Wire.encode_bundle([job(%{work_item_id: v})])
    end
  end
end
