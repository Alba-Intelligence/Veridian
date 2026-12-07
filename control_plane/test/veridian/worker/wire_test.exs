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

  alias Veridian.Id
  alias Veridian.Worker.Wire

  @max_ticket 9_007_199_254_740_991
  @max_frame 1_048_576

  @calc "calc/sha256_v1/" <> String.duplicate("4f", 32)
  @model "model_code/sha256_v1/" <> String.duplicate("9d", 32)
  @content "content/sha256_v1/" <> String.duplicate("aa", 32)
  @result "result/sha256_v1/" <> String.duplicate("0c", 32)
  @ref "file:///var/lib/veridian/inputs/usd_ois_curve"
  @as_of "2026-11-20T00:00:00.000000Z"

  # Section 3 examples, copied verbatim from docs/design/worker-wire.md.
  @bundle_example ~S"""
  {
    "v": 1,
    "type": "bundle",
    "jobs": [
      {
        "ticket": 123,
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
    "ticket": 123
  }
  """

  @succeeded_example ~S"""
  {
    "v": 1,
    "type": "succeeded",
    "ticket": 123,
    "result_ref": "file:///var/lib/veridian/results/sha256_v1/0c7e51a2d9f4b6e83a1c5d7f9b2e4a6c8f0d1b3e5a7c9e2d4b6f8a0c1e3d5b7f",
    "result_hash": "result/sha256_v1/0c7e51a2d9f4b6e83a1c5d7f9b2e4a6c8f0d1b3e5a7c9e2d4b6f8a0c1e3d5b7f",
    "compute_us": 1840
  }
  """

  @rejected_example ~S"""
  {
    "v": 1,
    "type": "rejected",
    "ticket": 124,
    "reason": "unknown model model_code/sha256_v1/1a2b3c4d5e6f7a8b9c0d1e2f3a4b5c6d7e8f9a0b1c2d3e4f5a6b7c8d9e0f1a2b",
    "log_excerpt": "ERROR: no model registered for code identifier model_code/sha256_v1/1a2b3c4d5e6f7a8b9c0d1e2f3a4b5c6d7e8f9a0b1c2d3e4f5a6b7c8d9e0f1a2b\n"
  }
  """

  @known_keys ~w(v type build julia threads models ticket result_ref result_hash
                 compute_us reason log_excerpt jobs extra)

  # ---------------------------------------------------------------- helpers

  defp recipe(changes \\ %{}) do
    Map.merge(
      %{model: @model, as_of: @as_of, inputs: [input()], prerequisites: []},
      changes
    )
  end

  defp input(changes \\ %{}) do
    Map.merge(%{name: "usd_ois_curve", content_id: @content, ref: @ref}, changes)
  end

  defp prereq(changes) do
    Map.merge(%{name: "upstream", result_id: @result, ref: @ref}, changes)
  end

  defp job(changes \\ %{}) do
    Map.merge(
      %{ticket_id: 1, calc_id: @calc, purpose: :computation, payload: recipe()},
      changes
    )
  end

  defp job_with(recipe_changes), do: job(%{payload: recipe(recipe_changes)})

  # The job of the section 3 bundle example, with the example's identifiers.
  defp example_job(recipe_changes) do
    %{
      ticket_id: 123,
      calc_id: "calc/sha256_v1/4f1c9a0e7b2d3c5f8a1e6d0b9c4f7a2e5d8b1c3f6a9e0d4b7c2f5a8e1d3b6c90",
      purpose: :computation,
      payload:
        recipe(
          Map.merge(
            %{
              model:
                "model_code/sha256_v1/9d2e4b1a7c03f5e86b2a9d1c4e7f0a3b8c5d2e9f1a6b4c7d3e0f8a2b5c9d1e6f",
              inputs: [
                %{
                  name: "usd_ois_curve",
                  content_id:
                    "content/sha256_v1/aa01c3f9e7d2b8c45f0a1e9d3b7c6a2f8d4e0c1b9a5f3e7d2c6b8a0f4e1d9c3b",
                  ref:
                    "file:///var/lib/veridian/inputs/content/sha256_v1/aa01c3f9e7d2b8c45f0a1e9d3b7c6a2f8d4e0c1b9a5f3e7d2c6b8a0f4e1d9c3b"
                }
              ],
              prerequisites: []
            },
            recipe_changes
          )
        )
    }
  end

  # A file:///<absolute path> reference of exactly `len` bytes (at least 9).
  defp file_ref(len), do: "file:///" <> String.duplicate("x", len - 8)

  defp ready_msg do
    %{
      "v" => 1,
      "type" => "ready",
      "build" => "b",
      "julia" => "1.11.2",
      "threads" => 4,
      "models" => []
    }
  end

  defp started_msg, do: %{"v" => 1, "type" => "started", "ticket" => 1}

  defp succeeded_msg do
    %{
      "v" => 1,
      "type" => "succeeded",
      "ticket" => 1,
      "result_ref" => @ref,
      "result_hash" => @result,
      "compute_us" => 0
    }
  end

  defp rejected_msg do
    %{"v" => 1, "type" => "rejected", "ticket" => 1, "reason" => "r", "log_excerpt" => ""}
  end

  defp decode_with(base, changes) do
    base |> Map.merge(changes) |> Jason.encode!() |> Wire.decode()
  end

  defp decode_map(map), do: map |> Jason.encode!() |> Wire.decode()

  defp body!({:ok, body}), do: body

  # ------------------------------------------------ section 3 examples

  describe "encode_bundle/1 against the section 3 example" do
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
      assert Wire.decode(@started_example) == {:ok, %{type: :started, ticket: 123}}
    end

    test "succeeded" do
      assert Wire.decode(@succeeded_example) ==
               {:ok,
                %{
                  type: :succeeded,
                  ticket: 123,
                  result_ref:
                    "file:///var/lib/veridian/results/sha256_v1/0c7e51a2d9f4b6e83a1c5d7f9b2e4a6c8f0d1b3e5a7c9e2d4b6f8a0c1e3d5b7f",
                  result_hash:
                    "result/sha256_v1/0c7e51a2d9f4b6e83a1c5d7f9b2e4a6c8f0d1b3e5a7c9e2d4b6f8a0c1e3d5b7f",
                  compute_us: 1840
                }}
    end

    test "rejected" do
      assert {:ok, msg} = Wire.decode(@rejected_example)
      assert msg.type == :rejected
      assert msg.ticket == 124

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

  # ------------------------------------------------ encode_bundle bounds

  describe "encode_bundle/1 bounds" do
    test "jobs: 1 and 1000 are accepted, 0 and 1001 refused" do
      assert {:ok, _} = Wire.encode_bundle([job()])
      assert {:ok, _} = Wire.encode_bundle(for(i <- 1..1000, do: job(%{ticket_id: i})))
      assert {:error, {:invalid_bundle, :jobs}} = Wire.encode_bundle([])

      assert {:error, {:invalid_bundle, :jobs}} =
               Wire.encode_bundle(for(i <- 1..1001, do: job(%{ticket_id: i})))
    end

    test "job order and tickets are kept" do
      jobs = [job(%{ticket_id: 5}), job(%{ticket_id: 3}), job(%{ticket_id: 9})]
      body = body!(Wire.encode_bundle(jobs))
      assert Enum.map(Jason.decode!(body)["jobs"], & &1["ticket"]) == [5, 3, 9]
    end

    test "ticket: 1 and 2^53-1 accepted, 0 and 2^53 and a string refused" do
      assert {:ok, _} = Wire.encode_bundle([job(%{ticket_id: 1})])
      assert {:ok, _} = Wire.encode_bundle([job(%{ticket_id: @max_ticket})])
      assert {:error, {:invalid_job, 0, :ticket}} = Wire.encode_bundle([job(%{ticket_id: 0})])

      assert {:error, {:invalid_job, _, :ticket}} =
               Wire.encode_bundle([job(%{ticket_id: @max_ticket + 1})])

      assert {:error, {:invalid_job, _, :ticket}} = Wire.encode_bundle([job(%{ticket_id: "1"})])
    end

    test "purpose: both atoms accepted, others refused" do
      assert {:ok, body} = Wire.encode_bundle([job(%{purpose: :recomputation})])
      assert hd(Jason.decode!(body)["jobs"])["purpose"] == "recomputation"

      assert {:error, {:invalid_job, 1, :purpose}} =
               Wire.encode_bundle([job(%{purpose: "computation"})])
    end

    test "calc_id of any other kind is refused" do
      for text <- [@content, @result, @model] do
        assert {:error, {:invalid_job, 1, :calc_id}} = Wire.encode_bundle([job(%{calc_id: text})])
      end
    end

    test "model of any other kind is refused" do
      for text <- [@calc, @content, @result] do
        assert {:error, {:invalid_job, 1, :model}} =
                 Wire.encode_bundle([job_with(%{model: text})])
      end
    end

    test "content_id of any other kind in inputs is refused" do
      for text <- [@calc, @model, @result] do
        assert {:error, {:invalid_job, 1, :inputs}} =
                 Wire.encode_bundle([job_with(%{inputs: [input(%{content_id: text})]})])
      end
    end

    test "result_id of any other kind in prerequisites is refused" do
      for text <- [@calc, @model, @content] do
        assert {:error, {:invalid_job, 1, :prerequisites}} =
                 Wire.encode_bundle([job_with(%{prerequisites: [prereq(%{result_id: text})]})])
      end
    end

    test "malformed identifier texts are refused" do
      bad = [
        "calc/sha256_v1/" <> String.upcase(String.duplicate("4f", 32)),
        "calc/sha256_v1/" <> String.duplicate("4", 63),
        "calc/sha256_v1/" <> String.duplicate("4f", 33),
        "calc/sha256_v1/" <> String.duplicate("g", 64),
        "calc/sha256_v2/" <> String.duplicate("4f", 32),
        "calc/sha256_v1",
        "calc/sha256_v1/" <> String.duplicate("4f", 32) <> "/x",
        ""
      ]

      for text <- bad do
        assert {:error, {:invalid_job, 1, :calc_id}} =
                 Wire.encode_bundle([job(%{calc_id: text})]),
               "accepted #{inspect(text)}"
      end
    end

    test "as_of: the 27-byte UTC text is accepted, other texts refused" do
      assert {:ok, _} = Wire.encode_bundle([job_with(%{as_of: "2026-11-20T00:00:00.000000Z"})])

      for text <- [
            "2026-11-20T00:00:00Z",
            "2026-11-20T00:00:00.000000+00:00",
            "2026-11-20T00:00:00.00000Z",
            "2026-13-20T00:00:00.000000Z"
          ] do
        assert {:error, {:invalid_job, 1, :as_of}} =
                 Wire.encode_bundle([job_with(%{as_of: text})]),
               "accepted #{inspect(text)}"
      end
    end

    test "payload missing its model is refused as :model; a non-map payload as :payload" do
      assert {:error, {:invalid_job, 1, :model}} =
               Wire.encode_bundle([job(%{payload: Map.delete(recipe(), :model)})])

      assert {:error, {:invalid_job, 1, :payload}} =
               Wire.encode_bundle([job(%{payload: "nope"})])
    end

    test "inputs: 0 and 4096 accepted, 4097 refused" do
      assert {:ok, _} = Wire.encode_bundle([job_with(%{inputs: []})])
      many = for i <- 1..4096, do: input(%{name: "in#{i}", ref: file_ref(9)})
      assert {:ok, _} = Wire.encode_bundle([job_with(%{inputs: many})])
      over = for i <- 1..4097, do: input(%{name: "in#{i}", ref: file_ref(9)})

      assert {:error, {:invalid_job, 1, :inputs}} =
               Wire.encode_bundle([job_with(%{inputs: over})])
    end

    test "prerequisites: 0 and 4096 accepted, 4097 refused" do
      assert {:ok, _} = Wire.encode_bundle([job_with(%{prerequisites: []})])
      many = for i <- 1..4096, do: prereq(%{name: "p#{i}", ref: file_ref(9)})
      assert {:ok, _} = Wire.encode_bundle([job_with(%{prerequisites: many})])
      over = for i <- 1..4097, do: prereq(%{name: "p#{i}", ref: file_ref(9)})

      assert {:error, {:invalid_job, 1, :prerequisites}} =
               Wire.encode_bundle([job_with(%{prerequisites: over})])
    end

    test "input and prerequisite names: 1 and 128 bytes accepted, 0 and 129 refused" do
      for n <- [1, 128] do
        assert {:ok, _} =
                 Wire.encode_bundle([
                   job_with(%{inputs: [input(%{name: String.duplicate("n", n)})]})
                 ])
      end

      for n <- [0, 129] do
        assert {:error, {:invalid_job, 1, :inputs}} =
                 Wire.encode_bundle([
                   job_with(%{inputs: [input(%{name: String.duplicate("n", n)})]})
                 ])
      end

      assert {:error, {:invalid_job, 1, :prerequisites}} =
               Wire.encode_bundle([
                 job_with(%{prerequisites: [prereq(%{name: String.duplicate("n", 129)})]})
               ])
    end

    test "ref: 4096 bytes accepted, 4097 and a non-file scheme refused" do
      assert {:ok, _} = Wire.encode_bundle([job_with(%{inputs: [input(%{ref: file_ref(4096)})]})])

      assert {:error, {:invalid_job, 1, :inputs}} =
               Wire.encode_bundle([job_with(%{inputs: [input(%{ref: file_ref(4097)})]})])

      assert {:error, {:invalid_job, 1, :inputs}} =
               Wire.encode_bundle([job_with(%{inputs: [input(%{ref: "http://example.test/x"})]})])
    end

    test "frame: exactly 1 MiB is accepted, one byte more is refused" do
      n = 300
      # The body is linear in the ref lengths: find the sum that makes it 1 MiB.
      base = byte_size(body!(Wire.encode_bundle(bundle_with_refs(List.duplicate(9, n)))))
      total = @max_frame - base + 9 * n

      exact = bundle_with_refs(split_total(total, n))
      assert {:ok, body} = Wire.encode_bundle(exact)
      assert byte_size(body) == @max_frame

      over = bundle_with_refs(split_total(total + 1, n))
      assert {:error, :frame_too_large} = Wire.encode_bundle(over)
    end
  end

  defp bundle_with_refs(lengths) do
    inputs =
      for {len, i} <- Enum.with_index(lengths), do: input(%{name: "in#{i}", ref: file_ref(len)})

    [job_with(%{inputs: inputs})]
  end

  # Splits total into n ref lengths, each in 9..4096.
  defp split_total(total, n) do
    {parts, rest} =
      Enum.map_reduce(1..n, total, fn i, rem ->
        part = min(4096, rem - 9 * (n - i))
        {part, rem - part}
      end)

    assert rest == 0
    parts
  end

  # ------------------------------------------------ refs and duplicate names

  @bad_refs ["file://host/x", "http://x", "file:relative", "file:///", "/var/x", "file:x/y"]

  describe "refs are file:///<absolute path> on encode and decode" do
    test "encode refuses any other ref, as an input or a prerequisite" do
      for ref <- @bad_refs do
        assert {:error, {:invalid_job, 1, :inputs}} =
                 Wire.encode_bundle([job_with(%{inputs: [input(%{ref: ref})]})]),
               "accepted input ref #{ref}"

        assert {:error, {:invalid_job, 1, :prerequisites}} =
                 Wire.encode_bundle([job_with(%{prerequisites: [prereq(%{ref: ref})]})]),
               "accepted prerequisite ref #{ref}"
      end
    end

    test "encode accepts file:///var/x" do
      assert {:ok, _} =
               Wire.encode_bundle([job_with(%{inputs: [input(%{ref: "file:///var/x"})]})])

      assert {:ok, _} =
               Wire.encode_bundle([job_with(%{prerequisites: [prereq(%{ref: "file:///var/x"})]})])
    end

    test "decode refuses any other result_ref, and accepts file:///var/x" do
      for ref <- @bad_refs do
        assert decode_with(succeeded_msg(), %{"result_ref" => ref}) ==
                 {:error, {:invalid_field, :result_ref}},
               "accepted result_ref #{ref}"
      end

      assert {:ok, %{result_ref: "file:///var/x"}} =
               decode_with(succeeded_msg(), %{"result_ref" => "file:///var/x"})
    end
  end

  describe "duplicate names within a job" do
    test "encode refuses repeated input names as :inputs and repeated prerequisite names as :prerequisites" do
      two_inputs = [input(), input(%{content_id: @content})]

      assert {:error, {:invalid_job, 1, :inputs}} =
               Wire.encode_bundle([job_with(%{inputs: two_inputs})])

      two_prereqs = [prereq(%{}), prereq(%{result_id: @result})]

      assert {:error, {:invalid_job, 1, :prerequisites}} =
               Wire.encode_bundle([job_with(%{prerequisites: two_prereqs})])
    end

    test "distinct names, and one name in two different jobs, are accepted" do
      assert {:ok, _} =
               Wire.encode_bundle([job_with(%{inputs: [input(), input(%{name: "spot"})]})])

      assert {:ok, _} = Wire.encode_bundle([job(%{ticket_id: 1}), job(%{ticket_id: 2})])
    end
  end

  # ------------------------------------------------ encode_stop

  describe "encode_stop/1" do
    test "a reason of 128 bytes is kept whole" do
      reason = String.duplicate("s", 128)
      assert Jason.decode!(Wire.encode_stop(reason))["reason"] == reason
    end

    test "a longer reason is cut to 128 bytes on a character boundary" do
      reason = String.duplicate("s", 127) <> "é"
      assert {:ok, %{"reason" => cut}} = Jason.decode(Wire.encode_stop(reason))
      assert cut == String.duplicate("s", 127)
      assert byte_size(cut) <= 128
    end

    test "an empty reason is replaced, so the reason is never empty on the wire" do
      assert Jason.decode!(Wire.encode_stop(""))["reason"] == "unspecified"
    end

    test "the frame is version 1 and type stop" do
      assert %{"v" => 1, "type" => "stop"} = Jason.decode!(Wire.encode_stop("start timeout"))
    end
  end

  # ------------------------------------------------ decode: framing and errors

  describe "decode/1 errors" do
    test "empty binary is malformed" do
      assert Wire.decode("") == {:error, :malformed}
    end

    test "malformed JSON is malformed" do
      assert Wire.decode("{") == {:error, :malformed}
      assert Wire.decode("not json") == {:error, :malformed}
      assert Wire.decode(~s({"v":1,"type":"started","ticket":1} trailing)) == {:error, :malformed}
    end

    test "non-object JSON is malformed" do
      for text <- ["[]", "1", ~s("x"), "null", "true", "[{\"v\":1}]"] do
        assert Wire.decode(text) == {:error, :malformed}, "accepted #{text}"
      end
    end

    test "a missing v or type is malformed" do
      assert Wire.decode(~s({"type":"started","ticket":1})) == {:error, :malformed}
      assert Wire.decode(~s({"v":1,"ticket":1})) == {:error, :malformed}
    end

    test "version other than 1 is refused, with the value" do
      assert decode_with(started_msg(), %{"v" => 2}) == {:error, {:version, 2}}
      assert decode_with(started_msg(), %{"v" => 0}) == {:error, {:version, 0}}
      assert decode_with(started_msg(), %{"v" => "1"}) == {:error, {:version, :invalid}}
      assert decode_with(started_msg(), %{"v" => 1.0}) == {:error, {:version, :invalid}}
    end

    test "unknown type is refused with the type" do
      assert decode_map(%{"v" => 1, "type" => "nope"}) == {:error, {:unknown_type, "nope"}}
    end

    test "a very long unknown type is not echoed" do
      long = String.duplicate("t", 1000)
      assert decode_map(%{"v" => 1, "type" => long}) == {:error, {:unknown_type, :too_long}}
    end

    test "a non-string type is malformed" do
      assert decode_map(%{"v" => 1, "type" => 7}) == {:error, :malformed}
    end

    test "a missing field is an invalid field" do
      assert decode_map(%{"v" => 1, "type" => "started"}) == {:error, {:invalid_field, :ticket}}
    end

    test "an extra field is a protocol error" do
      assert decode_with(started_msg(), %{"extra" => 1}) == {:error, :unexpected_field}
    end

    test "frame: 1 MiB is read, one byte more is refused as oversize" do
      body = Jason.encode!(ready_msg())
      padded = body <> String.duplicate(" ", @max_frame - byte_size(body))
      assert byte_size(padded) == @max_frame
      assert {:ok, %{type: :ready}} = Wire.decode(padded)
      assert Wire.decode(padded <> " ") == {:error, :frame_too_large}
    end

    test "nested garbage in a field is an invalid field" do
      assert decode_with(ready_msg(), %{"build" => %{"a" => [%{}]}}) ==
               {:error, {:invalid_field, :build}}

      assert decode_with(ready_msg(), %{"models" => [[%{"x" => 1}]]}) ==
               {:error, {:invalid_field, :models}}

      assert decode_with(succeeded_msg(), %{"compute_us" => %{"a" => [1, nil]}}) ==
               {:error, {:invalid_field, :compute_us}}
    end

    test "nested garbage in an unknown field is an unexpected field" do
      assert decode_with(succeeded_msg(), %{"extra" => %{"a" => [1, %{"b" => nil}]}}) ==
               {:error, :unexpected_field}
    end
  end

  # ------------------------------------------------ decode: field bounds

  describe "decode/1 field bounds" do
    test "ready.build: 1 and 128 bytes accepted, 0 and 129 refused" do
      assert {:ok, _} = decode_with(ready_msg(), %{"build" => String.duplicate("b", 128)})
      assert {:error, {:invalid_field, :build}} = decode_with(ready_msg(), %{"build" => ""})

      assert {:error, {:invalid_field, :build}} =
               decode_with(ready_msg(), %{"build" => String.duplicate("b", 129)})
    end

    test "ready.julia: 1 and 32 bytes accepted, 0 and 33 refused" do
      assert {:ok, _} = decode_with(ready_msg(), %{"julia" => String.duplicate("1", 32)})
      assert {:error, {:invalid_field, :julia}} = decode_with(ready_msg(), %{"julia" => ""})

      assert {:error, {:invalid_field, :julia}} =
               decode_with(ready_msg(), %{"julia" => String.duplicate("1", 33)})
    end

    test "ready.threads: 1 and 1024 accepted, 0, 1025 and 1.0 refused" do
      assert {:ok, %{threads: 1}} = decode_with(ready_msg(), %{"threads" => 1})
      assert {:ok, %{threads: 1024}} = decode_with(ready_msg(), %{"threads" => 1024})
      assert {:error, {:invalid_field, :threads}} = decode_with(ready_msg(), %{"threads" => 0})
      assert {:error, {:invalid_field, :threads}} = decode_with(ready_msg(), %{"threads" => 1025})
      assert {:error, {:invalid_field, :threads}} = decode_with(ready_msg(), %{"threads" => 1.0})
    end

    test "ready.models: 0 and 4096 accepted, 4097 refused, wrong kinds refused" do
      assert {:ok, %{models: []}} = decode_with(ready_msg(), %{"models" => []})
      many = List.duplicate(@model, 4096)
      assert {:ok, %{models: ^many}} = decode_with(ready_msg(), %{"models" => many})

      assert {:error, {:invalid_field, :models}} =
               decode_with(ready_msg(), %{"models" => List.duplicate(@model, 4097)})

      for text <- [@calc, @result, @content] do
        assert {:error, {:invalid_field, :models}} =
                 decode_with(ready_msg(), %{"models" => [text]})
      end
    end

    test "ready.reduction_order is additive: absent leaves no key; 1 and 32 bytes accepted, 0 and 33 refused" do
      assert {:ok, msg} = decode_with(ready_msg(), %{})
      refute Map.has_key?(msg, :reduction_order)

      assert {:ok, %{reduction_order: "none"}} =
               decode_with(ready_msg(), %{"reduction_order" => "none"})

      assert {:ok, _} =
               decode_with(ready_msg(), %{"reduction_order" => String.duplicate("r", 32)})

      assert {:error, {:invalid_field, :reduction_order}} =
               decode_with(ready_msg(), %{"reduction_order" => ""})

      assert {:error, {:invalid_field, :reduction_order}} =
               decode_with(ready_msg(), %{"reduction_order" => String.duplicate("r", 33)})
    end

    test "started.ticket and succeeded.ticket: 1 and 2^53-1 accepted, 0 and 2^53 refused" do
      for msg <- [started_msg(), succeeded_msg(), rejected_msg()] do
        assert {:ok, _} = decode_with(msg, %{"ticket" => 1})
        assert {:ok, _} = decode_with(msg, %{"ticket" => @max_ticket})
        assert {:error, {:invalid_field, :ticket}} = decode_with(msg, %{"ticket" => 0})

        assert {:error, {:invalid_field, :ticket}} =
                 decode_with(msg, %{"ticket" => @max_ticket + 1})
      end
    end

    test "succeeded.result_ref: 4096 bytes accepted, 4097 and a non-file scheme refused" do
      assert {:ok, _} = decode_with(succeeded_msg(), %{"result_ref" => file_ref(4096)})

      assert {:error, {:invalid_field, :result_ref}} =
               decode_with(succeeded_msg(), %{"result_ref" => file_ref(4097)})

      assert {:error, {:invalid_field, :result_ref}} =
               decode_with(succeeded_msg(), %{"result_ref" => "https://example.test/x"})
    end

    test "succeeded.result_hash: result kind only, well-formed text only" do
      assert {:ok, _} = decode_with(succeeded_msg(), %{"result_hash" => @result})

      for text <- [
            @calc,
            @model,
            @content,
            "result/sha256_v1/" <> String.upcase(String.duplicate("0c", 32)),
            "result/sha256_v1/" <> String.duplicate("0c", 31),
            "result/sha256_v1/" <> String.duplicate("0c", 33),
            "result/sha256_v2/" <> String.duplicate("0c", 32)
          ] do
        assert {:error, {:invalid_field, :result_hash}} =
                 decode_with(succeeded_msg(), %{"result_hash" => text}),
               "accepted #{text}"
      end
    end

    test "succeeded.compute_us: 0 and 2^53-1 accepted, -1 and 2^53 refused" do
      assert {:ok, %{compute_us: 0}} = decode_with(succeeded_msg(), %{"compute_us" => 0})

      assert {:ok, _} =
               decode_with(succeeded_msg(), %{"compute_us" => @max_ticket})

      assert {:error, {:invalid_field, :compute_us}} =
               decode_with(succeeded_msg(), %{"compute_us" => -1})

      assert {:error, {:invalid_field, :compute_us}} =
               decode_with(succeeded_msg(), %{"compute_us" => @max_ticket + 1})
    end

    test "rejected.reason: 1024 bytes accepted, 1025 refused" do
      assert {:ok, _} = decode_with(rejected_msg(), %{"reason" => String.duplicate("a", 1024)})

      assert {:error, {:invalid_field, :reason}} =
               decode_with(rejected_msg(), %{"reason" => String.duplicate("a", 1025)})
    end

    test "rejected.log_excerpt: 8192 bytes accepted, 8193 refused" do
      assert {:ok, _} =
               decode_with(rejected_msg(), %{"log_excerpt" => String.duplicate("a", 8192)})

      assert {:error, {:invalid_field, :log_excerpt}} =
               decode_with(rejected_msg(), %{"log_excerpt" => String.duplicate("a", 8193)})
    end
  end

  # ------------------------------------------------ properties

  defp digest_hex,
    do: StreamData.map(StreamData.binary(length: 32), &Base.encode16(&1, case: :lower))

  defp ident(kind), do: StreamData.map(digest_hex(), &("#{kind}/sha256_v1/" <> &1))

  defp file_ref_gen,
    do:
      StreamData.map(
        StreamData.string(:alphanumeric, min_length: 1, max_length: 200),
        &("file:///var/lib/veridian/" <> &1)
      )

  defp name_gen, do: StreamData.string(:alphanumeric, min_length: 1, max_length: 128)

  defp ready_gen do
    gen all(
          build <-
            StreamData.string(:printable, max_length: 40)
            |> StreamData.filter(&(byte_size(&1) in 1..128)),
          julia <- StreamData.string(:alphanumeric, min_length: 1, max_length: 32),
          threads <- StreamData.integer(1..1024),
          models <- StreamData.list_of(ident("model_code"), max_length: 20)
        ) do
      %{type: :ready, build: build, julia: julia, threads: threads, models: models}
    end
  end

  defp started_gen do
    gen all(ticket <- StreamData.integer(1..@max_ticket)) do
      %{type: :started, ticket: ticket}
    end
  end

  defp succeeded_gen do
    gen all(
          ticket <- StreamData.integer(1..@max_ticket),
          result_ref <- file_ref_gen(),
          result_hash <- ident("result"),
          compute_us <- StreamData.integer(0..@max_ticket)
        ) do
      %{
        type: :succeeded,
        ticket: ticket,
        result_ref: result_ref,
        result_hash: result_hash,
        compute_us: compute_us
      }
    end
  end

  defp rejected_gen do
    gen all(
          ticket <- StreamData.integer(1..@max_ticket),
          reason <- StreamData.string(:printable, max_length: 200),
          log_excerpt <- StreamData.string(:printable, max_length: 2000)
        ) do
      %{type: :rejected, ticket: ticket, reason: reason, log_excerpt: log_excerpt}
    end
  end

  defp message_gen,
    do: StreamData.one_of([ready_gen(), started_gen(), succeeded_gen(), rejected_gen()])

  defp to_wire(%{type: type} = msg) do
    msg
    |> Map.delete(:type)
    |> Map.new(fn {k, v} -> {Atom.to_string(k), v} end)
    |> Map.merge(%{"v" => 1, "type" => Atom.to_string(type)})
  end

  defp json_value do
    StreamData.tree(
      StreamData.one_of([
        StreamData.integer(),
        StreamData.float(),
        StreamData.boolean(),
        StreamData.constant(nil),
        StreamData.string(:printable, max_length: 20)
      ]),
      fn leaf ->
        StreamData.one_of([
          StreamData.list_of(leaf, max_length: 4),
          StreamData.map_of(StreamData.string(:alphanumeric, max_length: 6), leaf, max_length: 4)
        ])
      end
    )
  end

  defp valid_spec do
    %{
      model: Veridian.Id.new!(:model_code, :sha256_v1, :crypto.hash(:sha256, "m")),
      as_of: ~U[2026-11-20 00:00:00.000000Z],
      inputs: [
        %{
          name: "curve",
          content_id: Veridian.Id.new!(:content, :sha256_v1, :crypto.hash(:sha256, "c")),
          ref: "file:///var/x"
        }
      ],
      prerequisites: []
    }
  end

  describe "validate_spec/1" do
    test "accepts a valid recipe, the same one encode_bundle accepts" do
      assert :ok = Wire.validate_spec(valid_spec())

      job = %{
        ticket_id: 1,
        calc_id: Veridian.Id.new!(:calc, :sha256_v1, :crypto.hash(:sha256, "k")),
        purpose: :computation,
        payload: valid_spec()
      }

      assert {:ok, _} = Wire.encode_bundle([job])
    end

    test "refuses nil and anything that is not a recipe" do
      assert {:error, _} = Wire.validate_spec(nil)
      assert {:error, _} = Wire.validate_spec("spec")
    end

    test "refuses a bad model, a bad as_of, and duplicate input or prerequisite names" do
      assert {:error, _} = Wire.validate_spec(%{valid_spec() | model: "not-an-id"})
      assert {:error, _} = Wire.validate_spec(%{valid_spec() | as_of: "yesterday"})
      dup = hd(valid_spec().inputs)
      assert {:error, _} = Wire.validate_spec(%{valid_spec() | inputs: [dup, dup]})
    end
  end

  defp job_gen do
    gen all(
          ticket <- StreamData.integer(1..@max_ticket),
          purpose <- StreamData.member_of([:computation, :recomputation]),
          calc <- ident("calc"),
          model <- ident("model_code"),
          micros <- StreamData.integer(0..4_102_444_800_000_000),
          inputs <-
            StreamData.uniq_list_of(input_gen(), uniq_fun: & &1.name, max_length: 4),
          prereqs <-
            StreamData.uniq_list_of(prereq_gen(), uniq_fun: & &1.name, max_length: 4)
        ) do
      %{
        ticket_id: ticket,
        calc_id: calc,
        purpose: purpose,
        payload: %{
          model: model,
          as_of: DateTime.from_unix!(micros, :microsecond),
          inputs: inputs,
          prerequisites: prereqs
        }
      }
    end
  end

  defp input_gen do
    gen all(name <- name_gen(), content <- ident("content"), ref <- file_ref_gen()) do
      %{name: name, content_id: content, ref: ref}
    end
  end

  defp prereq_gen do
    gen all(name <- name_gen(), result <- ident("result"), ref <- file_ref_gen()) do
      %{name: name, result_id: result, ref: ref}
    end
  end

  defp expected_bundle(jobs) do
    %{
      "v" => 1,
      "type" => "bundle",
      "jobs" =>
        Enum.map(jobs, fn j ->
          %{
            "ticket" => j.ticket_id,
            "purpose" => Atom.to_string(j.purpose),
            "calc_id" => j.calc_id,
            "model" => j.payload.model,
            "as_of" => Calendar.strftime(j.payload.as_of, "%Y-%m-%dT%H:%M:%S.%fZ"),
            "inputs" =>
              Enum.map(j.payload.inputs, fn i ->
                %{"name" => i.name, "content_id" => i.content_id, "ref" => i.ref}
              end),
            "prerequisites" =>
              Enum.map(j.payload.prerequisites, fn p ->
                %{"name" => p.name, "result_id" => p.result_id, "ref" => p.ref}
              end)
          }
        end)
    }
  end

  describe "properties" do
    property "decode never raises on arbitrary binaries" do
      check all(bin <- StreamData.binary(max_length: 512), max_runs: 300) do
        assert {tag, _} = Wire.decode(bin)
        assert tag in [:ok, :error]
      end
    end

    property "decode never raises on arbitrary JSON values" do
      check all(value <- json_value(), max_runs: 300) do
        assert {tag, _} = Wire.decode(Jason.encode!(value))
        assert tag in [:ok, :error]
      end
    end

    property "decode never raises on objects with random known and unknown fields" do
      check all(
              type <-
                StreamData.member_of([
                  "ready",
                  "started",
                  "succeeded",
                  "rejected",
                  "bundle",
                  "stop",
                  "other"
                ]),
              version <- StreamData.member_of([1, 1, 1, 2, "1", nil]),
              # Unique keys first, then one value per key: a map_of over this small
              # key space can run out of fresh keys and fail the generator itself.
              fields <-
                StreamData.bind(
                  StreamData.uniq_list_of(StreamData.member_of(@known_keys), max_length: 4),
                  fn keys ->
                    StreamData.map(
                      StreamData.fixed_list(Enum.map(keys, fn _ -> json_value() end)),
                      fn vals -> Map.new(Enum.zip(keys, vals)) end
                    )
                  end
                ),
              max_runs: 300
            ) do
        body = fields |> Map.merge(%{"v" => version, "type" => type}) |> Jason.encode!()
        assert {tag, _} = Wire.decode(body)
        assert tag in [:ok, :error]
      end
    end

    property "generated valid worker messages are accepted and decode to the expected map" do
      check all(msg <- message_gen(), max_runs: 300) do
        assert Wire.decode(Jason.encode!(to_wire(msg))) == {:ok, msg}
      end
    end

    property "generated valid job lists encode to the bundle shape, tickets in order" do
      check all(
              jobs <- StreamData.list_of(job_gen(), min_length: 1, max_length: 8),
              max_runs: 200
            ) do
        assert {:ok, body} = Wire.encode_bundle(jobs)
        assert Jason.decode!(body) == expected_bundle(jobs)
      end
    end
  end
end
