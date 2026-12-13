# S4: one disposition per invariant (compiled, vacuous, skipped, waived, unsupported), the model's
# spec tags and the coverage report.
# Library module of tools/contract_check (split from invariants.exs); loaded by lib/load.exs.

defmodule ContractCheck.Invariants.Dispositions do
  @moduledoc false

  import ContractCheck.Invariants.Loader, only: [load: 2, clause: 1]
  import ContractCheck.Invariants.Compiler, only: [c: 3]
  import ContractCheck.Invariants.Emitter, only: [emit: 1, simp: 1]

  # --- compile: one disposition per invariant ---------------------------------------------------

  # Returns {:ok, result} or {:error, [message]}. result: %{invariants: [...], ctx}
  def compile(mapping_path, opts \\ []) do
    with {:ok, ctx} <- load(mapping_path, opts) do
      tags = model_tags(ctx.model_src)
      base = Path.basename(ctx.spec_rel, ".allium")

      {invs, errs} =
        Enum.map_reduce(ctx.spec.invariants, [], fn i, errs ->
          {d, e} = dispose(i, ctx, tags, base)
          {d, errs ++ e}
        end)

      case errs do
        [] -> {:ok, %{invariants: invs, ctx: ctx}}
        _ -> {:error, errs}
      end
    end
  end

  defp dispose(i, ctx, tags, base) do
    Process.put(:s4_nodes, [])
    res = c(i.body, %{}, ctx)
    nodes = Process.get(:s4_nodes)

    hand = for {val, ts} <- tags, "#{base}##{i.name}" in ts, do: val
    spec_tags =
      for([_, rest] <- Regex.scan(~r/--\s*model:([^\n]*)/, i.text), [_, m, v] <- Regex.scan(~r/\b(\w+)\.(\w+)/, rest),
          m == ctx.model_module, do: v)
      |> Enum.uniq()

    tag_errs =
      cond do
        Enum.sort(hand) != Enum.sort(spec_tags) ->
          ["#{i.name}: tags disagree: the spec names #{ctx.model_module} vals [#{Enum.join(spec_tags, ", ")}], the model tags [#{Enum.join(hand, ", ")}] with #{base}##{i.name}"]

        length(hand) > 1 ->
          ["#{i.name}: tagged by more than one val of #{ctx.model_module} (#{Enum.join(hand, ", ")}); S4 compares with one"]

        true ->
          []
      end

    tagged = List.first(hand)
    cl = clause(i.text |> String.replace(~r/^invariant\s+\w+\s*\{/, "") |> String.replace(~r/\}\s*$/, ""))

    d = %{
      name: i.name,
      clause: cl,
      tagged: tagged,
      nodes: length(nodes),
      nodes_fragment: Enum.count(nodes, fn {_, f, _} -> f end),
      nodes_compiled: Enum.count(nodes, fn {_, _, ok} -> ok end),
      quint: nil,
      reasons: []
    }

    waiver = (ctx.map["waivers"] || %{})[i.name]
    vac = (ctx.map["vacuous"] || %{})[i.name]

    {d, errs} =
      case res do
        {:no, issues, _} ->
          issues = Enum.uniq(issues)
          unbound = for {:unbound, m} <- issues, do: "#{i.name}: #{m}"
          unsupported = for {:unsupported, m} <- issues, do: m
          reasons = Enum.map(issues, &reason/1)

          cond do
            unbound != [] -> {d, unbound}
            waiver -> {%{d | reasons: ["waived: #{waiver}" | reasons]} |> Map.put(:disposition, :waived), []}
            unsupported != [] ->
              {Map.put(%{d | reasons: reasons}, :disposition, :unsupported),
               Enum.map(unsupported, &"#{i.name}: unsupported (outside the compiled fragment): #{&1}; clause: `#{cl}`")}
            true -> {Map.put(%{d | reasons: reasons}, :disposition, :skipped), []}
          end

        {:ok, ir, _} ->
          q = emit(ir)
          d = %{d | quint: q}

          cond do
            waiver ->
              {d, ["#{i.name}: waived (#{waiver}), but it compiles to `#{q}`: remove the waiver"]}

            simp(ir) == {:bool, true} and vac ->
              {Map.put(%{d | reasons: [
                 "the compiled val simplifies to true after the mapping: no state of #{ctx.model_module} can violate it",
                 "waived: #{vac["reason"]}",
                 "abstraction it would need: #{vac["abstraction"] || "not stated"}"
               ]}, :disposition, :vacuous), []}

            simp(ir) == {:bool, true} ->
              {d, ["#{i.name}: vacuous on #{ctx.model_module}: the compiled val `#{q}` simplifies to true after the mapping, so no state of the model can violate it; the mapping declares no vacuity waiver for it; a vacuous invariant is never accepted as a pass (DP6)"]}

            vac ->
              {d, ["#{i.name}: the mapping declares it vacuous, but `#{q}` does not simplify to true: remove the vacuity entry"]}

            true ->
              {Map.put(d, :disposition, :compiled), []}
          end
      end

    {d, tag_errs ++ errs}
  end

  defp reason({:dropped, k, r}), do: "#{k} dropped: #{r} (DP3)"
  defp reason({:blackbox, n}), do: "black box #{n} (DP4: not compiled)"
  defp reason({:time}), do: "reads now (DP4: no model holds time)"
  defp reason({:unsupported, m}), do: "unsupported: #{m}"
  defp reason({:unbound, m}), do: m

  # val name => [spec tags] from `// spec:` comment lines directly above a val.
  def model_tags(src) do
    {acc, _} =
      src
      |> String.split("\n")
      |> Enum.reduce({%{}, []}, fn line, {acc, pending} ->
        t = String.trim(line)

        cond do
          String.starts_with?(t, "// spec:") ->
            tags = t |> String.replace_prefix("// spec:", "") |> String.split(",") |> Enum.map(&String.trim/1)
            {acc, pending ++ tags}

          String.starts_with?(t, "//") ->
            {acc, pending}

          true ->
            case Regex.run(~r/^(?:pure\s+)?val\s+(\w+)/, t) do
              [_, name] when pending != [] -> {Map.put(acc, name, pending), []}
              _ -> {acc, []}
            end
        end
      end)

    acc
  end

  # --- coverage ----------------------------------------------------------------------------------

  def coverage_lines(%{invariants: invs, ctx: ctx}) do
    m = ctx.model_module

    per =
      Enum.map(invs, fn i ->
        tag = if i.tagged, do: "; tagged #{m}.#{i.tagged}", else: "; untagged"

        case i.disposition do
          :compiled -> "#{i.name}: compiled#{tag}; val #{i.name} = #{i.quint}"
          :vacuous -> "#{i.name}: VACUOUS on #{m} (waived, not a pass)#{tag}; #{Enum.join(i.reasons, "; ")}; literal translation #{i.quint}"
          :skipped -> "#{i.name}: skipped#{tag}; #{Enum.join(i.reasons, "; ")}"
          :waived -> "#{i.name}: waived#{tag}; #{Enum.join(i.reasons, "; ")}"
          :unsupported -> "#{i.name}: UNSUPPORTED#{tag}; #{Enum.join(i.reasons, "; ")}"
        end
      end)

    count = fn d -> Enum.count(invs, &(&1.disposition == d)) end
    tagged = for i <- invs, i.tagged, do: "#{i.name} -> #{m}.#{i.tagged}"
    n = Enum.sum(Enum.map(invs, & &1.nodes))
    f = Enum.sum(Enum.map(invs, & &1.nodes_fragment))
    k = Enum.sum(Enum.map(invs, & &1.nodes_compiled))

    per ++
      [
        "#{length(invs)} invariants: #{count.(:compiled)} compiled, #{count.(:vacuous)} vacuous (waived), #{count.(:skipped)} skipped, #{count.(:waived)} waived, #{count.(:unsupported)} unsupported",
        "tagged in #{m}: #{length(tagged)} (#{Enum.join(tagged, ", ")})",
        "sub-expressions (nodes the compiler visits): #{n}; in the fragment: #{f}; compiled through the mapping: #{k}",
        "per invariant (nodes / in fragment / compiled): " <>
          Enum.map_join(invs, ", ", &"#{&1.name} #{&1.nodes}/#{&1.nodes_fragment}/#{&1.nodes_compiled}")
      ]
  end
end
