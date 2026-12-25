defmodule PaperForge.PDF.StreamWriter do
  @moduledoc """
  Constant-memory streaming PDF writer for high-page-count documents (10,000+ pages).

  Unlike `PaperForge.Writer`, which serializes an in-memory `%PaperForge.Document{}`
  object graph, `PaperForge.PDF.StreamWriter` consumes any lazy `Enumerable` of
  `%PaperForge.Page{}` structs (such as a `Stream`) and writes each page's content
  stream and page dictionary directly to disk as it is produced.

  Only integer byte offsets and page object IDs are retained in memory, allowing
  the BEAM garbage collector to reclaim each `%PaperForge.Page{}` and its compiled
  content stream immediately after it is flushed.

  ## Example

      pages =
        Stream.map(1..10_000, fn i ->
          PaperForge.Page.new(size: :a4, origin: :top_left)
          |> PaperForge.Page.text("Statement Page \#{i}", x: 72, y: 72, size: 12)
        end)

      {:ok, %{pages: 10_000, bytes: _bytes}} =
        PaperForge.PDF.StreamWriter.stream_to_file(pages, "statement.pdf")
  """

  alias PaperForge.{
    Font,
    Metadata,
    Page,
    PageCompiler,
    Reference,
    Serializer
  }

  alias PaperForge.Fonts.Builtin

  @type stream_stats :: %{
          pages: non_neg_integer(),
          bytes: non_neg_integer()
        }

  @allowed_options [:compress, :compression_level, :pdf_version, :metadata]
  @supported_versions ["1.4", "1.5", "1.6", "1.7", "2.0"]
  @xref_chunk_size 4_096
  @file_buffer_bytes 65_536
  @zero_pads {"", "0", "00", "000", "0000", "00000", "000000", "0000000", "00000000", "000000000"}

  @doc """
  Streams an `Enumerable` of `%PaperForge.Page{}` structs directly to `path`.

  Writes atomically to a temporary file opened in `[:write, :binary, :raw]` mode
  and renames it into place only after the cross-reference table and trailer are
  flushed.

  ## Options

  - `:compress` — enable Flate compression for page content streams (default `true`).
  - `:compression_level` — zlib compression level `0..9` (default `6`).
  - `:pdf_version` — PDF header version (`"1.4"`..`"2.0"`, default `"1.7"`).
  - `:metadata` — optional `%PaperForge.Metadata{}` or keyword list for the `/Info` dictionary.
  """
  @spec stream_to_file(Enumerable.t(), Path.t(), keyword()) ::
          {:ok, stream_stats()} | {:error, term()}
  def stream_to_file(pages_enumerable, path, options \\ [])

  def stream_to_file(pages_enumerable, path, options)
      when is_binary(path) and byte_size(path) > 0 and is_list(options) do
    with :ok <- validate_enumerable(pages_enumerable),
         {:ok, config} <- validate_options(options) do
      temp_path = temporary_path(path)
      write_atomic_file(pages_enumerable, path, temp_path, config)
    end
  end

  def stream_to_file(_pages_enumerable, path, options) when not is_binary(path) or path == "" do
    if is_list(options),
      do: {:error, {:invalid_path, path}},
      else: {:error, {:invalid_options, options}}
  end

  def stream_to_file(_pages_enumerable, _path, options) do
    {:error, {:invalid_options, options}}
  end

  @doc """
  Streams an `Enumerable` of `%PaperForge.Page{}` structs into a PDF binary.

  Accepts the same options as `stream_to_file/3`.
  """
  @spec stream_to_binary(Enumerable.t(), keyword()) :: {:ok, binary()} | {:error, term()}
  def stream_to_binary(pages_enumerable, options \\ [])

  def stream_to_binary(pages_enumerable, options) when is_list(options) do
    with :ok <- validate_enumerable(pages_enumerable),
         {:ok, config} <- validate_options(options),
         {:ok, state} <- run_stream(pages_enumerable, {:iodata, []}, config) do
      {:iodata, rev_chunks} = state.sink
      {:ok, rev_chunks |> Enum.reverse() |> IO.iodata_to_binary()}
    end
  end

  def stream_to_binary(_pages_enumerable, options) do
    {:error, {:invalid_options, options}}
  end

  # --- Option & Input Validation ---

  defp validate_enumerable(enum) do
    if Enumerable.impl_for(enum) != nil do
      :ok
    else
      {:error, :invalid_pages_enumerable}
    end
  end

  defp validate_options(options) do
    if Keyword.keyword?(options) do
      case Enum.reject(Keyword.keys(options), &(&1 in @allowed_options)) do
        [] -> build_config(options)
        unknown -> {:error, {:unknown_options, unknown}}
      end
    else
      {:error, {:invalid_options, options}}
    end
  end

  defp build_config(options) do
    compress = Keyword.get(options, :compress, true)
    compression_level = Keyword.get(options, :compression_level, 6)
    pdf_version = Keyword.get(options, :pdf_version, "1.7")
    metadata = Keyword.get(options, :metadata)

    with :ok <- validate_boolean(compress, :compress),
         :ok <- validate_compression_level(compression_level),
         :ok <- validate_pdf_version(pdf_version),
         {:ok, info_dict} <- resolve_metadata(metadata) do
      {:ok,
       %{
         compress: compress,
         compression_level: compression_level,
         pdf_version: pdf_version,
         info_dict: info_dict
       }}
    end
  end

  defp validate_boolean(val, _key) when is_boolean(val), do: :ok
  defp validate_boolean(val, key), do: {:error, {:invalid_option, key, val}}

  defp validate_compression_level(level) when is_integer(level) and level in 0..9, do: :ok

  defp validate_compression_level(level),
    do: {:error, {:invalid_option, :compression_level, level}}

  defp validate_pdf_version(version) when version in @supported_versions, do: :ok
  defp validate_pdf_version(version), do: {:error, {:invalid_option, :pdf_version, version}}

  defp resolve_metadata(nil), do: {:ok, nil}

  defp resolve_metadata(%Metadata{} = meta) do
    dict = Metadata.to_dictionary(meta)
    {:ok, if(map_size(dict) == 0, do: nil, else: dict)}
  end

  defp resolve_metadata(opts) when is_list(opts) do
    meta = Metadata.new(opts)
    resolve_metadata(meta)
  rescue
    e in ArgumentError -> {:error, {:invalid_metadata, Exception.message(e)}}
  end

  defp resolve_metadata(other), do: {:error, {:invalid_option, :metadata, other}}

  # --- Atomic Raw File Writing ---

  defp temporary_path(path) do
    path <> ".paperforge-stream-" <> Integer.to_string(System.unique_integer([:positive]))
  end

  defp write_atomic_file(pages_enumerable, path, temp_path, config) do
    result =
      case File.open(temp_path, [:write, :binary, :raw]) do
        {:ok, io} ->
          try do
            run_stream(pages_enumerable, {:file, io, [], 0}, config)
          after
            File.close(io)
          end

        {:error, reason} ->
          {:error, reason}
      end

    case result do
      {:ok, state} ->
        case File.rename(temp_path, path) do
          :ok -> {:ok, %{pages: state.page_count, bytes: state.offset}}
          {:error, reason} -> cleanup_error(temp_path, reason)
        end

      {:error, reason} ->
        cleanup_error(temp_path, reason)
    end
  rescue
    exception ->
      File.rm(temp_path)
      reraise exception, __STACKTRACE__
  end

  defp cleanup_error(path, reason) do
    File.rm(path)
    {:error, reason}
  end

  # --- Core Streaming Engine ---

  defp run_stream(pages_enumerable, sink, config) do
    zstream = open_zlib(config)

    try do
      do_run_stream(pages_enumerable, sink, config, zstream)
    after
      close_zlib(zstream)
    end
  end

  defp do_run_stream(pages_enumerable, sink, config, zstream) do
    header = pdf_header(config.pdf_version)

    initial_state = %{
      sink: sink,
      offset: 0,
      # Reserve object IDs 1 (Catalog) and 2 (Pages)
      next_object_id: 3,
      fonts: %{},
      offsets: [],
      page_ids: [],
      page_count: 0,
      media_box_cache: nil,
      zstream: zstream,
      config: config
    }

    with {:ok, state} <- write_raw(initial_state, header),
         {:ok, state} <- stream_pages(pages_enumerable, state) do
      finalize_pdf(state)
    end
  end

  defp open_zlib(%{compress: true, compression_level: level}) do
    z = :zlib.open()
    :ok = :zlib.deflateInit(z, level)
    z
  end

  defp open_zlib(_config), do: nil

  defp close_zlib(nil), do: :ok
  defp close_zlib(z), do: :zlib.close(z)

  defp pdf_header(version) do
    ["%PDF-", version, "\n", "%\xE2\xE3\xCF\xD3\n"]
  end

  defp stream_pages(pages_enumerable, state) do
    Enum.reduce_while(pages_enumerable, {:ok, state}, fn
      %Page{} = page, {:ok, acc_state} ->
        case write_page(page, acc_state) do
          {:ok, next_state} -> {:cont, {:ok, next_state}}
          {:error, reason} -> {:halt, {:error, reason}}
        end

      other, _acc ->
        {:halt, {:error, {:invalid_page, other}}}
    end)
  end

  defp write_page(%Page{} = page, state) do
    with {:ok, local_fonts, state} <- resolve_page_fonts(page, state),
         {:ok, content} <- compile_page_content(page) do
      content_id = state.next_object_id
      page_id = content_id + 1
      content_obj = encode_content_stream_object(content_id, content, state.zstream)

      {media_box, media_box_cache} =
        resolve_media_box(page.width, page.height, state.media_box_cache)

      page_obj = encode_page_object(page_id, content_id, media_box, local_fonts, state.fonts)

      content_offset = state.offset
      content_len = IO.iodata_length(content_obj)
      page_offset = content_offset + content_len
      total_len = content_len + IO.iodata_length(page_obj)

      case write_sink(state.sink, [content_obj, page_obj], total_len) do
        {:ok, updated_sink} ->
          {:ok,
           %{
             state
             | sink: updated_sink,
               offset: content_offset + total_len,
               next_object_id: page_id + 1,
               offsets: [{page_id, page_offset}, {content_id, content_offset} | state.offsets],
               page_ids: [page_id | state.page_ids],
               page_count: state.page_count + 1,
               media_box_cache: media_box_cache
           }}

        {:error, reason} ->
          {:error, reason}
      end
    end
  end

  defp resolve_page_fonts(%Page{operations: []}, state), do: {:ok, [], state}

  defp resolve_page_fonts(%Page{operations: [{op, _text, opts}]}, state)
       when op in [:text, :text_box] do
    font_key = Keyword.get(opts, :font, :helvetica)

    if Map.has_key?(state.fonts, font_key) do
      {:ok, [{font_key, "F1"}], state}
    else
      with {:ok, definition} <- fetch_builtin_font(font_key),
           {:ok, next_state} <- write_builtin_font_state(font_key, definition, state) do
        {:ok, [{font_key, "F1"}], next_state}
      end
    end
  end

  defp resolve_page_fonts(%Page{operations: operations}, state) do
    with {:ok, local_fonts} <- collect_page_fonts(operations, state.fonts),
         {:ok, next_state} <- ensure_fonts_written(local_fonts, state) do
      {:ok, local_fonts, next_state}
    end
  end

  defp collect_page_fonts(operations, registered_fonts) do
    operations
    |> Enum.reverse()
    |> Enum.reduce_while({:ok, {[], %{}}}, fn
      {op, _text, opts}, {:ok, {ordered, seen}} when op in [:text, :text_box] ->
        font_key = Keyword.get(opts, :font, :helvetica)
        add_local_font(font_key, ordered, seen, registered_fonts)

      _other, acc ->
        {:cont, acc}
    end)
    |> case do
      {:ok, {ordered, _seen}} -> {:ok, Enum.reverse(ordered)}
      {:error, reason} -> {:error, reason}
    end
  end

  defp add_local_font(font_key, ordered, seen, registered_fonts) do
    if Map.has_key?(seen, font_key) do
      {:cont, {:ok, {ordered, seen}}}
    else
      add_unseen_local_font(font_key, ordered, seen, registered_fonts)
    end
  end

  defp add_unseen_local_font(font_key, ordered, seen, registered_fonts) do
    if Map.has_key?(registered_fonts, font_key) do
      res_name = "F#{map_size(seen) + 1}"
      {:cont, {:ok, {[{font_key, res_name} | ordered], Map.put(seen, font_key, res_name)}}}
    else
      case fetch_builtin_font(font_key) do
        {:ok, definition} ->
          res_name = "F#{map_size(seen) + 1}"

          {:cont,
           {:ok,
            {[{font_key, res_name, definition} | ordered], Map.put(seen, font_key, res_name)}}}

        {:error, reason} ->
          {:halt, {:error, reason}}
      end
    end
  end

  defp fetch_builtin_font(font_key) do
    case Builtin.fetch(font_key) do
      {:ok, definition} -> {:ok, definition}
      :error -> {:error, {:unsupported_font, font_key}}
    end
  end

  defp ensure_fonts_written(local_fonts, state) do
    Enum.reduce_while(local_fonts, {:ok, state}, fn
      {_font_key, _res_name}, {:ok, acc_state} ->
        {:cont, {:ok, acc_state}}

      {font_key, _res_name, definition}, {:ok, acc_state} ->
        ensure_single_font_written(font_key, definition, acc_state)
    end)
  end

  defp ensure_single_font_written(font_key, definition, acc_state) do
    if Map.has_key?(acc_state.fonts, font_key) do
      {:cont, {:ok, acc_state}}
    else
      case write_builtin_font_state(font_key, definition, acc_state) do
        {:ok, next_state} -> {:cont, {:ok, next_state}}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end
  end

  defp write_builtin_font_state(font_key, definition, acc_state) do
    font_dict = Font.definition_to_dictionary(definition)

    case write_next_object(font_dict, acc_state) do
      {:ok, font_id, next_state} ->
        {:ok, %{next_state | fonts: Map.put(next_state.fonts, font_key, font_id)}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp resolve_media_box(width, height, {width, height, encoded} = cache) do
    {encoded, cache}
  end

  defp resolve_media_box(width, height, _cache) do
    encoded =
      IO.iodata_to_binary([
        "[0 0 ",
        Serializer.encode(width),
        " ",
        Serializer.encode(height),
        "]"
      ])

    {encoded, {width, height, encoded}}
  end

  defp encode_page_object(page_id, content_id, media_box, local_fonts, registered_fonts) do
    [
      Integer.to_string(page_id),
      " 0 obj\n<<\n/Contents ",
      Integer.to_string(content_id),
      " 0 R\n/MediaBox ",
      media_box,
      "\n/Parent 2 0 R\n/Resources ",
      encode_page_resources(local_fonts, registered_fonts),
      "\n/Type /Page\n>>\nendobj\n"
    ]
  end

  defp encode_page_resources([], _registered_fonts), do: "<<\n\n>>"

  defp encode_page_resources([{font_key, res_name}], registered_fonts) do
    font_id = Map.fetch!(registered_fonts, font_key)
    ["<<\n/Font <<\n/", res_name, " ", Integer.to_string(font_id), " 0 R\n>>\n>>"]
  end

  defp encode_page_resources([{font_key, res_name, _def}], registered_fonts) do
    font_id = Map.fetch!(registered_fonts, font_key)
    ["<<\n/Font <<\n/", res_name, " ", Integer.to_string(font_id), " 0 R\n>>\n>>"]
  end

  defp encode_page_resources(local_fonts, registered_fonts) do
    font_entries =
      Enum.map(local_fonts, fn
        {font_key, res_name} -> {res_name, Map.fetch!(registered_fonts, font_key)}
        {font_key, res_name, _def} -> {res_name, Map.fetch!(registered_fonts, font_key)}
      end)

    sorted_fonts = :lists.keysort(1, font_entries)

    ["<<\n/Font <<\n", encode_font_entries(sorted_fonts), "\n>>\n>>"]
  end

  defp encode_font_entries([{res_name, font_id}]) do
    ["/", res_name, " ", Integer.to_string(font_id), " 0 R"]
  end

  defp encode_font_entries([{res_name, font_id} | rest]) do
    ["/", res_name, " ", Integer.to_string(font_id), " 0 R\n" | encode_font_entries(rest)]
  end

  defp compile_page_content(%Page{} = page) do
    {:ok, PageCompiler.compile_content(page)}
  rescue
    e in ArgumentError -> {:error, {:page_compile_error, Exception.message(e)}}
  end

  defp encode_content_stream_object(object_id, content, nil) do
    [
      Integer.to_string(object_id),
      " 0 obj\n<<\n/Length ",
      Integer.to_string(byte_size(content)),
      "\n>>\nstream\n",
      content,
      "\nendstream\nendobj\n"
    ]
  end

  defp encode_content_stream_object(object_id, content, zstream) do
    compressed = :zlib.deflate(zstream, content, :finish)
    :ok = :zlib.deflateReset(zstream)

    [
      Integer.to_string(object_id),
      " 0 obj\n<<\n/Filter /FlateDecode\n/Length ",
      Integer.to_string(IO.iodata_length(compressed)),
      "\n>>\nstream\n",
      compressed,
      "\nendstream\nendobj\n"
    ]
  end

  # --- Finalization (Pages, Catalog, Info, XRef, Trailer) ---

  defp finalize_pdf(state) do
    pages_obj = [
      "2 0 obj\n<<\n/Count ",
      Integer.to_string(state.page_count),
      "\n/Kids ",
      encode_kids_array(state.page_ids),
      "\n/Type /Pages\n>>\nendobj\n"
    ]

    catalog_obj = "1 0 obj\n<<\n/Pages 2 0 R\n/Type /Catalog\n>>\nendobj\n"

    with {:ok, state} <- write_raw_object(2, pages_obj, state),
         {:ok, state} <- write_raw_object(1, catalog_obj, state),
         {:ok, info_id, state} <- maybe_write_info(state),
         xref_offset = state.offset,
         max_object_id = state.next_object_id - 1,
         {:ok, state} <- write_xref(state, max_object_id),
         {:ok, state} <- write_trailer(state, max_object_id + 1, xref_offset, info_id) do
      flush_state_sink(state)
    end
  end

  defp encode_kids_array([]), do: "[]"

  defp encode_kids_array([last_id | rest]) do
    ["[", build_kids_rest(rest, [Integer.to_string(last_id), " 0 R"]), "]"]
  end

  defp build_kids_rest([], acc), do: acc

  defp build_kids_rest([id | rest], acc) do
    build_kids_rest(rest, [Integer.to_string(id), " 0 R " | acc])
  end

  defp write_raw_object(object_id, encoded, state) do
    object_offset = state.offset

    case write_raw(state, encoded) do
      {:ok, updated_state} ->
        {:ok, %{updated_state | offsets: [{object_id, object_offset} | updated_state.offsets]}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp maybe_write_info(%{config: %{info_dict: nil}} = state), do: {:ok, nil, state}

  defp maybe_write_info(%{config: %{info_dict: info_dict}} = state) do
    write_next_object(info_dict, state)
  end

  defp write_xref(state, max_object_id) do
    header = [
      "xref\n0 ",
      Integer.to_string(max_object_id + 1),
      "\n0000000000 65535 f \n"
    ]

    sorted_offsets = :lists.keysort(1, state.offsets)

    with {:ok, state} <- write_raw(state, header) do
      sorted_offsets
      |> Enum.chunk_every(@xref_chunk_size)
      |> Enum.reduce_while({:ok, state}, &write_xref_chunk/2)
    end
  end

  defp write_xref_chunk(chunk, {:ok, acc_state}) do
    entries = Enum.map(chunk, fn {_id, offset} -> [pad_offset(offset), " 00000 n \n"] end)

    case write_raw(acc_state, entries) do
      {:ok, next_state} -> {:cont, {:ok, next_state}}
      {:error, reason} -> {:halt, {:error, reason}}
    end
  end

  defp write_trailer(state, size, xref_offset, info_id) do
    trailer_dict =
      %{
        "Size" => size,
        "Root" => Reference.new(1)
      }
      |> maybe_put_info_ref(info_id)

    trailer = [
      "trailer\n",
      Serializer.encode(trailer_dict),
      "\nstartxref\n",
      Integer.to_string(xref_offset),
      "\n%%EOF\n"
    ]

    write_raw(state, trailer)
  end

  defp maybe_put_info_ref(dict, nil), do: dict
  defp maybe_put_info_ref(dict, info_id), do: Map.put(dict, "Info", Reference.new(info_id))

  # --- Low-Level Object & Sink Helpers ---

  defp write_next_object(value, state) do
    object_id = state.next_object_id
    next_state = %{state | next_object_id: object_id + 1}

    case write_object(object_id, value, next_state) do
      {:ok, updated_state} -> {:ok, object_id, updated_state}
      {:error, reason} -> {:error, reason}
    end
  end

  defp write_object(object_id, value, state) do
    object_offset = state.offset
    encoded = encode_object(object_id, value)

    case write_raw(state, encoded) do
      {:ok, updated_state} ->
        {:ok, %{updated_state | offsets: [{object_id, object_offset} | updated_state.offsets]}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp encode_object(object_id, value) do
    [
      Integer.to_string(object_id),
      " 0 obj\n",
      Serializer.encode(value),
      "\nendobj\n"
    ]
  end

  defp write_raw(state, iodata) do
    byte_len = IO.iodata_length(iodata)

    case write_sink(state.sink, iodata, byte_len) do
      {:ok, updated_sink} ->
        {:ok, %{state | sink: updated_sink, offset: state.offset + byte_len}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp write_sink({:file, io, buf, buf_size}, iodata, byte_len) do
    next_buf = [iodata | buf]
    next_size = buf_size + byte_len

    if next_size >= @file_buffer_bytes do
      case :file.write(io, Enum.reverse(next_buf)) do
        :ok -> {:ok, {:file, io, [], 0}}
        {:error, reason} -> {:error, reason}
      end
    else
      {:ok, {:file, io, next_buf, next_size}}
    end
  end

  defp write_sink({:iodata, acc}, iodata, _byte_len) do
    {:ok, {:iodata, [iodata | acc]}}
  end

  defp flush_state_sink(%{sink: {:file, _io, [], 0}} = state), do: {:ok, state}

  defp flush_state_sink(%{sink: {:file, io, buf, _buf_size}} = state) do
    case :file.write(io, Enum.reverse(buf)) do
      :ok -> {:ok, %{state | sink: {:file, io, [], 0}}}
      {:error, reason} -> {:error, reason}
    end
  end

  defp flush_state_sink(state), do: {:ok, state}

  defp pad_offset(offset) when is_integer(offset) and offset >= 0 do
    str = Integer.to_string(offset)
    pad = 10 - byte_size(str)
    if pad > 0, do: [elem(@zero_pads, pad), str], else: str
  end
end
