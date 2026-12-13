# S3a compile: binding contexts, the requires and ensures clauses of each rule (sequence) and their
# dispositions.
# Library module of tools/contract_check (split from contracts.exs); loaded by lib/load.exs.

defmodule ContractCheck.Contracts.Compiler do
  @moduledoc false

  alias ContractCheck.Invariants, as: Inv
  import ContractCheck.Contracts.Loader, only: [load: 2]
  import ContractCheck.Contracts.Bindings, only: [cases: 2]
  import ContractCheck.Contracts.Ensures, only: [bind_let: 3, walk: 4, updates_of: 1]
  import ContractCheck.Contracts.States, only: [at: 3, finalize: 1, unpin: 1, state: 2, and_all: 1]

  # --- compile: dispositions per binding context ----------------------------------------------------

  # Returns {:ok, %{clauses, contexts, ctx}} or {:error, [message]}.
  def compile(mapping_path, opts \\ []) do
    with {:ok, ctx} <- load(mapping_path, opts) do
      contexts = contexts(ctx)

      {clauses, errs} =
        Enum.flat_map_reduce(contexts, [], fn {key, cx}, errs ->
          {cl, e} = compile_context(ctx, key, cx.rules)
          {cl, errs ++ e}
        end)

      case Enum.uniq(errs) do
        [] -> {:ok, %{clauses: clauses, contexts: contexts, ctx: ctx}}
        e -> {:error, e}
      end
    end
  end

  # [{"R1 then R2", %{rules, id, members: [{action, case}]}}], in a stable order.
  defp contexts(ctx) do
    for {a, _} <- Enum.sort(ctx.map["bindings"]), c <- cases(ctx, a), (c["rules"] || []) != [], reduce: [] do
      acc ->
        key = Enum.join(c["rules"], " then ")

        case List.keyfind(acc, key, 0) do
          nil -> acc ++ [{key, %{rules: c["rules"], id: Enum.join(c["rules"], "_then_"), members: [{a, c["case"]}]}}]
          {_, cx} -> List.keyreplace(acc, key, 0, {key, %{cx | members: cx.members ++ [{a, c["case"]}]}})
        end
    end
  end

  defp compile_context(ctx, key, rule_names) do
    k = length(rule_names)

    per_rule =
      rule_names
      |> Enum.with_index()
      |> Enum.map(fn {r, p} -> {r, p, rule_parts(ctx, ctx.rules[r])} end)

    errs = Enum.flat_map(per_rule, fn {_, _, parts} -> parts.errors end)

    # Updates of each rule (for the intermediate states).
    updates = Map.new(per_rule, fn {_, p, parts} -> {p + 1, updates_of(parts.leaves)} end)
    sx = %{updates: updates, k: k, params: all_params(ctx), guard: guard_state(ctx)}

    clauses =
      Enum.flat_map(per_rule, fn {r, p, parts} ->
        pre = state(p, k)
        post = state(p + 1, k)

        reqs =
          for {req, i} <- Enum.with_index(parts.requires) do
            base = %{context: key, rule: r, kind: :requires, index: i, stmt: nil, text: req.text, guard: nil}

            case req.res do
              {:ok, ir, _} ->
                case at(ir, pre, sx) do
                  {:ok, q} -> Map.merge(base, %{disposition: :compiled, quint: finalize(q), ir: unpin(q), reasons: []})
                  {:no, is} -> dispose(base, is)
                end

              {:no, is, _} ->
                dispose(base, is)
            end
          end

        later = for {_, q, lp} <- per_rule, q > p, l <- lp.leaves, do: {q, l}

        ens =
          for l <- parts.leaves do
            base = %{context: key, rule: r, kind: :ensures, index: l.clause, stmt: l.stmt, text: l.text, guard: l.guard_text}
            ensure_clause(base, l, pre, post, later, sx, k)
          end

        reqs ++ ens
      end)

    {Enum.map(clauses, &Map.put(&1, :val, val_name(&1, key, rule_names))), errs}
  end

  # The state an `if` guard in an ensures reads: :pre (default, the owner's decision) or :resulting
  # (the Allium language reference). The mapping key is validated by required/2.
  defp guard_state(ctx), do: if(ctx.map["guard_state"] == "resulting", do: :resulting, else: :pre)

  def guard_words(ctx) do
    if guard_state(ctx) == :pre, do: "state before the rule (guard_state pre)", else: "resulting state (guard_state resulting)"
  end

  def guard_line(ctx) do
    if guard_state(ctx) == :pre do
      "guard_state: pre (an `if` guard in an ensures reads the state before the rule; the owner's decision, " <>
        "which deviates from the Allium language reference; tools/README.md, S3a)"
    else
      "guard_state: resulting (an `if` guard in an ensures reads the resulting state, as the Allium language reference)"
    end
  end

  # The state the guards of rule q (0-based) of a sequence read: the state before q (pre) or after q.
  defp guard_state_of(sx, q, k), do: if(sx.guard == :pre, do: state(q, k), else: state(q + 1, k))

  defp all_params(ctx), do: MapSet.new(Map.keys(ctx.map["params"] || %{}))

  defp val_name(c, _key, rules) do
    prefix = if length(rules) == 1, do: "", else: Enum.join(rules, "_then_") <> "__"
    kind = if c.kind == :requires, do: "req", else: "ens"
    tail = if c.stmt == nil, do: "#{c.index}", else: "#{c.index}_#{c.stmt}"
    "#{kind}_#{prefix}#{c.rule}_#{tail}"
  end

  defp dispose(base, issues) do
    issues = Enum.uniq(issues)
    reasons = Enum.map(issues, &reason/1)
    d = if Enum.any?(issues, &match?({:unsupported, _}, &1)), do: :refused, else: :skipped
    Map.merge(base, %{disposition: d, quint: nil, ir: nil, reasons: reasons})
  end

  # The requires (in order, with the lets before them) and the ensures leaves of one rule.
  defp rule_parts(ctx, rule) do
    env0 =
      Map.new(rule.params, fn {p, ent} ->
        cond do
          Map.has_key?(ctx.map["params"] || %{}, p) ->
            e = ent || ctx.map["params"][p]["entity"]
            {p, if(e, do: {:entity, e}, else: :int)}

          Map.has_key?(ctx.map["unmodelled_params"] || %{}, p) ->
            {p, {:no, [{:unmodelled, p, ctx.map["unmodelled_params"][p]}]}}

          true ->
            {p, {:no, [{:unbound, "#{rule.name}: trigger parameter #{p} is neither in params nor in unmodelled_params"}]}}
        end
      end)

    {reqs, leaves, _env, _nens, errs} =
      Enum.reduce(rule.items, {[], [], env0, 0, []}, fn {item, span}, {reqs, leaves, env, nens, errs} ->
        case item do
          %{"Clause" => %{"keyword" => "requires", "value" => v}} ->
            res = Inv.c(v, env, ctx)
            {reqs ++ [%{res: res, text: Inv.clause(Inv.span_text(ctx.spec.source, span)) |> String.replace_prefix("requires: ", "")}], leaves, env, nens, errs ++ unbound(res, rule.name)}

          %{"Let" => l} ->
            {reqs, leaves, bind_let(l, env, ctx), nens, errs}

          %{"Clause" => %{"keyword" => "ensures", "value" => v}} ->
            {ls, e} = walk(v, %{guards: [], fors: [], env: env, issues: []}, ctx, rule.name)
            ls = ls |> Enum.with_index() |> Enum.map(fn {l, j} -> Map.merge(l, %{clause: nens, stmt: j}) end)
            {reqs, leaves ++ ls, env, nens + 1, errs ++ e}

          _ ->
            {reqs, leaves, env, nens, errs}
        end
      end)

    leaf_errs = Enum.flat_map(leaves, &leaf_unbound(&1, rule.name))
    %{requires: reqs, leaves: leaves, errors: errs ++ leaf_errs}
  end

  defp unbound({:no, is, _}, r), do: for({:unbound, m} <- is, do: "#{r}: #{m}")
  defp unbound(_, _), do: []

  defp leaf_unbound(l, r), do: for({:unbound, m} <- l.issues, do: "#{r}: #{m}")

  defp ensure_clause(base, l, pre, post, later, sx, k) do
    cond do
      l.kind != :assign or l.issues != [] ->
        dispose(base, l.issues)

      true ->
        {var, obj, _} = l.target
        # Later assignments to the same variable of the same object in the sequence.
        over = for {q, ll} <- later, ll.kind == :assign, match?({^var, ^obj, _}, ll.target), do: {q, ll}

        cond do
          Enum.any?(over, fn {_, ll} -> ll.guards == [] and ll.guards_ok and ll.fors == [] end) ->
            {q, _} = Enum.find(over, fn {_, ll} -> ll.guards == [] and ll.guards_ok and ll.fors == [] end)
            Map.merge(base, %{disposition: :superseded, quint: nil, ir: nil, reasons: ["set again by rule #{q + 1} of the sequence (#{base.context})"]})

          Enum.any?(over, fn {_, ll} -> not ll.guards_ok or ll.fors != [] end) ->
            dispose(base, [{:mid, "a later rule of the sequence may set it again under a guard that does not compile"}])

          true ->
            try do
              lhs = {:rget, var, res!(at(obj, pre, sx))}
              rhs = res!(at(l.value, pre, sx))
              # The guards of this rule read the state before it (pre) or the resulting state; a later
              # rule q of the sequence reads the state before q (pre) or the state after q (resulting).
              own_state = if sx.guard == :pre, do: pre, else: post
              own = Enum.map(l.guards, &res!(at(&1, own_state, sx)))
              negs = for {q, ll} <- over, do: {:not, and_all(Enum.map(ll.guards, &res!(at(&1, guard_state_of(sx, q, k), sx))))}
              body = {:cmp, "==", lhs, rhs}
              body = case and_all(own ++ negs) do
                nil -> body
                g -> {:implies, g, body}
              end

              body = Enum.reduce(Enum.reverse(l.fors), body, fn {x, s}, acc -> {:forall, res!(at(s, pre, sx)), x, acc} end)
              Map.merge(base, %{disposition: :compiled, quint: finalize(body), ir: unpin(body), reasons: []})
            catch
              {:no, is} -> dispose(base, is)
            end
        end
    end
  end

  defp res!({:ok, x}), do: x
  defp res!({:no, is}), do: throw({:no, is})

  # requires go through at/3 too: emit them.
  defp reason({:dropped, k, r}), do: "#{k} dropped: #{r} (DP3)"
  defp reason({:blackbox, n}), do: "black box #{n} (DP4: not compiled)"
  defp reason({:time}), do: "reads now (DP4: no model holds time)"
  defp reason({:unsupported, m}), do: "unsupported (outside the compiled fragment): #{m}"
  defp reason({:unbound, m}), do: m
  defp reason({:unmodelled, p, r}), do: "trigger parameter #{p} is not modelled: #{r}"
  defp reason({:creation, e, r}), do: "creation of #{e}: #{r}"
  defp reason({:emission, n, r}), do: "trigger emission #{n}: #{r}"
  defp reason({:let, n}), do: "reads let #{n}, which does not compile"
  defp reason({:let_creation, n, e}), do: "reads #{n}, an entity created in the ensures (#{e})"
  defp reason({:mid, m}), do: m
end
