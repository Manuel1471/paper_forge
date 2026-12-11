defmodule PaperForge.Graphics.Line do
  @moduledoc """
  Builds PDF commands for drawing lines.
  """

  alias PaperForge.Color
  alias PaperForge.Graphics

  @default_color Color.black()

  @spec command(keyword()) :: iodata()
  def command(options) when is_list(options) do
    {x1, y1, x2, y2, width, color} =
      parse_options(options, :missing, :missing, :missing, :missing, :missing, :missing)

    command_direct(
      validate_number!(:x1, x1),
      validate_number!(:y1, y1),
      validate_number!(:x2, x2),
      validate_number!(:y2, y2),
      if(width == :missing, do: 1, else: width),
      if(color == :missing, do: @default_color, else: color)
    )
  end

  @doc false
  @spec command_direct(number(), number(), number(), number(), number(), Color.t()) :: iodata()
  def command_direct(x1, y1, x2, y2, width, color)
      when is_number(x1) and is_number(y1) and is_number(x2) and is_number(y2) do
    [
      "q\n",
      Graphics.stroke_color(color),
      "\n",
      Graphics.line_width(width),
      "\n",
      Graphics.number(x1),
      " ",
      Graphics.number(y1),
      " m\n",
      Graphics.number(x2),
      " ",
      Graphics.number(y2),
      " l\n",
      "S\n",
      "Q"
    ]
  end

  defp parse_options([], x1, y1, x2, y2, width, color), do: {x1, y1, x2, y2, width, color}

  defp parse_options([{:x1, v} | rest], :missing, y1, x2, y2, width, color),
    do: parse_options(rest, v, y1, x2, y2, width, color)

  defp parse_options([{:y1, v} | rest], x1, :missing, x2, y2, width, color),
    do: parse_options(rest, x1, v, x2, y2, width, color)

  defp parse_options([{:x2, v} | rest], x1, y1, :missing, y2, width, color),
    do: parse_options(rest, x1, y1, v, y2, width, color)

  defp parse_options([{:y2, v} | rest], x1, y1, x2, :missing, width, color),
    do: parse_options(rest, x1, y1, x2, v, width, color)

  defp parse_options([{:width, v} | rest], x1, y1, x2, y2, :missing, color),
    do: parse_options(rest, x1, y1, x2, y2, v, color)

  defp parse_options([{:color, v} | rest], x1, y1, x2, y2, width, :missing),
    do: parse_options(rest, x1, y1, x2, y2, width, v)

  defp parse_options([_ | rest], x1, y1, x2, y2, width, color),
    do: parse_options(rest, x1, y1, x2, y2, width, color)

  defp validate_number!(_name, value) when is_number(value), do: value

  defp validate_number!(name, :missing) do
    raise ArgumentError, "missing required option #{inspect(name)}"
  end

  defp validate_number!(name, value) do
    raise ArgumentError, "#{name} must be a number, received: #{inspect(value)}"
  end
end
