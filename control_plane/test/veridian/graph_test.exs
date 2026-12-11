defmodule Veridian.GraphTest do
  @moduledoc """
  What the code must refuse. Trace replay shows the code can follow the model;
  it cannot show the code refuses what the model forbids, so the guards behind
  the model's safety properties are tested directly.
  """
  use ExUnit.Case, async: true

  alias Veridian.Graph

  defp ok!({:ok, g}), do: g
  defp ok!({:ok, g, _}), do: g

  # One request with steps a, then b (needs a).
  defp graph(max \\ 2) do
    Graph.new(max) |> Graph.submit(:r, %{a: [], b: [:a]}) |> ok!()
  end

  defp running_calc_node(g, step, id), do: g |> Graph.bind(step, id) |> ok!()

  defp complete(g, id, hash \\ 9) do
    g |> Graph.dispatch(id) |> ok!() |> Graph.succeed(id, hash) |> ok!()
  end

  test "a request and its steps can be submitted once" do
    assert {:error, :request_exists} = Graph.submit(graph(), :r, %{c: []})
    assert {:error, :step_exists} = Graph.submit(graph(), :s, %{a: []})
    assert {:error, :unknown_prerequisite} = Graph.submit(Graph.new(2), :s, %{x: [:nope]})
  end

  test "a step binds only when its prerequisites are done, and only once" do
    g = graph()
    assert {:error, :not_ready} = Graph.bind(g, :b, :nb)
    g = running_calc_node(g, :a, :na)
    assert {:error, :step_not_waiting} = Graph.bind(g, :a, :na)
  end

  test "attempts are bounded: a calculation node is dispatched at most max_attempts times" do
    g = graph(2) |> running_calc_node(:a, :na)
    g = g |> Graph.dispatch(:na) |> ok!() |> Graph.crash(:na) |> ok!()
    g = g |> Graph.dispatch(:na) |> ok!()
    assert {:error, :calc_node_not_pending} = Graph.dispatch(g, :na)
    g = Graph.crash(g, :na) |> ok!()
    assert g.calc_nodes[:na].status == :failed
    assert {:error, :calc_node_not_pending} = Graph.dispatch(g, :na)
  end

  test "a payload is not purged under a running step, nor before it is cold" do
    g = graph() |> running_calc_node(:a, :na) |> complete(:na)
    assert {:error, :payload_not_cold} = Graph.purge(g, :na)
    g = Graph.cool(g, :na) |> ok!()
    assert {:error, :step_running_on_calc_node} = Graph.purge(g, :na)
    g = Graph.step_done(g, :a) |> ok!()
    assert {:ok, _} = Graph.purge(g, :na)
  end

  test "one recomputation however many steps wait for a purged payload (D-062)" do
    g =
      Graph.new(2) |> Graph.submit(:r1, %{a: []}) |> ok!() |> Graph.submit(:r2, %{c: []}) |> ok!()

    g = running_calc_node(g, :a, :n) |> complete(:n)
    g = g |> Graph.step_done(:a) |> ok!() |> Graph.cool(:n) |> ok!() |> Graph.purge(:n) |> ok!()
    g = running_calc_node(g, :c, :n)
    assert g.calc_nodes[:n].remat_in_flight == 1
    assert g.steps[:c].status == :running

    # A second step binding to the same purged calculation node does not start another one.
    g = Graph.submit(g, :r3, %{d: []}) |> ok!() |> then(&running_calc_node(&1, :d, :n))
    assert g.calc_nodes[:n].remat_in_flight == 1
    assert {:error, :rerun_not_allowed} = Graph.rerun(g, :n)
  end

  test "a failed or irreproducible calculation node abandons its steps at binding, no recomputation" do
    g =
      Graph.new(1) |> Graph.submit(:r1, %{a: []}) |> ok!() |> Graph.submit(:r2, %{c: []}) |> ok!()

    g = running_calc_node(g, :a, :n) |> Graph.dispatch(:n) |> ok!() |> Graph.reject(:n) |> ok!()
    g = running_calc_node(g, :c, :n)
    assert g.steps[:c].status == :abandoned
    assert g.calc_nodes[:n].remat_in_flight == 0
  end

  test "a request is fulfilled only when every step is done, failed only with an abandoned step" do
    g = graph()
    assert {:error, :steps_not_done} = Graph.request_fulfil(g, :r)
    assert {:error, :no_abandoned_step} = Graph.request_fail(g, :r)
    assert {:error, :unknown_request} = Graph.cancel(g, :nope)
  end

  test "a step is cancelled only when waiting, under an unfulfilled request" do
    g = graph()
    assert {:error, :request_not_unfulfilled} = Graph.step_cancel(g, :a)
    g = g |> running_calc_node(:a, :na) |> Graph.cancel(:r) |> ok!()
    assert {:error, :step_not_waiting} = Graph.step_cancel(g, :a)
    assert {:ok, g2} = Graph.step_cancel(g, :b)
    assert g2.steps[:b].status == :cancelled
  end

  test "a step is done only when its calculation node's result is available" do
    g = graph() |> running_calc_node(:a, :na)
    assert {:error, :calc_node_result_not_available} = Graph.step_done(g, :a)
    assert {:error, :calc_node_not_failed} = Graph.step_abandon(g, :a)
    assert {:error, :step_not_running} = Graph.step_done(g, :b)
  end

  # A calculation node computed, its step done, then purged: no step runs on it.
  defp purged_calc_node(g) do
    g
    |> running_calc_node(:a, :na)
    |> complete(:na)
    |> then(fn g ->
      g |> Graph.step_done(:a) |> ok!() |> Graph.cool(:na) |> ok!() |> Graph.purge(:na) |> ok!()
    end)
  end

  # A second request whose step c binds to the purged calculation node: one recomputation starts.
  defp recomputing(g) do
    g |> Graph.submit(:r2, %{c: []}) |> ok!() |> running_calc_node(:c, :na)
  end

  describe "retry_crash" do
    test "a crash below the attempt budget requeues the calculation node in one step" do
      g = graph(2) |> running_calc_node(:a, :na) |> Graph.dispatch(:na) |> ok!()
      assert {:ok, g, :requeue} = Graph.retry_crash(g, :na)
      assert g.calc_nodes[:na].status == :computing
      assert g.calc_nodes[:na].attempts == 2
    end

    test "a crash at the last attempt settles the calculation node as failed" do
      g = graph(2) |> running_calc_node(:a, :na) |> Graph.dispatch(:na) |> ok!()
      assert {:ok, g, :requeue} = Graph.retry_crash(g, :na)
      assert {:ok, g, :settled} = Graph.retry_crash(g, :na)
      assert g.calc_nodes[:na].status == :failed
      assert g.calc_nodes[:na].attempts == 2
    end

    test "errors are those of crash/2" do
      g = graph() |> running_calc_node(:a, :na)
      assert {:error, :calc_node_not_computing} = Graph.retry_crash(g, :na)
      assert Graph.retry_crash(g, :na) == Graph.crash(g, :na)
      assert Graph.retry_crash(g, :nope) == Graph.crash(g, :nope)
    end
  end

  describe "retry_remat_crash" do
    test "a recomputation crash below the budget is retried, still in flight" do
      g = graph(2) |> purged_calc_node() |> recomputing()
      assert {:ok, g, :requeue} = Graph.retry_remat_crash(g, :na)
      assert g.calc_nodes[:na].remat_in_flight == 1
      assert g.calc_nodes[:na].remat_attempts == 2
      assert g.steps[:c].status == :running
    end

    test "when the budget runs out the cycle ends: waiting steps abandoned, calculation node reproducible" do
      g = graph(2) |> purged_calc_node() |> recomputing()
      assert {:ok, g, :requeue} = Graph.retry_remat_crash(g, :na)
      assert {:ok, g, :settled} = Graph.retry_remat_crash(g, :na)
      assert g.calc_nodes[:na].remat_in_flight == 0
      assert g.steps[:c].status == :abandoned
      assert g.calc_nodes[:na].reproducible
      assert g.calc_nodes[:na].tier == :purged
    end

    test "errors are those of remat_crash/2" do
      g = graph(2) |> purged_calc_node()
      assert {:error, :no_recomputation_to_lose} = Graph.retry_remat_crash(g, :na)
      assert Graph.retry_remat_crash(g, :na) == Graph.remat_crash(g, :na)
    end
  end
end
