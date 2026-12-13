# S3a: the binding cases of an action and the binding checks (no silent drop).
# Library module of tools/contract_check (split from contracts.exs); loaded by lib/load.exs.

defmodule ContractCheck.Contracts.Bindings do
  @moduledoc false

  alias ContractCheck.Invariants, as: Inv
  import ContractCheck.Text, only: [blank?: 1]

  # --- the binding checks (no silent drop) ---------------------------------------------------------

  def cases(ctx, action) do
    b = ctx.map["bindings"][action] || %{}

    all =
      case b["cases"] do
        name when is_binary(name) -> (ctx.map["case_sets"] || %{})[name] || []
        l when is_list(l) -> l
        _ -> []
      end

    # `only`: the cases of a shared set this action can take; another one leaves it unmatched (bindingTotal).
    case b["only"] do
      l when is_list(l) -> Enum.filter(all, &(&1["case"] in l))
      _ -> all
    end
  end

  def binding_errors(ctx) do
    map = ctx.map
    params = map["params"] || %{}
    unmod = map["unmodelled_params"] || %{}
    rules = ctx.rules
    step_names = Enum.map(ctx.step.entries, & &1.name)

    param_errs =
      Enum.flat_map(params, fn {p, d} ->
        cond do
          not is_map(d) or blank?(d["type"]) or blank?(d["init"]) -> ["params #{p} needs type and init"]
          d["entity"] && Inv.entity(ctx, d["entity"]) == nil -> ["params #{p}: entity #{d["entity"]} is not declared"]
          true -> []
        end
      end) ++
        for({p, r} <- unmod, blank?(r), do: "unmodelled_params #{p} has no reason") ++
        for(p <- Map.keys(params), Map.has_key?(unmod, p), do: "parameter #{p} is both in params and in unmodelled_params")

    sets =
      for {n, l} <- map["case_sets"] || %{}, not is_list(l), do: "case_sets #{n} is not a list of cases"

    bind_errs =
      Enum.flat_map(map["bindings"] || %{}, fn {a, b} ->
        cs = cases(ctx, a)

        base =
          cond do
            ctx.actions[a] == nil -> ["bindings names action #{a}, which #{map["model"]} does not declare"]
            a not in step_names -> ["bindings names action #{a}, which the step of #{map["model"]} does not call"]
            not is_map(b) -> ["bindings #{a} is not an object"]
            is_binary(b["cases"]) and (map["case_sets"] || %{})[b["cases"]] == nil -> ["bindings #{a} names case set #{b["cases"]}, which case_sets does not declare"]
            is_list(b["only"]) and length(cs) != length(b["only"]) -> ["bindings #{a}: only names cases that #{inspect(b["cases"])} does not declare"]
            cs == [] -> ["bindings #{a} has no cases"]
            true -> []
          end

        names = Enum.map(cs, & &1["case"])
        dup = Enum.uniq(names -- Enum.uniq(names))

        base ++
          Enum.map(dup, &"bindings #{a}: case #{&1} is declared more than once") ++
          Enum.flat_map(cs, fn c -> case_errors(ctx, a, c, rules, params, unmod) end)
      end)

    tag_errs =
      for {a, d} <- Enum.sort(ctx.actions),
          t <- d.tags,
          [base, rule] <- [String.split(t, "#", parts: 2)],
          base == ctx.spec_base,
          not Enum.any?(cases(ctx, a), &(rule in (&1["rules"] || []))),
          not Map.has_key?(map["unbound_tags"] || %{}, "#{a}: #{rule}"),
          do: "action #{a} is tagged #{t} but no binding case names it and unbound_tags does not list it (no silent drop)"

    unbound_errs =
      Enum.flat_map(map["unbound_tags"] || %{}, fn {k, r} ->
        case Regex.run(~r/^(\w+):\s*(\w+)$/, k) do
          [_, a, rule] ->
            cond do
              blank?(r) -> ["unbound_tags #{k} has no reason"]
              ctx.actions[a] == nil -> ["unbound_tags #{k}: action #{a} is not declared in #{map["model"]}"]
              rules[rule] == nil -> ["unbound_tags #{k}: #{rule} is not a rule of #{ctx.spec_rel}"]
              "#{ctx.spec_base}##{rule}" not in ctx.actions[a].tags -> ["unbound_tags #{k}: action #{a} is not tagged #{ctx.spec_base}##{rule}"]
              true -> []
            end

          _ ->
            ["unbound_tags key #{k} is not of the form \"action: Rule\""]
        end
      end)

    clash =
      for n <- ["observed", "lastAction", "lastCase", "obsInit", "obsStep", "contractHolds", "bindingTotal", "S3_NO_PARAM", "s3case", "s3v", "s3Verdicts", "obsReset"],
          Regex.match?(~r/\b(?:var|val|def|action|const|type)\s+#{n}\b/, ctx.own_src),
          do: "generated name #{n} is already declared in #{map["model"]}"

    param_errs ++ sets ++ bind_errs ++ tag_errs ++ unbound_errs ++ clash
  end

  defp case_errors(ctx, a, c, rules, params, unmod) do
    where = "bindings #{a} case #{inspect(c["case"])}"
    rs = c["rules"] || []

    cond do
      not is_map(c) -> ["bindings #{a}: a case is not an object"]
      blank?(c["case"]) -> ["bindings #{a}: a case has no name"]
      blank?(c["guard"]) -> ["#{where} has no guard"]
      not is_list(rs) -> ["#{where}: rules is not a list"]
      rs == [] and blank?(c["reason"]) -> ["#{where} binds no rule and gives no reason"]
      true ->
        args = c["args"] || %{}

        Enum.flat_map(rs, fn r ->
          case rules[r] do
            nil -> ["#{where} names #{r}, which is not a rule of #{ctx.spec_rel}"]
            rule ->
              Enum.flat_map(rule.params, fn {p, ent} ->
                cond do
                  Map.has_key?(params, p) and not Map.has_key?(args, p) -> ["#{where} binds #{r} but not its parameter #{p}"]
                  Map.has_key?(params, p) and ent && params[p]["entity"] && ent != params[p]["entity"] ->
                    ["parameter #{p} of #{r} is a #{ent}; params says #{params[p]["entity"]}"]
                  Map.has_key?(params, p) or Map.has_key?(unmod, p) -> []
                  true -> ["#{r}: trigger parameter #{p} is neither in params nor in unmodelled_params"]
                end
              end)
          end
        end) ++
          for(p <- Map.keys(args), not Map.has_key?(params, p), do: "#{where} binds #{p}, which params does not declare")
    end
  end
end
