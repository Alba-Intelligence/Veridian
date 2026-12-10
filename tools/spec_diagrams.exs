# Generates Mermaid state diagrams from the Allium specs (docs/design/mermaid-plan.md).
#
#   elixir tools/spec_diagrams.exs [--specs DIR] [--out DIR] [--allium CMD] [--target FILE ...]
#
# One diagram file per spec that declares transitions, plus docs/diagrams/README.md
# indexing them. States, edges and terminal states come from `allium model`. The
# initial state comes from the creation calls (`Entity.created(...)`) anywhere in
# the specs, and is drawn only when every creation of that entity sets the field
# to the same declared state; otherwise it is omitted. Edge labels are drawn only
# for the specs in @labelled_specs; there each edge's rules come from the AST walk
# in spec_diagrams_labels.exs, and an edge with no producing rule fails the run.
#
# State names that Mermaid reads as syntax are aliased: `state "end" as s_end`.
# Output is deterministic and uses only the Elixir standard library.
# SPEC_DIAGRAMS_LIB=1 loads the module without running the CLI (used by the tests).

Code.require_file(Path.join(__DIR__, "spec_diagrams_labels.exs"))

defmodule SpecDiagrams do
  @moduledoc false

  alias SpecDiagrams.Labels

  @default_specs "specs"
  @default_out "docs/diagrams"
  @labelled_specs ["07-julia-workers.allium"]

  # Words the Mermaid state-diagram grammar reads as syntax (declarations, notes,
  # styling, layout, and the flowchart words it shares), compared case-insensitively.
  # Written from knowledge of the Mermaid grammar; no Mermaid parser is installed to
  # check the list, so the alias lines are the only evidence and the tests pin them.
  @reserved ~w(state note end direction class classdef style as hide default click call href link subgraph graph linkstyle acctitle accdescr left right of fork join choice)

  @header_labelled """
  Regenerate with `veridian-diagram-check` after a spec change; the gate fails
  while this file is stale. Each edge is labelled with the rules whose effects
  set the field to the target state from a state the rule admits. `[*]` marks
  the initial state (where the rules create the entity) and the terminal states.
  """

  @header_plain """
  Regenerate with `veridian-diagram-check` after a spec change; the gate fails
  while this file is stale. Edges are unlabelled: the rules that make each
  transition are in the spec. `[*]` marks the terminal states, and the initial
  state only where every creation of the entity sets the field to the same state.
  """

  # ---------------------------------------------------------------- entry points

  @doc """
  Returns `{:ok, [{file_name, content}]}`, or `{:error, messages}` when a labelled
  edge cannot be attributed to a rule or a state name cannot be aliased. `targets`
  is `:all` (every spec with transitions, plus the README) or a list of spec file
  names. `labelled` lists the specs whose edges are labelled.
  """
  def generate(specs_dir, targets \\ :all, opts \\ []) do
    allium = Keyword.get(opts, :allium, "allium")
    labelled = Keyword.get(opts, :labelled, @labelled_specs)

    # Sorted by file name, not by path: the order of the README and the rules
    # must not depend on the group directories (D-120).
    files =
      specs_dir |> Path.join("**/*.allium") |> Path.wildcard() |> Enum.sort_by(&Path.basename/1)

    with {:ok, specs} <- load_all(files, allium) do
      ctx = context(specs, labelled, specs_dir)
      missing = missing_targets(targets, specs, specs_dir)

      {rendered, errors} =
        Enum.reduce(selected(specs, targets), {[], missing}, fn spec, {ok_acc, err_acc} ->
          case render_spec(spec, ctx) do
            :skip -> {ok_acc, err_acc}
            {:ok, entry} -> {ok_acc ++ [entry], err_acc}
            {:error, msgs} -> {ok_acc, err_acc ++ msgs}
          end
        end)

      if errors != [] do
        {:error, errors}
      else
        readme = if targets == :all, do: [{"README.md", readme(rendered, labelled)}], else: []
        {:ok, Enum.map(rendered, fn {name, content, _} -> {name, content} end) ++ readme}
      end
    end
  end

  def main(argv) do
    {opts, _, _} =
      OptionParser.parse(argv,
        strict: [specs: :string, out: :string, allium: :string, target: :keep]
      )

    specs = Keyword.get(opts, :specs, @default_specs)
    out = Keyword.get(opts, :out, @default_out)
    allium = Keyword.get(opts, :allium, "allium")

    targets =
      case Keyword.get_values(opts, :target) do
        [] -> :all
        given -> given
      end

    case generate(specs, targets, allium: allium) do
      {:ok, files} ->
        File.mkdir_p!(out)
        Enum.each(files, fn {name, content} -> File.write!(Path.join(out, name), content) end)
        IO.puts("spec_diagrams: wrote #{length(files)} file(s) to #{out}")

      {:error, messages} ->
        Enum.each(messages, &IO.puts(:stderr, "spec_diagrams: " <> &1))
        System.halt(1)
    end
  end

  # ---------------------------------------------------------------- loading

  defp load_all(files, allium) do
    Enum.reduce_while(files, {:ok, []}, fn file, {:ok, acc} ->
      case load(file, allium) do
        {:ok, spec} -> {:cont, {:ok, acc ++ [spec]}}
        {:error, _} = err -> {:halt, err}
      end
    end)
  end

  defp load(file, allium) do
    with {:ok, model} <- allium_json(allium, "model", file),
         {:ok, ast} <- allium_json(allium, "parse", file) do
      decls = get_in(ast, ["module", "declarations"]) || []

      blocks = for %{"Block" => b} <- decls, do: b

      rules =
        for b <- blocks, b["kind"] == "Rule" do
          %{name: b["name"]["name"], clauses: clauses_of(b["items"] || [])}
        end

      {:ok,
       %{
         name: Path.basename(file),
         path: file,
         entities: model["entities"] || [],
         rules: Enum.map(rules, &rule_view/1),
         blocks: blocks
       }}
    end
  end

  defp rule_view(%{name: name, clauses: clauses}) do
    %{
      name: name,
      when: Keyword.get_values(clauses, :when),
      requires: Keyword.get_values(clauses, :requires),
      ensures: Keyword.get_values(clauses, :ensures)
    }
  end

  defp clauses_of(items) do
    for %{"kind" => %{"Clause" => %{"keyword" => kw, "value" => v}}} <- items,
        do: {String.to_atom(kw), v}
  end

  defp allium_json(allium, cmd, file) do
    case System.cmd(allium, [cmd, file]) do
      {out, 0} ->
        case JSON.decode(out) do
          {:ok, value} -> {:ok, value}
          {:error, reason} -> {:error, "allium #{cmd} #{file}: bad JSON (#{inspect(reason)})"}
        end

      {out, status} ->
        {:error, "allium #{cmd} #{file} exited #{status}: #{String.trim(out)}"}
    end
  rescue
    e in ErlangError -> {:error, "cannot run #{allium}: #{inspect(e.original)}"}
  end

  # ---------------------------------------------------------------- selection

  defp selected(specs, :all), do: specs
  defp selected(specs, names), do: Enum.filter(specs, &(&1.name in names))

  defp missing_targets(:all, _specs, _specs_dir), do: []

  defp missing_targets(names, specs, specs_dir) do
    known = Enum.map(specs, & &1.name)

    for name <- names, name not in known,
        do: "target not found in #{specs_dir}: #{name}"
  end

  # ---------------------------------------------------------------- context

  # Creations are gathered from the whole AST of every spec. A creation whose
  # object is not a declared entity name is unresolved; one such creation means
  # no initial state can be certain, so none is drawn.
  defp context(specs, labelled, specs_dir) do
    known = MapSet.new(for spec <- specs, e <- spec.entities, do: e["name"])

    creations =
      for spec <- specs, block <- spec.blocks, c <- creations_in(block) do
        {resolve(elem(c, 0), known), elem(c, 1)}
      end

    %{
      specs_dir: specs_dir,
      labelled: labelled,
      specs: specs,
      all_rules: Enum.flat_map(specs, & &1.rules),
      rels: Labels.relationships(specs),
      creations: creations
    }
  end

  defp resolve(name, known), do: if(MapSet.member?(known, name), do: name)

  # Every `X.created(...)` call in the tree: {object name or nil, fields}.
  defp creations_in(v) do
    case v do
      %{"Call" => %{"function" => %{"MemberAccess" => %{"field" => %{"name" => "created"}, "object" => obj}}, "args" => args}} ->
        [{entity_name(obj), fields_of(args)} | Enum.flat_map(Map.values(v), &creations_in/1)]

      %{} = m ->
        Enum.flat_map(Map.values(m), &creations_in/1)

      list when is_list(list) ->
        Enum.flat_map(list, &creations_in/1)

      _ ->
        []
    end
  end

  # Named arguments as %{field => state name, or nil when not a plain name}.
  # Positional arguments make the creation's fields unknown.
  defp fields_of(args) do
    if Enum.all?(args, &match?(%{"Named" => _}, &1)) do
      for %{"Named" => %{"name" => %{"name" => f}, "value" => value}} <- args,
          into: %{},
          do: {f, state_name(value)}
    else
      :unknown
    end
  end

  defp entity_name(%{"Ident" => %{"name" => n}}), do: n
  defp entity_name(%{"QualifiedName" => %{"name" => n}}), do: n
  defp entity_name(_), do: nil

  defp state_name(%{"Ident" => %{"name" => s}}), do: s
  defp state_name(_), do: nil

  # The one declared state that every creation of `entity` gives `field`, or nil.
  defp initial_state(ctx, entity, field, states) do
    if Enum.any?(ctx.creations, fn {name, _} -> is_nil(name) end) do
      nil
    else
      values =
        for {name, fields} <- ctx.creations, name == entity do
          case fields do
            %{^field => s} when is_binary(s) -> s
            _ -> :unknown
          end
        end

      case Enum.uniq(values) do
        [s] when is_binary(s) -> if s in states, do: s, else: nil
        _ -> nil
      end
    end
  end

  # ---------------------------------------------------------------- per spec

  # Returns {:ok, {file_name, content, graph_infos}}, :skip for a spec with no
  # transitions, or {:error, messages}.
  defp render_spec(spec, ctx) do
    graphs = for e <- spec.entities, g <- e["transition_graphs"] || [], do: {e["name"], g}
    labelled? = spec.name in ctx.labelled

    if graphs == [] do
      :skip
    else
      {sections, infos, errors} =
        Enum.reduce(graphs, {[], [], []}, fn {entity, graph}, {sec, inf, err} ->
          case render_graph(ctx, spec, entity, graph, labelled?) do
            {:ok, lines, info} -> {sec ++ [lines], inf ++ [info], err}
            {:error, msgs} -> {sec, inf, err ++ msgs}
          end
        end)

      if errors == [] do
        header = [
          "<!-- GENERATED by tools/spec_diagrams.exs from #{Path.join(Path.basename(ctx.specs_dir), Path.relative_to(spec.path, ctx.specs_dir))}. DO NOT EDIT. -->",
          "# State diagrams: #{spec.name}",
          "",
          String.trim_trailing(if labelled?, do: @header_labelled, else: @header_plain),
          ""
        ]

        body = Enum.map(sections, &(Enum.join(&1, "\n") <> "\n"))
        content = Enum.join(header, "\n") <> "\n" <> Enum.join(body, "\n")
        {:ok, {Path.rootname(spec.name) <> ".md", content, infos}}
      else
        {:error, Enum.map(errors, &(spec.name <> ": " <> &1))}
      end
    end
  end

  defp render_graph(ctx, spec, entity, graph, labelled?) do
    field = graph["field"]
    states = graph["states"]
    edges = graph["edges"]
    terminal = graph["terminal"] || []
    where = "#{entity}.#{field}"

    aliased = states |> Enum.filter(&reserved?/1) |> Enum.sort()
    clashes = Enum.filter(aliased, &("s_" <> &1 in states))

    with :ok <- check_clashes(clashes, where),
         {:ok, labels} <- edge_labels(ctx, spec, where, field, graph, labelled?) do
      initial = initial_state(ctx, entity, field, states)

      touched =
        MapSet.new(
          Enum.flat_map(edges, &[&1["from"], &1["to"]]) ++ terminal ++ List.wrap(initial)
        )

      isolated =
        states
        |> Enum.reject(&(reserved?(&1) or MapSet.member?(touched, &1)))
        |> Enum.sort()

      lines =
        ["## #{where}", "", "```mermaid", "stateDiagram-v2", "    direction LR"] ++
          Enum.map(aliased, fn s -> ~s(    state "#{s}" as #{node_id(s)}) end) ++
          Enum.map(isolated, &"    state #{&1}") ++
          if(initial, do: ["    [*] --> #{node_id(initial)}"], else: []) ++
          Enum.map(edges, fn %{"from" => a, "to" => b} ->
            label = if labelled?, do: " : " <> Enum.join(labels[{a, b}], ", "), else: ""
            "    #{node_id(a)} --> #{node_id(b)}#{label}"
          end) ++
          Enum.map(terminal, &"    #{node_id(&1)} --> [*]") ++ ["```"]

      info = %{
        graph: where,
        states: length(states),
        edges: length(edges),
        terminals: length(terminal),
        labelled: labelled?,
        initial: initial
      }

      {:ok, lines, info}
    end
  end

  defp check_clashes([], _where), do: :ok

  defp check_clashes(clashes, where) do
    {:error,
     ["#{where}: alias #{Enum.map_join(clashes, ", ", &("s_" <> &1))} collides with a state of that name"]}
  end

  # Labelled specs only: the rules that witness each edge. Returns {:ok, map} with
  # {from, to} => rule names, or {:error, messages} for an unattributable edge.
  defp edge_labels(_ctx, _spec, _where, _field, _graph, false), do: {:ok, %{}}

  defp edge_labels(ctx, _spec, where, field, graph, true) do
    same_field =
      for s <- ctx.specs, e <- s.entities, g <- e["transition_graphs"] || [], g["field"] == field,
          do: g

    if length(same_field) > 1 do
      {:error,
       ["#{where}: field #{field} has transitions in more than one entity, so rules cannot be attributed by field name"]}
    else
      states = MapSet.new(graph["states"])

      {labels, missing} =
        Enum.reduce(graph["edges"], {%{}, []}, fn %{"from" => a, "to" => b}, {lab, miss} ->
          case Labels.attribute(a, b, field, states, ctx.all_rules, ctx.rels) do
            [] -> {lab, miss ++ ["#{where}: edge #{a} --> #{b} has no producing rule"]}
            names -> {Map.put(lab, {a, b}, names), miss}
          end
        end)

      if missing == [], do: {:ok, labels}, else: {:error, missing}
    end
  end

  # Mermaid id of a state: reserved names get an alias so they are never read as syntax.
  defp reserved?(name), do: String.downcase(name) in @reserved
  defp node_id(name), do: if(reserved?(name), do: "s_" <> name, else: name)

  # ---------------------------------------------------------------- index

  defp readme(rendered, labelled) do
    rows =
      for {name, _content, infos} <- rendered, info <- infos do
        "| [#{name}](#{name}) | #{info.graph} | #{info.states} | #{info.edges} | " <>
          "#{info.terminals} | #{if info.labelled, do: "yes", else: "no"} | " <>
          "#{info.initial || "omitted"} |"
      end

    infos = Enum.flat_map(rendered, fn {_, _, i} -> i end)
    initial_drawn = Enum.count(infos, & &1.initial)

    [
      "<!-- GENERATED by tools/spec_diagrams.exs. DO NOT EDIT. -->",
      "# State diagrams: index",
      "",
      "One diagram file per spec that declares transitions, generated from `specs/` by",
      "`elixir tools/spec_diagrams.exs`. `veridian-diagram-check` fails while this index",
      "or any diagram is stale.",
      "",
      "Edge labels are drawn only for the labelled specs (#{Enum.map_join(labelled, ", ", &"`#{&1}`")});",
      "elsewhere the edges are unlabelled. The initial state is \"omitted\" in the table",
      "where the creations of the entity do not all set the field to one declared state.",
      "",
      "Totals: #{length(rendered)} diagram file(s), #{length(infos)} graph(s), " <>
        "#{Enum.sum(Enum.map(infos, & &1.edges))} edge(s), " <>
        "#{Enum.sum(Enum.map(infos, & &1.terminals))} terminal state(s), " <>
        "#{initial_drawn} initial state(s) drawn.",
      "",
      "| Diagram | Graph | States | Edges | Terminal | Labelled | Initial state |",
      "|---|---|---|---|---|---|---|"
    ]
    |> Kernel.++(rows)
    |> Enum.join("\n")
    |> Kernel.<>("\n")
  end
end

unless System.get_env("SPEC_DIAGRAMS_LIB"), do: SpecDiagrams.main(System.argv())
