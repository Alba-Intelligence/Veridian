# Obligation coverage gate: every test obligation of an Allium spec (`allium plan`)
# must be covered by a test tag or waived, and no tag or waiver may name an
# obligation the spec does not have.
#   elixir tools/obligation_coverage.exs <spec.allium> <test_dir> <waiver_file> [<other.allium> ...]
# A test marks the obligation it checks with a comment line `# obligation: <id>`
# in any .exs file under <test_dir>. The waiver file has one line per waived id:
#   <id> | <class> | <reason>
# with class NOT IMPLEMENTED, UNREACHABLE or NOT TESTED. A waived id must not also
# be tagged (a stale waiver). Exit 0 with a one-line summary when the set is
# complete; exit 1 naming each problem otherwise; exit 2 on bad arguments.
# Needs `allium` on PATH (reads `allium plan --format tsv`, whose first column is the id).
#
# Several specs may share the test dir and the waiver file: the other specs checked by
# the gate are named after the waiver file. A tag or waiver naming an obligation of an
# other spec is left to that spec's run (it covers nothing here); one naming an
# obligation of no spec given is unknown, as before. An id that is an obligation of
# this spec and of an other one is a problem (a tag could not say which it covers).

defmodule ObligationCoverage do
  @classes ["NOT IMPLEMENTED", "UNREACHABLE", "NOT TESTED"]
  @tag_re ~r/^\s*#\s*obligation:\s*(\S+)\s*$/

  def main(argv) do
    case argv do
      [spec, test_dir, waivers | other_specs] ->
        case run(spec, test_dir, waivers, other_specs) do
          {:ok, summary} ->
            IO.puts(summary)

          {:error, problems} ->
            Enum.each(problems, &IO.puts(:stderr, "obligation_coverage: " <> &1))
            IO.puts(:stderr, "obligation_coverage: #{length(problems)} problem(s)")
            System.halt(1)
        end

      _ ->
        IO.puts(
          :stderr,
          "usage: elixir tools/obligation_coverage.exs <spec.allium> <test_dir> <waiver_file> [<other.allium> ...]"
        )

        System.halt(2)
    end
  end

  def run(spec, test_dir, waivers, other_specs \\ []) do
    with :ok <- exists(spec, :file, "spec"),
         :ok <- exists(test_dir, :dir, "test directory"),
         :ok <- all_ok(Enum.map(other_specs, &exists(&1, :file, "other spec"))),
         {:ok, ids} <- spec_ids(spec),
         {:ok, other_ids} <- other_ids(spec, ids, other_specs),
         {:ok, waiver_list} <- read_waivers(waivers) do
      tags = Map.drop(read_tags(test_dir), MapSet.to_list(other_ids))
      waiver_list = Enum.reject(waiver_list, &MapSet.member?(other_ids, &1.id))
      check(ids, tags, waiver_list)
    end
  end

  defp all_ok(results) do
    case for({:error, problems} <- results, problem <- problems, do: problem) do
      [] -> :ok
      problems -> {:error, problems}
    end
  end

  # The obligation ids of the other specs; an id shared with this spec is a problem.
  defp other_ids(spec, ids, other_specs) do
    results = Enum.map(other_specs, fn other -> {other, spec_ids(other)} end)

    with :ok <- all_ok(Enum.map(results, fn {_other, result} -> ok_only(result) end)) do
      shared =
        for {other, {:ok, other_set}} <- results,
            id <- Enum.sort(MapSet.to_list(MapSet.intersection(ids, other_set))),
            do: "obligation #{id} is in more than one spec (#{spec} and #{other}); a tag cannot say which it covers"

      if shared == [],
        do: {:ok, Enum.reduce(results, MapSet.new(), fn {_, {:ok, set}}, acc -> MapSet.union(acc, set) end)},
        else: {:error, shared}
    end
  end

  defp ok_only({:ok, _}), do: :ok
  defp ok_only(error), do: error

  defp exists(path, :file, what) do
    if File.regular?(path), do: :ok, else: {:error, ["#{what} not found: #{path}"]}
  end

  defp exists(path, :dir, what) do
    if File.dir?(path), do: :ok, else: {:error, ["#{what} not found: #{path}"]}
  end

  # The obligation ids of the spec, from `allium plan --format tsv` (column 1).
  defp spec_ids(spec) do
    case System.cmd("allium", ["plan", "--format", "tsv", spec]) do
      {out, 0} ->
        ids =
          out
          |> String.split("\n", trim: true)
          |> Enum.map(fn line -> line |> String.split("\t") |> hd() end)
          |> MapSet.new()

        if MapSet.size(ids) == 0,
          do: {:error, ["allium plan lists no obligations for #{spec}"]},
          else: {:ok, ids}

      {_out, code} ->
        {:error, ["allium plan failed (exit #{code}) for #{spec}; see its diagnostics above"]}
    end
  rescue
    e in ErlangError -> {:error, ["cannot run allium (is it on PATH?): #{inspect(e.original)}"]}
  end

  # The waivers as maps; malformed lines and duplicate ids are problems.
  defp read_waivers(path) do
    case File.read(path) do
      {:ok, text} ->
        parsed =
          text
          |> String.split("\n")
          |> Enum.with_index(1)
          |> Enum.map(fn {line, n} -> {String.trim(line), n} end)
          |> Enum.reject(fn {line, _} -> line == "" or String.starts_with?(line, "#") end)
          |> Enum.map(&parse_waiver/1)

        waivers = for {:ok, w} <- parsed, do: w
        errors = for {:error, msg} <- parsed, do: msg

        dups =
          waivers
          |> Enum.frequencies_by(& &1.id)
          |> Enum.filter(fn {_id, count} -> count > 1 end)
          |> Enum.map(fn {id, _} -> "waiver file names #{id} more than once" end)

        if errors ++ dups == [], do: {:ok, waivers}, else: {:error, errors ++ dups}

      {:error, reason} ->
        {:error, ["cannot read waiver file #{path}: #{inspect(reason)}"]}
    end
  end

  defp parse_waiver({line, n}) do
    case String.split(line, "|", parts: 3) |> Enum.map(&String.trim/1) do
      [id, class, reason] when id != "" and reason != "" ->
        if class in @classes,
          do: {:ok, %{id: id, class: class, reason: reason, line: n}},
          else: {:error, "waiver file line #{n}: unknown class #{inspect(class)} for #{id}"}

      _ ->
        {:error, "waiver file line #{n}: expected `<id> | <class> | <reason>`"}
    end
  end

  # Tag map: obligation id => list of "file:line" where a test tags it.
  defp read_tags(dir) do
    dir
    |> Path.join("**/*.exs")
    |> Path.wildcard()
    |> Enum.sort()
    |> Enum.flat_map(fn file ->
      file
      |> File.read!()
      |> String.split("\n")
      |> Enum.with_index(1)
      |> Enum.flat_map(fn {line, n} ->
        case Regex.run(@tag_re, line) do
          [_, id] -> [{id, "#{Path.relative_to(file, dir)}:#{n}"}]
          nil -> []
        end
      end)
    end)
    |> Enum.group_by(fn {id, _} -> id end, fn {_, loc} -> loc end)
  end

  defp check(ids, tags, waivers) do
    waiver_ids = MapSet.new(waivers, & &1.id)

    unknown_tags =
      for {id, locs} <- Enum.sort(tags), not MapSet.member?(ids, id),
          do: "test tag names unknown obligation #{id} (at #{Enum.join(locs, ", ")})"

    unknown_waivers =
      for w <- waivers, not MapSet.member?(ids, w.id),
          do: "waiver names unknown obligation #{w.id} (waiver file line #{w.line})"

    stale =
      for w <- waivers, Map.has_key?(tags, w.id),
          do: "stale waiver: #{w.id} is waived (line #{w.line}) but also tagged at #{Enum.join(tags[w.id], ", ")}"

    missing =
      for id <- Enum.sort(MapSet.to_list(ids)),
          not Map.has_key?(tags, id),
          not MapSet.member?(waiver_ids, id),
          do: "obligation #{id} has neither a test tag nor a waiver"

    case unknown_tags ++ unknown_waivers ++ stale ++ missing do
      [] ->
        covered = Enum.count(ids, &Map.has_key?(tags, &1))
        {:ok, "obligation_coverage: #{covered} covered, #{MapSet.size(waiver_ids)} waived, #{MapSet.size(ids)} obligations"}

      problems ->
        {:error, problems}
    end
  end
end

ObligationCoverage.main(System.argv())
