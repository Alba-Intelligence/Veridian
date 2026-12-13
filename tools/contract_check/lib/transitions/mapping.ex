# S2: loading a transition mapping and checking it against the spec's transition graphs and the model.
# Library module of tools/contract_check (split from contract_check.exs); loaded by lib/load.exs.

defmodule ContractCheck.Transitions.Mapping do
  @moduledoc false

  import ContractCheck.Inputs, only: [read_json: 2, read_file: 2, allium_model: 3]
  import ContractCheck.InstanceImports, only: [instance_imports: 1]
  import ContractCheck.Text, only: [prev: 1, cap: 1, strip_comment: 1, norm: 1, blank?: 1]

  # --- loading and the mapping check -----------------------------------------------------------

  # Returns {:ok, ctx} or {:error, [message]}.
  def load(mapping_path, opts \\ []) do
    root = Path.expand(Keyword.get(opts, :root, File.cwd!()))
    allium = Keyword.get(opts, :allium, "allium")

    with {:ok, map} <- read_json(Path.join(root, mapping_path), "mapping #{mapping_path}"),
         {:ok, spec} <- fetch_string(map, "spec", mapping_path),
         {:ok, model_rel} <- fetch_string(map, "model", mapping_path),
         {:ok, model_src} <- read_file(Path.join(root, model_rel), "model #{model_rel}"),
         {:ok, amodel} <- allium_model(allium, Path.join(root, spec), spec) do
      ctx = %{
        root: root,
        mapping: mapping_path,
        name: Path.basename(mapping_path, ".json"),
        map: map,
        spec: spec,
        model: model_rel,
        model_src: model_src,
        graphs: graphs(amodel)
      }

      case check(ctx) do
        [] -> {:ok, Map.put(ctx, :statuses, statuses(ctx))}
        errors -> {:error, errors}
      end
    end
  end

  defp fetch_string(map, key, where) do
    if blank?(map[key]), do: {:error, ["mapping #{where} has no \"#{key}\""]}, else: {:ok, map[key]}
  end

  # "Entity.field" => %{entity, field, states, edges: [{from, to}], terminal}
  defp graphs(amodel) do
    for e <- amodel["entities"] || [], g <- e["transition_graphs"] || [], into: %{} do
      {"#{e["name"]}.#{g["field"]}",
       %{
         entity: e["name"],
         field: g["field"],
         states: g["states"] || [],
         edges: Enum.map(g["edges"] || [], &{&1["from"], &1["to"]}),
         terminal: g["terminal"] || []
       }}
    end
  end

  defp check(ctx) do
    map = ctx.map
    st = map["statuses"] || %{}
    not_obs = map["graphs_not_observed"] || %{}
    listed = Map.keys(st) ++ Map.keys(not_obs)

    graph_errors =
      Enum.map(Map.keys(ctx.graphs) -- listed, &"spec transition graph #{&1} is neither observed nor excluded in the mapping") ++
        Enum.map(listed -- Map.keys(ctx.graphs), &"mapping names transition graph #{&1}, which the spec does not declare") ++
        Enum.flat_map(not_obs, fn {g, r} -> if blank?(r), do: ["transition graph #{g} is excluded without a reason"], else: [] end)

    status_errors =
      Enum.flat_map(st, fn {g, s} -> if ctx.graphs[g], do: status_errors(ctx, g, ctx.graphs[g], s), else: [] end)

    graph_errors ++ status_errors ++ instance_errors(ctx) ++ reached_reason_errors(ctx) ++ name_errors(ctx)
  end

  defp status_errors(ctx, g, graph, s) do
    variants = s["variants"] || %{}
    none = s["none"] || %{}
    vtype = s["variant_type"] || ""
    var = s["var"] || ""
    var_type = s["var_type"] || ""

    decl =
      cond do
        blank?(var) or blank?(var_type) or blank?(vtype) ->
          ["#{g}: the mapping needs var, var_type and variant_type"]

        not var_declared?(ctx.model_src, var, var_type) ->
          ["#{g}: variable #{var}: #{var_type} is not declared in #{ctx.model}"]

        not String.ends_with?(norm(var_type), "-> " <> vtype) ->
          ["#{g}: var_type #{var_type} does not end in -> #{vtype}"]

        true ->
          []
      end

    quint = quint_variants(ctx.model_src, vtype)
    named = Map.values(variants) ++ Map.keys(none)

    quint_errors =
      cond do
        blank?(vtype) -> []
        quint == nil -> ["#{g}: type #{vtype} is not declared as a sum type in #{ctx.model}"]
        true ->
          Enum.map(quint -- named, &"#{g}: Quint variant #{&1} of type #{vtype} (variable #{var}) is neither mapped to a status of #{g} nor declared as none") ++
            Enum.map(Enum.uniq(named) -- quint, &"#{g}: mapping names variant #{&1}, which type #{vtype} does not declare")
      end

    value_errors =
      Enum.map(graph.states -- Map.keys(variants), &"#{g}: spec value #{&1} has no variant in the mapping") ++
        Enum.map(Map.keys(variants) -- graph.states, &"#{g}: mapping value #{&1} is not a status of #{g}") ++
        Enum.map(Enum.uniq(named -- Enum.uniq(named)), &"#{g}: variant #{&1} is mapped more than once")

    none_errors =
      Enum.flat_map(none, fn {v, d} ->
        d = if is_map(d), do: d, else: %{}
        cr = d["creation"]

        if(blank?(d["reason"]), do: ["#{g}: none variant #{v} has no reason"], else: []) ++
          cond do
            not is_list(cr) or cr == [] -> ["#{g}: none variant #{v} declares no creation status"]
            true -> Enum.map(cr -- graph.states, &"#{g}: none variant #{v} creates #{&1}, which is not a status of #{g}")
          end
      end)

    decl ++ quint_errors ++ value_errors ++ none_errors
  end

  defp var_declared?(src, var, var_type) do
    Regex.scan(~r/^\s*var\s+#{Regex.escape(var)}\s*:\s*([^\n]*)$/m, src)
    |> Enum.any?(fn [_, t] -> norm(strip_comment(t)) == norm(var_type) end)
  end

  # The constructors of `type Name = | A | B ...` (possibly over several lines), or nil.
  defp quint_variants(src, name) do
    case Regex.run(~r/\btype\s+#{Regex.escape(name)}\s*=\s*((?:\s*\|\s*[A-Z]\w*(?:\([^)]*\))?)+)/, src) do
      [_, body] -> Regex.scan(~r/\|\s*([A-Z]\w*)/, body) |> Enum.map(fn [_, v] -> v end)
      _ -> nil
    end
  end

  defp reached_reason_errors(ctx) do
    Enum.flat_map(ctx.map["edges_not_reached"] || %{}, fn {k, r} ->
      case parse_edge_key(k) do
        {g, a, b} ->
          cond do
            ctx.graphs[g] == nil or not Map.has_key?(ctx.map["statuses"] || %{}, g) ->
              ["edges_not_reached names #{k}: #{g} is not an observed transition graph"]

            {a, b} not in ctx.graphs[g].edges ->
              ["edges_not_reached names #{k}, which is not an edge of #{g}"]

            blank?(r) ->
              ["edges_not_reached #{k} has no reason"]

            true ->
              []
          end

        nil ->
          ["edges_not_reached key #{k} is not of the form \"Entity.field: from -> to\""]
      end
    end)
  end

  defp parse_edge_key(k) do
    case Regex.run(~r/^(\w+\.\w+):\s*(\w+)\s*->\s*(\w+)$/, k) do
      [_, g, a, b] -> {g, a, b}
      _ -> nil
    end
  end

  defp instance_errors(ctx) do
    case instance_imports(ctx) do
      {:ok, _} -> []
      {:error, m} -> [m]
    end
  end

  # Generated names must not clash with the model's own declarations.
  defp name_errors(ctx) do
    st = ctx.map["statuses"] || %{}

    names =
      ["observed", "obsInit", "obsStep", "transitionsAllowed", "terminalStays"] ++
        for({_g, s} <- st, is_binary(s["var"]), do: [prev(s["var"]), "allowed" <> cap(s["var"])]) |> List.flatten()

    missing =
      for a <- ["init", "step"], not Regex.match?(~r/\baction\s+#{a}\b/, ctx.model_src),
          do: "#{ctx.model} declares no action #{a}"

    missing ++
      for n <- names, Regex.match?(~r/\b(?:var|val|def|action|const|type)\s+#{Regex.escape(n)}\b/, ctx.model_src),
          do: "generated name #{n} is already declared in #{ctx.model}"
  end

  defp statuses(ctx) do
    for {g, s} <- Enum.sort(ctx.map["statuses"] || %{}) do
      graph = ctx.graphs[g]
      none = s["none"] || %{}

      %{
        key: g,
        entity: graph.entity,
        var: s["var"],
        var_type: s["var_type"],
        vtype: s["variant_type"],
        to_variant: s["variants"],
        to_value: Map.new(s["variants"], fn {v, q} -> {q, v} end),
        none: Map.new(none, fn {v, d} -> {v, d["creation"]} end),
        edges: graph.edges,
        terminal: graph.terminal
      }
    end
  end
end
