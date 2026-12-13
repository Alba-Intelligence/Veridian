# S4 expression compiler: Allium state predicates to an IR through the mapping, with the node
# coverage. Also used by the S3a contracts.
# Library module of tools/contract_check (split from invariants.exs); loaded by lib/load.exs.

defmodule ContractCheck.Invariants.Compiler do
  @moduledoc false

  import ContractCheck.Invariants.Loader, only: [span_text: 2, clause: 1, entity: 2, field_decl: 2]

  @cmp %{"Eq" => "==", "NotEq" => "!=", "Lt" => "<", "LtEq" => "<=", "Gt" => ">", "GtEq" => ">="}
  @logic %{"And" => :and, "Or" => :or, "Implies" => :implies}

  # --- the expression compiler (state predicates) -----------------------------------------------

  # Returns {:ok, ir, type} or {:no, issues, type}. Types: {:entity, "q/E"}, {:dropped, key},
  # {:status, key}, :int, :bool, :id, :unknown. Issues: {:dropped, key, reason}, {:blackbox, name},
  # {:time}, {:unbound, msg}, {:unsupported, msg}. Every visited node is recorded for the coverage.
  def c(node, env, ctx) do
    {kind, v} = kind(node)
    {res, frag?} = c1(kind, v, env, ctx)
    Process.put(:s4_nodes, [{kind, frag?, elem(res, 0) == :ok} | Process.get(:s4_nodes, [])])
    res
  end

  # A collection node compiled by c_set directly (the `for` collection): in the fragment when bound
  # or merely unbound (a mapping gap, not a language gap).
  defp note(kind, res) do
    frag? = elem(res, 0) == :ok or Enum.all?(elem(res, 1), &match?({:unbound, _}, &1))
    Process.put(:s4_nodes, [{kind, frag?, elem(res, 0) == :ok} | Process.get(:s4_nodes, [])])
  end

  defp kind(node) when is_map(node) and map_size(node) == 1, do: node |> Map.to_list() |> hd()
  defp kind(node), do: {"?", node}

  defp text(ctx, v), do: clause(span_text(ctx.spec.source, v["span"]))

  defp c1("For", v, env, ctx) do
    case v["binding"] do
      %{"Single" => %{"name" => x}} ->
        {set_res, elem_ty} = c_set(v["collection"], env, ctx)
        if match?(%{"QualifiedName" => _}, v["collection"]), do: note("QualifiedName", set_res)
        env2 = Map.put(env, x, elem_ty)

        filter =
          case v["filter"] do
            nil -> {:ok, nil, :bool}
            f -> c(f, env2, ctx)
          end

        body = c(v["body"], env2, ctx)

        {combine([set_res, filter, body], fn [s, f, b] ->
           s = if f == nil, do: s, else: {:filter, s, x, f}
           {:forall, s, x, b}
         end, :bool), true}

      _ ->
        {{:no, [{:unsupported, "For with a non-single binding at `#{text(ctx, v)}`"}], :bool}, false}
    end
  end

  defp c1("LogicalOp", v, env, ctx) do
    case @logic[v["op"]] do
      nil ->
        {{:no, [{:unsupported, "LogicalOp #{v["op"]} at `#{text(ctx, v)}`"}], :bool}, false}

      op ->
        {combine([c(v["left"], env, ctx), c(v["right"], env, ctx)], fn [a, b] -> {op, a, b} end, :bool), true}
    end
  end

  defp c1("Not", v, env, ctx), do: {combine([c(v["operand"], env, ctx)], fn [a] -> {:not, a} end, :bool), true}

  defp c1("Comparison", v, env, ctx) do
    op = @cmp[v["op"]]
    l = v["left"]
    r = v["right"]

    cond do
      op == nil ->
        {{:no, [{:unsupported, "Comparison #{v["op"]} at `#{text(ctx, v)}`"}], :bool}, false}

      null?(r) or null?(l) ->
        side = if null?(r), do: l, else: r
        {c_null(side, op, env, ctx), true}

      literal?(r, env) or literal?(l, env) ->
        {lit, side} = if literal?(r, env), do: {r, l}, else: {l, r}
        res = c(side, env, ctx)

        {case res do
           {:ok, ir, ty} ->
             case value(ty, ident(lit), ctx) do
               {:ok, val} -> {:ok, {:cmp, op, ir, val}, :bool}
               {:error, m} -> {:no, [{:unbound, m}], :bool}
             end

           {:no, issues, _} ->
             {:no, issues, :bool}
         end, true}

      true ->
        {combine([c(l, env, ctx), c(r, env, ctx)], fn [a, b] -> {:cmp, op, a, b} end, :bool), true}
    end
  end

  defp c1(kind, v, env, ctx) when kind in ["In", "NotIn"] do
    case v["collection"] do
      %{"SetLiteral" => %{"elements" => els}} ->
        if Enum.all?(els, &literal?(&1, env)) do
          res =
            case c(v["element"], env, ctx) do
              {:ok, ir, ty} ->
                vals = Enum.map(els, &value(ty, ident(&1), ctx))

                case for({:error, m} <- vals, do: {:unbound, m}) do
                  [] -> {:ok, {:in, ir, for({:ok, x} <- vals, do: x)}, :bool}
                  errs -> {:no, errs, :bool}
                end

              {:no, issues, _} ->
                {:no, issues, :bool}
            end

          res = if kind == "NotIn", do: combine([res], fn [x] -> {:not, x} end, :bool), else: res
          {res, true}
        else
          {{:no, [{:unsupported, "#{kind} a set literal of non-values at `#{text(ctx, v)}`"}], :bool}, false}
        end

      _ ->
        {{:no, [{:unsupported, "#{kind} a collection other than a set literal at `#{text(ctx, v)}`"}], :bool}, false}
    end
  end

  defp c1("MemberAccess", v, env, ctx) do
    case v["object"] do
      %{"QualifiedName" => %{"qualifier" => q, "name" => "config"}} ->
        key = "#{q}/config.#{v["field"]["name"]}"

        {case (ctx.map["config"] || %{})[key] do
           %{"const" => k} -> {:ok, {:const, k}, :int}
           %{"dropped" => r} -> {:no, [{:dropped, key, r}], :unknown}
           _ -> {:no, [{:unbound, "reads #{key}, which the mapping does not bind to a model constant"}], :unknown}
         end, true}

      obj ->
        {field_access(c(obj, env, ctx), v["field"]["name"], v, ctx), true}
    end
  end

  defp c1("Ident", v, env, ctx) do
    case Map.fetch(env, v["name"]) do
      # S3: a `let` or a trigger parameter that compiled to an expression, or that cannot be read.
      {:ok, {:bound, ir, ty}} -> {{:ok, ir, ty}, true}
      {:ok, {:no, issues}} -> {{:no, issues, :unknown}, true}
      {:ok, ty} -> {{:ok, {:var, v["name"]}, ty}, true}
      :error -> {{:no, [{:unsupported, "identifier #{v["name"]} outside a comparison with a mapped field at `#{text(ctx, v)}`"}], :unknown}, false}
    end
  end

  defp c1("QualifiedName", v, env, ctx) do
    {res, _} = c_set(%{"QualifiedName" => v}, env, ctx)
    {res, elem(res, 0) == :ok or Enum.all?(elem(res, 1), &match?({:unbound, _}, &1))}
  end

  defp c1("Call", v, env, ctx) do
    args = for %{"Positional" => a} <- v["args"] || [], do: a

    case {v["function"], args} do
      {%{"MemberAccess" => %{"object" => obj, "field" => %{"name" => m}}}, [%{"Lambda" => lam}]} when m in ["all", "any"] ->
        case lam["param"] do
          %{"Ident" => %{"name" => x}} ->
            {set_res, elem_ty} = set_of(c(obj, env, ctx))
            body = c(lam["body"], Map.put(env, x, elem_ty), ctx)
            q = if m == "all", do: :forall, else: :exists
            {combine([set_res, body], fn [s, b] -> {q, s, x, b} end, :bool), true}

          _ ->
            {{:no, [{:unsupported, "lambda with a non-identifier parameter at `#{text(ctx, v)}`"}], :bool}, false}
        end

      {%{"Ident" => %{"name" => f}}, _} ->
        {blackbox(f, v["args"], env, ctx), false}

      _ ->
        {{:no, [{:unsupported, "call at `#{text(ctx, v)}`"}], :unknown}, false}
    end
  end

  defp c1("QualifiedCall", v, env, ctx), do: {blackbox("#{v["qualifier"]}/#{v["name"]}", v["args"], env, ctx), false}
  defp c1("Now", _v, _env, _ctx), do: {{:no, [{:time}], :unknown}, false}
  defp c1("NumberLiteral", v, _env, _ctx), do: {{:ok, {:int, v["value"]}, :int}, true}
  defp c1("BoolLiteral", v, _env, _ctx), do: {{:ok, {:bool, v["value"] == true}, :bool}, true}

  # S3: integer addition and subtraction (`attempts + 1`); both sides must be integers.
  defp c1("BinaryOp", %{"op" => op} = v, env, ctx) when op in ["Add", "Sub"] do
    tag = if op == "Add", do: :add, else: :sub

    case {c(v["left"], env, ctx), c(v["right"], env, ctx)} do
      {{:ok, a, :int}, {:ok, b, :int}} -> {{:ok, {tag, a, b}, :int}, true}
      {{:ok, _, ta}, {:ok, _, tb}} ->
        {{:no, [{:unsupported, "BinaryOp #{op} of #{inspect(ta)} and #{inspect(tb)} (integers only) at `#{text(ctx, v)}`"}], :unknown}, false}
      {l, r} -> {combine([l, r], fn _ -> nil end, :int), true}
    end
  end

  defp c1("BinaryOp", v, _env, ctx),
    do: {{:no, [{:unsupported, "BinaryOp #{v["op"]} at `#{text(ctx, v)}`"}], :unknown}, false}

  # S3: `exists x` is outside the fragment, but an operand that cannot be read reports its own reason.
  defp c1("Exists", v, env, ctx) do
    case c(v["operand"], env, ctx) do
      {:no, issues, _} -> {{:no, issues, :bool}, true}
      _ -> {{:no, [{:unsupported, "exists at `#{text(ctx, v)}`"}], :bool}, false}
    end
  end

  defp c1(kind, v, _env, ctx) do
    where = if is_map(v), do: " at `#{text(ctx, v)}`", else: ""
    {{:no, [{:unsupported, "#{kind}#{where}"}], :unknown}, false}
  end

  # Arguments of a black box are still read: an unbound field there is a mapping error.
  defp blackbox(name, args, env, ctx) do
    arg_issues =
      for %{"Positional" => a} <- args || [], {:no, is, _} <- [c(a, env, ctx)], i <- is, do: i

    {:no, [{:blackbox, name} | arg_issues], :unknown}
  end

  defp c_set(%{"QualifiedName" => %{"qualifier" => q, "name" => n}} = node, _env, ctx) do
    key = "#{q}/#{n}"
    v = node["QualifiedName"]

    case ctx.map["collections"][key] do
      %{"set" => s, "entity" => e} ->
        {{:ok, {:raw, s}, {:set, {:entity, e}}}, {:entity, e}}

      _ ->
        if ctx.models[q] && Enum.any?(Map.keys(ctx.models[q].entities), &plural?(&1, n)) do
          {{:no, [{:unbound, "reads the entity collection #{key}, which the mapping does not bind"}], :unknown}, :unknown}
        else
          {{:no, [{:unsupported, "collection #{key} at `#{text(ctx, v)}`"}], :unknown}, :unknown}
        end
    end
  end

  defp c_set(node, env, ctx), do: set_of(c(node, env, ctx))

  defp set_of({:ok, ir, {:set, et}}), do: {{:ok, ir, {:set, et}}, et}
  defp set_of({:no, is, {:dropped, k}}), do: {{:no, is, {:dropped, k}}, {:dropped, k}}
  defp set_of({:no, is, _}), do: {{:no, is, :unknown}, :unknown}
  defp set_of({:ok, _ir, ty}), do: {{:no, [{:unsupported, "quantification over a value of type #{inspect(ty)}"}], :unknown}, :unknown}

  defp plural?(e, n), do: n in [e <> "s", e <> "es", String.replace_suffix(e, "y", "ies")]

  defp field_access({:no, issues, {:dropped, k}}, _f, _v, _ctx), do: {:no, issues, {:dropped, k}}
  defp field_access({:no, issues, _}, _f, _v, _ctx), do: {:no, issues, :unknown}

  # A variable bound over a dropped field (v in n.inputs): its fields are covered by that drop.
  defp field_access({:ok, _obj, {:dropped, k}}, _f, _v, ctx),
    do: {:no, [{:dropped, k, ctx.map["fields"][k]["dropped"]}], {:dropped, k}}

  defp field_access({:ok, obj, {:entity, ent}}, f, v, ctx) do
    key = "#{ent}.#{f}"
    e = entity(ctx, ent)
    decl = e && field_decl(e, f)

    derived = Map.get(ctx, :derived, %{})[key]

    case {decl, ctx.map["fields"][key]} do
      # S3: a derived value (entity item `name: expression`) is inlined with `this` bound to obj.
      {nil, _} when derived != nil ->
        derived.(obj)

      {nil, _} ->
        {:no, [{:unsupported, "#{f} is not a field of #{ent} at `#{text(ctx, v)}`"}], :unknown}

      {_, %{"quint" => t} = b} ->
        {:ok, {:tmpl, t, obj}, if(b["entity"], do: {:entity, b["entity"]}, else: {:field, key})}

      {_, nil} ->
        {:no, [{:unbound, "reads #{key}, which the mapping neither binds nor drops"}], :unknown}

      {_, %{"dropped" => r}} ->
        {:no, [{:dropped, key, r}], {:dropped, key}}

      {_, %{"identity" => _}} ->
        {:ok, obj, :id}

      {d, %{"var" => var} = b} ->
        ty =
          cond do
            b["entity"] -> {:entity, b["entity"]}
            b["status_graph"] -> {:status, key}
            d["type_expr"] in ["Integer"] -> :int
            d["type_expr"] in ["Boolean"] -> :bool
            true -> {:field, key}
          end

        {:ok, {:get, var, obj}, ty}
    end
  end

  defp field_access({:ok, _obj, ty}, f, v, ctx),
    do: {:no, [{:unsupported, "field #{f} of a value of type #{inspect(ty)} at `#{text(ctx, v)}`"}], :unknown}

  defp c_null(side, op, env, ctx) do
    case {side, c(side, env, ctx)} do
      {_, {:no, issues, _}} ->
        {:no, issues, :bool}

      {%{"MemberAccess" => m}, {:ok, ir, _}} ->
        key = field_key(m, env)

        case key && ctx.map["fields"][key] do
          %{"none" => none} -> {:ok, {:cmp, op, ir, {:const, none}}, :bool}
          _ -> {:no, [{:unbound, "compares #{key || "a value"} with null, and the mapping names no none constant for it (D-121)"}], :bool}
        end

      _ ->
        {:no, [{:unsupported, "null compared with a value that is not a field"}], :bool}
    end
  end

  defp field_key(%{"object" => %{"Ident" => %{"name" => x}}, "field" => %{"name" => f}}, env) do
    case env[x] do
      {:entity, e} -> "#{e}.#{f}"
      _ -> nil
    end
  end

  defp field_key(_, _), do: nil

  defp null?(%{"Null" => _}), do: true
  defp null?(_), do: false

  # A bare identifier with no binding: an enum value, typed by the other side of the comparison.
  defp literal?(%{"Ident" => %{"name" => n}}, env), do: not Map.has_key?(env, n)
  defp literal?(_, _), do: false
  defp ident(%{"Ident" => %{"name" => n}}), do: n

  def value({:status, key}, lit, ctx) do
    graph = ctx.map["fields"][key]["status_graph"]

    case get_in(ctx.statuses, [graph, "variants", lit]) do
      nil -> {:error, "value #{lit} of #{key} has no variant in #{ctx.map["statuses_from"]} (#{graph})"}
      v -> {:ok, {:variant, v}}
    end
  end

  def value(ty, lit, _ctx), do: {:error, "value #{lit} compared with a value of type #{inspect(ty)}, which has no value mapping"}

  defp combine(results, f, ty) do
    case for({:no, is, _} <- results, i <- is, do: i) do
      [] -> {:ok, f.(Enum.map(results, &elem(&1, 1))), ty}
      issues -> {:no, issues, ty}
    end
  end
end
