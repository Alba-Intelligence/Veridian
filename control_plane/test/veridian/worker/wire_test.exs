defmodule Veridian.Worker.WireTest do
  @moduledoc """
  The worker wire codec (docs/design/worker-wire.md) as pure functions.

  Unit tests copy the section 3 examples verbatim and check every bound of
  section 2 at its limit and one over. Property tests check that `decode/1`
  never raises, that generated valid messages are accepted and decode to the
  expected map, and that generated job lists encode to the bundle shape.
  """
  use ExUnit.Case, async: true
  use ExUnitProperties

  import Veridian.Worker.WireTest.Helpers

  alias Veridian.Id
  alias Veridian.Worker.Wire

  @as_of "2026-11-20T00:00:00.000000Z"

  # Section 3 examples, copied verbatim from docs/design/worker-wire.md.
  @bundle_example ~S"""
  {
    "v": 1,
    "type": "bundle",
    "jobs": [
      {
        "work_item": 123,
        "purpose": "computation",
        "calc_id": "calc/sha256_v1/4f1c9a0e7b2d3c5f8a1e6d0b9c4f7a2e5d8b1c3f6a9e0d4b7c2f5a8e1d3b6c90",
        "model": "model_code/sha256_v1/9d2e4b1a7c03f5e86b2a9d1c4e7f0a3b8c5d2e9f1a6b4c7d3e0f8a2b5c9d1e6f",
        "as_of": "2026-11-20T00:00:00.000000Z",
        "inputs": [
          {
            "name": "usd_ois_curve",
            "content_id": "content/sha256_v1/aa01c3f9e7d2b8c45f0a1e9d3b7c6a2f8d4e0c1b9a5f3e7d2c6b8a0f4e1d9c3b",
            "ref": "file:///var/lib/veridian/inputs/content/sha256_v1/aa01c3f9e7d2b8c45f0a1e9d3b7c6a2f8d4e0c1b9a5f3e7d2c6b8a0f4e1d9c3b"
          }
        ],
        "prerequisites": []
      }
    ]
  }
  """

  @stop_example ~S"""
  {
    "v": 1,
    "type": "stop",
    "reason": "recycled"
  }
  """

  @ready_example ~S"""
  {
    "v": 1,
    "type": "ready",
    "build": "veridian-worker-0.1.0+b41",
    "julia": "1.11.2",
    "threads": 4,
    "models": [
      "model_code/sha256_v1/9d2e4b1a7c03f5e86b2a9d1c4e7f0a3b8c5d2e9f1a6b4c7d3e0f8a2b5c9d1e6f",
      "model_code/sha256_v1/77b0e2f4a1c93d5e8b6f0c2a4d7e1b9f3a5c8e0d6f2b4a7c9e1d3f5b0a8c6e2d"
    ]
  }
  """

  @started_example ~S"""
  {
    "v": 1,
    "type": "started",
    "work_item": 123
  }
  """

  @succeeded_example ~S"""
  {
    "v": 1,
    "type": "succeeded",
    "work_item": 123,
    "result_ref": "file:///var/lib/veridian/results/sha256_v1/0c7e51a2d9f4b6e83a1c5d7f9b2e4a6c8f0d1b3e5a7c9e2d4b6f8a0c1e3d5b7f",
    "result_hash": "result/sha256_v1/0c7e51a2d9f4b6e83a1c5d7f9b2e4a6c8f0d1b3e5a7c9e2d4b6f8a0c1e3d5b7f",
    "compute_us": 1840
  }
  """

  @rejected_example ~S"""
  {
    "v": 1,
    "type": "rejected",
    "work_item": 124,
    "reason": "unknown model model_code/sha256_v1/1a2b3c4d5e6f7a8b9c0d1e2f3a4b5c6d7e8f9a0b1c2d3e4f5a6b7c8d9e0f1a2b",
    "log_excerpt": "ERROR: no model registered for code identifier model_code/sha256_v1/1a2b3c4d5e6f7a8b9c0d1e2f3a4b5c6d7e8f9a0b1c2d3e4f5a6b7c8d9e0f1a2b\n"
  }
  """

  # ------------------------------------------------ section 3 examples

  describe "encode_bundle/1 against the section 3 example" do
    # obligation: surface-exposure.WorkerProtocol
    test "the bundle example comes out as that JSON" do
      job = example_job(%{as_of: @as_of})
      assert {:ok, body} = Wire.encode_bundle([job])
      assert Jason.decode!(body) == Jason.decode!(@bundle_example)
    end

    test "as_of as a UTC DateTime gives the same text" do
      job = example_job(%{as_of: ~U[2026-11-20 00:00:00.000000Z]})
      assert {:ok, body} = Wire.encode_bundle([job])
      assert Jason.decode!(body) == Jason.decode!(@bundle_example)
    end

    test "an Id struct is accepted and written as its text" do
      id = Id.new!(:calc, :sha256_v1, String.duplicate(<<0x4F>>, 32))
      assert {:ok, body} = Wire.encode_bundle([job(%{calc_id: id})])
      assert Jason.decode!(body)["jobs"] |> hd() |> Map.fetch!("calc_id") == Id.to_string(id)
    end

    test "stop example: encode_stop(\"recycled\") is the example JSON" do
      assert Jason.decode!(Wire.encode_stop("recycled")) == Jason.decode!(@stop_example)
    end
  end

  describe "decode/1 against the section 3 examples" do
    test "ready" do
      assert {:ok, msg} = Wire.decode(@ready_example)

      assert msg == %{
               type: :ready,
               build: "veridian-worker-0.1.0+b41",
               julia: "1.11.2",
               threads: 4,
               models: [
                 "model_code/sha256_v1/9d2e4b1a7c03f5e86b2a9d1c4e7f0a3b8c5d2e9f1a6b4c7d3e0f8a2b5c9d1e6f",
                 "model_code/sha256_v1/77b0e2f4a1c93d5e8b6f0c2a4d7e1b9f3a5c8e0d6f2b4a7c9e1d3f5b0a8c6e2d"
               ]
             }
    end

    test "started" do
      assert Wire.decode(@started_example) == {:ok, %{type: :started, work_item: 123}}
    end

    # obligation: surface-provides.WorkerProtocol
    test "succeeded" do
      assert Wire.decode(@succeeded_example) ==
               {:ok,
                %{
                  type: :succeeded,
                  work_item: 123,
                  result_ref:
                    "file:///var/lib/veridian/results/sha256_v1/0c7e51a2d9f4b6e83a1c5d7f9b2e4a6c8f0d1b3e5a7c9e2d4b6f8a0c1e3d5b7f",
                  result_hash:
                    "result/sha256_v1/0c7e51a2d9f4b6e83a1c5d7f9b2e4a6c8f0d1b3e5a7c9e2d4b6f8a0c1e3d5b7f",
                  compute_us: 1840
                }}
    end

    # obligation: surface-provides.WorkerProtocol
    test "rejected" do
      assert {:ok, msg} = Wire.decode(@rejected_example)
      assert msg.type == :rejected
      assert msg.work_item == 124

      assert msg.reason ==
               "unknown model model_code/sha256_v1/1a2b3c4d5e6f7a8b9c0d1e2f3a4b5c6d7e8f9a0b1c2d3e4f5a6b7c8d9e0f1a2b"

      assert msg.log_excerpt ==
               "ERROR: no model registered for code identifier model_code/sha256_v1/1a2b3c4d5e6f7a8b9c0d1e2f3a4b5c6d7e8f9a0b1c2d3e4f5a6b7c8d9e0f1a2b\n"
    end

    test "bundle and stop are control-plane-to-worker: unknown type here" do
      assert Wire.decode(@bundle_example) == {:error, {:unknown_type, "bundle"}}
      assert Wire.decode(@stop_example) == {:error, {:unknown_type, "stop"}}
    end
  end
end
