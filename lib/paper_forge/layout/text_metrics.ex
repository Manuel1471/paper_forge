defmodule PaperForge.TextMetrics do
  @moduledoc """
  Measures text using the metrics of the standard PDF fonts.

  Measurements are returned in PDF points.
  """

  alias PaperForge.Fonts.Builtin
  alias PaperForge.Fonts.Metrics
  alias PaperForge.Fonts.TrueType
  alias PaperForge.PerformanceCache

  @default_font :helvetica
  @default_size 12

  @type alignment ::
          :left
          | :center
          | :right

  @typep wrap_font ::
           {:table, tuple(), non_neg_integer()}
           | atom()
           | PaperForge.Font.t()

  @doc """
  Returns the width of a text string in PDF points.

  When the string contains multiple lines, the width of the longest
  line is returned.

  ## Examples

      PaperForge.TextMetrics.width(
        "Hello",
        font: :helvetica,
        size: 12
      )
  """
  @spec width(binary(), keyword()) :: float()
  def width(text, options \\ [])
      when is_binary(text) and is_list(options) do
    font = font_option(options)

    size =
      Keyword.get(
        options,
        :size,
        @default_size
      )

    kerning = Keyword.get(options, :kerning, false)

    resolved = resolve_width_table(font)
    validate_size!(size)
    validate_kerning!(kerning)

    if :binary.match(text, "\n") == :nomatch do
      line_width_validated(text, font, resolved, size, kerning)
    else
      text
      |> :binary.split("\n", [:global])
      |> Enum.reduce(0.0, fn line, acc ->
        max(acc, line_width_validated(line, font, resolved, size, kerning))
      end)
    end
  end

  @doc """
  Returns the width of one line of text in PDF points.
  """
  @spec line_width(binary(), keyword()) :: float()
  def line_width(text, options \\ [])
      when is_binary(text) and is_list(options) do
    font = font_option(options)

    size =
      Keyword.get(
        options,
        :size,
        @default_size
      )

    kerning = Keyword.get(options, :kerning, false)

    resolved = resolve_width_table(font)
    validate_size!(size)
    validate_kerning!(kerning)

    line_width_validated(text, font, resolved, size, kerning)
  end

  @doc """
  Calculates the final X coordinate for horizontally aligned text.

  The provided `x` and `container_width` define the horizontal box.

  ## Examples

      PaperForge.TextMetrics.aligned_x(
        "Centered",
        72,
        450,
        align: :center,
        font: :helvetica,
        size: 18
      )
  """
  @spec aligned_x(
          binary(),
          number(),
          number(),
          keyword()
        ) :: float()
  def aligned_x(
        text,
        x,
        container_width,
        options \\ []
      )
      when is_binary(text) and
             is_number(x) and
             is_number(container_width) and
             is_list(options) do
    align =
      Keyword.get(
        options,
        :align,
        :left
      )

    validate_alignment!(align)
    validate_container_width!(container_width)

    case align do
      :left ->
        font = font_option(options)
        size = Keyword.get(options, :size, @default_size)
        kerning = Keyword.get(options, :kerning, false)
        validate_font!(font)
        validate_size!(size)
        validate_kerning!(kerning)
        x * 1.0

      :center ->
        text_width = line_width(text, options)
        x + (container_width - text_width) / 2

      :right ->
        text_width = line_width(text, options)
        x + container_width - text_width
    end
  end

  @doc false
  @spec prepare_wrap(keyword()) :: {wrap_font(), number(), integer()}
  def prepare_wrap(options) when is_list(options) do
    font = font_option(options)
    size = Keyword.get(options, :size, @default_size)

    resolved = resolve_width_table(font)
    validate_size!(size)

    case resolved do
      {:ok, table, fallback} ->
        {{:table, table, fallback}, size, elem(table, ?\s)}

      :truetype ->
        {font, size, truetype_glyph_width(font, ?\s)}
    end
  end

  @doc false
  @spec em_width(binary(), wrap_font()) :: integer()
  def em_width(text, {:table, table, fallback}) when is_binary(text) do
    measure_utf8_table(text, table, fallback, 0)
  end

  def em_width(text, font) when is_binary(text) do
    measure_utf8(text, font)
  end

  defp line_width_validated(text, font, resolved, size, kerning) do
    if text == "" or byte_size(text) > 4_096 do
      measured_width(text, font, resolved, size, kerning)
    else
      cache_key =
        if kerning do
          {font_cache_id(font), size, :kern, text}
        else
          {font_cache_id(font), size, text}
        end

      PerformanceCache.fetch(
        :text_width,
        cache_key,
        fn -> measured_width(text, font, resolved, size, kerning) end,
        2_048
      )
    end
  end

  defp font_option(options) do
    case Keyword.get(options, :font_instance) do
      nil ->
        Keyword.get(options, :font, @default_font)

      font_instance ->
        font_instance
    end
  end

  defp validate_font!(%PaperForge.Font{kind: :truetype}) do
    :ok
  end

  defp validate_font!(%PaperForge.Font{kind: :builtin, key: font_key}) do
    validate_font!(font_key)
  end

  defp validate_font!(font) do
    case Metrics.width_table(font) do
      {:ok, _table, _fallback} ->
        :ok

      :error ->
        Builtin.fetch!(font)
        :ok
    end
  end

  defp resolve_width_table(%PaperForge.Font{kind: :truetype}), do: :truetype

  defp resolve_width_table(%PaperForge.Font{kind: :builtin, key: font_key}),
    do: resolve_width_table(font_key)

  defp resolve_width_table(font) do
    case Metrics.width_table(font) do
      {:ok, _table, _fallback} = ok -> ok
      :error -> Builtin.fetch!(font)
    end
  end

  defp truetype_glyph_width(%PaperForge.Font{kind: :truetype} = font, codepoint) do
    case TrueType.glyph_id(font, codepoint) do
      {:ok, glyph_id} ->
        TrueType.pdf_width(font, glyph_id)

      :error ->
        0
    end
  end

  defp font_cache_id(%PaperForge.Font{metrics_id: metrics_id}), do: metrics_id
  defp font_cache_id(font), do: {:builtin, font}

  defp measure_utf8_resolved(text, font, resolved, true) do
    case font do
      %PaperForge.Font{kind: :truetype, kerning_pairs: pairs}
      when is_map(pairs) and map_size(pairs) > 0 ->
        measure_utf8_truetype_kerned(text, font, nil, 0)

      _ ->
        measure_utf8_resolved(text, font, resolved, false)
    end
  end

  defp measure_utf8_resolved(text, _font, {:ok, table, fallback}, false) do
    measure_utf8_table(text, table, fallback, 0)
  end

  defp measure_utf8_resolved(text, font, :truetype, false) do
    measure_utf8_truetype(text, font, 0)
  end

  defp measure_utf8(text, font) do
    case resolve_width_table(font) do
      {:ok, table, fallback} ->
        measure_utf8_table(text, table, fallback, 0)

      :truetype ->
        measure_utf8_truetype(text, font, 0)
    end
  end

  defp measure_utf8_table(<<>>, _table, _fallback, total), do: total

  defp measure_utf8_table(<<b1, b2, b3, b4, rest::binary>>, table, fallback, total)
       when b1 < 128 and b2 < 128 and b3 < 128 and b4 < 128 do
    measure_utf8_table(
      rest,
      table,
      fallback,
      total + elem(table, b1) + elem(table, b2) + elem(table, b3) + elem(table, b4)
    )
  end

  defp measure_utf8_table(<<byte, rest::binary>>, table, fallback, total)
       when byte < 128 do
    measure_utf8_table(rest, table, fallback, total + elem(table, byte))
  end

  defp measure_utf8_table(<<codepoint::utf8, rest::binary>>, table, fallback, total) do
    width = if codepoint < 256, do: elem(table, codepoint), else: fallback
    measure_utf8_table(rest, table, fallback, total + width)
  end

  defp measure_utf8_truetype(<<>>, _font, total), do: total

  defp measure_utf8_truetype(<<codepoint::utf8, rest::binary>>, font, total) do
    measure_utf8_truetype(rest, font, total + truetype_glyph_width(font, codepoint))
  end

  defp measure_utf8_truetype_kerned(<<>>, _font, _prev_cp, total), do: total

  defp measure_utf8_truetype_kerned(<<codepoint::utf8, rest::binary>>, font, nil, total) do
    width = truetype_glyph_width(font, codepoint)
    measure_utf8_truetype_kerned(rest, font, codepoint, total + width)
  end

  defp measure_utf8_truetype_kerned(<<codepoint::utf8, rest::binary>>, font, prev_cp, total) do
    width = truetype_glyph_width(font, codepoint)
    kern = TrueType.kerning_adjustment(font, prev_cp, codepoint)
    measure_utf8_truetype_kerned(rest, font, codepoint, total + width + kern)
  end

  defp measured_width(text, font, resolved, size, kerning) do
    measure_utf8_resolved(text, font, resolved, kerning) * size / 1000
  end

  defp validate_size!(size)
       when is_number(size) and size > 0 do
    :ok
  end

  defp validate_size!(size) do
    raise ArgumentError,
          "font size must be greater than zero, received: #{inspect(size)}"
  end

  defp validate_container_width!(width)
       when width >= 0 do
    :ok
  end

  defp validate_container_width!(width) do
    raise ArgumentError,
          "container width must be non-negative, received: #{inspect(width)}"
  end

  defp validate_alignment!(alignment)
       when alignment in [:left, :center, :right] do
    :ok
  end

  defp validate_alignment!(alignment) do
    raise ArgumentError,
          "unsupported text alignment #{inspect(alignment)}. " <>
            "Expected :left, :center, or :right"
  end

  defp validate_kerning!(kerning) when is_boolean(kerning), do: :ok

  defp validate_kerning!(kerning) do
    raise ArgumentError,
          "kerning must be a boolean, received: #{inspect(kerning)}"
  end
end
