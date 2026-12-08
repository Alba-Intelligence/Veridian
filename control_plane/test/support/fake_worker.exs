# A scripted worker for the Port tests (docs/design/worker-wire.md, {:packet, 4}).
#
# Run with the `elixir` executable, with Jason on the code path:
#   elixir -pa <jason ebin> test/support/fake_worker.exs
#
# FAKE_WORKER_SCRIPT is a JSON list of steps, run in order:
#   {"send": {...}}        writes the object as one frame
#   {"send_raw": "text"}   writes the text as one frame body, unchecked
#   {"expect": "bundle"}   reads one frame from stdin; exits 9 if its "type" differs,
#                          exits 8 if stdin ends first
#   {"sleep": ms}          sleeps
#   {"hang": true}         never answers again; reads and discards stdin until EOF
#                          (parent gone), then exits 0
#   {"exit": code}         halts with the code
#   {"stderr": text}       writes the text and a newline to stderr
# When the script ends the worker reads stdin until EOF and exits 0.
#
# FAKE_WORKER_LOG, when set, is a file to which every frame body read from stdin
# is appended, one per line.

defmodule FakeWorker do
  def main do
    # Frames are raw bytes: a length byte of 128 or more must not be UTF-8 encoded.
    :ok = :io.setopts(:standard_io, encoding: :latin1)
    steps = System.fetch_env!("FAKE_WORKER_SCRIPT") |> Jason.decode!()
    Enum.each(steps, &step/1)
    drain()
    System.halt(0)
  end

  defp step(%{"send" => object}), do: write_frame(Jason.encode!(object))
  defp step(%{"send_raw" => text}), do: write_frame(text)
  defp step(%{"sleep" => ms}), do: Process.sleep(ms)
  defp step(%{"hang" => true}), do: hang()
  defp step(%{"exit" => code}), do: System.halt(code)
  defp step(%{"stderr" => text}), do: IO.write(:stderr, [text, "\n"])

  defp step(%{"expect" => type}) do
    case read_frame() do
      :eof ->
        System.halt(8)

      body ->
        log(body)

        case Jason.decode(body) do
          {:ok, %{"type" => ^type}} -> :ok
          _ -> System.halt(9)
        end
    end
  end

  # Never answers again. The frames the parent still writes are read and discarded
  # (and logged, as every frame read is). End of stdin, the parent gone, ends the
  # worker, as it does when the script ends; a live parent keeps it here.
  defp hang do
    drain()
    System.halt(0)
  end

  defp drain do
    case read_frame() do
      :eof ->
        :ok

      body ->
        log(body)
        drain()
    end
  end

  defp read_frame do
    case IO.binread(:stdio, 4) do
      <<length::32>> ->
        case IO.binread(:stdio, length) do
          body when is_binary(body) and byte_size(body) == length -> body
          _ -> :eof
        end

      _ ->
        :eof
    end
  end

  defp write_frame(body) do
    IO.binwrite(:stdio, <<byte_size(body)::32, body::binary>>)
  end

  defp log(body) do
    case System.get_env("FAKE_WORKER_LOG") do
      nil -> :ok
      path -> File.write!(path, [body, "\n"], [:append])
    end
  end
end

FakeWorker.main()
