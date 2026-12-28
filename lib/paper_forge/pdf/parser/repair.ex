defmodule PaperForge.PDF.Parser.Repair do
  @moduledoc """
  Pure-Elixir structural recovery for damaged or truncated PDF files.

  When standard cross-reference table or stream parsing fails (for example due
  to a missing `startxref`, corrupted xref byte offsets, broken xref streams,
  truncated trailers, or missing `%%EOF` markers), this module performs a fast
  single-pass binary scan for indirect object definitions (`N G obj`), rebuilds
  the object table and trailer metadata, and recovers `/Root`, `/Info`,
  `/Encrypt`, and `/Size`.
  """

  alias PaperForge.{Object, Reference, Stream}
  alias PaperForge.PDF.{Decryption, Filters, Syntax}

  @max_header_search 1024
  @whitespace [0, 9, 10, 12, 13, 32]
  @delimiters @whitespace ++ [?(, ?), ?<, ?>, ?[, ?], ?/, ?%]
  @info_keys [
    "Title",
    "Author",
    "Subject",
    "Keywords",
    "Creator",
    "Producer",
    "CreationDate",
    "ModDate"
  ]

  @default_limits %{
    max_file_size: 100_000_000,
    max_objects: 500_000,
    max_total_decoded_bytes: 200_000_000,
    max_depth: 100,
    max_stream_size: 50_000_000
  }

  @doc """
  Locates the `%PDF-` header within the first #{@max_header_search} bytes of `pdf`.

  Returns `{:ok, trimmed_pdf, version, header_offset}` or `{:error, :invalid_pdf_header}`.
  """
  @spec locate_header(binary()) ::
          {:ok, binary(), binary(), non_neg_integer()} | {:error, :invalid_pdf_header}
  def locate_header(pdf) when is_binary(pdf) do
    search_len = min(byte_size(pdf), @max_header_search)
    prefix = binary_part(pdf, 0, search_len)

    case :binary.match(prefix, "%PDF-") do
      {offset, 5} ->
        trimmed =
          if offset == 0, do: pdf, else: binary_part(pdf, offset, byte_size(pdf) - offset)

        case parse_header_version(trimmed) do
          {:ok, version} -> {:ok, trimmed, version, offset}
          :error -> {:error, :invalid_pdf_header}
        end

      :nomatch ->
        {:error, :invalid_pdf_header}
    end
  end

  def locate_header(_), do: {:error, :invalid_pdf_header}

  @doc """
  Recovers objects, trailer metadata, and structure info from a damaged PDF binary.

  Performs a single-pass scan for `N G obj` definitions using `:binary.matches/2`
  without regex backtracking, keeping the latest offset for duplicate object
  numbers (preserving incremental updates).
  """
  @spec recover(binary(), keyword()) :: {:ok, {map(), map(), map()}} | {:error, term()}
  def recover(pdf, options \\ []) when is_binary(pdf) and is_list(options) do
    limits = Keyword.get(options, :limits, @default_limits)
    reason = Keyword.get(options, :reason, :xref_recovery)
    header_offset = Keyword.get(options, :header_offset, 0)

    result = recover_internal(pdf, limits, options, reason, header_offset)
    {:ok, result}
  catch
    {:pdf_error, error_reason} -> {:error, error_reason}
  end

  defp recover_internal(pdf, limits, options, reason, header_offset) do
    candidates = scan_object_candidates(pdf)

    if candidates == [] do
      Syntax.fail(:no_recoverable_objects)
    end

    offset_index =
      Enum.reduce(candidates, %{}, fn {id, gen, _start, body_offset}, acc ->
        Map.put(acc, id, {gen, body_offset})
      end)

    {objects, xref_offsets} = parse_candidates(pdf, candidates, offset_index, limits)

    if map_size(objects) == 0 do
      Syntax.fail(:no_recoverable_objects)
    end

    raw_trailer = collect_trailers(pdf, objects, xref_offsets, limits)
    {objects, security, encrypt_id} = maybe_decrypt(objects, raw_trailer, options)

    {objects, compressed_objects} =
      unpack_object_streams(objects, xref_offsets, limits)

    if map_size(objects) > limits.max_objects do
      Syntax.fail({:max_objects_exceeded, limits.max_objects})
    end

    trailer = finalize_trailer(raw_trailer, objects, encrypt_id)

    structure = %{
      startxref: nil,
      revisions: [
        %{offset: 0, type: :repaired, entries: map_size(objects), trailer: trailer}
      ],
      cross_reference_type: :repaired,
      compressed_objects: compressed_objects,
      encryption: encryption_summary(security),
      repaired?: true,
      repair_info: %{
        recovered_objects: map_size(objects),
        compressed_objects: compressed_objects,
        reason: reason,
        header_offset: header_offset,
        xref_offsets: xref_offsets
      }
    }

    {objects, trailer, structure}
  end

  defp parse_header_version(<<"%PDF-1.", minor, delim, _rest::binary>>)
       when minor in ?0..?7 and delim in @whitespace,
       do: {:ok, <<"1.", minor>>}

  defp parse_header_version(<<"%PDF-2.0", delim, _rest::binary>>)
       when delim in @whitespace,
       do: {:ok, "2.0"}

  defp parse_header_version(_), do: :error

  defp scan_object_candidates(pdf) do
    size = byte_size(pdf)

    pdf
    |> :binary.matches("obj")
    |> Enum.reduce([], fn {pos, 3}, acc ->
      case match_object_header(pdf, pos, size) do
        {:ok, candidate} -> [candidate | acc]
        :error -> acc
      end
    end)
    |> Enum.reverse()
  end

  defp match_object_header(pdf, pos, size) do
    body_offset = pos + 3

    with true <- body_offset < size and delimiter_at?(pdf, body_offset),
         true <- pos > 0 and whitespace_at?(pdf, pos - 1),
         gen_end = skip_ws_back(pdf, pos - 1),
         {:ok, gen, gen_start} <- scan_digits_back(pdf, gen_end),
         true <- gen <= 65_535,
         true <- gen_start > 0 and whitespace_at?(pdf, gen_start - 1),
         id_end = skip_ws_back(pdf, gen_start - 1),
         {:ok, id, id_start} <- scan_digits_back(pdf, id_end),
         true <- id > 0,
         true <- id_start == 0 or delimiter_at?(pdf, id_start - 1) do
      {:ok, {id, gen, id_start, body_offset}}
    else
      _ -> :error
    end
  end

  defp skip_ws_back(pdf, idx) when idx >= 0 do
    if :binary.at(pdf, idx) in @whitespace do
      skip_ws_back(pdf, idx - 1)
    else
      idx
    end
  end

  defp skip_ws_back(_pdf, idx), do: idx

  defp scan_digits_back(pdf, idx) when idx >= 0 do
    case :binary.at(pdf, idx) do
      d when d in ?0..?9 ->
        scan_digits_back_loop(pdf, idx - 1, d - ?0, 10, idx)

      _ ->
        :error
    end
  end

  defp scan_digits_back(_pdf, _idx), do: :error

  defp scan_digits_back_loop(pdf, idx, acc, mult, start)
       when idx >= 0 and mult <= 1_000_000_000 do
    case :binary.at(pdf, idx) do
      d when d in ?0..?9 ->
        scan_digits_back_loop(pdf, idx - 1, acc + (d - ?0) * mult, mult * 10, idx)

      _ ->
        {:ok, acc, start}
    end
  end

  defp scan_digits_back_loop(_pdf, idx, _acc, mult, _start)
       when idx >= 0 and mult > 1_000_000_000,
       do: :error

  defp scan_digits_back_loop(_pdf, _idx, acc, _mult, start), do: {:ok, acc, start}

  defp whitespace_at?(pdf, idx), do: :binary.at(pdf, idx) in @whitespace
  defp delimiter_at?(pdf, idx), do: :binary.at(pdf, idx) in @delimiters

  defp parse_candidates(pdf, candidates, offset_index, limits) do
    size = byte_size(pdf)

    {objects, xref_offsets, _cursor} =
      Enum.reduce(candidates, {%{}, %{}, 0}, fn {id, gen, obj_start, body_offset},
                                                {objects, xref_offsets, cursor} ->
        if obj_start < cursor do
          {objects, xref_offsets, cursor}
        else
          parse_candidate(
            pdf,
            size,
            {id, gen, obj_start, body_offset},
            offset_index,
            limits,
            objects,
            xref_offsets,
            cursor
          )
        end
      end)

    {objects, xref_offsets}
  end

  defp parse_candidate(
         pdf,
         size,
         {id, gen, obj_start, body_offset},
         offset_index,
         limits,
         objects,
         xref_offsets,
         cursor
       ) do
    slice = binary_part(pdf, body_offset, size - body_offset)
    {value, rest} = Syntax.value(slice, limits.max_depth)
    after_value = Syntax.skip(rest)

    {final_value, next_cursor} =
      parse_object_tail(pdf, size, value, after_value, objects, offset_index, limits)

    objects = Map.put(objects, id, %Object{id: id, generation: gen, value: final_value})

    if map_size(objects) > limits.max_objects do
      Syntax.fail({:max_objects_exceeded, limits.max_objects})
    end

    {objects, Map.put(xref_offsets, id, obj_start), max(cursor, next_cursor)}
  catch
    {:pdf_error, {:max_objects_exceeded, _} = reason} ->
      Syntax.fail(reason)

    {:pdf_error, {:max_stream_size_exceeded, _} = reason} ->
      Syntax.fail(reason)

    {:pdf_error, {:max_total_decoded_bytes_exceeded, _} = reason} ->
      Syntax.fail(reason)

    {:pdf_error, _reason} ->
      {objects, xref_offsets, cursor}
  end

  defp parse_object_tail(
         pdf,
         size,
         dictionary,
         <<"stream", rest::binary>>,
         objects,
         offset_index,
         limits
       )
       when is_map(dictionary) and not is_struct(dictionary) do
    stream_rest = strip_stream_separator(rest)
    stream_start = size - byte_size(stream_rest)
    declared_len = resolve_stream_length(dictionary["Length"], pdf, size, objects, offset_index)

    {data, after_endstream_pos} =
      read_repaired_stream(pdf, size, stream_start, declared_len, limits.max_stream_size)

    next_cursor = skip_optional_endobj(pdf, size, after_endstream_pos)
    {Stream.new(data, dictionary: Map.delete(dictionary, "Length")), next_cursor}
  end

  defp parse_object_tail(_pdf, size, value, after_value, _objects, _offset_index, _limits) do
    next_cursor =
      case after_value do
        <<"endobj", tail::binary>> ->
          if Syntax.delimiter_or_eof?(tail),
            do: size - byte_size(tail),
            else: size - byte_size(after_value)

        _ ->
          size - byte_size(after_value)
      end

    {value, next_cursor}
  end

  defp strip_stream_separator(<<"\r\n", rest::binary>>), do: rest
  defp strip_stream_separator(<<"\n", rest::binary>>), do: rest
  defp strip_stream_separator(<<"\r", rest::binary>>), do: rest
  defp strip_stream_separator(_), do: Syntax.fail(:invalid_stream_separator)

  defp resolve_stream_length(n, _pdf, _size, _objects, _offset_index)
       when is_integer(n) and n >= 0,
       do: {:ok, n}

  defp resolve_stream_length(
         %Reference{object_id: id, generation: generation},
         pdf,
         size,
         objects,
         offset_index
       ) do
    case objects[id] do
      %Object{generation: ^generation, value: n} when is_integer(n) and n >= 0 ->
        {:ok, n}

      _ ->
        resolve_length_from_index(id, generation, pdf, size, offset_index)
    end
  end

  defp resolve_stream_length(_, _pdf, _size, _objects, _offset_index), do: :error

  defp resolve_length_from_index(id, generation, pdf, size, offset_index) do
    case offset_index[id] do
      {^generation, body_offset} ->
        slice = binary_part(pdf, body_offset, size - body_offset)

        case Syntax.value(slice, 4) do
          {n, _} when is_integer(n) and n >= 0 -> {:ok, n}
          _ -> :error
        end

      _ ->
        :error
    end
  catch
    {:pdf_error, _} -> :error
  end

  defp read_repaired_stream(pdf, size, stream_start, {:ok, length}, max_stream_size) do
    if length > max_stream_size do
      Syntax.fail({:max_stream_size_exceeded, max_stream_size})
    end

    case verify_declared_stream(pdf, size, stream_start, length) do
      {:ok, data, after_pos} ->
        {data, after_pos}

      :error ->
        scan_until_endstream(pdf, size, stream_start, max_stream_size)
    end
  end

  defp read_repaired_stream(pdf, size, stream_start, :error, max_stream_size) do
    scan_until_endstream(pdf, size, stream_start, max_stream_size)
  end

  defp verify_declared_stream(pdf, size, stream_start, length)
       when stream_start + length <= size do
    tail_pos = stream_start + length
    tail = binary_part(pdf, tail_pos, size - tail_pos)

    case Syntax.skip(tail) do
      <<"endstream", rest::binary>> ->
        if Syntax.delimiter_or_eof?(rest) do
          {:ok, binary_part(pdf, stream_start, length), size - byte_size(rest)}
        else
          :error
        end

      _ ->
        :error
    end
  end

  defp verify_declared_stream(_pdf, _size, _stream_start, _length), do: :error

  defp scan_until_endstream(pdf, size, stream_start, max_stream_size) do
    scope_len = size - stream_start

    case :binary.match(pdf, "endstream", scope: {stream_start, scope_len}) do
      {end_pos, 9} ->
        raw_len = trim_trailing_eol(pdf, stream_start, end_pos)

        if raw_len > max_stream_size do
          Syntax.fail({:max_stream_size_exceeded, max_stream_size})
        end

        {binary_part(pdf, stream_start, raw_len), end_pos + 9}

      :nomatch ->
        Syntax.fail(:truncated_pdf_stream)
    end
  end

  defp trim_trailing_eol(pdf, stream_start, end_pos) do
    raw_len = end_pos - stream_start

    cond do
      raw_len >= 2 and binary_part(pdf, end_pos - 2, 2) == "\r\n" -> raw_len - 2
      raw_len >= 1 and :binary.at(pdf, end_pos - 1) in [?\n, ?\r] -> raw_len - 1
      true -> raw_len
    end
  end

  defp skip_optional_endobj(pdf, size, pos) when pos < size do
    tail = binary_part(pdf, pos, size - pos)

    case Syntax.skip(tail) do
      <<"endobj", rest::binary>> ->
        if Syntax.delimiter_or_eof?(rest), do: size - byte_size(rest), else: pos

      _ ->
        pos
    end
  end

  defp skip_optional_endobj(_pdf, _size, pos), do: pos

  defp collect_trailers(pdf, objects, xref_offsets, limits) do
    size = byte_size(pdf)

    trailer_dicts =
      pdf
      |> :binary.matches("trailer")
      |> Enum.reduce([], fn {pos, 7}, acc ->
        case parse_trailer_at(pdf, pos, size, limits.max_depth) do
          {:ok, dict} -> [{pos, dict} | acc]
          :error -> acc
        end
      end)

    xref_stream_dicts =
      Enum.reduce(objects, [], fn {id, object}, acc ->
        case object.value do
          %Stream{dictionary: %{"Type" => {:name, "XRef"}} = dict} ->
            [{Map.get(xref_offsets, id, 0), dict} | acc]

          _ ->
            acc
        end
      end)

    (trailer_dicts ++ xref_stream_dicts)
    |> List.keysort(0)
    |> Enum.reduce(%{}, fn {_pos, dict}, acc -> Map.merge(acc, dict) end)
  end

  defp parse_trailer_at(pdf, pos, size, max_depth) do
    after_pos = pos + 7
    before_ok = pos == 0 or delimiter_at?(pdf, pos - 1)
    after_ok = after_pos < size and delimiter_at?(pdf, after_pos)

    if before_ok and after_ok do
      slice = binary_part(pdf, after_pos, size - after_pos)

      case Syntax.value(slice, max_depth) do
        {dict, _rest} when is_map(dict) and not is_struct(dict) -> {:ok, dict}
        _ -> :error
      end
    else
      :error
    end
  catch
    {:pdf_error, _} -> :error
  end

  defp maybe_decrypt(
         objects,
         %{"Encrypt" => %Reference{object_id: id, generation: gen}} = trailer,
         options
       ) do
    case objects[id] do
      %Object{generation: ^gen, value: dict} when is_map(dict) and not is_struct(dict) ->
        security = Decryption.authenticate(dict, trailer, Keyword.get(options, :password))
        decrypted = decrypt_all_objects(objects, security, id)
        {decrypted, security, id}

      _ ->
        Syntax.fail(:invalid_encryption_reference)
    end
  end

  defp maybe_decrypt(objects, %{"Encrypt" => dict} = trailer, options)
       when is_map(dict) and not is_struct(dict) do
    security = Decryption.authenticate(dict, trailer, Keyword.get(options, :password))
    decrypted = decrypt_all_objects(objects, security, nil)
    {decrypted, security, nil}
  end

  defp maybe_decrypt(objects, _trailer, _options), do: {objects, nil, nil}

  defp decrypt_all_objects(objects, security, encrypt_id) do
    Map.new(objects, fn {id, object} ->
      {id, decrypt_single_object(object, security, encrypt_id)}
    end)
  end

  defp decrypt_single_object(%{id: id} = object, _security, id), do: object

  defp decrypt_single_object(
         %{value: %Stream{dictionary: %{"Type" => {:name, "XRef"}}}} = object,
         _security,
         _encrypt_id
       ),
       do: object

  defp decrypt_single_object(object, security, _encrypt_id) do
    %{object | value: Decryption.decrypt(object.value, security, object.id, object.generation)}
  end

  defp unpack_object_streams(objects, xref_offsets, limits) do
    objstms =
      objects
      |> Enum.reduce([], fn {id, object}, acc ->
        case object.value do
          %Stream{dictionary: %{"Type" => {:name, "ObjStm"}, "N" => n, "First" => first}} =
              stream
          when is_integer(n) and n >= 0 and is_integer(first) and first >= 0 ->
            [{Map.get(xref_offsets, id, 0), stream} | acc]

          _ ->
            acc
        end
      end)
      |> List.keysort(0)

    {objects, compressed_count, _decoded_bytes} =
      Enum.reduce(objstms, {objects, 0, 0}, fn {stm_offset, stream}, {acc_objs, count, decoded} ->
        unpack_single_objstm(stream, stm_offset, xref_offsets, limits, acc_objs, count, decoded)
      end)

    {objects, compressed_count}
  end

  defp unpack_single_objstm(stream, stm_offset, xref_offsets, limits, objects, count, decoded) do
    %{dictionary: %{"N" => n, "First" => first}} = stream

    if n > limits.max_objects do
      Syntax.fail({:max_objects_exceeded, limits.max_objects})
    end

    bytes = Filters.decode!(stream, limits.max_stream_size)
    next_decoded = decoded + byte_size(bytes)

    if next_decoded > limits.max_total_decoded_bytes do
      Syntax.fail({:max_total_decoded_bytes_exceeded, limits.max_total_decoded_bytes})
    end

    if first > byte_size(bytes) do
      Syntax.fail(:invalid_object_stream_header)
    end

    {headers, _rest} = parse_objstm_headers(binary_part(bytes, 0, first), n, [])
    body = binary_part(bytes, first, byte_size(bytes) - first)
    next_offsets = Enum.map(Enum.drop(headers, 1), &elem(&1, 1)) ++ [byte_size(body)]

    {objects, added} =
      headers
      |> Enum.zip(next_offsets)
      |> Enum.reduce({objects, 0}, fn {{id, offset}, next_offset}, {acc_objs, added} ->
        if Map.get(xref_offsets, id, -1) > stm_offset do
          {acc_objs, added}
        else
          value = parse_objstm_value(body, offset, next_offset, limits.max_depth)
          {Map.put(acc_objs, id, %Object{id: id, generation: 0, value: value}), added + 1}
        end
      end)

    {objects, count + added, next_decoded}
  catch
    {:pdf_error, {:max_objects_exceeded, _} = reason} ->
      Syntax.fail(reason)

    {:pdf_error, {:max_stream_size_exceeded, _} = reason} ->
      Syntax.fail(reason)

    {:pdf_error, {:max_total_decoded_bytes_exceeded, _} = reason} ->
      Syntax.fail(reason)

    {:pdf_error, _reason} ->
      {objects, count, decoded}
  end

  defp parse_objstm_headers(rest, 0, acc), do: {Enum.reverse(acc), rest}

  defp parse_objstm_headers(source, count, acc) do
    {id, rest} = Syntax.integer(source)
    {offset, rest} = Syntax.integer(rest)
    if id <= 0, do: Syntax.fail(:invalid_object_stream_header)
    parse_objstm_headers(rest, count - 1, [{id, offset} | acc])
  end

  defp parse_objstm_value(body, offset, next_offset, depth) do
    unless offset >= 0 and offset < next_offset and next_offset <= byte_size(body) do
      Syntax.fail(:invalid_object_stream_offset)
    end

    {value, _rest} = Syntax.value(binary_part(body, offset, next_offset - offset), depth)
    value
  end

  defp finalize_trailer(trailer, objects, encrypt_id) do
    max_id = objects |> Map.keys() |> Enum.max(fn -> 0 end)
    root = recover_root(trailer["Root"], objects)
    info = recover_info(trailer["Info"], objects, encrypt_id)

    trailer
    |> Map.put("Root", root)
    |> Map.put("Size", max_id + 1)
    |> put_or_delete("Info", info)
  end

  defp recover_root(%Reference{object_id: id, generation: gen} = ref, objects) do
    case objects[id] do
      %Object{generation: ^gen, value: %{"Type" => {:name, "Catalog"}}} -> ref
      _ -> scan_catalog_reference(objects)
    end
  end

  defp recover_root(_other, objects), do: scan_catalog_reference(objects)

  defp scan_catalog_reference(objects) do
    objects
    |> Map.to_list()
    |> List.keysort(0)
    |> Enum.find_value(fn
      {id, %Object{generation: gen, value: %{"Type" => {:name, "Catalog"}}}} ->
        Reference.new(id, gen)

      _ ->
        nil
    end)
    |> case do
      %Reference{} = ref -> ref
      nil -> Syntax.fail(:pdf_catalog_not_found)
    end
  end

  defp recover_info(%Reference{object_id: id, generation: gen} = ref, objects, _encrypt_id) do
    case objects[id] do
      %Object{generation: ^gen, value: val} when is_map(val) and not is_struct(val) -> ref
      _ -> scan_info_reference(objects, nil)
    end
  end

  defp recover_info(_other, objects, encrypt_id), do: scan_info_reference(objects, encrypt_id)

  defp scan_info_reference(objects, encrypt_id) do
    objects
    |> Map.to_list()
    |> List.keysort(0)
    |> Enum.find_value(fn
      {id, %Object{generation: gen, value: val}}
      when id != encrypt_id and is_map(val) and not is_struct(val) ->
        if info_dictionary?(val), do: Reference.new(id, gen), else: nil

      _ ->
        nil
    end)
  end

  defp info_dictionary?(map) do
    not Map.has_key?(map, "Type") and
      not Map.has_key?(map, "Subtype") and
      Enum.any?(@info_keys, &Map.has_key?(map, &1))
  end

  defp put_or_delete(map, key, nil), do: Map.delete(map, key)
  defp put_or_delete(map, key, value), do: Map.put(map, key, value)

  defp encryption_summary(nil), do: nil

  defp encryption_summary(security) do
    Map.take(security, [:revision, :permissions, :encrypt_metadata, :authentication])
  end
end
