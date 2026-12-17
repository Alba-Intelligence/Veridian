# Generates Julia types, validation and capability requirements from an Allium
# instrument spec (house style: tools/entity_gen).
#
#   elixir tools/instrument_gen/instrument_gen.exs [--spec P]... [--out P] [--check]
#
# Defaults: --spec every specs/instruments/*.allium (repeat --spec to choose others)
#           --out  julia/VeridianInstruments/src/generated/instruments.jl
# Specs are read through `allium parse` (the JSON syntax tree); `use` declarations are
# followed across files (lib/imports.ex). --check regenerates in memory and exits
# non-zero when the output file is missing or differs.

root = Path.expand("../..", __DIR__)

# Load order follows the dependencies: util, collect, schema, imports, expr, capabilities, render.
for name <- ~w(util collect schema imports expr capabilities render),
    do: Code.require_file("lib/#{name}.ex", __DIR__)


defmodule InstrumentGen do
  @moduledoc false

  def run(argv, root) do
    {opts, _, invalid} =
      OptionParser.parse(argv, strict: [spec: :string, out: :string, check: :boolean, allium: :string])

    if invalid != [] do
      usage()
    end

    roots =
      case Keyword.get_values(opts, :spec) do
        [] -> Path.wildcard(Path.join(root, "specs/instruments/*.allium")) |> Enum.sort()
        given -> Enum.map(given, &Path.expand/1)
      end

    out = opts[:out] || Path.join(root, "julia/VeridianInstruments/src/generated/instruments.jl")
    allium = opts[:allium] || "allium"
    # The header names the specs and the command that regenerates the file. The default
    # invocation (no --spec) is the command written there; with --spec, its flags are written.
    {label, regen} =
      if Keyword.get_values(opts, :spec) == [] do
        {"specs/instruments/*.allium", "elixir tools/instrument_gen/instrument_gen.exs"}
      else
        flags = Enum.map_join(roots, "", &" --spec #{Path.relative_to(&1, root)}")
        names = Enum.map_join(roots, ", ", &Path.relative_to(&1, root))
        {names, "elixir tools/instrument_gen/instrument_gen.exs" <> flags}
      end

    with {:ok, tree} <- InstrumentGen.Imports.load(roots, allium, root),
         {:ok, model} <- InstrumentGen.Schema.build(tree),
         {:ok, text} <- InstrumentGen.Render.generate(model, label, regen) do
      if opts[:check], do: check(text, out), else: write(text, out, model)
    else
      {:error, msgs} ->
        Enum.each(msgs, &IO.puts(:stderr, "instrument_gen: " <> &1))
        System.halt(1)
    end
  end

  defp check(text, out) do
    cond do
      not File.exists?(out) ->
        IO.puts(:stderr, "instrument_gen: missing #{out}; run without --check to generate it")
        System.halt(1)

      File.read!(out) != text ->
        IO.puts(:stderr, "instrument_gen: #{out} differs from the regenerated output; regenerate it")
        System.halt(1)

      true ->
        IO.puts("instrument_gen: #{out} is up to date")
    end
  end

  defp write(text, out, model) do
    File.mkdir_p!(Path.dirname(out))
    File.write!(out, text)

    IO.puts(
      "instrument_gen: wrote #{out}: #{length(model.type_order)} types, " <>
        "#{length(model.invariants)} invariants, #{length(model.contracts)} contracts"
    )
  end

  defp usage do
    IO.puts(:stderr, "usage: elixir tools/instrument_gen/instrument_gen.exs [--spec P] [--out P] [--check]")
    System.halt(2)
  end
end

InstrumentGen.run(System.argv(), root)
