# Allium invariants compiled to Quint vals (spike S4, ladder step 4 of D-127; plan:
# docs/design/contract-compiler-spikes.md section 4). Extends tools/contract_check (S2): it reuses
# its mapping conventions, its JSON and `allium model` loaders and its instance-import rewriting.
#
#   elixir tools/contract_check/invariants.exs compile  --mapping MAP.json [--root DIR]
#   elixir tools/contract_check/invariants.exs generate --mapping MAP.json [--root DIR]
#   elixir tools/contract_check/invariants.exs check    --mapping MAP.json [--root DIR] [--runs N] [--steps N] [--seed S]
#
# Front end: `allium parse` of the spec, its `use` aliases and `allium model` of every used file
# (the closure the invariants resolve against: 02b declares no entity of its own). The parse
# artefact of a lowercase cross-spec call (`disp/work_queue_has_room()` parsed as `disp` divided
# by a call) is rewritten into a QualifiedCall when the left side is a `use` alias.
#
# Fragment compiled (state predicates of one state): `for x in C [where f]:`, `.all`/`.any` with a
# lambda, `and`, `or`, `implies`, `not`, comparisons, `in`/`not in` a set literal of enum values,
# field paths through the mapping, config through the mapping's constants, `null` through the
# field's named none constant (D-121), integer and boolean literals. Anything else is reported as
# unsupported with the clause text. A clause that reads a field the mapping drops (DP3), calls a
# black box or reads `now` (DP4) is skipped with the reasons listed. A compiled val that
# simplifies to true is reported vacuous and must be waived with a reason (DP6), never a pass.
# Every invariant of the spec gets exactly one disposition: compiled, vacuous (waived), skipped,
# waived or unsupported (no silent drop).
#
# compile   prints the dispositions and the coverage (no quint run).
# generate  writes the module named by the mapping's "observer" (models/generated/, GENERATED):
#           it imports the model instance unchanged and adds, per compiled invariant, the val
#           (named as the Allium invariant), the agreement vals with the hand-written val it is
#           tagged with, and witnesses.
# check     generates, then runs quint: equivalence with the hand-written vals (agreement as
#           invariants on every sampled state), violation counts, and per compiled invariant the
#           planted mutant of the mapping, which must violate it (vacuity excluded).
#
# Exit codes: 0 ok; 1 rejected or refused (`contract_check: ...` on stderr); 2 usage.
# CONTRACT_CHECK_LIB=1 loads the modules without running the CLI (tools/test/contract_check_s4_test.exs).
# The modules live in tools/contract_check/lib/, one responsibility per file (tools/README.md).

Code.require_file("lib/load.exs", __DIR__)
ContractCheck.Lib.load(:invariants)

if System.get_env("CONTRACT_CHECK_LIB") != "1" do
  {opts, rest, _} =
    OptionParser.parse(System.argv(),
      strict: [mapping: :string, root: :string, runs: :integer, steps: :integer, seed: :string, allium: :string]
    )

  kw = Keyword.take(opts, [:root, :runs, :steps, :seed, :allium])

  fail = fn msgs ->
    Enum.each(msgs, &IO.puts(:stderr, "contract_check: " <> &1))
    System.halt(1)
  end

  case {rest, opts[:mapping]} do
    {["compile"], m} when is_binary(m) ->
      case ContractCheck.Invariants.compile(m, kw) do
        {:ok, r} -> Enum.each(ContractCheck.Invariants.coverage_lines(r), &IO.puts/1)
        {:error, msgs} -> fail.(msgs)
      end

    {["generate"], m} when is_binary(m) ->
      case ContractCheck.Invariants.generate(m, kw) do
        {:ok, _text, out} -> IO.puts(:stderr, "wrote #{out}")
        {:error, msgs} -> fail.(msgs)
      end

    {["check"], m} when is_binary(m) ->
      case ContractCheck.Invariants.check(m, kw) do
        {:ok, rep} -> Enum.each(rep.lines, &IO.puts/1)
        {:rejected, msgs, rep} ->
          Enum.each(rep.lines, &IO.puts/1)
          fail.(msgs)

        {:error, msgs} -> fail.(msgs)
      end

    _ ->
      IO.puts(:stderr, "usage: elixir tools/contract_check/invariants.exs compile|generate|check --mapping MAP.json [--root DIR] [--runs N] [--steps N] [--seed S]")
      System.halt(2)
  end
end
