defmodule Veridian.Worker.StderrLogTest do
  # The per-worker stderr file: its path and the tail the host reports.
  use ExUnit.Case, async: true

  alias Veridian.Worker.StderrLog

  @moduletag :tmp_dir

  defp write!(dir, name, bytes) do
    path = Path.join(dir, name)
    File.write!(path, bytes)
    path
  end

  describe "path/2" do
    test "is a file directly in the log directory", %{tmp_dir: dir} do
      path = StderrLog.path(dir, {:echo_bundle, 5})

      assert Path.dirname(path) == dir
      assert String.ends_with?(path, ".log")
    end

    test "a reference that tries to escape the directory stays inside it", %{tmp_dir: dir} do
      for ref <- ["../../etc/passwd", "/etc/passwd", "a/../../b", "..", ".", <<0, ?\n, ?/>>] do
        path = StderrLog.path(dir, ref)

        assert Path.dirname(path) == dir, "#{inspect(ref)} escaped to #{path}"
        refute String.starts_with?(Path.basename(path), ".")
      end
    end

    test "different references give different files, even when they sanitise alike" do
      refute StderrLog.path("/logs", {:a, 1}) == StderrLog.path("/logs", "a_1")
      refute StderrLog.path("/logs", "a/b") == StderrLog.path("/logs", "a_b")
    end

    test "the same reference always gives the same file" do
      assert StderrLog.path("/logs", {:x, 2}) == StderrLog.path("/logs", {:x, 2})
    end
  end

  describe "tail/2" do
    test "a missing file is nil", %{tmp_dir: dir} do
      assert StderrLog.tail(Path.join(dir, "absent.log")) == nil
    end

    test "an empty file is nil", %{tmp_dir: dir} do
      assert StderrLog.tail(write!(dir, "empty.log", "")) == nil
    end

    test "a short file is returned whole", %{tmp_dir: dir} do
      path = write!(dir, "short.log", "first\nsecond\n")

      assert StderrLog.tail(path) == "first\nsecond\n"
    end

    test "only the last max bytes are returned, starting after a newline", %{tmp_dir: dir} do
      lines = Enum.map_join(1..5_000, "", &"line #{&1}\n")
      path = write!(dir, "long.log", lines)

      text = StderrLog.tail(path)

      assert is_binary(text)
      assert byte_size(text) <= 8192
      assert String.starts_with?(text, "line ")
      assert String.ends_with?(text, "line 5000\n")
      assert text == String.slice(lines, -byte_size(text)..-1//1)
    end

    test "a bound given explicitly is honoured", %{tmp_dir: dir} do
      path = write!(dir, "bound.log", "aaaa\nbbbb\ncccc\n")

      # The window "bbbb\ncccc\n" starts exactly after a newline: "bbbb" is whole.
      assert StderrLog.tail(path, 10) == "bbbb\ncccc\n"
    end

    test "a window that starts exactly after a newline keeps its first line", %{tmp_dir: dir} do
      path = write!(dir, "boundary.log", "0123456789\nabcdefghij")

      assert StderrLog.tail(path, 10) == "abcdefghij"
    end

    test "a window that starts inside a line drops that partial line", %{tmp_dir: dir} do
      path = write!(dir, "partial.log", "0123456789\nabcdefghij\nkl\n")

      # The window "ghij\nkl\n" starts inside "abcdefghij": that line is partial.
      assert StderrLog.tail(path, 8) == "kl\n"
    end

    test "a cut inside a multi-byte character drops the partial character", %{tmp_dir: dir} do
      # The window starts inside a run of two-byte characters and holds one complete line.
      path = write!(dir, "utf8.log", String.duplicate("é", 10_000) <> "\nlast é line\n")

      text = StderrLog.tail(path, 8191)

      assert text == "last é line\n"
    end

    test "invalid bytes are replaced, so the result is valid UTF-8", %{tmp_dir: dir} do
      path = write!(dir, "invalid.log", "ok " <> <<0xFF, 0xFE>> <> " end\n")

      text = StderrLog.tail(path)

      assert String.valid?(text)
      assert text =~ "ok "
      assert text =~ "end"
    end

    test "a bound that cuts a run of invalid bytes keeps the complete line after it", %{
      tmp_dir: dir
    } do
      path = write!(dir, "junk.log", :binary.copy(<<0xFF>>, 20_000) <> "\nlast\n")

      text = StderrLog.tail(path)

      assert text == "last\n"
      assert String.valid?(text)
    end

    test "a cut window with no newline is one partial line, so it is dropped (nil)", %{
      tmp_dir: dir
    } do
      path = write!(dir, "one.log", String.duplicate("x", 9000))

      assert StderrLog.tail(path) == nil
    end
  end

  describe "bound/3" do
    test "a file over max is cut to its last keep bytes", %{tmp_dir: dir} do
      path = write!(dir, "over.log", "0123456789" <> "abcdefghij")

      assert StderrLog.bound(path, 15, 4) == :ok
      assert File.read!(path) == "ghij"
    end

    test "a file at or under max is not touched", %{tmp_dir: dir} do
      path = write!(dir, "under.log", "0123456789")

      assert StderrLog.bound(path, 10, 4) == :ok
      assert File.read!(path) == "0123456789"
    end

    test "a missing file is not an error", %{tmp_dir: dir} do
      assert StderrLog.bound(Path.join(dir, "none.log"), 10, 4) == :ok
    end
  end

  describe "remove/1" do
    test "deletes the file", %{tmp_dir: dir} do
      path = write!(dir, "gone.log", "bytes")

      assert StderrLog.remove(path) == :ok
      refute File.exists?(path)
    end

    test "a missing file is not an error", %{tmp_dir: dir} do
      assert StderrLog.remove(Path.join(dir, "never.log")) == :ok
    end
  end
end
