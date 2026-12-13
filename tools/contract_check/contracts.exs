# Rule contracts compiled into pre-checks and post-checks on Quint actions (spike S3a: the Quint
# back end of ladder step 3 of D-127; plan: docs/design/contract-compiler-spikes.md section 3).
# Extends tools/contract_check: the S2 mapping conventions and instance-import rewriting
# (contract_check.exs) and the S4 front end and expression compiler (invariants.exs).
#
#   elixir tools/contract_check/contracts.exs compile  --mapping MAP.json [--root DIR]
#   elixir tools/contract_check/contracts.exs generate --mapping MAP.json [--root DIR]
#   elixir tools/contract_check/contracts.exs check    --mapping MAP.json [--root DIR] [--runs N] [--steps N] [--seed S]
#   elixir tools/contract_check/contracts.exs replay   --mapping MAP.json [--root DIR] TRACE.itf.json...
#
# Semantics (Allium language reference, "Postconditions (ensures)"): a `requires` reads the state
# before the rule; in an `ensures` the right side of an assignment `x.f = e` reads the state before
# the rule and the left side is the resulting state. An `if` guard reads the state before the rule
# by default (`"guard_state": "pre"`, the owner's decision; it deviates from the reference, which
# reads the resulting state there: see tools/README.md, S3a). A mapping with `"guard_state":
# "resulting"` selects the reference reading. The choice is printed by compile. A `let` before the
# ensures reads the state before. So a requires compiles to a predicate over the
# recorded old state, an assignment to `new.f == e(old)`, `if c: s` to `c(g) implies s` (g the guard state), `for` to
# `forall`. Only the fields an ensures names are checked (DP2: no frame). A rule sequence bound to
# one action (`ComputationCrashes then DispatchCalculationNode`) runs through intermediate states:
# rule i reads the state the earlier rules' assignments define; an assignment a later rule makes
# again supersedes the earlier one.
#
# Mapping (one per spec and model): the S4 keys (spec, model, model_module, statuses_from,
# instance, observer, fields, config) plus `self_alias` (the alias under which the spec's own
# entities are named), `params` (rule trigger parameter => Quint type, ghost init, entity),
# `unmodelled_params` (parameter => reason), `defs` (Quint definitions emitted into the observer:
# trusted base), `case_sets` (name => cases), `bindings` (action => `let` (name => Quint
# expression over the old state and the action's parameters) and `cases`: a list of {case, guard,
# rules, args, reason} or a case-set name; the first case whose guard holds is taken; rules [] needs
# a reason), `unbound_tags` ("action: Rule" => reason), `creations` and `emissions` (entity or
# trigger => reason it is not checked). An action tagged `// spec: <spec>#Rule` that no case binds
# and no unbound_tags entry excuses is refused (no silent drop), as is a field read that the
# mapping neither binds nor drops, an unknown parameter, a creation or emission with no entry.
#
# compile   prints the disposition of every requires and ensures statement per binding context:
#           compiled, skipped (dropped field DP3, black box or now DP4, unmodelled parameter,
#           creation, emission), refused (outside the fragment) or superseded (in a sequence).
# generate  writes the observer (models/generated/, GENERATED): it imports the instance unchanged,
#           wraps every action of the model's `step`, records the old values of the mapped
#           variables, the action, the binding case and the rule parameters, and defines one val per
#           compiled clause, `contractHolds` (their conjunction) and the witnesses fired_<action>__<case>.
# check     generates, then `quint run --init obsInit --step obsStep` with the clause vals as
#           invariants; a violation names the rule, the clause, the action and the binding case.
# replay    replays ITF traces (mbt::actionTaken, mbt::nondetPicks) through the wrapped actions in
#           one quint run and checks the same vals on every step.
#
# Exit codes: 0 ok; 1 rejected or refused (`contract_check: ...` on stderr); 2 usage.
# CONTRACT_CHECK_LIB=1 loads the module without running the CLI (tools/test/contract_check_s3_test.exs).
# The modules live in tools/contract_check/lib/, one responsibility per file (tools/README.md).

Code.require_file("lib/load.exs", __DIR__)
ContractCheck.Lib.load(:contracts)

if System.get_env("CONTRACT_CHECK_LIB") != "1" do
  {opts, rest, _} =
    OptionParser.parse(System.argv(),
      strict: [mapping: :string, root: :string, runs: :integer, steps: :integer, seed: :string, allium: :string, keep: :boolean]
    )

  kw = Keyword.take(opts, [:root, :runs, :steps, :seed, :allium]) ++ [keep: Keyword.get(opts, :keep, true)]
  alias ContractCheck.Contracts, as: C

  fail = fn msgs ->
    Enum.each(msgs, &IO.puts(:stderr, "contract_check: " <> &1))
    System.halt(1)
  end

  report = fn
    {:ok, rep} -> Enum.each(rep.lines, &IO.puts/1)
    {:rejected, msgs, rep} ->
      Enum.each(rep.lines, &IO.puts/1)
      fail.(msgs)

    {:error, msgs} -> fail.(msgs)
  end

  case {rest, opts[:mapping]} do
    {["compile"], m} when is_binary(m) ->
      case C.compile(m, kw) do
        {:ok, r} -> Enum.each(C.report_lines(r), &IO.puts/1)
        {:error, msgs} -> fail.(msgs)
      end

    {["generate"], m} when is_binary(m) ->
      case C.generate(m, kw) do
        {:ok, _text, out} -> IO.puts(:stderr, "wrote #{out}")
        {:error, msgs} -> fail.(msgs)
      end

    {["check"], m} when is_binary(m) ->
      report.(C.check(m, kw))

    {["replay" | traces], m} when is_binary(m) and traces != [] ->
      report.(C.replay(m, traces, kw))

    _ ->
      IO.puts(:stderr, "usage: elixir tools/contract_check/contracts.exs compile|generate|check|replay --mapping MAP.json [--root DIR] [--runs N] [--steps N] [--seed S] [TRACE.itf.json...]")
      System.halt(2)
  end
end
