# Generates a Quint type module from the entity and enum declarations of an Allium spec (D-127 spike).
#
#   elixir tools/entity_gen/entity_gen.exs --spec SPEC.allium --mapping MAP.json [--out FILE.qnt] [--allium CMD]
#
# Entities, fields, relationships and enum values come from `allium model SPEC` (JSON).
# The mapping (JSON) says, for every spec entity, whether it is projected (with its Quint
# record name) or excluded (with a reason), and for every field, whether it is kept (with
# its Quint type) or dropped (with a reason). Enums are declared in the mapping with their
# Quint name, the Quint name of each spec value, and any added variants (the "none"
# sentinel). A spec item the mapping does not mention, or a mapping item the spec lacks, is
# an error. Output is Quint types only. ENTITY_GEN_LIB=1 loads the module without running
# the CLI (used by tools/test/entity_gen_test.exs).

defmodule EntityGen do
  @moduledoc false

  # Returns {:ok, quint_text, summary} or {:error, [message]}.
  def generate(spec, mapping_path, opts \\ []) do
    allium = Keyword.get(opts, :allium, "allium")

    with {:ok, model} <- allium_model(allium, spec),
         {:ok, map} <- read_mapping(mapping_path),
         :ok <- check(model, map) do
      {:ok, render(model, map, spec, mapping_path), summary(model, map)}
    end
  end

  defp allium_model(allium, spec) do
    cond do
      System.find_executable(allium) == nil ->
        {:error, ["allium CLI not found on PATH (#{allium}); nothing generated"]}

      true ->
        case System.cmd(allium, ["model", spec]) do
          {out, 0} ->
            case JSON.decode(out) do
              {:ok, model} -> {:ok, model}
              {:error, _} -> {:error, ["allium model did not print JSON for #{spec}"]}
            end

          {_out, code} ->
            {:error, ["allium model failed on #{spec} (exit #{code}); see its stderr"]}
        end
    end
  end

  defp read_mapping(path) do
    with {:ok, text} <- wrap(File.read(path), "cannot read mapping #{path}"),
         {:ok, map} <- wrap(JSON.decode(text), "mapping #{path} is not JSON") do
      {:ok, map}
    end
  end

  defp wrap({:ok, v}, _msg), do: {:ok, v}
  defp wrap({:error, _}, msg), do: {:error, [msg]}

  # --- checks -----------------------------------------------------------------

  defp check(model, map) do
    entities = spec_entities(model)
    projected = Map.get(map, "entities", %{})
    excluded = Map.get(map, "entities_not_projected", %{})
    enums = Map.get(map, "enums", %{})

    errors =
      entity_errors(entities, projected, excluded) ++
        Enum.flat_map(projected, fn {name, m} -> projection_errors(name, entities[name], m, enums) end) ++
        enum_errors(entities, enums, projected) ++
        variant_clash_errors(enums)

    if errors == [], do: :ok, else: {:error, errors}
  end

  defp entity_errors(entities, projected, excluded) do
    listed = Map.keys(projected) ++ Map.keys(excluded)

    Enum.map(listed -- Map.keys(entities), &"mapping names entity #{&1}, which the spec does not declare") ++
      Enum.map(Map.keys(entities) -- listed, &"spec entity #{&1} is neither projected nor excluded in the mapping") ++
      Enum.flat_map(excluded, fn {name, reason} ->
        if blank?(reason), do: ["entity #{name} is excluded without a reason"], else: []
      end) ++
      Enum.flat_map(projected, fn {name, m} ->
        if blank?(m["quint"]), do: ["entity #{name} has no Quint record name (\"quint\")"], else: []
      end)
  end

  defp projection_errors(name, nil, _m, _enums), do: ["mapping names entity #{name}, which the spec does not declare"]

  defp projection_errors(name, entity, m, enums) do
    fm = Map.get(m, "fields", %{})
    fields = entity_fields(entity)
    names = Enum.map(fields, & &1["name"])

    unknown = Enum.reject(Map.keys(fm), &(&1 in names))

    Enum.map(unknown, &"mapping names field #{&1} of entity #{name}, which the spec does not declare") ++
      Enum.flat_map(fields, fn sf ->
        case Map.fetch(fm, sf["name"]) do
          :error -> ["entity #{name} field #{sf["name"]} is neither kept (with a Quint type) nor dropped (with a reason) in the mapping"]
          {:ok, entry} -> field_check(name, sf, entry, enums)
        end
      end) ++
      if Enum.any?(Map.values(fm), &Map.has_key?(&1, "keep")),
        do: [],
        else: ["entity #{name} keeps no field; list it under entities_not_projected with a reason"]
  end

  defp field_check(entity, sf, entry, enums) do
    where = "entity #{entity} field #{sf["name"]}"

    case entry do
      %{"drop" => reason} ->
        if blank?(reason), do: ["#{where} is dropped without a reason"], else: []

      %{"keep" => type} when is_binary(type) and type != "" ->
        cond do
          sf["enum_values"] == nil ->
            if Map.has_key?(enums, type),
              do: ["#{where} is not an enum in the spec but is kept as enum #{type}"],
              else: []

          enums[type] == nil ->
            ["#{where} is an enum in the spec; kept as #{type}, which the mapping does not declare under enums"]

          enums[type]["from"] != "#{entity}.#{sf["name"]}" ->
            ["#{where} is kept as enum #{type}, which is declared from #{enums[type]["from"]}"]

          true ->
            []
        end

      _ ->
        ["#{where} is neither kept (with a Quint type) nor dropped (with a reason) in the mapping"]
    end
  end

  defp enum_errors(entities, enums, projected) do
    used =
      for {_name, m} <- projected, {_f, %{"keep" => t}} <- Map.get(m, "fields", %{}), do: t

    Enum.flat_map(enums, fn {name, e} ->
      from = e["from"] || ""

      case spec_field(entities, from) do
        nil ->
          ["enum #{name} is declared from #{from}, which is not a field of the spec"]

        %{"enum_values" => values} ->
          variants = e["variants"] || %{}

          Enum.map(values -- Map.keys(variants), &"enum #{name}: spec value #{&1} has no variant in the mapping") ++
            Enum.map(Map.keys(variants) -- values, &"enum #{name}: mapping variant #{&1} is not a value of #{from}") ++
            Enum.flat_map(e["added"] || %{}, fn {v, reason} ->
              if blank?(reason), do: ["enum #{name}: added variant #{v} has no reason"], else: []
            end) ++
            if(name in used, do: [], else: ["enum #{name} is not kept by any projected field"])

        _ ->
          ["enum #{name} is declared from #{from}, which is not an enum field of the spec"]
      end
    end)
  end

  # Quint constructors share one namespace per module, so two enums may not share a variant name.
  defp variant_clash_errors(enums) do
    all = for {_n, e} <- enums, v <- Map.values(e["variants"] || %{}) ++ Map.keys(e["added"] || %{}), do: v

    (all -- Enum.uniq(all))
    |> Enum.uniq()
    |> Enum.map(&"Quint variant #{&1} is declared by more than one enum")
  end

  # --- rendering --------------------------------------------------------------

  defp render(model, map, spec, mapping_path) do
    entities = spec_entities(model)
    projected = map["entities"]
    enums = map["enums"] || %{}

    enum_lines =
      for {name, e} <- Enum.sort(enums) do
        sf = spec_field(entities, e["from"])
        spec_order = Enum.map(sf["enum_values"], &e["variants"][&1])
        added = e["added"] |> Map.keys() |> Enum.sort()
        "  type #{name} = | " <> Enum.join(spec_order ++ added, " | ")
      end

    record_lines =
      model["entities"]
      |> Kernel.||([])
      |> Enum.filter(&Map.has_key?(projected, &1["name"]))
      |> Enum.map(fn ent ->
        m = projected[ent["name"]]

        kept =
          for sf <- entity_fields(ent), %{"keep" => t} <- [m["fields"][sf["name"]]] do
            "    #{sf["name"]}: #{t}"
          end

        "  type #{m["quint"]} = {\n" <> Enum.join(kept, ",\n") <> "\n  }"
      end)

    import_line = if map["import"], do: ["  import entities.* from \"#{map["import"]}\"", ""], else: []

    header = [
      "// GENERATED FROM ALLIUM: do not edit",
      "// GENERATED from #{spec} by tools/entity_gen; do not edit.",
      "// Regenerate: elixir tools/entity_gen/entity_gen.exs --spec #{spec} --mapping #{mapping_path} --out <this file>",
      "// Projection of Allium structure (D-127): Quint types only, no behaviour. Mapping decisions are in the mapping file.",
      ""
    ]

    body = ["module #{map["module"]} {"] ++ import_line ++ enum_lines ++ [""] ++ record_lines ++ ["}", ""]
    Enum.join(header ++ body, "\n")
  end

  defp summary(model, map) do
    entities = spec_entities(model)
    projected = map["entities"]
    excluded = map["entities_not_projected"] || %{}

    fields = for {n, m} <- projected, sf <- entity_fields(entities[n]), do: m["fields"][sf["name"]]
    kept = Enum.count(fields, &Map.has_key?(&1, "keep"))
    dropped = Enum.count(fields, &Map.has_key?(&1, "drop"))

    "entities: #{map_size(projected)} projected, #{map_size(excluded)} excluded; " <>
      "fields: #{kept} kept, #{dropped} dropped, 0 unmapped; enums: #{map_size(map["enums"] || %{})}"
  end

  # --- helpers ----------------------------------------------------------------

  defp spec_entities(model), do: Map.new(model["entities"] || [], &{&1["name"], &1})

  # Fields, then relationships (the spec's order within each). Derived values are not fields and are ignored.
  defp entity_fields(entity), do: (entity["fields"] || []) ++ (entity["relationships"] || [])

  defp spec_field(entities, from) do
    with [en, f] <- String.split(from, ".", parts: 2),
         %{} = ent <- entities[en] do
      Enum.find(entity_fields(ent), &(&1["name"] == f))
    else
      _ -> nil
    end
  end

  defp blank?(v), do: not is_binary(v) or String.trim(v) == ""
end

if System.get_env("ENTITY_GEN_LIB") != "1" do
  {opts, _, _} =
    OptionParser.parse(System.argv(), strict: [spec: :string, mapping: :string, out: :string, allium: :string])

  with spec when is_binary(spec) <- opts[:spec],
       mapping when is_binary(mapping) <- opts[:mapping] do
    case EntityGen.generate(spec, mapping, allium: opts[:allium] || "allium") do
      {:ok, text, summary} ->
        if opts[:out], do: File.write!(opts[:out], text), else: IO.write(text)
        IO.puts(:stderr, summary)

      {:error, msgs} ->
        Enum.each(msgs, &IO.puts(:stderr, "entity_gen: " <> &1))
        System.halt(1)
    end
  else
    _ ->
      IO.puts(:stderr, "usage: elixir tools/entity_gen/entity_gen.exs --spec SPEC --mapping MAP.json [--out FILE] [--allium CMD]")
      System.halt(2)
  end
end
