defmodule Veridian.Worker.WireDecodeTest do
  use ExUnit.Case, async: true

  import Veridian.Worker.WireTest.Helpers

  alias Veridian.Worker.Wire

  @max_work_item 9_007_199_254_740_991
  @max_frame 1_048_576

  @calc "calc/sha256_v1/" <> String.duplicate("4f", 32)
  @model "model_code/sha256_v1/" <> String.duplicate("9d", 32)
  @content "content/sha256_v1/" <> String.duplicate("aa", 32)
  @result "result/sha256_v1/" <> String.duplicate("0c", 32)

  # ------------------------------------------------ decode: framing and errors

  describe "decode/1 errors" do
    test "empty binary is malformed" do
      assert Wire.decode("") == {:error, :malformed}
    end

    test "malformed JSON is malformed" do
      assert Wire.decode("{") == {:error, :malformed}
      assert Wire.decode("not json") == {:error, :malformed}

      assert Wire.decode(~s({"v":1,"type":"started","work_item":1} trailing)) ==
               {:error, :malformed}
    end

    test "non-object JSON is malformed" do
      for text <- ["[]", "1", ~s("x"), "null", "true", "[{\"v\":1}]"] do
        assert Wire.decode(text) == {:error, :malformed}, "accepted #{text}"
      end
    end

    test "a missing v or type is malformed" do
      assert Wire.decode(~s({"type":"started","work_item":1})) == {:error, :malformed}
      assert Wire.decode(~s({"v":1,"work_item":1})) == {:error, :malformed}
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
      assert decode_map(%{"v" => 1, "type" => "started"}) ==
               {:error, {:invalid_field, :work_item}}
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

    test "work_item: 0, 1 and 2^53-1 accepted, -1 and 2^53 refused" do
      for msg <- [started_msg(), succeeded_msg(), rejected_msg()] do
        assert {:ok, %{work_item: 0}} = decode_with(msg, %{"work_item" => 0})
        assert {:ok, _} = decode_with(msg, %{"work_item" => 1})
        assert {:ok, _} = decode_with(msg, %{"work_item" => @max_work_item})
        assert {:error, {:invalid_field, :work_item}} = decode_with(msg, %{"work_item" => -1})

        assert {:error, {:invalid_field, :work_item}} =
                 decode_with(msg, %{"work_item" => @max_work_item + 1})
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
               decode_with(succeeded_msg(), %{"compute_us" => @max_work_item})

      assert {:error, {:invalid_field, :compute_us}} =
               decode_with(succeeded_msg(), %{"compute_us" => -1})

      assert {:error, {:invalid_field, :compute_us}} =
               decode_with(succeeded_msg(), %{"compute_us" => @max_work_item + 1})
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
end
