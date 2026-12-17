#   nice -n 10 elixir tools/test/obligation_coverage_test.exs
# Needs `allium` on PATH. The fixture spec is tools/test/fixtures/two_terminals/order.allium,
# which `allium plan` turns into the 14 obligations below. Each scenario writes its own test
# tags and waiver file into a temp dir and must fail (naming the id) or pass as stated.
ExUnit.start()

defmodule ObligationCoverageTest do
  use ExUnit.Case, async: false
  @root Path.expand("../..", __DIR__)
  @script Path.join(@root, "tools/obligation_coverage.exs")
  @spec_path Path.join(@root, "tools/test/fixtures/two_terminals/order.allium")

  @ids [
    "transition-edge.Order.open.paid",
    "transition-edge.Order.open.cancelled",
    "transition-edge.Order.paid.refunded",
    "transition-rejected.Order.status",
    "transition-terminal.Order.status",
    "entity-fields.Order",
    "rule-success.OpenOrder",
    "rule-entity-creation.OpenOrder.1",
    "rule-success.PayOrder",
    "rule-failure.PayOrder.1",
    "rule-success.CancelOrder",
    "rule-failure.CancelOrder.1",
    "rule-success.RefundOrder",
    "rule-failure.RefundOrder.1"
  ]

  # The tags for every obligation in `ids`, as the lines a test file carries.
  defp tag_lines(ids), do: Enum.map(ids, &"    # obligation: #{&1}")

  # Runs the gate with a test dir holding `tag_lines` (in one file) and a waiver file
  # holding `waiver_lines`. Returns {output, exit_code}.
  defp scenario(tag_lines, waiver_lines) do
    dir = Path.join(System.tmp_dir!(), "obligation_coverage_#{System.os_time()}_#{System.unique_integer([:positive])}")
    tests = Path.join(dir, "test")
    File.mkdir_p!(tests)
    File.write!(Path.join(tests, "fixture_test.exs"), Enum.join(["defmodule FixtureTest do" | tag_lines] ++ ["end"], "\n"))
    waivers = Path.join(dir, "waivers.txt")
    File.write!(waivers, Enum.join(waiver_lines, "\n") <> "\n")
    System.cmd("elixir", [@script, @spec_path, tests, waivers], stderr_to_stdout: true)
  end

  test "every obligation tagged, no waivers: passes and counts them" do
    {msg, code} = scenario(tag_lines(@ids), [])
    assert code == 0, msg
    assert msg =~ "14 obligations"
    assert msg =~ "14 covered, 0 waived"
  end

  test "one obligation waived and the rest tagged: passes and counts both" do
    {msg, code} =
      scenario(tag_lines(List.delete(@ids, "transition-rejected.Order.status")), [
        "transition-rejected.Order.status | NOT TESTED | fixture: no test in this scenario"
      ])

    assert code == 0, msg
    assert msg =~ "13 covered, 1 waived"
  end

  test "an obligation with neither a tag nor a waiver fails and is named" do
    {msg, code} = scenario(tag_lines(List.delete(@ids, "rule-failure.PayOrder.1")), [])
    assert code != 0
    assert msg =~ "obligation rule-failure.PayOrder.1 has neither a test tag nor a waiver", msg
  end

  test "a tag naming an unknown obligation fails and is named" do
    {msg, code} = scenario(tag_lines(@ids) ++ ["    # obligation: rule-success.NoSuchRule"], [])
    assert code != 0
    assert msg =~ "test tag names unknown obligation rule-success.NoSuchRule", msg
  end

  test "a waiver naming an unknown obligation fails and is named" do
    {msg, code} = scenario(tag_lines(@ids), ["rule-success.NoSuchRule | UNREACHABLE | fixture"])
    assert code != 0
    assert msg =~ "waiver names unknown obligation rule-success.NoSuchRule", msg
  end

  test "a waived obligation that is also tagged (stale waiver) fails and is named" do
    {msg, code} = scenario(tag_lines(@ids), ["rule-success.OpenOrder | NOT TESTED | fixture"])
    assert code != 0
    assert msg =~ "stale waiver: rule-success.OpenOrder is waived", msg
  end

  test "a waiver with an unknown class or no reason fails" do
    {msg, code} = scenario(tag_lines(@ids -- ["rule-success.OpenOrder"]), ["rule-success.OpenOrder | MAYBE | fixture"])
    assert code != 0
    assert msg =~ "unknown class \"MAYBE\"", msg

    {msg, code} = scenario(tag_lines(@ids -- ["rule-success.OpenOrder"]), ["rule-success.OpenOrder | NOT TESTED | "])
    assert code != 0
    assert msg =~ "expected `<id> | <class> | <reason>`", msg
  end
end
