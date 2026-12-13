# S3a: the states a clause reads (old, intermediate, new) and the resolution of an IR at a state.
# Library module of tools/contract_check (split from contracts.exs); loaded by lib/load.exs.

defmodule ContractCheck.Contracts.States do
  @moduledoc false

  alias ContractCheck.Invariants, as: Inv

  def state(0, _k), do: :old
  def state(p, k) when p == k, do: :new
  def state(p, _k), do: {:mid, p}

  def and_all([]), do: nil
  def and_all([x]), do: x
  def and_all([x | r]), do: {:and, x, and_all(r)}

  # --- states: old, intermediate, new ----------------------------------------------------------------

  # Resolves the reads of an IR at a state; params become their ghosts. {:ok, ir} or {:no, issues}.
  def at(ir, st, sx) do
    try do
      {:ok, at_(ir, st, sx, MapSet.new())}
    catch
      {:no, is} -> {:no, is}
    end
  end

  defp at_({:pinned, x}, _st, sx, b), do: {:pinned, at_(x, :old, sx, b)}
  defp at_({:get, var, o}, st, sx, b), do: read(var, at_(o, st, sx, b), st, sx, b)

  defp at_({:var, n}, _st, sx, b) do
    if MapSet.member?(sx.params, n) and not MapSet.member?(b, n), do: {:raw, "p_" <> n}, else: {:var, n}
  end

  defp at_({q, s, x, body}, st, sx, b) when q in [:forall, :exists, :filter],
    do: {q, at_(s, st, sx, b), x, at_(body, st, sx, MapSet.put(b, x))}

  defp at_({:tmpl, t, o}, st, sx, b), do: {:tmpl, t, at_(o, st, sx, b)}
  defp at_({:in, x, vs}, st, sx, b), do: {:in, at_(x, st, sx, b), vs}
  defp at_({:cmp, op, x, y}, st, sx, b), do: {:cmp, op, at_(x, st, sx, b), at_(y, st, sx, b)}
  defp at_({op, x, y}, st, sx, b) when op in [:and, :or, :implies, :add, :sub], do: {op, at_(x, st, sx, b), at_(y, st, sx, b)}
  defp at_({:not, x}, st, sx, b), do: {:not, at_(x, st, sx, b)}
  defp at_({:ite, c, x, y}, st, sx, b), do: {:ite, at_(c, st, sx, b), at_(x, st, sx, b), at_(y, st, sx, b)}
  defp at_(x, _st, _sx, _b), do: x

  defp read(var, o, :old, _sx, _b), do: {:rget, "old_" <> var, o}
  defp read(var, o, :new, _sx, _b), do: {:rget, var, o}

  # Rule p-1's assignments applied to the state before it (the intermediate state p).
  defp read(var, o, {:mid, p}, sx, b) do
    prev = state(p - 1, sx.k)
    ups = Enum.filter(sx.updates[p] || [], &(&1.var == var))

    Enum.reduce(ups, read(var, o, prev, sx, b), fn u, acc ->
      case u.res do
        {:no, is} ->
          throw({:no, [{:mid, "reads #{var} in the state after rule #{p} of the sequence, which sets it by a statement that is not compiled"} | is]})

        {:ok, guards, value} ->
          # Under the resulting reading a guard reading a field its rule sets is not compiled; under
          # pre the guard is read in the state before the rule (prev below), which is well defined.
          if sx.guard == :resulting and Enum.any?(guards, &reads?(&1, Enum.map(sx.updates[p] || [], fn x -> x.var end))),
            do: throw({:no, [{:mid, "a guard of rule #{p} of the sequence reads a field the rule sets (its resulting state)"}]})

          uo = at_(u.obj, prev, sx, b)
          eq = if uo == o, do: [], else: [{:cmp, "==", o, uo}]
          gs = Enum.map(guards, &at_(&1, prev, sx, b))
          v = at_(value, prev, sx, b)

          case and_all(eq ++ gs) do
            nil -> v
            c -> {:ite, c, v, acc}
          end
      end
    end)
  end

  defp reads?({:get, v, o}, vars), do: v in vars or reads?(o, vars)
  defp reads?(t, vars) when is_tuple(t), do: t |> Tuple.to_list() |> Enum.any?(&reads?(&1, vars))
  defp reads?(_, _), do: false

  # Emits Quint text: resolved reads ({:rget}) become ordinary reads.
  def finalize(ir), do: ir |> unpin() |> Inv.emit()

  def unpin({:pinned, x}), do: unpin(x)
  def unpin({:rget, v, o}), do: {:get, v, unpin(o)}
  def unpin({:raw, _} = r), do: r
  def unpin({:const, _} = r), do: r
  def unpin({:variant, _} = r), do: r
  def unpin({:var, _} = r), do: r
  def unpin({:int, _} = r), do: r
  def unpin({:bool, _} = r), do: r
  def unpin({:tmpl, t, o}), do: {:tmpl, t, unpin(o)}
  def unpin({:in, x, vs}), do: {:in, unpin(x), vs}
  def unpin({:cmp, op, x, y}), do: {:cmp, op, unpin(x), unpin(y)}
  def unpin({q, s, x, b}) when q in [:forall, :exists, :filter], do: {q, unpin(s), x, unpin(b)}
  def unpin({:ite, c, x, y}), do: {:ite, unpin(c), unpin(x), unpin(y)}
  def unpin({op, x, y}), do: {op, unpin(x), unpin(y)}
  def unpin({:not, x}), do: {:not, unpin(x)}
end
