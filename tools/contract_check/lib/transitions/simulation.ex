# S2: quint simulation of the observer and edge coverage over several mappings.
# Library module of tools/contract_check (split from contract_check.exs); loaded by lib/load.exs.

defmodule ContractCheck.Transitions.Simulation do
  @moduledoc false

  import ContractCheck.Transitions.Mapping, only: [load: 2]
  import ContractCheck.Transitions.Observer, only: [render: 1, witness: 3]
  import ContractCheck.Transitions.TraceCheck, only: [check_loaded: 2, edge_name: 3]

  # --- simulation -----------------------------------------------------------------------------------

  # Returns {:ok, report}, {:rejected, [message], report} or {:error, [message]}.
  # report: %{edges: %{"E.f: a -> b" => traces that reached it}, runs, steps, seed, ms, model}
  def simulate(mapping_path, opts \\ []) do
    with {:ok, ctx} <- load(mapping_path, opts),
         {:ok, text} <- render(ctx) do
      out = ctx.map["observer"]["out"]
      dest = Path.join(ctx.root, out)
      File.mkdir_p!(Path.dirname(dest))
      File.write!(dest, text)
      run_quint(ctx, out, opts)
    end
  end

  defp run_quint(ctx, out, opts) do
    runs = Keyword.get(opts, :runs, 2000)
    steps = Keyword.get(opts, :steps, 60)
    # Always pass a seed: with --out-itf, quint does not print the one it picked.
    seed = Keyword.get(opts, :seed) || "0x" <> Integer.to_string(:rand.uniform(0xFFFFFFFFFFFF), 16)
    tmp = Path.join(System.tmp_dir!(), "contract_check_itf_#{System.unique_integer([:positive])}")
    File.mkdir_p!(tmp)
    itf_path = Path.join(tmp, "counterexample.itf.json")

    witnesses = for s <- ctx.statuses, {a, b} <- s.edges, do: {edge_name(s.key, a, b), "reached_" <> witness(s.entity, a, b)}

    args =
      ["run", out, "--init", "obsInit", "--step", "obsStep",
       "--invariants", "transitionsAllowed", "terminalStays",
       "--witnesses"] ++ Enum.map(witnesses, &elem(&1, 1)) ++
        ["--max-samples", "#{runs}", "--max-steps", "#{steps}", "--mbt", "--out-itf", itf_path, "--seed", "#{seed}"]

    t0 = System.monotonic_time(:millisecond)
    {output, code} = System.cmd("quint", args, cd: ctx.root, stderr_to_stdout: true)
    ms = System.monotonic_time(:millisecond) - t0
    used_seed = seed

    base = %{model: ctx.name, runs: runs, steps: steps, seed: used_seed, ms: ms, edges: %{}}

    cond do
      code == 0 and output =~ "[ok]" ->
        counts =
          for {edge, w} <- witnesses, into: %{} do
            case Regex.run(~r/#{w} was witnessed in (\d+) trace/, output) do
              [_, n] -> {edge, String.to_integer(n)}
              _ -> {edge, :missing}
            end
          end

        missing = for {e, :missing} <- counts, do: e

        if missing == [],
          do: {:ok, %{base | edges: counts}},
          else: {:error, ["quint printed no witness count for #{Enum.join(missing, ", ")}"]}

      code == 1 and output =~ "[violation]" ->
        case File.exists?(itf_path) && check_loaded(ctx, [itf_path]) do
          {:rejected, msgs, _} ->
            {:rejected,
             Enum.map(msgs, &"#{ctx.name}: #{&1}") ++
               ["#{ctx.name}: quint run found the violation (seed #{used_seed}, #{ms} ms); counterexample #{itf_path}"],
             base}

          _ ->
            {:error, ["#{ctx.name}: quint reported a violation that the trace checker does not explain:\n" <> tail(output)]}
        end

      true ->
        {:error, ["#{ctx.name}: quint run failed (exit #{code}):\n" <> tail(output)]}
    end
  end

  defp tail(s), do: s |> String.split("\n") |> Enum.take(-25) |> Enum.join("\n")

  # --- coverage -------------------------------------------------------------------------------------

  # Simulates every mapping (all must name the same spec). Returns {:ok, lines},
  # {:rejected, [message], lines} or {:error, [message]}.
  def coverage(mappings, opts \\ []) do
    loaded = Enum.map(mappings, &load(&1, opts))

    case for({:error, e} <- loaded, do: e) |> List.flatten() do
      [] ->
        ctxs = for {:ok, c} <- loaded, do: c

        case ctxs |> Enum.map(& &1.spec) |> Enum.uniq() do
          [_spec] -> coverage_runs(ctxs, mappings, opts)
          specs -> {:error, ["the mappings name different specs: #{Enum.join(specs, ", ")}"]}
        end

      errs ->
        {:error, errs}
    end
  end

  defp coverage_runs(ctxs, mappings, opts) do
    results = Enum.map(mappings, &simulate(&1, opts))

    case Enum.find(results, &(elem(&1, 0) != :ok)) do
      nil ->
        reports = for {:ok, r} <- results, do: r
        coverage_report(hd(ctxs), ctxs, reports)

      other ->
        other
    end
  end

  defp coverage_report(first, ctxs, reports) do
    names = Enum.map(reports, & &1.model)

    reasons =
      for c <- ctxs, {k, r} <- c.map["edges_not_reached"] || %{}, reduce: %{} do
        acc -> Map.update(acc, k, ["#{c.name}: #{r}"], &(&1 ++ ["#{c.name}: #{r}"]))
      end

    edges =
      for {g, gr} <- Enum.sort(first.graphs), {a, b} <- gr.edges, do: edge_name(g, a, b)

    rows =
      for e <- edges do
        per = Enum.map(reports, fn r -> {r.model, Map.get(r.edges, e)} end)
        total = per |> Enum.map(fn {_, n} -> n || 0 end) |> Enum.sum()
        {e, per, total}
      end

    lines =
      Enum.map(rows, fn {e, per, total} ->
        detail = Enum.map_join(per, ", ", fn {m, n} -> "#{m} #{if n == nil, do: "not observed", else: n}" end)
        status = if total > 0, do: "reached", else: "NOT REACHED"
        "#{e}: #{status} (traces: #{detail})"
      end) ++
        Enum.flat_map(reports, fn r ->
          [
            "#{r.model}: #{r.runs} runs of up to #{r.steps} steps, seed #{r.seed}, #{r.ms} ms"
          ]
        end) ++
        Enum.flat_map(reasons, fn {k, rs} -> Enum.map(rs, &"declared not reached, #{k}: #{&1}") end)

    reached = Enum.count(rows, fn {_, _, t} -> t > 0 end)
    lines = lines ++ ["#{reached} of #{length(rows)} edges reached by at least one model (#{Enum.join(names, ", ")})"]

    missing =
      for {e, _, 0} <- rows, not Map.has_key?(reasons, e),
          do: "#{e} is not reached by any model (#{Enum.join(names, ", ")}) and no reason is declared"

    if missing == [], do: {:ok, lines}, else: {:rejected, missing, lines}
  end
end
