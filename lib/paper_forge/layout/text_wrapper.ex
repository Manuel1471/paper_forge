defmodule PaperForge.TextWrapper do
  @moduledoc """
  Wraps text into lines that fit within a maximum width.

  Text width is calculated using `PaperForge.TextMetrics`.
  Manual line breaks are preserved.
  """

  alias PaperForge.Layout.KnuthPlass
  alias PaperForge.TextMetrics

  @ascii_whitespace [" ", "\t", "\r", "\n", "\v", "\f"]

  @type line_breaking :: :greedy | :knuth_plass
  @type hyphenate_option :: boolean() | :en | :es | :fr | :de | :pt

  @type option ::
          {:width, number()}
          | {:font, atom()}
          | {:font_instance, PaperForge.Font.t() | nil}
          | {:size, number()}
          | {:hyphenate, hyphenate_option()}
          | {:line_breaking, line_breaking()}
          | {:tolerance, number()}

  @doc """
  Splits a string into lines that do not exceed the requested width.

  ## Examples

      PaperForge.TextWrapper.wrap(
        "PaperForge generates PDF documents directly in Elixir",
        width: 200,
        font: :helvetica,
        size: 12
      )
  """
  @spec wrap(binary(), [option()]) :: [binary()]
  def wrap(text, options)
      when is_binary(text) and is_list(options) do
    case Keyword.get(options, :line_breaking, :greedy) do
      :greedy ->
        wrap_greedy(text, options)

      :knuth_plass ->
        KnuthPlass.wrap(text, options)

      other ->
        raise ArgumentError,
              "unsupported line_breaking mode #{inspect(other)}. " <>
                "Expected :greedy or :knuth_plass"
    end
  end

  @doc false
  @spec prepare(keyword()) :: {term(), number(), integer(), boolean()}
  def prepare(options) when is_list(options) do
    {font, size, space_em} = TextMetrics.prepare_wrap(options)
    hyphenate? = Keyword.get(options, :hyphenate, false) != false
    {font, size, space_em, hyphenate?}
  end

  @doc false
  @spec wrap_prepared(binary(), number(), {term(), number(), integer(), boolean()}) :: [binary()]
  def wrap_prepared(text, width, {font, size, space_em, hyphenate?})
      when is_binary(text) and is_number(width) and width > 0 do
    case fast_single_line_wrap(text, font, size, width) do
      {:ok, lines} ->
        lines

      :fallback ->
        ctx = %{
          width: width,
          font: font,
          size: size,
          space_em: space_em,
          hyphenate?: hyphenate?
        }

        if :binary.match(text, "\n") == :nomatch do
          wrap_paragraph(text, ctx)
        else
          text
          |> :binary.split("\n", [:global])
          |> Enum.flat_map(&wrap_paragraph_fast(&1, ctx))
        end
    end
  end

  defp wrap_greedy(text, options) do
    width = Keyword.fetch!(options, :width)
    validate_width!(width)
    wrap_prepared(text, width, prepare(options))
  end

  defp fast_single_line_wrap("", _font, _size, _width), do: {:ok, [""]}

  defp fast_single_line_wrap(
         <<byte, rest::binary>> = text,
         {:table, table, _fallback},
         size,
         width
       )
       when byte > 32 and byte < 128 do
    case scan_clean_ascii_em(rest, table, elem(table, byte), false) do
      {:ok, total_em} when total_em * size / 1000 <= width ->
        {:ok, [text]}

      _ ->
        :fallback
    end
  end

  defp fast_single_line_wrap(_text, _font, _size, _width), do: :fallback

  defp scan_clean_ascii_em(<<>>, _table, _total, true), do: :fallback
  defp scan_clean_ascii_em(<<>>, _table, total, false), do: {:ok, total}

  defp scan_clean_ascii_em(<<b1, b2, b3, b4, rest::binary>>, table, total, _prev_space)
       when b1 > 32 and b1 < 128 and b2 > 32 and b2 < 128 and b3 > 32 and b3 < 128 and b4 > 32 and
              b4 < 128 do
    scan_clean_ascii_em(
      rest,
      table,
      total + elem(table, b1) + elem(table, b2) + elem(table, b3) + elem(table, b4),
      false
    )
  end

  defp scan_clean_ascii_em(<<?\s, rest::binary>>, table, total, false) do
    scan_clean_ascii_em(rest, table, total + elem(table, ?\s), true)
  end

  defp scan_clean_ascii_em(<<byte, rest::binary>>, table, total, _prev_space)
       when byte > 32 and byte < 128 do
    scan_clean_ascii_em(rest, table, total + elem(table, byte), false)
  end

  defp scan_clean_ascii_em(_rest, _table, _total, _prev_space), do: :fallback

  defp wrap_paragraph_fast(paragraph, ctx) do
    case fast_single_line_wrap(paragraph, ctx.font, ctx.size, ctx.width) do
      {:ok, lines} -> lines
      :fallback -> wrap_paragraph(paragraph, ctx)
    end
  end

  defp wrap_paragraph("", _ctx), do: [""]

  defp wrap_paragraph(paragraph, ctx) do
    paragraph
    |> split_words()
    |> wrap_words(ctx)
  end

  defp split_words(paragraph) do
    if ascii_only?(paragraph) do
      :binary.split(paragraph, @ascii_whitespace, [:global, :trim_all])
    else
      String.split(paragraph, ~r/\s+/u, trim: true)
    end
  end

  defp ascii_only?(<<>>), do: true

  defp ascii_only?(<<b1, b2, b3, b4, rest::binary>>)
       when b1 < 128 and b2 < 128 and b3 < 128 and b4 < 128,
       do: ascii_only?(rest)

  defp ascii_only?(<<byte, rest::binary>>) when byte < 128, do: ascii_only?(rest)
  defp ascii_only?(_binary), do: false

  defp wrap_words(words, ctx) do
    {completed_reversed, current_reversed, _current_em} =
      Enum.reduce(words, {[], [], 0}, fn word, state ->
        append_word(state, word, ctx)
      end)

    case current_reversed do
      [] -> Enum.reverse(completed_reversed)
      _ -> Enum.reverse([join_words_reversed(current_reversed) | completed_reversed])
    end
  end

  defp append_word({completed_reversed, [], _current_em}, word, ctx) do
    place_word_on_fresh_line(completed_reversed, word, ctx)
  end

  defp append_word({completed_reversed, current_reversed, current_em}, word, ctx) do
    word_em = TextMetrics.em_width(word, ctx.font)
    candidate_em = current_em + ctx.space_em + word_em

    if em_fits?(candidate_em, ctx) do
      {completed_reversed, [word | current_reversed], candidate_em}
    else
      completed_line = join_words_reversed(current_reversed)
      place_word_on_fresh_line([completed_line | completed_reversed], word, word_em, ctx)
    end
  end

  defp place_word_on_fresh_line(completed_reversed, word, ctx) do
    word_em = TextMetrics.em_width(word, ctx.font)
    place_word_on_fresh_line(completed_reversed, word, word_em, ctx)
  end

  defp place_word_on_fresh_line(completed_reversed, word, word_em, ctx) do
    if em_fits?(word_em, ctx) do
      {completed_reversed, [word], word_em}
    else
      [last_part | earlier_reversed] = word |> split_long_word(ctx) |> Enum.reverse()
      last_em = TextMetrics.em_width(last_part, ctx.font)
      {earlier_reversed ++ completed_reversed, [last_part], last_em}
    end
  end

  defp join_words_reversed([word]), do: word

  defp join_words_reversed(words_reversed) do
    words_reversed
    |> Enum.reverse()
    |> Enum.intersperse(" ")
    |> IO.iodata_to_binary()
  end

  defp split_long_word(word, ctx) do
    dash_em = if ctx.hyphenate?, do: TextMetrics.em_width("-", ctx.font), else: 0

    {completed_reversed, current_reversed, _current_em} =
      word
      |> String.graphemes()
      |> Enum.reduce({[], [], 0}, fn grapheme, {completed, current, current_em} ->
        grapheme_em = TextMetrics.em_width(grapheme, ctx.font)

        cond do
          current == [] ->
            {completed, [grapheme], grapheme_em}

          em_fits?(current_em + grapheme_em + dash_em, ctx) ->
            {completed, [grapheme | current], current_em + grapheme_em}

          true ->
            previous = finalize_split_part(current, ctx.hyphenate?)
            {[previous | completed], [grapheme], grapheme_em}
        end
      end)

    case current_reversed do
      [] ->
        Enum.reverse(completed_reversed)

      _ ->
        last = current_reversed |> Enum.reverse() |> IO.iodata_to_binary()
        Enum.reverse([last | completed_reversed])
    end
  end

  defp finalize_split_part(graphemes_reversed, true) do
    ["-" | graphemes_reversed] |> Enum.reverse() |> IO.iodata_to_binary()
  end

  defp finalize_split_part(graphemes_reversed, false) do
    graphemes_reversed |> Enum.reverse() |> IO.iodata_to_binary()
  end

  defp em_fits?(em, %{size: size, width: width}) do
    em * size / 1000 <= width
  end

  defp validate_width!(width)
       when is_number(width) and width > 0 do
    :ok
  end

  defp validate_width!(width) do
    raise ArgumentError,
          "text wrapping width must be greater than zero, received: " <>
            inspect(width)
  end
end
