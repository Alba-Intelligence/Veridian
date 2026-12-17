defmodule InstrumentGen.Expr do
  @moduledoc """
  Translates an invariant body into Julia boolean code over the variable `x`, and
  type-checks it on the way.

  A bare name is a binding of a top-level invariant, or a field of the owner of an
  entity invariant, or an enum literal of the enum the other operand has. A member
  access must resolve through the field types of the model; a discriminator is not
  a generated field and is rejected. A call must name a declared contract function
  with the declared arity and argument types. Comparison operands must have the same
  type; ordering operators take numbers or dates only; logical operands are Boolean.
  Anything else is rejected with the offending expression.
  """

  import InstrumentGen.Util, only: [fail!: 1, tagged!: 2, expect!: 3, ident_name!: 1]
  import InstrumentGen.Schema, only: [fields_of: 2]

  # Operator names as `allium parse` writes them.
  @symbols %{"Eq" => "==", "NotEq" => "!=", "Gt" => ">", "Lt" => "<", "GtEq" => ">=", "LtEq" => "<="}
  @ordering ~w(Gt Lt GtEq LtEq)
  @leaves ~w(MemberAccess Ident NumberLiteral StringLiteral BacktickLiteral)

  @doc "Julia boolean code for an invariant; `x` is the value being validated."
  def invariant(inv, model) do
    env = %{model: model, inv: inv.name, self: inv.owner, bindings: bindings(inv)}

    case expr(inv.body, env) do
      {code, :boolean} -> code
      {code, t} -> fail!("invariant #{inv.name} body #{code} is #{describe(t)}, not Boolean")
    end
  end

  defp bindings(%{element: nil}), do: %{}
  defp bindings(%{binding: var, element: el}), do: %{var => {"x", {:named, el}}}

  # Every expression returns {julia_code, type}; type is a normalised type (see typeof/1).
  defp expr({"Comparison", p}, env) do
    sym = Map.get(@symbols, p["op"]) || fail!("unhandled comparison operator #{p["op"]} in #{where(env)}")
    l = operand(node(p["left"], env), env)
    r = operand(node(p["right"], env), env)
    {lc, lt, rc, rt} = resolve_pair(l, r, env)
    check_comparable!({lc, typeof(lt)}, sym, {rc, typeof(rt)}, p["op"], env)
    {"(#{lc} #{sym} #{rc})", :boolean}
  end

  defp expr({"LogicalOp", p}, env) do
    {l, lt} = expr(node(p["left"], env), env)
    {r, rt} = expr(node(p["right"], env), env)
    require_boolean!(l, lt, env)
    require_boolean!(r, rt, env)

    code =
      case p["op"] do
        "Implies" -> "(!(#{l}) || #{r})"
        "And" -> "(#{l} && #{r})"
        "Or" -> "(#{l} || #{r})"
        op -> fail!("unhandled logical operator #{op} in #{where(env)}")
      end

    {code, :boolean}
  end

  defp expr({"Call", p}, env), do: call(p, env)

  # A leaf used where a Boolean is needed: its type is reported by the caller.
  defp expr({tag, _} = n, env) when tag in @leaves do
    case operand(n, env) do
      {:ok, code, t} -> {code, typeof(t)}
      {:literal, name} -> fail!("unknown identifier #{name} in #{where(env)}")
    end
  end

  defp expr({tag, _}, env), do: fail!("unhandled expression #{tag} in #{where(env)}")

  defp call(p, env) do
    fname =
      case node(p["function"], env) do
        {"Ident", f} -> ident_name!(f)
        {tag, _} -> fail!("unhandled function form #{tag} in #{where(env)}")
      end

    fn_def =
      case env.model.functions[fname] do
        [one] -> one
        [_, _ | _] -> fail!("call to #{fname}, which two contracts declare; the call is ambiguous in #{where(env)}")
        nil -> fail!("call to #{fname}, which no contract declares, in #{where(env)}")
      end

    args =
      for a <- p["args"] do
        arg = expect!(tagged!(a, where(env)), "Positional", where(env))

        case operand(node(arg, env), env) do
          {:ok, code, t} -> {code, typeof(t)}
          {:literal, n} -> fail!("unknown identifier #{n} in #{where(env)}")
        end
      end

    if length(args) != length(fn_def.params),
      do: fail!("call to #{fname} with #{length(args)} arguments; its contract declares #{length(fn_def.params)} in #{where(env)}")

    args
    |> Enum.zip(fn_def.params)
    |> Enum.with_index(1)
    |> Enum.each(fn {{{code, got}, {_pname, pref}}, i} ->
      expected = typeof(pref)

      got == expected or
        fail!("argument #{i} of #{fname} is #{code} (#{describe(got)}), expected #{describe(expected)} in #{where(env)}")
    end)

    {"#{fname}(#{Enum.map_join(args, ", ", &elem(&1, 0))})", typeof(fn_def.ret)}
  end

  # An operand is {:ok, code, type}, or {:literal, name} for a name that only an enum
  # literal can give, resolved against the type of the other operand.
  defp operand({"Ident", p}, env) do
    n = ident_name!(p)

    cond do
      Map.has_key?(env.bindings, n) ->
        {code, t} = env.bindings[n]
        {:ok, code, t}

      env.self != nil and Enum.any?(fields_of(env.model, env.self), &(&1.name == n)) ->
        member({:ok, "x", {:named, env.self}}, n, env)

      true ->
        {:literal, n}
    end
  end

  defp operand({"BacktickLiteral", p}, _env), do: {:literal, p["value"]}
  defp operand({"NumberLiteral", p}, _env), do: {:ok, p["value"], :number}
  defp operand({"StringLiteral", %{"parts" => []}}, _env), do: {:ok, "\"\"", :string}

  defp operand({"MemberAccess", p}, env) do
    obj = operand(node(p["object"], env), env)
    member(obj, ident_name!(p["field"]), env)
  end

  defp operand({tag, _}, env), do: fail!("unhandled operand #{tag} in #{where(env)}")

  defp member({:literal, n}, _field, env), do: fail!("unknown identifier #{n} in #{where(env)}")

  defp member({:ok, code, {:named, t}}, f, env) do
    fld =
      Enum.find(fields_of(env.model, t), &(&1.name == f)) ||
        fail!("unknown member #{f} of #{t} in #{where(env)}")

    if fld.listing != nil,
      do: fail!("discriminator #{t}.#{f} is not a generated field, in #{where(env)}")

    case fld.ref do
      {:list, _} -> fail!("list member #{t}.#{f} is not handled in #{where(env)}")
      ref -> {:ok, "#{code}.#{f}", ref}
    end
  end

  defp member({:ok, code, _type}, f, env), do: fail!("member #{f} of #{code}, which is not a record, in #{where(env)}")

  # Resolves enum literals against the other operand; returns {lc, lt, rc, rt}.
  defp resolve_pair({:ok, lc, lt}, {:ok, rc, rt}, _env), do: {lc, lt, rc, rt}
  defp resolve_pair({:ok, lc, lt}, {:literal, n}, env), do: {lc, lt, literal(n, lt, env), lt}
  defp resolve_pair({:literal, n}, {:ok, rc, rt}, env), do: {literal(n, rt, env), rt, rc, rt}
  defp resolve_pair({:literal, a}, {:literal, b}, env), do: fail!("unknown identifiers #{a} and #{b} in #{where(env)}")

  defp literal(n, {:enum, e}, env) do
    {_, members} = Enum.find(env.model.enums, {nil, []}, fn {name, _} -> name == e end)

    case Enum.find(members, fn {spec, _} -> spec == n end) do
      {_, julia} -> julia
      nil -> fail!("unknown enum literal #{n}: not a member of #{e}, in #{where(env)}")
    end
  end

  defp literal(n, _type, env), do: fail!("unknown identifier #{n} in #{where(env)}")

  # Both sides of a comparison have one type. Ordering takes numbers or dates; equality
  # takes scalars (numbers, dates, strings, Booleans, enum values).
  defp check_comparable!({lc, a}, sym, {rc, b}, op, env) do
    text = "#{lc} #{sym} #{rc}"

    cond do
      a != b ->
        fail!("comparison #{text} mixes #{describe(a)} and #{describe(b)} in #{where(env)}")

      op in @ordering and a not in [:number, :date] ->
        fail!("ordering #{sym} needs numbers or dates, not #{describe(a)}: #{text} in #{where(env)}")

      match?({:named, _}, a) or a == :list ->
        fail!("cannot compare #{describe(a)} values: #{text} in #{where(env)}")

      true ->
        :ok
    end
  end

  defp require_boolean!(code, t, env) do
    if typeof(t) != :boolean,
      do: fail!("logical operand #{code} is #{describe(typeof(t))}, not Boolean, in #{where(env)}")
  end

  # Normalised types: :number, :date, :string, :boolean, {:enum, E}, {:named, T}, :list.
  defp typeof(:number), do: :number
  defp typeof(:string), do: :string
  defp typeof(:boolean), do: :boolean
  defp typeof({:builtin, b}) when b in [:decimal, :integer], do: :number
  defp typeof({:builtin, :timestamp}), do: :date
  defp typeof({:builtin, :string}), do: :string
  defp typeof({:builtin, :boolean}), do: :boolean
  defp typeof({:enum, _} = t), do: t
  defp typeof({:named, _} = t), do: t
  defp typeof({:list, _}), do: :list

  defp describe(:number), do: "number"
  defp describe(:date), do: "date"
  defp describe(:string), do: "string"
  defp describe(:boolean), do: "Boolean"
  defp describe(:list), do: "list"
  defp describe({:enum, e}), do: "enum #{e}"
  defp describe({:named, t}), do: "record #{t}"

  defp node(n, env), do: tagged!(n, where(env))

  defp where(env), do: "invariant #{env.inv}"
end
