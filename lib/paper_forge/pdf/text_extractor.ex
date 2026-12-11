defmodule PaperForge.PDF.TextExtractor do
  @moduledoc false
  import Bitwise
  alias PaperForge.PDF.{Filters, Graph, Syntax}
  alias PaperForge.Stream

  @white [0, 9, 10, 12, 13, 32]
  @delimiters @white ++ [?(, ?), ?<, ?>, ?[, ?], ?/, ?%]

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

  def extract(document, options \\ []) do
    pages = Graph.pages!(document)
    selected = select_pages(pages, Keyword.get(options, :pages, :all))

    extracted =
      Enum.map(selected, fn {page, number} ->
        %{page: number, text: extract_page(document, page)}
      end)

    case Keyword.get(options, :format, :pages) do
      :pages -> extracted
      :text -> Enum.map_join(extracted, "\n\n", & &1.text)
      other -> raise ArgumentError, "invalid text extraction format: #{inspect(other)}"
    end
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

  defp extract_page(document, page) do
    content = page_content(document, page.dictionary["Contents"])
    fonts = page_fonts(document, page.dictionary["Resources"])
    tokens = tokenize(content, [])
    evaluate_tokens(tokens, fonts)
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

  defp page_fonts(document, resources_ref) do
    resources = Graph.resolve!(document, resources_ref)
    fonts = if is_map(resources), do: Graph.resolve!(document, resources["Font"]), else: nil
    build_font_map(document, fonts)
  end

  defp build_font_map(document, fonts) when is_map(fonts) do
    Map.new(fonts, fn {name, ref} ->
      {name, build_font_entry(document, Graph.resolve!(document, ref))}
    end)
  end

  defp build_font_map(_document, _), do: %{}

  defp build_font_entry(document, font_dict) when is_map(font_dict) do
    cmap =
      case Graph.resolve!(document, font_dict["ToUnicode"]) do
        %Stream{} = stream -> parse_cmap(decode_stream!(stream))
        _ -> %{map: %{}, lengths: [1]}
      end

    encoding = Graph.resolve!(document, font_dict["Encoding"])
    %{cmap: cmap.map, lengths: cmap.lengths, encoding: encoding_kind(encoding)}
  end

  defp build_font_entry(_document, _), do: %{cmap: %{}, lengths: [1], encoding: :win_ansi}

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
    {hex, tail} = take_hex(rest, [])
    tokenize_cmap(tail, [{:hex, hex} | acc])
  end

  defp tokenize_cmap(<<"[", rest::binary>>, acc),
    do: tokenize_cmap(rest, [:array_open | acc])

  defp tokenize_cmap(<<"]", rest::binary>>, acc),
    do: tokenize_cmap(rest, [:array_close | acc])

  defp tokenize_cmap(<<"(", rest::binary>>, acc) do
    {_text, tail} = take_literal(rest, 1, [])
    tokenize_cmap(tail, acc)
  end

  defp tokenize_cmap(<<"/", rest::binary>>, acc) do
    {_name, tail} = take_word(rest, [])
    tokenize_cmap(tail, acc)
  end

  defp tokenize_cmap(source, acc) do
    {word, tail} = take_word(source, [])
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

  # --- Content Stream Tokenizer ---

  defp tokenize(<<>>, acc), do: Enum.reverse(acc)
  defp tokenize(<<c, rest::binary>>, acc) when c in @white, do: tokenize(rest, acc)
  defp tokenize(<<"%", rest::binary>>, acc), do: tokenize(skip_line(rest), acc)
  defp tokenize(<<"<<", rest::binary>>, acc), do: tokenize(rest, [:dict_open | acc])
  defp tokenize(<<">>", rest::binary>>, acc), do: tokenize(rest, [:dict_close | acc])

  defp tokenize(<<"(", rest::binary>>, acc) do
    {text, tail} = take_literal(rest, 1, [])
    tokenize(tail, [{:string, text} | acc])
  end

  defp tokenize(<<"<", rest::binary>>, acc) do
    {hex, tail} = take_hex(rest, [])
    tokenize(tail, [{:hex_string, decode_hex_bytes(hex)} | acc])
  end

  defp tokenize(<<"[", rest::binary>>, acc) do
    {elements, tail} = take_array(rest, [])
    tokenize(tail, [{:array, elements} | acc])
  end

  defp tokenize(<<"]", rest::binary>>, acc), do: tokenize(rest, acc)

  defp tokenize(<<"/", rest::binary>>, acc) do
    {name, tail} = take_word(rest, [])
    tokenize(tail, [{:name, unescape_name(name)} | acc])
  end

  defp tokenize(source, acc) do
    {word, tail} = take_word(source, [])
    token = if word == "", do: [], else: [classify_word(word)]
    tokenize(tail, token ++ acc)
  end

  defp take_array(<<>>, acc), do: {Enum.reverse(acc), <<>>}
  defp take_array(<<c, rest::binary>>, acc) when c in @white, do: take_array(rest, acc)
  defp take_array(<<"%", rest::binary>>, acc), do: take_array(skip_line(rest), acc)
  defp take_array(<<"]", rest::binary>>, acc), do: {Enum.reverse(acc), rest}
  defp take_array(<<"<<", rest::binary>>, acc), do: take_array(rest, [:dict_open | acc])
  defp take_array(<<">>", rest::binary>>, acc), do: take_array(rest, [:dict_close | acc])

  defp take_array(<<"(", rest::binary>>, acc) do
    {text, tail} = take_literal(rest, 1, [])
    take_array(tail, [{:string, text} | acc])
  end

  defp take_array(<<"<", rest::binary>>, acc) do
    {hex, tail} = take_hex(rest, [])
    take_array(tail, [{:hex_string, decode_hex_bytes(hex)} | acc])
  end

  defp take_array(<<"[", rest::binary>>, acc) do
    {nested, tail} = take_array(rest, [])
    take_array(tail, [{:array, nested} | acc])
  end

  defp take_array(<<"/", rest::binary>>, acc) do
    {name, tail} = take_word(rest, [])
    take_array(tail, [{:name, unescape_name(name)} | acc])
  end

  defp take_array(source, acc) do
    {word, tail} = take_word(source, [])
    token = if word == "", do: [], else: [classify_word(word)]
    take_array(tail, token ++ acc)
  end

  defp skip_line(<<>>), do: <<>>
  defp skip_line(<<"\r\n", rest::binary>>), do: rest
  defp skip_line(<<"\n", rest::binary>>), do: rest
  defp skip_line(<<"\r", rest::binary>>), do: rest
  defp skip_line(<<_, rest::binary>>), do: skip_line(rest)

  defp take_word(<<c, rest::binary>>, acc) when c not in @delimiters,
    do: take_word(rest, [c | acc])

  defp take_word(rest, acc), do: {acc |> Enum.reverse() |> :erlang.list_to_binary(), rest}

  defp take_hex(<<>>, acc), do: {acc |> Enum.reverse() |> :erlang.list_to_binary(), <<>>}

  defp take_hex(<<">", rest::binary>>, acc),
    do: {acc |> Enum.reverse() |> :erlang.list_to_binary(), rest}

  defp take_hex(<<c, rest::binary>>, acc) when c in @white, do: take_hex(rest, acc)
  defp take_hex(<<c, rest::binary>>, acc), do: take_hex(rest, [c | acc])

  defp take_literal(<<>>, _, acc), do: {IO.iodata_to_binary(Enum.reverse(acc)), <<>>}
  defp take_literal(<<"\\\r\n", rest::binary>>, depth, acc), do: take_literal(rest, depth, acc)

  defp take_literal(<<"\\", c, rest::binary>>, depth, acc) when c in [10, 13],
    do: take_literal(rest, depth, acc)

  defp take_literal(<<"\\", c, rest::binary>>, depth, acc) when c in ?0..?7 do
    {digits, tail} = take_octal(rest, [c], 2)
    byte = band(String.to_integer(digits, 8), 255)
    take_literal(tail, depth, [<<byte>> | acc])
  end

  defp take_literal(<<"\\", c, rest::binary>>, depth, acc) do
    escaped = Map.get(%{?n => 10, ?r => 13, ?t => 9, ?b => 8, ?f => 12}, c, c)
    take_literal(rest, depth, [<<escaped>> | acc])
  end

  defp take_literal(<<"(", rest::binary>>, depth, acc),
    do: take_literal(rest, depth + 1, ["(" | acc])

  defp take_literal(<<")", rest::binary>>, 1, acc),
    do: {IO.iodata_to_binary(Enum.reverse(acc)), rest}

  defp take_literal(<<")", rest::binary>>, depth, acc),
    do: take_literal(rest, depth - 1, [")" | acc])

  defp take_literal(<<"\r\n", rest::binary>>, depth, acc),
    do: take_literal(rest, depth, ["\n" | acc])

  defp take_literal(<<"\r", rest::binary>>, depth, acc),
    do: take_literal(rest, depth, ["\n" | acc])

  defp take_literal(<<c, rest::binary>>, depth, acc),
    do: take_literal(rest, depth, [<<c>> | acc])

  defp take_octal(<<c, rest::binary>>, acc, n) when c in ?0..?7 and n > 0,
    do: take_octal(rest, acc ++ [c], n - 1)

  defp take_octal(rest, acc, _), do: {:erlang.list_to_binary(acc), rest}

  defp unescape_name(name) do
    Regex.replace(~r/#([0-9a-fA-F]{2})/, name, fn _, hex -> <<String.to_integer(hex, 16)>> end)
  end

  defp classify_word(word) do
    case Integer.parse(word) do
      {n, ""} -> {:number, n}
      _ -> parse_float_or_op(word)
    end
  end

  defp parse_float_or_op(word) do
    normalized =
      word
      |> String.replace(~r/^([+-]?)\./, "\\g{1}0.")
      |> String.replace(~r/\.$/, ".0")

    case Float.parse(normalized) do
      {f, ""} -> {:number, f}
      _ -> {:op, word}
    end
  end

  # --- Content Stream Evaluator ---

  defp evaluate_tokens(tokens, fonts) do
    initial = %{
      fonts: fonts,
      operands: [],
      in_text?: false,
      current_font: nil,
      tm_y: nil,
      current_block: [],
      blocks: []
    }

    final = Enum.reduce(tokens, initial, &step/2) |> flush_block()

    final.blocks
    |> Enum.reverse()
    |> Enum.reject(&(&1 == ""))
    |> Enum.join("\n")
  end

  defp step({:op, op}, state) do
    state = apply_op(op, state)
    %{state | operands: []}
  end

  defp step(operand, state), do: %{state | operands: [operand | state.operands]}

  defp apply_op("BT", state) do
    state |> flush_block() |> Map.merge(%{in_text?: true, tm_y: nil})
  end

  defp apply_op("ET", state) do
    state |> flush_block() |> Map.merge(%{in_text?: false, tm_y: nil})
  end

  defp apply_op("Tf", %{operands: [_size, {:name, font_name} | _]} = state) do
    %{state | current_font: font_name}
  end

  defp apply_op(op, %{in_text?: true, operands: [ty | _]} = state) when op in ["Td", "TD"] do
    if number_value(ty) != 0, do: add_newline(state), else: state
  end

  defp apply_op("T*", %{in_text?: true} = state), do: add_newline(state)

  defp apply_op("Tm", %{in_text?: true, operands: [f | _]} = state) do
    y = number_value(f)

    state =
      if state.tm_y != nil and is_number(y) and abs(y - state.tm_y) > 0.01,
        do: add_newline(state),
        else: state

    %{state | tm_y: y}
  end

  defp apply_op("Tj", %{in_text?: true, operands: [token | _]} = state) do
    append_decoded(state, token)
  end

  defp apply_op("'", %{in_text?: true, operands: [token | _]} = state) do
    state |> add_newline() |> append_decoded(token)
  end

  defp apply_op("\"", %{in_text?: true, operands: [token, _ac, _aw | _]} = state) do
    state |> add_newline() |> append_decoded(token)
  end

  defp apply_op("TJ", %{in_text?: true, operands: [{:array, elements} | _]} = state) do
    font = Map.get(state.fonts, state.current_font)

    chunk =
      elements
      |> Enum.map(&decode_tj_element(&1, font))
      |> IO.iodata_to_binary()

    append_chunk(state, chunk)
  end

  defp apply_op(_op, state), do: state

  defp decode_tj_element({:number, adjustment}, _font) when adjustment <= -180, do: " "

  defp decode_tj_element(token, font) do
    case string_bytes(token) do
      {:ok, bytes} -> decode_text(bytes, font)
      :error -> ""
    end
  end

  defp append_decoded(state, token) do
    case string_bytes(token) do
      {:ok, bytes} ->
        font = Map.get(state.fonts, state.current_font)
        append_chunk(state, decode_text(bytes, font))

      :error ->
        state
    end
  end

  defp append_chunk(state, ""), do: state
  defp append_chunk(state, chunk), do: %{state | current_block: [chunk | state.current_block]}

  defp flush_block(%{current_block: []} = state), do: state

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

  defp string_bytes({:string, bytes}), do: {:ok, bytes}
  defp string_bytes({:hex_string, bytes}), do: {:ok, bytes}
  defp string_bytes(_), do: :error

  defp number_value({:number, value}), do: value
  defp number_value(_), do: 0

  # --- Glyph & Font Decoding ---

  defp decode_text(bytes, %{cmap: cmap, lengths: lengths, encoding: encoding})
       when map_size(cmap) > 0 do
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
    for <<byte <- bytes>>, into: "", do: decode_winansi_byte(byte)
  end

  defp decode_winansi_byte(byte) do
    <<Map.get(@winansi_special, byte, byte)::utf8>>
  end
end
