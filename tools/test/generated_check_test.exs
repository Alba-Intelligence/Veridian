# Negative controls for models/generated_check.sh (the gate on the Quint files generated from Allium).
# Run from the repository root:
#   elixir tools/test/generated_check_test.exs
# Needs elixir, allium and quint (0.33.1) on PATH. Each case regenerates the 7 files on a copy of the
# tree (specs/, tools/, models/), so the run takes minutes.
ExUnit.start()

defmodule GeneratedCheckTest do
  use ExUnit.Case, async: false

  @moduletag timeout: 900_000

  @root Path.expand("../..", __DIR__)
  @script Path.join(@root, "models/generated_check.sh")
  @marker "// GENERATED FROM ALLIUM: do not edit"
  @generated "models/generated/calc_graph_fixed_invariants.qnt"
  @hand "models/entities.qnt"

  # A copy of specs/, tools/ and models/ under a fresh temporary directory, removed after the test.
  defp copy_tree do
    dir = Path.join(System.tmp_dir!(), "generated_check_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    for d <- ~w(specs tools models), do: File.cp_r!(Path.join(@root, d), Path.join(dir, d))
    on_exit(fn -> File.rm_rf!(dir) end)
    dir
  end

  defp check(root) do
    {out, status} = System.cmd("sh", [@script, root], stderr_to_stdout: true)
    {status, out}
  end

  defp edit(root, rel, fun) do
    path = Path.join(root, rel)
    File.write!(path, fun.(File.read!(path)))
  end

  test "a clean tree passes" do
    {status, out} = check(copy_tree())
    assert status == 0, out
    assert out =~ "generated files: 7, marker ok, fresh"
  end

  test "a generated file without the marker fails, naming it" do
    root = copy_tree()
    edit(root, @generated, fn text -> String.replace_prefix(text, @marker <> "\n", "") end)
    {status, out} = check(root)
    assert status != 0, out
    assert out =~ "calc_graph_fixed_invariants.qnt does not start with the marker"
    refute out =~ "generated files:"
  end

  test "the marker string in a hand-written model fails, naming it" do
    root = copy_tree()
    edit(root, @hand, fn text -> text <> "\n// #{@marker}\n" end)
    {status, out} = check(root)
    assert status != 0, out
    assert out =~ "models/entities.qnt contains the marker string"
    refute out =~ "generated files:"
  end

  test "a generated file edited by hand is stale, naming it" do
    root = copy_tree()
    edit(root, @generated, fn text -> text <> "// hand edit\n" end)
    {status, out} = check(root)
    assert status != 0, out
    assert out =~ "calc_graph_fixed_invariants.qnt is stale"
    refute out =~ "generated files:"
  end
end
