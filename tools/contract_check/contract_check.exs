# Status-transition conformance of Quint models against Allium transition graphs (spike S2,
# ladder step 2 of D-127; plan: docs/design/contract-compiler-spikes.md section 2).
#
#   elixir tools/contract_check/contract_check.exs generate --mapping MAP.json [--root DIR]
#   elixir tools/contract_check/contract_check.exs simulate --mapping MAP.json [--root DIR] [--runs N] [--steps N] [--seed S]
#   elixir tools/contract_check/contract_check.exs coverage --mapping A.json --mapping B.json [--root DIR] [--runs N] [--steps N] [--seed S]
#   elixir tools/contract_check/contract_check.exs itf --mapping MAP.json [--root DIR] TRACE.itf.json...
#
# The transition graphs come from `allium model SPEC` (`transition_graphs`). The mapping (JSON, one
# per model, paths relative to --root, default the current directory) says, for every transition
# graph of the spec, which Quint variable holds the status (and its type) or why the model does not
# observe it; it maps every status value to a Quint variant and declares every other variant of the
# status type as "none" with a reason and the statuses a creation from it may reach. A spec value, a
# graph or a Quint variant the mapping does not name is an error (no silent drop, as in
# tools/entity_gen).
#
# generate  writes the observer module (mapping "observer.out"): it imports the model instance
#           unchanged, adds the ghosts `observed` and `prev<Var>`, the actions obsInit and obsStep,
#           and the vals transitionsAllowed, terminalStays, reached_<Entity>_<from>_<to> and
#           notReached_<Entity>_<from>_<to> (a witness, meant to be violated).
# simulate  generates, then runs `quint run --init obsInit --step obsStep --invariants
#           transitionsAllowed terminalStays --witnesses reached_...` with --mbt; on a violation it
#           reads the counterexample (ITF) with the trace checker, which names the entity, the edge
#           and the action.
# coverage  simulates each mapping and reports, per edge, the traces that reached it; an edge that
#           no model reaches and that no mapping declares (edges_not_reached, with a reason) fails.
# itf       checks ITF traces (each state pair, action from mbt::actionTaken) outside Quint.
#
# Exit codes: 0 conforms; 1 rejected or refused (messages on stderr, `contract_check: ...`); 2 usage.
# CONTRACT_CHECK_LIB=1 loads the module without running the CLI (tools/test/contract_check_test.exs).
# The modules live in tools/contract_check/lib/, one responsibility per file (tools/README.md).

Code.require_file("lib/load.exs", __DIR__)
ContractCheck.Lib.load(:transitions)

if System.get_env("CONTRACT_CHECK_LIB") != "1" do
  {opts, rest, _} =
    OptionParser.parse(System.argv(),
      strict: [mapping: :keep, root: :string, runs: :integer, steps: :integer, seed: :string, allium: :string]
    )

  mappings = Keyword.get_values(opts, :mapping)
  kw = Keyword.take(opts, [:root, :runs, :steps, :seed, :allium])

  fail = fn msgs ->
    Enum.each(msgs, &IO.puts(:stderr, "contract_check: " <> &1))
    System.halt(1)
  end

  usage = fn ->
    IO.puts(:stderr, "usage: elixir tools/contract_check/contract_check.exs generate|simulate|itf|coverage --mapping MAP.json [--root DIR] [--runs N] [--steps N] [--seed S] [TRACE...]")
    System.halt(2)
  end

  print_edges = fn edges -> Enum.each(Enum.sort(edges), fn {e, n} -> IO.puts("#{e}: #{n}") end) end

  case {rest, mappings} do
    {["generate"], [m]} ->
      case ContractCheck.generate(m, kw) do
        {:ok, _text, out} -> IO.puts(:stderr, "wrote #{out}")
        {:error, msgs} -> fail.(msgs)
      end

    {["simulate"], [m]} ->
      case ContractCheck.simulate(m, kw) do
        {:ok, r} ->
          print_edges.(r.edges)
          IO.puts("#{r.model}: no violation; #{r.runs} runs of up to #{r.steps} steps, seed #{r.seed}, #{r.ms} ms")

        {:rejected, msgs, _} -> fail.(msgs)
        {:error, msgs} -> fail.(msgs)
      end

    {["itf" | traces], [m]} when traces != [] ->
      case ContractCheck.check_traces(m, traces, kw) do
        {:ok, r} ->
          print_edges.(r.edges)
          IO.puts("conforms: #{r.traces} traces, #{r.states} states, #{r.creations} creations")

        {:rejected, msgs, _} -> fail.(msgs)
        {:error, msgs} -> fail.(msgs)
      end

    {["coverage"], ms} when ms != [] ->
      case ContractCheck.coverage(ms, kw) do
        {:ok, lines} -> Enum.each(lines, &IO.puts/1)
        {:rejected, msgs, lines} ->
          Enum.each(lines, &IO.puts/1)
          fail.(msgs)

        {:error, msgs} -> fail.(msgs)
      end

    _ ->
      usage.()
  end
end
