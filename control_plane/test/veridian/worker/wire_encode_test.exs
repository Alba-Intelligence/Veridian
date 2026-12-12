defmodule Veridian.Worker.WireEncodeTest do
  use ExUnit.Case, async: true

  import Veridian.Worker.WireTest.Helpers

  alias Veridian.Worker.Wire

  @max_work_item 9_007_199_254_740_991
  # The work item of the helper's default job: the first work item id, 0.
  @work_item Veridian.Test.WorkItemVectors.first()
  @max_frame 1_048_576

  @calc "calc/sha256_v1/" <> String.duplicate("4f", 32)
  @model "model_code/sha256_v1/" <> String.duplicate("9d", 32)
  @content "content/sha256_v1/" <> String.duplicate("aa", 32)
  @result "result/sha256_v1/" <> String.duplicate("0c", 32)

  # ------------------------------------------------ encode_bundle bounds

  describe "encode_bundle/1 bounds" do
    test "jobs: 1 and 1000 are accepted, 0 and 1001 refused" do
      assert {:ok, _} = Wire.encode_bundle([job()])
      assert {:ok, _} = Wire.encode_bundle(for(i <- 1..1000, do: job(%{work_item_id: i})))
      assert {:error, {:invalid_bundle, :jobs}} = Wire.encode_bundle([])

      assert {:error, {:invalid_bundle, :jobs}} =
               Wire.encode_bundle(for(i <- 1..1001, do: job(%{work_item_id: i})))
    end

    test "job order and work items are kept" do
      jobs = [job(%{work_item_id: 5}), job(%{work_item_id: 3}), job(%{work_item_id: 9})]
      body = body!(Wire.encode_bundle(jobs))
      assert Enum.map(Jason.decode!(body)["jobs"], & &1["work_item"]) == [5, 3, 9]
    end

    test "work_item: 0, 1 and 2^53-1 accepted; -1, 2^53 and a string refused" do
      assert {:ok, body} = Wire.encode_bundle([job(%{work_item_id: 0})])
      assert [%{"work_item" => 0}] = Jason.decode!(body)["jobs"]
      assert {:ok, _} = Wire.encode_bundle([job(%{work_item_id: 1})])
      assert {:ok, _} = Wire.encode_bundle([job(%{work_item_id: @max_work_item})])

      assert {:error, {:invalid_job, -1, :work_item}} =
               Wire.encode_bundle([job(%{work_item_id: -1})])

      assert {:error, {:invalid_job, _, :work_item}} =
               Wire.encode_bundle([job(%{work_item_id: @max_work_item + 1})])

      assert {:error, {:invalid_job, _, :work_item}} =
               Wire.encode_bundle([job(%{work_item_id: "1"})])
    end

    test "purpose: both atoms accepted, others refused" do
      assert {:ok, body} = Wire.encode_bundle([job(%{purpose: :recomputation})])
      assert hd(Jason.decode!(body)["jobs"])["purpose"] == "recomputation"

      assert {:error, {:invalid_job, @work_item, :purpose}} =
               Wire.encode_bundle([job(%{purpose: "computation"})])
    end

    test "calc_id of any other kind is refused" do
      for text <- [@content, @result, @model] do
        assert {:error, {:invalid_job, @work_item, :calc_id}} =
                 Wire.encode_bundle([job(%{calc_id: text})])
      end
    end

    test "model of any other kind is refused" do
      for text <- [@calc, @content, @result] do
        assert {:error, {:invalid_job, @work_item, :model}} =
                 Wire.encode_bundle([job_with(%{model: text})])
      end
    end

    test "content_id of any other kind in inputs is refused" do
      for text <- [@calc, @model, @result] do
        assert {:error, {:invalid_job, @work_item, :inputs}} =
                 Wire.encode_bundle([job_with(%{inputs: [input(%{content_id: text})]})])
      end
    end

    test "result_id of any other kind in prerequisites is refused" do
      for text <- [@calc, @model, @content] do
        assert {:error, {:invalid_job, @work_item, :prerequisites}} =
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
        assert {:error, {:invalid_job, @work_item, :calc_id}} =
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
        assert {:error, {:invalid_job, @work_item, :as_of}} =
                 Wire.encode_bundle([job_with(%{as_of: text})]),
               "accepted #{inspect(text)}"
      end
    end

    test "payload missing its model is refused as :model; a non-map payload as :payload" do
      assert {:error, {:invalid_job, @work_item, :model}} =
               Wire.encode_bundle([job(%{payload: Map.delete(recipe(), :model)})])

      assert {:error, {:invalid_job, @work_item, :payload}} =
               Wire.encode_bundle([job(%{payload: "nope"})])
    end

    test "inputs: 0 and 4096 accepted, 4097 refused" do
      assert {:ok, _} = Wire.encode_bundle([job_with(%{inputs: []})])
      many = for i <- 1..4096, do: input(%{name: "in#{i}", ref: file_ref(9)})
      assert {:ok, _} = Wire.encode_bundle([job_with(%{inputs: many})])
      over = for i <- 1..4097, do: input(%{name: "in#{i}", ref: file_ref(9)})

      assert {:error, {:invalid_job, @work_item, :inputs}} =
               Wire.encode_bundle([job_with(%{inputs: over})])
    end

    test "prerequisites: 0 and 4096 accepted, 4097 refused" do
      assert {:ok, _} = Wire.encode_bundle([job_with(%{prerequisites: []})])
      many = for i <- 1..4096, do: prereq(%{name: "p#{i}", ref: file_ref(9)})
      assert {:ok, _} = Wire.encode_bundle([job_with(%{prerequisites: many})])
      over = for i <- 1..4097, do: prereq(%{name: "p#{i}", ref: file_ref(9)})

      assert {:error, {:invalid_job, @work_item, :prerequisites}} =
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
        assert {:error, {:invalid_job, @work_item, :inputs}} =
                 Wire.encode_bundle([
                   job_with(%{inputs: [input(%{name: String.duplicate("n", n)})]})
                 ])
      end

      assert {:error, {:invalid_job, @work_item, :prerequisites}} =
               Wire.encode_bundle([
                 job_with(%{prerequisites: [prereq(%{name: String.duplicate("n", 129)})]})
               ])
    end

    test "ref: 4096 bytes accepted, 4097 and a non-file scheme refused" do
      assert {:ok, _} = Wire.encode_bundle([job_with(%{inputs: [input(%{ref: file_ref(4096)})]})])

      assert {:error, {:invalid_job, @work_item, :inputs}} =
               Wire.encode_bundle([job_with(%{inputs: [input(%{ref: file_ref(4097)})]})])

      assert {:error, {:invalid_job, @work_item, :inputs}} =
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

  # ------------------------------------------------ refs and duplicate names

  @bad_refs ["file://host/x", "http://x", "file:relative", "file:///", "/var/x", "file:x/y"]

  describe "refs are file:///<absolute path> on encode and decode" do
    test "encode refuses any other ref, as an input or a prerequisite" do
      for ref <- @bad_refs do
        assert {:error, {:invalid_job, @work_item, :inputs}} =
                 Wire.encode_bundle([job_with(%{inputs: [input(%{ref: ref})]})]),
               "accepted input ref #{ref}"

        assert {:error, {:invalid_job, @work_item, :prerequisites}} =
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

      assert {:error, {:invalid_job, @work_item, :inputs}} =
               Wire.encode_bundle([job_with(%{inputs: two_inputs})])

      two_prereqs = [prereq(%{}), prereq(%{result_id: @result})]

      assert {:error, {:invalid_job, @work_item, :prerequisites}} =
               Wire.encode_bundle([job_with(%{prerequisites: two_prereqs})])
    end

    test "distinct names, and one name in two different jobs, are accepted" do
      assert {:ok, _} =
               Wire.encode_bundle([job_with(%{inputs: [input(), input(%{name: "spot"})]})])

      assert {:ok, _} = Wire.encode_bundle([job(%{work_item_id: 1}), job(%{work_item_id: 2})])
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
end
