defmodule Veridian.Worker.StderrLog do
  @moduledoc """
  The stderr file of one Julia worker (docs/design/worker-wire.md, section 8).

  `Veridian.Worker.Port` launches each worker through a shell that appends the
  worker's stderr to `path/2`. The host reports the end of that file as the
  worker's `log_tail` (at most 8 KiB, valid UTF-8). A clean recycle removes the file;
  any other end keeps it for inspection.
  """

  @max_tail 8192

  @doc """
  The file of the worker `worker_ref` in `log_dir`. The reference is inspected and
  reduced to `[A-Za-z0-9_-]`, with a digest of the inspected text appended, so the
  name is one file name directly in `log_dir` and two references never share a file.
  """
  @spec path(Path.t(), term()) :: Path.t()
  def path(log_dir, worker_ref) do
    text = inspect(worker_ref)
    readable = text |> String.replace(~r/[^A-Za-z0-9_-]/, "_") |> String.slice(0, 48)
    digest = :crypto.hash(:sha256, text) |> Base.encode16(case: :lower) |> binary_part(0, 12)

    Path.join(log_dir, "#{readable}-#{digest}.stderr.log")
  end

  @doc """
  The last `max` bytes of the file at `path`, as valid UTF-8, or `nil` when the file
  is missing or empty. When the window starts inside a line, that partial line is
  dropped, up to its newline; a window that starts exactly after a newline keeps its
  first line. A window with no newline is one partial line, so it is `nil`. A partial
  UTF-8 character is dropped too. Invalid bytes become U+FFFD, and the result never
  exceeds `max` bytes.
  """
  @spec tail(Path.t(), pos_integer()) :: String.t() | nil
  def tail(path, max \\ @max_tail) do
    case read_end(path, max) do
      {:ok, bytes, position} ->
        bytes
        |> clean(position)
        |> String.replace_invalid()
        |> bounded(max)
        |> non_empty()

      :error ->
        nil
    end
  end

  @doc """
  Bounds the file at `path` to `keep` bytes once it is over `max`: its last `keep`
  bytes are kept and the rest is cut. The file keeps its inode, so a worker that
  appends to it (`>>`, O_APPEND) goes on writing at the new end. Bytes the worker
  writes during the cut itself may be lost; this is best effort. A missing file or
  one within the bound is left alone.
  """
  @spec bound(Path.t(), pos_integer(), pos_integer()) :: :ok
  def bound(path, max, keep) do
    case File.stat(path) do
      {:ok, %File.Stat{size: size}} when size > max -> cut(path, size, keep)
      _ -> :ok
    end

    :ok
  end

  @doc "Deletes the file at `path`. A missing file is not an error."
  @spec remove(Path.t()) :: :ok
  def remove(path) do
    _ = File.rm(path)
    :ok
  end

  defp cut(path, size, keep) do
    with {:ok, io} <- File.open(path, [:read, :write, :binary]) do
      result =
        with {:ok, tail} <- :file.pread(io, size - keep, keep),
             :ok <- :file.pwrite(io, 0, tail),
             {:ok, _} <- :file.position(io, keep),
             :ok <- :file.truncate(io) do
          :ok
        end

      File.close(io)
      result
    end
  end

  # The window is read with the byte before it, so the partial-line rule knows whether
  # the window starts right after a newline. `position` is :whole (the file starts
  # inside the window), :line_start (the byte before the window is a newline), or :cut.
  defp read_end(path, max) do
    with {:ok, %File.Stat{size: size}} <- File.stat(path),
         {:ok, io} <- File.open(path, [:read, :binary]) do
      start = max(size - max, 0)
      result = read_window(io, start, max)
      File.close(io)
      result
    else
      _ -> :error
    end
  end

  defp read_window(io, 0, max) do
    case :file.pread(io, 0, max) do
      {:ok, bytes} -> {:ok, bytes, :whole}
      _ -> :error
    end
  end

  defp read_window(io, start, max) do
    case :file.pread(io, start - 1, max + 1) do
      {:ok, <<previous, window::binary>>} ->
        {:ok, window, if(previous == ?\n, do: :line_start, else: :cut)}

      _ ->
        :error
    end
  end

  # A window that starts after a newline is whole lines. Otherwise it starts inside a
  # line, possibly inside a character: drop the partial character, then the partial
  # line up to its newline; with no newline the whole window is that partial line.
  defp clean(bytes, position) when position in [:whole, :line_start], do: bytes

  defp clean(bytes, :cut) do
    bytes
    |> drop_continuation()
    |> drop_first_line()
  end

  defp drop_continuation(<<byte, rest::binary>>) when byte in 0x80..0xBF,
    do: drop_continuation(rest)

  defp drop_continuation(bytes), do: bytes

  defp drop_first_line(bytes) do
    case :binary.match(bytes, "\n") do
      {at, 1} -> binary_part(bytes, at + 1, byte_size(bytes) - at - 1)
      :nomatch -> ""
    end
  end

  # The text is valid UTF-8 here, so dropping whole characters from its start always
  # reaches the bound.
  defp bounded(text, max) when byte_size(text) <= max, do: text
  defp bounded(<<_character::utf8, rest::binary>>, max), do: bounded(rest, max)

  defp non_empty(""), do: nil
  defp non_empty(text), do: text
end
