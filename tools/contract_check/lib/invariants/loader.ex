# S4 front end: `allium parse`, the parse-artefact repair, the alias models (symbol table) and the
# mapping check. Also used by the S3a contracts.
# Library module of tools/contract_check (split from invariants.exs); loaded by lib/load.exs.

defmodule ContractCheck.Invariants.Loader do
  @moduledoc false

  import ContractCheck.Text, only: [blank?: 1]

  # --- front end: parse, repair, symbol table ---------------------------------------------------

  def allium_parse(path, allium \\ "allium") do
    cond do
      System.find_executable(allium) == nil ->
        {:error, ["allium CLI not found on PATH (#{allium})"]}

      true ->
        case System.cmd(allium, ["parse", path]) do
          {out, 0} ->
            case JSON.decode(out) do
              {:ok, j} -> {:ok, j}
              {:error, _} -> {:error, ["allium parse did not print JSON for #{path}"]}
            end

          {_, code} ->
            {:error, ["allium parse failed on #{path} (exit #{code})"]}
        end
    end
  end

  # All payloads of nodes of one kind, anywhere in a JSON tree.
  def find_nodes(x, kind) when is_map(x) do
    own = if Map.has_key?(x, kind), do: [x[kind]], else: []
    own ++ Enum.flat_map(Map.values(x), &find_nodes(&1, kind))
  end

  def find_nodes(l, kind) when is_list(l), do: Enum.flat_map(l, &find_nodes(&1, kind))
  def find_nodes(_, _), do: []

  # %{ast (repaired), raw, aliases (alias => absolute path), repairs, source, invariants}
  def load_spec(path, allium \\ "allium") do
    with {:ok, raw} <- allium_parse(path, allium),
         {:ok, source} <- read(path) do
      decls = get_in(raw, ["module", "declarations"]) || []
      dir = Path.dirname(path)

      aliases =
        for %{"Use" => u} <- decls, into: %{} do
          rel = (get_in(u, ["path", "parts"]) || []) |> Enum.map_join(&(&1["Text"] || ""))
          {get_in(u, ["alias", "name"]), Path.expand(rel, dir)}
        end

      {ast, repairs} = repair(raw, aliases)

      invariants =
        for %{"Invariant" => i} <- get_in(ast, ["module", "declarations"]) || [] do
          %{name: i["name"]["name"], body: i["body"], span: i["span"], text: span_text(source, i["span"])}
        end

      {:ok, %{ast: ast, raw: raw, aliases: aliases, repairs: repairs, source: source, invariants: invariants, path: path}}
    end
  end

  defp read(path) do
    case File.read(path) do
      {:ok, t} -> {:ok, t}
      {:error, r} -> {:error, ["cannot read #{path} (#{:file.format_error(r)})"]}
    end
  end

  # The parse artefact (plan 1.3): `alias/fn(args)` with a lowercase fn parses as
  # BinaryOp{left: Ident alias, op: Div, right: Call fn}. Rewritten when the left side is a `use` alias.
  defp repair(%{"BinaryOp" => %{"op" => "Div", "left" => %{"Ident" => %{"name" => a}},
                 "right" => %{"Call" => %{"function" => %{"Ident" => %{"name" => f}}} = call}} = b} = node, aliases)
       when map_size(node) == 1 do
    if Map.has_key?(aliases, a) do
      {args, n} = repair(call["args"] || [], aliases)
      {%{"QualifiedCall" => %{"qualifier" => a, "name" => f, "args" => args, "span" => b["span"]}}, n + 1}
    else
      repair_children(node, aliases)
    end
  end

  defp repair(x, aliases) when is_map(x), do: repair_children(x, aliases)

  defp repair(l, aliases) when is_list(l) do
    Enum.map_reduce(l, 0, fn e, acc ->
      {e2, n} = repair(e, aliases)
      {e2, acc + n}
    end)
  end

  defp repair(x, _), do: {x, 0}

  defp repair_children(m, aliases) do
    Enum.reduce(m, {%{}, 0}, fn {k, v}, {acc, n} ->
      {v2, n2} = repair(v, aliases)
      {Map.put(acc, k, v2), n + n2}
    end)
  end

  # Public from here on where marked "S3": also used by the rule-contract compiler (contracts.exs).
  def span_text(src, %{"start" => s, "end" => e}) when is_integer(s) and is_integer(e) and e <= byte_size(src),
    do: binary_part(src, s, e - s)

  def span_text(_, _), do: "?"

  def clause(text), do: text |> String.replace(~r/--[^\n]*/, "") |> String.replace(~r/\s+/, " ") |> String.trim()

  # --- loading the mapping ----------------------------------------------------------------------

  def load(mapping_path, opts \\ []) do
    root = Path.expand(Keyword.get(opts, :root, File.cwd!()))
    allium = Keyword.get(opts, :allium, "allium")

    with {:ok, map} <- ContractCheck.read_json(Path.join(root, mapping_path), "mapping #{mapping_path}"),
         :ok <- required(map, mapping_path),
         {:ok, spec} <- load_spec(Path.join(root, map["spec"]), allium),
         {:ok, models} <- alias_models(spec.aliases, allium, root),
         {:ok, model_src} <- read(Path.join(root, map["model"])),
         {:ok, statuses} <- statuses_from(map, root) do
      ctx = %{
        root: root,
        mapping: mapping_path,
        map: map,
        spec: spec,
        spec_rel: map["spec"],
        models: models,
        model_src: model_src,
        model_module: map["model_module"],
        statuses: statuses
      }

      case mapping_errors(ctx) do
        [] -> {:ok, ctx}
        errs -> {:error, errs}
      end
    end
  end

  defp required(map, where) do
    missing =
      for k <- ["spec", "model", "model_module"], blank?(map[k]), do: "mapping #{where} has no \"#{k}\""

    missing =
      missing ++
        if(blank?(get_in(map, ["instance", "file"])) or blank?(get_in(map, ["instance", "module"])),
          do: ["mapping #{where}: instance needs file and module"], else: []) ++
        if(blank?(get_in(map, ["observer", "out"])) or blank?(get_in(map, ["observer", "module"])),
          do: ["mapping #{where}: observer needs module and out"], else: [])

    if missing == [], do: :ok, else: {:error, missing}
  end

  # alias => %{entities: %{Name => entity json}, config: %{name => json}} (S3)
  def alias_models(aliases, allium, root) do
    results =
      for {a, path} <- Enum.sort(aliases) do
        case ContractCheck.allium_model(allium, path, Path.relative_to(path, root)) do
          {:ok, m} ->
            {:ok, a,
             %{
               entities: Map.new(m["entities"] || [], &{&1["name"], &1}),
               config: Map.new(m["config"] || [], &{&1["name"], &1})
             }}

          {:error, e} ->
            {:error, e}
        end
      end

    case for({:error, e} <- results, do: e) |> List.flatten() do
      [] -> {:ok, for({:ok, a, m} <- results, into: %{}, do: {a, m})}
      errs -> {:error, errs}
    end
  end

  defp statuses_from(map, root) do
    case map["statuses_from"] do
      nil -> {:ok, %{}}
      rel ->
        with {:ok, s2} <- ContractCheck.read_json(Path.join(root, rel), "mapping #{rel}"),
             do: {:ok, s2["statuses"] || %{}}
    end
  end

  # S3: also checks the S3 mappings (their fields, config and instance).
  def mapping_errors(ctx) do
    map = ctx.map
    names = Enum.map(ctx.spec.invariants, & &1.name)

    coll =
      Enum.flat_map(map["collections"] || %{}, fn {k, c} ->
        case split_q(k) do
          {q, _name} ->
            ent = c["entity"] || ""

            cond do
              ctx.models[q] == nil -> ["collections names #{k}: #{q} is not a `use` alias of #{ctx.spec_rel}"]
              entity(ctx, ent) == nil -> ["collections #{k}: entity #{ent} is not declared"]
              blank?(c["set"]) -> ["collections #{k} has no set"]
              true -> []
            end

          nil ->
            ["collections key #{k} is not of the form alias/Name"]
        end
      end)

    fields =
      Enum.flat_map(map["fields"] || %{}, fn {k, f} ->
        case split_field(k) do
          {ent, field} ->
            e = entity(ctx, ent)
            # "quint" (S3): a state-free Quint template over the object `{o}`, for example `{o}._1`.
            kinds = Enum.filter(["var", "identity", "dropped", "quint"], &Map.has_key?(f, &1))

            cond do
              e == nil -> ["fields #{k}: entity #{ent} is not declared"]
              field_decl(e, field) == nil -> ["fields #{k}: #{field} is not a field of #{ent}"]
              length(kinds) != 1 -> ["fields #{k} needs exactly one of var, identity, dropped, quint"]
              Map.has_key?(f, "entity") and entity(ctx, f["entity"]) == nil ->
                ["fields #{k}: entity #{f["entity"]} is not declared"]
              Map.has_key?(f, "quint") and not String.contains?(f["quint"], "{o}") ->
                ["fields #{k}: the quint template #{f["quint"]} does not use {o}"]
              Map.has_key?(f, "var") and not declared?(ctx.model_src, "var", f["var"]) ->
                ["fields #{k}: variable #{f["var"]} is not declared in #{map["model"]}"]
              Map.has_key?(f, "none") and not declared?(ctx.model_src, "val", f["none"]) ->
                ["fields #{k}: none constant #{f["none"]} is not declared in #{map["model"]}"]
              Map.has_key?(f, "status_graph") and ctx.statuses[f["status_graph"]] == nil ->
                ["fields #{k}: status_graph #{f["status_graph"]} is not in #{map["statuses_from"]}"]
              Map.has_key?(f, "identity") and blank?(f["identity"]) -> ["fields #{k}: identity needs a reason"]
              Map.has_key?(f, "dropped") and blank?(f["dropped"]) -> ["fields #{k}: dropped needs a reason"]
              true -> []
            end

          nil ->
            ["fields key #{k} is not of the form alias/Entity.field"]
        end
      end)

    config =
      Enum.flat_map(map["config"] || %{}, fn {k, c} ->
        case Regex.run(~r/^(\w+)\/config\.(\w+)$/, k) do
          [_, q, name] ->
            cond do
              ctx.models[q] == nil -> ["config #{k}: #{q} is not a `use` alias"]
              ctx.models[q].config[name] == nil -> ["config #{k}: #{name} is not a config parameter of #{q}"]
              # S3: a config parameter the model does not hold is dropped with a reason (DP3).
              Map.has_key?(c, "dropped") -> if(blank?(c["dropped"]), do: ["config #{k}: dropped needs a reason"], else: [])
              # S3: a model may fix the bound as a `pure val` (calc_store_fence's MAX_ATTEMPTS).
              not declared?(ctx.model_src, "val", c["const"] || "") -> ["config #{k}: constant #{c["const"]} is not declared in #{map["model"]}"]
              true -> []
            end

          _ ->
            ["config key #{k} is not of the form alias/config.name"]
        end
      end)

    named =
      for section <- ["waivers", "vacuous", "mutants"], {n, v} <- map[section] || %{} do
        reason = if is_map(v), do: v["reason"], else: v

        cond do
          n not in names -> "#{section} names #{n}, which is not an invariant of #{ctx.spec_rel}"
          blank?(reason) -> "#{section} #{n} has no reason"
          true -> nil
        end
      end
      |> Enum.reject(&is_nil/1)

    inst =
      case ContractCheck.instance_imports(%{root: ctx.root, mapping: ctx.mapping, map: map}) do
        {:ok, _} -> []
        {:error, m} -> [m]
      end

    coll ++ fields ++ config ++ named ++ inst
  end

  defp split_q(k) do
    case Regex.run(~r/^(\w+)\/(\w+)$/, k) do
      [_, q, n] -> {q, n}
      _ -> nil
    end
  end

  defp split_field(k) do
    case Regex.run(~r/^(\w+\/\w+)\.(\w+)$/, k) do
      [_, e, f] -> {e, f}
      _ -> nil
    end
  end

  def entity(ctx, qname) do
    case split_q(qname) do
      {q, n} -> get_in(ctx.models, [q, :entities, n])
      nil -> nil
    end
  end

  def field_decl(e, field) do
    Enum.find(e["fields"] || [], &(&1["name"] == field)) ||
      Enum.find(e["relationships"] || [], &(&1["name"] == field))
  end

  def declared?(src, "val", name),
    do: name != "" and Regex.match?(~r/\b(?:pure\s+val|val|const|def)\s+#{Regex.escape(name)}\b/, src)

  def declared?(src, kw, name), do: name != "" and Regex.match?(~r/\b#{kw}\s+#{Regex.escape(name)}\s*:/, src)
end
