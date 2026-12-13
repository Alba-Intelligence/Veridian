# Run from the repository root:
#   nice -n 10 elixir tools/test/contract_check_s3b_test.exs
# Needs `allium` and `quint` (0.33.1) on PATH. Spike S3b (docs/design/contract-compiler-spikes.md
# section 3, method step 4, NC-S3-4): the clause IR S3a compiles for calc_store_fence (02b) is
# emitted a second time, as Elixir predicates over the replay adapter's projection, and a
# differential check compares, on every state pair of the committed fence traces, the verdict of
# every bound clause from the Quint back end (the S3a observer, replayed with verdicts recorded)
# and from the Elixir back end. Two quint runs (the 20 traces, the 2 mutant traces) serve every
# test; the negative controls change only the Elixir emitter. The real tree is never written: the
# runs use a temporary copy.
System.put_env("CONTRACT_CHECK_LIB", "1")
Code.require_file(Path.expand("../contract_check/contracts_elixir.exs", __DIR__))
ExUnit.start(timeout: 1_800_000)

defmodule ContractCheckS3bTest do
  use ExUnit.Case, async: false

  alias ContractCheck.Contracts, as: C
  alias ContractCheck.ContractsElixir, as: E

  @root Path.expand("../..", __DIR__)
  @m_fence "tools/contract_check/mappings/calc_store_fence_contracts_02b.json"
  @traces "control_plane/test/fixtures/traces"
  @generated "tools/contract_check/generated/calc_store_fence_contracts_02b.ex"

  setup_all do
    dir = Path.join(System.tmp_dir!(), "contract_check_s3b_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)

    for d <- ["specs", "models", "tools/contract_check/mappings", @traces] do
      File.mkdir_p!(Path.dirname(Path.join(dir, d)))
      File.cp_r!(Path.join(@root, d), Path.join(dir, d))
    end

    correct = Path.wildcard(Path.join([dir, @traces, "calc_store_fence", "*.itf.json"])) |> Enum.sort()
    mutant = Path.wildcard(Path.join([dir, @traces, "calc_store_fence_mutants", "*.itf.json"])) |> Enum.sort()

    {t1, {:ok, run_ok}} = :timer.tc(fn -> C.replay_verdicts(@m_fence, correct, root: dir) end)

    {t2, {:ok, run_mut}} =
      :timer.tc(fn -> C.replay_verdicts(@m_fence, mutant, root: dir, instance_module: "calc_store_fence_mutant_no_fence") end)

    IO.puts("\nquint verdict replays: correct #{div(t1, 1000)} ms (quint #{run_ok.ms} ms), mutant #{div(t2, 1000)} ms (quint #{run_mut.ms} ms)")
    {:ok, dir: dir, correct: correct, mutant: mutant, run_ok: run_ok, run_mut: run_mut}
  end

  defp gen!(opts \\ []) do
    {:ok, r} = C.compile(@m_fence, root: @root)
    {:ok, text} = E.render(r, opts)
    {r, text, E.load(text)}
  end

  defp fun(text, name) do
    [_, body] = Regex.run(~r/def #{name}\([^)]*\),\s*do:\s*([^\n]+)/, text) || flunk("no def #{name} in:\n" <> text)
    String.trim(body)
  end

  # --- the emitter --------------------------------------------------------------------------------

  test "the Elixir emitter compiles the same clause IR into predicates over (old, new, params)" do
    {r, text, mod} = gen!()
    assert text =~ "GENERATED"
    assert text =~ "do not edit"

    compiled = for c <- r.clauses, c.disposition == :compiled, do: c.val
    assert length(compiled) == 18
    assert Enum.map(mod.clauses(), & &1.val) == compiled

    assert fun(text, "req_ComputationCrashes_1") == ~s{(p["key"] == g(old, "key", p["calculation_node"]))}
    assert fun(text, "req_DispatchCalculationNode_0") == ~s{(g(old, "attempts", p["calculation_node"]) < @const_MAX_ATTEMPTS)}

    # implies is (not a) or b, short-circuit as in Quint. The guard reads the pre-state (guard_state "pre").
    assert fun(text, "ens_ComputationCrashes_0_5") ==
             ~s{((not (g(old, "attempts", p["calculation_node"]) < @const_MAX_ATTEMPTS)) or (g(new, "status", p["calculation_node"]) == :l_pending))}

    assert text =~ "@const_MAX_ATTEMPTS 2"
    assert text =~ "@const_NO_KEY -1"

    # A context is the (action, binding case) pairs of the mapping.
    assert mod.in_ctx("ComputationCrashes", "timeout", "count applied, failed")
    refute mod.in_ctx("ComputationCrashes", "timeout", "count applied, retried")

    old = %{"attempts" => %{0 => 1}, "status" => %{0 => :l_computing}, "key" => %{0 => 3}}
    new = %{"attempts" => %{0 => 2}, "status" => %{0 => :l_failed}, "key" => %{0 => 4}}
    p = %{"calculation_node" => 0, "key" => 3, "next_key" => 4}
    assert mod.holds?("req_ComputationCrashes_1", old, new, p)
    refute mod.holds?("req_ComputationCrashes_1", old, new, %{p | "key" => 2})
    assert mod.holds?("ens_ComputationCrashes_0_7", old, new, p)
    # Pre-state guard: the failed branch applies when the old count is at MAX (2), not when the new one is.
    old_at_max = %{old | "attempts" => %{0 => 2}}
    refute mod.holds?("ens_ComputationCrashes_0_7", old_at_max, %{new | "status" => %{0 => :l_pending}}, p)
  end

  test "the emitter refuses what it cannot translate (no silent drop)" do
    assert {:error, m} = E.emit({:tmpl, "{o}._1", {:var, "x"}}, %{}, [])
    assert m =~ "template"
    assert {:error, m2} = E.emit({:const, "UNKNOWN_CONST"}, %{}, [])
    assert m2 =~ "UNKNOWN_CONST"
    assert {:error, m3} = E.emit({:raw, "s3W.kind"}, %{}, [])
    assert m3 =~ "s3W.kind"
  end

  test "the committed generated file is current and loads without the control_plane Mix project" do
    {_r, text, _} = gen!()
    assert File.read!(Path.join(@root, @generated)) == text, "regenerate: elixir tools/contract_check/contracts_elixir.exs generate --mapping #{@m_fence}"
    {o, s} = System.cmd("elixir", ["-e", ~s{Code.require_file("#{@generated}"); IO.puts(length(ContractCheck.Generated.CalcStoreFenceContracts02b.clauses()))}], cd: @root, stderr_to_stdout: true)
    assert s == 0, o
    assert String.trim(o) == "18"
  end

  # --- the differential check ---------------------------------------------------------------------

  test "correct model: the two back ends agree on every clause of every state pair, and both pass", c do
    {_r, _text, mod} = gen!()
    rep = E.differential(c.run_ok, mod)
    IO.puts("\ncorrect: " <> Enum.join(E.report_lines(rep), "\n  "))

    assert rep.traces == 20
    assert rep.pairs == 698
    assert rep.fidelity == []
    assert rep.disagreements == []
    assert rep.evaluations == rep.pairs * 18
    assert rep.in_context > 0
    assert rep.quint_false == []
    assert rep.elixir_false == []
    # Every compiled clause is evaluated in context at least once.
    assert Enum.all?(rep.per_clause, fn {_val, n} -> n > 0 end), inspect(rep.per_clause)
  end

  test "mutant traces: the back ends agree, and both flag the same clauses (NC-S3-0 through both back ends)", c do
    {_r, _text, mod} = gen!()
    rep = E.differential(c.run_mut, mod)
    IO.puts("\nmutant: " <> Enum.join(E.report_lines(rep), "\n  "))

    assert rep.traces == 2
    assert rep.fidelity == []
    assert rep.disagreements == []
    assert rep.quint_false != []
    assert rep.quint_false == rep.elixir_false
    vals = rep.quint_false |> Enum.map(& &1.val) |> Enum.uniq()
    assert Enum.any?(vals, &String.starts_with?(&1, "req_ComputationCrashes"))
  end

  # --- negative controls (the Elixir back end only) -----------------------------------------------

  defp nc!(c, mutate, name) do
    {_r, _text, mod} = gen!(mutate: mutate, module: "ContractCheck.Generated.NC#{name}")
    rep_ok = E.differential(c.run_ok, mod)
    rep_mut = E.differential(c.run_mut, mod)
    d = rep_ok.disagreements ++ rep_mut.disagreements
    IO.puts("\n#{name}: #{length(rep_ok.disagreements)} disagreements on the correct traces, #{length(rep_mut.disagreements)} on the mutant traces")
    if d != [], do: IO.puts("  first: " <> E.describe(hd(d)))
    d
  end

  test "NC-S3-4: `<` emitted as `<=` is reported by the differential check", c do
    d = nc!(c, [{:op, "<", "<="}], "S3_4_lt_le")
    assert d != []
    assert Enum.any?(d, &(&1.val == "ens_ComputationCrashes_0_5"))
  end

  test "NC-S3-5: `==` emitted as `!=` is reported", c do
    d = nc!(c, [{:op, "==", "!="}], "S3_5_eq_ne")
    assert d != []
  end

  test "NC-S3-6: old and new state swapped is reported", c do
    d = nc!(c, [:swap_states], "S3_6_swap")
    assert d != []
    assert Enum.any?(d, &String.starts_with?(&1.val, "ens_"))
  end

  test "NC-S3-7: a wrong constant (MAX_ATTEMPTS off by one) is reported", c do
    d = nc!(c, [{:const, "MAX_ATTEMPTS", 3}], "S3_7_const")
    assert d != []
  end
end
