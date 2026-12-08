# Edge labels for the labelled specs (docs/design/mermaid-plan.md, WP2).
# Loaded by tools/spec_diagrams.exs; see that file for the contract.
#
# A rule labels the edge from A to B of field F when one of its ensures sets F
# to B and the rule admits A (its top-level requires, its when-trigger, and the
# relationship a loop walks). Nothing here guesses: an edge with no such rule is
# reported by the caller.

defmodule SpecDiagrams.Labels do
  @moduledoc false

  # `held: JobTicket with worker = this and phase = assigned` gives the states a
  # loop over `worker.held` walks. Conflicting definitions of one name are dropped.
  def relationships(specs) do
    pairs =
      for spec <- specs,
          %{"items" => items} <- spec.blocks,
          %{"kind" => %{"Assignment" => %{"name" => %{"name" => rel}, "value" => %{"With" => w}}}} <-
            items,
          do: {rel, w["predicate"]}

    Enum.reduce(pairs, %{}, fn {rel, pred}, acc ->
      case Map.fetch(acc, rel) do
        :error -> Map.put(acc, rel, pred)
        {:ok, ^pred} -> acc
        {:ok, _} -> Map.put(acc, rel, :conflict)
      end
    end)
  end

  # Rules whose ensures set field to `to` from a state they admit from `from`.
  def attribute(from, to, field, states, all_rules, rels) do
    all_rules
    |> Enum.flat_map(fn rule ->
      admitted = rule_admitted(rule, field, states)

      rule.ensures
      |> Enum.flat_map(&assigns(&1, field, rels, states, %{}))
      |> Enum.any?(fn {target, restriction} ->
        target == to and
          MapSet.member?(
            MapSet.intersection(admitted, restriction || states),
            from
          )
      end)
      |> case do
        true -> [rule.name]
        false -> []
      end
    end)
    |> Enum.uniq()
    |> Enum.sort()
  end

  # The states a rule admits for `field`: its top-level requires and its trigger.
  defp rule_admitted(rule, field, states) do
    Enum.reduce(rule.requires ++ rule.when, states, fn v, acc ->
      MapSet.intersection(acc, admitted(v, field, states, false))
    end)
  end

  defp admitted(v, field, states, bare?) do
    case v do
      %{"Comparison" => %{"op" => op, "left" => l, "right" => r}} when op in ["Eq", "NotEq"] ->
        cond do
          ref?(l, field, bare?) and state(r) != nil ->
            apply_op(op, state(r), states)

          ref?(r, field, bare?) and state(l) != nil ->
            apply_op(op, state(l), states)

          true ->
            states
        end

      %{"Becomes" => %{"subject" => subj, "new_state" => ns}} ->
        if ref?(subj, field, bare?) and state(ns) != nil,
          do: MapSet.intersection(states, MapSet.new([state(ns)])),
          else: states

      %{"Binding" => %{"value" => inner}} ->
        admitted(inner, field, states, bare?)

      %{"LogicalOp" => %{"op" => "And", "left" => l, "right" => r}} ->
        MapSet.intersection(admitted(l, field, states, bare?), admitted(r, field, states, bare?))

      %{"LogicalOp" => %{"op" => "Or", "left" => l, "right" => r}} ->
        MapSet.union(admitted(l, field, states, bare?), admitted(r, field, states, bare?))

      %{"In" => %{"element" => e, "collection" => %{"SetLiteral" => %{"elements" => els}}}} ->
        if ref?(e, field, bare?) do
          listed = els |> Enum.map(&state/1) |> Enum.reject(&is_nil/1) |> MapSet.new()
          MapSet.intersection(states, listed)
        else
          states
        end

      %{"With" => %{"predicate" => p}} ->
        admitted(p, field, states, true)

      _ ->
        states
    end
  end

  defp apply_op("Eq", s, states), do: MapSet.intersection(states, MapSet.new([s]))
  defp apply_op("NotEq", s, states), do: MapSet.delete(states, s)

  defp ref?(%{"MemberAccess" => %{"field" => %{"name" => name}}}, field, _bare?),
    do: name == field

  defp ref?(%{"Ident" => %{"name" => name}}, field, true), do: name == field
  defp ref?(_, _, _), do: false

  defp state(%{"Ident" => %{"name" => name}}), do: name
  defp state(_), do: nil

  # Assignments an ensures tree makes to `field`, with the states a loop
  # variable is restricted to when the assignment sits in a relationship loop.
  defp assigns(v, field, rels, states, env) do
    case v do
      %{"Comparison" => %{"op" => "Eq", "left" => l, "right" => r}} ->
        if ref?(l, field, false) and state(r) != nil,
          do: [{state(r), restriction(l, env)}],
          else: []

      %{"Block" => %{"items" => items}} ->
        Enum.flat_map(items, &assigns(&1, field, rels, states, env))

      %{"Conditional" => c} ->
        bodies = Enum.map(c["branches"] || [], & &1["body"]) ++ [c["else_body"]]
        Enum.flat_map(bodies, &assigns_or_nil(&1, field, rels, states, env))

      %{"For" => f} ->
        inner = narrow(env, f, field, rels, states)
        assigns_or_nil(f["body"], field, rels, states, inner)

      list when is_list(list) ->
        Enum.flat_map(list, &assigns(&1, field, rels, states, env))

      _ ->
        []
    end
  end

  defp assigns_or_nil(nil, _, _, _, _), do: []
  defp assigns_or_nil(v, field, rels, states, env), do: assigns(v, field, rels, states, env)

  defp restriction(%{"MemberAccess" => %{"object" => %{"Ident" => %{"name" => var}}}}, env),
    do: Map.get(env, var)

  defp restriction(_, _), do: nil

  defp narrow(env, f, field, rels, states) do
    with %{"Single" => %{"name" => var}} <- f["binding"],
         set when not is_nil(set) <- collection_states(f["collection"], field, rels, states) do
      Map.put(env, var, set)
    else
      _ -> env
    end
  end

  defp collection_states(%{"MemberAccess" => %{"field" => %{"name" => rel}}}, field, rels, states) do
    case Map.get(rels, rel) do
      nil ->
        nil

      :conflict ->
        nil

      pred ->
        set = admitted(pred, field, states, true)
        if MapSet.equal?(set, states), do: nil, else: set
    end
  end

  defp collection_states(%{"BinaryOp" => %{"op" => "Add", "left" => l, "right" => r}}, field, rels, states) do
    a = collection_states(l, field, rels, states)
    b = collection_states(r, field, rels, states)
    if a && b, do: MapSet.union(a, b), else: nil
  end

  defp collection_states(_, _, _, _), do: nil
end
