# S3a: loading a contract mapping: the spec (with self_alias), the alias models, derived values,
# the spec's rules and the model's actions and step.
# Library module of tools/contract_check (split from contracts.exs); loaded by lib/load.exs.

defmodule ContractCheck.Contracts.Loader do
  @moduledoc false

  alias ContractCheck.Invariants, as: Inv
  import ContractCheck.Contracts.ModelSource, only: [actions: 1, step_body: 2]
  import ContractCheck.Contracts.Bindings, only: [binding_errors: 1]
  import ContractCheck.Text, only: [blank?: 1]

  # --- loading --------------------------------------------------------------------------------

  def load(mapping_path, opts \\ []) do
    root = Path.expand(Keyword.get(opts, :root, File.cwd!()))
    allium = Keyword.get(opts, :allium, "allium")

    with {:ok, map} <- ContractCheck.read_json(Path.join(root, mapping_path), "mapping #{mapping_path}"),
         :ok <- required(map, mapping_path),
         {:ok, spec} <- Inv.load_spec(Path.join(root, map["spec"]), allium),
         {:ok, aliases} <- with_self_alias(spec, map),
         {:ok, models} <- Inv.alias_models(aliases, allium, root),
         {:ok, own} <- read(Path.join(root, map["model"])),
         {:ok, statuses} <- statuses_from(map, root) do
      model_file = Path.join(root, map["model"])

      ctx = %{
        root: root,
        mapping: mapping_path,
        map: map,
        spec: %{spec | aliases: aliases},
        spec_rel: map["spec"],
        spec_base: Path.basename(map["spec"], ".allium"),
        models: models,
        own_src: own,
        # Declarations are looked up in the model and the files it imports (NO_KEY is in entities.qnt).
        model_src: Enum.join([own | imported_sources(own, Path.dirname(model_file))], "\n"),
        model_module: map["model_module"],
        statuses: statuses
      }

      ctx = Map.put(ctx, :derived, derived(ctx))
      ctx = Map.put(ctx, :rules, rules(ctx))
      ctx = Map.put(ctx, :actions, actions(own))

      with {:ok, step} <- step_body(own, map["model"]) do
        ctx = Map.put(ctx, :step, step)

        case Inv.mapping_errors(ctx) ++ binding_errors(ctx) do
          [] -> {:ok, ctx}
          errs -> {:error, errs}
        end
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
          do: ["mapping #{where}: observer needs module and out"], else: []) ++
        if(is_map(map["bindings"]), do: [], else: ["mapping #{where} has no \"bindings\""]) ++
        if(map["guard_state"] in [nil, "pre", "resulting"],
          do: [],
          else: ["mapping #{where}: guard_state must be \"pre\" or \"resulting\", not #{inspect(map["guard_state"])}"])

    if missing == [], do: :ok, else: {:error, missing}
  end

  defp with_self_alias(spec, map) do
    a = map["self_alias"]

    cond do
      a == nil -> {:ok, spec.aliases}
      Map.has_key?(spec.aliases, a) -> {:error, ["self_alias #{a} is already a `use` alias of #{map["spec"]}"]}
      true -> {:ok, Map.put(spec.aliases, a, spec.path)}
    end
  end

  defp read(path) do
    case File.read(path) do
      {:ok, t} -> {:ok, t}
      {:error, r} -> {:error, ["cannot read #{path} (#{:file.format_error(r)})"]}
    end
  end

  defp statuses_from(map, root) do
    case map["statuses_from"] do
      nil -> {:ok, %{}}
      rel -> with {:ok, s2} <- ContractCheck.read_json(Path.join(root, rel), "mapping #{rel}"), do: {:ok, s2["statuses"] || %{}}
    end
  end

  defp imported_sources(src, dir) do
    for [_, p] <- Regex.scan(~r/import\s+[^\n]*?from\s+"([^"]+)"/, src),
        file <- [Path.expand(p <> ".qnt", dir)],
        File.exists?(file),
        do: File.read!(file)
  end

  # Derived values of the spec's own entities (self_alias), as functions of the object they are read on.
  defp derived(ctx) do
    a = ctx.map["self_alias"]

    if a == nil do
      %{}
    else
      for %{"Block" => %{"kind" => "Entity"} = b} <- get_in(ctx.spec.ast, ["module", "declarations"]) || [],
          ent <- ["#{a}/#{b["name"]["name"]}"],
          e <- [Inv.entity(ctx, ent)],
          e != nil,
          own <- [own_names(e, b)],
          %{"kind" => %{"Assignment" => asg}} <- b["items"] || [],
          into: %{} do
        body = self_ref(asg["value"], own)

        {"#{ent}.#{asg["name"]["name"]}",
         fn obj ->
           env = %{"__self__" => {:bound, obj, {:entity, ent}}}
           Inv.c(body, env, ctx)
         end}
      end
    end
  end

  defp own_names(e, b) do
    fields = for f <- (e["fields"] || []) ++ (e["relationships"] || []), do: f["name"]
    der = for %{"kind" => %{"Assignment" => a}} <- b["items"] || [], do: a["name"]["name"]
    MapSet.new(fields ++ der)
  end

  # A bare field name inside a derived value is a field of `this`.
  defp self_ref(%{"Ident" => %{"name" => n} = i}, own) do
    if MapSet.member?(own, n),
      do: %{"MemberAccess" => %{"span" => i["span"], "object" => %{"Ident" => %{"name" => "__self__", "span" => i["span"]}}, "field" => %{"name" => n}}},
      else: %{"Ident" => i}
  end

  defp self_ref(%{"MemberAccess" => m}, own), do: %{"MemberAccess" => Map.put(m, "object", self_ref(m["object"], own))}

  defp self_ref(%{"Lambda" => l}, own) do
    p = get_in(l, ["param", "Ident", "name"])
    %{"Lambda" => Map.put(l, "body", self_ref(l["body"], MapSet.delete(own, p)))}
  end

  defp self_ref(m, own) when is_map(m), do: Map.new(m, fn {k, v} -> {k, if(k == "span", do: v, else: self_ref(v, own))} end)
  defp self_ref(l, own) when is_list(l), do: Enum.map(l, &self_ref(&1, own))
  defp self_ref(x, _), do: x

  # --- the spec's rules ------------------------------------------------------------------------

  defp rules(ctx) do
    for %{"Block" => %{"kind" => "Rule"} = b} <- get_in(ctx.spec.ast, ["module", "declarations"]) || [], into: %{} do
      items = for %{"kind" => k} = it <- b["items"] || [], do: {k, it["span"]}

      when_ =
        Enum.find_value(items, fn
          {%{"Clause" => %{"keyword" => "when", "value" => v}}, _} -> v
          _ -> nil
        end)

      {b["name"]["name"], %{name: b["name"]["name"], items: items, params: trigger_params(when_, ctx), span: b["span"]}}
    end
  end

  # [{name, entity | nil}]
  defp trigger_params(%{"Binding" => b}, ctx), do: [{b["name"]["name"], entity_of(b["value"], ctx)}]

  defp trigger_params(%{"Call" => c}, _ctx) do
    for a <- c["args"] || [] do
      case a do
        %{"Positional" => %{"Ident" => %{"name" => n}}} -> {n, nil}
        %{"Positional" => %{"TypeOptional" => %{"inner" => %{"Ident" => %{"name" => n}}}}} -> {n, nil}
        %{"Named" => %{"name" => %{"name" => n}}} -> {n, nil}
        _ -> {"?", nil}
      end
    end
  end

  defp trigger_params(_, _), do: []

  defp entity_of(%{"QualifiedName" => %{"qualifier" => q, "name" => n}}, _ctx), do: "#{q}/#{n}"
  defp entity_of(%{"Ident" => %{"name" => n}}, ctx), do: if(ctx.map["self_alias"], do: "#{ctx.map["self_alias"]}/#{n}", else: nil)
  defp entity_of(%{"MemberAccess" => m}, ctx), do: entity_of(m["object"], ctx)
  defp entity_of(%{"Becomes" => b}, ctx), do: entity_of(b["subject"], ctx)
  defp entity_of(m, ctx) when is_map(m) and map_size(m) == 1, do: m |> Map.values() |> hd() |> then(&if(is_map(&1), do: Enum.find_value(Map.values(&1), fn v -> is_map(v) && entity_of(v, ctx) end), else: nil))
  defp entity_of(_, _), do: nil
end
