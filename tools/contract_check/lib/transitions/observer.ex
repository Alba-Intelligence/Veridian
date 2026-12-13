# S2: the generated observer module (transitionsAllowed, terminalStays, reached_ witnesses).
# Library module of tools/contract_check (split from contract_check.exs); loaded by lib/load.exs.

defmodule ContractCheck.Transitions.Observer do
  @moduledoc false

  import ContractCheck.Transitions.Mapping, only: [load: 2]
  import ContractCheck.InstanceImports, only: [instance_imports: 1]
  import ContractCheck.Text, only: [prev: 1, cap: 1]

  # --- observer module --------------------------------------------------------------------------

  # Returns {:ok, text, out_rel} or {:error, [message]}.
  def generate(mapping_path, opts \\ []) do
    with {:ok, ctx} <- load(mapping_path, opts),
         {:ok, text} <- render(ctx) do
      out = ctx.map["observer"]["out"]
      dest = Path.join(ctx.root, out)
      File.mkdir_p!(Path.dirname(dest))
      File.write!(dest, text)
      {:ok, text, out}
    end
  end

  def render(ctx) do
    obs = ctx.map["observer"] || %{}

    with {:ok, imports} <- instance_imports(ctx) do
      sts = ctx.statuses

      ghosts = for s <- sts, do: "  var #{prev(s.var)}: #{s.var_type}"
      init_ps = for s <- sts, do: "#{prev(s.var)}' = Map()"
      step_ps = for s <- sts, do: "#{prev(s.var)}' = #{s.var}"

      allowed =
        Enum.map(sts, fn s ->
          pairs = Enum.map(s.edges, fn {a, b} -> "(#{s.to_variant[a]}, #{s.to_variant[b]})" end)

          creations =
            for {nv, targets} <- Enum.sort(s.none),
                do: "    (a == #{nv} and Set(#{Enum.map_join(targets, ", ", &s.to_variant[&1])}).contains(b)),"

          edge_line = if pairs == [], do: [], else: ["    Set(#{Enum.join(pairs, ", ")}).contains((a, b)),"]

          Enum.join(
            [
              "  // #{s.key} held by #{s.var}: " <>
                Enum.map_join(Enum.sort(s.to_variant), ", ", fn {v, q} -> "#{v}=#{q}" end) <>
                Enum.map_join(Enum.sort(s.none), "", fn {nv, t} -> "; none #{nv} creates #{Enum.join(t, ", ")}" end),
              "  def allowed#{cap(s.var)}(a: #{s.vtype}, b: #{s.vtype}): bool = or {",
              "    a == b,"
            ] ++ edge_line ++ creations ++ ["  }"],
            "\n"
          )
        end)

      ta =
        Enum.flat_map(sts, fn s ->
          [
            "    #{prev(s.var)}.keys() == #{s.var}.keys(),",
            "    #{s.var}.keys().forall(k => allowed#{cap(s.var)}(#{prev(s.var)}.get(k), #{s.var}.get(k))),"
          ]
        end)

      ts =
        for s <- sts, s.terminal != [] do
          "    #{s.var}.keys().forall(k => not(Set(#{Enum.map_join(s.terminal, ", ", &s.to_variant[&1])}).contains(#{prev(s.var)}.get(k))) or #{s.var}.get(k) == #{prev(s.var)}.get(k)),"
        end

      ts = if ts == [], do: ["    true,"], else: ts

      witnesses =
        for s <- sts, {a, b} <- s.edges do
          w = witness(s.entity, a, b)

          "  val reached_#{w} = observed and #{s.var}.keys().exists(k => #{prev(s.var)}.get(k) == #{s.to_variant[a]} and #{s.var}.get(k) == #{s.to_variant[b]})\n" <>
            "  val notReached_#{w} = not(reached_#{w})"
        end

      lines =
        [
          "// GENERATED FROM ALLIUM: do not edit",
          "// GENERATED from #{ctx.spec} and #{ctx.mapping} by tools/contract_check; do not edit.",
          "// Regenerate: elixir tools/contract_check/contract_check.exs generate --mapping #{ctx.mapping}",
          "// Observer (spike S2, D-127 ladder step 2): imports #{ctx.map["instance"]["module"]} unchanged and checks each",
          "// status change against the Allium transition graphs of #{ctx.spec} through the mapping.",
          "// Run: quint run <this file> --init obsInit --step obsStep --invariants transitionsAllowed terminalStays",
          "",
          "module #{obs["module"]} {"
        ] ++
          imports ++
          [
            "",
            "  // Ghosts: observed is false in the initial state only; prev<Var> is <Var> in the previous state.",
            "  var observed: bool"
          ] ++
          ghosts ++
          [
            "",
            "  action obsInit = all { init, observed' = false, #{Enum.join(init_ps, ", ")} }",
            "  action obsStep = all { step, observed' = true, #{Enum.join(step_ps, ", ")} }",
            ""
          ] ++
          Enum.intersperse(allowed, "") ++
          [
            "",
            "  // Every status change is no change, an edge of the Allium graph, or a declared creation.",
            "  val transitionsAllowed = not(observed) or and {"
          ] ++
          ta ++
          ["  }", "", "  // A terminal status is never left.", "  val terminalStays = not(observed) or and {"] ++
          ts ++
          ["  }", "", "  // Per edge: reached_ (a witness for --witnesses) and notReached_ (meant to be violated)."] ++
          witnesses ++ ["}", ""]

      {:ok, Enum.join(lines, "\n")}
    end
  end

  def witness(entity, a, b), do: "#{entity}_#{a}_#{b}"
end
