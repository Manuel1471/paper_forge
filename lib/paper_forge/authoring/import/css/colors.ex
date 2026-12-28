defmodule PaperForge.Import.CSS.Colors do
  @moduledoc false

  import Bitwise

  alias PaperForge.Color
  alias PaperForge.Import.CSS.Values

  @named_colors %{
    "black" => {0, 0, 0},
    "white" => {255, 255, 255},
    "red" => {220, 38, 38},
    "green" => {22, 163, 74},
    "blue" => {37, 99, 235},
    "gray" => {107, 114, 128},
    "grey" => {107, 114, 128},
    "silver" => {192, 192, 192},
    "navy" => {15, 23, 42},
    "teal" => {15, 118, 110},
    "orange" => {234, 88, 12},
    "yellow" => {234, 179, 8},
    "purple" => {147, 51, 234},
    "pink" => {219, 39, 119},
    "cyan" => {6, 182, 212},
    "aqua" => {0, 255, 255},
    "lime" => {132, 204, 22},
    "maroon" => {128, 0, 0},
    "olive" => {128, 128, 0},
    "indigo" => {79, 70, 229},
    "coral" => {255, 127, 80},
    "crimson" => {220, 20, 60},
    "gold" => {255, 215, 0},
    "salmon" => {250, 128, 114},
    "slategray" => {100, 116, 139},
    "lightgray" => {211, 211, 211},
    "darkgray" => {169, 169, 169},
    "whitesmoke" => {245, 245, 245},
    "ivory" => {255, 255, 240},
    "beige" => {245, 245, 220}
  }

  @gradient_directions %{
    "to right" => {:horizontal, 90.0, false},
    "to left" => {:horizontal, 270.0, false},
    "to bottom" => {:vertical, 180.0, false},
    "to top" => {:vertical, 0.0, false},
    "to top right" => {:horizontal, 45.0, true},
    "to right top" => {:horizontal, 45.0, true},
    "to bottom right" => {:horizontal, 135.0, true},
    "to right bottom" => {:horizontal, 135.0, true},
    "to bottom left" => {:horizontal, 225.0, true},
    "to left bottom" => {:horizontal, 225.0, true},
    "to top left" => {:horizontal, 315.0, true},
    "to left top" => {:horizontal, 315.0, true}
  }

  # -- Color parsing --

  @spec parse_color(binary() | nil) :: Color.t() | nil
  def parse_color(nil), do: nil

  def parse_color(<<"#", hex::binary-size(6)>>) do
    case Integer.parse(hex, 16) do
      {value, ""} -> Color.rgb255(value >>> 16, value >>> 8 &&& 255, value &&& 255)
      _ -> nil
    end
  end

  def parse_color(<<"#", r, g, b>>) do
    parse_color(<<"#", r, r, g, g, b, b>>)
  end

  def parse_color(value) when is_binary(value) do
    trimmed = value |> String.trim() |> String.downcase()
    parse_color_value(trimmed)
  end

  defp parse_color_value("transparent"), do: nil

  defp parse_color_value("#" <> hex) when byte_size(hex) == 6 do
    case Integer.parse(hex, 16) do
      {value, ""} -> Color.rgb255(value >>> 16, value >>> 8 &&& 255, value &&& 255)
      _ -> nil
    end
  end

  defp parse_color_value("#" <> hex) when byte_size(hex) == 3 do
    <<r::binary-size(1), g::binary-size(1), b::binary-size(1)>> = hex
    parse_color_value("#" <> r <> r <> g <> g <> b <> b)
  end

  defp parse_color_value("rgb(" <> rest), do: parse_rgb_fn(rest)
  defp parse_color_value("rgba(" <> rest), do: parse_rgb_fn(rest)
  defp parse_color_value("hsl(" <> rest), do: parse_hsl_fn(rest)
  defp parse_color_value("hsla(" <> rest), do: parse_hsl_fn(rest)

  defp parse_color_value(name) do
    case Map.fetch(@named_colors, name) do
      {:ok, {r, g, b}} -> Color.rgb255(r, g, b)
      :error -> nil
    end
  end

  defp parse_rgb_fn(rest) do
    inner = rest |> String.trim_trailing(")") |> strip_slash_alpha()

    parts =
      inner
      |> String.split([",", " "], trim: true)
      |> Enum.take(3)

    with [rs, gs, bs] <- parts,
         {r, ""} <- Float.parse(rs),
         {g, ""} <- Float.parse(gs),
         {b, ""} <- Float.parse(bs) do
      Color.rgb255(clamp_byte(r), clamp_byte(g), clamp_byte(b))
    else
      _ -> nil
    end
  end

  defp parse_hsl_fn(rest) do
    inner = rest |> String.trim_trailing(")") |> strip_slash_alpha()

    parts =
      inner
      |> String.split([",", " "], trim: true)
      |> Enum.take(3)

    with [hs, ss, ls] <- parts,
         h when is_number(h) <- parse_hue_degrees(hs),
         s when is_number(s) <- parse_unit_percent(ss),
         l when is_number(l) <- parse_unit_percent(ls) do
      hsl_to_rgb(h, s, l)
    else
      _ -> nil
    end
  end

  defp strip_slash_alpha(inner) do
    case String.split(inner, "/", parts: 2) do
      [rgb_part, _alpha] -> rgb_part
      [rgb_part] -> rgb_part
    end
  end

  defp parse_hue_degrees(str) do
    clean = str |> String.trim() |> String.trim_trailing("deg")

    case Float.parse(clean) do
      {num, ""} -> normalize_hue(num)
      _ -> nil
    end
  end

  defp normalize_hue(h) do
    rem_h = :math.fmod(h, 360.0)
    if rem_h < 0.0, do: rem_h + 360.0, else: rem_h
  end

  @spec parse_unit_percent(binary()) :: float() | nil
  def parse_unit_percent(str) do
    trimmed = String.trim(str)

    if String.ends_with?(trimmed, "%") do
      case Float.parse(String.trim_trailing(trimmed, "%")) do
        {num, ""} -> (num / 100.0) |> max(0.0) |> min(1.0)
        _ -> nil
      end
    else
      nil
    end
  end

  defp hsl_to_rgb(h, s, l) do
    c = (1.0 - abs(2.0 * l - 1.0)) * s
    x = c * (1.0 - abs(:math.fmod(h / 60.0, 2.0) - 1.0))
    m = l - c / 2.0
    {r1, g1, b1} = hsl_sector(h, c, x)

    Color.rgb255(
      clamp_byte((r1 + m) * 255.0),
      clamp_byte((g1 + m) * 255.0),
      clamp_byte((b1 + m) * 255.0)
    )
  end

  defp hsl_sector(h, c, x) when h < 60.0, do: {c, x, 0.0}
  defp hsl_sector(h, c, x) when h < 120.0, do: {x, c, 0.0}
  defp hsl_sector(h, c, x) when h < 180.0, do: {0.0, c, x}
  defp hsl_sector(h, c, x) when h < 240.0, do: {0.0, x, c}
  defp hsl_sector(h, c, x) when h < 300.0, do: {x, 0.0, c}
  defp hsl_sector(_h, c, x), do: {c, 0.0, x}

  @spec parse_rgba_alpha(term()) :: float() | nil
  def parse_rgba_alpha(color_str) when is_binary(color_str) do
    cond do
      String.starts_with?(color_str, ["rgba(", "hsla("]) ->
        extract_alpha_from_fn(color_str)

      String.starts_with?(color_str, ["rgb(", "hsl("]) and String.contains?(color_str, "/") ->
        extract_alpha_from_fn(color_str)

      true ->
        nil
    end
  end

  def parse_rgba_alpha(_), do: nil

  defp extract_alpha_from_fn(str) do
    inner =
      str
      |> strip_color_fn_prefix()
      |> String.trim_trailing(")")

    alpha_str =
      case :binary.split(inner, "/") do
        [_, after_slash] ->
          String.trim(after_slash)

        [_] ->
          case :binary.split(inner, ",", [:global]) do
            [_, _, _, fourth | _] -> String.trim(fourth)
            _ -> ""
          end
      end

    parse_alpha_value(alpha_str)
  end

  defp strip_color_fn_prefix("rgba(" <> rest), do: rest
  defp strip_color_fn_prefix("hsla(" <> rest), do: rest
  defp strip_color_fn_prefix("rgb(" <> rest), do: rest
  defp strip_color_fn_prefix("hsl(" <> rest), do: rest
  defp strip_color_fn_prefix(str), do: String.replace(str, ~r/^[a-z]+\(/, "")

  defp parse_alpha_value(""), do: nil

  defp parse_alpha_value(str) do
    if String.ends_with?(str, "%") do
      parse_unit_percent(str)
    else
      case Float.parse(str) do
        {a, ""} -> a |> max(0.0) |> min(1.0)
        _ -> nil
      end
    end
  end

  defp clamp_byte(n), do: n |> round() |> max(0) |> min(255)

  # -- Background URLs & gradients --

  @spec extract_bg_url(term()) :: binary() | nil
  def extract_bg_url(value) when is_binary(value) do
    if :binary.match(value, "(") == :nomatch do
      nil
    else
      case Regex.run(~r/url\(\s*(?:"([^"]+)"|'([^']+)'|([^)]+))\s*\)/i, value) do
        [_, dq] when dq != "" -> dq
        [_, "", sq] when sq != "" -> sq
        [_, "", "", uq] -> non_empty_trimmed(uq)
        _ -> nil
      end
    end
  end

  def extract_bg_url(_), do: nil

  defp non_empty_trimmed(str) do
    trimmed = String.trim(str)
    if trimmed == "", do: nil, else: trimmed
  end

  @spec parse_gradient(term()) :: map() | nil
  def parse_gradient(value) when is_binary(value) do
    if :binary.match(value, "(") == :nomatch do
      nil
    else
      down = String.downcase(value)

      cond do
        String.contains?(down, "linear-gradient(") -> parse_linear_gradient(value)
        String.contains?(down, "radial-gradient(") -> parse_radial_gradient(value)
        true -> nil
      end
    end
  end

  def parse_gradient(_), do: nil

  defp parse_linear_gradient(value) do
    case extract_gradient_inner(value, "linear-gradient(") do
      {:ok, inner} ->
        inner
        |> Values.split_top_level_commas()
        |> build_linear_gradient_spec()

      :error ->
        nil
    end
  end

  defp parse_radial_gradient(value) do
    case extract_gradient_inner(value, "radial-gradient(") do
      {:ok, inner} ->
        inner
        |> Values.split_top_level_commas()
        |> build_radial_gradient_spec()

      :error ->
        nil
    end
  end

  defp extract_gradient_inner(value, prefix) do
    down = String.downcase(value)

    case :binary.match(down, prefix) do
      {idx, len} ->
        rest = binary_part(value, idx + len, byte_size(value) - idx - len)

        case Values.extract_balanced_parens(rest, 1, []) do
          {:ok, inner, _after} -> {:ok, inner}
          :error -> :error
        end

      :nomatch ->
        :error
    end
  end

  defp build_linear_gradient_spec([first | rest] = parts) do
    case parse_gradient_direction(first) do
      {:ok, dir_spec} -> finalize_linear_gradient(rest, dir_spec)
      :none -> finalize_linear_gradient(parts, {:vertical, 180.0, false})
    end
  end

  defp build_linear_gradient_spec(_), do: nil

  defp build_radial_gradient_spec([first | rest] = parts) do
    stop_parts = if is_nil(extract_stop_color(first)), do: rest, else: parts

    case parse_gradient_stops(stop_parts) do
      [{_, from_c} | [_ | _]] = stops ->
        {_, to_c} = List.last(stops)
        %{type: :radial, from: from_c, to: to_c, stops: stops}

      _ ->
        nil
    end
  end

  defp build_radial_gradient_spec(_), do: nil

  defp parse_gradient_direction(token) do
    down = token |> String.trim() |> String.downcase() |> String.replace(~r/\s+/, " ")

    case Map.fetch(@gradient_directions, down) do
      {:ok, spec} -> {:ok, spec}
      :error -> parse_gradient_angle(down)
    end
  end

  defp parse_gradient_angle(down) do
    case Values.parse_angle_degrees(down) do
      nil -> :none
      deg -> {:ok, classify_gradient_angle(normalize_hue(deg))}
    end
  end

  defp classify_gradient_angle(angle) do
    cond do
      abs(angle - 90.0) < 0.01 or abs(angle - 270.0) < 0.01 ->
        {:horizontal, angle, false}

      abs(angle) < 0.01 or abs(angle - 180.0) < 0.01 ->
        {:vertical, angle, false}

      true ->
        dir = if angle_near_horizontal?(angle), do: :horizontal, else: :vertical
        {dir, angle, true}
    end
  end

  defp angle_near_horizontal?(angle) do
    (angle > 45.0 and angle < 135.0) or (angle > 225.0 and angle < 315.0)
  end

  defp finalize_linear_gradient(stop_parts, {direction, angle, diagonal?}) do
    case parse_gradient_stops(stop_parts) do
      [{_, from_c}, {_, to_c}] when not diagonal? ->
        %{direction: direction, from: from_c, to: to_c}

      [{_, from_c} | [_ | _]] = stops ->
        {_, to_c} = List.last(stops)
        %{direction: direction, from: from_c, to: to_c, angle: angle, stops: stops}

      _ ->
        nil
    end
  end

  defp parse_gradient_stops(stop_parts) do
    raw =
      stop_parts
      |> Enum.map(&parse_single_stop/1)
      |> Enum.reject(&is_nil/1)

    assign_stop_positions(raw)
  end

  defp parse_single_stop(stop) do
    tokens = Values.tokenize_css_value(stop)
    color = Enum.find_value(tokens, &parse_color/1)

    if is_nil(color) do
      nil
    else
      pos = Enum.find_value(tokens, &parse_unit_percent/1)
      {pos, color}
    end
  end

  defp assign_stop_positions([]), do: []
  defp assign_stop_positions([_single]), do: []

  defp assign_stop_positions(raw_stops) do
    count = length(raw_stops)

    raw_stops
    |> Enum.with_index()
    |> Enum.map(fn
      {{nil, color}, 0} -> {0.0, color}
      {{nil, color}, idx} when idx == count - 1 -> {1.0, color}
      {{pos, color}, _idx} -> {pos, color}
    end)
    |> fill_missing_stop_positions()
  end

  defp fill_missing_stop_positions(stops) do
    indexed = Enum.with_index(stops)

    Enum.map(indexed, fn
      {{nil, color}, idx} -> {interpolate_stop_pos(indexed, idx), color}
      {{pos, color}, _idx} -> {pos, color}
    end)
  end

  defp interpolate_stop_pos(indexed, idx) do
    {prev_idx, prev_pos} = find_prev_stop_pos(indexed, idx)
    {next_idx, next_pos} = find_next_stop_pos(indexed, idx)
    prev_pos + (next_pos - prev_pos) * (idx - prev_idx) / (next_idx - prev_idx)
  end

  defp find_prev_stop_pos(indexed, idx) do
    indexed
    |> Enum.filter(fn {{pos, _}, i} -> i < idx and is_number(pos) end)
    |> List.last()
    |> case do
      {{pos, _}, i} -> {i, pos}
      nil -> {0, 0.0}
    end
  end

  defp find_next_stop_pos(indexed, idx) do
    indexed
    |> Enum.find(fn {{pos, _}, i} -> i > idx and is_number(pos) end)
    |> case do
      {{pos, _}, i} -> {i, pos}
      nil -> {length(indexed) - 1, 1.0}
    end
  end

  defp extract_stop_color(stop) do
    stop
    |> Values.tokenize_css_value()
    |> Enum.find_value(&parse_color/1)
  end
end
