defmodule Veridian.Worker.Rss do
  @moduledoc """
  The resident memory of an OS process, read from `VmRSS` in its `/proc/<pid>/status`
  (Linux only). Used by `Veridian.Host.MemoryWatch` to enforce the worker memory
  limit (D-102). cgroups wait for increment 6.
  """

  @doc """
  The resident set of `os_pid` in whole MB (rounded down), or `nil` when the process
  is gone or its status has no `VmRSS` line (a kernel thread has none). `proc` is the
  proc root, `/proc` by default.
  """
  @spec read(pos_integer(), Path.t()) :: non_neg_integer() | nil
  def read(os_pid, proc \\ "/proc") do
    case File.read(Path.join([proc, Integer.to_string(os_pid), "status"])) do
      {:ok, text} -> parse(text)
      {:error, _} -> nil
    end
  end

  defp parse(text) do
    case Regex.run(~r/^VmRSS:\s+(\d+)\s+kB/m, text) do
      [_, kb] -> div(String.to_integer(kb), 1024)
      nil -> nil
    end
  end
end
