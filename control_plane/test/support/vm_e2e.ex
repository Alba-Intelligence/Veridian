defmodule Veridian.Test.VmE2E do
  @moduledoc """
  Helpers of `Veridian.Worker.VmDistributedTest`: the collateral demo of 20 trades run as calculation
  nodes on real Julia workers, for each side of the netting set (post: the bank posts collateral; receive:
  the bank receives it). Per side: 4 chunk nodes (`irs:pv_chunk`, 5 trades each), one exposure node
  (`collateral:exposure`, prerequisites `chunk_0000`..`chunk_0003`) and one collateral call node
  (`collateral:vm_collateral_call`, prerequisite `exposure`). The chunk nodes are the same for both sides, so the
  receive side's chunks are memo hits.

  The inputs are real files under the test's directory, with their content ids. Their bytes are the
  demo fixtures of `julia/VeridianCollateral/demo/<side>/` (the JSON files, as they are) and the membership
  and trade references of the demo netting set of 20 trades, which are fixtures:
  `test/fixtures/collateral/membership_n20.json` and `trade_references_n20.json`, generated once with

      julia --project=control_plane/test/support/vm_report_env \\
        control_plane/test/support/build_vm_statement.jl fixtures 20 control_plane/test/fixtures/collateral

  (run from the repository root; the script parses the bytes back to `demo_netting_set(20)`).

  The statements are rendered from the stored records by `build_vm_statement.jl` (mode `stored`) and
  compared with the single-process statement (mode `single`). Every wait is a bounded poll or receive.
  """

  import ExUnit.Assertions
  import Veridian.Test.JuliaE2E

  alias Veridian.{CalcId, CalcStore, Dispatcher, Id}

  @as_of ~U[2026-12-15 00:00:00.000000Z]
  @trades 20
  @chunk_size 5
  @chunks 4
  @pv_chunk "irs:pv_chunk"
  @sides [:post, :receive]
  @valuation_date "2026-12-15"

  @demo Path.expand("../../../julia/VeridianCollateral/demo", __DIR__)
  @fixtures Path.expand("../fixtures/collateral", __DIR__)
  @script Path.expand("build_vm_statement.jl", __DIR__)
  @env Path.expand("vm_report_env", __DIR__)

  # The demo files of a side that are inputs of both nodes, and that only the collateral call reads.
  @demo_files [
    {"csa_terms", "csa_terms.json"},
    {"eligible_collateral_schedule", "schedule.json"},
    {"collateral_inventory", "inventory_held.json"},
    {"collateral_inventory_posted", "inventory_posted.json"},
    {"collateral_prices", "prices.json"},
    {"fx_rates", "fx_rates.json"}
  ]

  def trade_count, do: @trades
  def chunk_count, do: @chunks
  def sides, do: @sides
  def job_as_of, do: @as_of
  def script_path, do: @script
  def env_path, do: @env

  @doc "The book view of a side: the bank posts the book as priced, receives the mirror."
  def book_view(:post), do: "as_priced"
  def book_view(:receive), do: "mirror"

  @doc "The prerequisite name of chunk `index` (4 digits, as the planner names them)."
  def chunk_name(index), do: "chunk_" <> String.pad_leading(Integer.to_string(index), 4, "0")

  # Inputs ----------------------------------------------------------------------------------

  defp fixture(name), do: File.read!(Path.join(@fixtures, name))
  defp demo(side, name), do: File.read!(Path.join([@demo, Atom.to_string(side), name]))

  # A named input whose file carries the side in its name (both sides write into one directory).
  defp named(dir, side, name, bytes) do
    %{input_file(dir, "#{side}_#{name}", bytes) | name: name}
  end

  @doc "The inputs of chunk `index`: the scalars of irs:pv_chunk and an empty terminated_trades file."
  def chunk_inputs(dir, index) do
    [
      input_file(dir, "seed", "1"),
      input_file(dir, "n_positions", Integer.to_string(@trades)),
      input_file(dir, "chunk_size", Integer.to_string(@chunk_size)),
      input_file(dir, "as_of", "2026-12-15"),
      %{input_file(dir, "chunk_index_#{index}", Integer.to_string(index)) | name: "chunk_index"},
      %{input_file(dir, "terminated_trades_#{index}", "") | name: "terminated_trades"}
    ]
  end

  @doc "The inputs of the exposure node of `side`."
  def exposure_inputs(dir, side) do
    [
      named(dir, side, "netting_set_membership", fixture("membership_n20.json")),
      named(dir, side, "trade_references", fixture("trade_references_n20.json")),
      named(dir, side, "agreement", demo(side, "agreement.json")),
      named(dir, side, "book_view", book_view(side))
    ]
  end

  @doc "The inputs of the collateral call node of `side`."
  def vm_inputs(dir, side) do
    Enum.map(@demo_files, fn {name, file} -> named(dir, side, name, demo(side, file)) end) ++
      [
        named(dir, side, "netting_set_membership", fixture("membership_n20.json")),
        named(dir, side, "trade_references", fixture("trade_references_n20.json")),
        named(dir, side, "agreement", demo(side, "agreement.json")),
        named(dir, side, "valuation_date", @valuation_date)
      ]
  end

  # Calculation nodes -----------------------------------------------------------------------

  @doc "The calc_id of a node of `model_name` with these inputs and prerequisites (result ids in order)."
  def calc_for(model_name, inputs, prereqs) do
    {:ok, id} =
      CalcId.compute(%{
        model_code: model(model_name),
        as_of: @as_of,
        inputs: Enum.map(inputs, & &1.content_id),
        prerequisites: Enum.map(prereqs, & &1.result_id)
      })

    id
  end

  @doc "The job recipe of a node of `model_name`."
  def spec_for(model_name, inputs, prereqs) do
    %{model: model(model_name), as_of: @as_of, inputs: inputs, prerequisites: prereqs}
  end

  @doc """
  The prerequisite named `name` on the complete calculation node `calc`: its result id and its result
  file. Asserts the node is complete.
  """
  def prereq(name, calc, result_dir) do
    row = db_calc_node(calc)
    assert row.status == :complete, "#{name} is #{row.status}"

    %{
      name: name,
      result_id: Id.new!(:result, :sha256_v1, row.result_digest),
      ref: "file://" <> result_path(result_dir, row)
    }
  end

  @doc """
  Binds `step` to the calc_id of a node of `model_name` (inputs and prerequisites given). Returns the plan
  `%{step, calc, kind, spec}`, where kind is `:created` or `:existing`.
  """
  def bind_node(step, model_name, inputs, prereqs) do
    calc = calc_for(model_name, inputs, prereqs)
    {:ok, kind} = CalcStore.bind(step, calc, @as_of)
    %{step: step, calc: calc, kind: kind, spec: spec_for(model_name, inputs, prereqs)}
  end

  @doc "Enqueues the plans bound as `:created`. Returns their calc_ids."
  def enqueue_created(d, plans) do
    items = for %{kind: :created} = p <- plans, do: {p.calc, 0, p.spec}
    {:ok, answers} = Dispatcher.enqueue(d, items)
    assert Enum.all?(answers, &(&1 == :ok)), "enqueue answers: #{inspect(answers)}"
    Enum.map(items, fn {calc, _, _} -> calc end)
  end

  @doc """
  One side's request: a step per chunk, the exposure step waiting on the chunks, the collateral call step
  waiting on the exposure. Returns `%{request: id, chunks: [{index, step}], exposure: step, vm: step}`.
  """
  def submit_side do
    req = Ecto.UUID.generate()
    chunks = for i <- 0..(@chunks - 1), do: {i, Ecto.UUID.generate()}
    exposure = Ecto.UUID.generate()
    vm = Ecto.UUID.generate()
    chunk_steps = Enum.map(chunks, fn {_, step} -> step end)

    steps =
      chunk_steps
      |> Map.new(&{&1, []})
      |> Map.put(exposure, chunk_steps)
      |> Map.put(vm, [exposure])

    {:ok, :ok} = CalcStore.submit(req, steps)
    %{request: req, chunks: chunks, exposure: exposure, vm: vm}
  end

  @doc "Binds the chunk steps of `request` (chunk inputs by index). Returns one plan per chunk, with its index."
  def bind_chunks(dir, request) do
    for {i, step} <- request.chunks do
      plan = bind_node(step, @pv_chunk, chunk_inputs(dir, i), [])
      Map.put(plan, :index, i)
    end
  end

  # Waits -----------------------------------------------------------------------------------

  @doc """
  Waits (bounded) for every calc_id in `calcs` to settle. Returns `{first_s, :ok}` or `{first_s, {:timeout,
  pending}}`, where first_s is the seconds from `t0` (a monotonic millisecond stamp) to the first settle.
  """
  def await_settled_timed(calcs, t0, timeout \\ 600_000) do
    deadline = System.monotonic_time(:millisecond) + timeout
    do_timed(MapSet.new(calcs), t0, deadline, nil)
  end

  defp do_timed(pending, t0, deadline, first) do
    if MapSet.size(pending) == 0 do
      {first, :ok}
    else
      left = max(deadline - System.monotonic_time(:millisecond), 0)

      receive do
        {:settled, {calc, :settled}} ->
          first = first || (System.monotonic_time(:millisecond) - t0) / 1000
          do_timed(MapSet.delete(pending, calc), t0, deadline, first)
      after
        left -> {first, {:timeout, MapSet.to_list(pending)}}
      end
    end
  end

  # Statements --------------------------------------------------------------------------------

  @doc """
  Runs `build_vm_statement.jl` with the given mode arguments (see the script's header) in the vm_report_env
  project. Returns its output. Raises when it exits non-zero.
  """
  def run_statement_script(args) do
    julia = System.find_executable("julia") || raise "julia is not on PATH"

    argv =
      [
        "--project=#{@env}",
        "--startup-file=no",
        "--history-file=no",
        "--color=no",
        @script
      ] ++ args

    {output, code} = System.cmd(julia, argv, stderr_to_stdout: true)
    if code != 0, do: raise("build_vm_statement.jl #{hd(args)} exited #{code}: #{output}")
    output
  end

  @doc "The `KEY\\tVALUE` lines of the script's output, as a map (KEY strings as printed)."
  def summary(output) do
    for line <- String.split(output, "\n"),
        [key, value] <- [String.split(line, "\t", parts: 2)],
        into: %{},
        do: {key, value}
  end
end
