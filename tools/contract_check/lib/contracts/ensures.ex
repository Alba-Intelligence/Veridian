# S3a: `let` bindings and the walk of an ensures down to its leaves (assignments, creations,
# emissions), compiled over the unresolved state.
# Library module of tools/contract_check (split from contracts.exs); loaded by lib/load.exs.

defmodule ContractCheck.Contracts.Ensures do
  @moduledoc false

  alias ContractCheck.Invariants, as: Inv

  # A `let`: its value is read in the state before the rule (pinned), or it cannot be read.
  def bind_let(l, env, ctx) do
    name = l["name"]["name"]

    case Inv.c(l["value"], env, ctx) do
      {:ok, ir, ty} -> Map.put(env, name, {:bound, {:pinned, ir}, ty})
      {:no, is, _} -> Map.put(env, name, {:no, [{:let, name} | is]})
    end
  end

  # Walks an ensures down to its leaves: assignments, creations, emissions.
  def walk(%{"Block" => b}, cx, ctx, r) do
    {ls, _cx, errs} =
      Enum.reduce(b["items"] || [], {[], cx, []}, fn it, {ls, cx, errs} ->
        case it do
          %{"LetExpr" => l} ->
            let_item(l, ls, cx, errs, ctx)

          %{"Let" => l} ->
            let_item(l, ls, cx, errs, ctx)

          _ ->
            {l2, e2} = walk(it, cx, ctx, r)
            {ls ++ l2, cx, errs ++ e2}
        end
      end)

    {ls, errs}
  end

  def walk(%{"Conditional" => c}, cx, ctx, r) do
    conds = Enum.map(c["branches"], & &1["condition"])

    # Parse artefact: `allium parse` attaches an `else if` / `else` to the innermost `if`, whatever
    # the indentation (dangling else). The branches of one Conditional must start in one column.
    src = ctx.spec.source
    cols = Enum.map(c["branches"], &col(src, &1["span"]["start"]))

    cols =
      case c["else_body"] do
        nil -> cols
        eb ->
          {_, v} = eb |> Map.to_list() |> hd()
          before = binary_part(src, 0, v["span"]["start"])

          case :binary.matches(before, "else") |> List.last() do
            {pos, _} -> cols ++ [col(src, pos)]
            nil -> cols
          end
      end

    cx =
      if length(Enum.uniq(cols)) > 1,
        do: %{cx | issues: cx.issues ++ [{:unsupported, "allium parse artefact: an `else` is attached to an `if` at another indentation (dangling else; branch columns #{Enum.join(cols, ", ")})"}]},
        else: cx

    {ls, errs, _} =
      Enum.reduce(c["branches"], {[], [], []}, fn br, {ls, errs, prev} ->
        g = Enum.map(prev, &{&1, false}) ++ [{br["condition"], true}]
        {l2, e2} = walk(br["body"], %{cx | guards: cx.guards ++ g}, ctx, r)
        {ls ++ l2, errs ++ e2, prev ++ [br["condition"]]}
      end)

    case c["else_body"] do
      nil -> {ls, errs}
      eb ->
        {l2, e2} = walk(eb, %{cx | guards: cx.guards ++ Enum.map(conds, &{&1, false})}, ctx, r)
        {ls ++ l2, errs ++ e2}
    end
  end

  def walk(%{"For" => f}, cx, ctx, r) do
    x = get_in(f, ["binding", "Single", "name"])

    {res, env} =
      case Inv.c(f["collection"], cx.env, ctx) do
        {:ok, ir, {:set, et}} -> {{:ok, ir}, Map.put(cx.env, x, et)}
        {:ok, _, ty} -> {{:no, [{:unsupported, "for over a value of type #{inspect(ty)}"}]}, Map.put(cx.env, x, {:no, []})}
        {:no, is, _} -> {{:no, is}, Map.put(cx.env, x, {:no, is})}
      end

    filt = if f["filter"], do: [{f["filter"], true}], else: []
    walk(f["body"], %{cx | env: env, fors: cx.fors ++ [{x, res}], guards: cx.guards ++ filt}, ctx, r)
  end

  def walk(%{"Comparison" => %{"op" => "Eq", "left" => %{"MemberAccess" => _}}} = node, cx, ctx, _r),
    do: {[leaf(cx, :assign, node, ctx, [])], []}

  def walk(%{"Call" => call} = node, cx, ctx, _r) do
    case {creation(node, ctx), call["function"]} do
      {{_ent, why}, _} -> {[leaf(cx, :creation, node, ctx, [why])], []}
      {nil, %{"Ident" => %{"name" => n}}} -> {[leaf(cx, :emission, node, ctx, [emission(n, ctx)])], []}
      {nil, %{"QualifiedName" => q}} -> {[leaf(cx, :emission, node, ctx, [emission("#{q["qualifier"]}/#{q["name"]}", ctx)])], []}
      _ -> {[leaf(cx, :other, node, ctx, [{:unsupported, "call in an ensures"}])], []}
    end
  end

  def walk(node, cx, ctx, _r) do
    {k, _} = node |> Map.to_list() |> hd()
    {[leaf(cx, :other, node, ctx, [{:unsupported, "#{k} statement in an ensures"}])], []}
  end

  # The indentation of the line holding pos.
  defp col(src, pos) do
    start =
      case :binary.matches(binary_part(src, 0, pos), "\n") |> List.last() do
        {nl, _} -> nl + 1
        nil -> 0
      end

    line = binary_part(src, start, pos - start)
    String.length(line) - String.length(String.trim_leading(line))
  end

  defp let_item(l, ls, cx, errs, ctx) do
    case creation(l["value"], ctx) do
      nil ->
        {ls, %{cx | env: bind_let(l, cx.env, ctx)}, errs}

      {ent, why} ->
        leaf = leaf(cx, :creation, l["value"], ctx, [why])
        env = Map.put(cx.env, l["name"]["name"], {:no, [{:let_creation, l["name"]["name"], ent}]})
        {ls ++ [leaf], %{cx | env: env}, errs}
    end
  end

  defp creation(%{"Call" => %{"function" => %{"MemberAccess" => %{"field" => %{"name" => "created"}, "object" => o}}}}, ctx) do
    ent =
      case o do
        %{"QualifiedName" => %{"qualifier" => q, "name" => n}} -> "#{q}/#{n}"
        %{"Ident" => %{"name" => n}} -> if(ctx.map["self_alias"], do: "#{ctx.map["self_alias"]}/#{n}", else: n)
        _ -> "?"
      end

    case (ctx.map["creations"] || %{})[ent] do
      r when is_binary(r) and r != "" -> {ent, {:creation, ent, r}}
      _ -> {ent, {:unbound, "creates #{ent}, which the mapping's creations does not list (skip with a reason)"}}
    end
  end

  defp creation(_, _), do: nil

  defp emission(n, ctx) do
    case (ctx.map["emissions"] || %{})[n] do
      r when is_binary(r) and r != "" -> {:emission, n, r}
      _ -> {:unbound, "emits #{n}, which the mapping's emissions does not list (skip with a reason)"}
    end
  end

  # A leaf: the compiled pieces (all over the unresolved state: reads are {:get, var, obj}).
  defp leaf(cx, kind, node, ctx, extra) do
    {_, v} = node |> Map.to_list() |> hd()
    text = Inv.clause(Inv.span_text(ctx.spec.source, v["span"]))
    gres = Enum.map(cx.guards, fn {g, pol} -> {Inv.c(g, cx.env, ctx), pol} end)
    gtext = Enum.map_join(cx.guards, " and ", fn {g, pol} -> (if pol, do: "", else: "not ") <> "(" <> Inv.clause(Inv.span_text(ctx.spec.source, elem(hd(Map.to_list(g)), 1)["span"])) <> ")" end)
    for_issues = cx.issues ++ for({_, {:no, is}} <- cx.fors, i <- is, do: i)
    guard_issues = for {{:no, is, _}, _} <- gres, i <- is, do: i

    base = %{kind: kind, text: text, guard_text: (if gtext == "", do: nil, else: gtext), target: nil, value: nil,
             guards: for({{:ok, ir, _}, pol} <- gres, do: if(pol, do: ir, else: {:not, ir})),
             guards_ok: guard_issues == [], fors: for({x, {:ok, s}} <- cx.fors, do: {x, s}), issues: []}

    case kind do
      :assign ->
        %{"Comparison" => %{"left" => %{"MemberAccess" => lhs}, "right" => rhs}} = node
        {target, ty, t_issues} = target(lhs, cx.env, ctx)
        # The value of an assignment to a field that cannot be read is not compiled: the target's reason stands.
        {value, v_issues} = if target, do: rhs_value(rhs, ty, target, cx.env, ctx), else: {nil, []}
        %{base | target: target, value: value, issues: Enum.uniq(for_issues ++ guard_issues ++ t_issues ++ v_issues)}

      _ ->
        %{base | issues: Enum.uniq(extra ++ for_issues)}
    end
  end

  # {{var, obj_ir} | nil, field type, issues}
  defp target(lhs, env, ctx) do
    f = lhs["field"]["name"]

    case Inv.c(lhs["object"], env, ctx) do
      {:ok, obj, {:entity, ent}} ->
        key = "#{ent}.#{f}"
        e = Inv.entity(ctx, ent)
        decl = e && Inv.field_decl(e, f)

        case {decl, ctx.map["fields"][key]} do
          {nil, _} -> {nil, :unknown, [{:unsupported, "#{f} is not a field of #{ent}"}]}
          {_, nil} -> {nil, :unknown, [{:unbound, "sets #{key}, which the mapping neither binds nor drops"}]}
          {_, %{"dropped" => r}} -> {nil, :unknown, [{:dropped, key, r}]}
          {_, %{"var" => var} = b} ->
            ty =
              cond do
                b["status_graph"] -> {:status, key}
                b["entity"] -> {:entity, b["entity"]}
                decl["type_expr"] == "Integer" -> :int
                decl["type_expr"] == "Boolean" -> :bool
                true -> {:field, key}
              end

            {{var, obj, key}, ty, []}

          {_, _} -> {nil, :unknown, [{:unsupported, "assignment to #{key}, which the mapping holds as an identity or a template"}]}
        end

      {:ok, _, ty} -> {nil, :unknown, [{:unsupported, "assignment to a field of a value of type #{inspect(ty)}"}]}
      {:no, is, _} -> {nil, :unknown, is}
    end
  end

  defp rhs_value(%{"Null" => _}, _ty, target, _env, ctx) do
    case target && ctx.map["fields"][elem(target, 2)]["none"] do
      nil when target == nil -> {nil, []}
      nil -> {nil, [{:unbound, "sets #{elem(target, 2)} to null, and the mapping names no none constant for it (D-121)"}]}
      none -> {{:const, none}, []}
    end
  end

  defp rhs_value(%{"Ident" => %{"name" => n}} = node, ty, target, env, ctx) do
    cond do
      Map.has_key?(env, n) -> value_res(Inv.c(node, env, ctx))
      # An enum value assigned to a field that cannot be read: the target's reason stands.
      target == nil -> {nil, []}
      true ->
      case Inv.value(ty, n, ctx) do
        {:ok, v} -> {v, []}
        {:error, m} -> {nil, [{:unbound, m}]}
      end
    end
  end

  defp rhs_value(node, _ty, _target, env, ctx), do: value_res(Inv.c(node, env, ctx))

  defp value_res({:ok, ir, _}), do: {ir, []}
  defp value_res({:no, is, _}), do: {nil, is}

  # Assignments that define an intermediate state: {var, obj, guards, value} or {:unknown, var, issues}.
  def updates_of(leaves) do
    for %{kind: :assign, target: {var, obj, _}} = l <- leaves do
      if l.issues == [] and l.fors == [],
        do: %{var: var, obj: obj, res: {:ok, l.guards, l.value}},
        else: %{var: var, obj: obj, res: {:no, l.issues}}
    end
  end
end
