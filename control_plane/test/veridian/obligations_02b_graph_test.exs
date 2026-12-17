defmodule Veridian.Obligations02bGraphTest do
  @moduledoc """
  Spec 02b (calculation node execution) rules whose guards live in the pure
  calculation graph (`Veridian.Graph`). Each test states the spec rule, not the
  code path; the guards are what the tests break when mutated.
  """
  use ExUnit.Case, async: true

  alias Veridian.Graph

  defp ok!({:ok, g}), do: g
  defp ok!({:ok, g, _}), do: g

  # One request with a single step `a` (no prerequisites), bound to calculation node `na`.
  defp bound(max) do
    Graph.new(max)
    |> Graph.submit(:r, %{a: []})
    |> ok!()
    |> Graph.bind(:a, :na)
    |> ok!()
  end

  # A calculation node dispatched once: computing, attempts 1.
  defp computing(max \\ 2), do: bound(max) |> Graph.dispatch(:na) |> ok!()

  # obligation: rule-failure.DispatchCalculationNode.1
  test "a pending calculation node with its attempts at the maximum is refused" do
    # Constructed state: the crash rule never leaves a pending node at the maximum, so this
    # is set directly to exercise the guard of DispatchCalculationNode on its own.
    g = bound(2)
    g = put_in(g.calc_nodes[:na].attempts, 2)

    assert g.calc_nodes[:na].status == :pending
    assert {:error, :attempts_exhausted} = Graph.dispatch(g, :na)
    assert g.calc_nodes[:na].status == :pending
    assert g.calc_nodes[:na].attempts == 2
  end

  # obligation: rule-failure.ComputationSucceeds.1
  test "a success on a calculation node that is not computing is refused and writes nothing" do
    pending = bound(2)
    assert {:error, :calc_node_not_computing} = Graph.succeed(pending, :na, 9)
    assert pending.calc_nodes[:na].status == :pending
    assert pending.calc_nodes[:na].result_hash == nil

    done = computing() |> Graph.succeed(:na, 9) |> ok!()
    assert {:error, :calc_node_not_computing} = Graph.succeed(done, :na, 10)
    assert done.calc_nodes[:na].result_hash == 9
    assert done.calc_nodes[:na].status == :complete
  end

  # obligation: rule-success.ComputationSucceeds
  # Covers the fields the calculation node stores today (status, result_hash, hot tier). The rule's
  # completed_at and computed_by are not in lib (see the open question in 02b); not tested here.
  test "a success on a computing calculation node completes it with the result hash, hot" do
    g = computing() |> Graph.succeed(:na, 9) |> ok!()
    assert %{status: :complete, result_hash: 9, tier: :hot} = g.calc_nodes[:na]
    assert {:ok, 9} = Graph.step_result_hash(g, :a)
  end

  # obligation: rule-failure.ComputationCrashes.1
  test "a crash on a calculation node that is not computing is refused and writes nothing" do
    g = bound(2)
    assert {:error, :calc_node_not_computing} = Graph.crash(g, :na)
    assert g.calc_nodes[:na].status == :pending
    assert g.calc_nodes[:na].attempts == 0
  end

  # obligation: rule-failure.ComputationRejects.1
  test "a rejection on a calculation node that is not computing is refused" do
    g = bound(2)
    assert {:error, :calc_node_not_computing} = Graph.reject(g, :na)
    assert g.calc_nodes[:na].status == :pending

    done = computing() |> Graph.succeed(:na, 9) |> ok!()
    assert {:error, :calc_node_not_computing} = Graph.reject(done, :na)
    assert done.calc_nodes[:na].status == :complete
  end

  # obligation: rule-failure.ComputationTimesOut.1
  # The timeout is observed as a crash of the calculation node (Graph.crash/2). The timeout
  # no-op in dispatch.ex:289 is not exercised here.
  test "a timeout on a calculation node that is not computing changes nothing" do
    g = computing() |> Graph.succeed(:na, 9) |> ok!()
    assert {:error, :calc_node_not_computing} = Graph.crash(g, :na)
    assert g.calc_nodes[:na].status == :complete
    assert g.calc_nodes[:na].attempts == 1
  end

  # obligation: rule-success.CancelRequest
  # Partial: the request becomes unfulfilled and a running calculation node keeps going. The spec also
  # sets completed_at and failure_reason "cancelled", which the code does not have.
  test "cancelling an open request makes it unfulfilled and leaves a computing calculation node alone" do
    g = computing()
    assert g.requests[:r].status == :open

    g = g |> Graph.cancel(:r) |> ok!()

    assert g.requests[:r].status == :unfulfilled
    assert g.calc_nodes[:na].status == :computing
  end

  # obligation: rule-failure.CancelRequest.1
  test "cancelling a request that is not open is refused with request_not_open" do
    g =
      bound(2)
      |> Graph.dispatch(:na)
      |> ok!()
      |> Graph.succeed(:na, 9)
      |> ok!()
      |> Graph.step_done(:a)
      |> ok!()

    g = g |> Graph.request_fulfil(:r) |> ok!()
    assert g.requests[:r].status == :fulfilled

    assert {:error, :request_not_open} = Graph.cancel(g, :r)
    assert g.requests[:r].status == :fulfilled
  end

  # obligation: invariant.AttemptsBounded
  # Sweeps a trace of every operation the rules allow or refuse, checking the invariant
  # after each step: attempts never exceed max_attempts, and a pending calculation node
  # always has an attempt left (CrashRule moves it to failed at the maximum).
  test "after any trace of dispatch, crash, retry and refused operations, attempts stay bounded" do
    for max <- 1..3 do
      ops =
        List.duplicate(
          [:dispatch, :crash, :retry_crash, :dispatch, :succeed, :dispatch, :reject],
          4
        )
        |> List.flatten()

      {_, states} =
        Enum.reduce(ops, {bound(max), []}, fn op, {g, acc} ->
          g =
            case apply_op(g, op) do
              {:ok, next} -> next
              {:error, _} -> g
            end

          {g, [g | acc]}
        end)

      for g <- states, {_, n} <- g.calc_nodes do
        assert n.attempts <= max
        refute n.status == :pending and n.attempts >= max
      end
    end
  end

  defp apply_op(g, :dispatch), do: Graph.dispatch(g, :na)
  defp apply_op(g, :crash), do: Graph.crash(g, :na)
  defp apply_op(g, :retry_crash), do: Graph.retry_crash(g, :na) |> drop_marker()
  defp apply_op(g, :succeed), do: Graph.succeed(g, :na, 9)
  defp apply_op(g, :reject), do: Graph.reject(g, :na)

  defp drop_marker({:ok, g, _}), do: {:ok, g}
  defp drop_marker(other), do: other
end
