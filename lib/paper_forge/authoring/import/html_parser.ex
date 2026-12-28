defmodule PaperForge.Import.HTMLParser do
  @moduledoc false

  @void_elements MapSet.new(~w(
    area base br col embed hr img input link meta param source track wbr
  ))

  @entities %{
    "amp" => "&",
    "lt" => "<",
    "gt" => ">",
    "quot" => "\"",
    "apos" => "'",
    "nbsp" => " ",
    "middot" => "·",
    "ndash" => "–",
    "mdash" => "—",
    "ldquo" => "“",
    "rdquo" => "”",
    "lsquo" => "‘",
    "rsquo" => "’",
    "laquo" => "«",
    "raquo" => "»",
    "copy" => "©",
    "reg" => "®",
    "trade" => "™",
    "bull" => "•",
    "hellip" => "...",
    "euro" => "€",
    "pound" => "£",
    "yen" => "¥",
    "times" => "×",
    "deg" => "°",
    "plusmn" => "±",
    "sect" => "§",
    "para" => "¶",
    "rarr" => "->",
    "larr" => "<-",
    "uarr" => "^",
    "darr" => "v"
  }

  @spec parse(binary()) :: {:ok, [map()]} | {:error, :invalid_html}
  def parse(source) when is_binary(source) do
    parse_loop(source, source, [], [])
  end

  defp parse_loop("", _source, [], children), do: {:ok, Enum.reverse(children)}
  defp parse_loop("", _source, _open_stack, _children), do: {:error, :invalid_html}

  defp parse_loop(rest, source, stack, children) do
    case :binary.match(rest, "<") do
      :nomatch ->
        finish_text_and_eof(rest, stack, children)

      {0, 1} ->
        parse_markup(rest, source, stack, children)

      {idx, 1} ->
        <<text::binary-size(^idx), after_text::binary>> = rest
        parse_markup(after_text, source, stack, prepend_text(text, children))
    end
  end

  defp finish_text_and_eof(rest, [], children) do
    {:ok, rest |> prepend_text(children) |> Enum.reverse()}
  end

  defp finish_text_and_eof(_rest, _open_stack, _children), do: {:error, :invalid_html}

  defp prepend_text("", children), do: children

  defp prepend_text(text, children) do
    node = %{tag: "#text", attrs: %{}, children: [], text: decode_entities(text), raw: nil}
    [node | children]
  end

  # -- Markup dispatch --

  defp parse_markup(<<"<!--", rest::binary>>, source, stack, children) do
    case :binary.match(rest, "-->") do
      {idx, 3} ->
        <<_comment::binary-size(^idx), "-->", tail::binary>> = rest
        parse_loop(tail, source, stack, children)

      :nomatch ->
        {:error, :invalid_html}
    end
  end

  defp parse_markup(<<"<![CDATA[", rest::binary>>, source, stack, children) do
    case :binary.match(rest, "]]>") do
      {idx, 3} ->
        <<cdata::binary-size(^idx), "]]>", tail::binary>> = rest
        node = %{tag: "#text", attrs: %{}, children: [], text: cdata, raw: nil}
        parse_loop(tail, source, stack, [node | children])

      :nomatch ->
        {:error, :invalid_html}
    end
  end

  defp parse_markup(<<"<!", rest::binary>>, source, stack, children) do
    case :binary.match(rest, ">") do
      {idx, 1} ->
        <<_decl::binary-size(^idx), ">", tail::binary>> = rest
        parse_loop(tail, source, stack, children)

      :nomatch ->
        {:error, :invalid_html}
    end
  end

  defp parse_markup(<<"<?", rest::binary>>, source, stack, children) do
    case :binary.match(rest, "?>") do
      {idx, 2} ->
        <<_pi::binary-size(^idx), "?>", tail::binary>> = rest
        parse_loop(tail, source, stack, children)

      :nomatch ->
        {:error, :invalid_html}
    end
  end

  defp parse_markup(<<"</", rest::binary>>, source, stack, children) do
    parse_close_tag(rest, source, stack, children)
  end

  defp parse_markup(<<"<", ch, _::binary>> = tag_start, source, stack, children)
       when (ch >= ?a and ch <= ?z) or (ch >= ?A and ch <= ?Z) do
    parse_open_tag(tag_start, source, stack, children)
  end

  defp parse_markup(_other, _source, _stack, _children), do: {:error, :invalid_html}

  # -- Open tag parsing --

  defp parse_open_tag(<<"<", rest::binary>> = tag_start, source, stack, children) do
    start_pos = byte_size(source) - byte_size(tag_start)
    {tag, after_name} = scan_ident(rest)

    case parse_attributes(after_name, %{}, []) do
      {:ok, attrs, classes, self_closing?, tail} ->
        tag_info = {tag, attrs, classes, self_closing?, start_pos}
        handle_open_tag(tag_info, tail, source, stack, children)

      :error ->
        {:error, :invalid_html}
    end
  end

  defp handle_open_tag(
         {tag, attrs, classes, self_closing?, start_pos},
         tail,
         source,
         stack,
         children
       ) do
    cond do
      self_closing? or MapSet.member?(@void_elements, tag) ->
        raw = maybe_slice_svg(tag, start_pos, tail, source)
        node = build_element(tag, attrs, classes, [], raw)
        parse_loop(tail, source, stack, [node | children])

      tag in ["style", "script"] ->
        parse_raw_text_element(tag, attrs, classes, tail, source, stack, children)

      true ->
        svg_start = if tag == "svg", do: start_pos, else: nil
        frame = {tag, attrs, classes, svg_start, children}
        parse_loop(tail, source, [frame | stack], [])
    end
  end

  defp parse_raw_text_element(tag, attrs, classes, tail, source, stack, children) do
    case scan_raw_text(tail, tag) do
      {:ok, raw_content, after_close} ->
        raw_children =
          if raw_content == "",
            do: [],
            else: [%{tag: "#text", attrs: %{}, children: [], text: raw_content, raw: nil}]

        node = build_element(tag, attrs, classes, raw_children, nil)
        parse_loop(after_close, source, stack, [node | children])

      :error ->
        {:error, :invalid_html}
    end
  end

  # -- Close tag parsing --

  defp parse_close_tag(rest, source, stack, children) do
    {tag, after_name} = scan_ident(rest)

    if tag == "" do
      {:error, :invalid_html}
    else
      case skip_ws(after_name) do
        <<?>, tail::binary>> ->
          close_tag_frame(tag, tail, source, stack, children)

        _ ->
          {:error, :invalid_html}
      end
    end
  end

  defp close_tag_frame(
         tag,
         tail,
         source,
         [{tag, attrs, classes, svg_start, parent_children} | stack],
         children
       ) do
    raw =
      if is_integer(svg_start) do
        end_pos = byte_size(source) - byte_size(tail)
        binary_part(source, svg_start, end_pos - svg_start)
      else
        nil
      end

    node = build_element(tag, attrs, classes, Enum.reverse(children), raw)
    parse_loop(tail, source, stack, [node | parent_children])
  end

  defp close_tag_frame(_tag, _tail, _source, _stack, _children), do: {:error, :invalid_html}

  defp build_element(tag, attrs, classes, children, raw) do
    %{
      tag: tag,
      attrs: attrs,
      children: children,
      text: nil,
      raw: raw,
      classes: classes
    }
  end

  defp maybe_slice_svg("svg", start_pos, tail, source) do
    end_pos = byte_size(source) - byte_size(tail)
    binary_part(source, start_pos, end_pos - start_pos)
  end

  defp maybe_slice_svg(_tag, _start_pos, _tail, _source), do: nil

  # -- Attribute parsing --

  defp parse_attributes(bin, attrs, classes) do
    case skip_ws(bin) do
      <<?>, tail::binary>> ->
        {:ok, attrs, classes, false, tail}

      <<?/, ?>, tail::binary>> ->
        {:ok, attrs, classes, true, tail}

      "" ->
        :error

      rest ->
        parse_single_attribute(rest, attrs, classes)
    end
  end

  defp parse_single_attribute(rest, attrs, classes) do
    case scan_attr_name(rest) do
      {"", _after_name} -> :error
      {name, after_name} -> finish_single_attribute(name, after_name, attrs, classes)
    end
  end

  defp finish_single_attribute(name, after_name, attrs, classes) do
    case parse_attr_value(skip_ws(after_name)) do
      {:ok, val, tail} ->
        next_attrs = Map.put(attrs, name, val)
        next_classes = if name == "class", do: parse_classes(val), else: classes
        parse_attributes(tail, next_attrs, next_classes)

      :error ->
        :error
    end
  end

  defp parse_attr_value(<<?=, rest::binary>>) do
    case skip_ws(rest) do
      <<?", tail::binary>> -> scan_quoted_value(tail, "\"")
      <<?', tail::binary>> -> scan_quoted_value(tail, "'")
      "" -> :error
      unquoted -> scan_unquoted_value(unquoted)
    end
  end

  defp parse_attr_value(rest), do: {:ok, "", rest}

  defp scan_quoted_value(bin, quote_bin) do
    case :binary.match(bin, quote_bin) do
      {idx, 1} ->
        <<raw_val::binary-size(^idx), _q::binary-size(1), tail::binary>> = bin
        {:ok, decode_entities(raw_val), tail}

      :nomatch ->
        :error
    end
  end

  defp scan_unquoted_value(bin) do
    {raw_val, tail} = take_unquoted(bin, bin, 0)
    {:ok, decode_entities(raw_val), tail}
  end

  defp take_unquoted(<<ch, _::binary>> = rest, orig, len)
       when ch in [?\s, ?\t, ?\n, ?\r, ?>, ?/] do
    {binary_part(orig, 0, len), rest}
  end

  defp take_unquoted(<<_ch, rest::binary>>, orig, len) do
    take_unquoted(rest, orig, len + 1)
  end

  defp take_unquoted("", orig, len), do: {binary_part(orig, 0, len), ""}

  # -- Raw text scanning for <style> and <script> --

  defp scan_raw_text(rest, tag) do
    find_raw_close(rest, rest, 0, tag, byte_size(tag))
  end

  defp find_raw_close(current, orig, offset, tag, tag_len) do
    case :binary.match(current, "</") do
      :nomatch ->
        :error

      {idx, 2} ->
        after_slash_offset = offset + idx + 2
        after_slash = binary_part(orig, after_slash_offset, byte_size(orig) - after_slash_offset)

        case match_closing_raw_tag(after_slash, tag, tag_len) do
          {:ok, tail} ->
            {:ok, binary_part(orig, 0, offset + idx), tail}

          :no ->
            find_raw_close(after_slash, orig, after_slash_offset, tag, tag_len)
        end
    end
  end

  defp match_closing_raw_tag(bin, tag, tag_len) when byte_size(bin) > tag_len do
    <<candidate::binary-size(^tag_len), rest::binary>> = bin

    if downcase_ascii(candidate) == tag do
      case skip_ws(rest) do
        <<?>, tail::binary>> -> {:ok, tail}
        _ -> :no
      end
    else
      :no
    end
  end

  defp match_closing_raw_tag(_bin, _tag, _tag_len), do: :no

  # -- Entity decoding (single-pass with zero-copy fast path) --

  defp decode_entities(bin) do
    if :binary.match(bin, "&") == :nomatch do
      bin
    else
      bin |> do_decode_entities([]) |> Enum.reverse() |> IO.iodata_to_binary()
    end
  end

  defp do_decode_entities("", acc), do: acc

  defp do_decode_entities(rest, acc) do
    case :binary.match(rest, "&") do
      :nomatch ->
        [rest | acc]

      {idx, 1} ->
        <<prefix::binary-size(^idx), ?&, after_amp::binary>> = rest
        acc = if idx > 0, do: [prefix | acc], else: acc
        decode_single_entity(after_amp, acc)
    end
  end

  defp decode_single_entity(after_amp, acc) do
    case find_semicolon(after_amp, 0) do
      {:ok, semi_idx} ->
        <<name::binary-size(^semi_idx), ?;, tail::binary>> = after_amp
        resolve_entity_name(name, after_amp, tail, acc)

      :nomatch ->
        do_decode_entities(after_amp, ["&" | acc])
    end
  end

  defp resolve_entity_name(name, after_amp, tail, acc) do
    case lookup_entity(name) do
      {:ok, decoded} -> do_decode_entities(tail, [decoded | acc])
      :error -> do_decode_entities(after_amp, ["&" | acc])
    end
  end

  defp find_semicolon(<<?;, _::binary>>, idx) when idx > 0, do: {:ok, idx}
  defp find_semicolon(_bin, idx) when idx >= 12, do: :nomatch

  defp find_semicolon(<<ch, rest::binary>>, idx)
       when (ch >= ?a and ch <= ?z) or (ch >= ?A and ch <= ?Z) or
              (ch >= ?0 and ch <= ?9) or ch == ?# do
    find_semicolon(rest, idx + 1)
  end

  defp find_semicolon(_bin, _idx), do: :nomatch

  defp lookup_entity(<<"#", rest::binary>>), do: decode_numeric_entity(rest)

  defp lookup_entity(name) do
    case Map.fetch(@entities, name) do
      {:ok, _} = found -> found
      :error -> :error
    end
  end

  defp decode_numeric_entity(<<prefix, hex::binary>>) when prefix in [?x, ?X] do
    parse_codepoint(hex, 16)
  end

  defp decode_numeric_entity(dec), do: parse_codepoint(dec, 10)

  defp parse_codepoint(str, base) do
    case Integer.parse(str, base) do
      {cp, ""} when cp > 0 and cp <= 0x10FFFF and not (cp >= 0xD800 and cp <= 0xDFFF) ->
        {:ok, <<cp::utf8>>}

      _ ->
        :error
    end
  end

  # -- Low-level ASCII scanning helpers --

  defp skip_ws(<<ch, rest::binary>>) when ch in [?\s, ?\t, ?\n, ?\r], do: skip_ws(rest)
  defp skip_ws(rest), do: rest

  defp scan_ident(bin), do: scan_ident(bin, bin, 0, false)

  defp scan_ident(<<ch, rest::binary>>, orig, len, upper?)
       when (ch >= ?a and ch <= ?z) or (ch >= ?0 and ch <= ?9) or ch in [?-, ?_, ?:] do
    scan_ident(rest, orig, len + 1, upper?)
  end

  defp scan_ident(<<ch, rest::binary>>, orig, len, _upper?) when ch >= ?A and ch <= ?Z do
    scan_ident(rest, orig, len + 1, true)
  end

  defp scan_ident(rest, orig, len, false), do: {binary_part(orig, 0, len), rest}
  defp scan_ident(rest, orig, len, true), do: {downcase_ascii(binary_part(orig, 0, len)), rest}

  defp scan_attr_name(bin), do: scan_attr_name(bin, bin, 0, false)

  defp scan_attr_name(<<ch, _::binary>> = rest, orig, len, upper?)
       when ch in [?\s, ?\t, ?\n, ?\r, ?=, ?>, ?/, ?<, ?", ?'] do
    name = binary_part(orig, 0, len)
    {if(upper?, do: downcase_ascii(name), else: name), rest}
  end

  defp scan_attr_name(<<ch, rest::binary>>, orig, len, _upper?) when ch >= ?A and ch <= ?Z do
    scan_attr_name(rest, orig, len + 1, true)
  end

  defp scan_attr_name(<<_ch, rest::binary>>, orig, len, upper?) do
    scan_attr_name(rest, orig, len + 1, upper?)
  end

  defp scan_attr_name("", orig, len, upper?) do
    name = binary_part(orig, 0, len)
    {if(upper?, do: downcase_ascii(name), else: name), ""}
  end

  defp downcase_ascii(bin) do
    for <<ch <- bin>>, into: <<>> do
      if ch >= ?A and ch <= ?Z, do: <<ch + 32>>, else: <<ch>>
    end
  end

  defp parse_classes(""), do: []

  defp parse_classes(str) do
    if :binary.match(str, " ") == :nomatch and
         :binary.match(str, "\t") == :nomatch and
         :binary.match(str, "\n") == :nomatch and
         :binary.match(str, "\r") == :nomatch do
      [str]
    else
      str
      |> :binary.split([" ", "\t", "\n", "\r"], [:global, :trim_all])
      |> dedup_classes()
    end
  end

  defp dedup_classes([]), do: []
  defp dedup_classes([single]), do: [single]
  defp dedup_classes(many), do: Enum.uniq(many)
end
