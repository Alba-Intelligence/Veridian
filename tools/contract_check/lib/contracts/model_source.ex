# S3a: reading the Quint model source: actions and their spec tags, the step, variable types.
# Library module of tools/contract_check (split from contracts.exs); loaded by lib/load.exs.

defmodule ContractCheck.Contracts.ModelSource do
  @moduledoc false

  # --- the model: actions, tags, step --------------------------------------------------------------

  # name => %{params: "n: int, r: Reply" | nil, names: ["n", "r"], tags: ["spec#Rule"]}
  def actions(src) do
    {acc, _} =
      src
      |> String.split("\n")
      |> Enum.reduce({%{}, []}, fn line, {acc, pending} ->
        t = String.trim(line)

        cond do
          String.starts_with?(t, "// spec:") ->
            {acc, pending ++ (t |> String.replace_prefix("// spec:", "") |> String.split(",") |> Enum.map(&String.trim/1))}

          String.starts_with?(t, "//") or t == "" ->
            {acc, pending}

          true ->
            case Regex.run(~r/^action\s+(\w+)\s*(?:\(([^)]*)\))?\s*(?::\s*bool)?\s*=/, t) do
              [_ | caps] ->
                [name | rest] = caps
                ps = List.first(rest)
                names = if ps in [nil, ""], do: [], else: ps |> split_top(",") |> Enum.map(&(&1 |> String.split(":") |> hd() |> String.trim()))
                {Map.put(acc, name, %{params: ps, names: names, tags: pending}), []}

              _ ->
                {acc, []}
            end
        end
      end)

    acc
  end

  # %{nondets: [line], entries: [%{name, args: [text] | nil}]}
  def step_body(src, file) do
    with {:ok, body} <- block_after(src, ~r/\baction\s+step\s*=\s*\{/, "action step in #{file}"),
         {:ok, anyb} <- block_after(body, ~r/\bany\s*\{/, "any { ... } in the step of #{file}") do
      nondets = for l <- String.split(body, "\n"), String.starts_with?(String.trim(l), "nondet "), do: String.trim(l)

      entries =
        anyb
        |> strip_comments()
        |> split_top(",")
        |> Enum.map(&String.trim/1)
        |> Enum.reject(&(&1 == ""))
        |> Enum.map(fn e ->
          case Regex.run(~r/^(\w+)\s*(?:\((.*)\))?$/s, e) do
            [_, n] -> %{name: n, args: nil}
            [_, n, a] -> %{name: n, args: a |> split_top(",") |> Enum.map(&String.trim/1)}
            _ -> %{name: e, args: :unparsed}
          end
        end)

      case for(%{args: :unparsed, name: n} <- entries, do: n) do
        [] -> {:ok, %{nondets: nondets, entries: entries}}
        bad -> {:error, ["the step of #{file} has entries that are not action calls: #{Enum.join(bad, "; ")}"]}
      end
    end
  end

  defp strip_comments(s), do: s |> String.split("\n") |> Enum.map_join("\n", &(&1 |> String.split("//", parts: 2) |> hd()))

  defp block_after(src, re, what) do
    case Regex.run(re, src, return: :index) do
      [{s, l}] -> take(binary_part(src, s + l, byte_size(src) - s - l), 1, [], what)
      _ -> {:error, ["#{what} not found"]}
    end
  end

  defp take(<<"//", rest::binary>>, d, acc, w) do
    {c, tail} = case :binary.split(rest, "\n") do
      [c, t] -> {c, t}
      [c] -> {c, ""}
    end

    take(tail, d, ["\n", c, "//" | acc], w)
  end

  defp take(<<"{", r::binary>>, d, acc, w), do: take(r, d + 1, ["{" | acc], w)
  defp take(<<"}", _::binary>>, 1, acc, _w), do: {:ok, acc |> Enum.reverse() |> IO.iodata_to_binary()}
  defp take(<<"}", r::binary>>, d, acc, w), do: take(r, d - 1, ["}" | acc], w)
  defp take(<<c::utf8, r::binary>>, d, acc, w), do: take(r, d, [<<c::utf8>> | acc], w)
  defp take(<<>>, _, _, w), do: {:error, ["#{w} is not closed"]}

  # Splits on `sep` outside (), [] and {}.
  defp split_top(s, sep) do
    {parts, cur, _} =
      s
      |> String.graphemes()
      |> Enum.reduce({[], [], 0}, fn ch, {parts, cur, d} ->
        cond do
          ch in ["(", "[", "{"] -> {parts, [ch | cur], d + 1}
          ch in [")", "]", "}"] -> {parts, [ch | cur], d - 1}
          ch == sep and d == 0 -> {[cur |> Enum.reverse() |> Enum.join() | parts], [], d}
          true -> {parts, [ch | cur], d}
        end
      end)

    Enum.reverse([cur |> Enum.reverse() |> Enum.join() | parts])
  end

  def model_var_type(src, var) do
    case Regex.run(~r/^\s*var\s+#{Regex.escape(var)}\s*:\s*([^\n]*)$/m, src) do
      [_, t] -> t |> String.split("//", parts: 2) |> hd() |> String.trim()
      _ -> nil
    end
  end
end
