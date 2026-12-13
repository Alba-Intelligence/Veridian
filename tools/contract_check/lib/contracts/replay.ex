# S3a/S3b: replay of ITF traces through the wrapped actions (checked, or recording verdicts).
# Library module of tools/contract_check (split from contracts.exs); loaded by lib/load.exs.

defmodule ContractCheck.Contracts.Replay do
  @moduledoc false

  alias ContractCheck.Invariants, as: Inv
  import ContractCheck.Contracts.Compiler, only: [compile: 2]
  import ContractCheck.Contracts.Observer, only: [render: 2, render: 3, fired_name: 2]
  import ContractCheck.Contracts.Bindings, only: [cases: 2]
  import ContractCheck.Contracts.Check, only: [finish: 6, ghost: 2]

  # --- replay of ITF traces --------------------------------------------------------------------------

  # Replays the traces (in order) through the wrapped actions in one quint run.
  def replay(mapping_path, paths, opts \\ []) do
    with {:ok, r} <- compile(mapping_path, opts),
         {:ok, steps, states} <- replay_steps(r.ctx, paths),
         {:ok, text} <- render(r, steps) do
      ctx = r.ctx
      out = Path.join(Path.dirname(ctx.map["observer"]["out"]), ctx.map["observer"]["module"] <> "_replay.qnt")
      File.write!(Path.join(ctx.root, out), text)
      itf_dir = Path.join(System.tmp_dir!(), "contract_check_s3_itf_#{System.unique_integer([:positive])}")
      sim = %{runs: 1, steps: length(steps), seed: "1", itf_dir: itf_dir}
      invariants = ["bindingTotal" | for(c <- r.clauses, c.disposition == :compiled, do: c.val)]

      witnesses = ["replayDone" | for({a, _} <- Enum.sort(ctx.map["bindings"]), c <- cases(ctx, a), do: fired_name(a, c["case"]))]
      res = Inv.quint_run(ctx.root, out, invariants, witnesses, sim, ["--init", "replayInit", "--step", "replayStep"])
      File.rm(Path.join(ctx.root, out))
      base = "#{ctx.mapping}: replay of #{length(paths)} trace(s), #{states} states"

      where = fn last ->
        case ghost(last, "s3ri") do
          i when is_integer(i) and i > 0 ->
            {t, s, _} = Enum.at(steps, i - 1)
            "; state #{s} of #{Path.basename(t)}"

          _ ->
            ""
        end
      end

      case finish(res, r, base, opts, itf_dir, where) do
        {:ok, rep} ->
          case Map.get(rep.counts, "replayDone") do
            {1, _} -> {:ok, Map.put(rep, :states, states)}
            _ -> {:error, ["#{base}: the replay did not reach the end of the traces (a recorded action was not enabled)"]}
          end

        {:rejected, m, rep} -> {:rejected, m, Map.put(rep, :states, states)}
        e -> e
      end
    end
  end

  # S3b: replays the traces (in order) in one quint run with no invariant, recording the verdict of
  # every clause val at every state (render with verdicts). Opts: root, instance_module (replaces
  # the mapping's instance module, for the mutant traces), keep. Returns {:ok, %{result, steps,
  # states: [observer state] (decoded ITF, names without module prefix), source_states, ms}} or
  # {:error, [message]}. steps[j - 1] is the call that produced observer state j; observer state
  # j + 1 holds in s3v the verdicts of observer state j.
  def replay_verdicts(mapping_path, paths, opts \\ []) do
    with {:ok, r} <- compile(mapping_path, opts),
         r = override_instance(r, opts[:instance_module]),
         {:ok, steps0, states} <- replay_steps(r.ctx, paths),
         steps = steps0 ++ [{List.last(paths), 0, :reset}],
         {:ok, text} <- render(r, steps, true) do
      ctx = r.ctx
      out = Path.join(Path.dirname(ctx.map["observer"]["out"]), ctx.map["observer"]["module"] <> "_verdicts.qnt")
      File.mkdir_p!(Path.dirname(Path.join(ctx.root, out)))
      File.write!(Path.join(ctx.root, out), text)
      itf_dir = Path.join(System.tmp_dir!(), "contract_check_s3b_itf_#{System.unique_integer([:positive])}")
      sim = %{runs: 1, steps: length(steps), seed: "1", itf_dir: itf_dir}
      res = Inv.quint_run(ctx.root, out, [], ["replayDone"], sim, ["--init", "replayInit", "--step", "replayStep"])
      unless Keyword.get(opts, :keep, false), do: File.rm(Path.join(ctx.root, out))

      result =
        case res do
          {:ok, _, %{"replayDone" => {1, _}}, ms, itf} ->
            case ContractCheck.read_json(itf, "replay ITF") do
              {:ok, %{"states" => sts}} when length(sts) == length(steps) + 1 ->
                {:ok, %{result: r, steps: steps, states: Enum.map(sts, &short_names/1), source_states: states, ms: ms}}

              {:ok, %{"states" => sts}} ->
                {:error, ["#{ctx.mapping}: the verdict replay wrote #{length(sts)} states, expected #{length(steps) + 1}"]}

              {:error, e} ->
                {:error, List.wrap(e)}
            end

          {:ok, _, _, _, _} ->
            {:error, ["#{ctx.mapping}: the verdict replay did not reach the end of the traces (a recorded action was not enabled)"]}

          {:violation, f, _, _, _} ->
            {:error, ["#{ctx.mapping}: unexpected violation in a run with no invariants: #{Enum.join(f, ", ")}"]}

          {:error, e} ->
            {:error, e}
        end

      unless Keyword.get(opts, :keep, false), do: File.rm_rf!(itf_dir)
      result
    end
  end

  defp override_instance(r, nil), do: r
  defp override_instance(r, m), do: put_in(r, [:ctx, :map, "instance", "module"], m)

  defp short_names(st), do: st |> Map.delete("#meta") |> Map.new(fn {k, v} -> {k |> String.split("::") |> List.last(), v} end)

  # [{trace, state index, call | :reset}]
  defp replay_steps(ctx, paths) do
    entries = Map.new(ctx.step.entries, &{&1.name, &1})
    nondets = for l <- ctx.step.nondets, [_, n] <- [Regex.run(~r/^nondet\s+(\w+)/, l)], do: n

    res =
      Enum.reduce_while(Enum.with_index(paths), {[], 0}, fn {p, ti}, {acc, n} ->
        case ContractCheck.read_json(p, "trace #{p}") do
          {:ok, %{"states" => [_ | rest] = sts}} ->
            reset = if ti == 0, do: [], else: [{p, 0, :reset}]

            calls =
              rest
              |> Enum.with_index(1)
              |> Enum.map(fn {st, i} ->
                a = st["mbt::actionTaken"]
                picks = st["mbt::nondetPicks"] || %{}

                case entries[a] do
                  nil -> {:error, "#{p} state #{i}: action #{inspect(a)} is not called by the step"}
                  e ->
                    args =
                      Enum.map(e.args || [], fn x ->
                        if x in nondets do
                          case picks[x] do
                            %{"tag" => "Some", "value" => v} -> literal(v)
                            _ -> throw({:pick, "#{p} state #{i}: no pick for #{x}"})
                          end
                        else
                          x
                        end
                      end)

                    {p, i, "obs_#{a}" <> if(e.args == nil, do: "", else: "(" <> Enum.join(args, ", ") <> ")")}
                end
              end)

            case for({:error, m} <- calls, do: m) do
              [] -> {:cont, {acc ++ reset ++ calls, n + length(sts)}}
              m -> {:halt, {:error, m}}
            end

          {:ok, _} -> {:halt, {:error, ["trace #{p} has no states"]}}
          {:error, e} -> {:halt, {:error, e}}
        end
      end)

    case res do
      {:error, m} -> {:error, List.wrap(m)}
      {steps, n} -> {:ok, steps, n}
    end
  catch
    {:pick, m} -> {:error, [m]}
  end

  # ITF value => Quint literal.
  def literal(%{"#bigint" => s}), do: s
  def literal(%{"#tup" => l}), do: "(" <> Enum.map_join(l, ", ", &literal/1) <> ")"
  def literal(%{"#set" => l}), do: "Set(" <> Enum.map_join(l, ", ", &literal/1) <> ")"
  def literal(%{"#map" => l}), do: "Map(" <> Enum.map_join(l, ", ", fn [k, v] -> "#{literal(k)} -> #{literal(v)}" end) <> ")"
  def literal(%{"tag" => t, "value" => %{"#tup" => []}}), do: t
  def literal(%{"tag" => t, "value" => v}), do: "#{t}(#{literal(v)})"
  def literal(%{} = rec), do: "{ " <> Enum.map_join(Enum.sort(rec), ", ", fn {k, v} -> "#{k}: #{literal(v)}" end) <> " }"
  def literal(s) when is_binary(s), do: inspect(s)
  def literal(b) when is_boolean(b), do: "#{b}"
  def literal(n) when is_integer(n), do: "#{n}"
end
