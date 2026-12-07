defmodule Veridian.Worker.RssTest do
  # The resident memory of an OS process, from its /proc status file. The proc root
  # is a temporary directory laid out like /proc, so no real process is read here
  # except the test VM itself, which is only read.
  use ExUnit.Case, async: true

  alias Veridian.Worker.Rss

  @moduletag :tmp_dir

  defp proc_status!(proc, pid, content) do
    dir = Path.join(proc, Integer.to_string(pid))
    File.mkdir_p!(dir)
    File.write!(Path.join(dir, "status"), content)
  end

  test "VmRSS in kB is read as whole MB", %{tmp_dir: proc} do
    proc_status!(proc, 4242, """
    Name:\tjulia
    VmPeak:\t 2000000 kB
    VmRSS:\t 3145728 kB
    Threads:\t4
    """)

    assert Rss.read(4242, proc) == 3072
  end

  test "a partial MB rounds down", %{tmp_dir: proc} do
    proc_status!(proc, 7, "VmRSS:\t    2047 kB\n")

    assert Rss.read(7, proc) == 1
  end

  test "a process that is gone is nil", %{tmp_dir: proc} do
    assert Rss.read(999_999, proc) == nil
  end

  test "a status file without VmRSS is nil (a kernel thread has none)", %{tmp_dir: proc} do
    proc_status!(proc, 8, "Name:\tkthreadd\nThreads:\t1\n")

    assert Rss.read(8, proc) == nil
  end

  test "the default proc root reads the test VM, which is alive" do
    vm_pid = System.pid() |> String.to_integer()

    assert is_integer(Rss.read(vm_pid))
    assert Rss.read(vm_pid) > 0
  end
end
