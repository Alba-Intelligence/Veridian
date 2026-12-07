defmodule Veridian.Worker.LogDirTest do
  # The worker stderr directory at host start (worker-wire.md, section 8): created 0700,
  # refused with a logged error when it is a symlink, not a directory, or not writable,
  # and swept to the newest 100 stderr files. Sweeps never follow a symlink.
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog

  alias Veridian.Host.Supervisor, as: HostSupervisor
  alias Veridian.Worker.LogDir

  @moduletag :tmp_dir

  defp stderr_names(dir) do
    dir |> File.ls!() |> Enum.filter(&String.ends_with?(&1, ".stderr.log")) |> Enum.sort()
  end

  test "a missing directory is created with mode 0700", %{tmp_dir: tmp} do
    dir = Path.join(tmp, "logs")

    assert {:ok, ^dir} = LogDir.prepare(dir)
    assert File.stat!(dir).mode |> Bitwise.band(0o777) == 0o700
  end

  test "an existing directory is used as it is, and its files are kept when they are few", %{
    tmp_dir: tmp
  } do
    dir = Path.join(tmp, "logs")
    File.mkdir_p!(dir)
    File.write!(Path.join(dir, "keep.stderr.log"), "bytes")

    assert {:ok, ^dir} = LogDir.prepare(dir)
    assert stderr_names(dir) == ["keep.stderr.log"]
  end

  test "a symlink is refused with a logged error", %{tmp_dir: tmp} do
    target = Path.join(tmp, "real")
    link = Path.join(tmp, "link")
    File.mkdir_p!(target)
    File.ln_s!(target, link)

    log = capture_log(fn -> assert {:error, :symlink} = LogDir.prepare(link) end)

    assert log =~ "symlink"
    assert log =~ link
  end

  test "a path that is a file is refused with a logged error", %{tmp_dir: tmp} do
    file = Path.join(tmp, "not_a_dir")
    File.write!(file, "x")

    log = capture_log(fn -> assert {:error, :not_a_directory} = LogDir.prepare(file) end)

    assert log =~ "not a directory"
  end

  test "a directory that is not writable is refused with a logged error", %{tmp_dir: tmp} do
    dir = Path.join(tmp, "readonly")
    File.mkdir_p!(dir)
    File.chmod!(dir, 0o500)
    on_exit(fn -> File.chmod(dir, 0o700) end)

    log = capture_log(fn -> assert {:error, :not_writable} = LogDir.prepare(dir) end)

    assert log =~ "not writable"
  end

  test "the sweep keeps the newest 100 stderr files and deletes the rest", %{tmp_dir: tmp} do
    dir = Path.join(tmp, "logs")
    File.mkdir_p!(dir)

    # File i is i seconds newer than file i-1, so 1 is the oldest.
    for i <- 1..105 do
      path = Path.join(dir, "w#{i}.stderr.log")
      File.write!(path, "")
      File.touch!(path, 1_800_000_000 + i)
    end

    File.write!(Path.join(dir, "notes.txt"), "not a worker log")
    File.touch!(Path.join(dir, "notes.txt"), 1_000_000_000)

    assert {:ok, ^dir} = LogDir.prepare(dir)

    kept = Enum.map(6..105, &"w#{&1}.stderr.log") |> Enum.sort()
    assert stderr_names(dir) == kept
    assert File.exists?(Path.join(dir, "notes.txt"))
  end

  test "the sweep deletes no symlink and does not follow it", %{tmp_dir: tmp} do
    dir = Path.join(tmp, "logs")
    File.mkdir_p!(dir)
    outside = Path.join(tmp, "outside.txt")
    File.write!(outside, "outside the log dir")
    link = Path.join(dir, "trap.stderr.log")
    File.ln_s!(outside, link)

    assert {:ok, ^dir} = LogDir.prepare(dir)

    assert File.read_link!(link) == outside
    assert File.read!(outside) == "outside the log dir"
  end

  test "the host refuses to start on a symlinked log directory, with a logged error", %{
    tmp_dir: tmp
  } do
    target = Path.join(tmp, "real")
    link = Path.join(tmp, "link")
    File.mkdir_p!(target)
    File.ln_s!(target, link)

    log =
      capture_log(fn ->
        assert {:error, :symlink} =
                 HostSupervisor.start_link(
                   host_id: "H",
                   max_workers: 0,
                   monitor: self(),
                   pool_name: :log_dir_test_pool,
                   port_opts: [log_dir: link],
                   clock: {Veridian.Clock.System, nil}
                 )
      end)

    assert log =~ "symlink"
  end
end
