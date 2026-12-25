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
  alias PaperForge.TextWrapper

  @default_size 12
  @default_align :left
  @default_direction :ltr
  @default_color Color.black()

  @initial_opts %{
    x: :missing,
    y: :missing,
    width: :missing,
    font: :missing,
    resource_name: :missing,
    size: :missing,
    line_height: :missing,
    height: :missing,
    font_instance: :missing,
    overflow: :missing,
    align: :missing,
    color: :missing,
    direction: :missing,
    multiline: :missing,
    prewrapped_lines: :missing,
    kerning: :missing,
    ligatures: :missing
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
    opts = parse_and_validate_options!(options)

    case opts.prewrapped_lines do
      [single] when is_nil(opts.height) or opts.height >= opts.line_height ->
        command = single_line_command(single, opts)

        %{
          commands: command,
          lines: [single],
          remaining_lines: [],
          overflow?: false,
          consumed_height: opts.line_height
        }

      _other ->
        lines = resolve_lines(text, opts)

        {visible_lines, remaining_lines} =
          split_visible_lines(lines, opts.height, opts.line_height)

        visible_lines = apply_overflow(visible_lines, remaining_lines, opts.overflow, opts)
        commands = build_commands(visible_lines, opts)

        %{
          commands: commands,
          lines: visible_lines,
          remaining_lines: remaining_lines,
          overflow?: remaining_lines != [],
          consumed_height: length(visible_lines) * opts.line_height
        }
    end
  end

  defp single_line_command(line, opts) do
    align = resolve_line_align(opts.align, true)
    font_spec = {opts.font, opts.font_instance, opts.resource_name}
    emit_line_command(line, opts.y, align, opts, font_spec)
  end

  defp resolve_lines(text, %{prewrapped_lines: nil} = opts) do
    TextWrapper.wrap(
      text,
      width: opts.width,
      font: opts.font,
      font_instance: opts.font_instance,
      size: opts.size
    )
  end

  defp resolve_lines(_text, %{prewrapped_lines: prewrapped}) when is_list(prewrapped) do
    prewrapped
  end

  defp resolve_lines(_text, %{prewrapped_lines: invalid}) do
    raise ArgumentError,
          "prewrapped_lines must be a list of binaries, received: #{inspect(invalid)}"
  end

  defp build_commands(lines, opts) do
    last_index = length(lines) - 1
    font_spec = {opts.font, opts.font_instance, opts.resource_name}
    build_line_commands(lines, 0, last_index, opts, font_spec, [])
  end

  defp build_line_commands([], _index, _last_index, _opts, _font_spec, acc) do
    acc |> Enum.reverse() |> Enum.intersperse("\n")
  end

  defp build_line_commands([line | rest], index, last_index, opts, font_spec, acc) do
    line_y = opts.y - index * opts.line_height
    align = resolve_line_align(opts.align, index == last_index)
    command = emit_line_command(line, line_y, align, opts, font_spec)
    build_line_commands(rest, index + 1, last_index, opts, font_spec, [command | acc])
  end

  defp emit_line_command(
         line,
         line_y,
         align,
         %{kerning: false, ligatures: false} = opts,
         font_spec
       ) do
    Text.command_direct(
      line,
      opts.x,
      line_y,
      font_spec,
      opts.size,
      opts.color,
      {opts.width, align, opts.direction}
    )
  end

  defp emit_line_command(line, line_y, align, opts, {font, font_instance, resource_name}) do
    Text.command(
      line,
      x: opts.x,
      y: line_y,
      width: opts.width,
      align: align,
      font: font,
      font_instance: font_instance,
      resource_name: resource_name,
      size: opts.size,
      color: opts.color,
      direction: opts.direction,
      kerning: opts.kerning,
      ligatures: opts.ligatures
    )
  end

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

  defp apply_overflow(visible, [], _strategy, _opts), do: visible
  defp apply_overflow(visible, _remaining, :clip, _opts), do: visible
  defp apply_overflow(visible, _remaining, :continue, _opts), do: visible

  defp apply_overflow([], _remaining, :ellipsis, _opts), do: []

  defp apply_overflow(visible, _remaining, :ellipsis, opts) do
    List.replace_at(visible, -1, ellipsize(List.last(visible), opts))
  end

  defp apply_overflow(_visible, _remaining, :error, _opts) do
    raise ArgumentError, "text does not fit inside the requested text box height"
  end

  defp apply_overflow(_visible, _remaining, strategy, _opts) do
    raise ArgumentError,
          "text overflow must be :clip, :ellipsis, :continue, or :error, received: " <>
            inspect(strategy)
  end

  defp ellipsize(line, opts) do
    width = opts.width
    suffix = "..."

    line
    |> String.graphemes()
    |> Enum.reverse()
    |> Enum.reduce_while(line, fn _grapheme, current ->
      candidate = String.slice(current, 0, max(String.length(current) - 1, 0)) <> suffix

      if line_fits?(candidate, width, opts),
        do: {:halt, candidate},
        else: {:cont, String.slice(current, 0, max(String.length(current) - 1, 0))}
    end)
  end

  defp line_fits?(line, width, opts) do
    PaperForge.TextMetrics.line_width(line,
      font: opts.font,
      font_instance: opts.font_instance,
      size: opts.size
    ) <= width
  end

  defp parse_and_validate_options!(options) do
    raw = parse_options(options, @initial_opts)

    validate_required_value!(raw.x, :x)
    validate_required_value!(raw.y, :y)
    validate_required_value!(raw.width, :width)
    validate_required_value!(raw.font, :font)
    validate_required_value!(raw.resource_name, :resource_name)

    validate_number!(:x, raw.x)
    validate_number!(:y, raw.y)
    validate_resource_name!(raw.resource_name)
    validate_positive_number!(:width, raw.width)

    size = resolve_default(raw.size, @default_size)
    validate_positive_number!(:size, size)

    line_height = resolve_default(raw.line_height, size * 1.2)
    validate_positive_number!(:line_height, line_height)

    height = resolve_default(raw.height, nil)
    validate_optional_positive_number!(:height, height)

    align = resolve_default(raw.align, @default_align)
    validate_alignment!(align)

    direction = resolve_default(raw.direction, @default_direction)
    validate_direction!(direction)

    validate_single_line!(raw.multiline)

    kerning = resolve_default(raw.kerning, false)
    validate_boolean!(:kerning, kerning)

    ligatures = resolve_default(raw.ligatures, false)
    validate_boolean!(:ligatures, ligatures)

    %{
      raw
      | size: size,
        line_height: line_height,
        height: height,
        align: align,
        direction: direction,
        color: resolve_default(raw.color, @default_color),
        font_instance: resolve_default(raw.font_instance, nil),
        overflow: resolve_default(raw.overflow, :clip),
        prewrapped_lines: resolve_default(raw.prewrapped_lines, nil),
        kerning: kerning,
        ligatures: ligatures
    }
  end

  defp resolve_default(:missing, default), do: default
  defp resolve_default(value, _default), do: value

  defp parse_options([], acc), do: acc

  defp parse_options([{key, value} | rest], acc) when is_map_key(acc, key) do
    if Map.fetch!(acc, key) == :missing do
      parse_options(rest, Map.put(acc, key, value))
    else
      parse_options(rest, acc)
    end
  end

  defp parse_options([_other | rest], acc), do: parse_options(rest, acc)

  defp validate_required_value!(:missing, option) do
    raise ArgumentError, "missing required text box option #{inspect(option)}"
  end

  defp validate_required_value!(_value, _option), do: :ok

  defp validate_positive_number!(
         _name,
         value
       )
       when is_number(value) and value > 0 do
    :ok
  end

  defp validate_positive_number!(
         name,
         value
       ) do
    raise ArgumentError,
          "#{name} must be greater than zero, received: " <>
            inspect(value)
  end

  defp validate_optional_positive_number!(_name, nil), do: :ok
  defp validate_optional_positive_number!(name, value), do: validate_positive_number!(name, value)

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

  defp validate_alignment!(alignment)
       when alignment in [:left, :center, :right, :justify],
       do: :ok

  defp validate_alignment!(alignment) do
    raise ArgumentError,
          "unsupported text alignment #{inspect(alignment)}. " <>
            "Expected :left, :center, :right, or :justify"
  end

  defp validate_direction!(direction)
       when direction in [:ltr, :rtl, :auto],
       do: :ok

  defp validate_direction!(direction) do
    raise ArgumentError,
          "unsupported text direction #{inspect(direction)}. " <>
            "Expected :ltr, :rtl, or :auto"
  end

  defp validate_single_line!(:missing), do: :ok
  defp validate_single_line!(false), do: :ok

  defp validate_single_line!(true) do
    raise ArgumentError, "use PaperForge.Graphics.TextBox for multiline text"
  end

  defp validate_boolean!(_name, value) when is_boolean(value), do: :ok

  defp validate_boolean!(name, value) do
    raise ArgumentError, "#{name} must be a boolean, received: #{inspect(value)}"
  end
end
