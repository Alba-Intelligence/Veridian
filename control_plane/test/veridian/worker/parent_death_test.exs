defmodule Veridian.Worker.ParentDeathTest do
  @moduledoc """
  A Julia worker dies with its parent (docs/design/worker-wire.md, section 6; D-099).

  The test starts a separate `elixir` OS process. That process opens the worker's
  Port, sends one job that spins without yielding (`test:spin`), and writes the
  worker's OS pid to a file. The test then SIGKILLs the `elixir` process only, and
  asserts that the worker is gone within a few seconds. The worker gets that end
  from PR_SET_PDEATHSIG (bin/worker.jl): the kernel sends it SIGKILL when its parent
  dies, which works even while the job spins.

  Linux only. The test signals only the two processes it started itself, and it
  checks each pid's command line before any signal is sent. Its `on_exit` kills the
  worker (SIGKILL) if the test failed before the worker was gone.
  """

  use ExUnit.Case, async: false

  @moduletag :julia
  @moduletag timeout: 180_000

  @moduletag skip:
               if(match?({:unix, :linux}, :os.type()),
                 do: false,
                 else: "Linux only: PR_SET_PDEATHSIG"
               )

  alias Veridian.Worker.Config

  # The helper is the separate Elixir process. It is a script, so it needs no
  # application code: it opens the Port with the same arguments and environment as
  # the default launch, sends the bundle it is given, and waits.
  @helper ~S"""
  # usage: elixir helper.exs JULIA PROJECT DIR BUNDLE
  [julia, project, dir, bundle] = System.argv()
  File.write!(Path.join(dir, "helper.pid"), System.pid())

  env = [
    {~c"VERIDIAN_BUILD", ~c"parent-death"},
    {~c"VERIDIAN_RESULT_DIR", String.to_charlist(Path.join(dir, "results"))},
    {~c"VERIDIAN_TEST_MODELS", ~c"1"}
  ]

  args = [
    "--startup-file=no",
    "--history-file=no",
    "--color=no",
    "--project=" <> project,
    Path.join(project, "bin/worker.jl")
  ]

  port =
    Port.open({:spawn_executable, julia}, [
      :binary,
      {:packet, 4},
      :exit_status,
      :use_stdio,
      {:args, args},
      {:env, env}
    ])

  {:os_pid, os_pid} = Port.info(port, :os_pid)
  File.write!(Path.join(dir, "julia.pid"), Integer.to_string(os_pid))

  # Waits for the frame that matches `pattern`, so the job has started when the
  # spin file appears.
  wait_for = fn wait_for, pattern ->
    receive do
      {^port, {:data, body}} ->
        if String.contains?(body, pattern), do: :ok, else: wait_for.(wait_for, pattern)
    after
      120_000 -> System.halt(3)
    end
  end

  wait_for.(wait_for, "\"ready\"")
  Port.command(port, bundle)
  wait_for.(wait_for, "\"started\"")
  File.write!(Path.join(dir, "spinning"), "")
  Process.sleep(:infinity)
  """

  @tag :tmp_dir
  test "a spinning worker is killed when its parent process is SIGKILLed" do
    project = Config.fetch!([]).julia_project
    julia = julia_executable()
    elixir = System.find_executable("elixir") || flunk("no elixir executable on PATH")

    dir =
      Path.join(System.tmp_dir!(), "veridian-parent-death-#{System.unique_integer([:positive])}")

    File.mkdir_p!(dir)
    helper = Path.join(dir, "helper.exs")
    File.write!(helper, @helper)

    on_exit(fn ->
      cleanup(dir, project)
      File.rm_rf!(dir)
    end)

    port =
      Port.open({:spawn_executable, elixir}, [
        :binary,
        :exit_status,
        {:args, [helper, julia, project, dir, spin_bundle()]}
      ])

    assert poll(fn -> File.exists?(Path.join(dir, "spinning")) end, 120_000),
           "the worker never started the spin job"

    julia_pid = read_pid(dir, "julia.pid")
    {:os_pid, helper_pid} = Port.info(port, :os_pid)
    assert read_pid(dir, "helper.pid") == helper_pid
    assert julia_alive?(julia_pid), "the worker exited before its parent was killed"

    # The parent, and only the parent, is killed.
    assert {_, 0} = System.cmd("kill", ["-KILL", Integer.to_string(helper_pid)])
    assert_receive {^port, {:exit_status, _}}, 10_000

    assert poll(fn -> julia_gone?(julia_pid) end, 5_000),
           "worker #{julia_pid} still alive 5 s after its parent was SIGKILLed"
  end

  # Helpers ----------------------------------------------------------------------

  defp julia_executable do
    name = Keyword.get(Application.get_env(:veridian, :worker, []), :julia, "julia")
    System.find_executable(name) || flunk("no julia executable: #{name}")
  end

  defp hex(name), do: :crypto.hash(:sha256, name) |> Base.encode16(case: :lower)

  # One bundle with one job whose model spins (test:spin).
  defp spin_bundle do
    calc = "calc/sha256_v1/" <> hex("parent-death")
    model = "model_code/sha256_v1/" <> hex("test:spin")

    job =
      ~s({"work_item":1,"purpose":"computation","calc_id":"#{calc}","model":"#{model}",) <>
        ~s("as_of":"2026-11-20T00:00:00.000000Z","inputs":[],"prerequisites":[]})

    ~s({"v":1,"type":"bundle","jobs":[#{job}]})
  end

  defp read_pid(dir, name) do
    dir |> Path.join(name) |> File.read!() |> String.trim() |> String.to_integer()
  end

  defp poll(fun, timeout_ms) do
    deadline = System.monotonic_time(:millisecond) + timeout_ms
    poll_until(fun, deadline)
  end

  defp poll_until(fun, deadline) do
    cond do
      fun.() ->
        true

      System.monotonic_time(:millisecond) >= deadline ->
        false

      true ->
        Process.sleep(50)
        poll_until(fun, deadline)
    end
  end

  # A process is gone when it has no /proc entry or is a zombie (exited, not reaped).
  defp julia_gone?(os_pid) do
    case File.read("/proc/#{os_pid}/stat") do
      {:error, _} ->
        true

      {:ok, stat} ->
        stat |> String.split(") ", parts: 2) |> List.last() |> String.starts_with?("Z")
    end
  end

  defp julia_alive?(os_pid), do: not julia_gone?(os_pid)

  # Kills the worker and the helper if the test left them running. Each pid is
  # killed only when its command line is the one the test started.
  defp cleanup(dir, project) do
    kill_if_started(Path.join(dir, "julia.pid"), Path.join(project, "bin/worker.jl"))
    kill_if_started(Path.join(dir, "helper.pid"), Path.join(dir, "helper.exs"))
  end

  defp kill_if_started(pid_file, marker) do
    with {:ok, text} <- File.read(pid_file),
         {os_pid, ""} <- Integer.parse(String.trim(text)),
         {:ok, cmdline} <- File.read("/proc/#{os_pid}/cmdline"),
         true <- String.contains?(cmdline, marker) do
      System.cmd("kill", ["-KILL", Integer.to_string(os_pid)], stderr_to_stdout: true)
    end

    :ok
  end
end
