defmodule PaperForge.Graphics.Text do
  @moduledoc """
  Builds PDF text drawing commands.

  Supports:

  - standard PDF fonts;
  - font size;
  - text color;
  - left, center, right, and justified alignment;
  - positioning inside a defined width.
  """

  alias PaperForge.Color
  alias PaperForge.Font
  alias PaperForge.FontError
  alias PaperForge.Fonts.Bidi
  alias PaperForge.Fonts.Builtin
  alias PaperForge.Fonts.TrueType
  alias PaperForge.Fonts.WinAnsi
  alias PaperForge.Graphics
  alias PaperForge.Serializer
  alias PaperForge.TextMetrics

  @default_size 12
  @default_alignment :left
  @default_direction :ltr
  @default_color Color.black()

  defguardp is_plain_pdf_ascii(byte)
            when byte >= 32 and byte <= 126 and byte != ?( and byte != ?) and byte != ?\\

  @win_ansi_fonts [
    :helvetica,
    :helvetica_bold,
    :helvetica_oblique,
    :helvetica_bold_oblique,
    :times_roman,
    :times_bold,
    :times_italic,
    :times_bold_italic,
    :courier,
    :courier_bold,
    :courier_oblique,
    :courier_bold_oblique
  ]

  @empty_options {
    :missing,
    :missing,
    :missing,
    :missing,
    :missing,
    :missing,
    :missing,
    :missing,
    :missing,
    :missing,
    :missing,
    :missing,
    :missing
  }

  @type option ::
          {:x, number()}
          | {:y, number()}
          | {:size, number()}
          | {:font, atom()}
          | {:font_instance, Font.t()}
          | {:resource_name, binary()}
          | {:color, Color.t()}
          | {:width, number()}
          | {:align, :left | :center | :right | :justify}
          | {:direction, :ltr | :rtl | :auto}
          | {:kerning, boolean()}
          | {:ligatures, boolean()}

  @doc """
  Generates the PDF commands required to draw one line of text.

  Required options:

  - `:x`
  - `:y`
  - `:font`
  - `:resource_name`

  Optional options:

  - `:size`, defaults to `12`
  - `:color`, defaults to black
  - `:width`
  - `:align`, defaults to `:left`
  - `:direction`, defaults to `:ltr` (`:ltr`, `:rtl`, or `:auto`)
  - `:kerning`, defaults to `false` (emits `TJ` kerning adjustments for embedded TrueType/OpenType fonts)
  - `:ligatures`, defaults to `false` (applies OpenType `GSUB` ligatures for embedded TrueType/OpenType fonts)

  When `:width` is provided, the final X coordinate is calculated
  according to `:align`.

  ## Example

      PaperForge.Graphics.Text.command(
        "Centered title",
        x: 72,
        y: 740,
        width: 450,
        align: :center,
        font: :helvetica_bold,
        resource_name: "F2",
        size: 24
      )
  """
  @spec command(binary(), [option()]) :: iodata()
  def command(text, options)
      when is_binary(text) and is_list(options) do
    {x, y, font, font_instance, resource_name, size, color, width, alignment, direction,
     _multiline, kerning, ligatures} = parsed = parse_options(options)

    validate_parsed_options!(parsed)

    resolved_font_instance = resolve_default(font_instance, nil)
    resolved_size = resolve_default(size, @default_size)
    resolved_color = resolve_default(color, @default_color)
    resolved_width = resolve_default(width, nil)
    resolved_alignment = resolve_default(alignment, @default_alignment)
    resolved_direction = resolve_default(direction, @default_direction)
    resolved_kerning = resolve_default(kerning, false)
    resolved_ligatures = resolve_default(ligatures, false)

    if resolved_kerning or resolved_ligatures do
      command_shaped(
        text,
        x,
        y,
        {font, resolved_font_instance, resource_name},
        resolved_size,
        resolved_color,
        {resolved_width, resolved_alignment, resolved_direction, resolved_kerning,
         resolved_ligatures}
      )
    else
      command_direct(
        text,
        x,
        y,
        {font, resolved_font_instance, resource_name},
        resolved_size,
        resolved_color,
        {resolved_width, resolved_alignment, resolved_direction}
      )
    end
  end

  @doc false
  @spec command_direct(
          binary(),
          number(),
          number(),
          {atom(), Font.t() | nil, binary()},
          number(),
          Color.t(),
          {number() | nil, :left | :center | :right | :justify, :ltr | :rtl | :auto}
        ) :: iodata()
  def command_direct(
        text,
        x,
        y,
        {font, font_instance, resource_name},
        size,
        %Color{space: :gray, components: [0]},
        {_width, :left, :ltr}
      )
      when font in @win_ansi_fonts and
             (is_nil(font_instance) or font_instance.kind == :builtin) do
    if plain_pdf_ascii?(text) do
      [
        "q\n0 g\nBT\n/",
        resource_name,
        " ",
        encode_number(size),
        " Tf\n1 0 0 1 ",
        encode_number(x),
        " ",
        encode_number(y),
        " Tm\n(",
        text,
        ") Tj\nET\nQ"
      ]
    else
      encoded_text =
        text
        |> WinAnsi.encode!(font)
        |> Serializer.encode()

      [
        "q\n0 g\nBT\n/",
        resource_name,
        " ",
        encode_number(size),
        " Tf\n1 0 0 1 ",
        encode_number(x),
        " ",
        encode_number(y),
        " Tm\n",
        encoded_text,
        " Tj\nET\nQ"
      ]
    end
  end

  def command_direct(
        text,
        x,
        y,
        {font, font_instance, resource_name},
        size,
        color,
        {_width, :left, :ltr}
      ) do
    encoded_text = encode_serialized_text(text, font, font_instance)

    [
      "q\n",
      Graphics.fill_color(color),
      "\nBT\n/",
      resource_name,
      " ",
      encode_number(size),
      " Tf\n1 0 0 1 ",
      encode_number(x),
      " ",
      encode_number(y),
      " Tm\n",
      encoded_text,
      " Tj\nET\nQ"
    ]
  end

  def command_direct(
        text,
        x,
        y,
        {font, font_instance, resource_name},
        size,
        color,
        {width, alignment, direction}
      ) do
    visual_text =
      if direction == :ltr do
        text
      else
        Bidi.reorder(text, direction)
      end

    metric_font = font_instance || font

    final_x =
      calculate_x(
        visual_text,
        x,
        width,
        alignment,
        metric_font,
        size
      )

    encoded_text =
      encode_serialized_text(
        visual_text,
        font,
        font_instance
      )

    word_spacing = word_spacing(visual_text, width, alignment, metric_font, size)

    [
      "q\n",
      Graphics.fill_color(color),
      "\nBT\n/",
      resource_name,
      " ",
      encode_number(size),
      " Tf\n",
      maybe_word_spacing(word_spacing),
      "1 0 0 1 ",
      encode_number(final_x),
      " ",
      encode_number(y),
      " Tm\n",
      encoded_text,
      " Tj\nET\nQ"
    ]
  end

  defp encode_number(value) when is_integer(value), do: Integer.to_string(value)
  defp encode_number(value) when is_float(value), do: Serializer.encode_float(value)

  defp command_shaped(
         text,
         x,
         y,
         {font, font_instance, resource_name},
         size,
         color,
         {width, alignment, direction, kerning?, ligatures?}
       ) do
    visual_text =
      if direction == :ltr do
        text
      else
        Bidi.reorder(text, direction)
      end

    metric_font = font_instance || font

    final_x =
      calculate_x_with_kerning(
        visual_text,
        x,
        width,
        alignment,
        metric_font,
        size,
        kerning?
      )

    text_operator =
      encode_text_operator(
        visual_text,
        font,
        font_instance,
        kerning?,
        ligatures?
      )

    word_spacing =
      word_spacing_with_kerning(visual_text, width, alignment, metric_font, size, kerning?)

    [
      "q\n",
      Graphics.fill_color(color),
      "\n",
      "BT\n",
      "/",
      resource_name,
      " ",
      Serializer.encode(size),
      " Tf\n",
      maybe_word_spacing(word_spacing),
      "1 0 0 1 ",
      Serializer.encode(final_x),
      " ",
      Serializer.encode(y),
      " Tm\n",
      text_operator,
      "ET\n",
      "Q"
    ]
  end

  defp encode_text_operator(text, font_key, %Font{kind: :truetype} = font, kerning?, ligatures?) do
    encode_shaped_truetype(text, font_key, font, kerning?, ligatures?)
  end

  defp encode_text_operator(text, font_key, font_instance, _kerning?, _ligatures?) do
    [encode_serialized_text(text, font_key, font_instance), " Tj\n"]
  end

  defp encode_shaped_truetype(text, font_key, font, kerning?, ligatures?) do
    pairs = text_to_gid_cid_pairs(text, font_key, font)
    gid_cid_pairs = apply_ligatures_if_enabled(pairs, font, ligatures?)
    kerning_pairs = font.kerning_pairs || %{}
    units_per_em = font.units_per_em

    if kerning? and is_map(kerning_pairs) and map_size(kerning_pairs) > 0 and
         is_integer(units_per_em) and units_per_em > 0 do
      encode_kerned_operator(gid_cid_pairs, kerning_pairs, units_per_em)
    else
      encode_unadjusted_operator(gid_cid_pairs)
    end
  end

  defp text_to_gid_cid_pairs(text, font_key, font) do
    for <<codepoint::utf8 <- text>> do
      case TrueType.glyph_id(font, codepoint) do
        {:ok, glyph_id} ->
          {glyph_id, Map.fetch!(font.unicode_to_cid, codepoint)}

        :error ->
          raise FontError, {:missing_glyph, font_key, codepoint}
      end
    end
  end

  defp apply_ligatures_if_enabled(pairs, font, true) do
    ligatures = Map.get(font, :ligatures, %{})

    if is_map(ligatures) and map_size(ligatures) > 0 do
      gids = Enum.map(pairs, &elem(&1, 0))
      local_gid_to_cid = Map.new(pairs)
      shaped_gids = TrueType.apply_ligatures(font, gids)

      Enum.map(shaped_gids, fn gid ->
        {gid, resolve_cid_for_gid(font, gid, local_gid_to_cid)}
      end)
    else
      pairs
    end
  end

  defp apply_ligatures_if_enabled(pairs, _font, false), do: pairs

  defp resolve_cid_for_gid(font, gid, local_gid_to_cid) do
    case Map.get(local_gid_to_cid, gid) do
      nil ->
        lookup_font_cid_for_gid(font.gid_to_codepoints, gid)

      cid ->
        cid
    end
  end

  defp lookup_font_cid_for_gid(gid_to_codepoints, gid) when is_map(gid_to_codepoints) do
    case Map.get(gid_to_codepoints, gid) do
      [{_codepoint, cid} | _] -> cid
      _ -> gid
    end
  end

  defp lookup_font_cid_for_gid(_gid_to_codepoints, gid), do: gid

  defp encode_unadjusted_operator(gid_cid_pairs) do
    glyph_data =
      for {_gid, cid} <- gid_cid_pairs, into: <<>> do
        <<cid::16-big>>
      end

    [Serializer.encode({:hex_string, glyph_data}), " Tj\n"]
  end

  defp encode_kerned_operator([], _kerning_pairs, _units_per_em) do
    [Serializer.encode({:hex_string, <<>>}), " Tj\n"]
  end

  defp encode_kerned_operator([{first_gid, first_cid} | rest], kerning_pairs, units_per_em) do
    {tokens, has_kern?} =
      build_tj_tokens(
        rest,
        first_gid,
        <<first_cid::16-big>>,
        kerning_pairs,
        units_per_em,
        [],
        false
      )

    if has_kern? do
      ["[", Enum.intersperse(tokens, " "), "] TJ\n"]
    else
      [tokens, " Tj\n"]
    end
  end

  defp build_tj_tokens([], _prev_gid, current_run, _kerning_pairs, _units_per_em, acc, has_kern?) do
    tokens = Enum.reverse([Serializer.encode({:hex_string, current_run}) | acc])
    {tokens, has_kern?}
  end

  defp build_tj_tokens(
         [{gid, cid} | rest],
         prev_gid,
         current_run,
         kerning_pairs,
         units_per_em,
         acc,
         has_kern?
       ) do
    kern_funits = Map.get(kerning_pairs, {prev_gid, gid}, 0)
    adj = if kern_funits == 0, do: 0, else: -round(kern_funits * 1000 / units_per_em)

    if adj == 0 do
      build_tj_tokens(
        rest,
        gid,
        <<current_run::binary, cid::16-big>>,
        kerning_pairs,
        units_per_em,
        acc,
        has_kern?
      )
    else
      acc = [Integer.to_string(adj), Serializer.encode({:hex_string, current_run}) | acc]

      build_tj_tokens(
        rest,
        gid,
        <<cid::16-big>>,
        kerning_pairs,
        units_per_em,
        acc,
        true
      )
    end
  end

  defp encode_serialized_text(
         text,
         font_key,
         %Font{kind: :truetype} = font
       ) do
    glyph_data =
      for <<codepoint::utf8 <- text>>, into: <<>> do
        case TrueType.glyph_id(font, codepoint) do
          {:ok, _glyph_id} ->
            <<Map.fetch!(font.unicode_to_cid, codepoint)::16-big>>

          :error ->
            raise FontError, {:missing_glyph, font_key, codepoint}
        end
      end

    Serializer.encode({:hex_string, glyph_data})
  end

  defp encode_serialized_text(text, font_key, _font_instance)
       when font_key in @win_ansi_fonts do
    encode_builtin_literal(text, font_key)
  end

  defp encode_serialized_text(text, font_key, _font_instance) do
    case Builtin.fetch!(font_key).encoding do
      :win_ansi ->
        encode_builtin_literal(text, font_key)

      :builtin ->
        if plain_pdf_ascii?(text) do
          [?(, text, ?)]
        else
          Serializer.encode(text)
        end
    end
  end

  defp encode_builtin_literal(text, font_key) do
    if plain_pdf_ascii?(text) do
      [?(, text, ?)]
    else
      text
      |> WinAnsi.encode!(font_key)
      |> Serializer.encode()
    end
  end

  @doc false
  @spec plain_pdf_ascii?(binary()) :: boolean()
  def plain_pdf_ascii?(<<a, b, c, d, e, f, g, h, rest::binary>>)
      when is_plain_pdf_ascii(a) and is_plain_pdf_ascii(b) and
             is_plain_pdf_ascii(c) and is_plain_pdf_ascii(d) and
             is_plain_pdf_ascii(e) and is_plain_pdf_ascii(f) and
             is_plain_pdf_ascii(g) and is_plain_pdf_ascii(h),
      do: plain_pdf_ascii?(rest)

  def plain_pdf_ascii?(<<a, b, c, d, rest::binary>>)
      when is_plain_pdf_ascii(a) and is_plain_pdf_ascii(b) and
             is_plain_pdf_ascii(c) and is_plain_pdf_ascii(d),
      do: plain_pdf_ascii?(rest)

  def plain_pdf_ascii?(<<byte, rest::binary>>)
      when is_plain_pdf_ascii(byte),
      do: plain_pdf_ascii?(rest)

  def plain_pdf_ascii?(<<>>), do: true
  def plain_pdf_ascii?(_binary), do: false

  defp calculate_x(_text, x, _width, :left, _font, _size), do: x

  defp calculate_x(_text, x, _width, :justify, _font, _size), do: x

  defp calculate_x(
         _text,
         _x,
         nil,
         alignment,
         _font,
         _size
       )
       when alignment in [:center, :right] do
    raise ArgumentError,
          "text width is required when using #{inspect(alignment)} alignment"
  end

  defp calculate_x(
         text,
         x,
         width,
         alignment,
         font,
         size
       ) do
    TextMetrics.aligned_x(
      text,
      x,
      width,
      align: alignment,
      font: font,
      size: size
    )
  end

  defp calculate_x_with_kerning(_text, x, _width, :left, _font, _size, _kerning?), do: x
  defp calculate_x_with_kerning(_text, x, _width, :justify, _font, _size, _kerning?), do: x

  defp calculate_x_with_kerning(_text, _x, nil, alignment, _font, _size, _kerning?)
       when alignment in [:center, :right] do
    raise ArgumentError,
          "text width is required when using #{inspect(alignment)} alignment"
  end

  defp calculate_x_with_kerning(text, x, width, alignment, font, size, kerning?) do
    TextMetrics.aligned_x(
      text,
      x,
      width,
      align: alignment,
      font: font,
      size: size,
      kerning: kerning?
    )
  end

  defp word_spacing(text, width, :justify, font, size) when is_number(width) do
    spaces = count_spaces(text)

    if spaces > 0 do
      extra = max(width - TextMetrics.line_width(text, font: font, size: size), 0)
      extra / spaces / size
    else
      0
    end
  end

  defp word_spacing(_text, _width, _alignment, _font, _size), do: 0

  defp word_spacing_with_kerning(text, width, :justify, font, size, kerning?)
       when is_number(width) do
    spaces = count_spaces(text)

    if spaces > 0 do
      extra =
        max(width - TextMetrics.line_width(text, font: font, size: size, kerning: kerning?), 0)

      extra / spaces / size
    else
      0
    end
  end

  defp word_spacing_with_kerning(_text, _width, _alignment, _font, _size, _kerning?), do: 0

  defp count_spaces(text) do
    if ascii_only?(text) do
      count_ascii_spaces(text, 0)
    else
      text |> String.graphemes() |> Enum.count(&(&1 == " "))
    end
  end

  defp ascii_only?(<<>>), do: true
  defp ascii_only?(<<byte, rest::binary>>) when byte < 128, do: ascii_only?(rest)
  defp ascii_only?(_binary), do: false

  defp count_ascii_spaces(<<>>, count), do: count
  defp count_ascii_spaces(<<?\s, rest::binary>>, count), do: count_ascii_spaces(rest, count + 1)
  defp count_ascii_spaces(<<_byte, rest::binary>>, count), do: count_ascii_spaces(rest, count)

  defp maybe_word_spacing(0), do: []
  defp maybe_word_spacing(value), do: [Serializer.encode(value), " Tw\n"]

  defp parse_options(options), do: parse_options_loop(options, @empty_options)

  defp parse_options_loop([], acc), do: acc

  defp parse_options_loop([{key, value} | rest], acc) do
    parse_options_loop(rest, put_option(key, value, acc))
  end

  defp parse_options_loop([_ | rest], acc), do: parse_options_loop(rest, acc)

  defp put_option(:x, v, {:missing, y, f, fi, r, s, c, w, a, d, m, k, l}),
    do: {v, y, f, fi, r, s, c, w, a, d, m, k, l}

  defp put_option(:y, v, {x, :missing, f, fi, r, s, c, w, a, d, m, k, l}),
    do: {x, v, f, fi, r, s, c, w, a, d, m, k, l}

  defp put_option(:font, v, {x, y, :missing, fi, r, s, c, w, a, d, m, k, l}),
    do: {x, y, v, fi, r, s, c, w, a, d, m, k, l}

  defp put_option(:font_instance, v, {x, y, f, :missing, r, s, c, w, a, d, m, k, l}),
    do: {x, y, f, v, r, s, c, w, a, d, m, k, l}

  defp put_option(:resource_name, v, {x, y, f, fi, :missing, s, c, w, a, d, m, k, l}),
    do: {x, y, f, fi, v, s, c, w, a, d, m, k, l}

  defp put_option(key, v, acc), do: put_style_option(key, v, acc)

  defp put_style_option(:size, v, {x, y, f, fi, r, :missing, c, w, a, d, m, k, l}),
    do: {x, y, f, fi, r, v, c, w, a, d, m, k, l}

  defp put_style_option(:color, v, {x, y, f, fi, r, s, :missing, w, a, d, m, k, l}),
    do: {x, y, f, fi, r, s, v, w, a, d, m, k, l}

  defp put_style_option(:width, v, {x, y, f, fi, r, s, c, :missing, a, d, m, k, l}),
    do: {x, y, f, fi, r, s, c, v, a, d, m, k, l}

  defp put_style_option(:align, v, {x, y, f, fi, r, s, c, w, :missing, d, m, k, l}),
    do: {x, y, f, fi, r, s, c, w, v, d, m, k, l}

  defp put_style_option(:direction, v, {x, y, f, fi, r, s, c, w, a, :missing, m, k, l}),
    do: {x, y, f, fi, r, s, c, w, a, v, m, k, l}

  defp put_style_option(:multiline, v, {x, y, f, fi, r, s, c, w, a, d, :missing, k, l}),
    do: {x, y, f, fi, r, s, c, w, a, d, v, k, l}

  defp put_style_option(:kerning, v, {x, y, f, fi, r, s, c, w, a, d, m, :missing, l}),
    do: {x, y, f, fi, r, s, c, w, a, d, m, v, l}

  defp put_style_option(:ligatures, v, {x, y, f, fi, r, s, c, w, a, d, m, k, :missing}),
    do: {x, y, f, fi, r, s, c, w, a, d, m, k, v}

  defp put_style_option(_key, _v, acc), do: acc

  defp resolve_default(:missing, default), do: default
  defp resolve_default(value, _default), do: value

  defp validate_parsed_options!(
         {x, y, font, _font_instance, resource_name, size, _color, width, alignment, direction,
          multiline, kerning, ligatures}
       ) do
    validate_required!(:x, x)
    validate_required!(:y, y)
    validate_required!(:font, font)
    validate_required!(:resource_name, resource_name)
    validate_number!(:x, x)
    validate_number!(:y, y)
    validate_resource_name!(resource_name)
    validate_positive_number!(:size, size)
    validate_alignment!(alignment)
    validate_direction!(direction)
    validate_optional_width!(width)
    validate_single_line!(multiline)
    validate_boolean!(:kerning, kerning)
    validate_boolean!(:ligatures, ligatures)
  end

  defp validate_required!(option, :missing) do
    raise ArgumentError,
          "missing required text option #{inspect(option)}"
  end

  defp validate_required!(_option, _value), do: :ok

  defp validate_number!(_name, value)
       when is_number(value) do
    :ok
  end

  defp validate_number!(name, value) do
    raise ArgumentError,
          "#{name} must be a number, received: #{inspect(value)}"
  end

  defp validate_positive_number!(_name, :missing), do: :ok

  defp validate_positive_number!(_name, value)
       when is_number(value) and value > 0 do
    :ok
  end

  defp validate_positive_number!(name, value) do
    raise ArgumentError,
          "#{name} must be greater than zero, received: #{inspect(value)}"
  end

  defp validate_resource_name!(resource_name)
       when is_binary(resource_name) and
              byte_size(resource_name) > 0 do
    :ok
  end

  defp validate_resource_name!(resource_name) do
    raise ArgumentError,
          "resource_name must be a non-empty string, received: " <>
            inspect(resource_name)
  end

  defp validate_alignment!(:missing), do: :ok

  defp validate_alignment!(alignment)
       when alignment in [:left, :center, :right, :justify] do
    :ok
  end

  defp validate_alignment!(alignment) do
    raise ArgumentError,
          "unsupported text alignment #{inspect(alignment)}. " <>
            "Expected :left, :center, :right, or :justify"
  end

  defp validate_direction!(:missing), do: :ok

  defp validate_direction!(direction)
       when direction in [:ltr, :rtl, :auto] do
    :ok
  end

  defp validate_direction!(direction) do
    raise ArgumentError,
          "unsupported text direction #{inspect(direction)}. " <>
            "Expected :ltr, :rtl, or :auto"
  end

  defp validate_optional_width!(:missing), do: :ok
  defp validate_optional_width!(nil), do: :ok

  defp validate_optional_width!(width)
       when is_number(width) and width > 0 do
    :ok
  end

  defp validate_optional_width!(width) do
    raise ArgumentError,
          "text width must be greater than zero, received: " <>
            inspect(width)
  end

  defp validate_single_line!(:missing), do: :ok
  defp validate_single_line!(false), do: :ok

  defp validate_single_line!(true) do
    raise ArgumentError,
          "use PaperForge.Graphics.TextBox for multiline text"
  end

  defp validate_boolean!(_name, :missing), do: :ok
  defp validate_boolean!(_name, value) when is_boolean(value), do: :ok

  defp validate_boolean!(name, value) do
    raise ArgumentError,
          "#{name} must be a boolean, received: #{inspect(value)}"
  end
end
