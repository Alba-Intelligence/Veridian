defmodule Veridian.Worker.LogDir do
  @moduledoc """
  The directory of the workers' stderr files (worker-wire.md, section 8), prepared at
  host start.

    * A missing directory is created with mode 0700.
    * A symlink, a path that is not a directory, a directory this user does not own,
      or one that is not writable is refused: `prepare/1` logs an error and returns
      `{:error, reason}`.
    * The sweep keeps the newest #{100} `*.stderr.log` regular files and deletes the
      rest. Symlinks are never counted, deleted or followed.
  """

  require Logger

  @keep_files 100
  @suffix ".stderr.log"

  @doc """
  Prepares `dir` and sweeps it. Returns `{:ok, dir}`, or `{:error, reason}` after a
  logged error naming the directory and the problem.
  """
  @spec prepare(Path.t()) :: {:ok, Path.t()} | {:error, atom()}
  def prepare(dir) do
    case check(dir) do
      :ok ->
        sweep(dir)
        {:ok, dir}

      {:error, reason} ->
        Logger.error("worker log dir #{dir} refused: #{describe(reason)}")
        {:error, reason}
    end
  end

  defp check(dir) do
    with :ok <- ensure_directory(dir),
         :ok <- check_owner_and_writable(dir) do
      :ok
    end
  end

  defp ensure_directory(dir) do
    case File.lstat(dir) do
      {:ok, %File.Stat{type: :directory}} ->
        :ok

      {:ok, %File.Stat{type: :symlink}} ->
        {:error, :symlink}

      {:ok, _} ->
        {:error, :not_a_directory}

      {:error, :enoent} ->
        with :ok <- File.mkdir_p(Path.dirname(dir)),
             :ok <- File.mkdir(dir),
             :ok <- File.chmod(dir, 0o700) do
          :ok
        else
          {:error, reason} -> {:error, reason}
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  # A probe file proves the directory is writable, and that this user owns it: the
  # probe is created by this user, so its owner must be the directory's owner.
  defp check_owner_and_writable(dir) do
    probe = Path.join(dir, ".probe-#{System.unique_integer([:positive])}")

    case File.write(probe, "") do
      :ok ->
        result = owner_matches?(probe, dir)
        _ = File.rm(probe)
        if result, do: :ok, else: {:error, :not_owned}

      {:error, _} ->
        {:error, :not_writable}
    end
  end

  defp owner_matches?(probe, dir) do
    with {:ok, %File.Stat{uid: probe_uid}} <- File.stat(probe),
         {:ok, %File.Stat{uid: dir_uid}} <- File.stat(dir) do
      probe_uid == dir_uid
    else
      _ -> false
    end
  end

  defp sweep(dir) do
    case File.ls(dir) do
      {:ok, names} ->
        names
        |> Enum.filter(&String.ends_with?(&1, @suffix))
        |> Enum.flat_map(&regular_file(dir, &1))
        |> Enum.sort_by(fn {_name, mtime} -> mtime end, :desc)
        |> Enum.drop(@keep_files)
        |> Enum.each(fn {name, _mtime} -> File.rm(Path.join(dir, name)) end)

      {:error, _} ->
        :ok
    end
  end

  # Only a regular file is a candidate: lstat does not follow a symlink.
  defp regular_file(dir, name) do
    case File.lstat(Path.join(dir, name), time: :posix) do
      {:ok, %File.Stat{type: :regular, mtime: mtime}} -> [{name, mtime}]
      _ -> []
    end
  end

  defp describe(:symlink), do: "it is a symlink"
  defp describe(:not_a_directory), do: "it is not a directory"
  defp describe(:not_owned), do: "it is not owned by this user"
  defp describe(:not_writable), do: "it is not writable"
  defp describe(reason), do: inspect(reason)
end
