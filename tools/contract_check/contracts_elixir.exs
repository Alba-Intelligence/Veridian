# Rule contracts, Elixir back end and differential check (spike S3b: ladder step 3 of D-127,
# docs/design/contract-compiler-spikes.md section 3, method step 4 and NC-S3-4).
#
#   elixir tools/contract_check/contracts_elixir.exs generate     --mapping MAP.json [--root DIR]
#   elixir tools/contract_check/contracts_elixir.exs differential --mapping MAP.json [--root DIR]
#          --traces DIR [--mutant-traces DIR --mutant-instance MODULE] [--mutate lt_le|eq_ne|swap|const]
#
# generate      emits the compiled clauses of contracts.exs (the same IR the Quint back end emits) as
#               one Elixir module of predicates over (old, new, p): old and new are model states in
#               the projection the replay adapter of control_plane compares
#               (Veridian.Test.CalcStoreFenceProjection.model_view/1 of a state decoded by
#               Veridian.Test.Itf.decode/1: variable => %{object => value}, variants as snake_case
#               atoms), p the rule parameters (name => value). Written to the mapping's
#               "elixir"."out" (tools/contract_check/generated/, GENERATED). Plain Elixir, no
#               dependency: loadable with Code.require_file, without the control_plane Mix project.
# differential  replays the traces through the Quint observer with every clause verdict recorded
#               (Contracts.replay_verdicts/3), evaluates the generated predicates on the same state
#               pairs, and reports every pair and clause where the two back ends disagree (a
#               translator defect). Exit 1 on a disagreement or a replay that is not faithful.
#
# The binding (which rule sequence an action implements, the case, the rule parameters) is the
# mapping's, evaluated by the Quint observer: the Elixir side takes the case and the parameters from
# the observer's ghosts (lastCase, p_*). The differential check covers the clause translation,
# not the binding.
#
# --mutate is a test-only switch (negative controls): lt_le emits `<` as `<=` (NC-S3-4), eq_ne `==` as
# `!=`, swap reads the new state where the old one is meant and back, const sets MAX_ATTEMPTS to 3.
#
# Exit codes: 0 ok; 1 disagreement or error (`contract_check: ...` on stderr); 2 usage.
# CONTRACT_CHECK_LIB=1 loads the module without running the CLI (tools/test/contract_check_s3b_test.exs).

unless Code.ensure_loaded?(ContractCheck.Contracts) do
  prev_lib = System.get_env("CONTRACT_CHECK_LIB")
  System.put_env("CONTRACT_CHECK_LIB", "1")
  Code.require_file("contracts.exs", __DIR__)
  if prev_lib, do: System.put_env("CONTRACT_CHECK_LIB", prev_lib), else: System.delete_env("CONTRACT_CHECK_LIB")
end

# The ITF decoding and the projection of the replay adapter, loaded from control_plane's test support
# as they are (read, not copied): the Elixir predicates see exactly the states the adapter compares.
# Their references to Jason and Veridian.Id are not called here.
unless Code.ensure_loaded?(Veridian.Test.CalcStoreFenceProjection) do
  Code.put_compiler_option(:no_warn_undefined, [Jason, Veridian.Id])
  support = Path.expand("../../control_plane/test/support", __DIR__)
  Code.require_file(Path.join(support, "itf.ex"))
  Code.require_file(Path.join(support, "calc_store_fence_projection.ex"))
end

