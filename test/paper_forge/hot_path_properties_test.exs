defmodule PaperForge.HotPathPropertiesTest do
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias PaperForge.FontError
  alias PaperForge.Fonts.WinAnsi
  alias PaperForge.Serializer
  alias PaperForge.TextMetrics
  alias PaperForge.TextWrapper

  @win_ansi_specials %{
    0x20AC => 128,
    0x201A => 130,
    0x0192 => 131,
    0x201E => 132,
    0x2026 => 133,
    0x2020 => 134,
    0x2021 => 135,
    0x02C6 => 136,
    0x2030 => 137,
    0x0160 => 138,
    0x2039 => 139,
    0x0152 => 140,
    0x017D => 142,
    0x2018 => 145,
    0x2019 => 146,
    0x201C => 147,
    0x201D => 148,
    0x2022 => 149,
    0x2013 => 150,
    0x2014 => 151,
    0x02DC => 152,
    0x2122 => 153,
    0x0161 => 154,
    0x203A => 155,
    0x0153 => 156,
    0x017E => 158,
    0x0178 => 159
  }

  @win_ansi_special_codepoints Map.keys(@win_ansi_specials)
  @unicode_words ["café", "naïve", "résumé", "año", "piñata", "coöperate"]
  @whitespace_separators [" ", "  ", "\t", "\n", "\u00A0", "\u2003"]
  @name_special_bytes [?\s, ?#, ?%, ?(, ?), ?/, ?<, ?>, ?[, ?], ?{, ?}] ++
                        Enum.to_list(0..32) ++ Enum.to_list(127..255)

  property "WinAnsi.encode!/2 matches reference charlist encoder across ASCII, Latin-1, and specials" do
    text_gen = one_of([string(:ascii, max_length: 40), win_ansi_string_gen()])

    check all(text <- text_gen, max_runs: 200) do
      assert WinAnsi.encode!(text, :helvetica) == reference_win_ansi_encode(text)
    end
  end

  property "WinAnsi.encode!/2 raises FontError for unsupported Unicode codepoints" do
    unsupported_gen = one_of([integer(0x4E00..0x4E50), integer(0x0391..0x03A9)])

    check all(
            prefix <- win_ansi_string_gen(),
            unsupported <- unsupported_gen,
            suffix <- win_ansi_string_gen(),
            max_runs: 200
          ) do
      text = prefix <> <<unsupported::utf8>> <> suffix

      assert_raise FontError, fn ->
        WinAnsi.encode!(text, :helvetica)
      end
    end
  end

  property "Serializer.encode/1 literal strings match 8-pass String.replace reference" do
    escape_char = member_of(["\\", "(", ")", "\r", "\n", "\t", "\b", "\f"])

    chunk =
      frequency([
        {3, string(:ascii, min_length: 0, max_length: 12)},
        {2, escape_char}
      ])

    mixed_literal = map(list_of(chunk, max_length: 20), &Enum.join/1)
    control_ascii = map(list_of(integer(0..127), max_length: 25), &List.to_string/1)
    literal_gen = one_of([string(:ascii, max_length: 30), mixed_literal, control_ascii])

    check all(text <- literal_gen, max_runs: 200) do
      actual = text |> Serializer.encode() |> IO.iodata_to_binary()
      expected = "(" <> reference_escape_literal(text) <> ")"
      assert actual == expected
    end
  end

  property "Serializer.encode/1 PDF names match byte-by-byte reference" do
    name_byte =
      frequency([
        {4, integer(?!..?~)},
        {3, member_of(@name_special_bytes)}
      ])

    escaped_name_gen = map(list_of(name_byte, max_length: 32), &:binary.list_to_bin/1)
    regular_name_gen = string(:alphanumeric, max_length: 24)

    check all(name <- one_of([regular_name_gen, escaped_name_gen]), max_runs: 200) do
      actual = {:name, name} |> Serializer.encode() |> IO.iodata_to_binary()
      expected = "/" <> reference_escape_name(name)
      assert actual == expected
    end
  end

  property "TextWrapper.wrap/2 matches naive prefix-measurement reference" do
    word_gen =
      frequency([
        {4, string(:alphanumeric, min_length: 1, max_length: 10)},
        {2, member_of(@unicode_words)},
        {1, constant(String.duplicate("w", 30))}
      ])

    separator_gen = member_of(@whitespace_separators)
    segment_gen = map({word_gen, separator_gen}, fn {word, sep} -> word <> sep end)

    paragraph_gen =
      one_of([
        constant(""),
        map(list_of(segment_gen, max_length: 16), &Enum.join/1),
        map({list_of(segment_gen, max_length: 12), word_gen}, fn {segs, tail} ->
          Enum.join(segs) <> tail
        end)
      ])

    check all(
            text <- paragraph_gen,
            width <- integer(40..240),
            size <- member_of([8, 10, 12, 16]),
            font <- member_of([:helvetica, :times_roman, :courier]),
            hyphenate <- boolean(),
            max_runs: 200
          ) do
      opts = [width: width, size: size, font: font, hyphenate: hyphenate]
      assert TextWrapper.wrap(text, opts) == reference_wrap(text, opts)
    end
  end

  defp win_ansi_string_gen do
    codepoint =
      frequency([
        {3, integer(0..127)},
        {2, integer(160..255)},
        {2, member_of(@win_ansi_special_codepoints)}
      ])

    codepoint
    |> list_of(min_length: 0, max_length: 40)
    |> map(&List.to_string/1)
  end

  defp reference_win_ansi_encode(text) do
    text
    |> String.to_charlist()
    |> Enum.map(fn codepoint ->
      cond do
        codepoint < 128 or (codepoint >= 160 and codepoint <= 255) ->
          codepoint

        Map.has_key?(@win_ansi_specials, codepoint) ->
          Map.fetch!(@win_ansi_specials, codepoint)

        true ->
          raise ArgumentError, "unsupported codepoint: #{codepoint}"
      end
    end)
    |> :binary.list_to_bin()
  end

  defp reference_escape_literal(value) do
    value
    |> String.replace("\\", "\\\\")
    |> String.replace("(", "\\(")
    |> String.replace(")", "\\)")
    |> String.replace("\r", "\\r")
    |> String.replace("\n", "\\n")
    |> String.replace("\t", "\\t")
    |> String.replace("\b", "\\b")
    |> String.replace("\f", "\\f")
  end

  defp reference_escape_name(name) do
    name
    |> :binary.bin_to_list()
    |> Enum.map_join(fn byte ->
      if byte >= 33 and byte <= 126 and byte not in ~c"#%()/<>[]{}" do
        <<byte>>
      else
        "#" <> Base.encode16(<<byte>>, case: :upper)
      end
    end)
  end

  defp reference_wrap(text, opts) do
    width = Keyword.fetch!(opts, :width)
    font = Keyword.get(opts, :font, :helvetica)
    size = Keyword.get(opts, :size, 12)
    hyphenate = Keyword.get(opts, :hyphenate, false)

    text
    |> String.split("\n", trim: false)
    |> Enum.flat_map(&reference_wrap_paragraph(&1, width, font, size, hyphenate))
  end

  defp reference_wrap_paragraph("", _width, _font, _size, _hyphenate), do: [""]

  defp reference_wrap_paragraph(paragraph, width, font, size, hyphenate) do
    words = String.split(paragraph, ~r/\s+/u, trim: true)

    {lines_rev, current_line} =
      Enum.reduce(words, {[], nil}, fn word, state ->
        reference_append_word(state, word, width, font, size, hyphenate)
      end)

    case current_line do
      nil -> Enum.reverse(lines_rev)
      line -> Enum.reverse([line | lines_rev])
    end
  end

  defp reference_append_word({lines_rev, nil}, word, width, font, size, hyphenate) do
    reference_place_fresh_word(lines_rev, word, width, font, size, hyphenate)
  end

  defp reference_append_word({lines_rev, current_line}, word, width, font, size, hyphenate) do
    candidate = current_line <> " " <> word

    if TextMetrics.line_width(candidate, font: font, size: size) <= width do
      {lines_rev, candidate}
    else
      reference_place_fresh_word(
        [current_line | lines_rev],
        word,
        width,
        font,
        size,
        hyphenate
      )
    end
  end

  defp reference_place_fresh_word(lines_rev, word, width, font, size, hyphenate) do
    if TextMetrics.line_width(word, font: font, size: size) <= width do
      {lines_rev, word}
    else
      [last | earlier_rev] =
        word
        |> reference_split_long_word(width, font, size, hyphenate)
        |> Enum.reverse()

      {earlier_rev ++ lines_rev, last}
    end
  end

  defp reference_split_long_word(word, width, font, size, hyphenate) do
    suffix = if hyphenate, do: "-", else: ""

    {parts_rev, current} =
      word
      |> String.graphemes()
      |> Enum.reduce({[], ""}, fn grapheme, {acc, line} ->
        cond do
          line == "" ->
            {acc, grapheme}

          TextMetrics.line_width(line <> grapheme <> suffix, font: font, size: size) <= width ->
            {acc, line <> grapheme}

          true ->
            {[line <> suffix | acc], grapheme}
        end
      end)

    if current == "" do
      Enum.reverse(parts_rev)
    else
      Enum.reverse([current | parts_rev])
    end
  end
end
