defmodule Veridian.Worker.WirePropertiesTest do
  use ExUnit.Case, async: true
  use ExUnitProperties

  import Veridian.Worker.WireTest.Helpers

  alias Veridian.Worker.Wire

  @known_keys ~w(v type build julia threads models work_item result_ref result_hash
                 compute_us reason log_excerpt jobs extra)

  describe "validate_spec/1" do
    test "accepts a valid recipe, the same one encode_bundle accepts" do
      assert :ok = Wire.validate_spec(valid_spec())

      job = %{
        work_item_id: 0,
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

    property "generated valid job lists encode to the bundle shape, work items in order" do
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
