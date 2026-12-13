# S4: simplification of the IR (vacuity by construction) and its emission as Quint text.
# Library module of tools/contract_check (split from invariants.exs); loaded by lib/load.exs.

defmodule ContractCheck.Invariants.Emitter do
  @moduledoc false

  # --- simplification (vacuity by construction) and emission ------------------------------------

  def simp({:implies, a, b}) do
    {a, b} = {simp(a), simp(b)}

    cond do
      a == b or b == {:bool, true} or a == {:bool, false} -> {:bool, true}
      a == {:bool, true} -> b
      true -> {:implies, a, b}
    end
  end

  def simp({:and, a, b}) do
    {a, b} = {simp(a), simp(b)}

    cond do
      a == {:bool, false} or b == {:bool, false} -> {:bool, false}
      a == {:bool, true} -> b
      b == {:bool, true} or a == b -> a
      true -> {:and, a, b}
    end
  end

  def simp({:or, a, b}) do
    {a, b} = {simp(a), simp(b)}

    cond do
      a == {:bool, true} or b == {:bool, true} -> {:bool, true}
      a == {:bool, false} -> b
      b == {:bool, false} or a == b -> a
      true -> {:or, a, b}
    end
  end

  def simp({:not, a}) do
    case simp(a) do
      {:bool, b} -> {:bool, not b}
      {:not, x} -> x
      x -> {:not, x}
    end
  end

  def simp({:cmp, op, a, a}) when op in ["==", "<=", ">="], do: {:bool, true}
  def simp({:cmp, op, a, a}) when op in ["!=", "<", ">"], do: {:bool, false}

  def simp({q, s, x, body}) when q in [:forall, :exists] do
    case {q, simp(body)} do
      {:forall, {:bool, true}} -> {:bool, true}
      {:exists, {:bool, false}} -> {:bool, false}
      {_, b} -> {q, s, x, b}
    end
  end

  def simp(x), do: x

  def emit({:forall, s, x, b}), do: "#{emit(s)}.forall(#{x} => #{emit(b)})"
  def emit({:exists, s, x, b}), do: "#{emit(s)}.exists(#{x} => #{emit(b)})"
  def emit({:filter, s, x, f}), do: "#{emit(s)}.filter(#{x} => #{emit(f)})"
  def emit({:raw, t}), do: t
  def emit({:and, a, b}), do: "(#{emit(a)} and #{emit(b)})"
  def emit({:or, a, b}), do: "(#{emit(a)} or #{emit(b)})"
  def emit({:implies, a, b}), do: "(#{emit(a)} implies #{emit(b)})"
  def emit({:not, a}), do: "not(#{emit(a)})"
  def emit({:cmp, op, a, b}), do: "(#{emit(a)} #{op} #{emit(b)})"
  def emit({:in, x, vs}), do: "Set(#{Enum.map_join(vs, ", ", &emit/1)}).contains(#{emit(x)})"
  def emit({:get, var, o}), do: "#{var}.get(#{emit(o)})"
  # S3: templates, integer arithmetic, conditional values (intermediate states of a rule sequence).
  def emit({:tmpl, t, o}), do: String.replace(t, "{o}", emit(o))
  def emit({:add, a, b}), do: "(#{emit(a)} + #{emit(b)})"
  def emit({:sub, a, b}), do: "(#{emit(a)} - #{emit(b)})"
  def emit({:ite, c, a, b}), do: "(if (#{emit(c)}) #{emit(a)} else #{emit(b)})"
  def emit({:var, n}), do: n
  def emit({:const, n}), do: n
  def emit({:variant, n}), do: n
  def emit({:int, n}), do: "#{n}"
  def emit({:bool, b}), do: "#{b}"
end
