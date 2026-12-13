# S3a: the generated observer (wrapped actions, ghosts, clause vals, witnesses, replay steps).
# Library module of tools/contract_check (split from contracts.exs); loaded by lib/load.exs.

defmodule ContractCheck.Contracts.Observer do
  @moduledoc false

  import ContractCheck.Contracts.Compiler, only: [compile: 2, guard_words: 1]
  import ContractCheck.Contracts.Bindings, only: [cases: 2]
  import ContractCheck.Contracts.ModelSource, only: [model_var_type: 2]

  # --- generated observer --------------------------------------------------------------------------

  def generate(mapping_path, opts \\ []) do
    with {:ok, r} <- compile(mapping_path, opts),
         {:ok, text} <- render(r, nil) do
      out = r.ctx.map["observer"]["out"]
      dest = Path.join(r.ctx.root, out)
      File.mkdir_p!(Path.dirname(dest))
      File.write!(dest, text)
      {:ok, text, out}
    end
  end

  defp old_vars(ctx) do
    for {_k, %{"var" => v}} <- Enum.sort(ctx.map["fields"] || %{}), uniq: true, do: v
  end

  defp wid(s), do: String.replace(s, ~r/[^A-Za-z0-9]+/, "_")
  def fired_name(a, c), do: "fired_#{a}__#{wid(c)}"

  # verdicts (S3b, replay only): a ghost s3v records, at every step, the values of bindingTotal, the
  # inCtx_ vals and every clause val in the state before the step (the state the previous step
  # produced); a reset (obsReset) records them for the last state of a trace. No invariant stops the
  # run, so every state pair of every trace gets a verdict per clause.
  def render(%{clauses: cl, contexts: cxs, ctx: ctx}, replay, verdicts \\ false) do
    map = ctx.map

    with {:ok, imports} <- wrap(ContractCheck.instance_imports(%{root: ctx.root, mapping: ctx.mapping, map: map})) do
      olds = old_vars(ctx)
      types = Map.new(olds, &{&1, model_var_type(ctx.own_src, &1)})
      params = Enum.sort(map["params"] || %{})

      bad =
        for({v, t} <- types, t == nil, do: "variable #{v} (mapped) is not declared in #{map["model"]}") ++
          for({v, t} <- types, t != nil, not String.contains?(t, "->"), do: "variable #{v}: #{t} is not a map; S3a records only map variables")

      if bad != [] do
        {:error, bad}
      else
        ghosts =
          ["  var observed: bool", "  var lastAction: str", "  var lastCase: str"] ++
            Enum.map(olds, &"  var old_#{&1}: #{types[&1]}") ++
            Enum.map(params, fn {p, d} -> "  var p_#{p}: #{d["type"]}" end) ++
            if(verdicts, do: ["  var s3v: str -> bool"], else: [])

        init_ps =
          ["observed' = false", "lastAction' = \"init\"", "lastCase' = \"init\""] ++
            Enum.map(olds, &"old_#{&1}' = Map()") ++ Enum.map(params, fn {p, d} -> "p_#{p}' = #{d["init"]}" end)

        reset =
          if verdicts,
            do: ["  // A reset between traces (and after the last): records the verdicts of the state before it.",
                 "  action obsReset = all { init, #{Enum.join(init_ps ++ ["s3v' = s3Verdicts"], ", ")} }", ""],
            else: []

        init_ps = if verdicts, do: init_ps ++ ["s3v' = Map()"], else: init_ps

        verdict_val =
          if verdicts do
            names = ["bindingTotal"] ++ Enum.map(cxs, fn {_, cx} -> "inCtx_#{cx.id}" end) ++ for(c <- cl, c.disposition == :compiled, do: c.val)
            ["", "  // Verdicts recorded by the next step (S3b differential check).",
             "  val s3Verdicts = Map(" <> Enum.map_join(names, ", ", &"\"#{&1}\" -> #{&1}") <> ")"]
          else
            []
          end

        wrappers = Enum.map(ctx.step.entries, &wrapper(&1, ctx, olds, params, verdicts))

        step =
          ["  action obsStep = {"] ++
            Enum.map(ctx.step.nondets, &"    #{&1}") ++
            ["    any {"] ++
            Enum.map(ctx.step.entries, fn e -> "      obs_#{e.name}#{if e.args, do: "(" <> Enum.join(e.args, ", ") <> ")", else: ""}," end) ++
            ["    }", "  }"]

        inctx =
          for {k, cx} <- cxs do
            members = Enum.map_join(cx.members, " or ", fn {a, c} -> "(lastAction == \"#{a}\" and lastCase == \"#{c}\")" end)
            "  // #{k}\n  val inCtx_#{cx.id} = observed and (#{members})"
          end

        vals =
          Enum.map(cl, fn c ->
            what = if c.kind == :requires, do: "requires #{c.index}", else: "ensures #{c.index}.#{c.stmt}"
            g = if c.guard, do: " [if #{c.guard}]", else: ""
            head = "  // #{c.context} | #{c.rule} #{what}: `#{c.text}`#{g}"
            cx = elem(List.keyfind(cxs, c.context, 0), 1)

            case c.disposition do
              :compiled -> head <> "\n  val #{c.val} = not(inCtx_#{cx.id}) or #{c.quint}"
              d -> head <> "\n  //   #{d}: " <> Enum.join(c.reasons, "; ")
            end
          end)

        compiled = for c <- cl, c.disposition == :compiled, do: c.val

        fired =
          for {a, _} <- Enum.sort(map["bindings"]), c <- cases(ctx, a),
              do: "  val #{fired_name(a, c["case"])} = observed and lastAction == \"#{a}\" and lastCase == \"#{c["case"]}\""

        module = if replay, do: map["observer"]["module"] <> "_replay", else: map["observer"]["module"]

        lines =
          [
            "// GENERATED FROM ALLIUM: do not edit",
            "// GENERATED from #{ctx.spec_rel} and #{ctx.mapping} by tools/contract_check (contracts.exs); do not edit.",
            "// Regenerate: elixir tools/contract_check/contracts.exs generate --mapping #{ctx.mapping}",
            "// Rule contracts (spike S3a, D-127 ladder step 3): imports #{map["instance"]["module"]} unchanged, wraps every",
            "// action of its step, records the old values of the mapped variables, the action, the binding case and",
            "// the rule parameters, and checks the requires (old state) and ensures (old and new states) of the bound rules.",
            "// Run: quint run <this file> --init obsInit --step obsStep --invariants contractHolds",
            "",
            "module #{module} {"
          ] ++
            imports ++
            [
              "",
              "  // A rule parameter before any bound action (D-121: a named none).",
              "  pure val S3_NO_PARAM = -1",
              ""
            ] ++
            if((map["defs"] || []) == [], do: [], else: ["  // Mapping definitions (trusted base, from #{ctx.mapping}):"] ++ Enum.map(map["defs"], &"  #{&1}") ++ [""]) ++
            ["  // Ghosts: the step's action and binding case, the old values of the mapped variables, the rule parameters."] ++
            ghosts ++
            ["", "  action obsInit = all { init, #{Enum.join(init_ps, ", ")} }", ""] ++
            reset ++
            wrappers ++ step ++ ["", "  // Binding contexts: the rule or rule sequence an action implements in a case."] ++
            inctx ++ ["", "  // Clauses: requires over the old state; ensures: new == f(old), guards over the #{guard_words(ctx)}."] ++
            vals ++ verdict_val ++
            [
              "",
              "  // Every bound action took a case.",
              "  val bindingTotal = not(observed) or lastCase != \"unmatched\"",
              "  val contractHolds = and {",
              "    bindingTotal,"
            ] ++
            Enum.map(compiled, &"    #{&1},") ++
            ["  }", "", "  // Witnesses: a binding case was taken."] ++
            fired ++ replay_lines(replay, verdicts) ++ ["}", ""]

        {:ok, Enum.join(lines, "\n")}
      end
    end
  end

  defp wrap({:error, m}) when is_binary(m), do: {:error, [m]}
  defp wrap(x), do: x

  defp wrapper(e, ctx, olds, params, verdicts) do
    a = e.name
    d = ctx.actions[a]
    b = (ctx.map["bindings"] || %{})[a]
    sig = if d.params in [nil, ""], do: "", else: "(#{d.params}): bool"
    call = if e.args == nil, do: a, else: "#{a}(#{Enum.join(d.names, ", ")})"

    {lets, case_expr, cs} =
      if b do
        cs = cases(ctx, a)
        lets = for {n, x} <- Enum.sort(b["let"] || %{}), do: "    val #{n} = #{x}"
        ce = Enum.reduce(Enum.reverse(cs), "\"unmatched\"", fn c, acc -> "if (#{c["guard"]}) \"#{c["case"]}\" else #{acc}" end)
        {lets, ce, cs}
      else
        {[], "\"unbound\"", []}
      end

    pset =
      Enum.map(params, fn {p, _} ->
        bound = for c <- cs, Map.has_key?(c["args"] || %{}, p), do: c
        v = Enum.reduce(Enum.reverse(bound), "p_#{p}", fn c, acc -> "if (s3case == \"#{c["case"]}\") #{c["args"][p]} else #{acc}" end)
        "p_#{p}' = #{v}"
      end)

    assigns =
      ["observed' = true", "lastAction' = \"#{a}\"", "lastCase' = s3case"] ++ Enum.map(olds, &"old_#{&1}' = #{&1}") ++ pset ++
        if(verdicts, do: ["s3v' = s3Verdicts"], else: [])

    head = if b, do: "  // #{a}: " <> Enum.map_join(cs, "; ", &"#{&1["case"]} -> #{Enum.join(&1["rules"] || [], " then ")}#{if (&1["rules"] || []) == [], do: "no rule (" <> &1["reason"] <> ")", else: ""}"), else: "  // #{a}: no binding (no rule of #{ctx.spec_rel} is bound to it)"

    Enum.join(
      [head, "  action obs_#{a}#{sig} = {"] ++
        lets ++
        ["    val s3case = #{case_expr}", "    all {", "      #{call},"] ++
        Enum.map(assigns, &"      #{&1},") ++ ["    }", "  }", ""],
      "\n"
    )
  end

  defp replay_lines(nil, _), do: []

  defp replay_lines(steps, verdicts) do
    branches =
      steps
      |> Enum.with_index()
      |> Enum.map(fn {{_, _, call}, i} ->
        c = if call == :reset, do: (if verdicts, do: "obsReset", else: "obsInit"), else: call
        "      all { s3ri == #{i}, #{c}, s3ri' = #{i + 1} },"
      end)

    ["", "  // Replay of ITF traces (contracts.exs replay): step i of the concatenated traces.", "  var s3ri: int",
     "  action replayInit = all { obsInit, s3ri' = 0 }", "  action replayStep = {", "    any {"] ++
      branches ++ ["    }", "  }", "  val replayDone = s3ri == #{length(steps)}"]
  end
end
