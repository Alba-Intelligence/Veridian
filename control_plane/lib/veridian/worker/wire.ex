defmodule Veridian.Worker.Wire do
  @moduledoc """
  The worker wire codec (docs/design/worker-wire.md, version 1). Pure: no
  processes, no IO. The `{:packet, 4}` length prefix is added by the Port, so
  every function here works on a frame body, which is one JSON object.

  `encode_bundle/1` takes jobs as `Veridian.Dispatcher.Transport` jobs:
  `%{work_item_id, calc_id, purpose, payload}`, where `purpose` is `:computation`
  or `:recomputation`, `calc_id` is an `Id` or its text, and `payload` is the
  job recipe `%{model, as_of, inputs, prerequisites}` (atom keys). `as_of` is a
  UTC `DateTime` or its 27-byte text. `inputs` items are `%{name, content_id,
  ref}` and `prerequisites` items are `%{name, result_id, ref}`.

  `decode/1` reads the four worker-to-control messages. Its message maps have
  atom keys, `type` as an atom, and the identifier fields as their validated
  text (parse them with `Veridian.Id.parse/1` where a struct is needed). `v` is
  checked and dropped.

  ## Error reasons

  Encoding:

    * `{:invalid_bundle, :jobs}`: not a list of 1 to 1000 jobs
    * `{:invalid_job, work_item_id, field}`: `field` is one of `:work_item`,
      `:purpose`, `:calc_id`, `:payload`, `:model`, `:as_of`, `:inputs`,
      `:prerequisites`
    * `:frame_too_large`: the body is over 1 MiB

  Decoding:

    * `:frame_too_large`: the binary is over 1 MiB
    * `:malformed`: not JSON, not an object, no `v` or `type`, or a non-string `type`
    * `{:version, v}`: `v` is an integer other than 1, or `{:version, :invalid}`
      when `v` is not an integer
    * `{:unknown_type, type}`: `type` is a string that names no worker-to-control
      message. A type longer than 64 bytes is reported as `{:unknown_type, :too_long}`.
    * `{:invalid_field, field}`: a field is missing, of the wrong JSON type, or
      out of bounds. `field` is the field's atom name.
    * `:unexpected_field`: a field the message does not define

  Field names in errors are fixed atoms, never atoms made from input.
  """

  alias Veridian.Id

  @version 1
  @max_frame 1_048_576
  @max_work_item 9_007_199_254_740_991
  @max_jobs 1000
  @max_list 4096
  @max_ref 4096
  @max_name 128
  @max_stop 128
  @max_type 64

  @type job :: %{
          required(:work_item_id) => term(),
          required(:calc_id) => term(),
          required(:purpose) => term(),
          required(:payload) => term()
        }

  # `reduction_order` is additive (D-104): its key is absent when the worker did not send it.
  @type ready :: %{
          optional(:reduction_order) => String.t(),
          type: :ready,
          build: String.t(),
          julia: String.t(),
          threads: pos_integer(),
          models: [String.t()]
        }
  @type started :: %{type: :started, work_item: non_neg_integer()}
  @type succeeded :: %{
          type: :succeeded,
          work_item: non_neg_integer(),
          result_ref: String.t(),
          result_hash: String.t(),
          compute_us: non_neg_integer()
        }
  @type rejected :: %{
          type: :rejected,
          work_item: non_neg_integer(),
          reason: String.t(),
          log_excerpt: String.t()
        }
  @type message :: ready() | started() | succeeded() | rejected()

  @type decode_error ::
          :malformed
          | :frame_too_large
          | :unexpected_field
          | {:version, term()}
          | {:unknown_type, String.t() | :too_long}
          | {:invalid_field, atom()}

  @type encode_error ::
          {:invalid_bundle, :jobs}
          | {:invalid_job, term(), atom()}
          | :frame_too_large

  @doc "Encodes a bundle frame body for `jobs`. See the moduledoc for the reasons."
  @spec encode_bundle([job()] | term()) :: {:ok, binary()} | {:error, encode_error()}
  def encode_bundle(jobs)
      when is_list(jobs) and length(jobs) >= 1 and length(jobs) <= @max_jobs do
    with {:ok, wire_jobs} <- encode_jobs(jobs, []),
         {:ok, body} <- Jason.encode(%{"v" => @version, "type" => "bundle", "jobs" => wire_jobs}) do
      frame(body)
    else
      {:error, _} = error -> error
    end
  end

  def encode_bundle(_jobs), do: {:error, {:invalid_bundle, :jobs}}

  @doc """
  Encodes a `stop` frame body. A reason longer than 128 bytes is cut on a
  character boundary; an empty reason becomes `"unspecified"`; a reason that is
  not valid UTF-8 becomes `"invalid reason"`.
  """
  @spec encode_stop(String.t()) :: binary()
  def encode_stop(reason) when is_binary(reason) do
    reason = if String.valid?(reason), do: truncate(reason, @max_stop), else: "invalid reason"
    reason = if reason == "", do: "unspecified", else: reason
    Jason.encode!(%{"v" => @version, "type" => "stop", "reason" => reason})
  end

  @doc "Decodes one frame body sent by the worker. See the moduledoc for the reasons."
  @spec decode(binary()) :: {:ok, message()} | {:error, decode_error()}
  def decode(bin) when is_binary(bin) and byte_size(bin) > @max_frame,
    do: {:error, :frame_too_large}

  def decode(bin) when is_binary(bin) do
    case Jason.decode(bin) do
      {:ok, %{} = obj} -> decode_object(obj)
      _ -> {:error, :malformed}
    end
  end

  def decode(_), do: {:error, :malformed}

  @doc """
  Checks a job recipe (the work item payload) with the rules `encode_bundle/1` applies
  to it: `model`, `as_of`, `inputs` and `prerequisites`, their bounds, and unique
  names. Pure; answers `:ok` or `{:error, {:invalid_spec, field}}`.
  """
  @spec validate_spec(term()) :: :ok | {:error, {:invalid_spec, atom()}}
  def validate_spec(payload) do
    with {:ok, payload} <- payload_of(payload) |> wrap_spec(:payload),
         {:ok, _model} <- id_text(payload[:model], :model_code) |> wrap_spec(:model),
         {:ok, _as_of} <- as_of_text(payload[:as_of]) |> wrap_spec(:as_of),
         {:ok, _inputs} <-
           encode_items(payload[:inputs], &input_wire/1) |> unique_names() |> wrap_spec(:inputs),
         {:ok, _prereqs} <-
           encode_items(payload[:prerequisites], &prereq_wire/1)
           |> unique_names()
           |> wrap_spec(:prerequisites) do
      :ok
    end
  end

  defp wrap_spec({:ok, value}, _field), do: {:ok, value}
  defp wrap_spec(:error, field), do: {:error, {:invalid_spec, field}}

  # ------------------------------------------------------------ encoding

  defp encode_jobs([], acc), do: {:ok, Enum.reverse(acc)}

  defp encode_jobs([job | rest], acc) do
    case encode_job(job) do
      {:ok, wire} -> encode_jobs(rest, [wire | acc])
      {:error, _} = error -> error
    end
  end

  defp encode_job(%{work_item_id: work_item} = job) do
    with :ok <- check_work_item(work_item, work_item, :work_item),
         {:ok, purpose} <- purpose_text(job[:purpose]) |> wrap(work_item, :purpose),
         {:ok, calc} <- id_text(job[:calc_id], :calc) |> wrap(work_item, :calc_id),
         {:ok, payload} <- payload_of(job[:payload]) |> wrap(work_item, :payload),
         {:ok, model} <- id_text(payload[:model], :model_code) |> wrap(work_item, :model),
         {:ok, as_of} <- as_of_text(payload[:as_of]) |> wrap(work_item, :as_of),
         {:ok, inputs} <-
           encode_items(payload[:inputs], &input_wire/1)
           |> unique_names()
           |> wrap(work_item, :inputs),
         {:ok, prereqs} <-
           encode_items(payload[:prerequisites], &prereq_wire/1)
           |> unique_names()
           |> wrap(work_item, :prerequisites) do
      {:ok,
       %{
         "work_item" => work_item,
         "purpose" => purpose,
         "calc_id" => calc,
         "model" => model,
         "as_of" => as_of,
         "inputs" => inputs,
         "prerequisites" => prereqs
       }}
    end
  end

  defp encode_job(job), do: {:error, {:invalid_job, invalid_work_item(job), :work_item}}

  defp invalid_work_item(%{work_item_id: t}), do: t
  defp invalid_work_item(_), do: nil

  defp wrap({:ok, value}, _work_item, _field), do: {:ok, value}
  defp wrap(:error, work_item, field), do: {:error, {:invalid_job, work_item, field}}

  # A work item id is an identity: 0 is a valid id (the first one). Never test it for truth.
  defp check_work_item(t, _work_item, _field)
       when is_integer(t) and t >= 0 and t <= @max_work_item,
       do: :ok

  defp check_work_item(_t, work_item, field), do: {:error, {:invalid_job, work_item, field}}

  defp purpose_text(:computation), do: {:ok, "computation"}
  defp purpose_text(:recomputation), do: {:ok, "recomputation"}
  defp purpose_text(_), do: :error

  defp payload_of(%{} = payload), do: {:ok, payload}
  defp payload_of(_), do: :error

  defp encode_items(items, fun) when is_list(items) and length(items) <= @max_list do
    Enum.reduce_while(items, {:ok, []}, fn item, {:ok, acc} ->
      case fun.(item) do
        {:ok, wire} -> {:cont, {:ok, [wire | acc]}}
        :error -> {:halt, :error}
      end
    end)
    |> case do
      {:ok, acc} -> {:ok, Enum.reverse(acc)}
      :error -> :error
    end
  end

  defp encode_items(_items, _fun), do: :error

  # Names are unique within one job's inputs, and within its prerequisites.
  defp unique_names({:ok, items} = ok) do
    names = Enum.map(items, & &1["name"])
    if length(Enum.uniq(names)) == length(names), do: ok, else: :error
  end

  defp unique_names(:error), do: :error

  defp input_wire(%{} = i) do
    with {:ok, name} <- text_value(i[:name], 1, @max_name),
         {:ok, content} <- id_text(i[:content_id], :content),
         {:ok, ref} <- ref_value(i[:ref]) do
      {:ok, %{"name" => name, "content_id" => content, "ref" => ref}}
    else
      _ -> :error
    end
  end

  defp input_wire(_), do: :error

  defp prereq_wire(%{} = p) do
    with {:ok, name} <- text_value(p[:name], 1, @max_name),
         {:ok, result} <- id_text(p[:result_id], :result),
         {:ok, ref} <- ref_value(p[:ref]) do
      {:ok, %{"name" => name, "result_id" => result, "ref" => ref}}
    else
      _ -> :error
    end
  end

  defp prereq_wire(_), do: :error

  defp as_of_text(%DateTime{time_zone: "Etc/UTC", utc_offset: 0, std_offset: 0} = dt) do
    text = Calendar.strftime(dt, "%Y-%m-%dT%H:%M:%S.%fZ")
    if byte_size(text) == 27, do: {:ok, text}, else: :error
  end

  defp as_of_text(text) when is_binary(text) and byte_size(text) == 27 do
    case DateTime.from_iso8601(text) do
      {:ok, dt, 0} ->
        if Calendar.strftime(dt, "%Y-%m-%dT%H:%M:%S.%fZ") == text, do: {:ok, text}, else: :error

      _ ->
        :error
    end
  end

  defp as_of_text(_), do: :error

  # ------------------------------------------------------------ decoding

  defp decode_object(obj) do
    with :ok <- check_version(obj),
         {:ok, type} <- type_of(obj),
         {:ok, spec} <- spec_for(type, obj),
         :ok <- check_fields(obj, spec) do
      decode_fields(obj, type, spec)
    end
  end

  defp check_version(obj) do
    case Map.fetch(obj, "v") do
      {:ok, @version} -> :ok
      {:ok, v} when is_integer(v) -> {:error, {:version, v}}
      {:ok, _} -> {:error, {:version, :invalid}}
      :error -> {:error, :malformed}
    end
  end

  defp type_of(obj) do
    case Map.fetch(obj, "type") do
      {:ok, "ready"} ->
        {:ok, :ready}

      {:ok, "started"} ->
        {:ok, :started}

      {:ok, "succeeded"} ->
        {:ok, :succeeded}

      {:ok, "rejected"} ->
        {:ok, :rejected}

      {:ok, type} when is_binary(type) and byte_size(type) > @max_type ->
        {:error, {:unknown_type, :too_long}}

      {:ok, type} when is_binary(type) ->
        {:error, {:unknown_type, type}}

      _ ->
        {:error, :malformed}
    end
  end

  # Each spec entry: {json name, atom name, validator}.
  defp spec_for(:ready, _obj) do
    {:ok,
     [
       {"build", :build, &text_value(&1, 1, 128)},
       {"julia", :julia, &text_value(&1, 1, 32)},
       {"threads", :threads, &int_value(&1, 1, 1024)},
       {"models", :models, &models_value/1},
       {"reduction_order", :reduction_order, &optional_text(&1, 1, 32)}
     ]}
  end

  defp spec_for(:started, _obj), do: {:ok, [work_item_entry()]}

  defp spec_for(:succeeded, _obj) do
    {:ok,
     [
       work_item_entry(),
       {"result_ref", :result_ref, &ref_value/1},
       {"result_hash", :result_hash, &id_text(&1, :result)},
       {"compute_us", :compute_us, &int_value(&1, 0, @max_work_item)}
     ]}
  end

  defp spec_for(:rejected, _obj) do
    {:ok,
     [
       work_item_entry(),
       {"reason", :reason, &text_value(&1, 0, 1024)},
       {"log_excerpt", :log_excerpt, &text_value(&1, 0, 8192)}
     ]}
  end

  defp work_item_entry, do: {"work_item", :work_item, &int_value(&1, 0, @max_work_item)}

  defp models_value(v), do: list_value(v, &model_id/1)

  defp model_id(v), do: id_text(v, :model_code)

  defp check_fields(obj, spec) do
    known = ["v", "type" | Enum.map(spec, fn {name, _, _} -> name end)]

    if Enum.all?(Map.keys(obj), &(&1 in known)), do: :ok, else: {:error, :unexpected_field}
  end

  defp decode_fields(obj, type, spec) do
    Enum.reduce_while(spec, {:ok, %{type: type}}, fn {json, atom, validator}, {:ok, acc} ->
      case validator.(Map.get(obj, json)) do
        # An absent optional field (`optional_text/3`) leaves no key in the message.
        {:ok, nil} -> {:cont, {:ok, acc}}
        {:ok, value} -> {:cont, {:ok, Map.put(acc, atom, value)}}
        :error -> {:halt, {:error, {:invalid_field, atom}}}
      end
    end)
  end

  # ------------------------------------------------------------ validators

  # Each validator returns {:ok, value} or :error.

  defp text_value(v, min, max) when is_binary(v) do
    if byte_size(v) >= min and byte_size(v) <= max and String.valid?(v),
      do: {:ok, v},
      else: :error
  end

  defp text_value(_, _, _), do: :error

  # An additive field: absent (nil) is `{:ok, nil}`; present, it is a text value.
  defp optional_text(nil, _min, _max), do: {:ok, nil}
  defp optional_text(v, min, max), do: text_value(v, min, max)

  defp int_value(v, min, max) when is_integer(v) and v >= min and v <= max, do: {:ok, v}
  defp int_value(_, _, _), do: :error

  defp list_value(v, fun) when is_list(v) and length(v) <= @max_list do
    Enum.reduce_while(v, {:ok, []}, fn item, {:ok, acc} ->
      case fun.(item) do
        {:ok, value} -> {:cont, {:ok, [value | acc]}}
        :error -> {:halt, :error}
      end
    end)
    |> case do
      {:ok, acc} -> {:ok, Enum.reverse(acc)}
      :error -> :error
    end
  end

  defp list_value(_, _), do: :error

  # An identifier field is valid only if its text parses under its kind and
  # is the canonical text of that identifier.
  defp id_text(%Id{kind: kind} = id, kind), do: {:ok, Id.to_string(id)}
  defp id_text(%Id{}, _kind), do: :error

  defp id_text(text, kind) when is_binary(text) do
    case Id.parse(text) do
      {:ok, %Id{kind: ^kind} = id} -> if Id.to_string(id) == text, do: {:ok, text}, else: :error
      _ -> :error
    end
  end

  defp id_text(_, _kind), do: :error

  # A ref is file:///<absolute path>: the scheme is file, the host is empty, and
  # the path is absolute and not empty (file://host/x and file:relative are refused).
  defp ref_value(v) when is_binary(v) do
    with {:ok, text} <- text_value(v, 1, @max_ref),
         %URI{scheme: "file", host: host, path: "/" <> rest}
         when host in [nil, ""] and rest != "" <- URI.parse(text) do
      {:ok, text}
    else
      _ -> :error
    end
  end

  defp ref_value(_), do: :error

  # ------------------------------------------------------------ helpers

  defp frame(body) when byte_size(body) <= @max_frame, do: {:ok, body}
  defp frame(_body), do: {:error, :frame_too_large}

  defp truncate(s, max) do
    if byte_size(s) <= max do
      s
    else
      s
      |> String.codepoints()
      |> Enum.reduce_while({0, []}, fn cp, {size, acc} ->
        if size + byte_size(cp) <= max,
          do: {:cont, {size + byte_size(cp), [cp | acc]}},
          else: {:halt, {size, acc}}
      end)
      |> elem(1)
      |> Enum.reverse()
      |> IO.iodata_to_binary()
    end
  end
end
