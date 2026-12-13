# String helpers shared by the contract_check library (Quint names, comments, blank values).
# Library module of tools/contract_check (split from contract_check.exs); loaded by lib/load.exs.

defmodule ContractCheck.Text do
  @moduledoc false

  def prev(var), do: "prev" <> cap(var)
  def cap(<<c::utf8, rest::binary>>), do: String.upcase(<<c::utf8>>) <> rest
  def cap(""), do: ""
  def strip_comment(s), do: s |> String.split("//", parts: 2) |> hd()
  def norm(s), do: s |> String.trim() |> String.replace(~r/\s+/, " ")
  def blank?(v), do: not is_binary(v) or String.trim(v) == ""
end
