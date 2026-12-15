defmodule InstrumentGen.Collect do
  @moduledoc """
  Pass A of the schema reader: walks the declarations of the `allium parse` tree and
  collects enums, types (with their raw fields), invariants, contracts and surfaces.
  Names are not resolved here (`InstrumentGen.Schema` does that). Every item and
  clause is either read or rejected; the ignored ones are listed in this module.
  """

  import InstrumentGen.Util, only: [fail!: 1, tagged!: 2, expect!: 3, ident_name!: 1, julia_member: 1]

  # Deliberately not generated: actors, and surface clauses facing / exposes / identified_by.
  @ignored_declarations ~w(Actor)
  @ignored_clauses ~w(facing exposes identified_by)

  def empty, do: %{enums: [], types: [], invs: [], contracts: [], surfaces: []}

  def reverse(acc), do: Map.new(acc, fn {k, v} -> {k, Enum.reverse(v)} end)

  def declarations!(tree) do
    module = tree["module"] || fail!("allium parse output has no module")

    case module["diagnostics"] do
      d when d in [nil, []] -> :ok
      d -> fail!("allium parse reports diagnostics: #{JSON.encode!(d)}")
    end

    module["declarations"] || []
  end

  def collect(decl, acc) do
    case tagged!(decl, "declaration") do
      {"Block", %{"kind" => kind} = b} ->
        block(kind, b, acc)

      {"Variant", v} ->
        name = ident_name!(v["name"])
        {parent, fields} = base!(v["base"], name)
        if v["items"] not in [nil, []], do: fail!("variant #{name} has items; not handled")
        add(acc, :types, %{name: name, kind: :variant, parent: parent, fields: fields})

      {"Invariant", i} ->
        top_invariant!(i, acc)

      {tag, _} ->
        fail!("unhandled declaration #{tag}")
    end
  end

  defp block("Enum", b, acc) do
    name = ident_name!(b["name"])

    members =
      for item <- items(b, name) do
        case item do
          {"EnumVariant", %{"name" => n}} -> {ident_name!(n), julia_member(ident_name!(n))}
          {tag, _} -> fail!("unhandled item #{tag} in enum #{name}")
        end
      end

    add(acc, :enums, {name, members})
  end

  defp block("Value", b, acc) do
    name = ident_name!(b["name"])
    fields = for {"Assignment", a} <- items(b, name), do: {ident_name!(a["name"]), tagged!(a["value"], "value of #{name}")}
    if Enum.count(items(b, name)) != length(fields), do: fail!("value #{name} has a non-field item")
    add(acc, :types, %{name: name, kind: :value, parent: nil, fields: fields})
  end

  defp block("Entity", b, acc) do
    name = ident_name!(b["name"])

    {fields, invs} =
      Enum.reduce(items(b, name), {[], []}, fn
        {"Assignment", a}, {fs, is} ->
          {[{ident_name!(a["name"]), tagged!(a["value"], "value of #{name}")} | fs], is}

        {"InvariantBlock", i}, {fs, is} ->
          inv = %{name: ident_name!(i["name"]), owner: name, element: nil, binding: nil, body: tagged!(i["body"], "invariant in #{name}")}
          {fs, [inv | is]}

        {tag, _}, _ ->
          fail!("unhandled item #{tag} in entity #{name}")
      end)

    acc
    |> add(:types, %{name: name, kind: :entity, parent: nil, fields: Enum.reverse(fields)})
    |> then(fn a -> Enum.reduce(Enum.reverse(invs), a, &add(&2, :invs, &1)) end)
  end

  defp block("Contract", b, acc) do
    name = ident_name!(b["name"])

    fns =
      for {"Assignment", a} <- items(b, name) do
        {ident_name!(a["name"]), tagged!(a["value"], "function of #{name}")}
      end

    add(acc, :contracts, %{name: name, items: fns})
  end

  defp block("Surface", b, acc) do
    name = ident_name!(b["name"])

    Enum.reduce(items(b, name), add(acc, :surfaces, %{name: name, context: nil, contracts: []}), fn
      {"Clause", %{"keyword" => kw}}, a when kw in @ignored_clauses ->
        a

      {"Clause", %{"keyword" => "context", "value" => v}}, a ->
        bnd = expect!(tagged!(v, "context of #{name}"), "Binding", "context of #{name}")
        t = expect!(tagged!(bnd["value"], "context of #{name}"), "Ident", "context of #{name}")
        ctx = {ident_name!(bnd["name"]), ident_name!(t)}
        update_surface(a, name, fn s -> %{s | context: ctx} end)

      {"ContractsClause", %{"entries" => entries}}, a ->
        names =
          for e <- entries do
            if e["direction"] != "Fulfils" or e["qualifier"] != nil,
              do: fail!("unhandled contract clause in surface #{name}")

            ident_name!(e["name"])
          end

        update_surface(a, name, fn s -> %{s | contracts: s.contracts ++ names} end)

      {tag, _}, _ ->
        fail!("unhandled clause #{tag} in surface #{name}")
    end)
  end

  defp block(kind, b, acc) when kind in @ignored_declarations do
    name = ident_name!(b["name"])

    for item <- items(b, name) do
      case item do
        {"Clause", %{"keyword" => kw}} when kw in @ignored_clauses -> :ok
        {tag, _} -> fail!("unhandled clause #{tag} in #{kind} #{name}")
      end
    end

    acc
  end

  defp block(kind, b, _acc) do
    fail!("unhandled declaration kind #{kind} (#{ident_name!(b["name"])})")
  end

  defp update_surface(acc, name, fun) do
    Map.update!(acc, :surfaces, fn list ->
      Enum.map(list, fn s -> if s.name == name, do: fun.(s), else: s end)
    end)
  end

  defp items(b, owner) do
    for item <- b["items"] || [] do
      tagged!(item["kind"], "item of #{owner}")
    end
  end

  defp base!(nil, name), do: fail!("variant #{name} has no base")

  defp base!(base, name) do
    case tagged!(base, "base of #{name}") do
      {"JoinLookup", j} ->
        parent = ident_name!(expect!(tagged!(j["entity"], "base of #{name}"), "Ident", "base of #{name}"))

        fields =
          for f <- j["fields"] || [] do
            {ident_name!(f["field"]), tagged!(f["value"], "value of #{name}.#{ident_name!(f["field"])}")}
          end

        {parent, fields}

      {tag, _} ->
        fail!("unhandled base #{tag} of #{name}")
    end
  end

  defp top_invariant!(i, acc) do
    name = ident_name!(i["name"])
    where = "top-level invariant #{name}"
    f = expect!(tagged!(i["body"], where), "For", where)
    bnd = expect!(tagged!(f["binding"], where), "Single", where)
    if f["filter"] != nil, do: fail!("filter in invariant #{name} is not handled")
    coll = ident_name!(expect!(tagged!(f["collection"], where), "Ident", where))

    unless String.ends_with?(coll, "s"),
      do: fail!("unknown collection #{coll} in invariant #{name}")

    element = String.slice(coll, 0..-2//1)

    add(acc, :invs, %{
      name: name,
      owner: nil,
      element: element,
      binding: ident_name!(bnd),
      body: tagged!(f["body"], "body of invariant #{name}")
    })
  end

  defp add(acc, key, item), do: Map.update!(acc, key, &[item | &1])
end
