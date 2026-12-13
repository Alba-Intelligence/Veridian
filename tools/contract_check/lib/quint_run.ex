# One `quint run` with invariants and witnesses; parses verdicts, witness counts and timing
# (shared by the S4 invariants and the S3a contracts).
# Library module of tools/contract_check (split from invariants.exs); loaded by lib/load.exs.

defmodule ContractCheck.QuintRun do
  @moduledoc false

  # {:ok | :violation, [failed invariant], %{witness => {count, explored}}, ms, itf} or {:error, msgs}
  # S3: `extra` adds arguments (for example --init and --step) before the sizes.
  def quint_run(dir, out, invariants, witnesses, sim, extra \\ []) do
    tmp = Map.get(sim, :itf_dir) || Path.join(System.tmp_dir!(), "contract_check_s4_itf_#{System.unique_integer([:positive])}")
    File.mkdir_p!(tmp)
    itf = Path.join(tmp, "counterexample.itf.json")

    args =
      ["run", out] ++ extra ++
        if(invariants == [], do: [], else: ["--invariants" | invariants]) ++
        if(witnesses == [], do: [], else: ["--witnesses" | witnesses]) ++
        ["--max-samples", "#{sim.runs}", "--max-steps", "#{sim.steps}", "--seed", "#{sim.seed}", "--out-itf", itf]

    t0 = System.monotonic_time(:millisecond)
    {output, code} = System.cmd("quint", args, cd: dir, stderr_to_stdout: true)
    ms = System.monotonic_time(:millisecond) - t0

    counts =
      for [_, w, n, e] <- Regex.scan(~r/(\w+) was witnessed in (\d+) trace\(s\) out of (\d+) explored/, output), into: %{},
          do: {w, {String.to_integer(n), String.to_integer(e)}}

    failed = for [_, f] <- Regex.scan(~r/❌\s+(\w+)/u, output), do: f
    missing = Enum.reject(witnesses, &Map.has_key?(counts, &1))

    cond do
      code == 0 and output =~ "[ok]" and missing == [] -> {:ok, [], counts, ms, itf}
      code == 0 and output =~ "[ok]" -> {:error, ["quint printed no witness count for #{Enum.join(missing, ", ")}"]}
      code == 1 and output =~ "[violation]" and failed != [] -> {:violation, failed, counts, ms, itf}
      true -> {:error, ["quint run failed (exit #{code}):\n" <> (output |> String.split("\n") |> Enum.take(-25) |> Enum.join("\n"))]}
    end
  end
end
