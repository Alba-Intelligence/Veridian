# S4 check: quint runs of the generated module, equivalence with the hand-written vals, and the
# planted mutant per compiled invariant.
# Library module of tools/contract_check (split from invariants.exs); loaded by lib/load.exs.

defmodule ContractCheck.Invariants.Check do
  @moduledoc false

  import ContractCheck.Invariants.Dispositions, only: [compile: 2, coverage_lines: 1]
  import ContractCheck.Invariants.Observer, only: [render: 1]
  import ContractCheck.QuintRun, only: [quint_run: 5]

  # --- check: quint runs -------------------------------------------------------------------------

  # Returns {:ok, report}, {:rejected, [message], report} or {:error, [message]}.
  # report: %{results: %{name => %{violated, violated_hand}}, mutants: %{...}, lines, runs, steps, seed}
  def check(mapping_path, opts \\ []) do
    with {:ok, r} <- compile(mapping_path, opts),
         :ok <- mutants_declared(r),
         {:ok, text} <- render(r) do
      ctx = r.ctx
      out = ctx.map["observer"]["out"]
      File.mkdir_p!(Path.dirname(Path.join(ctx.root, out)))
      File.write!(Path.join(ctx.root, out), text)

      runs = Keyword.get(opts, :runs, 2000)
      steps = Keyword.get(opts, :steps, 60)
      seed = Keyword.get(opts, :seed) || "0x" <> Integer.to_string(:rand.uniform(0xFFFFFFFFFFFF), 16)
      sim = %{runs: runs, steps: steps, seed: seed}

      compiled = Enum.filter(r.invariants, &(&1.disposition == :compiled))
      emitted = Enum.filter(r.invariants, &(&1.disposition in [:compiled, :vacuous]))
      invariants = Enum.flat_map(compiled, fn i -> if i.tagged, do: ["noCompiledOnlyFailure_" <> i.name, "noHandOnlyFailure_" <> i.name], else: [i.name] end)
      witnesses = Enum.flat_map(emitted, fn i -> ["violated_" <> i.name] ++ if(i.tagged, do: ["violatedHand_" <> i.name], else: []) end)

      case quint_run(ctx.root, out, invariants, witnesses, sim) do
        {:error, e} ->
          {:error, e}

        {status, failed, counts, ms, itf} ->
          results = results(emitted, counts)
          base = "#{runs} runs of up to #{steps} steps, seed #{seed}, #{ms} ms"
          msgs = violation_msgs(failed, compiled, ctx, base, itf) ++ (if status == :ok, do: violated_msgs(compiled, results, ctx), else: [])

          {mutants, mmsgs} = if msgs == [], do: run_mutants(compiled, ctx, out, text, invariants, witnesses, sim), else: {%{}, []}
          msgs = msgs ++ mmsgs

          lines =
            coverage_lines(r) ++
              ["#{ctx.model_module} (#{ctx.map["instance"]["module"]}): #{base}"] ++
              Enum.map(emitted, fn i ->
                x = results[i.name]
                hand = if i.tagged, do: "; hand-written #{i.tagged} violated in #{x.violated_hand}", else: ""
                "#{i.name}: compiled val violated in #{x.violated} of #{x.explored} traces#{hand}"
              end) ++
              Enum.map(mutants, fn {n, x} ->
                "#{n}: planted mutant (#{x.reason}): compiled val violated in #{x.violated} of #{x.explored} traces; hand-written violated in #{inspect(x.violated_hand)}; agreement held; #{x.ms} ms"
              end)

          rep = %{results: results, mutants: mutants, lines: lines, runs: runs, steps: steps, seed: seed, ms: ms}
          if msgs == [], do: {:ok, rep}, else: {:rejected, msgs, rep}
      end
    end
  end

  defp mutants_declared(r) do
    errs =
      for i <- r.invariants, i.disposition == :compiled, not Map.has_key?(r.ctx.map["mutants"] || %{}, i.name),
          do: "#{i.name}: compiled but the mapping plants no mutant for it: vacuity not excluded"

    if errs == [], do: :ok, else: {:error, errs}
  end

  defp results(emitted, counts) do
    for i <- emitted, into: %{} do
      {v, explored} = Map.get(counts, "violated_" <> i.name, {0, 0})
      vh = if i.tagged, do: elem(Map.get(counts, "violatedHand_" <> i.name, {0, 0}), 0), else: nil
      {i.name, %{violated: v, violated_hand: vh, explored: explored}}
    end
  end

  defp violation_msgs(failed, compiled, ctx, base, itf) do
    m = ctx.model_module

    Enum.flat_map(failed, fn f ->
      i = Enum.find(compiled, &(f in ["noCompiledOnlyFailure_" <> &1.name, "noHandOnlyFailure_" <> &1.name, &1.name]))

      cond do
        i == nil -> ["quint reports #{f} violated (#{base}); counterexample #{itf}"]
        f == "noCompiledOnlyFailure_" <> i.name ->
          ["#{i.name}: the compiled val is violated in a state where the hand-written #{m}.#{i.tagged} holds: they disagree (#{base}); counterexample #{itf}"]
        f == "noHandOnlyFailure_" <> i.name ->
          ["#{i.name}: the hand-written #{m}.#{i.tagged} is violated in a state where the compiled val holds: they disagree (#{base}); counterexample #{itf}"]
        true -> ["#{i.name}: violated (#{base}); counterexample #{itf}"]
      end
    end)
  end

  defp violated_msgs(compiled, results, ctx) do
    for i <- compiled, results[i.name].violated > 0 do
      x = results[i.name]

      if i.tagged,
        do: "#{i.name}: violated in #{x.violated} of #{x.explored} traces; the hand-written #{ctx.model_module}.#{i.tagged} is violated in #{x.violated_hand}; they agree on every state (noCompiledOnlyFailure_#{i.name} and noHandOnlyFailure_#{i.name} hold)",
        else: "#{i.name}: violated in #{x.violated} of #{x.explored} traces"
    end
  end

  # Per compiled invariant: a copy of the tree with the mapping's mutation planted; the compiled val
  # must be violated and must still agree with the hand-written one.
  defp run_mutants(compiled, ctx, out, text, invariants, witnesses, sim) do
    Enum.reduce(compiled, {%{}, []}, fn i, {acc, msgs} ->
      mu = ctx.map["mutants"][i.name]
      tmp = Path.join(System.tmp_dir!(), "contract_check_s4_mutant_#{System.unique_integer([:positive])}")
      File.mkdir_p!(tmp)
      tops = [mu["file"], out, ctx.map["instance"]["file"], ctx.map["model"]] |> Enum.map(&hd(Path.split(&1))) |> Enum.uniq()
      for t <- tops, do: File.cp_r!(Path.join(ctx.root, t), Path.join(tmp, t))
      File.write!(Path.join(tmp, out), text)
      file = Path.join(tmp, mu["file"])
      src = File.read!(file)
      edits = mu["edits"] || []

      bad =
        for e <- edits, (n = length(String.split(src, e["find"] || "\u0000")) - 1) != 1,
            do: "#{i.name}: mutant find text #{inspect(e["find"])} occurs #{n} times in #{mu["file"]} (must be exactly once)"

      bad = if edits == [], do: ["#{i.name}: the mutant has no edits"], else: bad

      case bad do
        [] ->
          File.write!(file, Enum.reduce(edits, src, &String.replace(&2, &1["find"], &1["replace"] || "")))

          case quint_run(tmp, out, invariants, witnesses, sim) do
            {:error, e} ->
              {acc, msgs ++ Enum.map(e, &"#{i.name} mutant: #{&1}")}

            {status, failed, counts, ms, itf} ->
              x = results([i], counts)[i.name]
              entry = Map.merge(x, %{reason: mu["reason"], ms: ms})
              base = "mutant #{mu["reason"]}, seed #{sim.seed}"

              m =
                cond do
                  status != :ok -> violation_msgs(failed, [i], ctx, base, itf)
                  x.violated == 0 -> ["#{i.name}: the planted mutant (#{mu["reason"]}) does not violate it in #{x.explored} traces: vacuity not excluded"]
                  true -> []
                end

              {Map.put(acc, i.name, entry), msgs ++ m}
          end

        _ ->
          {acc, msgs ++ bad}
      end
    end)
  end
end
