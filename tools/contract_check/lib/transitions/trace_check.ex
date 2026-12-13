# S2: the ITF trace checker (each state pair against the transition graphs).
# Library module of tools/contract_check (split from contract_check.exs); loaded by lib/load.exs.

defmodule ContractCheck.Transitions.TraceCheck do
  @moduledoc false

  import ContractCheck.Transitions.Mapping, only: [load: 2]
  import ContractCheck.Inputs, only: [read_json: 2]

  # --- ITF trace checker --------------------------------------------------------------------------

  # Returns {:ok, report}, {:rejected, [message], report} or {:error, [message]}.
  def check_traces(mapping_path, paths, opts \\ []) do
    with {:ok, ctx} <- load(mapping_path, opts) do
      check_loaded(ctx, paths)
    end
  end

  def check_loaded(ctx, paths) do
    init = %{states: 0, traces: 0, edges: empty_edges(ctx), creations: 0}

    {report, msgs, errs} =
      Enum.reduce(paths, {init, [], []}, fn path, {rep, msgs, errs} ->
        case read_json(path, "trace #{path}") do
          {:ok, %{"states" => states}} when is_list(states) ->
            {rep2, m2, e2} = check_trace(ctx, Path.basename(path), states)
            {%{merge(rep, rep2) | traces: rep.traces + 1}, msgs ++ m2, errs ++ e2}

          {:ok, _} ->
            {rep, msgs, errs ++ ["trace #{path} has no states"]}

          {:error, e} ->
            {rep, msgs, errs ++ e}
        end
      end)

    cond do
      errs != [] -> {:error, errs}
      msgs != [] -> {:rejected, msgs, report}
      true -> {:ok, report}
    end
  end

  defp merge(a, b) do
    %{
      a
      | states: a.states + b.states,
        edges: Map.merge(a.edges, b.edges, fn _k, x, y -> x + y end),
        creations: a.creations + b.creations
    }
  end

  defp empty_edges(ctx) do
    for s <- ctx.statuses, {a, b} <- s.edges, into: %{}, do: {edge_name(s.key, a, b), 0}
  end

  def edge_name(g, a, b), do: "#{g}: #{a} -> #{b}"

  defp check_trace(ctx, name, states) do
    keys = states |> List.first(%{}) |> Map.keys()

    found =
      Enum.map(ctx.statuses, fn s ->
        case Enum.filter(keys, &(&1 == s.var or String.ends_with?(&1, "::" <> s.var))) do
          [k] -> {:ok, s, k}
          [] -> {:error, "trace #{name} has no variable #{s.var} (#{s.key})"}
          ks -> {:error, "trace #{name}: variable #{s.var} is ambiguous (#{Enum.join(ks, ", ")})"}
        end
      end)

    errs = for {:error, e} <- found, do: e
    rep0 = %{states: length(states), traces: 1, edges: %{}, creations: 0}

    if errs != [] do
      {rep0, [], errs}
    else
      indexed = Enum.with_index(states)

      Enum.zip(indexed, Enum.drop(indexed, 1))
      |> Enum.reduce({rep0, [], []}, fn {{prev_st, _}, {cur_st, i}}, acc ->
        action = cur_st["mbt::actionTaken"] || "unknown (no mbt::actionTaken in the trace)"

        Enum.reduce(for({:ok, s, k} <- found, do: {s, k}), acc, fn {s, k}, {rep, msgs, errs} ->
          pm = itf(prev_st[k])
          cm = itf(cur_st[k])
          where = "action #{action}; state #{i} of #{name}"

          if not is_map(pm) or not is_map(cm) or Map.keys(pm) != Map.keys(cm) do
            {rep, msgs ++ ["#{s.key}: the keys of #{s.var} change (#{where})"], errs}
          else
            Enum.reduce(Enum.sort(Map.keys(cm)), {rep, msgs, errs}, fn key, {r, m, e} ->
              case classify(s, pm[key], cm[key]) do
                :same -> {r, m, e}
                :creation -> {%{r | creations: r.creations + 1}, m, e}
                {:edge, a, b} -> {%{r | edges: Map.update(r.edges, edge_name(s.key, a, b), 1, &(&1 + 1))}, m, e}
                {:bad, text} -> {r, m ++ ["#{text} (key #{show(key)}); #{where}"], e}
              end
            end)
          end
        end)
      end)
    end
  end

  defp classify(_s, {:variant, va}, {:variant, vb}) when va == vb, do: :same

  defp classify(s, {:variant, va}, {:variant, vb}) do
    la = label(s, va)
    lb = label(s, vb)
    q = "(Quint #{va} -> #{vb})"

    case {la, lb} do
      {{:unknown, v}, _} -> {:bad, "#{s.key}: Quint variant #{v} of #{s.var} is not in the mapping #{q}"}
      {_, {:unknown, v}} -> {:bad, "#{s.key}: Quint variant #{v} of #{s.var} is not in the mapping #{q}"}
      {{:none, n}, {:value, b}} ->
        if b in s.none[n],
          do: :creation,
          else: {:bad, "#{s.key}: creation of #{b} from none (#{n}) is not declared in the mapping #{q}"}

      {{:value, a}, {:none, n}} ->
        {:bad, "#{s.key}: #{a} -> none (#{n}): a status is never removed #{q}"}

      {{:none, _}, {:none, _}} ->
        {:bad, "#{s.key}: one none variant becomes another #{q}"}

      {{:value, a}, {:value, b}} ->
        edge? = {a, b} in s.edges
        term? = a in s.terminal

        cond do
          edge? and not term? -> {:edge, a, b}
          edge? -> {:bad, "#{s.key}: #{a} -> #{b} leaves terminal status #{a} #{q}"}
          term? -> {:bad, "#{s.key}: #{a} -> #{b} is not an edge of the Allium transition graph and leaves terminal status #{a} #{q}"}
          true -> {:bad, "#{s.key}: #{a} -> #{b} is not an edge of the Allium transition graph #{q}"}
        end
    end
  end

  defp classify(s, a, b), do: {:bad, "#{s.key}: #{s.var} holds a value that is not a variant (#{inspect(a)} -> #{inspect(b)})"}

  defp label(s, v) do
    cond do
      Map.has_key?(s.to_value, v) -> {:value, s.to_value[v]}
      Map.has_key?(s.none, v) -> {:none, v}
      true -> {:unknown, v}
    end
  end

  defp itf(%{"#bigint" => s}), do: String.to_integer(s)
  defp itf(%{"#tup" => l}), do: List.to_tuple(Enum.map(l, &itf/1))
  defp itf(%{"#map" => pairs}), do: Map.new(pairs, fn [k, v] -> {itf(k), itf(v)} end)
  defp itf(%{"#set" => l}), do: MapSet.new(Enum.map(l, &itf/1))
  defp itf(%{"tag" => t}), do: {:variant, t}
  defp itf(%{} = rec), do: Map.new(rec, fn {k, v} -> {k, itf(v)} end)
  defp itf(x), do: x

  defp show(t) when is_tuple(t), do: "(" <> Enum.map_join(Tuple.to_list(t), ", ", &show/1) <> ")"
  defp show(x), do: to_string(x)
end
