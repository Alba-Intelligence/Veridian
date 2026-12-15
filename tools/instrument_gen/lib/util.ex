defmodule InstrumentGen.Util do
  @moduledoc """
  Helpers shared by the schema reader modules: the failure throw and the accessors
  of the `allium parse` tree. Loaded first; depends on nothing else.
  """

  @julia_name ~r/^[A-Za-z_][A-Za-z0-9_]*$/

  def fail!(msg), do: throw({:gen_error, msg})

  # A node of the JSON tree is externally tagged: {"Tag": payload}.
  def tagged!(node, _where) when is_map(node) and map_size(node) == 1 do
    [{tag, payload}] = Map.to_list(node)
    {tag, payload}
  end

  def tagged!(_node, where), do: fail!("unhandled #{where}")

  # The payload of a node that must have the given tag.
  def expect!({tag, payload}, tag, _where), do: payload
  def expect!({other, _}, tag, where), do: fail!("expected #{tag} in #{where}, found #{other}")

  def ident_name!(%{"name" => n}) when is_binary(n), do: n
  def ident_name!(_other), do: fail!("unhandled name node")

  def julia_member(name) do
    julia = String.replace(name, "/", "_")

    if Regex.match?(@julia_name, julia),
      do: julia,
      else: fail!("enum value #{name} has no legal Julia name")
  end
end
