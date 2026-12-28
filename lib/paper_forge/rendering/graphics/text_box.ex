defmodule PaperForge.Graphics.TextBox do
  @moduledoc """
  Builds multiline text commands constrained to a rectangular area.

  This module handles:

  - automatic word wrapping;
  - line height;
  - horizontal alignment;
  - optional height limits;
  - overflow detection.

  It does not draw a visible rectangle. It only generates the text
  commands required for the box.
  """

  alias PaperForge.Color
  alias PaperForge.Graphics.Text
  alias PaperForge.Serializer
  alias PaperForge.TextWrapper

  @default_size 12
  @default_align :left
  @default_direction :ltr
  @default_color Color.black()

  @empty_opts {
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
    :missing,
    :missing,
    :missing,
    :missing,
    :missing
  }

  @type result :: %{
          commands: iodata(),
          lines: [binary()],
          remaining_lines: [binary()],
          overflow?: boolean(),
          consumed_height: number()
        }

  @doc """
  Generates PDF text commands for a multiline text box.

  Required options:

  - `:x`
  - `:y`
  - `:width`
  - `:resource_name`
  - `:font`

  Optional options:

  - `:height`
  - `:size`
  - `:line_height`
  - `:align`
  - `:color`
  - `:font_instance`
  - `:prewrapped_lines`
  - `:kerning`, defaults to `false`
  - `:ligatures`, defaults to `false`
  - `:white_space`, `:normal` (default) or `:nowrap`
  - `:text_indent`, nonnegative number, defaults to `0`
  - `:word_spacing`, nonnegative number, defaults to `0`
  - `:text_overflow`, `:clip` (default) or `:ellipsis`

  ## Example

      PaperForge.Graphics.TextBox.commands(
        "A long paragraph that should wrap automatically.",
        x: 72,
        y: 700,
        width: 400,
        height: 120,
        font: :helvetica,
        resource_name: "F1",
        size: 12,
        line_height: 16,
        align: :left
      )
  """
  @spec commands(binary(), keyword()) :: result()
  def commands(text, options)
      when is_binary(text) and is_list(options) do
    {{_x, _y, _width, height, line_height} = geom, font_spec,
     {_size, _align, _color, _direction, overflow, prewrapped_lines, _kerning, _ligatures,
      _white_space, _text_indent, _word_spacing, _text_overflow} = style} =
      parse_and_validate_options!(options)

    case prewrapped_lines do
      [single] when is_nil(height) or height >= line_height ->
        command = single_line_command(single, geom, font_spec, style)

        %{
          commands: command,
          lines: [single],
          remaining_lines: [],
          overflow?: false,
          consumed_height: line_height
        }

      _other ->
        lines = resolve_lines(text, prewrapped_lines, geom, font_spec, style)

        {visible_lines, remaining_lines} =
          split_visible_lines(lines, height, line_height)

        visible_lines =
          apply_overflow(visible_lines, remaining_lines, overflow, geom, font_spec, style)

        commands = build_commands(visible_lines, geom, font_spec, style)

        %{
          commands: commands,
          lines: visible_lines,
          remaining_lines: remaining_lines,
          overflow?: remaining_lines != [],
          consumed_height: length(visible_lines) * line_height
        }
    end
  end

  defp single_line_command(line, {x, y, width, _height, _line_height}, font_spec, style) do
    align = resolve_line_align(elem(style, 1), true)
    indent = elem(style, 9)

    {line_x, line_w} =
      if indent > 0, do: {x + indent, max(width - indent, 1)}, else: {x, width}

    emit_line_command(line, line_x, y, line_w, align, font_spec, style)
  end

  defp resolve_lines(
         text,
         nil,
         {_x, _y, width, _height, _line_height} = geom,
         {font, font_instance, _resource_name} = font_spec,
         {size, _align, _color, _direction, overflow, _prewrapped, _kerning, _ligatures,
          white_space, text_indent, _word_spacing, text_overflow} = style
       ) do
    cond do
      white_space == :nowrap ->
        lines = :binary.split(text, "\n", [:global])

        if text_overflow == :ellipsis or overflow == :ellipsis do
          Enum.map(lines, &ellipsize_if_wider(&1, width, geom, font_spec, style))
        else
          lines
        end

      text_indent > 0 ->
        wrap_indented_lines(text, width, text_indent,
          font: font,
          font_instance: font_instance,
          size: size
        )

      true ->
        TextWrapper.wrap(
          text,
          width: width,
          font: font,
          font_instance: font_instance,
          size: size
        )
    end
  end

  defp resolve_lines(_text, prewrapped, _geom, _font_spec, _style) when is_list(prewrapped) do
    prewrapped
  end

  defp resolve_lines(_text, invalid, _geom, _font_spec, _style) do
    raise ArgumentError,
          "prewrapped_lines must be a list of binaries, received: #{inspect(invalid)}"
  end

  defp ellipsize_if_wider(line, width, geom, font_spec, style) do
    if line_fits?(line, width, font_spec, style) do
      line
    else
      ellipsize(line, geom, font_spec, style)
    end
  end

  defp wrap_indented_lines(text, width, indent, wrap_opts) do
    case :binary.split(text, "\n") do
      [first_para] ->
        wrap_indented_para(first_para, width, indent, wrap_opts)

      [first_para, tail] ->
        wrap_indented_para(first_para, width, indent, wrap_opts) ++
          TextWrapper.wrap(tail, Keyword.put(wrap_opts, :width, width))
    end
  end

  defp wrap_indented_para("", _width, _indent, _wrap_opts), do: [""]

  defp wrap_indented_para(paragraph, width, indent, wrap_opts) do
    first_width = max(width - indent, 1)

    case TextWrapper.wrap(paragraph, Keyword.put(wrap_opts, :width, first_width)) do
      [single] ->
        [single]

      [first_line | rest] ->
        [
          first_line
          | TextWrapper.wrap(Enum.join(rest, " "), Keyword.put(wrap_opts, :width, width))
        ]
    end
  end

  defp build_commands(lines, geom, font_spec, style) do
    last_index = length(lines) - 1
    build_line_commands(lines, 0, last_index, geom, font_spec, style, [])
  end

  defp build_line_commands([], _index, _last_index, _geom, _font_spec, _style, acc) do
    acc |> Enum.reverse() |> Enum.intersperse("\n")
  end

  defp build_line_commands(
         [line | rest],
         index,
         last_index,
         {x, y, width, _height, line_height} = geom,
         font_spec,
         style,
         acc
       ) do
    line_y = y - index * line_height
    align = resolve_line_align(elem(style, 1), index == last_index)
    indent = elem(style, 9)

    {line_x, line_w} =
      if index == 0 and indent > 0,
        do: {x + indent, max(width - indent, 1)},
        else: {x, width}

    command = emit_line_command(line, line_x, line_y, line_w, align, font_spec, style)
    build_line_commands(rest, index + 1, last_index, geom, font_spec, style, [command | acc])
  end

  defp emit_line_command(
         line,
         x,
         line_y,
         width,
         align,
         font_spec,
         {size, _align, color, direction, _overflow, _prewrapped, false, false, _ws, _ti, 0, _to}
       ) do
    Text.command_direct(
      line,
      x,
      line_y,
      font_spec,
      size,
      color,
      {width, align, direction}
    )
  end

  defp emit_line_command(
         line,
         x,
         line_y,
         width,
         align,
         font_spec,
         {size, _align, color, direction, _overflow, _prewrapped, false, false, _ws, _ti,
          word_spacing, _to}
       ) do
    cmd =
      Text.command_direct(
        line,
        x,
        line_y,
        font_spec,
        size,
        color,
        {width, align, direction}
      )

    wrap_word_spacing(cmd, word_spacing)
  end

  defp emit_line_command(
         line,
         x,
         line_y,
         width,
         align,
         {font, font_instance, resource_name},
         {size, _align, color, direction, _overflow, _prewrapped, kerning, ligatures, _ws, _ti,
          word_spacing, _to}
       ) do
    cmd =
      Text.command(
        line,
        x: x,
        y: line_y,
        width: width,
        align: align,
        font: font,
        font_instance: font_instance,
        resource_name: resource_name,
        size: size,
        color: color,
        direction: direction,
        kerning: kerning,
        ligatures: ligatures
      )

    wrap_word_spacing(cmd, word_spacing)
  end

  defp wrap_word_spacing(cmd, word_spacing) when word_spacing > 0 do
    ["q\n", Serializer.encode(word_spacing), " Tw\n", cmd, "\nQ"]
  end

  defp wrap_word_spacing(cmd, _word_spacing), do: cmd

  defp resolve_line_align(:justify, true), do: :left
  defp resolve_line_align(align, _last?), do: align

  defp split_visible_lines(
         lines,
         nil,
         _line_height
       ) do
    {lines, []}
  end

  defp split_visible_lines(
         lines,
         height,
         line_height
       ) do
    maximum_lines =
      height
      |> Kernel./(line_height)
      |> floor()

    Enum.split(lines, maximum_lines)
  end

  defp apply_overflow(visible, [], _strategy, _geom, _font_spec, _style), do: visible
  defp apply_overflow(visible, _remaining, :clip, _geom, _font_spec, _style), do: visible
  defp apply_overflow(visible, _remaining, :continue, _geom, _font_spec, _style), do: visible

  defp apply_overflow([], _remaining, :ellipsis, _geom, _font_spec, _style), do: []

  defp apply_overflow(visible, _remaining, :ellipsis, geom, font_spec, style) do
    List.replace_at(visible, -1, ellipsize(List.last(visible), geom, font_spec, style))
  end

  defp apply_overflow(_visible, _remaining, :error, _geom, _font_spec, _style) do
    raise ArgumentError, "text does not fit inside the requested text box height"
  end

  defp apply_overflow(_visible, _remaining, strategy, _geom, _font_spec, _style) do
    raise ArgumentError,
          "text overflow must be :clip, :ellipsis, :continue, or :error, received: " <>
            inspect(strategy)
  end

  defp ellipsize(line, {_x, _y, width, _height, _line_height}, font_spec, style) do
    suffix = "..."

    line
    |> String.graphemes()
    |> Enum.reverse()
    |> Enum.reduce_while(line, fn _grapheme, current ->
      candidate = String.slice(current, 0, max(String.length(current) - 1, 0)) <> suffix

      if line_fits?(candidate, width, font_spec, style),
        do: {:halt, candidate},
        else: {:cont, String.slice(current, 0, max(String.length(current) - 1, 0))}
    end)
  end

  defp line_fits?(line, width, {font, font_instance, _resource_name}, style) do
    PaperForge.TextMetrics.line_width(line,
      font: font,
      font_instance: font_instance,
      size: elem(style, 0)
    ) <= width
  end

  defp parse_and_validate_options!(options) do
    {{x, y, width, font, resource_name, raw_size, raw_line_height, raw_height, raw_font_instance,
      raw_overflow, raw_align, raw_color, raw_direction, raw_multiline, raw_prewrapped,
      raw_kerning, raw_ligatures},
     {raw_white_space, raw_text_indent, raw_word_spacing, raw_text_overflow}} =
      parse_options(options, @empty_opts, {:missing, :missing, :missing, :missing})

    validate_required_value!(x, :x)
    validate_required_value!(y, :y)
    validate_required_value!(width, :width)
    validate_required_value!(font, :font)
    validate_required_value!(resource_name, :resource_name)

    validate_number!(:x, x)
    validate_number!(:y, y)
    validate_resource_name!(resource_name)
    validate_positive_number!(:width, width)

    size = resolve_positive_number!(:size, raw_size, @default_size)
    line_height = resolve_line_height!(raw_line_height, size)
    height = resolve_optional_positive_number!(:height, raw_height)
    align = resolve_alignment!(raw_align)
    direction = resolve_direction!(raw_direction)
    validate_single_line!(raw_multiline)
    kerning = resolve_boolean!(:kerning, raw_kerning)
    ligatures = resolve_boolean!(:ligatures, raw_ligatures)
    white_space = resolve_white_space!(raw_white_space)
    text_indent = resolve_text_indent!(raw_text_indent)
    word_spacing = resolve_word_spacing!(raw_word_spacing)
    text_overflow = resolve_text_overflow!(raw_text_overflow)

    color = if raw_color == :missing, do: @default_color, else: raw_color
    font_instance = if raw_font_instance == :missing, do: nil, else: raw_font_instance
    overflow = if raw_overflow == :missing, do: :clip, else: raw_overflow
    prewrapped_lines = if raw_prewrapped == :missing, do: nil, else: raw_prewrapped

    {{x, y, width, height, line_height}, {font, font_instance, resource_name},
     {size, align, color, direction, overflow, prewrapped_lines, kerning, ligatures, white_space,
      text_indent, word_spacing, text_overflow}}
  end

  defp parse_options([], acc, extra), do: {acc, extra}

  defp parse_options([{:white_space, value} | rest], acc, {:missing, ti, ws, to}) do
    parse_options(rest, acc, {value, ti, ws, to})
  end

  defp parse_options([{:text_indent, value} | rest], acc, {wsp, :missing, ws, to}) do
    parse_options(rest, acc, {wsp, value, ws, to})
  end

  defp parse_options([{:word_spacing, value} | rest], acc, {wsp, ti, :missing, to}) do
    parse_options(rest, acc, {wsp, ti, value, to})
  end

  defp parse_options([{:text_overflow, value} | rest], acc, {wsp, ti, ws, :missing}) do
    parse_options(rest, acc, {wsp, ti, ws, value})
  end

  defp parse_options([{key, value} | rest], acc, extra) do
    parse_options(rest, put_opt(key, value, acc), extra)
  end

  defp parse_options([_other | rest], acc, extra), do: parse_options(rest, acc, extra)

  defp put_opt(:x, v, {:missing, y, w, f, r, s, lh, h, fi, o, a, c, d, m, p, k, l}),
    do: {v, y, w, f, r, s, lh, h, fi, o, a, c, d, m, p, k, l}

  defp put_opt(:y, v, {x, :missing, w, f, r, s, lh, h, fi, o, a, c, d, m, p, k, l}),
    do: {x, v, w, f, r, s, lh, h, fi, o, a, c, d, m, p, k, l}

  defp put_opt(:width, v, {x, y, :missing, f, r, s, lh, h, fi, o, a, c, d, m, p, k, l}),
    do: {x, y, v, f, r, s, lh, h, fi, o, a, c, d, m, p, k, l}

  defp put_opt(:font, v, {x, y, w, :missing, r, s, lh, h, fi, o, a, c, d, m, p, k, l}),
    do: {x, y, w, v, r, s, lh, h, fi, o, a, c, d, m, p, k, l}

  defp put_opt(:resource_name, v, {x, y, w, f, :missing, s, lh, h, fi, o, a, c, d, m, p, k, l}),
    do: {x, y, w, f, v, s, lh, h, fi, o, a, c, d, m, p, k, l}

  defp put_opt(:size, v, {x, y, w, f, r, :missing, lh, h, fi, o, a, c, d, m, p, k, l}),
    do: {x, y, w, f, r, v, lh, h, fi, o, a, c, d, m, p, k, l}

  defp put_opt(:line_height, v, {x, y, w, f, r, s, :missing, h, fi, o, a, c, d, m, p, k, l}),
    do: {x, y, w, f, r, s, v, h, fi, o, a, c, d, m, p, k, l}

  defp put_opt(:height, v, {x, y, w, f, r, s, lh, :missing, fi, o, a, c, d, m, p, k, l}),
    do: {x, y, w, f, r, s, lh, v, fi, o, a, c, d, m, p, k, l}

  defp put_opt(key, v, acc), do: put_style_opt(key, v, acc)

  defp put_style_opt(
         :font_instance,
         v,
         {x, y, w, f, r, s, lh, h, :missing, o, a, c, d, m, p, k, l}
       ),
       do: {x, y, w, f, r, s, lh, h, v, o, a, c, d, m, p, k, l}

  defp put_style_opt(:overflow, v, {x, y, w, f, r, s, lh, h, fi, :missing, a, c, d, m, p, k, l}),
    do: {x, y, w, f, r, s, lh, h, fi, v, a, c, d, m, p, k, l}

  defp put_style_opt(:align, v, {x, y, w, f, r, s, lh, h, fi, o, :missing, c, d, m, p, k, l}),
    do: {x, y, w, f, r, s, lh, h, fi, o, v, c, d, m, p, k, l}

  defp put_style_opt(:color, v, {x, y, w, f, r, s, lh, h, fi, o, a, :missing, d, m, p, k, l}),
    do: {x, y, w, f, r, s, lh, h, fi, o, a, v, d, m, p, k, l}

  defp put_style_opt(:direction, v, {x, y, w, f, r, s, lh, h, fi, o, a, c, :missing, m, p, k, l}),
    do: {x, y, w, f, r, s, lh, h, fi, o, a, c, v, m, p, k, l}

  defp put_style_opt(:multiline, v, {x, y, w, f, r, s, lh, h, fi, o, a, c, d, :missing, p, k, l}),
    do: {x, y, w, f, r, s, lh, h, fi, o, a, c, d, v, p, k, l}

  defp put_style_opt(
         :prewrapped_lines,
         v,
         {x, y, w, f, r, s, lh, h, fi, o, a, c, d, m, :missing, k, l}
       ),
       do: {x, y, w, f, r, s, lh, h, fi, o, a, c, d, m, v, k, l}

  defp put_style_opt(:kerning, v, {x, y, w, f, r, s, lh, h, fi, o, a, c, d, m, p, :missing, l}),
    do: {x, y, w, f, r, s, lh, h, fi, o, a, c, d, m, p, v, l}

  defp put_style_opt(:ligatures, v, {x, y, w, f, r, s, lh, h, fi, o, a, c, d, m, p, k, :missing}),
    do: {x, y, w, f, r, s, lh, h, fi, o, a, c, d, m, p, k, v}

  defp put_style_opt(_key, _v, acc), do: acc

  defp validate_required_value!(:missing, option) do
    raise ArgumentError, "missing required text box option #{inspect(option)}"
  end

  defp validate_required_value!(_value, _option), do: :ok

  defp validate_positive_number!(_name, value) when is_number(value) and value > 0, do: :ok

  defp validate_positive_number!(name, value) do
    raise ArgumentError,
          "#{name} must be greater than zero, received: " <>
            inspect(value)
  end

  defp resolve_positive_number!(_name, :missing, default), do: default

  defp resolve_positive_number!(_name, value, _default)
       when is_number(value) and value > 0,
       do: value

  defp resolve_positive_number!(name, value, _default) do
    raise ArgumentError,
          "#{name} must be greater than zero, received: " <>
            inspect(value)
  end

  defp resolve_line_height!(:missing, size), do: size * 1.2

  defp resolve_line_height!(value, _size) when is_number(value) and value > 0, do: value

  defp resolve_line_height!(value, _size) do
    raise ArgumentError,
          "line_height must be greater than zero, received: " <>
            inspect(value)
  end

  defp resolve_optional_positive_number!(_name, :missing), do: nil
  defp resolve_optional_positive_number!(_name, nil), do: nil

  defp resolve_optional_positive_number!(_name, value)
       when is_number(value) and value > 0,
       do: value

  defp resolve_optional_positive_number!(name, value) do
    raise ArgumentError,
          "#{name} must be greater than zero, received: " <>
            inspect(value)
  end

  defp validate_number!(_name, value) when is_number(value), do: :ok

  defp validate_number!(name, value) do
    raise ArgumentError, "#{name} must be a number, received: #{inspect(value)}"
  end

  defp validate_resource_name!(resource_name)
       when is_binary(resource_name) and byte_size(resource_name) > 0,
       do: :ok

  defp validate_resource_name!(resource_name) do
    raise ArgumentError,
          "resource_name must be a non-empty string, received: " <>
            inspect(resource_name)
  end

  defp resolve_alignment!(:missing), do: @default_align

  defp resolve_alignment!(alignment)
       when alignment in [:left, :center, :right, :justify],
       do: alignment

  defp resolve_alignment!(alignment) do
    raise ArgumentError,
          "unsupported text alignment #{inspect(alignment)}. " <>
            "Expected :left, :center, :right, or :justify"
  end

  defp resolve_direction!(:missing), do: @default_direction

  defp resolve_direction!(direction)
       when direction in [:ltr, :rtl, :auto],
       do: direction

  defp resolve_direction!(direction) do
    raise ArgumentError,
          "unsupported text direction #{inspect(direction)}. " <>
            "Expected :ltr, :rtl, or :auto"
  end

  defp validate_single_line!(:missing), do: :ok
  defp validate_single_line!(false), do: :ok

  defp validate_single_line!(true) do
    raise ArgumentError, "use PaperForge.Graphics.TextBox for multiline text"
  end

  defp resolve_boolean!(_name, :missing), do: false
  defp resolve_boolean!(_name, value) when is_boolean(value), do: value

  defp resolve_boolean!(name, value) do
    raise ArgumentError, "#{name} must be a boolean, received: #{inspect(value)}"
  end

  defp resolve_white_space!(:missing), do: :normal
  defp resolve_white_space!(value) when value in [:normal, :nowrap], do: value

  defp resolve_white_space!(value) do
    raise ArgumentError,
          "unsupported white_space #{inspect(value)}. Expected :normal or :nowrap"
  end

  defp resolve_text_indent!(:missing), do: 0
  defp resolve_text_indent!(nil), do: 0
  defp resolve_text_indent!(value) when is_number(value) and value >= 0, do: value

  defp resolve_text_indent!(value) do
    raise ArgumentError, "text_indent must be a non-negative number, received: #{inspect(value)}"
  end

  defp resolve_word_spacing!(:missing), do: 0
  defp resolve_word_spacing!(nil), do: 0
  defp resolve_word_spacing!(value) when is_number(value) and value >= 0, do: value

  defp resolve_word_spacing!(value) do
    raise ArgumentError, "word_spacing must be a non-negative number, received: #{inspect(value)}"
  end

  defp resolve_text_overflow!(:missing), do: :clip
  defp resolve_text_overflow!(nil), do: :clip
  defp resolve_text_overflow!(value) when value in [:clip, :ellipsis], do: value

  defp resolve_text_overflow!(value) do
    raise ArgumentError,
          "unsupported text_overflow #{inspect(value)}. Expected :clip or :ellipsis"
  end
end
