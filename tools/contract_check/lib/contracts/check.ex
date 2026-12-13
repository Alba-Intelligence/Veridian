# S3a check: simulation of the observer and the violation messages (rule, clause, action, case).
# Library module of tools/contract_check (split from contracts.exs); loaded by lib/load.exs.

defmodule ContractCheck.Contracts.Check do
  @moduledoc false

  alias ContractCheck.Invariants, as: Inv
  import ContractCheck.Contracts.Compiler, only: [compile: 2]
  import ContractCheck.Contracts.Observer, only: [render: 2, fired_name: 2]
  import ContractCheck.Contracts.Bindings, only: [cases: 2]

  # --- check: simulation ---------------------------------------------------------------------------

  # Returns {:ok, rep}, {:rejected, [message], rep} or {:error, [message]}.
  def check(mapping_path, opts \\ []) do
    with {:ok, r} <- compile(mapping_path, opts),
         {:ok, text} <- render(r, nil) do
      ctx = r.ctx
      out = ctx.map["observer"]["out"]
      File.mkdir_p!(Path.dirname(Path.join(ctx.root, out)))
      File.write!(Path.join(ctx.root, out), text)

      runs = Keyword.get(opts, :runs, 2000)
      steps = Keyword.get(opts, :steps, 60)
      seed = Keyword.get(opts, :seed) || "0x" <> Integer.to_string(:rand.uniform(0xFFFFFFFFFFFF), 16)
      itf_dir = Path.join(System.tmp_dir!(), "contract_check_s3_itf_#{System.unique_integer([:positive])}")
      sim = %{runs: runs, steps: steps, seed: seed, itf_dir: itf_dir}

      witnesses = for {a, _} <- Enum.sort(ctx.map["bindings"]), c <- cases(ctx, a), do: fired_name(a, c["case"])
      invariants = ["bindingTotal" | for(c <- r.clauses, c.disposition == :compiled, do: c.val)]

      res = Inv.quint_run(ctx.root, out, invariants, witnesses, sim, ["--init", "obsInit", "--step", "obsStep"])
      base = "#{ctx.mapping}: #{runs} runs of up to #{steps} steps, seed #{seed}"
      finish(res, r, base, opts, itf_dir, fn _state -> "" end)
    end
  end

  def finish(res, r, base, opts, itf_dir, where) do
    ctx = r.ctx

    out =
      case res do
        {:error, e} ->
          {:error, e}

        {status, failed, counts, ms, itf} ->
          fired =
            for {a, _} <- Enum.sort(ctx.map["bindings"]), c <- cases(ctx, a), into: %{} do
              {"#{a}: #{c["case"]}", elem(Map.get(counts, fired_name(a, c["case"]), {0, 0}), 0)}
            end

          fired_actions =
            Enum.reduce(fired, %{}, fn {k, n}, acc -> Map.update(acc, k |> String.split(":") |> hd(), n, &(&1 + n)) end)

          explored = counts |> Map.values() |> Enum.map(&elem(&1, 1)) |> Enum.max(fn -> 0 end)

          rep = %{fired: fired, fired_actions: fired_actions, ms: ms, explored: explored, counts: counts,
                  lines: Enum.map(Enum.sort(fired), fn {k, n} -> "fired #{k}: in #{n} of #{explored} traces" end) ++ ["#{base}, #{ms} ms"]}

          case status do
            :ok -> {:ok, rep}
            :violation -> {:rejected, violation_msgs(failed, r, itf, base, ms, where), rep}
          end
      end

    unless Keyword.get(opts, :keep, false), do: File.rm_rf!(itf_dir)
    out
  end

  defp violation_msgs(failed, r, itf, base, ms, where) do
    last = last_state(itf)
    action = ghost(last, "lastAction")
    kase = ghost(last, "lastCase")
    w = where.(last)

    Enum.map(failed, fn f ->
      case Enum.find(r.clauses, &(&1.val == f)) do
        nil when f == "bindingTotal" ->
          "binding not total: action #{action} took no case (no case guard holds)#{w}; #{base}, #{ms} ms"

        nil ->
          "quint reports #{f} violated#{w}; #{base}"

        c ->
          what = if c.kind == :requires, do: "requires `#{c.text}`", else: "ensures `#{c.text}`" <> if(c.guard, do: " [if #{c.guard}]", else: "")
          "contract violated: rule #{c.rule}, #{what}, action #{action} (binding case #{kase}; context #{c.context}); compiled #{c.val} = #{c.quint}#{w}; #{base}, #{ms} ms"
      end
    end)
  end

  defp last_state(itf) do
    case File.exists?(itf) && ContractCheck.read_json(itf, "counterexample") do
      {:ok, %{"states" => s}} when is_list(s) and s != [] -> List.last(s)
      _ -> %{}
    end
  end

  def ghost(state, name) do
    case Enum.find(state, fn {k, _} -> k == name or String.ends_with?(k, "::" <> name) end) do
      {_, %{"#bigint" => v}} -> String.to_integer(v)
      {_, v} -> v
      nil -> "?"
    end
  end
end
