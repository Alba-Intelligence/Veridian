defmodule Veridian.Test.VmE2eCases do
  @moduledoc """
  Helpers of the collateral acceptance tests 4 to 6 (`vm_terminate_test.exs`, `vm_amendment_test.exs`,
  `vm_exclusions_test.exs`): the post side of the demo netting set of 20 trades bound and run as calculation
  nodes on real Julia workers, with overrides of its inputs.

  Built on `Veridian.Test.JuliaE2E` and `Veridian.Test.VmE2E` (the side's request, the bounded awaits, the
  prerequisites). The chunk nodes are priced as of 2026-12-15 always (the book's pricing date). The exposure
  and collateral call nodes take the as_of of the overrides (`:exposure_as_of`, `:vm_as_of`).

  A post graph is `%{request, chunks, exposure, vm}`. A plan is `%{step, calc, kind, spec}` (chunks also carry
  `index`), where kind is `:created` (a new calculation node) or `:existing` (a memo hit).

  The records and the exposure are read by `build_vm_statement.jl` (modes `record`, `exposure`, `chunk`, and
  `stored` for the statement text), never decoded here.
  """

  import ExUnit.Assertions
  import Veridian.Test.JuliaE2E

  alias Veridian.{CalcId, CalcStore, Dispatcher, Id}
  alias Veridian.Test.VmE2E

  @as_of ~U[2026-12-15 00:00:00.000000Z]
  @pv_chunk "irs:pv_chunk"
  @exposure_model "collateral:exposure"
  @vm_model "collateral:vm_collateral_call"
  @trades 20
  @chunk_size 5
  @chunk_count 4
  @fixtures Path.expand("../fixtures/collateral", __DIR__)
  @demo Path.expand("../../../julia/VeridianCollateral/demo/post", __DIR__)

  def as_of, do: @as_of
  def chunk_count, do: @chunk_count

  def trade_ids,
    do: for(i <- 1..@trades, do: "T" <> String.pad_leading(Integer.to_string(i), 4, "0"))

  def start_workers(proxy, n, tag), do: for(_ <- 1..n, do: ready_worker(proxy, new_ref(tag)))

  # Overrides ---------------------------------------------------------------------------------

  @doc """
  The overrides of a post graph, with the demo's bytes by default: `terminated` (chunk index => bytes of its
  terminated_trades input; absent means empty), `membership`, `refs` (trade references), `csa`, `prices`, `fx`,
  `valuation` (YYYY-MM-DD), `exposure_as_of` and `vm_as_of`.
  """
  def defaults do
    %{
      terminated: %{},
      membership: fixture("membership_n20.json"),
      refs: fixture("trade_references_n20.json"),
      csa: demo("csa_terms.json"),
      posted: demo("inventory_posted.json"),
      prices: demo("prices.json"),
      fx: demo("fx_rates.json"),
      valuation: "2026-12-15",
      exposure_as_of: @as_of,
      vm_as_of: @as_of
    }
  end

  @doc "The overrides `o` with `changes` (a keyword list) applied."
  def override(o, changes), do: Map.merge(o, Map.new(changes))

  defp fixture(name), do: File.read!(Path.join(@fixtures, name))
  def demo(name), do: File.read!(Path.join(@demo, name))

  @doc "The bytes of `text` with its one occurrence of `from` replaced by `to` (raises unless exactly one)."
  def replace_once(text, from, to) do
    parts = String.split(text, from)

    assert length(parts) == 2,
           "expected exactly one #{from} in the input, found #{length(parts) - 1}"

    Enum.join(parts, to)
  end

  @doc "The membership bytes of the demo netting set without the trade ids `drop`."
  def membership_without(drop) do
    %{"trade_ids" => ids} = Jason.decode!(fixture("membership_n20.json"))
    Jason.encode!(%{"trade_ids" => Enum.reject(ids, &(&1 in drop))})
  end

  @doc "The trade references bytes of the demo netting set without the trade ids `drop`."
  def refs_without(drop) do
    %{"trades" => trades} = Jason.decode!(fixture("trade_references_n20.json"))
    Jason.encode!(%{"trades" => Enum.reject(trades, &(&1["trade_id"] in drop))})
  end

  @doc "The trade references bytes with trade `id` stated without a netting set (the field is absent)."
  def refs_without_netting_set(id) do
    %{"trades" => trades} = Jason.decode!(fixture("trade_references_n20.json"))
    assert Enum.any?(trades, &(&1["trade_id"] == id)), "no trade reference for #{id}"

    changed =
      Enum.map(trades, fn t ->
        if t["trade_id"] == id, do: Map.delete(t, "netting_set_ref"), else: t
      end)

    Jason.encode!(%{"trades" => changed})
  end

  @doc "The demo CSA terms with the minimum_transfer_amount field removed (`:absent`) or set to `value` (a JSON value)."
  def csa_with_mta(:absent) do
    demo_csa = Jason.decode!(demo("csa_terms.json"))
    Jason.encode!(Map.delete(demo_csa, "minimum_transfer_amount"))
  end

  def csa_with_mta(value) do
    demo_csa = Jason.decode!(demo("csa_terms.json"))
    Jason.encode!(Map.put(demo_csa, "minimum_transfer_amount", value))
  end

  @doc """
  A posted inventory of one USD cash holding of `quantity` (a decimal string, the base currency: rate 1, no
  haircut). Its value is the quantity, rounded to the cent by the pool.
  """
  def posted_usd_cash(quantity) do
    Jason.encode!(%{
      "holdings" => [
        %{
          "asset_ref" => "USD cash",
          "description" => "USD cash posted",
          "asset_class" => "cash",
          "form" => "cash",
          "currency" => "USD",
          "quantity" => quantity
        }
      ]
    })
  end

  @doc "The content id of input bytes (sha256 of the bytes, as the test inputs carry them)."
  def content_of(bytes), do: Id.new!(:content, :sha256_v1, :crypto.hash(:sha256, bytes))

  # Inputs ------------------------------------------------------------------------------------

  # A named input whose file name is unique (the content id is the bytes', so two bytes never share one).
  defp named(dir, name, bytes) do
    %{input_file(dir, "#{name}_#{System.unique_integer([:positive])}", bytes) | name: name}
  end

  @doc "The inputs of chunk `index`: the scalars of irs:pv_chunk and its terminated_trades bytes."
  def chunk_inputs(dir, index, terminated) do
    [
      named(dir, "seed", "1"),
      named(dir, "n_positions", Integer.to_string(@trades)),
      named(dir, "chunk_size", Integer.to_string(@chunk_size)),
      named(dir, "as_of", "2026-12-15"),
      named(dir, "chunk_index", Integer.to_string(index)),
      named(dir, "terminated_trades", terminated)
    ]
  end

  @doc "The inputs of the exposure node (book view as_priced: the bank posts)."
  def exposure_inputs(dir, o) do
    [
      named(dir, "netting_set_membership", o.membership),
      named(dir, "trade_references", o.refs),
      named(dir, "agreement", demo("agreement.json")),
      named(dir, "book_view", "as_priced")
    ]
  end

  @doc "The inputs of the collateral call node."
  def vm_inputs(dir, o) do
    [
      named(dir, "csa_terms", o.csa),
      named(dir, "eligible_collateral_schedule", demo("schedule.json")),
      named(dir, "collateral_inventory", demo("inventory_held.json")),
      named(dir, "collateral_inventory_posted", o.posted),
      named(dir, "collateral_prices", o.prices),
      named(dir, "fx_rates", o.fx),
      named(dir, "netting_set_membership", o.membership),
      named(dir, "trade_references", o.refs),
      named(dir, "agreement", demo("agreement.json")),
      named(dir, "valuation_date", o.valuation)
    ]
  end

  # Plans -------------------------------------------------------------------------------------

  @doc "The calc_id of a node of `model_name` with these inputs, prerequisites and as_of."
  def calc_id(model_name, inputs, prereqs, as_of) do
    {:ok, id} =
      CalcId.compute(%{
        model_code: model(model_name),
        as_of: as_of,
        inputs: Enum.map(inputs, & &1.content_id),
        prerequisites: Enum.map(prereqs, & &1.result_id)
      })

    id
  end

  @doc "Binds `step` to the calc_id of the node (the memo or the creation) and returns its plan."
  def plan(step, model_name, inputs, prereqs, as_of) do
    calc = calc_id(model_name, inputs, prereqs, as_of)
    {:ok, kind} = CalcStore.bind(step, calc, as_of)

    %{
      step: step,
      calc: calc,
      kind: kind,
      spec: %{model: model(model_name), as_of: as_of, inputs: inputs, prerequisites: prereqs}
    }
  end

  @doc "The chunk plans of a request, chunk `i` with the terminated bytes of `o.terminated` (default empty)."
  def bind_chunks(dir, req, o) do
    for {i, step} <- req.chunks do
      Map.put(
        plan(step, @pv_chunk, chunk_inputs(dir, i, Map.get(o.terminated, i, "")), [], @as_of),
        :index,
        i
      )
    end
  end

  @doc "The exposure plan, bound on the complete chunk plans (their prerequisites are read from the stored rows)."
  def bind_exposure(dir, req, o, chunk_plans, result_dir) do
    prereqs =
      for p <- chunk_plans, do: VmE2E.prereq(VmE2E.chunk_name(p.index), p.calc, result_dir)

    plan(req.exposure, @exposure_model, exposure_inputs(dir, o), prereqs, o.exposure_as_of)
  end

  @doc "The collateral call plan, bound on the complete exposure plan."
  def bind_vm(dir, req, o, exposure, result_dir) do
    plan(req.vm, @vm_model, vm_inputs(dir, o), vm_prereqs(exposure, result_dir), o.vm_as_of)
  end

  @doc "The prerequisites of the collateral call on `exposure` (complete)."
  def vm_prereqs(exposure, result_dir), do: [VmE2E.prereq("exposure", exposure.calc, result_dir)]

  @doc """
  A collateral call on its own: a request with one step and no prerequisite steps, bound on the complete
  exposure plan `exposure`. Used where only the collateral call's own inputs change (the exposure is a memo hit).
  """
  def bind_vm_alone(dir, o, exposure, result_dir) do
    vm = Ecto.UUID.generate()
    {:ok, :ok} = CalcStore.submit(Ecto.UUID.generate(), %{vm => []})
    bind_vm(dir, %{vm: vm}, o, exposure, result_dir)
  end

  @doc """
  One post graph: its chunks, then the exposure, then the collateral call. Each stage is dispatched and marked done
  before the next is bound (a memo hit is not dispatched). Returns `%{request, chunks, exposure, vm}`.
  """
  def post_graph(d, dir, result_dir, o) do
    req = VmE2E.submit_side()
    chunks = bind_chunks(dir, req, o)
    run(d, chunks)
    exposure = bind_exposure(dir, req, o, chunks, result_dir)
    run(d, [exposure])
    vm = bind_vm(dir, req, o, exposure, result_dir)
    run(d, [vm])
    %{request: req, chunks: chunks, exposure: exposure, vm: vm}
  end

  @doc """
  Enqueues the created plans and waits (bounded) for them to settle. Returns `{first_s, status}` as
  `VmE2E.await_settled_timed/2` does; `{nil, :ok}` when none is created. A failed node settles too.
  """
  def dispatch(d, plans) do
    created = Enum.filter(plans, &(&1.kind == :created))

    if created == [] do
      {nil, :ok}
    else
      items = for p <- created, do: {p.calc, 0, p.spec}
      {:ok, answers} = Dispatcher.enqueue(d, items)
      assert Enum.all?(answers, &(&1 == :ok)), "enqueue answers: #{inspect(answers)}"
      VmE2E.await_settled_timed(Enum.map(created, & &1.calc), System.monotonic_time(:millisecond))
    end
  end

  @doc "Dispatches the created plans; each must complete, then its step is marked done. Returns the first settle (s)."
  def run(d, plans) do
    created = Enum.filter(plans, &(&1.kind == :created))
    {first, status} = dispatch(d, plans)
    assert status == :ok, "not settled: #{inspect(status)}"
    for p <- created, do: assert(db_calc_node(p.calc).status == :complete)

    if created != [],
      do: assert({:ok, :ok} = CalcStore.step_done_bundle(Enum.map(created, & &1.step)))

    first
  end

  @doc "The rejection reasons (the last element of each report_rejection, inspected) of the wire messages."
  def rejection_reasons(messages) do
    for m <- messages,
        elem(m, 0) == :report_rejection,
        do: m |> elem(tuple_size(m) - 1) |> inspect()
  end

  # Stored records (build_vm_statement.jl) -----------------------------------------------------

  @doc "The result file of a complete plan."
  def result_file(result_dir, plan), do: result_path(result_dir, db_calc_node(plan.calc))

  @doc "The rows of the script's output for `args`: each line split on tabs."
  def rows(args) do
    args
    |> VmE2E.run_statement_script()
    |> String.split("\n", trim: true)
    |> Enum.map(&String.split(&1, "\t"))
  end

  @doc "The single value of key `key` in `rows` (nil when absent; raises when repeated)."
  def value(rows, key) do
    case fields(rows, key) do
      [] -> nil
      [[v]] -> v
      many -> raise "key #{key} is repeated: #{inspect(many)}"
    end
  end

  @doc "The tails (after the key) of every row whose key is `key`."
  def fields(rows, key), do: for([^key | tail] <- rows, do: tail)

  @doc "The exposure record of an exposure result file: `{trades, exposure_units}` (integers, units of 10^-4)."
  def exposure_of(path) do
    rows = rows(["exposure", path])
    {String.to_integer(value(rows, "TRADES")), String.to_integer(value(rows, "EXPOSURE"))}
  end

  @doc "The present values of a chunk result file: `%{trade_id => units}` (integers, units of 10^-4)."
  def chunk_units(path) do
    for ["PV", id, units] <- rows(["chunk", path]), into: %{}, do: {id, String.to_integer(units)}
  end

  @doc "Runs the statement script in `stored` mode for the post side and returns the statement text."
  def statement_text(dir, n, exposure_path, vm_path) do
    md = Path.join(dir, "statement_#{System.unique_integer([:positive])}.md")

    VmE2E.run_statement_script([
      "stored",
      "post",
      Integer.to_string(n),
      md,
      exposure_path,
      vm_path
    ])

    File.read!(md)
  end
end
