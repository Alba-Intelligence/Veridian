defmodule Veridian.Worker.WireTest.Helpers do
  @moduledoc """
  Fixtures, builders and StreamData generators shared by the wire tests. Test-only.
  """

  use ExUnitProperties

  import ExUnit.Assertions

  alias Veridian.Worker.Wire

  @max_ticket 9_007_199_254_740_991
  # The first ticket id is 0 (shared golden vectors, Veridian.Test.TicketVectors).
  @first_ticket Veridian.Test.TicketVectors.first()

  @calc "calc/sha256_v1/" <> String.duplicate("4f", 32)
  @model "model_code/sha256_v1/" <> String.duplicate("9d", 32)
  @content "content/sha256_v1/" <> String.duplicate("aa", 32)
  @result "result/sha256_v1/" <> String.duplicate("0c", 32)
  @ref "file:///var/lib/veridian/inputs/usd_ois_curve"
  @as_of "2026-11-20T00:00:00.000000Z"

  # ---------------------------------------------------------------- helpers
  def recipe(changes \\ %{}) do
    Map.merge(
      %{model: @model, as_of: @as_of, inputs: [input()], prerequisites: []},
      changes
    )
  end

  def input(changes \\ %{}) do
    Map.merge(%{name: "usd_ois_curve", content_id: @content, ref: @ref}, changes)
  end

  def prereq(changes) do
    Map.merge(%{name: "upstream", result_id: @result, ref: @ref}, changes)
  end

  def job(changes \\ %{}) do
    Map.merge(
      %{ticket_id: @first_ticket, calc_id: @calc, purpose: :computation, payload: recipe()},
      changes
    )
  end

  def job_with(recipe_changes), do: job(%{payload: recipe(recipe_changes)})

  # The job of the section 3 bundle example, with the example's identifiers.
  def example_job(recipe_changes) do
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
  def file_ref(len), do: "file:///" <> String.duplicate("x", len - 8)

  def ready_msg do
    %{
      "v" => 1,
      "type" => "ready",
      "build" => "b",
      "julia" => "1.11.2",
      "threads" => 4,
      "models" => []
    }
  end

  def started_msg, do: %{"v" => 1, "type" => "started", "ticket" => @first_ticket}

  def succeeded_msg do
    %{
      "v" => 1,
      "type" => "succeeded",
      "ticket" => @first_ticket,
      "result_ref" => @ref,
      "result_hash" => @result,
      "compute_us" => 0
    }
  end

  def rejected_msg do
    %{
      "v" => 1,
      "type" => "rejected",
      "ticket" => @first_ticket,
      "reason" => "r",
      "log_excerpt" => ""
    }
  end

  def decode_with(base, changes) do
    base |> Map.merge(changes) |> Jason.encode!() |> Wire.decode()
  end

  def decode_map(map), do: map |> Jason.encode!() |> Wire.decode()

  def body!({:ok, body}), do: body

  def bundle_with_refs(lengths) do
    inputs =
      for {len, i} <- Enum.with_index(lengths), do: input(%{name: "in#{i}", ref: file_ref(len)})

    [job_with(%{inputs: inputs})]
  end

  # Splits total into n ref lengths, each in 9..4096.
  def split_total(total, n) do
    {parts, rest} =
      Enum.map_reduce(1..n, total, fn i, rem ->
        part = min(4096, rem - 9 * (n - i))
        {part, rem - part}
      end)

    assert rest == 0
    parts
  end

  # ------------------------------------------------ properties
  def digest_hex,
    do: StreamData.map(StreamData.binary(length: 32), &Base.encode16(&1, case: :lower))

  def ident(kind), do: StreamData.map(digest_hex(), &("#{kind}/sha256_v1/" <> &1))

  def file_ref_gen,
    do:
      StreamData.map(
        StreamData.string(:alphanumeric, min_length: 1, max_length: 200),
        &("file:///var/lib/veridian/" <> &1)
      )

  def name_gen, do: StreamData.string(:alphanumeric, min_length: 1, max_length: 128)

  def ready_gen do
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

  def started_gen do
    gen all(ticket <- StreamData.integer(0..@max_ticket)) do
      %{type: :started, ticket: ticket}
    end
  end

  def succeeded_gen do
    gen all(
          ticket <- StreamData.integer(0..@max_ticket),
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

  def rejected_gen do
    gen all(
          ticket <- StreamData.integer(0..@max_ticket),
          reason <- StreamData.string(:printable, max_length: 200),
          log_excerpt <- StreamData.string(:printable, max_length: 2000)
        ) do
      %{type: :rejected, ticket: ticket, reason: reason, log_excerpt: log_excerpt}
    end
  end

  def message_gen,
    do: StreamData.one_of([ready_gen(), started_gen(), succeeded_gen(), rejected_gen()])

  def to_wire(%{type: type} = msg) do
    msg
    |> Map.delete(:type)
    |> Map.new(fn {k, v} -> {Atom.to_string(k), v} end)
    |> Map.merge(%{"v" => 1, "type" => Atom.to_string(type)})
  end

  def json_value do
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

  def valid_spec do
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

  def job_gen do
    gen all(
          ticket <- StreamData.integer(0..@max_ticket),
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

  def input_gen do
    gen all(name <- name_gen(), content <- ident("content"), ref <- file_ref_gen()) do
      %{name: name, content_id: content, ref: ref}
    end
  end

  def prereq_gen do
    gen all(name <- name_gen(), result <- ident("result"), ref <- file_ref_gen()) do
      %{name: name, result_id: result, ref: ref}
    end
  end

  def expected_bundle(jobs) do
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
end
