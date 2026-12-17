defmodule InstrumentGen.Capabilities do
  @moduledoc """
  Emits `capabilities(::Type{T})` for every concrete instrument (composed-instruments.md
  section 2). A concrete instrument's capabilities are the contracts of the surfaces whose
  context covers it, in spec order. A parametric type (a field typed by an abstract
  instrument type is a type parameter, see `InstrumentGen.Schema.type_params/2`) returns
  the capabilities of each such parameter followed by its own surface's contracts, so
  nesting needs no list per combination.

  No fallback method is emitted: a type without a method raises a MethodError.
  """

  import InstrumentGen.Schema, only: [subtype?: 3, concrete_instruments: 1, type_params: 2]

  @doc "Julia lines for the capabilities of every concrete instrument; [] without an Instrument root."
  def lines(model) do
    if Map.has_key?(model.types, "Instrument") do
      types = for t <- concrete_instruments(model), subtype?(model, t, "Instrument"), do: t
      methods = Enum.map(types, &method_line(model, &1))
      (methods ++ ["capabilities(x::Instrument) = capabilities(typeof(x))"]) ++ [""]
    else
      []
    end
  end

  defp method_line(model, t) do
    own = Enum.map(contracts_covering(model, t), &":#{&1}")

    case type_params(model, t) do
      [] ->
        "capabilities(::Type{#{t}}) = #{tuple(own)}"

      params ->
        vars = Enum.map(params, fn {var, _part} -> var end)
        inherited = Enum.map(vars, &"capabilities(#{&1})...")

        "capabilities(::Type{#{t}{#{Enum.join(vars, ", ")}}}) where {#{Enum.join(vars, ", ")}} = " <>
          "Tuple(unique(#{tuple(inherited ++ own)}))"
    end
  end

  # Contracts of every surface whose context covers t, in spec order, without repeats.
  defp contracts_covering(model, t) do
    for s <- model.surfaces, covers?(model, s, t), c <- s.contracts, uniq: true, do: c
  end

  defp covers?(model, %{context: {_var, ctx}}, t), do: subtype?(model, t, ctx)
  defp covers?(_model, _surface, _t), do: false

  # Julia tuple text: () for none, (x,) for one, (x, y) for more.
  defp tuple([]), do: "()"
  defp tuple([one]), do: "(#{one},)"
  defp tuple(items), do: "(" <> Enum.join(items, ", ") <> ")"
end
