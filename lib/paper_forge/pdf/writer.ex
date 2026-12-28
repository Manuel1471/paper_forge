defmodule PaperForge.Writer do
  @moduledoc """
  Serializes a `PaperForge.Document` into a valid PDF binary.

  The writer is responsible for:

  - writing the PDF header;
  - serializing indirect objects;
  - calculating byte offsets;
  - generating the cross-reference table;
  - generating the trailer;
  - writing `startxref` and the EOF marker.
  """

  alias PaperForge.Compression
  alias PaperForge.Document
  alias PaperForge.Object
  alias PaperForge.Reference
  alias PaperForge.Runtime.Limits
  alias PaperForge.Security
  alias PaperForge.Serializer
  alias PaperForge.Stream
  alias PaperForge.Validation

  @write_buffer_bytes 65_536
  @zero_pads {"", "0", "00", "000", "0000", "00000", "000000", "0000000", "00000000", "000000000"}

  @doc """
  Converts a document into a complete PDF binary.

  ## Example

      binary =
        PaperForge.Writer.to_binary(document)

      File.write!(
        "document.pdf",
        binary
      )
  """
  @spec to_binary(Document.t(), keyword()) :: binary()
  def to_binary(%Document{} = document, options \\ []) do
    Limits.validate_document!(document, options)
    Validation.validate!(document)

    header =
      pdf_header(document)

    document = Document.finalize_fonts(document)

    objects =
      document
      |> Document.objects()
      |> apply_compression_level(document.compression_level)

    {objects, security} = prepare_objects(objects, options)

    {
      object_section,
      entries,
      next_offset,
      maximum_object_id
    } =
      encode_objects(
        objects,
        byte_size(header),
        security
      )

    cross_reference =
      encode_cross_reference(entries)

    file_id =
      if security do
        security.file_id
      else
        deterministic_file_id([header, object_section])
      end

    trailer =
      encode_trailer(
        document,
        maximum_object_id + 1,
        next_offset,
        security,
        file_id
      )

    [
      header,
      object_section,
      cross_reference,
      trailer
    ]
    |> IO.iodata_to_binary()
  end

  @doc """
  Writes a document incrementally and atomically to a filesystem path.

  PDF objects are serialized one at a time to a temporary file in the target
  directory. The completed file is renamed into place only after the xref and
  trailer have been written successfully.
  """
  @spec write_to_file(Document.t(), Path.t(), keyword()) :: :ok | {:error, File.posix() | term()}
  def write_to_file(%Document{} = document, path, options \\ []) when is_binary(path) do
    write_to_file(document, path, options, temporary_path(path))
  end

  @doc false
  @spec write_to_file(Document.t(), Path.t(), keyword(), Path.t()) ::
          :ok | {:error, File.posix() | term()}
  def write_to_file(%Document{} = document, path, options, temporary_path)
      when is_binary(path) and is_binary(temporary_path) do
    Limits.validate_document!(document, options)
    Validation.validate!(document)

    try do
      do_write_to_file(document, path, temporary_path, options)
    rescue
      exception ->
        File.rm(temporary_path)
        reraise exception, __STACKTRACE__
    end
  end

  @doc false
  @spec cleanup_temporary_file(Path.t()) :: :ok
  def cleanup_temporary_file(path) when is_binary(path) do
    File.rm(path)
    :ok
  end

  @doc false
  @spec temporary_path(Path.t()) :: Path.t()
  def temporary_path(path) when is_binary(path) do
    path <> ".paperforge-" <> Integer.to_string(System.unique_integer([:positive]))
  end

  defp do_write_to_file(document, path, temporary_path, options) do
    result =
      case File.open(temporary_path, [:write, :binary, :raw]) do
        {:ok, io} ->
          try do
            write_document(io, document, options)
          after
            File.close(io)
          end

        {:error, reason} ->
          {:error, reason}
      end

    case result do
      :ok ->
        case File.rename(temporary_path, path) do
          :ok -> :ok
          {:error, reason} -> cleanup_error(temporary_path, reason)
        end

      {:error, reason} ->
        cleanup_error(temporary_path, reason)
    end
  end

  defp write_document(io, document, options) do
    header = pdf_header(document)
    document = Document.finalize_fonts(document)

    objects =
      document
      |> Document.objects()
      |> apply_compression_level(document.compression_level)

    {objects, security} = prepare_objects(objects, options)
    maximum_object_id = maximum_object_id(objects)

    initial_hash =
      if security, do: nil, else: :crypto.hash_update(:crypto.hash_init(:sha256), header)

    with :ok <- :file.write(io, header),
         {:ok, entries, next_offset, hash_state} <-
           write_objects(io, objects, byte_size(header), security, initial_hash) do
      file_id =
        if security do
          security.file_id
        else
          hash_state |> :crypto.hash_final() |> binary_part(0, 16)
        end

      write_cross_reference_and_trailer(
        io,
        document,
        maximum_object_id,
        entries,
        next_offset,
        security,
        file_id
      )
    end
  end

  defp write_cross_reference_and_trailer(
         io,
         document,
         maximum_object_id,
         entries,
         next_offset,
         security,
         file_id
       ) do
    :file.write(io, [
      encode_cross_reference(entries),
      encode_trailer(document, maximum_object_id + 1, next_offset, security, file_id)
    ])
  end

  defp write_objects(io, objects, initial_offset, security, initial_hash) do
    result =
      Enum.reduce_while(
        objects,
        {:ok, [], initial_offset, 0, true, [], 0, initial_hash},
        fn object, {:ok, entries, current_offset, prev_id, sorted?, buf, buf_size, hash_state} ->
          encoded_object = encode_object(object, security)
          object_size = IO.iodata_length(encoded_object)
          next_entries = [{object.id, current_offset, object.generation} | entries]
          next_sorted? = sorted? and object.id > prev_id
          next_buf = [encoded_object | buf]
          next_buf_size = buf_size + object_size
          next_hash = maybe_update_hash(hash_state, encoded_object)

          case maybe_flush_buffer(io, next_buf, next_buf_size) do
            {:ok, flushed_buf, flushed_size} ->
              {:cont,
               {:ok, next_entries, current_offset + object_size, object.id, next_sorted?,
                flushed_buf, flushed_size, next_hash}}

            {:error, reason} ->
              {:halt, {:error, reason}}
          end
        end
      )

    finalize_write_objects(io, result)
  end

  defp maybe_update_hash(nil, _iodata), do: nil
  defp maybe_update_hash(hash_state, iodata), do: :crypto.hash_update(hash_state, iodata)

  defp deterministic_file_id(iodata) do
    :crypto.hash(:sha256, iodata) |> binary_part(0, 16)
  end

  defp maybe_flush_buffer(io, buf, buf_size) when buf_size >= @write_buffer_bytes do
    case :file.write(io, Enum.reverse(buf)) do
      :ok -> {:ok, [], 0}
      {:error, reason} -> {:error, reason}
    end
  end

  defp maybe_flush_buffer(_io, buf, buf_size), do: {:ok, buf, buf_size}

  defp finalize_write_objects(_io, {:error, reason}), do: {:error, reason}

  defp finalize_write_objects(
         io,
         {:ok, entries, next_offset, _prev_id, sorted?, buf, _buf_size, hash_state}
       ) do
    case flush_file_buffer(io, buf) do
      :ok -> {:ok, finalize_entries(entries, sorted?), next_offset, hash_state}
      {:error, reason} -> {:error, reason}
    end
  end

  defp flush_file_buffer(_io, []), do: :ok
  defp flush_file_buffer(io, buf), do: :file.write(io, Enum.reverse(buf))

  defp cleanup_error(path, reason) do
    File.rm(path)
    {:error, reason}
  end

  defp pdf_header(%Document{pdf_version: "1.4"}), do: "%PDF-1.4\n%\xE2\xE3\xCF\xD3\n"
  defp pdf_header(%Document{pdf_version: "1.7"}), do: "%PDF-1.7\n%\xE2\xE3\xCF\xD3\n"

  defp pdf_header(%Document{} = document) do
    IO.iodata_to_binary([
      "%PDF-",
      document.pdf_version,
      "\n",
      "%\xE2\xE3\xCF\xD3\n"
    ])
  end

  defp encode_objects(objects, initial_offset, security) do
    {encoded_objects, entries, next_offset, _prev_id, sorted?, max_id} =
      Enum.reduce(
        objects,
        {[], [], initial_offset, 0, true, 0},
        fn object, {encoded_objects, entries, current_offset, prev_id, sorted?, max_id} ->
          encoded_object = encode_object(object, security)
          updated_offset = current_offset + IO.iodata_length(encoded_object)
          next_entries = [{object.id, current_offset, object.generation} | entries]
          next_sorted? = sorted? and object.id > prev_id
          next_max_id = if object.id > max_id, do: object.id, else: max_id

          {[encoded_object | encoded_objects], next_entries, updated_offset, object.id,
           next_sorted?, next_max_id}
        end
      )

    {Enum.reverse(encoded_objects), finalize_entries(entries, sorted?), next_offset, max_id}
  end

  defp finalize_entries(entries, true), do: Enum.reverse(entries)
  defp finalize_entries(entries, false), do: :lists.keysort(1, entries)

  defp encode_object(%Object{id: id, generation: 0} = object, security) do
    value = maybe_encrypt_object(object, security)

    [
      Integer.to_string(id),
      " 0 obj\n",
      Serializer.encode(value),
      "\nendobj\n"
    ]
  end

  defp encode_object(%Object{id: id, generation: generation} = object, security) do
    value = maybe_encrypt_object(object, security)

    [
      Integer.to_string(id),
      " ",
      Integer.to_string(generation),
      " obj\n",
      Serializer.encode(value),
      "\nendobj\n"
    ]
  end

  defp maybe_encrypt_object(%Object{id: id, value: value}, security) do
    if security && id != security.object_id do
      Security.encrypt_object(value, security)
    else
      value
    end
  end

  defp encode_cross_reference(sorted_entries) do
    sections = encode_xref_sections(sorted_entries, 0, 1, ["0000000000 65535 f \n"], [])
    ["xref\n", sections]
  end

  defp encode_xref_sections([], first, count, rev_entries, acc) do
    section = build_xref_section(first, count, rev_entries)
    Enum.reverse([section | acc])
  end

  defp encode_xref_sections([{id, offset, generation} | rest], first, count, rev_entries, acc)
       when id == first + count do
    entry = encode_xref_entry(offset, generation)
    encode_xref_sections(rest, first, count + 1, [entry | rev_entries], acc)
  end

  defp encode_xref_sections([{id, offset, generation} | rest], first, count, rev_entries, acc) do
    section = build_xref_section(first, count, rev_entries)
    entry = encode_xref_entry(offset, generation)
    encode_xref_sections(rest, id, 1, [entry], [section | acc])
  end

  defp build_xref_section(first, count, rev_entries) do
    [Integer.to_string(first), " ", Integer.to_string(count), "\n", Enum.reverse(rev_entries)]
  end

  defp encode_xref_entry(offset, 0) do
    [pad_offset(offset), " 00000 n \n"]
  end

  defp encode_xref_entry(offset, generation) do
    [pad_offset(offset), " ", pad_generation(generation), " n \n"]
  end

  defp encode_trailer(
         %Document{} = document,
         size,
         cross_reference_offset,
         security,
         file_id
       ) do
    trailer_dictionary =
      %{
        "Size" => size,
        "Root" => document.root_reference,
        "ID" => [{:hex_string, file_id}, {:hex_string, file_id}]
      }
      |> maybe_put_info(document.info_reference)
      |> maybe_put_security(security)

    [
      "trailer\n",
      Serializer.encode(trailer_dictionary),
      "\n",
      "startxref\n",
      Integer.to_string(cross_reference_offset),
      "\n",
      "%%EOF\n"
    ]
  end

  defp maybe_put_info(
         dictionary,
         nil
       ) do
    dictionary
  end

  defp maybe_put_info(
         dictionary,
         info_reference
       ) do
    Map.put(
      dictionary,
      "Info",
      info_reference
    )
  end

  defp maybe_put_security(dictionary, nil), do: dictionary

  defp maybe_put_security(dictionary, security) do
    Map.put(dictionary, "Encrypt", Reference.new(security.object_id))
  end

  defp apply_compression_level(objects, 6), do: objects

  defp apply_compression_level(objects, level) do
    Enum.map(objects, fn
      %Object{value: %Stream{filters: [_ | _]} = stream} = object ->
        %{object | value: compress_stream_with_level(stream, level)}

      object ->
        object
    end)
  end

  defp compress_stream_with_level(%Stream{filters: filters} = stream, level) do
    if :flate in filters do
      {encoded_data, remaining_filters, applied_flate?} =
        Enum.reduce(filters, {stream.data, [], false}, fn
          :flate, {data, remaining, _applied} ->
            {Compression.flate(data, level), remaining, true}

          other, {data, remaining, applied} ->
            {data, remaining ++ [other], applied}
        end)

      dictionary =
        if applied_flate? do
          Map.put_new(stream.dictionary, "Filter", {:name, "FlateDecode"})
        else
          stream.dictionary
        end

      %{stream | data: encoded_data, filters: remaining_filters, dictionary: dictionary}
    else
      stream
    end
  end

  defp prepare_objects(objects, options) do
    case Keyword.get(options, :security) do
      nil ->
        {objects, nil}

      security_options when is_list(security_options) ->
        case Security.prepare(objects, security_options) do
          {:ok, security, encryption_object} ->
            {Enum.sort_by(objects ++ [encryption_object], & &1.id), security}

          {:error, reason} ->
            raise ArgumentError, "invalid PDF security options: #{inspect(reason)}"
        end

      other ->
        raise ArgumentError,
              "security options must be a keyword list, received: #{inspect(other)}"
    end
  end

  defp maximum_object_id(objects) do
    Enum.reduce(objects, 0, fn object, acc -> max(object.id, acc) end)
  end

  defp pad_offset(offset) when is_integer(offset) and offset >= 0 do
    str = Integer.to_string(offset)
    pad = 10 - byte_size(str)
    if pad > 0, do: [elem(@zero_pads, pad), str], else: str
  end

  defp pad_generation(generation) when is_integer(generation) and generation >= 0 do
    str = Integer.to_string(generation)
    pad = 5 - byte_size(str)
    if pad > 0, do: [elem(@zero_pads, pad), str], else: str
  end
end
