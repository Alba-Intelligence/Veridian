# Inputs: JSON files and the `allium model` CLI.
# Library module of tools/contract_check (split from contract_check.exs); loaded by lib/load.exs.

defmodule ContractCheck.Inputs do
  @moduledoc false

  def read_json(path, what) do
    with {:ok, text} <- read_file(path, what) do
      case JSON.decode(text) do
        {:ok, v} -> {:ok, v}
        {:error, _} -> {:error, ["#{what} is not JSON"]}
      end
    end
  end

  def read_file(path, what) do
    case File.read(path) do
      {:ok, t} -> {:ok, t}
      {:error, r} -> {:error, ["cannot read #{what} (#{:file.format_error(r)})"]}
    end
  end

  def allium_model(allium, path, spec) do
    cond do
      System.find_executable(allium) == nil ->
        {:error, ["allium CLI not found on PATH (#{allium})"]}

      true ->
        case System.cmd(allium, ["model", path], stderr_to_stdout: false) do
          {out, 0} ->
            case JSON.decode(out) do
              {:ok, m} -> {:ok, m}
              {:error, _} -> {:error, ["allium model did not print JSON for #{spec}"]}
            end

          {_, code} ->
            {:error, ["allium model failed on #{spec} (exit #{code})"]}
        end
    end
  end
end
