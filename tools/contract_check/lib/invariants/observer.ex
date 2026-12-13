# S4: the generated module (compiled vals, agreement vals with the hand-written ones, witnesses).
# Library module of tools/contract_check (split from invariants.exs); loaded by lib/load.exs.

defmodule ContractCheck.Invariants.Observer do
  @moduledoc false

  import ContractCheck.Invariants.Dispositions, only: [compile: 2]

  # --- generated module ---------------------------------------------------------------------------

  def generate(mapping_path, opts \\ []) do
    with {:ok, r} <- compile(mapping_path, opts),
         {:ok, text} <- render(r) do
      out = r.ctx.map["observer"]["out"]
      dest = Path.join(r.ctx.root, out)
      File.mkdir_p!(Path.dirname(dest))
      File.write!(dest, text)
      {:ok, text, out}
    end
  end

  defp gen_names(i) do
    base = [i.name, "violated_" <> i.name]

    base ++
      if(i.tagged,
        do: ["violatedHand_" <> i.name] ++ if(i.disposition == :compiled, do: ["noCompiledOnlyFailure_" <> i.name, "noHandOnlyFailure_" <> i.name], else: []),
        else: [])
  end

  def render(%{invariants: invs, ctx: ctx}) do
    with {:ok, imports} <- ContractCheck.instance_imports(%{root: ctx.root, mapping: ctx.mapping, map: ctx.map}) |> wrap() do
      emitted = Enum.filter(invs, &(&1.disposition in [:compiled, :vacuous]))
      names = Enum.flat_map(emitted, &gen_names/1)

      clashes =
        for n <- names, Regex.match?(~r/\b(?:var|val|def|action|const|type)\s+#{Regex.escape(n)}\b/, ctx.model_src),
            do: "generated name #{n} is already declared in #{ctx.map["model"]}"

      if clashes != [] do
        {:error, clashes}
      else
        m = ctx.model_module

        body =
          Enum.flat_map(invs, fn i ->
            case i.disposition do
              d when d in [:compiled, :vacuous] ->
                head =
                  if d == :compiled,
                    do: ["  // #{i.name}: compiled. Allium: #{i.clause}"],
                    else: ["  // #{i.name}: VACUOUS on #{m}, waived, not checked as a pass (DP6). Allium: #{i.clause}"] ++
                            Enum.map(i.reasons, &"  //   #{&1}")

                hand =
                  if i.tagged do
                    ["  val violatedHand_#{i.name} = not(#{i.tagged})"] ++
                      if d == :compiled,
                        do: [
                          "  // Agreement with the hand-written #{m}.#{i.tagged} (tag), checked as invariants:",
                          "  val noCompiledOnlyFailure_#{i.name} = #{i.name} or not(#{i.tagged})",
                          "  val noHandOnlyFailure_#{i.name} = #{i.tagged} or not(#{i.name})"
                        ],
                        else: []
                  else
                    []
                  end

                head ++ ["  val #{i.name} = #{i.quint}", "  val violated_#{i.name} = not(#{i.name})"] ++ hand ++ [""]

              d ->
                ["  // #{i.name}: #{d}. " <> Enum.join(i.reasons, "; "), ""]
            end
          end)

        lines =
          [
            "// GENERATED FROM ALLIUM: do not edit",
            "// GENERATED from #{ctx.spec_rel} and #{ctx.mapping} by tools/contract_check; do not edit.",
            "// Regenerate: elixir tools/contract_check/invariants.exs generate --mapping #{ctx.mapping}",
            "// Invariants (spike S4, D-127 ladder step 4): imports #{ctx.map["instance"]["module"]} unchanged and states the",
            "// invariants of #{ctx.spec_rel} compiled through the mapping, next to the hand-written vals they are tagged with.",
            "// Check: elixir tools/contract_check/invariants.exs check --mapping #{ctx.mapping}",
            "",
            "module #{ctx.map["observer"]["module"]} {"
          ] ++ imports ++ [""] ++ body ++ ["}", ""]

        {:ok, Enum.join(lines, "\n")}
      end
    end
  end

  defp wrap({:error, m}) when is_binary(m), do: {:error, [m]}
  defp wrap(x), do: x
end
