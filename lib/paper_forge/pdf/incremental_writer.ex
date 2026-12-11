defmodule PaperForge.PDF.IncrementalWriter do
  @moduledoc """
  Appends incremental (`/Prev`) PDF revisions without modifying the base PDF bytes.

  Every output starts with the exact byte-for-byte `base_pdf` prefix so existing
  digital signature `/ByteRange` spans and earlier revisions remain intact. Only
  changed or newly added indirect objects are serialized, followed by contiguous
  ISO 32000-1 §7.5.4 `xref` subsections and a trailer chaining `/Prev` to the
  previous `startxref` offset.
  """

  alias PaperForge.Document
  alias PaperForge.Object
  alias PaperForge.PDF.Parser
  alias PaperForge.Reference
  alias PaperForge.Serializer

  @doc """
  Appends an incremental revision containing objects modified or added in `updated_document`.

  ## Options

  - `:base_document` — pre-parsed `%PaperForge.Document{}` corresponding to `base_pdf`,
    avoiding a second parse of `base_pdf` when the caller already holds it.
  - `:changed_ids` — explicit list of positive integer object IDs to emit from
    `updated_document.objects`.
  - `:force` — when `true`, appends an incremental trailer even if no objects changed.
    Defaults to `false` (returns `{:ok, base_pdf}` untouched).
  - `:parser_options` — keyword list forwarded to the PDF parser.
    When omitted, non-writer options in `options` are forwarded automatically.
  """
  @spec write(binary(), Document.t(), keyword()) :: {:ok, binary()} | {:error, term()}
  def write(base_pdf, updated_document, options \\ [])

  def write(<<"%PDF-", _::binary>> = base_pdf, %Document{} = updated_document, options)
      when is_list(options) do
    parser_opts = parser_options(options)

    with {:ok, prev_xref_offset} <- extract_startxref(base_pdf),
         {:ok, base_document} <- resolve_base_document(base_pdf, options, parser_opts),
         {:ok, changed_objects} <-
           select_changed_objects(base_document, updated_document, options) do
      emit_incremental_pdf(
        base_pdf,
        base_document,
        updated_document,
        changed_objects,
        prev_xref_offset,
        options,
        parser_opts
      )
    end
  end

  def write(_base_pdf, %Document{}, options) when is_list(options) do
    {:error, :invalid_pdf_header}
  end

  def write(_base_pdf, %Document{}, _options) do
    {:error, :invalid_options}
  end

  @doc """
  Appends an incremental revision to `base_pdf` and raises `ArgumentError` on failure.
  """
  @spec write!(binary(), Document.t(), keyword()) :: binary()
  def write!(base_pdf, %Document{} = updated_document, options \\ []) do
    case write(base_pdf, updated_document, options) do
      {:ok, pdf} ->
        pdf

      {:error, reason} ->
        raise ArgumentError, "could not write incremental PDF: #{inspect(reason)}"
    end
  end

  @doc """
  Writes an incremental PDF revision atomically to `path` using a temporary file
  and `File.rename/2`.
  """
  @spec write_file(binary(), Document.t(), Path.t(), keyword()) :: :ok | {:error, term()}
  def write_file(base_pdf, %Document{} = updated_document, path, options \\ [])
      when is_binary(path) and is_list(options) do
    with {:ok, pdf} <- write(base_pdf, updated_document, options) do
      write_atomic(pdf, path, temporary_path(path))
    end
  end

  defp emit_incremental_pdf(
         base_pdf,
         base_document,
         updated_document,
         [],
         prev_xref_offset,
         options,
         parser_opts
       ) do
    if Keyword.get(options, :force, false) == true do
      do_emit_incremental_pdf(
        base_pdf,
        base_document,
        updated_document,
        [],
        prev_xref_offset,
        parser_opts
      )
    else
      {:ok, base_pdf}
    end
  end

  defp emit_incremental_pdf(
         base_pdf,
         base_document,
         updated_document,
         changed_objects,
         prev_xref_offset,
         _options,
         parser_opts
       ) do
    do_emit_incremental_pdf(
      base_pdf,
      base_document,
      updated_document,
      changed_objects,
      prev_xref_offset,
      parser_opts
    )
  end

  defp do_emit_incremental_pdf(
         base_pdf,
         base_document,
         updated_document,
         changed_objects,
         prev_xref_offset,
         parser_opts
       ) do
    with :ok <- validate_root_reference(updated_document) do
      prefix = append_separator(base_pdf)
      initial_offset = IO.iodata_length(prefix)

      {encoded_objects, offsets, xref_offset} =
        encode_objects(changed_objects, initial_offset)

      cross_reference = encode_cross_reference(offsets)
      size = compute_size(base_document, updated_document)
      trailer = encode_trailer(updated_document, prev_xref_offset, size, xref_offset)

      output = IO.iodata_to_binary([prefix, encoded_objects, cross_reference, trailer])

      with {:ok, _parsed} <- Parser.parse(output, parser_opts) do
        {:ok, output}
      end
    end
  end

  defp parser_options(options) do
    case Keyword.fetch(options, :parser_options) do
      {:ok, explicit} when is_list(explicit) ->
        explicit

      :error ->
        Keyword.drop(options, [:base_document, :changed_ids, :force])
    end
  end

  defp extract_startxref(pdf) do
    case Regex.scan(~r/startxref\s+(\d+)/, pdf, capture: :all_but_first) do
      [] ->
        {:error, :missing_startxref}

      matches ->
        [offset] = List.last(matches)
        {:ok, String.to_integer(offset)}
    end
  end

  defp resolve_base_document(base_pdf, options, parser_opts) do
    case Keyword.get(options, :base_document) do
      nil -> Parser.parse(base_pdf, parser_opts)
      %Document{} = base_document -> {:ok, base_document}
      _other -> {:error, :invalid_base_document}
    end
  end

  defp select_changed_objects(base_document, updated_document, options) do
    case Keyword.get(options, :changed_ids) do
      nil ->
        changed =
          updated_document.objects
          |> Enum.filter(fn {id, object} ->
            Map.get(base_document.objects, id) != object
          end)
          |> Enum.sort_by(&elem(&1, 0))
          |> Enum.map(&elem(&1, 1))

        {:ok, changed}

      ids when is_list(ids) ->
        select_explicit_objects(updated_document.objects, ids)

      _other ->
        {:error, :invalid_changed_ids}
    end
  end

  defp select_explicit_objects(objects, ids) do
    if Enum.all?(ids, &(is_integer(&1) and &1 > 0)) do
      ids
      |> Enum.uniq()
      |> Enum.sort()
      |> collect_objects(objects)
    else
      {:error, :invalid_changed_ids}
    end
  end

  defp collect_objects(ids, objects) do
    Enum.reduce_while(ids, {:ok, []}, fn id, {:ok, acc} ->
      case Map.fetch(objects, id) do
        {:ok, object} -> {:cont, {:ok, [object | acc]}}
        :error -> {:halt, {:error, {:missing_object, id}}}
      end
    end)
    |> case do
      {:ok, collected} -> {:ok, Enum.reverse(collected)}
      error -> error
    end
  end

  defp validate_root_reference(%Document{root_reference: %Reference{}}), do: :ok
  defp validate_root_reference(_document), do: {:error, :missing_root_reference}

  defp append_separator(base_pdf) do
    if byte_size(base_pdf) > 0 and :binary.last(base_pdf) == ?\n do
      base_pdf
    else
      [base_pdf, "\n"]
    end
  end

  defp encode_objects(objects, initial_offset) do
    {encoded_objects, offsets, next_offset} =
      Enum.reduce(objects, {[], %{}, initial_offset}, fn object, {acc, offsets, current_offset} ->
        encoded = encode_object(object)
        size = IO.iodata_length(encoded)
        updated_offsets = Map.put(offsets, object.id, {current_offset, object.generation})
        {[encoded | acc], updated_offsets, current_offset + size}
      end)

    {Enum.reverse(encoded_objects), offsets, next_offset}
  end

  defp encode_object(%Object{} = object) do
    [
      Integer.to_string(object.id),
      " ",
      Integer.to_string(object.generation),
      " obj\n",
      Serializer.encode(object.value),
      "\nendobj\n"
    ]
  end

  defp encode_cross_reference(offsets) do
    sections =
      offsets
      |> Map.keys()
      |> Enum.sort()
      |> Enum.with_index()
      |> Enum.chunk_by(fn {id, index} -> id - index end)
      |> Enum.map(&encode_xref_subsection(&1, offsets))

    ["xref\n", sections]
  end

  defp encode_xref_subsection([{first, _} | _] = group, offsets) do
    entries =
      Enum.map(group, fn {id, _index} ->
        encode_cross_reference_entry(Map.fetch!(offsets, id))
      end)

    [Integer.to_string(first), " ", Integer.to_string(length(group)), "\n", entries]
  end

  defp encode_cross_reference_entry({offset, generation}) do
    [
      pad_offset(offset),
      " ",
      String.pad_leading(Integer.to_string(generation), 5, "0"),
      " n \n"
    ]
  end

  defp pad_offset(offset) when is_integer(offset) and offset >= 0 do
    offset
    |> Integer.to_string()
    |> String.pad_leading(10, "0")
  end

  defp compute_size(base_document, updated_document) do
    max_updated_id = maximum_object_id(updated_document.objects)
    max_base_id = maximum_object_id(base_document.objects)
    prev_size = previous_trailer_size(base_document)

    max(max(max_updated_id, max_base_id) + 1, prev_size)
  end

  defp maximum_object_id(objects) when map_size(objects) == 0, do: 0
  defp maximum_object_id(objects), do: objects |> Map.keys() |> Enum.max()

  defp previous_trailer_size(%Document{source_info: %{trailer: %{"Size" => size}}})
       when is_integer(size) and size >= 0,
       do: size

  defp previous_trailer_size(_document), do: 0

  defp encode_trailer(%Document{} = document, prev_xref_offset, size, xref_offset) do
    trailer_dictionary =
      %{
        "Prev" => prev_xref_offset,
        "Root" => document.root_reference,
        "Size" => size
      }
      |> maybe_put_info(document.info_reference)

    [
      "trailer\n",
      Serializer.encode(trailer_dictionary),
      "\n",
      "startxref\n",
      Integer.to_string(xref_offset),
      "\n",
      "%%EOF\n"
    ]
  end

  defp maybe_put_info(dictionary, nil), do: dictionary
  defp maybe_put_info(dictionary, info_reference), do: Map.put(dictionary, "Info", info_reference)

  defp temporary_path(path) do
    path <> ".paperforge-" <> Integer.to_string(System.unique_integer([:positive]))
  end

  defp write_atomic(pdf, path, temp_path) do
    do_write_atomic(pdf, path, temp_path)
  rescue
    exception ->
      File.rm(temp_path)
      reraise exception, __STACKTRACE__
  end

  defp do_write_atomic(pdf, path, temp_path) do
    with :ok <- open_and_write(temp_path, pdf),
         :ok <- File.rename(temp_path, path) do
      :ok
    else
      {:error, reason} ->
        File.rm(temp_path)
        {:error, reason}
    end
  end

  defp open_and_write(temp_path, pdf) do
    case File.open(temp_path, [:write, :binary]) do
      {:ok, io} ->
        try do
          IO.binwrite(io, pdf)
        after
          File.close(io)
        end

      {:error, reason} ->
        {:error, reason}
    end
  end
end
