defmodule PaperForge.PDF.TextExtractor do
  @moduledoc false
  import Bitwise
  alias PaperForge.PDF.{Filters, Graph, Syntax}
  alias PaperForge.Stream

  @white [0, 9, 10, 12, 13, 32]
  @delimiters @white ++ [?(, ?), ?<, ?>, ?[, ?], ?/, ?%]
  @before_bt_delimiters @white ++ [?), ?>, ?]]
  @parallel_page_threshold 16

  # WinAnsi 128..159 -> Unicode codepoints (ISO 32000-1 Annex D / Windows-1252).
  @winansi_special %{
    128 => 8364,
    130 => 8218,
    131 => 402,
    132 => 8222,
    133 => 8230,
    134 => 8224,
    135 => 8225,
    136 => 710,
    137 => 8240,
    138 => 352,
    139 => 8249,
    140 => 338,
    142 => 381,
    145 => 8216,
    146 => 8217,
    147 => 8220,
    148 => 8221,
    149 => 8226,
    150 => 8211,
    151 => 8212,
    152 => 732,
    153 => 8482,
    154 => 353,
    155 => 8250,
    156 => 339,
    158 => 382,
    159 => 376
  }

  @identity {1.0, 0.0, 0.0, 1.0, 0.0, 0.0}

  defdelegate extract_text(document, options \\ []), to: __MODULE__, as: :extract

  @doc """
  Extracts text (and optional positioned spans) from a parsed PDF `document`.

  ## Options

    * `:pages` — `:all` (default), a `Range`, or a list of 1-based page numbers
    * `:format` — `:pages` (default, returns list of page maps) or `:text` (joined binary)
    * `:layout` — `false` (default) or `true` to include positioned `:spans`
    * `:concurrency` — maximum parallel page-chunk workers; defaults to `1` (sequential,
      safe inside Oban or Phoenix LiveView workers without saturating BEAM schedulers).
      Pass `concurrency: :auto` to scale across `System.schedulers_online()` or a positive
      integer `N > 1` for explicit parallel extraction on documents with 16+ pages.
  """
  def extract(document, options \\ []) do
    pages = Graph.pages!(document)
    selected = select_pages(pages, Keyword.get(options, :pages, :all))
    layout? = Keyword.get(options, :layout, false)
    concurrency = validate_concurrency!(options)

    unless is_boolean(layout?) do
      raise ArgumentError, "invalid layout option: #{inspect(layout?)}"
    end

    patterns = compile_stream_patterns()
    extracted = extract_selected_pages(document, selected, layout?, concurrency, patterns)

    case Keyword.get(options, :format, :pages) do
      :pages -> extracted
      :text -> Enum.map_join(extracted, "\n\n", & &1.text)
      other -> raise ArgumentError, "invalid text extraction format: #{inspect(other)}"
    end
  end

  @doc """
  Extracts reconstructed tables from a parsed PDF `document`.

  ## Options

    * `:pages` — `:all` (default), a `Range`, or a list of 1-based page numbers
    * `:row_tolerance` — vertical clustering tolerance in points (default `3.0`)
    * `:min_rows` — minimum rows to qualify as a table (default `2`)
    * `:min_columns` — minimum columns per row (default `2`)
    * `:column_gap` — minimum horizontal gap between columns in points (default `8.0`)
    * `:concurrency` — defaults to `1` (sequential); pass `concurrency: :auto` or a positive
      integer `N > 1` to opt into parallel page-chunk extraction on documents with 16+ pages.
  """
  def extract_tables(document, options \\ []) when is_list(options) do
    row_tolerance = validate_non_neg_number!(options, :row_tolerance, 3.0)
    min_rows = validate_pos_integer!(options, :min_rows, 2)
    min_columns = validate_pos_integer!(options, :min_columns, 2)
    column_gap = validate_non_neg_number!(options, :column_gap, 8.0)
    concurrency = validate_concurrency!(options)

    pages = Graph.pages!(document)
    selected = select_pages(pages, Keyword.get(options, :pages, :all))
    patterns = compile_stream_patterns()

    table_opts = %{
      row_tolerance: row_tolerance,
      min_rows: min_rows,
      min_columns: min_columns,
      column_gap: column_gap
    }

    extract_selected_tables(document, selected, table_opts, concurrency, patterns)
  end

  defp validate_concurrency!(options) do
    case Keyword.get(options, :concurrency, 1) do
      :auto -> System.schedulers_online()
      n when is_integer(n) and n > 0 -> n
      other -> raise ArgumentError, "invalid concurrency option: #{inspect(other)}"
    end
  end

  defp compile_stream_patterns do
    %{
      bt: :binary.compile_pattern("BT"),
      skip_no_layout: :binary.compile_pattern(["Tf", "TL", "Do", "(", "<", "%"]),
      skip_no_layout_no_xobj: :binary.compile_pattern(["Tf", "TL", "(", "<", "%"]),
      skip_layout: :binary.compile_pattern(["cm", "Tf", "TL", "Do", "(", "<", "%"]),
      skip_layout_no_xobj: :binary.compile_pattern(["cm", "Tf", "TL", "(", "<", "%"])
    }
  end

  defp extract_selected_pages(document, selected, layout?, concurrency, patterns) do
    page_count = length(selected)

    if page_count >= @parallel_page_threshold and concurrency > 1 do
      initial_cache = warm_font_cache(document, selected)
      chunk_size = max(div(page_count + concurrency - 1, concurrency), 1)

      selected
      |> Enum.chunk_every(chunk_size)
      |> run_parallel_chunks(concurrency, fn chunk ->
        extract_page_chunk(document, chunk, initial_cache, layout?, patterns)
      end)
    else
      extract_page_chunk(document, selected, %{}, layout?, patterns)
    end
  end

  defp extract_page_chunk(document, chunk, initial_cache, layout?, patterns) do
    {rev_extracted, _font_cache} =
      Enum.reduce(chunk, {[], initial_cache}, fn {page, number}, {acc, font_cache} ->
        {text, spans, next_cache} = extract_page(document, page, font_cache, layout?, patterns)

        entry =
          if layout? do
            %{page: number, text: text, spans: sort_spans(spans)}
          else
            %{page: number, text: text}
          end

        {[entry | acc], next_cache}
      end)

    Enum.reverse(rev_extracted)
  end

  defp extract_selected_tables(document, selected, table_opts, concurrency, patterns) do
    page_count = length(selected)

    if page_count >= @parallel_page_threshold and concurrency > 1 do
      initial_cache = warm_font_cache(document, selected)
      chunk_size = max(div(page_count + concurrency - 1, concurrency), 1)

      selected
      |> Enum.chunk_every(chunk_size)
      |> run_parallel_chunks(concurrency, fn chunk ->
        extract_table_chunk(document, chunk, initial_cache, table_opts, patterns)
      end)
    else
      extract_table_chunk(document, selected, %{}, table_opts, patterns)
    end
  end

  defp extract_table_chunk(document, chunk, initial_cache, table_opts, patterns) do
    {rev_tables, _font_cache} =
      Enum.reduce(chunk, {[], initial_cache}, fn {page, number}, {acc, font_cache} ->
        {_text, spans, next_cache} = extract_page(document, page, font_cache, true, patterns)
        page_tables = build_page_tables(spans, number, table_opts)
        {Enum.reverse(page_tables, acc), next_cache}
      end)

    Enum.reverse(rev_tables)
  end

  defp build_page_tables(spans, number, %{
         row_tolerance: row_tolerance,
         min_rows: min_rows,
         min_columns: min_columns,
         column_gap: column_gap
       }) do
    spans
    |> Enum.reject(&(String.trim(&1.text) == ""))
    |> sort_spans()
    |> cluster_rows(row_tolerance)
    |> Enum.map(&split_row_columns(&1, column_gap))
    |> detect_table_regions(min_rows, min_columns)
    |> Enum.map(fn region ->
      %{page: number, rows: align_table_region(region, column_gap)}
    end)
  end

  defp warm_font_cache(_document, []), do: %{}

  defp warm_font_cache(document, [{first_page, _} | _]) do
    resources = Graph.resolve!(document, first_page.dictionary["Resources"])
    {_fonts, font_cache} = page_fonts(document, resources, %{})
    font_cache
  end

  defp run_parallel_chunks(chunks, concurrency, fun) do
    chunks
    |> Task.async_stream(
      fn chunk ->
        try do
          {:ok, fun.(chunk)}
        catch
          kind, reason -> {:error, kind, reason, __STACKTRACE__}
        end
      end,
      max_concurrency: concurrency,
      ordered: true,
      timeout: :infinity
    )
    |> Enum.flat_map(fn
      {:ok, {:ok, items}} -> items
      {:ok, {:error, kind, reason, stacktrace}} -> :erlang.raise(kind, reason, stacktrace)
      {:exit, reason} -> exit(reason)
    end)
  end

  defp validate_non_neg_number!(options, key, default) do
    value = Keyword.get(options, key, default)

    unless is_number(value) and value >= 0 do
      raise ArgumentError, "invalid #{key} option: #{inspect(value)}"
    end

    value * 1.0
  end

  defp validate_pos_integer!(options, key, default) do
    value = Keyword.get(options, key, default)

    unless is_integer(value) and value > 0 do
      raise ArgumentError, "invalid #{key} option: #{inspect(value)}"
    end

    value
  end

  defp sort_spans(spans) do
    Enum.sort(spans, fn a, b ->
      a.y > b.y or (a.y == b.y and a.x <= b.x)
    end)
  end

  defp cluster_rows([], _tolerance), do: []

  defp cluster_rows([first | rest], tolerance) do
    {rows, current} =
      Enum.reduce(rest, {[], {first.y, [first]}}, fn span, {rows, {row_y, items}} ->
        if abs(span.y - row_y) <= tolerance do
          {rows, {row_y, [span | items]}}
        else
          {[Enum.sort_by(items, & &1.x) | rows], {span.y, [span]}}
        end
      end)

    {_row_y, last_items} = current
    Enum.reverse([Enum.sort_by(last_items, & &1.x) | rows])
  end

  defp split_row_columns([], _column_gap), do: []

  defp split_row_columns([first | rest], column_gap) do
    {cells, current} =
      Enum.reduce(rest, {[], %{x: first.x, last_x: first.x, parts: [first.text]}}, fn span,
                                                                                      {cells,
                                                                                       cell} ->
        if span.x - cell.last_x >= column_gap do
          {[finalize_cell(cell) | cells], %{x: span.x, last_x: span.x, parts: [span.text]}}
        else
          {cells, %{cell | last_x: span.x, parts: [span.text | cell.parts]}}
        end
      end)

    Enum.reverse([finalize_cell(current) | cells])
  end

  defp finalize_cell(%{x: x, parts: parts}) do
    text =
      parts
      |> Enum.reverse()
      |> Enum.map_join(" ", &String.trim/1)
      |> String.trim()

    %{x: x, text: text}
  end

  defp detect_table_regions(rows, min_rows, min_columns) do
    {regions, current} =
      Enum.reduce(rows, {[], []}, fn row, {regions, current} ->
        if length(row) >= min_columns do
          {regions, [row | current]}
        else
          {flush_table_region(regions, current, min_rows), []}
        end
      end)

    regions
    |> flush_table_region(current, min_rows)
    |> Enum.reverse()
  end

  defp flush_table_region(regions, current, min_rows) when length(current) >= min_rows do
    [Enum.reverse(current) | regions]
  end

  defp flush_table_region(regions, _current, _min_rows), do: regions

  defp align_table_region(region, column_gap) do
    anchors =
      region
      |> List.flatten()
      |> Enum.map(& &1.x)
      |> Enum.sort()
      |> cluster_x_anchors(column_gap)

    col_count = length(anchors)

    aligned =
      Enum.map(region, fn row ->
        buckets =
          Enum.reduce(row, %{}, fn cell, acc ->
            col_idx = nearest_anchor_index(cell.x, anchors)
            Map.update(acc, col_idx, [cell.text], &[cell.text | &1])
          end)

        Enum.map(0..(col_count - 1), fn idx ->
          buckets
          |> Map.get(idx, [])
          |> Enum.reverse()
          |> Enum.join(" ")
          |> String.trim()
        end)
      end)

    drop_empty_columns(aligned, col_count)
  end

  defp cluster_x_anchors([], _gap), do: []

  defp cluster_x_anchors([first | rest], gap) do
    {clusters, current} =
      Enum.reduce(rest, {[], [first]}, fn x, {clusters, [prev | _] = group} ->
        if x - prev <= gap do
          {clusters, [x | group]}
        else
          {[cluster_mean(group) | clusters], [x]}
        end
      end)

    Enum.reverse([cluster_mean(current) | clusters])
  end

  defp cluster_mean(values), do: Enum.sum(values) / length(values)

  defp nearest_anchor_index(x, anchors) do
    anchors
    |> Enum.with_index()
    |> Enum.min_by(fn {anchor, _idx} -> abs(x - anchor) end)
    |> elem(1)
  end

  defp drop_empty_columns(rows, col_count) do
    non_empty_indices =
      Enum.filter(0..(col_count - 1), fn idx ->
        Enum.any?(rows, fn row -> Enum.at(row, idx) != "" end)
      end)

    Enum.map(rows, fn row ->
      Enum.map(non_empty_indices, &Enum.at(row, &1))
    end)
  end

  defp select_pages(pages, :all), do: Enum.with_index(pages, 1)
  defp select_pages(pages, %Range{} = range), do: select_pages(pages, Enum.to_list(range))

  defp select_pages(pages, selection) when is_list(selection) do
    count = length(pages)

    Enum.map(selection, fn index ->
      unless is_integer(index) and index > 0 and index <= count do
        raise ArgumentError, "page index out of range: #{inspect(index)}"
      end

      {Enum.at(pages, index - 1), index}
    end)
  end

  defp select_pages(_pages, selection) do
    raise ArgumentError, "invalid page selection: #{inspect(selection)}"
  end

  defp extract_page(document, page, font_cache, collect_spans?, patterns) do
    content = page_content(document, page.dictionary["Contents"])
    resources = Graph.resolve!(document, page.dictionary["Resources"])
    {fonts, font_cache} = page_fonts(document, resources, font_cache)
    xobjects = page_xobjects_from_resources(document, resources)
    {text, spans} = evaluate_content(content, fonts, document, xobjects, collect_spans?, patterns)
    {text, spans, font_cache}
  end

  defp page_content(_document, nil), do: ""

  defp page_content(document, contents) do
    case Graph.resolve!(document, contents) do
      nil ->
        ""

      %Stream{} = stream ->
        decode_stream!(stream)

      items when is_list(items) ->
        Enum.map_join(items, "\n", &resolve_and_decode_stream!(document, &1))

      _ ->
        Syntax.fail(:invalid_page_contents)
    end
  end

  defp resolve_and_decode_stream!(document, item) do
    case Graph.resolve!(document, item) do
      %Stream{} = stream -> decode_stream!(stream)
      _ -> Syntax.fail(:invalid_page_contents)
    end
  end

  defp decode_stream!(stream) do
    case Filters.decode(stream) do
      {:ok, data} -> data
      {:error, reason} -> Syntax.fail(reason)
    end
  end

  defp page_fonts(document, resources, font_cache) do
    fonts = if is_map(resources), do: Graph.resolve!(document, resources["Font"]), else: nil
    build_font_map(document, fonts, font_cache)
  end

  defp page_xobjects(document, resources_ref) do
    resources = Graph.resolve!(document, resources_ref)
    page_xobjects_from_resources(document, resources)
  end

  defp page_xobjects_from_resources(document, resources) do
    xobjects = if is_map(resources), do: Graph.resolve!(document, resources["XObject"]), else: nil
    if is_map(xobjects), do: xobjects, else: %{}
  end

  defp build_font_map(document, fonts, font_cache) when is_map(fonts) do
    Enum.reduce(fonts, {%{}, font_cache}, fn {name, ref}, {acc, cache} ->
      {entry, next_cache} = resolve_font_entry(document, ref, cache)
      {Map.put(acc, name, entry), next_cache}
    end)
  end

  defp build_font_map(_document, _, font_cache), do: {%{}, font_cache}

  defp resolve_font_entry(
         document,
         %PaperForge.Reference{object_id: id, generation: gen} = ref,
         cache
       ) do
    key = {id, gen}

    case Map.fetch(cache, key) do
      {:ok, entry} ->
        {entry, cache}

      :error ->
        entry = build_font_entry(document, Graph.resolve!(document, ref))
        {entry, Map.put(cache, key, entry)}
    end
  end

  defp resolve_font_entry(document, ref, cache) do
    {build_font_entry(document, Graph.resolve!(document, ref)), cache}
  end

  defp build_font_entry(document, font_dict) when is_map(font_dict) do
    cmap =
      case Graph.resolve!(document, font_dict["ToUnicode"]) do
        %Stream{} = stream -> parse_cmap(decode_stream!(stream))
        _ -> %{map: %{}, lengths: [1]}
      end

    if map_size(cmap.map) == 0 do
      :win_ansi_fast
    else
      encoding = Graph.resolve!(document, font_dict["Encoding"])
      %{cmap: cmap.map, lengths: cmap.lengths, encoding: encoding_kind(encoding)}
    end
  end

  defp build_font_entry(_document, _), do: :win_ansi_fast

  defp encoding_kind({:name, "Identity-H"}), do: :identity
  defp encoding_kind({:name, "Identity-V"}), do: :identity
  defp encoding_kind(_), do: :win_ansi

  # --- ToUnicode CMap Parser ---

  defp parse_cmap(data) do
    tokens = tokenize_cmap(data, [])
    {map, lengths} = walk_cmap(tokens, %{}, MapSet.new())

    lengths =
      lengths
      |> MapSet.to_list()
      |> Enum.sort(:desc)
      |> then(&if(&1 == [], do: default_lengths(map), else: &1))

    %{map: map, lengths: lengths}
  end

  defp default_lengths(map) when map_size(map) == 0, do: [1]

  defp default_lengths(map) do
    map |> Map.keys() |> Enum.map(&byte_size/1) |> Enum.uniq() |> Enum.sort(:desc)
  end

  defp tokenize_cmap(<<>>, acc), do: Enum.reverse(acc)

  defp tokenize_cmap(<<c, rest::binary>>, acc) when c in @white,
    do: tokenize_cmap(rest, acc)

  defp tokenize_cmap(<<"%", rest::binary>>, acc),
    do: tokenize_cmap(skip_line(rest), acc)

  defp tokenize_cmap(<<"<<", rest::binary>>, acc),
    do: tokenize_cmap(rest, [:dict_open | acc])

  defp tokenize_cmap(<<">>", rest::binary>>, acc),
    do: tokenize_cmap(rest, [:dict_close | acc])

  defp tokenize_cmap(<<"<", rest::binary>>, acc) do
    {hex, tail} = take_hex(rest)
    tokenize_cmap(tail, [{:hex, hex} | acc])
  end

  defp tokenize_cmap(<<"[", rest::binary>>, acc),
    do: tokenize_cmap(rest, [:array_open | acc])

  defp tokenize_cmap(<<"]", rest::binary>>, acc),
    do: tokenize_cmap(rest, [:array_close | acc])

  defp tokenize_cmap(<<"(", rest::binary>>, acc) do
    {_text, tail} = take_literal(rest)
    tokenize_cmap(tail, acc)
  end

  defp tokenize_cmap(<<"/", rest::binary>>, acc) do
    {_name, tail} = take_word(rest)
    tokenize_cmap(tail, acc)
  end

  defp tokenize_cmap(source, acc) do
    {word, tail} = take_word(source)
    token = if word == "", do: [], else: [{:word, word}]
    tokenize_cmap(tail, token ++ acc)
  end

  defp walk_cmap([], map, lengths), do: {map, lengths}

  defp walk_cmap([{:word, "begincodespacerange"} | rest], map, lengths) do
    {lengths, rest} = parse_codespace(rest, lengths)
    walk_cmap(rest, map, lengths)
  end

  defp walk_cmap([{:word, "beginbfchar"} | rest], map, lengths) do
    {map, rest} = parse_bfchar(rest, map)
    walk_cmap(rest, map, lengths)
  end

  defp walk_cmap([{:word, "beginbfrange"} | rest], map, lengths) do
    {map, rest} = parse_bfrange(rest, map)
    walk_cmap(rest, map, lengths)
  end

  defp walk_cmap([_ | rest], map, lengths), do: walk_cmap(rest, map, lengths)

  defp parse_codespace([], lengths), do: {lengths, []}
  defp parse_codespace([{:word, "endcodespacerange"} | rest], lengths), do: {lengths, rest}

  defp parse_codespace([{:hex, lo}, {:hex, _hi} | rest], lengths) do
    len = max(div(byte_size(lo), 2), 1)
    parse_codespace(rest, MapSet.put(lengths, len))
  end

  defp parse_codespace([_ | rest], lengths), do: parse_codespace(rest, lengths)

  defp parse_bfchar([], map), do: {map, []}
  defp parse_bfchar([{:word, "endbfchar"} | rest], map), do: {map, rest}

  defp parse_bfchar([{:hex, src}, {:hex, dst} | rest], map) do
    map = Map.put(map, decode_hex_bytes(src), decode_utf16be_hex(dst))
    parse_bfchar(rest, map)
  end

  defp parse_bfchar([_ | rest], map), do: parse_bfchar(rest, map)

  defp parse_bfrange([], map), do: {map, []}
  defp parse_bfrange([{:word, "endbfrange"} | rest], map), do: {map, rest}

  defp parse_bfrange([{:hex, lo}, {:hex, hi}, :array_open | rest], map) do
    {items, rest} = take_cmap_array(rest, [])
    map = put_bfrange_list(lo, hi, items, map)
    parse_bfrange(rest, map)
  end

  defp parse_bfrange([{:hex, lo}, {:hex, hi}, {:hex, dst} | rest], map) do
    map = put_bfrange_seq(lo, hi, dst, map)
    parse_bfrange(rest, map)
  end

  defp parse_bfrange([_ | rest], map), do: parse_bfrange(rest, map)

  defp take_cmap_array([], acc), do: {Enum.reverse(acc), []}
  defp take_cmap_array([:array_close | rest], acc), do: {Enum.reverse(acc), rest}
  defp take_cmap_array([{:hex, hex} | rest], acc), do: take_cmap_array(rest, [hex | acc])
  defp take_cmap_array([_ | rest], acc), do: take_cmap_array(rest, acc)

  defp put_bfrange_list(lo_hex, hi_hex, items, map) do
    with {lo, ""} <- Integer.parse(lo_hex, 16),
         {hi, ""} <- Integer.parse(hi_hex, 16),
         true <- lo <= hi and hi - lo <= 65_535 do
      byte_len = max(div(byte_size(lo_hex), 2), 1)

      lo..hi
      |> Enum.zip(items)
      |> Enum.reduce(map, fn {code, dst}, acc ->
        src = <<code::unsigned-big-integer-size(byte_len)-unit(8)>>
        Map.put(acc, src, decode_utf16be_hex(dst))
      end)
    else
      _ -> map
    end
  end

  defp put_bfrange_seq(lo_hex, hi_hex, dst_hex, map) do
    with {lo, ""} <- Integer.parse(lo_hex, 16),
         {hi, ""} <- Integer.parse(hi_hex, 16),
         {dst_start, ""} <- Integer.parse(dst_hex, 16),
         true <- lo <= hi and hi - lo <= 65_535 do
      src_len = max(div(byte_size(lo_hex), 2), 1)
      dst_len = max(div(byte_size(dst_hex), 2), 2)

      Enum.reduce(0..(hi - lo), map, fn offset, acc ->
        src = <<lo + offset::unsigned-big-integer-size(src_len)-unit(8)>>
        dst_bin = <<dst_start + offset::unsigned-big-integer-size(dst_len)-unit(8)>>
        Map.put(acc, src, decode_utf16be_bytes(dst_bin))
      end)
    else
      _ -> map
    end
  end

  defp decode_hex_bytes(hex) do
    hex = if rem(byte_size(hex), 2) == 1, do: hex <> "0", else: hex

    case Base.decode16(hex, case: :mixed) do
      {:ok, bytes} -> bytes
      :error -> <<>>
    end
  end

  defp decode_utf16be_hex(hex), do: hex |> decode_hex_bytes() |> decode_utf16be_bytes()

  defp decode_utf16be_bytes(<<>>), do: ""
  defp decode_utf16be_bytes(<<byte>>), do: <<byte::utf8>>

  defp decode_utf16be_bytes(bytes) when rem(byte_size(bytes), 2) == 0 do
    case :unicode.characters_to_binary(bytes, {:utf16, :big}, :utf8) do
      utf8 when is_binary(utf8) -> utf8
      _ -> ""
    end
  end

  defp decode_utf16be_bytes(_bytes), do: ""

  # --- Streaming Content Stream Evaluator ---

  defp skip_to_bt(<<>>, state), do: state

  defp skip_to_bt(bin, %{collect_spans?: false} = state) do
    skip_pat =
      if map_size(state.xobjects) == 0,
        do: state.patterns.skip_no_layout_no_xobj,
        else: state.patterns.skip_no_layout

    do_skip_to_bt(bin, skip_pat, state)
  end

  defp skip_to_bt(bin, %{ctm: ctm, ctm_stack: []} = state) when ctm == @identity do
    skip_pat =
      if map_size(state.xobjects) == 0,
        do: state.patterns.skip_layout_no_xobj,
        else: state.patterns.skip_layout

    do_skip_to_bt(bin, skip_pat, state)
  end

  defp skip_to_bt(bin, state), do: eval_stream(bin, [], state)

  defp do_skip_to_bt(bin, skip_pat, state) do
    case :binary.match(bin, state.patterns.bt) do
      :nomatch ->
        if map_size(state.xobjects) == 0 do
          state
        else
          eval_stream(bin, [], state)
        end

      {pos, 2} ->
        if standalone_bt?(bin, pos) and :binary.match(bin, skip_pat, scope: {0, pos}) == :nomatch do
          rest = binary_part(bin, pos + 2, byte_size(bin) - pos - 2)
          eval_stream(rest, [], enter_text(state))
        else
          eval_stream(bin, [], state)
        end
    end
  end

  defp standalone_bt?(bin, pos) do
    before_ok? = pos == 0 or :binary.at(bin, pos - 1) in @before_bt_delimiters
    after_pos = pos + 2
    after_ok? = after_pos == byte_size(bin) or :binary.at(bin, after_pos) in @delimiters
    before_ok? and after_ok?
  end

  defp eval_stream(<<>>, _operands, state), do: state

  defp eval_stream(<<c, rest::binary>>, operands, state) when c in @white,
    do: eval_stream(rest, operands, state)

  defp eval_stream(<<"%", rest::binary>>, operands, state),
    do: eval_stream(skip_line(rest), operands, state)

  defp eval_stream(<<"<<", rest::binary>>, operands, state),
    do: eval_stream(rest, [:dict_open | operands], state)

  defp eval_stream(<<">>", rest::binary>>, operands, state),
    do: eval_stream(rest, [:dict_close | operands], state)

  defp eval_stream(<<"(", rest::binary>>, operands, state) do
    {token, tail} = take_literal(rest)
    eval_stream(tail, [token | operands], state)
  end

  defp eval_stream(<<"<", rest::binary>>, operands, state) do
    {hex, tail} = take_hex(rest)
    eval_stream(tail, [{:hex_string, decode_hex_bytes(hex)} | operands], state)
  end

  defp eval_stream(<<"[", rest::binary>>, operands, state) do
    {elements, tail} = take_array(rest, [])
    eval_stream(tail, [{:array, elements} | operands], state)
  end

  defp eval_stream(<<"]", rest::binary>>, operands, state),
    do: eval_stream(rest, operands, state)

  defp eval_stream(<<"/", rest::binary>>, operands, state) do
    {name, tail} = take_word(rest)
    eval_stream(tail, [{:name, unescape_name(name)} | operands], state)
  end

  defp eval_stream(source, operands, state) do
    {word, tail} = take_word(source)
    eval_word(word, tail, operands, state)
  end

  defp eval_word("", tail, operands, state), do: eval_stream(tail, operands, state)

  defp eval_word(<<c, _rest::binary>> = word, tail, operands, state)
       when c in ?0..?9 or c in [?+, ?-, ?.] do
    eval_stream(tail, [word | operands], state)
  end

  defp eval_word("ET", tail, _operands, state) do
    skip_to_bt(tail, exit_text(state))
  end

  defp eval_word(op, tail, operands, state) do
    next_state = apply_op(op, operands, state)
    eval_stream(tail, [], next_state)
  end

  defp take_array(<<>>, acc), do: {Enum.reverse(acc), <<>>}
  defp take_array(<<c, rest::binary>>, acc) when c in @white, do: take_array(rest, acc)
  defp take_array(<<"%", rest::binary>>, acc), do: take_array(skip_line(rest), acc)
  defp take_array(<<"]", rest::binary>>, acc), do: {Enum.reverse(acc), rest}
  defp take_array(<<"<<", rest::binary>>, acc), do: take_array(rest, [:dict_open | acc])
  defp take_array(<<">>", rest::binary>>, acc), do: take_array(rest, [:dict_close | acc])

  defp take_array(<<"(", rest::binary>>, acc) do
    {token, tail} = take_literal(rest)
    take_array(tail, [token | acc])
  end

  defp take_array(<<"<", rest::binary>>, acc) do
    {hex, tail} = take_hex(rest)
    take_array(tail, [{:hex_string, decode_hex_bytes(hex)} | acc])
  end

  defp take_array(<<"[", rest::binary>>, acc) do
    {nested, tail} = take_array(rest, [])
    take_array(tail, [{:array, nested} | acc])
  end

  defp take_array(<<"/", rest::binary>>, acc) do
    {name, tail} = take_word(rest)
    take_array(tail, [{:name, unescape_name(name)} | acc])
  end

  defp take_array(source, acc) do
    {word, tail} = take_word(source)

    if word == "" do
      take_array(tail, acc)
    else
      take_array(tail, [word | acc])
    end
  end

  defp skip_line(<<>>), do: <<>>
  defp skip_line(<<"\r\n", rest::binary>>), do: rest
  defp skip_line(<<"\n", rest::binary>>), do: rest
  defp skip_line(<<"\r", rest::binary>>), do: rest
  defp skip_line(<<_, rest::binary>>), do: skip_line(rest)

  defp take_word(source) do
    len = scan_word_len(source, 0)
    <<word::binary-size(^len), rest::binary>> = source
    {word, rest}
  end

  defp scan_word_len(<<c, rest::binary>>, len) when c not in @delimiters,
    do: scan_word_len(rest, len + 1)

  defp scan_word_len(_rest, len), do: len

  defp take_hex(source) do
    case scan_plain_hex(source, 0) do
      {:plain, len} ->
        <<hex::binary-size(^len), ">", rest::binary>> = source
        {hex, rest}

      :slow ->
        take_hex_slow(source, [])
    end
  end

  defp scan_plain_hex(<<">", _rest::binary>>, len), do: {:plain, len}
  defp scan_plain_hex(<<c, _rest::binary>>, _len) when c in @white, do: :slow
  defp scan_plain_hex(<<>>, _len), do: :slow
  defp scan_plain_hex(<<_c, rest::binary>>, len), do: scan_plain_hex(rest, len + 1)

  defp take_hex_slow(<<>>, acc), do: {acc |> Enum.reverse() |> :erlang.list_to_binary(), <<>>}

  defp take_hex_slow(<<">", rest::binary>>, acc),
    do: {acc |> Enum.reverse() |> :erlang.list_to_binary(), rest}

  defp take_hex_slow(<<c, rest::binary>>, acc) when c in @white, do: take_hex_slow(rest, acc)
  defp take_hex_slow(<<c, rest::binary>>, acc), do: take_hex_slow(rest, [c | acc])

  defp take_literal(source) do
    case scan_plain_literal(source, 0, true) do
      {:ascii, len} ->
        <<text::binary-size(^len), ")", rest::binary>> = source
        {{:ascii_string, text}, rest}

      {:plain, len} ->
        <<text::binary-size(^len), ")", rest::binary>> = source
        {{:string, text}, rest}

      {:slow, 0} ->
        {text, rest} = take_literal_escaped(source, 1, [])
        {{:string, text}, rest}

      {:slow, len} ->
        <<prefix::binary-size(^len), tail::binary>> = source
        {text, rest} = take_literal_escaped(tail, 1, [prefix])
        {{:string, text}, rest}
    end
  end

  defp scan_plain_literal(<<")", _rest::binary>>, len, true), do: {:ascii, len}
  defp scan_plain_literal(<<")", _rest::binary>>, len, false), do: {:plain, len}

  defp scan_plain_literal(<<c, _rest::binary>>, len, _ascii?) when c in [?\\, ?(, ?\r],
    do: {:slow, len}

  defp scan_plain_literal(<<c, rest::binary>>, len, ascii?) when c < 128,
    do: scan_plain_literal(rest, len + 1, ascii?)

  defp scan_plain_literal(<<_c, rest::binary>>, len, _ascii?),
    do: scan_plain_literal(rest, len + 1, false)

  defp scan_plain_literal(<<>>, len, _ascii?), do: {:slow, len}

  defp take_literal_escaped(<<>>, _, acc), do: {IO.iodata_to_binary(Enum.reverse(acc)), <<>>}

  defp take_literal_escaped(<<"\\\r\n", rest::binary>>, depth, acc),
    do: take_literal_escaped(rest, depth, acc)

  defp take_literal_escaped(<<"\\", c, rest::binary>>, depth, acc) when c in [10, 13],
    do: take_literal_escaped(rest, depth, acc)

  defp take_literal_escaped(<<"\\", c, rest::binary>>, depth, acc) when c in ?0..?7 do
    {digits, tail} = take_octal(rest, [c], 2)
    byte = band(String.to_integer(digits, 8), 255)
    take_literal_escaped(tail, depth, [<<byte>> | acc])
  end

  defp take_literal_escaped(<<"\\", c, rest::binary>>, depth, acc) do
    escaped = escape_literal_char(c)
    take_literal_escaped(rest, depth, [<<escaped>> | acc])
  end

  defp take_literal_escaped(<<"(", rest::binary>>, depth, acc),
    do: take_literal_escaped(rest, depth + 1, ["(" | acc])

  defp take_literal_escaped(<<")", rest::binary>>, 1, acc),
    do: {IO.iodata_to_binary(Enum.reverse(acc)), rest}

  defp take_literal_escaped(<<")", rest::binary>>, depth, acc),
    do: take_literal_escaped(rest, depth - 1, [")" | acc])

  defp take_literal_escaped(<<"\r\n", rest::binary>>, depth, acc),
    do: take_literal_escaped(rest, depth, ["\n" | acc])

  defp take_literal_escaped(<<"\r", rest::binary>>, depth, acc),
    do: take_literal_escaped(rest, depth, ["\n" | acc])

  defp take_literal_escaped(<<c, rest::binary>>, depth, acc),
    do: take_literal_escaped(rest, depth, [<<c>> | acc])

  defp escape_literal_char(?n), do: 10
  defp escape_literal_char(?r), do: 13
  defp escape_literal_char(?t), do: 9
  defp escape_literal_char(?b), do: 8
  defp escape_literal_char(?f), do: 12
  defp escape_literal_char(c), do: c

  defp take_octal(<<c, rest::binary>>, acc, n) when c in ?0..?7 and n > 0,
    do: take_octal(rest, acc ++ [c], n - 1)

  defp take_octal(rest, acc, _), do: {:erlang.list_to_binary(acc), rest}

  defp unescape_name(name) do
    if has_hash?(name) do
      unescape_name_bytes(name, <<>>)
    else
      name
    end
  end

  defp has_hash?(<<>>), do: false
  defp has_hash?(<<"#", _rest::binary>>), do: true
  defp has_hash?(<<_c, rest::binary>>), do: has_hash?(rest)

  defp unescape_name_bytes(<<>>, acc), do: acc

  defp unescape_name_bytes(<<"#", h1, h2, rest::binary>>, acc)
       when (h1 in ?0..?9 or h1 in ?a..?f or h1 in ?A..?F) and
              (h2 in ?0..?9 or h2 in ?a..?f or h2 in ?A..?F) do
    byte = bsl(hex_nibble(h1), 4) + hex_nibble(h2)
    unescape_name_bytes(rest, <<acc::binary, byte>>)
  end

  defp unescape_name_bytes(<<c, rest::binary>>, acc),
    do: unescape_name_bytes(rest, <<acc::binary, c>>)

  defp hex_nibble(c) when c in ?0..?9, do: c - ?0
  defp hex_nibble(c) when c in ?a..?f, do: c - ?a + 10
  defp hex_nibble(c) when c in ?A..?F, do: c - ?A + 10

  defp parse_number(word) do
    case scan_num_kind(word) do
      :int -> :erlang.binary_to_integer(word)
      :float -> :erlang.binary_to_float(word)
      :fallback -> parse_number_fallback(word)
    end
  end

  defp scan_num_kind(<<sign, c, rest::binary>>) when sign in [?+, ?-] and c in ?0..?9,
    do: scan_int_part(rest)

  defp scan_num_kind(<<c, rest::binary>>) when c in ?0..?9, do: scan_int_part(rest)
  defp scan_num_kind(_), do: :fallback

  defp scan_int_part(<<>>), do: :int
  defp scan_int_part(<<c, rest::binary>>) when c in ?0..?9, do: scan_int_part(rest)
  defp scan_int_part(<<".", c, rest::binary>>) when c in ?0..?9, do: scan_frac_part(rest)
  defp scan_int_part(_), do: :fallback

  defp scan_frac_part(<<>>), do: :float
  defp scan_frac_part(<<c, rest::binary>>) when c in ?0..?9, do: scan_frac_part(rest)
  defp scan_frac_part(_), do: :fallback

  defp parse_number_fallback(word) do
    case Integer.parse(word) do
      {n, ""} -> n
      _ -> parse_float_fallback(word)
    end
  end

  defp parse_float_fallback(word) do
    normalized =
      word
      |> normalize_leading_dot()
      |> normalize_trailing_dot()

    case Float.parse(normalized) do
      {f, ""} -> f
      _ -> 0
    end
  end

  defp normalize_leading_dot(<<".", rest::binary>>), do: "0." <> rest
  defp normalize_leading_dot(<<"+.", rest::binary>>), do: "+0." <> rest
  defp normalize_leading_dot(<<"-.", rest::binary>>), do: "-0." <> rest
  defp normalize_leading_dot(word), do: word

  defp normalize_trailing_dot(word) do
    size = byte_size(word)

    if size > 0 and :binary.at(word, size - 1) == ?. do
      word <> "0"
    else
      word
    end
  end

  # --- Content Stream Evaluator ---

  defp evaluate_content(content, fonts, document, xobjects, collect_spans?, patterns) do
    initial = %{
      document: document,
      fonts: fonts,
      xobjects: xobjects,
      collect_spans?: collect_spans?,
      patterns: patterns,
      depth: 0,
      in_text?: false,
      current_font: nil,
      font_entry: :win_ansi_fast,
      font_size: 0,
      raw_font_size: nil,
      leading: 0.0,
      ctm: @identity,
      ctm_stack: [],
      tm: @identity,
      tlm: @identity,
      tm_y: nil,
      current_block: [],
      blocks: [],
      spans: []
    }

    final = skip_to_bt(content, initial) |> flush_block()
    text = join_blocks_rev(final.blocks, [])
    {text, Enum.reverse(final.spans)}
  end

  defp join_blocks_rev([], acc), do: IO.iodata_to_binary(acc)
  defp join_blocks_rev(["" | rest], acc), do: join_blocks_rev(rest, acc)
  defp join_blocks_rev([block | rest], []), do: join_blocks_rev(rest, [block])
  defp join_blocks_rev([block | rest], acc), do: join_blocks_rev(rest, [block, "\n" | acc])

  defp enter_text(%{collect_spans?: false} = state) do
    state = flush_block(state)
    %{state | in_text?: true, tm_y: nil}
  end

  defp enter_text(state) do
    state = flush_block(state)
    %{state | in_text?: true, tm: @identity, tlm: @identity, tm_y: nil}
  end

  defp exit_text(%{collect_spans?: false} = state) do
    state = flush_block(state)
    %{state | in_text?: false, tm_y: nil}
  end

  defp exit_text(state) do
    state = flush_block(state)
    %{state | in_text?: false, tm: @identity, tlm: @identity, tm_y: nil}
  end

  defp apply_op("q", _operands, %{collect_spans?: false} = state), do: state

  defp apply_op("q", _operands, state) do
    if length(state.ctm_stack) < 100 do
      %{state | ctm_stack: [state.ctm | state.ctm_stack]}
    else
      state
    end
  end

  defp apply_op("Q", _operands, %{collect_spans?: false} = state), do: state

  defp apply_op("Q", _operands, %{ctm_stack: [prev | rest]} = state) do
    %{state | ctm: prev, ctm_stack: rest}
  end

  defp apply_op("Q", _operands, state), do: %{state | ctm: @identity}

  defp apply_op("cm", _operands, %{collect_spans?: false} = state), do: state

  defp apply_op("cm", [f, e, d, c, b, a | _], state) do
    matrix = to_matrix(a, b, c, d, e, f)
    %{state | ctm: multiply_matrix(matrix, state.ctm)}
  end

  defp apply_op("BT", _operands, state), do: enter_text(state)

  defp apply_op(
         "Tf",
         [_size, {:name, font_name} | _],
         %{
           collect_spans?: false,
           current_font: font_name
         } = state
       ) do
    state
  end

  defp apply_op("Tf", [_size, {:name, font_name} | _], %{collect_spans?: false} = state) do
    %{
      state
      | current_font: font_name,
        font_entry: Map.get(state.fonts, font_name, :win_ansi_fast)
    }
  end

  defp apply_op(
         "Tf",
         [size, {:name, font_name} | _],
         %{
           current_font: font_name,
           raw_font_size: size
         } = state
       ) do
    state
  end

  defp apply_op("Tf", [size, {:name, font_name} | _], state) do
    %{
      state
      | current_font: font_name,
        font_entry: Map.get(state.fonts, font_name, :win_ansi_fast),
        font_size: number_value(size),
        raw_font_size: size
    }
  end

  defp apply_op("TL", [leading | _], state) do
    %{state | leading: number_value(leading) * 1.0}
  end

  defp apply_op("Td", [ty, _tx | _], %{in_text?: true, collect_spans?: false} = state) do
    if number_value(ty) != 0, do: add_newline(state), else: state
  end

  defp apply_op("Td", [ty, tx | _], %{in_text?: true} = state) do
    dx = number_value(tx) * 1.0
    dy = number_value(ty) * 1.0
    state = if dy != 0.0, do: add_newline(state), else: state
    new_tlm = translate_matrix(state.tlm, dx, dy)
    %{state | tm: new_tlm, tlm: new_tlm}
  end

  defp apply_op("TD", [ty, _tx | _], %{in_text?: true, collect_spans?: false} = state) do
    dy = number_value(ty) * 1.0
    state = if dy != 0.0, do: add_newline(state), else: state
    %{state | leading: -dy}
  end

  defp apply_op("TD", [ty, tx | _], %{in_text?: true} = state) do
    dx = number_value(tx) * 1.0
    dy = number_value(ty) * 1.0
    state = if dy != 0.0, do: add_newline(state), else: state
    new_tlm = translate_matrix(state.tlm, dx, dy)
    %{state | leading: -dy, tm: new_tlm, tlm: new_tlm}
  end

  defp apply_op("T*", _operands, %{in_text?: true, collect_spans?: false} = state) do
    add_newline(state)
  end

  defp apply_op("T*", _operands, %{in_text?: true} = state) do
    new_tlm = translate_matrix(state.tlm, 0.0, -state.leading)
    state = add_newline(state)
    %{state | tm: new_tlm, tlm: new_tlm}
  end

  defp apply_op(
         "Tm",
         [f, _e, _d, _c, _b, _a | _],
         %{
           in_text?: true,
           collect_spans?: false,
           tm_y: nil
         } = state
       ) do
    %{state | tm_y: {:raw, f}}
  end

  defp apply_op(
         "Tm",
         [f, _e, _d, _c, _b, _a | _],
         %{
           in_text?: true,
           collect_spans?: false
         } = state
       ) do
    y = number_value(f)
    prev_y = resolve_tm_y(state.tm_y)

    state =
      if prev_y != nil and abs(y - prev_y) > 0.01,
        do: add_newline(state),
        else: state

    %{state | tm_y: y}
  end

  defp apply_op("Tm", [f, e, "1", "0", "0", "1" | _], %{in_text?: true, tm_y: nil} = state) do
    y = number_value(f)
    matrix = {1.0, 0.0, 0.0, 1.0, number_value(e) * 1.0, y * 1.0}
    %{state | tm: matrix, tlm: matrix, tm_y: y}
  end

  defp apply_op("Tm", [f, e, d, c, b, a | _], %{in_text?: true} = state) do
    matrix = to_matrix(a, b, c, d, e, f)
    y = number_value(f)
    prev_y = resolve_tm_y(state.tm_y)

    state =
      if prev_y != nil and abs(y - prev_y) > 0.01,
        do: add_newline(state),
        else: state

    %{state | tm: matrix, tlm: matrix, tm_y: y}
  end

  defp apply_op(
         "Tj",
         [{:ascii_string, text} | _],
         %{
           in_text?: true,
           font_entry: :win_ansi_fast
         } = state
       ) do
    append_chunk(state, text)
  end

  defp apply_op("Tj", [token | _], %{in_text?: true} = state) do
    append_decoded(state, token)
  end

  defp apply_op("'", [token | _], %{in_text?: true, collect_spans?: false} = state) do
    state |> add_newline() |> append_decoded(token)
  end

  defp apply_op("'", [token | _], %{in_text?: true} = state) do
    new_tlm = translate_matrix(state.tlm, 0.0, -state.leading)
    state = add_newline(state)
    append_decoded(%{state | tm: new_tlm, tlm: new_tlm}, token)
  end

  defp apply_op("\"", [token, _ac, _aw | _], %{in_text?: true, collect_spans?: false} = state) do
    state |> add_newline() |> append_decoded(token)
  end

  defp apply_op("\"", [token, _ac, _aw | _], %{in_text?: true} = state) do
    new_tlm = translate_matrix(state.tlm, 0.0, -state.leading)
    state = add_newline(state)
    append_decoded(%{state | tm: new_tlm, tlm: new_tlm}, token)
  end

  defp apply_op("TJ", [{:array, elements} | _], %{in_text?: true} = state) do
    font = state.font_entry

    chunk =
      elements
      |> Enum.map(&decode_tj_element(&1, font))
      |> IO.iodata_to_binary()

    append_chunk(state, chunk)
  end

  defp apply_op("Do", [{:name, name} | _], %{depth: depth} = state) when depth < 10 do
    case Map.get(state.xobjects, name) do
      nil -> state
      ref -> evaluate_form_xobject(state, ref)
    end
  end

  defp apply_op(_op, _operands, state), do: state

  defp resolve_tm_y({:raw, f}), do: number_value(f)
  defp resolve_tm_y(y), do: y

  defp evaluate_form_xobject(state, ref) do
    case Graph.resolve!(state.document, ref) do
      %Stream{dictionary: %{"Subtype" => {:name, "Form"}} = dict} = stream ->
        state = flush_block(state)
        form_content = decode_stream!(stream)
        form_resources = dict["Resources"]
        form_fonts = merge_form_fonts(state.document, form_resources, state.fonts)
        form_xobjects = page_xobjects(state.document, form_resources)
        form_ctm = apply_form_matrix(state.document, dict["Matrix"], state.ctm)

        form_state = %{
          state
          | fonts: form_fonts,
            xobjects: form_xobjects,
            depth: state.depth + 1,
            in_text?: false,
            current_font: nil,
            font_entry: :win_ansi_fast,
            font_size: 0,
            raw_font_size: nil,
            leading: 0.0,
            ctm: form_ctm,
            ctm_stack: [],
            tm: @identity,
            tlm: @identity,
            tm_y: nil,
            current_block: []
        }

        finished = skip_to_bt(form_content, form_state) |> flush_block()
        %{state | blocks: finished.blocks, spans: finished.spans}

      _ ->
        state
    end
  end

  defp merge_form_fonts(_document, nil, parent_fonts), do: parent_fonts

  defp merge_form_fonts(document, resources_ref, parent_fonts) do
    resources = Graph.resolve!(document, resources_ref)
    {form_fonts, _cache} = page_fonts(document, resources, %{})
    Map.merge(parent_fonts, form_fonts)
  end

  defp apply_form_matrix(document, raw_matrix, ctm) do
    case Graph.resolve!(document, raw_matrix) do
      [a, b, c, d, e, f] ->
        multiply_matrix(to_matrix(a, b, c, d, e, f), ctm)

      _ ->
        ctm
    end
  end

  defp to_matrix(a, b, c, d, e, f) do
    {
      number_value(a) * 1.0,
      number_value(b) * 1.0,
      number_value(c) * 1.0,
      number_value(d) * 1.0,
      number_value(e) * 1.0,
      number_value(f) * 1.0
    }
  end

  defp multiply_matrix({a1, b1, c1, d1, e1, f1}, {a2, b2, c2, d2, e2, f2}) do
    {
      a1 * a2 + b1 * c2,
      a1 * b2 + b1 * d2,
      c1 * a2 + d1 * c2,
      c1 * b2 + d1 * d2,
      e1 * a2 + f1 * c2 + e2,
      e1 * b2 + f1 * d2 + f2
    }
  end

  defp translate_matrix({a, b, c, d, e, f}, dx, dy) do
    {a, b, c, d, dx * a + dy * c + e, dx * b + dy * d + f}
  end

  defp current_position(%{tm: {_a, _b, _c, _d, te, tf}, ctm: ctm}) when ctm == @identity do
    {Float.round(te + 0.0, 4), Float.round(tf + 0.0, 4)}
  end

  defp current_position(%{tm: {_a, _b, _c, _d, te, tf}, ctm: {ca, cb, cc, cd, ce, cf}}) do
    x = Float.round(te * ca + tf * cc + ce, 4)
    y = Float.round(te * cb + tf * cd + cf, 4)
    {x, y}
  end

  defp decode_tj_element({:ascii_string, text}, :win_ansi_fast), do: text
  defp decode_tj_element({:ascii_string, bytes}, font), do: decode_text(bytes, font)
  defp decode_tj_element({:string, bytes}, font), do: decode_text(bytes, font)
  defp decode_tj_element({:hex_string, bytes}, font), do: decode_text(bytes, font)

  defp decode_tj_element(<<"-", _rest::binary>> = word, _font) do
    if parse_number(word) <= -180, do: " ", else: ""
  end

  defp decode_tj_element(_token, _font), do: ""

  defp append_decoded(state, {:ascii_string, text}) when state.font_entry == :win_ansi_fast do
    append_chunk(state, text)
  end

  defp append_decoded(state, token) do
    case string_bytes(token) do
      {:ok, bytes} ->
        append_chunk(state, decode_text(bytes, state.font_entry))

      :error ->
        state
    end
  end

  defp append_chunk(state, ""), do: state

  defp append_chunk(%{collect_spans?: false} = state, chunk) do
    %{state | current_block: [chunk | state.current_block]}
  end

  defp append_chunk(state, chunk) do
    {x, y} = current_position(state)

    span = %{
      text: chunk,
      x: x,
      y: y,
      font_size: state.font_size
    }

    %{state | current_block: [chunk | state.current_block], spans: [span | state.spans]}
  end

  defp flush_block(%{current_block: []} = state), do: state

  defp flush_block(%{current_block: [single]} = state) do
    %{state | blocks: [single | state.blocks], current_block: []}
  end

  defp flush_block(state) do
    block = state.current_block |> Enum.reverse() |> IO.iodata_to_binary()
    %{state | blocks: [block | state.blocks], current_block: []}
  end

  defp add_newline(%{current_block: []} = state), do: state

  defp add_newline(%{current_block: [head | _]} = state) do
    if String.ends_with?(head, "\n"),
      do: state,
      else: %{state | current_block: ["\n" | state.current_block]}
  end

  defp string_bytes({:ascii_string, bytes}), do: {:ok, bytes}
  defp string_bytes({:string, bytes}), do: {:ok, bytes}
  defp string_bytes({:hex_string, bytes}), do: {:ok, bytes}
  defp string_bytes(_), do: :error

  defp number_value(bin) when is_binary(bin), do: parse_number(bin)
  defp number_value(n) when is_number(n), do: n
  defp number_value(_), do: 0

  # --- Glyph & Font Decoding ---

  defp decode_text(bytes, :win_ansi_fast), do: decode_winansi(bytes)

  defp decode_text(bytes, %{cmap: cmap, lengths: lengths, encoding: encoding}) do
    decode_with_cmap(bytes, cmap, lengths, encoding, [])
  end

  defp decode_text(bytes, _font), do: decode_winansi(bytes)

  defp decode_with_cmap(<<>>, _cmap, _lengths, _encoding, acc) do
    acc |> Enum.reverse() |> IO.iodata_to_binary()
  end

  defp decode_with_cmap(bytes, cmap, lengths, encoding, acc) do
    case match_cmap_code(bytes, cmap, lengths) do
      {:ok, utf8, rest} ->
        decode_with_cmap(rest, cmap, lengths, encoding, [utf8 | acc])

      :error ->
        {fallback, rest} = fallback_decode(bytes, lengths, encoding)
        decode_with_cmap(rest, cmap, lengths, encoding, [fallback | acc])
    end
  end

  defp match_cmap_code(_bytes, _cmap, []), do: :error

  defp match_cmap_code(bytes, cmap, [len | rest]) when byte_size(bytes) >= len do
    code = binary_part(bytes, 0, len)

    case Map.fetch(cmap, code) do
      {:ok, utf8} -> {:ok, utf8, binary_part(bytes, len, byte_size(bytes) - len)}
      :error -> match_cmap_code(bytes, cmap, rest)
    end
  end

  defp match_cmap_code(bytes, cmap, [_ | rest]), do: match_cmap_code(bytes, cmap, rest)

  defp fallback_decode(<<byte, rest::binary>>, lengths, encoding) do
    cond do
      encoding != :identity or 1 in lengths ->
        {decode_winansi_byte(byte), rest}

      byte_size(rest) >= 1 ->
        <<_, tail::binary>> = rest
        {"", tail}

      true ->
        {"", rest}
    end
  end

  defp decode_winansi(bytes) do
    if ascii_only?(bytes) do
      bytes
    else
      for <<byte <- bytes>>, into: "", do: decode_winansi_byte(byte)
    end
  end

  defp ascii_only?(<<>>), do: true
  defp ascii_only?(<<byte, rest::binary>>) when byte < 128, do: ascii_only?(rest)
  defp ascii_only?(_), do: false

  defp decode_winansi_byte(byte) when byte < 128, do: <<byte>>

  defp decode_winansi_byte(byte) do
    <<Map.get(@winansi_special, byte, byte)::utf8>>
  end
end
