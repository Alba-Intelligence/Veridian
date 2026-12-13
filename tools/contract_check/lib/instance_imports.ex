# The import statements of a model instance module, rewritten relative to a generated observer
# (shared by the S2 observer, the S4 invariants and the S3a contracts).
# Library module of tools/contract_check (split from contract_check.exs); loaded by lib/load.exs.

defmodule ContractCheck.InstanceImports do
  @moduledoc false

  import ContractCheck.Inputs, only: [read_file: 2]
  import ContractCheck.Text, only: [blank?: 1, strip_comment: 1]

  # The import statements of the instance module, with paths rewritten relative to the observer.
  # Public: also used by the S4 invariant compiler (invariants.exs).
  def instance_imports(ctx) do
    inst = ctx.map["instance"] || %{}
    out = get_in(ctx.map, ["observer", "out"])

    cond do
      blank?(inst["file"]) or blank?(inst["module"]) ->
        {:error, "mapping #{ctx.mapping}: instance needs file and module"}

      blank?(out) or blank?(get_in(ctx.map, ["observer", "module"])) ->
        {:error, "mapping #{ctx.mapping}: observer needs module and out"}

      true ->
        file = Path.join(ctx.root, inst["file"])

        with {:ok, src} <- read_file(file, "instance file #{inst["file"]}") |> one_error(),
             {:ok, body} <- module_body(src, inst["module"], inst["file"]),
             {:ok, stmts} <- import_statements(body, inst) do
          out_dir = Path.dirname(Path.join(ctx.root, out))
          inst_dir = Path.dirname(file)
          self_path = rel_import(out_dir, Path.rootname(file))

          {:ok,
           Enum.map(stmts, fn st ->
             if Regex.match?(~r/from\s+"[^"]+"/, st) do
               Regex.replace(~r/from\s+"([^"]+)"/, st, fn _, p ->
                 "from \"#{rel_import(out_dir, Path.expand(p, inst_dir))}\""
               end)
             else
               String.trim_trailing(st) <> " from \"#{self_path}\""
             end
           end)}
        end
    end
  end

  defp one_error({:error, [m | _]}), do: {:error, m}
  defp one_error(ok), do: ok

  defp module_body(src, name, file) do
    case Regex.run(~r/\bmodule\s+#{Regex.escape(name)}\s*\{/, src, return: :index) do
      [{start, len}] ->
        rest = binary_part(src, start + len, byte_size(src) - start - len)
        take_block(rest, 1, [], file, name)

      _ ->
        {:error, "instance module #{name} not found in #{file}"}
    end
  end

  defp take_block(<<"//", rest::binary>>, d, acc, f, n) do
    {comment, tail} = split_line(rest)
    take_block(tail, d, ["\n", comment, "//" | acc], f, n)
  end

  defp take_block(<<"{", rest::binary>>, d, acc, f, n), do: take_block(rest, d + 1, ["{" | acc], f, n)
  defp take_block(<<"}", _::binary>>, 1, acc, _f, _n), do: {:ok, acc |> Enum.reverse() |> IO.iodata_to_binary()}
  defp take_block(<<"}", rest::binary>>, d, acc, f, n), do: take_block(rest, d - 1, ["}" | acc], f, n)
  defp take_block(<<c::utf8, rest::binary>>, d, acc, f, n), do: take_block(rest, d, [<<c::utf8>> | acc], f, n)
  defp take_block(<<>>, _d, _acc, f, n), do: {:error, "instance module #{n} in #{f} is not closed"}

  defp split_line(s) do
    case :binary.split(s, "\n") do
      [line, tail] -> {line, tail}
      [line] -> {line, ""}
    end
  end

  # Splits the body into statements; every statement must be an import.
  defp import_statements(body, inst) do
    {stmts, _depth, bad} =
      body
      |> String.split("\n")
      |> Enum.reduce({[], 0, []}, fn line, {stmts, depth, bad} ->
        code = strip_comment(line)
        trimmed = String.trim(code)

        cond do
          depth == 0 and trimmed == "" ->
            {stmts, depth, bad}

          depth == 0 and String.starts_with?(trimmed, "import ") ->
            {[[line] | stmts], depth + parens(code), bad}

          depth == 0 ->
            {stmts, depth, [trimmed | bad]}

          true ->
            [cur | more] = stmts
            {[cur ++ [line] | more], depth + parens(code), bad}
        end
      end)

    case {bad, stmts} do
      {[], []} -> {:error, "instance module #{inst["module"]} in #{inst["file"]} has no import"}
      {[], _} -> {:ok, stmts |> Enum.reverse() |> Enum.map(&Enum.join(&1, "\n"))}
      {b, _} -> {:error, "instance module #{inst["module"]} in #{inst["file"]} holds more than imports: #{Enum.join(Enum.reverse(b), "; ")}"}
    end
  end

  defp parens(code), do: count(code, "(") - count(code, ")")
  defp count(s, c), do: length(String.split(s, c)) - 1

  defp rel_import(from_dir, target) do
    f = Path.split(Path.expand(from_dir))
    t = Path.split(Path.expand(target))
    {fr, tr} = drop_common(f, t)
    parts = List.duplicate("..", length(fr)) ++ tr
    p = Enum.join(parts, "/")
    if String.starts_with?(p, ".."), do: p, else: "./" <> p
  end

  defp drop_common([a | x], [a | y]), do: drop_common(x, y)
  defp drop_common(x, y), do: {x, y}
end
