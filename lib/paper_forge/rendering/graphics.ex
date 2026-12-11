defmodule PaperForge.Graphics do
  @moduledoc false

  alias PaperForge.Color
  alias PaperForge.Serializer

  @spec stroke_color(Color.t()) :: iodata()
  def stroke_color(%Color{space: :gray, components: [0]}), do: "0 G"
  def stroke_color(%Color{space: :gray, components: [1]}), do: "1 G"
  def stroke_color(%Color{space: :gray, components: [gray]}), do: [number(gray), " G"]

  def stroke_color(%Color{space: :rgb, components: [red, green, blue]}) do
    [
      number(red),
      " ",
      number(green),
      " ",
      number(blue),
      " RG"
    ]
  end

  @spec fill_color(Color.t()) :: iodata()
  def fill_color(%Color{space: :gray, components: [0]}), do: "0 g"
  def fill_color(%Color{space: :gray, components: [1]}), do: "1 g"
  def fill_color(%Color{space: :gray, components: [gray]}), do: [number(gray), " g"]

  def fill_color(%Color{space: :rgb, components: [red, green, blue]}) do
    [
      number(red),
      " ",
      number(green),
      " ",
      number(blue),
      " rg"
    ]
  end

  @spec line_width(number()) :: iodata()
  def line_width(1), do: "1 w"
  def line_width(0.5), do: "0.5 w"

  def line_width(width) when is_number(width) and width >= 0 do
    [number(width), " w"]
  end

  def line_width(width) do
    raise ArgumentError,
          "line width must be a non-negative number, received: #{inspect(width)}"
  end

  @spec number(number()) :: iodata()
  def number(value) when is_integer(value), do: Integer.to_string(value)
  def number(value) when is_float(value), do: Serializer.encode_float(value)

  @spec paint_operator(boolean(), boolean()) :: binary()
  def paint_operator(true, true), do: "B"
  def paint_operator(true, false), do: "f"
  def paint_operator(false, true), do: "S"
  def paint_operator(false, false), do: "n"
end
