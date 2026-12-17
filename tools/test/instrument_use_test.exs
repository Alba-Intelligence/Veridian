# Run from the repository root:
#   nice -n 10 elixir tools/test/instrument_use_test.exs
# Needs `allium` on PATH. Covers `use` across spec files (tools/instrument_gen/lib/imports.ex).
ExUnit.start()

defmodule InstrumentUseTest do
  use ExUnit.Case, async: false

  @root Path.expand("../..", __DIR__)
  @script Path.join(@root, "tools/instrument_gen/instrument_gen.exs")
  @fixtures Path.join(@root, "tools/test/fixtures/instrument_use")
  @real_dir Path.join(@root, "specs/instruments")

  defp tmp_dir do
    dir = Path.join(System.tmp_dir!(), "instrument_use_#{System.os_time()}_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    dir
  end

  defp run(args) do
    System.cmd("elixir", [@script | args], stderr_to_stdout: true)
  end

  defp fixture(name), do: Path.join(@fixtures, name)

  # A stand-in for `allium` that appends each parsed path to a log, then runs the real CLI.
  defp logging_allium do
    real = System.find_executable("allium") || flunk("allium is not on PATH")
    dir = tmp_dir()
    log = Path.join(dir, "parsed.log")
    script = Path.join(dir, "allium")
    File.write!(script, "#!/bin/sh\necho \"$2\" >> #{log}\nexec #{real} \"$@\"\n")
    File.chmod!(script, 0o755)
    {script, log}
  end

  test "(a) a type from a used file resolves into the generated output" do
    out = Path.join(tmp_dir(), "instruments.jl")
    {msg, code} = run(["--spec", fixture("resolve/main.allium"), "--out", out])
    assert code == 0, msg
    text = File.read!(out)
    assert text =~ "struct Trade"
    assert text =~ "Money"
  end

  test "(b) the same name defined in two files is rejected, naming the name and both files" do
    out = Path.join(tmp_dir(), "instruments.jl")
    {msg, code} = run(["--spec", fixture("clash/a.allium"), "--out", out])
    assert code != 0
    assert msg =~ "Money"
    assert msg =~ "a.allium"
    assert msg =~ "b.allium"
    refute File.exists?(out)
  end

  test "(c) files that use each other are each parsed once and the output generates" do
    {allium, log} = logging_allium()
    out = Path.join(tmp_dir(), "instruments.jl")
    {msg, code} = run(["--spec", fixture("mutual/a.allium"), "--out", out, "--allium", allium])
    assert code == 0, msg
    parsed = if File.exists?(log), do: File.read!(log) |> String.split("\n", trim: true), else: []
    assert Enum.count(parsed, &String.ends_with?(&1, "/mutual/a.allium")) == 1, inspect(parsed)
    assert Enum.count(parsed, &String.ends_with?(&1, "/mutual/b.allium")) == 1, inspect(parsed)
    text = File.read!(out)
    assert text =~ "struct A"
    assert text =~ "struct B"
  end

  test "(d) a qualified name whose alias no use declares is rejected, naming the alias" do
    out = Path.join(tmp_dir(), "instruments.jl")
    {msg, code} = run(["--spec", fixture("unaliased/main.allium"), "--out", out])
    assert code != 0
    assert msg =~ "m/Money"
    refute File.exists?(out)
  end

  test "real specs: the default run resolves both files, including swaption's use of the OIS spec" do
    out = Path.join(tmp_dir(), "instruments.jl")
    {msg, code} = run(["--out", out])
    assert code == 0, msg
    text = File.read!(out)
    assert text =~ "struct Swaption{U<:RatesInstrument} <: Instrument"
    assert text =~ "struct OisSwap <: RatesInstrument"
    assert File.dir?(@real_dir)
  end
end