defmodule ContractCheck.ContractsElixir do
  @moduledoc false

  alias ContractCheck.Contracts, as: C
  alias Veridian.Test.Itf
  alias Veridian.Test.CalcStoreFenceProjection, as: Projection

  # --- emitter ------------------------------------------------------------------------------------

  # IR (contracts.exs, resolved and unpinned) => Elixir expression text, or {:error, message}.
  # cx: %{consts: name => integer, vars: MapSet of projected variables}; mutate: test-only switches.
  def emit(ir, consts, mutate) do
    cx = if is_map(consts) and Map.has_key?(consts, :consts), do: consts, else: %{consts: consts, vars: nil}
    {:ok, ex(ir, cx, mutate)}
  catch
    {:emit, m} -> {:error, m}
  end

  defp ex({:cmp, op, a, b}, cx, mu) when op in ["==", "!=", "<", "<=", ">", ">="],
    do: "(#{ex(a, cx, mu)} #{mut_op(op, mu)} #{ex(b, cx, mu)})"

  defp ex({:and, a, b}, cx, mu), do: "(#{ex(a, cx, mu)} and #{ex(b, cx, mu)})"
  defp ex({:or, a, b}, cx, mu), do: "(#{ex(a, cx, mu)} or #{ex(b, cx, mu)})"
  # Short-circuit, as Quint's implies: the consequent is not read when the antecedent is false.
  defp ex({:implies, a, b}, cx, mu), do: "((not #{ex(a, cx, mu)}) or #{ex(b, cx, mu)})"
  defp ex({:not, a}, cx, mu), do: "(not #{ex(a, cx, mu)})"
  defp ex({:add, a, b}, cx, mu), do: "(#{ex(a, cx, mu)} + #{ex(b, cx, mu)})"
  defp ex({:sub, a, b}, cx, mu), do: "(#{ex(a, cx, mu)} - #{ex(b, cx, mu)})"
  defp ex({:ite, c, a, b}, cx, mu), do: "(if #{ex(c, cx, mu)}, do: #{ex(a, cx, mu)}, else: #{ex(b, cx, mu)})"
  defp ex({:in, x, vs}, cx, mu), do: "(#{ex(x, cx, mu)} in [#{Enum.map_join(vs, ", ", &ex(&1, cx, mu))}])"
  defp ex({:forall, s, x, b}, cx, mu), do: "Enum.all?(#{ex(s, cx, mu)}, fn v_#{x} -> #{ex(b, cx, mu)} end)"
  defp ex({:exists, s, x, b}, cx, mu), do: "Enum.any?(#{ex(s, cx, mu)}, fn v_#{x} -> #{ex(b, cx, mu)} end)"
  defp ex({:filter, s, x, b}, cx, mu), do: "MapSet.filter(MapSet.new(#{ex(s, cx, mu)}), fn v_#{x} -> #{ex(b, cx, mu)} end)"

  defp ex({:get, "old_" <> var, o}, cx, mu), do: get(var, :old, o, cx, mu)
  defp ex({:get, var, o}, cx, mu), do: get(var, :new, o, cx, mu)

  defp ex({:raw, "p_" <> p}, _cx, _mu) do
    if Regex.match?(~r/^\w+$/, p), do: "p[#{inspect(p)}]", else: throw({:emit, "raw Quint text p_#{p} is not a rule parameter"})
  end

  defp ex({:raw, t}, _cx, _mu), do: throw({:emit, "raw Quint text `#{t}` has no Elixir translation"})
  defp ex({:tmpl, t, _o}, _cx, _mu), do: throw({:emit, "Quint template `#{t}` (a mapping field template) has no Elixir translation"})

  defp ex({:const, n}, cx, mu) do
    if Map.has_key?(cx.consts, n) or Enum.any?(mu, &match?({:const, ^n, _}, &1)),
      do: "@const_#{n}",
      else: throw({:emit, "constant #{n} has no integer value in the model (pure val #{n} = <integer>)"})
  end

  defp ex({:variant, v}, _cx, _mu), do: ":" <> (v |> Macro.underscore())
  defp ex({:var, n}, _cx, _mu), do: "v_#{n}"
  defp ex({:int, n}, _cx, _mu), do: "#{n}"
  defp ex({:bool, b}, _cx, _mu), do: "#{b}"
  defp ex(other, _cx, _mu), do: throw({:emit, "IR node #{inspect(other)} has no Elixir translation"})

  defp get(var, st, o, cx, mu) do
    if cx.vars && not MapSet.member?(cx.vars, var),
      do: throw({:emit, "reads #{var}, which the mapping does not map to a projected variable"})

    st = if :swap_states in mu, do: (if st == :old, do: :new, else: :old), else: st
    "g(#{st}, #{inspect(var)}, #{ex(o, cx, mu)})"
  end

  defp mut_op(op, mu), do: Enum.find_value(mu, op, fn m -> match?({:op, ^op, _}, m) && elem(m, 2) end)

  # Integer constants of the model and the files it imports (`pure val NAME = n` or `: T = n`).
  def consts(ctx) do
    for [_, n, v] <- Regex.scan(~r/^\s*pure\s+val\s+(\w+)\s*(?::\s*\w+)?\s*=\s*(-?\d+)\s*(?:\/\/.*)?$/m, ctx.model_src),
        into: %{},
        do: {n, String.to_integer(v)}
  end

  def mapped_vars(ctx), do: for({_k, %{"var" => v}} <- ctx.map["fields"] || %{}, into: MapSet.new(), do: v)

  # The generated module's text. opts: module (default the mapping's elixir.module), mutate.
  def render(r, opts \\ []) do
    ctx = r.ctx
    mutate = Keyword.get(opts, :mutate, [])
    module = Keyword.get(opts, :module) || get_in(ctx.map, ["elixir", "module"])
    consts = consts(ctx)
    consts = Enum.reduce(mutate, consts, fn {:const, n, v}, acc -> Map.put(acc, n, v); _, acc -> acc end)
    cx = %{consts: consts, vars: mapped_vars(ctx)}
    compiled = for c <- r.clauses, c.disposition == :compiled, do: c

    {defs, errs} =
      Enum.map_reduce(compiled, [], fn c, errs ->
        case emit(c.ir, cx, mutate) do
          {:ok, body} -> {{c, body}, errs}
          {:error, m} -> {{c, nil}, errs ++ ["#{c.val} (#{c.rule} #{c.kind} `#{c.text}`): #{m}"]}
        end
      end)

    cond do
      module in [nil, ""] -> {:error, ["mapping #{ctx.mapping} has no elixir.module (and none was given)"]}
      errs != [] -> {:error, errs}
      true -> {:ok, text(r, module, defs, consts, mutate)}
    end
  end

  defp text(r, module, defs, consts, mutate) do
    ctx = r.ctx
    bodies = Enum.map_join(defs, "\n", fn {_, b} -> b end)
    used = for {n, v} <- Enum.sort(consts), Regex.match?(~r/@const_#{n}\b/, bodies), do: {n, v}

    ctxs =
      for {k, cx} <- r.contexts do
        "    # #{k}\n    #{inspect(cx.id)} => [" <> Enum.map_join(cx.members, ", ", fn {a, c} -> "{#{inspect(a)}, #{inspect(c)}}" end) <> "]"
      end

    clause_rows =
      for {c, _} <- defs do
        cx = elem(List.keyfind(r.contexts, c.context, 0), 1)
        "      %{val: #{inspect(c.val)}, context: #{inspect(c.context)}, context_id: #{inspect(cx.id)}, rule: #{inspect(c.rule)}, " <>
          "kind: #{inspect(c.kind)}, index: #{c.index}, stmt: #{inspect(c.stmt)}, text: #{inspect(c.text)}}"
      end

    funs =
      for {c, body} <- defs do
        what = if c.kind == :requires, do: "requires #{c.index}", else: "ensures #{c.index}.#{c.stmt}"
        g = if c.guard, do: " [if #{c.guard}]", else: ""
        args = [arg(body, "g(old,", "old"), arg(body, "g(new,", "new"), arg(body, "p[", "p")]
        "  # #{c.context} | #{c.rule} #{what}: `#{one_line(c.text)}`#{one_line(g)}\n  # Quint: #{c.val} = #{c.quint}\n" <>
          "  def #{c.val}(#{Enum.join(args, ", ")}), do: #{body}\n"
      end

    mut = if mutate == [], do: [], else: ["# NEGATIVE CONTROL (test-only emitter switch): #{inspect(mutate)}"]

    Enum.join(
      [
        "# GENERATED from #{ctx.spec_rel} and #{ctx.mapping} by tools/contract_check (contracts_elixir.exs); do not edit.",
        "# Regenerate: elixir tools/contract_check/contracts_elixir.exs generate --mapping #{ctx.mapping}",
        "# Rule contracts (spike S3b, D-127 ladder step 3, Elixir back end): the clauses contracts.exs compiles",
        "# (the IR its Quint back end emits) as predicates over (old, new, p). old and new are states in the",
        "# replay adapter's projection (variable => %{object => value}; variants are snake_case atoms, as",
        "# Veridian.Test.Itf decodes them); p holds the rule parameters by name. A clause is checked only in",
        "# its binding context: in_ctx(context_id, action, binding case). Plain Elixir, no dependency."
      ] ++
        mut ++
        [
          "",
          "defmodule #{module} do",
          "  @moduledoc false",
          ""
        ] ++
        Enum.map(used, fn {n, v} -> "  @const_#{n} #{v}" end) ++
        [
          "",
          "  # Binding contexts: the (action, binding case) pairs in which a rule or rule sequence is checked.",
          "  @contexts %{",
          Enum.join(ctxs, ",\n"),
          "  }",
          "",
          "  def contexts, do: @contexts",
          "",
          "  def clauses do",
          "    [",
          Enum.join(clause_rows, ",\n"),
          "    ]",
          "  end",
          "",
          "  def in_ctx(context_id, action, binding_case), do: {action, binding_case} in Map.fetch!(@contexts, context_id)",
          "",
          "  # The clause named by its Quint val, on (old, new, p).",
          "  def holds?(val, old, new, p), do: apply(__MODULE__, String.to_existing_atom(val), [old, new, p])",
          ""
        ] ++
        funs ++
        [
          "  defp g(state, var, object), do: state |> Map.fetch!(var) |> Map.fetch!(object)",
          "end",
          ""
        ],
      "\n"
    )
  end

  defp arg(body, probe, name), do: if(String.contains?(body, probe), do: name, else: "_" <> name)
  defp one_line(s), do: s |> String.replace(~r/\s*\n\s*/, " ")

  def generate(mapping_path, opts \\ []) do
    with {:ok, r} <- C.compile(mapping_path, opts),
         out when is_binary(out) <- get_in(r.ctx.map, ["elixir", "out"]) || {:error, ["mapping #{mapping_path} has no elixir.out"]},
         {:ok, text} <- render(r, opts) do
      dest = Path.join(r.ctx.root, out)
      File.mkdir_p!(Path.dirname(dest))
      File.write!(dest, text)
      {:ok, text, out}
    end
  end

  # Compiles a generated text; the same text is compiled once per VM.
  def load(text) do
    key = {__MODULE__, :erlang.md5(text)}

    case :persistent_term.get(key, nil) do
      nil ->
        [{mod, _} | _] = Code.compile_string(text, "generated_contracts.ex")
        :persistent_term.put(key, mod)
        mod

      mod ->
        mod
    end
  end

  # --- differential check -------------------------------------------------------------------------

  # run: Contracts.replay_verdicts/3; mod: a loaded generated module. Every state pair of every
  # trace, every compiled clause: the Quint verdict (s3v recorded by the next observer state) against
  # the Elixir verdict (not in_ctx, or the predicate on the projected pair and the observer's
  # parameters). Also: the inCtx_ vals against in_ctx/3, and the replay's fidelity (the observer's
  # mapped variables and its recorded old values equal the trace's states; its action equals the trace's).
  def differential(run, mod) do
    t0 = System.monotonic_time(:microsecond)
    ctx = run.result.ctx
    params = ctx.map["params"] |> Map.keys() |> Enum.sort()
    vars = ctx |> mapped_vars() |> Enum.sort()
    clauses = mod.clauses()
    ids = mod.contexts() |> Map.keys() |> Enum.sort()
    obs = run.states |> Enum.map(&Itf.decode/1) |> List.to_tuple()

    src =
      run.steps
      |> Enum.map(&elem(&1, 0))
      |> Enum.uniq()
      |> Map.new(fn t -> {t, t |> File.read!() |> JSON.decode!() |> Map.fetch!("states") |> Enum.map(&src_state/1) |> List.to_tuple()} end)

    rows =
      for {{trace, i, call}, j} <- Enum.with_index(run.steps, 1), call != :reset do
        o = elem(obs, j)
        v = elem(obs, j + 1)["s3v"]
        sts = elem_src(src, trace)
        {before, after_} = {elem(sts, i - 1), elem(sts, i)}
        action = after_["actionTaken"]
        kase = o["lastCase"]
        p = Map.new(params, &{&1, o["p_" <> &1]})
        old = Projection.model_view(before)
        new = Projection.model_view(after_)
        where = %{trace: Path.basename(trace), state: i, action: action, case: kase}

        fid =
          (if o["lastAction"] != action, do: ["observer action #{o["lastAction"]}, trace action #{action}"], else: []) ++
            for(x <- vars, o[x] != after_[x], do: "observer #{x} #{inspect(o[x])}, trace #{inspect(after_[x])}") ++
            for(x <- vars, o["old_" <> x] != before[x], do: "observer old_#{x} #{inspect(o["old_" <> x])}, trace #{inspect(before[x])}")

        ctx_d =
          for id <- ids, (q = v["inCtx_" <> id]) != (e = mod.in_ctx(id, action, kase)),
              do: Map.merge(where, %{val: "inCtx_" <> id, quint: q, elixir: e, p: p})

        verdicts =
          for c <- clauses do
            gate = mod.in_ctx(c.context_id, action, kase)

            e =
              if gate do
                try do
                  mod.holds?(c.val, old, new, p)
                rescue
                  err -> {:raised, Exception.message(err)}
                end
              else
                true
              end

            Map.merge(where, %{val: c.val, gate: gate, quint: Map.get(v, c.val, :missing), elixir: e, p: p})
          end

        {Enum.map(fid, &Map.put(where, :fidelity, &1)), ctx_d, verdicts}
      end

    all = Enum.flat_map(rows, &elem(&1, 2))
    falses = fn side -> all |> Enum.filter(&(Map.fetch!(&1, side) == false)) |> Enum.map(&Map.take(&1, [:trace, :state, :val])) |> Enum.sort() end

    %{
      traces: src |> Map.keys() |> length(),
      pairs: length(rows),
      clauses: length(clauses),
      evaluations: length(all),
      in_context: Enum.count(all, & &1.gate),
      per_clause: for(c <- clauses, do: {c.val, Enum.count(all, &(&1.val == c.val and &1.gate))}),
      fidelity: Enum.flat_map(rows, &elem(&1, 0)),
      disagreements: Enum.flat_map(rows, &elem(&1, 1)) ++ Enum.filter(all, &(&1.quint != &1.elixir)),
      quint_false: falses.(:quint),
      elixir_false: falses.(:elixir),
      elixir_us: System.monotonic_time(:microsecond) - t0,
      quint_ms: run.ms
    }
  end

  defp elem_src(src, trace), do: Map.fetch!(src, trace)

  # A source trace state as the adapter sees it (Itf.load!/1: decoded, names without module prefix).
  defp src_state(raw), do: raw |> Map.delete("#meta") |> Map.new(fn {k, v} -> {k |> String.split("::") |> List.last(), Itf.decode(v)} end)

  def describe(d) do
    base = "#{d.trace} state #{d.state} (action #{d.action}, binding case #{inspect(d.case)})"

    cond do
      Map.has_key?(d, :fidelity) -> "replay not faithful: #{base}: #{d.fidelity}"
      true -> "back ends disagree: #{d.val} on #{base}, parameters #{inspect(d.p)}: Quint #{inspect(d.quint)}, Elixir #{inspect(d.elixir)}"
    end
  end

  def report_lines(rep) do
    [
      "traces #{rep.traces}, state pairs #{rep.pairs}, compiled clauses #{rep.clauses}, clause evaluations #{rep.evaluations} (#{rep.in_context} in their binding context)",
      "disagreements #{length(rep.disagreements)}, replay fidelity errors #{length(rep.fidelity)}",
      "clause failures: Quint #{length(rep.quint_false)}, Elixir #{length(rep.elixir_false)}" <>
        if(rep.quint_false == [], do: "", else: " (Quint: " <> Enum.map_join(rep.quint_false, "; ", &"#{&1.val} at #{&1.trace} state #{&1.state}") <> ")"),
      "in-context evaluations per clause: " <> Enum.map_join(rep.per_clause, ", ", fn {v, n} -> "#{v} #{n}" end),
      "time: quint replay #{rep.quint_ms} ms, Elixir evaluation and comparison #{div(rep.elixir_us, 1000)} ms"
    ] ++ Enum.map(Enum.take(rep.disagreements ++ rep.fidelity, 10), &describe/1)
  end
end

if System.get_env("CONTRACT_CHECK_LIB") != "1" do
  {opts, rest, _} =
    OptionParser.parse(System.argv(),
      strict: [mapping: :string, root: :string, allium: :string, traces: :string, mutant_traces: :string, mutant_instance: :string, mutate: :string]
    )

  alias ContractCheck.Contracts, as: C
  alias ContractCheck.ContractsElixir, as: E
  kw = Keyword.take(opts, [:root, :allium])

  fail = fn msgs ->
    Enum.each(msgs, &IO.puts(:stderr, "contract_check: " <> &1))
    System.halt(1)
  end

  mutate =
    case opts[:mutate] do
      nil -> []
      "lt_le" -> [{:op, "<", "<="}]
      "eq_ne" -> [{:op, "==", "!="}]
      "swap" -> [:swap_states]
      "const" -> [{:const, "MAX_ATTEMPTS", 3}]
      other -> fail.(["unknown --mutate #{other} (lt_le, eq_ne, swap, const)"])
    end

  case {rest, opts[:mapping]} do
    {["generate"], m} when is_binary(m) ->
      case E.generate(m, kw) do
        {:ok, _text, out} -> IO.puts(:stderr, "wrote #{out}")
        {:error, msgs} -> fail.(msgs)
      end

    {["differential"], m} when is_binary(m) ->
      root = Path.expand(opts[:root] || File.cwd!())
      if opts[:traces] == nil, do: fail.(["differential needs --traces DIR"])

      r =
        case C.compile(m, kw) do
          {:ok, r} -> r
          {:error, e} -> fail.(e)
        end

      mod =
        case E.render(r, mutate: mutate, module: if(mutate == [], do: nil, else: "ContractCheck.Generated.Mutated")) do
          {:ok, text} -> E.load(text)
          {:error, e} -> fail.(e)
        end

      sets =
        [{"traces", Path.wildcard(Path.join(Path.expand(opts[:traces], root), "*.itf.json")) |> Enum.sort(), nil}] ++
          if(opts[:mutant_traces],
            do: [{"mutant traces", Path.wildcard(Path.join(Path.expand(opts[:mutant_traces], root), "*.itf.json")) |> Enum.sort(), opts[:mutant_instance]}],
            else: [])

      bad =
        Enum.flat_map(sets, fn {label, paths, inst} ->
          if paths == [], do: fail.(["#{label}: no *.itf.json"])

          case C.replay_verdicts(m, paths, kw ++ [instance_module: inst]) do
            {:ok, run} ->
              rep = E.differential(run, mod)
              IO.puts("#{label}:")
              Enum.each(E.report_lines(rep), &IO.puts("  " <> &1))
              rep.disagreements ++ rep.fidelity

            {:error, e} ->
              fail.(e)
          end
        end)

      if bad != [], do: fail.(["#{length(bad)} disagreement(s) or fidelity error(s); first: " <> E.describe(hd(bad))])

    _ ->
      IO.puts(:stderr, "usage: elixir tools/contract_check/contracts_elixir.exs generate|differential --mapping MAP.json [--root DIR] [--traces DIR] [--mutant-traces DIR --mutant-instance MODULE] [--mutate lt_le|eq_ne|swap|const]")
      System.halt(2)
  end
end
