# S3a: the compile report (one line per clause per context, and the counts).
# Library module of tools/contract_check (split from contracts.exs); loaded by lib/load.exs.

defmodule ContractCheck.Contracts.Report do
  @moduledoc false

  import ContractCheck.Contracts.Compiler, only: [guard_line: 1]

  # --- report ------------------------------------------------------------------------------------

  def report_lines(%{clauses: cl, contexts: cxs, ctx: ctx}) do
    per =
      Enum.map(cl, fn c ->
        what = if c.kind == :requires, do: "requires #{c.index}", else: "ensures #{c.index}.#{c.stmt}"
        g = if c.guard, do: " [if #{c.guard}]", else: ""

        detail =
          case c.disposition do
            :compiled -> "val #{c.val} = #{c.quint}"
            _ -> Enum.join(c.reasons, "; ")
          end

        "#{c.context} | #{c.rule} #{what} `#{c.text}`#{g}: #{c.disposition}; #{detail}"
      end)

    bound = for {_, cx} <- cxs, r <- cx.rules, uniq: true, do: r

    req_rows = for c <- cl, c.kind == :requires, do: {{c.rule, c.index}, c.disposition}
    req_keys = req_rows |> Enum.map(&elem(&1, 0)) |> Enum.uniq()
    req_compiled = Enum.count(req_keys, fn k -> Enum.any?(req_rows, &(&1 == {k, :compiled})) end)
    ens_rows = for c <- cl, c.kind == :ensures, do: {{c.rule, c.index, c.stmt}, c.disposition}
    ens_keys = ens_rows |> Enum.map(&elem(&1, 0)) |> Enum.uniq()
    ens_compiled = Enum.count(ens_keys, fn k -> Enum.any?(ens_rows, &(&1 == {k, :compiled})) end)
    count = fn rows, d -> Enum.count(rows, &(elem(&1, 1) == d)) end

    tagged =
      for {a, d} <- Enum.sort(ctx.actions), t <- d.tags, [b, r] <- [String.split(t, "#", parts: 2)], b == ctx.spec_base, do: {r, a}

    others =
      tagged
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
      |> Enum.reject(fn {r, _} -> r in bound end)
      |> Enum.map(fn {r, as} ->
        rule = ctx.rules[r]
        nreq = Enum.count(rule.items, &match?({%{"Clause" => %{"keyword" => "requires"}}, _}, &1))
        nens = Enum.count(rule.items, &match?({%{"Clause" => %{"keyword" => "ensures"}}, _}, &1))
        why = Enum.map_join(as, "; ", &((ctx.map["unbound_tags"] || %{})["#{&1}: #{r}"] || "?"))
        "#{r}: tagged on #{Enum.join(as, ", ")}; not bound, not compiled (counted: #{nreq} requires, #{nens} ensures clauses); #{why}"
      end)

    [guard_line(ctx)] ++
      per ++
      ["contexts: " <> Enum.map_join(cxs, "; ", fn {k, cx} -> "#{k} <- " <> Enum.map_join(cx.members, ", ", fn {a, c} -> "#{a}[#{c}]" end) end)] ++
      others ++
      [
        "rules bound: #{length(bound)} (#{Enum.join(bound, ", ")})",
        "requires of bound rules: #{length(req_keys)}; compiled in at least one context: #{req_compiled}",
        "requires entries over contexts: #{length(req_rows)}: #{count.(req_rows, :compiled)} compiled, #{count.(req_rows, :skipped)} skipped, #{count.(req_rows, :refused)} refused",
        "ensures statements of bound rules: #{length(ens_keys)}; compiled in at least one context: #{ens_compiled}",
        "ensures entries over contexts: #{length(ens_rows)}: #{count.(ens_rows, :compiled)} compiled, #{count.(ens_rows, :skipped)} skipped, #{count.(ens_rows, :refused)} refused, #{count.(ens_rows, :superseded)} superseded"
      ]
  end
end
