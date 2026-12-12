defmodule Veridian.Test.WorkItemVectors do
  @moduledoc """
  The shared golden vectors of the wire work item id: `julia/VeridianWorker/test/fixtures/work_item_vectors.json`,
  read by the Julia worker test and by the Elixir wire tests. Test-only.

  The file is found by a path relative to this source file: `../../../` is the
  repository root (test/support, test, control_plane, then the root). The public export must carry the same file at the same path
  (`julia/VeridianWorker/test/fixtures/work_item_vectors.json`), or these tests fail to compile.
  """

  @path Path.expand("../../../julia/VeridianWorker/test/fixtures/work_item_vectors.json", __DIR__)
  @external_resource @path
  @vectors @path |> File.read!() |> Jason.decode!()

  @doc "The vectors file: `valid` and `invalid` lists of JSON values."
  def vectors, do: @vectors

  @doc "Work item ids the wire must accept (0, 1, 2^53-1)."
  def valid, do: @vectors["valid"]

  @doc "Values the wire must refuse (-1, 2^53, 1.5, \"0\", null)."
  def invalid, do: @vectors["invalid"]

  @doc "The first work item id: the first valid vector, which is 0 (work item ids are 0-based)."
  def first, do: hd(@vectors["valid"])
end
