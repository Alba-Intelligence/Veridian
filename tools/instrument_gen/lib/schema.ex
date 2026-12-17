defmodule InstrumentGen.Schema do
  @moduledoc """
  Reads the `allium parse` syntax tree of an instrument spec into a model. Every
  construct is either read or rejected, never skipped. An unhandled construct, an
  unresolved name or a broken variant listing stops the run with a message that
  names the offender. `fail!/1` throws; `build/1` turns the throw into an error.

  Model:
    types:      %{name => %{name, kind: :entity | :variant | :value, parent, own: [field]}}
    type_order: [name] in declaration order
    enums:      [{name, [{spec_name, julia_name}]}] (named first, then inline)
    invariants: [inv] in declaration order
    contracts:  [%{name, fns: [fn]}]
    functions:  %{fn_name => fn}
    surfaces:   [%{name, context: {var, type} | nil, contracts: [name]}]
  Field: %{name, ref: ref | nil, listing: [variant] | nil} (listing = discriminator)
  Ref:   {:builtin, atom} | {:named, name} | {:enum, name} | {:list, ref}
  Inv:   %{name, owner: type | nil, element: type | nil, binding: var | nil, body: node}
  """

  import InstrumentGen.Util

  @builtins %{
    "Decimal" => :decimal,
    "Timestamp" => :timestamp,
    "String" => :string,
    "Integer" => :integer,
    "Boolean" => :boolean
  }


  # Module-level names the generated file relies on; a spec name may not reuse them.
  @reserved ~w(validate capabilities missing_implementations INVARIANTS REQUIRED_CAPABILITIES
    REQUIRED_FUNCTIONS Date Dates String Vector Float64 Int Bool Tuple Function DataType Real)


  @doc "Runs `allium parse` on the spec and decodes its JSON syntax tree."
  def parse(spec, allium) do
    if System.find_executable(allium) == nil do
      {:error, ["allium CLI not found on PATH (#{allium}); nothing generated"]}
    else
      case System.cmd(allium, ["parse", spec]) do
        {out, 0} ->
          case JSON.decode(out) do
            {:ok, tree} -> {:ok, tree}
            _ -> {:error, ["allium parse did not print JSON for #{spec}"]}
          end

        {_out, code} ->
          {:error, ["allium parse failed on #{spec} (exit #{code})"]}
      end
    end
  end

  @doc "Builds the model from a decoded syntax tree. Returns {:ok, model} or {:error, [msg]}."
  def build(tree) do
    {:ok, build!(tree)}
  catch
    {:gen_error, msg} -> {:error, [msg]}
  end

  # --- queries for the renderer and the expression translator ---

  def ancestors(model, t) do
    case model.types[t].parent do
      nil -> [t]
      p -> ancestors(model, p) ++ [t]
    end
  end

  def children(model, t), do: for(n <- model.type_order, model.types[n].parent == t, do: n)

  def abstract?(model, t), do: children(model, t) != []

  def subtype?(model, sub, sup), do: sup in ancestors(model, sub)

  # Entity and variant types without subtypes: the types an instrument can be.
  def concrete_instruments(model) do
    for n <- model.type_order,
        model.types[n].kind != :value,
        not abstract?(model, n),
        do: n
  end

  # Fields of a type and its ancestors, root first, discriminators included.
  def fields_of(model, t), do: model |> ancestors(t) |> Enum.flat_map(&model.types[&1].own)

  def struct_fields(model, t), do: Enum.filter(fields_of(model, t), &is_nil(&1.listing))

  # The types a ref names (through lists), without the builtins and enums.
  def named({:named, n}), do: [n]
  def named({:list, r}), do: named(r)
  def named(_), do: []

  # A field typed by an abstract instrument type (`underlying: RatesInstrument`) is a type
  # parameter of its struct, bounded by that type (composed-instruments.md section 4.5).
  # Only a variant may have one (section 4.1); check_parts! refuses it on an entity.
  # One such field is U; several are U1, U2, ... in field order. Returns [{"U", {field, bound}}].
  def type_params(model, t) do
    parts =
      for f <- struct_fields(model, t), model.types[t].kind == :variant, abstract_part?(model, f),
          do: {f.name, named(f.ref) |> hd()}

    names =
      case parts do
        [] -> []
        [_one] -> ["U"]
        _many -> for i <- 1..length(parts), do: "U#{i}"
      end

    Enum.zip(names, parts)
  end

  defp abstract_part?(model, %{ref: {:named, n}}), do: model.types[n].kind != :value and abstract?(model, n)
  defp abstract_part?(_model, _field), do: false

  # --- pass A lives in InstrumentGen.Collect ---

  defp build!(tree) do
    acc = tree |> InstrumentGen.Collect.declarations!() |> Enum.reduce(InstrumentGen.Collect.empty(), &InstrumentGen.Collect.collect/2)
    resolve!(InstrumentGen.Collect.reverse(acc))
  end

  # --- pass B: resolve names and variant listings ---

  defp resolve!(acc) do
    raw = acc.types
    names = Enum.map(raw, & &1.name)
    dedupe!(names, "declared twice")
    dedupe!(Enum.map(acc.enums, &elem(&1, 0)), "declared twice")

    kinds = Map.new(raw, &{&1.name, {&1.kind, &1.parent}})
    enums = Map.new(acc.enums)
    st = %{kinds: kinds, enums: enums, inline: []}

    {types, st} = Enum.map_reduce(raw, st, &resolve_type!/2)
    types = Map.new(types, &{&1.name, &1})
    model = %{types: types, type_order: names}

    check_listings!(model)
    check_parts!(model)

    invariants = Enum.map(acc.invs, &check_invariant!(&1, model))
    dedupe!(Enum.map(invariants, & &1.name), "invariant declared twice")

    contracts = Enum.map(acc.contracts, &contract!(&1, st))
    # One name may be declared by several contracts when their first parameters are
    # instrument types with no concrete type in common (Valuation for RatesInstrument,
    # SwaptionValuation for Swaption). Calls to such a name are ambiguous and are refused.
    functions = Enum.group_by(for(c <- contracts, f <- c.fns, do: f), & &1.name)
    for {name, fns} <- functions, length(fns) > 1, do: check_shared!(model, name, fns)

    surfaces = Enum.map(acc.surfaces, &surface!(&1, st, contracts))

    # A contract that declares functions is an obligation: some surface must fulfil it.
    fulfilled = surfaces |> Enum.flat_map(& &1.contracts) |> MapSet.new()

    for c <- contracts, c.fns != [], not MapSet.member?(fulfilled, c.name),
      do: fail!("contract #{c.name} declares functions but no surface fulfils it")

    named_enums = Enum.map(acc.enums, &elem(&1, 0))
    enum_list = Enum.map(named_enums ++ Enum.reverse(st.inline), &{&1, st.enums[&1]})
    members = for {_, ms} <- enum_list, {_, j} <- ms, do: j

    dedupe!(
      names ++ Enum.map(enum_list, &elem(&1, 0)) ++ members ++ Map.keys(functions) ++ @reserved,
      "Julia name declared twice"
    )

    %{
      types: types,
      type_order: names,
      enums: enum_list,
      invariants: invariants,
      contracts: contracts,
      functions: functions,
      surfaces: surfaces
    }
  end

  defp dedupe!(names, what) do
    case names -- Enum.uniq(names) do
      [dup | _] -> fail!("#{dup} is #{what}")
      [] -> :ok
    end
  end

  defp resolve_type!(t, st) do
    if t.parent do
      case st.kinds[t.parent] do
        {k, _} when k in [:entity, :variant] -> :ok
        _ -> fail!("variant #{t.name} extends #{t.parent}, which is not a declared entity or variant")
      end
    end

    {own, st} = Enum.map_reduce(t.fields, st, fn {f, v}, st -> field!(t.name, f, v, st) end)
    {%{name: t.name, kind: t.kind, parent: t.parent, own: own}, st}
  end

  defp field!(owner, fname, v, st) do
    where = "#{owner}.#{fname}"

    case v do
      {"Ident", p} ->
        n = ident_name!(p)

        case st.kinds[n] do
          {:variant, ^owner} -> {%{name: fname, ref: nil, listing: [n]}, st}
          _ -> {%{name: fname, ref: classify!(n, where, st), listing: nil}, st}
        end

      {"Pipe", _} ->
        pipe!(owner, fname, v, st)

      {"GenericType", %{"name" => nm, "args" => [arg]}} ->
        case tagged!(nm, "type of #{where}") do
          {"Ident", %{"name" => "List"}} -> {%{name: fname, ref: {:list, simple!(arg, where, st)}, listing: nil}, st}
          _ -> fail!("unhandled generic type in #{where}")
        end

      {tag, _} ->
        fail!("unhandled field type #{tag} in #{where}")
    end
  end

  defp pipe!(owner, fname, v, st) do
    where = "#{owner}.#{fname}"
    names = pipe_names!(v)
    variant? = fn n -> match?({:variant, _}, st.kinds[n]) end

    cond do
      Enum.all?(names, variant?) ->
        case Enum.reject(names, &match?({:variant, ^owner}, st.kinds[&1])) do
          [] -> {%{name: fname, ref: nil, listing: names}, st}
          bad -> fail!("#{where} lists #{Enum.join(bad, ", ")}, which is not a variant of #{owner}")
        end

      Enum.any?(names, variant?) ->
        bad = Enum.reject(names, variant?)
        fail!("#{where} lists #{Enum.join(bad, ", ")}, which is not a declared variant")

      Enum.any?(names, &(Map.has_key?(st.kinds, &1) or Map.has_key?(@builtins, &1))) ->
        fail!("#{where} mixes enum values with type names")

      true ->
        ename = String.upcase(String.first(fname)) <> String.slice(fname, 1..-1//1)
        members = Enum.map(names, &{&1, julia_member(&1)})

        cond do
          st.enums[ename] == nil ->
            st = %{st | enums: Map.put(st.enums, ename, members), inline: [ename | st.inline]}
            {%{name: fname, ref: {:enum, ename}, listing: nil}, st}

          st.enums[ename] == members ->
            {%{name: fname, ref: {:enum, ename}, listing: nil}, st}

          true ->
            fail!("inline enum #{ename} (#{where}) clashes with another enum of the same name")
        end
    end
  end

  defp pipe_names!({"Pipe", %{"left" => l, "right" => r}}),
    do: pipe_names!(tagged!(l, "pipe")) ++ pipe_names!(tagged!(r, "pipe"))

  defp pipe_names!({"Ident", p}), do: [ident_name!(p)]
  defp pipe_names!({tag, _}), do: fail!("unhandled pipe member #{tag}")

  defp simple!(node, where, st) do
    case tagged!(node, "type in #{where}") do
      {"Ident", p} -> classify!(ident_name!(p), where, st)
      {tag, _} -> fail!("unhandled type #{tag} in #{where}")
    end
  end

  defp classify!(n, where, st) do
    cond do
      Map.has_key?(@builtins, n) -> {:builtin, @builtins[n]}
      Map.has_key?(st.enums, n) -> {:enum, n}
      Map.has_key?(st.kinds, n) -> {:named, n}
      true -> fail!("unresolved type #{n} in #{where}")
    end
  end

  # Every declared subtype must be listed by its parent's discriminator, and every
  # listed name must be a subtype. Discriminators are not struct fields.
  defp check_listings!(model) do
    for t <- model.type_order do
      listed = for f <- model.types[t].own, f.listing, n <- f.listing, do: n
      kids = children(model, t)

      case kids -- listed do
        [k | _] -> fail!("variant #{k} of #{t} is declared but not listed by a discriminator of #{t}")
        [] -> :ok
      end

      case listed -- kids do
        [l | _] -> fail!("#{l} is listed by #{t} but is not a variant of #{t}")
        [] -> :ok
      end
    end
  end

  # A direct field of a variant typed by an abstract instrument type (`underlying:
  # RatesInstrument`) is a type parameter of the struct (composed-instruments.md section 4.5).
  # An entity cannot have one (section 4.1). A list of abstract parts is refused: the element
  # type is not fixed by a parameter. A value cannot hold an entity or an abstract type.
  defp check_parts!(model) do
    for t <- model.type_order, f <- model.types[t].own, f.ref != nil do
      for n <- named_refs(f.ref) do
        target = model.types[n]

        cond do
          model.types[t].kind == :value and target.kind != :value ->
            fail!("value #{t}.#{f.name} refers to #{n}; a value may refer only to values, enums and builtins")

          model.types[t].kind == :entity and target.kind != :value and abstract?(model, n) ->
            fail!(
              "entity #{t}.#{f.name} is typed by abstract #{n}; only a direct field of a variant " <>
                "may be (composed-instruments.md section 4.1)"
            )

          target.kind != :value and abstract?(model, n) and not match?({:named, _}, f.ref) ->
            fail!("field #{t}.#{f.name} is a list of abstract type #{n}; not supported")

          true ->
            :ok
        end
      end
    end
  end

  defp named_refs({:named, n}), do: [n]
  defp named_refs({:list, r}), do: named_refs(r)
  defp named_refs(_), do: []

  defp check_invariant!(inv, model) do
    case {inv.owner, inv.element} do
      {nil, e} ->
        if model.types[e] == nil or model.types[e].kind == :value,
          do: fail!("unknown collection #{e}s in invariant #{inv.name}")

      {o, nil} ->
        if model.types[o] == nil, do: fail!("invariant #{inv.name} owner #{o} is not declared")
    end

    inv
  end

  defp contract!(%{name: cname, items: items}, st) do
    fns = Enum.map(items, &contract_fn!(cname, &1, st))
    %{name: cname, fns: fns}
  end

  defp contract_fn!(cname, {fname, value}, st) do
    where = "#{cname}.#{fname}"

    {proj, ret} =
      case value do
        {"ProjectionMap", p} ->
          {p, classify!(ident_name!(p["field"]), where, st)}

        {"GenericType", %{"name" => nm, "args" => [arg]}} ->
          case tagged!(nm, "function of #{where}") do
            {"ProjectionMap", p} ->
              if ident_name!(p["field"]) != "List", do: fail!("unhandled return type in #{where}")
              {p, {:list, simple!(arg, where, st)}}

            _ ->
              fail!("unhandled function type in #{where}")
          end

        _ ->
          fail!("unhandled function declaration #{where}")
      end

    blk = expect!(tagged!(proj["source"], "parameters of #{where}"), "Block", where)

    params =
      for item <- blk["items"] do
        bnd = expect!(tagged!(item, "parameter of #{where}"), "Binding", where)
        {ident_name!(bnd["name"]), param_type!(bnd["value"], where, st)}
      end

    %{name: fname, contract: cname, params: params, ret: ret}
  end

  # A parameter is a simple type or List<simple type>; any other generic is rejected.
  defp param_type!(node, where, st) do
    case tagged!(node, "parameter type in #{where}") do
      {"GenericType", %{"name" => nm, "args" => [arg]}} ->
        case tagged!(nm, "parameter type of #{where}") do
          {"Ident", %{"name" => "List"}} -> {:list, simple!(arg, where, st)}
          _ -> fail!("unhandled generic parameter type in #{where}")
        end

      _ ->
        simple!(node, where, st)
    end
  end

  # Every pair of declarations of one name needs instrument first parameters whose
  # concrete types are disjoint. Same type, or an ancestor and a descendant, overlap.
  defp check_shared!(model, name, fns) do
    for {a, i} <- Enum.with_index(fns), {b, j} <- Enum.with_index(fns), i < j do
      ta = first_instrument(model, a)
      tb = first_instrument(model, b)
      where = "#{name} is declared by #{a.contract} and #{b.contract}"

      cond do
        ta == nil or tb == nil ->
          fail!("#{where}; a name shared by two contracts needs instrument types as first parameters")

        overlap?(model, ta, tb) ->
          fail!("#{where} with overlapping instrument types (#{ta}, #{tb})")

        true ->
          :ok
      end
    end
  end

  defp first_instrument(model, %{params: [{_, {:named, p}} | _]}),
    do: if(model.types[p].kind != :value, do: p)

  defp first_instrument(_model, _fn), do: nil

  defp overlap?(model, a, b) do
    Enum.any?(concrete_instruments(model), &(subtype?(model, &1, a) and subtype?(model, &1, b)))
  end

  defp surface!(s, st, contracts) do
    names = Enum.map(contracts, & &1.name)

    for c <- s.contracts, c not in names,
      do: fail!("fulfils #{c} in surface #{s.name}, which is not a declared contract")

    case s.context do
      nil -> :ok
      {_var, t} ->
        case st.kinds[t] do
          {k, _} when k in [:entity, :variant] ->
            :ok

          _ ->
            fail!("context of #{s.name} is #{t}, which is not an entity or variant; a surface context must be an instrument type")
        end
    end

    s
  end
end
