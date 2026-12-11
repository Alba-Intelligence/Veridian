# model: calc_graph (read by tools/reg-trace.sh, D-084)
defmodule Veridian.CalcStoreReplayTest do
  @moduledoc """
  Replays the model's traces against the PostgreSQL calculation store (`Veridian.CalcStore`),
  after every step comparing the model's state with the database projected back
  to the model's variables (policy section 7, D-059). The pure `Veridian.Graph`
  has the same traces replayed in `Veridian.GraphReplayTest`; this shows the
  storage layer keeps the same behaviour, sequentially. Races are tested in
  `Veridian.CalcStoreConcurrencyTest`.
  """
  use Veridian.DataCase, async: false

  alias Veridian.Test.{CalcGraphCalcStoreAdapter, Replay, Traces}

  for trace <- Traces.random() do
    @trace trace
    test "random trace #{Path.basename(trace)}" do
      Replay.named(CalcGraphCalcStoreAdapter, @trace)
    end
  end

  for trace <- Traces.scenarios() do
    @trace trace
    test "scenario #{Path.basename(trace)}" do
      assert Replay.inferred(CalcGraphCalcStoreAdapter, @trace) != []
    end
  end
end
