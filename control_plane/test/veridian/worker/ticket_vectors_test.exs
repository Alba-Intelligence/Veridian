defmodule Veridian.Worker.TicketVectorsTest do
  @moduledoc """
  The wire ticket id against the shared golden vectors
  (`julia/VeridianWorker/test/fixtures/ticket_vectors.json`, also read by the Julia
  worker test). Ticket ids are 0-based identities: 0 is the first, and 0 is accepted
  and echoed back unchanged.
  """
  use ExUnit.Case, async: true

  import Veridian.Worker.WireTest.Helpers

  alias Veridian.Test.TicketVectors
  alias Veridian.Worker.Wire

  test "the first ticket id is 0 and 0 is a valid vector" do
    assert TicketVectors.first() == 0
    assert 0 in TicketVectors.valid()
  end

  for v <- TicketVectors.valid() do
    test "ticket #{inspect(v)} is accepted and echoed back unchanged" do
      v = unquote(v)

      assert {:ok, %{type: :started, ticket: ^v}} =
               Wire.decode(Jason.encode!(%{"v" => 1, "type" => "started", "ticket" => v}))

      assert {:ok, body} = Wire.encode_bundle([job(%{ticket_id: v})])
      assert [%{"ticket" => ^v}] = Jason.decode!(body)["jobs"]
    end
  end

  for v <- TicketVectors.invalid() do
    test "ticket #{inspect(v)} is refused" do
      v = unquote(v)

      assert {:error, _} =
               Wire.decode(Jason.encode!(%{"v" => 1, "type" => "started", "ticket" => v}))

      assert {:error, {:invalid_job, _, :ticket}} = Wire.encode_bundle([job(%{ticket_id: v})])
    end
  end
end
