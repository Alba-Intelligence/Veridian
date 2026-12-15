defmodule Veridian.Test.IrsE2E do
  @moduledoc """
  Helpers of `Veridian.Worker.IrsDistributedTest`: the demo book of swaps split into
  chunk calculation nodes (`irs:price_chunk`), and the charge calculation node
  (`irs:charge`) that takes the chunk results as its prerequisites.

  Built on `Veridian.Test.JuliaE2E` (the Dispatcher, the worker starts, the bounded
  polls, the calculation node rows). The charge's result is read by the Julia script
  `read_result.jl` in this directory: the control plane has no Arrow reader.

  The calc ids are computed with `Veridian.CalcId` from the inputs' content ids (and,
  for the charge, from the chunks' result ids). Every chunk input is a real file under
  the test's directory; the `run` input is a tag the model ignores, so that each run
  gets its own calc ids.
  """

  import ExUnit.Assertions
  import Veridian.Test.JuliaE2E

  alias Veridian.{CalcId, CalcStore, Dispatcher, Id}
  alias Veridian.Worker.Config

  @as_of ~U[2026-12-15 00:00:00.000000Z]
  @price_chunk "irs:price_chunk"
  @value_chunk "irs:value_chunk"
  @charge "irs:charge"
  @positions 1000
  @chunk_size 50
  @chunks 20

  @doc "The model name of the value chunk (fair values, assets and liabilities)."
  def value_chunk_model, do: @value_chunk

  @doc "The number of chunk calculation nodes of the demo book."
  def chunk_count, do: @chunks

  @doc "Positions per chunk."
  def chunk_size, do: @chunk_size

  @doc "The as_of of the demo book's jobs (2026-12-15)."
  def job_as_of, do: @as_of

  # Inputs and job recipes ------------------------------------------------------------

  @doc """
  The inputs of chunk `index` (the model's 0-based `chunk_index`) of run `run`. The
  shared scalars are files whose bytes are the text. `index` is the chunk's own file.
  """
  def chunk_inputs(dir, run, index, positions \\ @positions) do
    [
      input_file(dir, "seed", "1"),
      input_file(dir, "n_positions", Integer.to_string(positions)),
      input_file(dir, "chunk_size", Integer.to_string(@chunk_size)),
      input_file(dir, "as_of", "2026-12-15"),
      %{input_file(dir, "run_#{run}", run) | name: "run"},
      %{input_file(dir, "chunk_index_#{index}", Integer.to_string(index)) | name: "chunk_index"}
    ]
  end

  @doc "The calc_id of a chunk with these inputs (the model's code id, as_of, input content ids)."
  def chunk_calc_id(inputs, model_name \\ @price_chunk) do
    {:ok, id} =
      CalcId.compute(%{
        model_code: model(model_name),
        as_of: @as_of,
        inputs: Enum.map(inputs, & &1.content_id),
        prerequisites: []
      })

    id
  end

  @doc "The job recipe of a chunk with these inputs."
  def chunk_spec(inputs, model_name \\ @price_chunk),
    do: %{model: model(model_name), as_of: @as_of, inputs: inputs, prerequisites: []}

  # Requests ----------------------------------------------------------------------------

  @doc """
  Submits a request of price and value chunk steps (no prerequisites) and a charge step that
  waits on the price steps only. Returns `%{request: id, price: [{index, step}], value:
  [{index, step}], charge: step_id}`. The value steps are leaves: nothing waits on them.
  """
  def submit_report_request(price_count, value_count) do
    req = Ecto.UUID.generate()
    price = for i <- 0..(price_count - 1), do: {i, Ecto.UUID.generate()}
    value = for i <- 0..(value_count - 1), do: {i, Ecto.UUID.generate()}
    charge = Ecto.UUID.generate()
    price_steps = Enum.map(price, fn {_, step} -> step end)
    value_steps = Enum.map(value, fn {_, step} -> step end)
    steps = Map.new(price_steps ++ value_steps, &{&1, []}) |> Map.put(charge, price_steps)
    {:ok, :ok} = CalcStore.submit(req, steps)
    %{request: req, price: price, value: value, charge: charge}
  end

  @doc """
  Submits one request: a step per chunk (no prerequisites), and the charge step waiting on
  all of them. Returns `%{request: id, chunks: [{index, step_id}], charge: step_id}`.
  """
  def submit_request(count) do
    req = Ecto.UUID.generate()
    chunks = for i <- 0..(count - 1), do: {i, Ecto.UUID.generate()}
    charge = Ecto.UUID.generate()
    chunk_steps = Enum.map(chunks, fn {_, step} -> step end)
    steps = Map.new(chunk_steps, &{&1, []}) |> Map.put(charge, chunk_steps)
    {:ok, :ok} = CalcStore.submit(req, steps)
    %{request: req, chunks: chunks, charge: charge}
  end

  @doc """
  Binds each chunk step of `request` to its calc_id. `index_of` maps a chunk's step index
  to the `chunk_index` its job carries (the identity, unless a test wants a bad index).
  Returns one plan per chunk: `%{index, step, inputs, calc, kind}`, where `kind` is
  `:created` (a new calculation node) or `:existing` (a memo hit).
  """
  def bind_chunks(
        dir,
        run,
        request,
        index_of \\ fn i -> i end,
        positions \\ @positions,
        model_name \\ @price_chunk
      ) do
    for {i, step} <- request.chunks do
      inputs = chunk_inputs(dir, run, index_of.(i), positions)
      calc = chunk_calc_id(inputs, model_name)
      {:ok, kind} = CalcStore.bind(step, calc, @as_of)
      %{index: i, step: step, inputs: inputs, calc: calc, kind: kind, model: model_name}
    end
  end

  @doc "Enqueues the chunks that were created by their bind (not the memo hits). Returns their calc_ids."
  def enqueue_created(d, plans) do
    items = for %{kind: :created} = p <- plans, do: {p.calc, 0, chunk_spec(p.inputs, p.model)}
    {:ok, answers} = Dispatcher.enqueue(d, items)
    assert Enum.all?(answers, &(&1 == :ok)), "enqueue answers: #{inspect(answers)}"
    Enum.map(items, fn {calc, _, _} -> calc end)
  end

  @doc """
  The charge of the chunk `plans` (all complete): its prerequisites (the chunk results,
  named `chunk_<index>`), its calc_id, and its job recipe. Returns `{calc_id, spec}`.
  """
  def charge_plan(plans, result_dir) do
    prereqs =
      for %{index: i, calc: calc} <- plans do
        row = db_calc_node(calc)
        assert row.status == :complete, "chunk #{i} is #{row.status}"

        %{
          name: "chunk_#{i}",
          result_id: Id.new!(:result, :sha256_v1, row.result_digest),
          ref: "file://" <> result_path(result_dir, row)
        }
      end

    {:ok, calc} =
      CalcId.compute(%{
        model_code: model(@charge),
        as_of: @as_of,
        inputs: [],
        prerequisites: Enum.map(prereqs, & &1.result_id)
      })

    {calc, %{model: model(@charge), as_of: @as_of, inputs: [], prerequisites: prereqs}}
  end

  # Waits ----------------------------------------------------------------------------------

  @doc """
  Waits (bounded) for `{:settled, {calc, :settled}}` for every calc_id in `calcs`. A
  rejected or failed calculation node settles too. Returns `:ok` or `{:timeout, pending}`.
  """
  def await_settled(calcs, timeout \\ 600_000) do
    deadline = System.monotonic_time(:millisecond) + timeout
    do_await(MapSet.new(calcs), deadline)
  end

  defp do_await(pending, deadline) do
    if MapSet.size(pending) == 0 do
      :ok
    else
      left = max(deadline - System.monotonic_time(:millisecond), 0)

      receive do
        {:settled, {calc, :settled}} -> do_await(MapSet.delete(pending, calc), deadline)
      after
        left -> {:timeout, MapSet.to_list(pending)}
      end
    end
  end

  @doc "Takes every `{:wire, _}` message from the mailbox (no waiting), in arrival order."
  def drain_wire(acc \\ []) do
    receive do
      {:wire, message} -> drain_wire([message | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  # Results ----------------------------------------------------------------------------------

  @doc """
  Reads the charge result file with Julia (`read_result.jl`, the VeridianResults decoder).
  Returns `%{scenario => amount}` with amounts as floats (Money has 4 decimal places).
  """
  def read_charge(path) do
    julia = System.find_executable("julia") || raise "julia is not on PATH"
    project = Config.fetch!().julia_project
    script = Path.expand("read_result.jl", __DIR__)

    args = [
      "--project=#{project}",
      "--startup-file=no",
      "--history-file=no",
      "--color=no",
      script,
      path
    ]

    case System.cmd(julia, args, stderr_to_stdout: false) do
      {out, 0} ->
        for "RESULT\t" <> rest <- String.split(out, "\n"), into: %{} do
          [scenario, units, _currency] = String.split(rest, "\t")
          {scenario, String.to_integer(units) / 10_000}
        end

      {out, code} ->
        raise "read_result.jl exited #{code}: #{out}"
    end
  end

  @doc "Asserts `actual` equals `expected` within a relative tolerance of 1e-9."
  def assert_rtol(actual, expected) do
    assert abs(actual - expected) <= 1.0e-9 * abs(expected),
           "expected #{expected} within rtol 1e-9, got #{actual}"
  end
end
