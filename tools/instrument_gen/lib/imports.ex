defmodule InstrumentGen.Imports do
  @moduledoc """
  Follows `use` declarations across spec files. Each root spec and each file it reaches
  through `use` is parsed once (cycles allowed) and the declarations of all of them are
  merged into one `allium parse` tree, which `InstrumentGen.Schema.build/1` reads as before.
  Qualified names (`alias/Name`) become plain names once the alias is checked against the
  `use` declarations of the file that writes them. The `use` path is relative to that file.
  A name declared in two files is rejected with both files named.
  """

  import InstrumentGen.Util, only: [fail!: 1, ident_name!: 1]

  alias InstrumentGen.{Collect, Schema}

  @doc "Returns {:ok, merged_tree} or {:error, [msg]}. `root` is the repository root."
  def load(roots, allium, root) do
    st = %{done: %{}, active: MapSet.new(), decls: [], names: []}

    st = Enum.reduce(roots, st, &visit(&1, &2, root, allium))
    check_names!(st.names)

    {:ok, %{"module" => %{"declarations" => st.decls, "diagnostics" => []}}}
  catch
    {:gen_error, msg} -> {:error, [msg]}
  end

  # Post-order: a used file's declarations come before those of the file using it.
  defp visit(path, st, root, allium) do
    if Map.has_key?(st.done, path) or MapSet.member?(st.active, path) do
      st
    else
      rel = Path.relative_to(path, root)

      tree =
        case Schema.parse(path, allium) do
          {:ok, tree} -> tree
          {:error, msgs} -> fail!(Enum.join(msgs, "; "))
        end

      decls = Collect.declarations!(tree)
      aliases = aliases!(decls, path, rel)
      active = %{st | active: MapSet.put(st.active, path)}

      st =
        Enum.reduce(aliases, active, fn {_alias, target}, acc ->
          unless File.regular?(target), do: fail!("use of #{Path.relative_to(target, root)} in #{rel}: file not found")
          visit(target, acc, root, allium)
        end)

      own = for d <- decls, not match?(%{"Use" => _}, d), do: qualify(d, aliases, rel)
      names = for d <- own, name <- declared_names(d), do: {name, rel}

      %{
        st
        | active: MapSet.delete(st.active, path),
          done: Map.put(st.done, path, true),
          decls: st.decls ++ own,
          names: st.names ++ names
      }
    end
  end

  # alias => absolute path of the used file, for the `use` declarations of one file.
  defp aliases!(decls, path, rel) do
    uses = for %{"Use" => u} <- decls, do: u

    Enum.reduce(uses, %{}, fn u, acc ->
      alias_name = ident_name!(u["alias"])
      if Map.has_key?(acc, alias_name), do: fail!("alias #{alias_name} is declared twice in #{rel}")

      text = use_path!(u["path"], rel)
      Map.put(acc, alias_name, Path.expand(text, Path.dirname(path)))
    end)
  end

  defp use_path!(%{"parts" => parts}, rel) do
    texts =
      for part <- parts do
        case part do
          %{"Text" => t} when is_binary(t) -> t
          _ -> fail!("use path in #{rel} has an interpolated part; not handled")
        end
      end

    Enum.join(texts)
  end

  defp use_path!(_, rel), do: fail!("use declaration in #{rel} has no path")

  # Qualified names become plain identifiers; the qualifier must be an alias of this file.
  defp qualify(%{"QualifiedName" => q} = node, aliases, rel) when map_size(node) == 1 do
    if Map.has_key?(aliases, q["qualifier"]),
      do: %{"Ident" => Map.delete(q, "qualifier")},
      else: fail!("#{q["qualifier"]}/#{q["name"]} in #{rel}: no use declares #{q["qualifier"]}")
  end

  # `-> ois/Money` as a contract return type parses as the division (params) -> ois / Money
  # (allium parse). When the left name is a use alias, it is read as the qualified name.
  defp qualify(%{"BinaryOp" => %{"op" => "Div", "left" => %{"ProjectionMap" => p}, "right" => %{"Ident" => r}}} = node, aliases, rel)
       when map_size(node) == 1 do
    if Map.has_key?(aliases, p["field"]["name"]),
      do: qualify(%{"ProjectionMap" => %{p | "field" => r}}, aliases, rel),
      else: qualify_map(node, aliases, rel)
  end

  defp qualify(node, aliases, rel) when is_map(node), do: qualify_map(node, aliases, rel)

  defp qualify(list, aliases, rel) when is_list(list),
    do: Enum.map(list, &qualify(&1, aliases, rel))

  defp qualify(other, _aliases, _rel), do: other

  defp qualify_map(node, aliases, rel), do: Map.new(node, fn {k, v} -> {k, qualify(v, aliases, rel)} end)

  # Top-level type, enum and contract/surface names: the namespace that must not repeat across files.
  defp declared_names(%{"Block" => b}), do: [ident_name!(b["name"])]
  defp declared_names(%{"Variant" => v}), do: [ident_name!(v["name"])]
  defp declared_names(_), do: []

  defp check_names!(names) do
    names
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Enum.each(fn {name, files} ->
      case Enum.uniq(files) do
        [_one] -> :ok
        [a, b | _] -> fail!("#{name} is declared in both #{a} and #{b}; a name may be declared in one file only")
      end
    end)
  end
end
