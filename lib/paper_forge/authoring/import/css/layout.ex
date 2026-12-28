defmodule PaperForge.Import.CSS.Layout do
  @moduledoc false

  alias PaperForge.Import.CSS.Values

  @spec parse_grid_columns(binary() | nil, keyword()) :: {pos_integer(), list() | nil}
  def parse_grid_columns(value, options \\ [])
  def parse_grid_columns(nil, _options), do: {2, nil}

  def parse_grid_columns(value, options) when is_binary(value) do
    px_ratio = Values.extract_px_ratio(options)
    expanded = expand_grid_repeat(String.trim(value))
    tokens = Values.tokenize_css_value(expanded)

    case tokens do
      [] -> {2, nil}
      tracks -> build_grid_tracks(tracks, px_ratio)
    end
  end

  @spec child_column_width(map(), keyword()) :: term()
  def child_column_width(styles, options \\ []) do
    px_ratio = Values.extract_px_ratio(options)

    cond do
      is_binary(:maps.get("width", styles, nil)) ->
        parse_column_width_token(:maps.get("width", styles, nil), px_ratio)

      is_binary(:maps.get("flex-basis", styles, nil)) ->
        parse_flex_basis_column_width(
          :maps.get("flex-basis", styles, nil),
          :maps.get("flex-grow", styles, nil),
          px_ratio
        )

      is_binary(:maps.get("flex", styles, nil)) ->
        parse_flex_column_width(:maps.get("flex", styles, nil), px_ratio)

      true ->
        parse_flex_grow_or_display_width(styles)
    end
  end

  @spec parse_table_col_width(binary() | nil, keyword()) :: {:percent, float()} | float() | nil
  def parse_table_col_width(value, options \\ [])
  def parse_table_col_width(nil, _options), do: nil

  def parse_table_col_width(value, options) when is_binary(value) do
    px_ratio = Values.extract_px_ratio(options)
    down = value |> String.trim() |> String.downcase()

    cond do
      down == "" or down in ["auto", "none"] ->
        nil

      String.ends_with?(down, "%") ->
        Values.parse_percent_track(down)

      true ->
        Values.parse_positive_length(down, px_ratio)
    end
  end

  @spec expand_grid_repeat(binary()) :: binary()
  def expand_grid_repeat(value) do
    Regex.replace(~r/repeat\(\s*(\d+)\s*,\s*([^)]+)\)/i, value, fn _, count_str, track ->
      count = String.to_integer(count_str) |> max(1) |> min(64)
      List.duplicate(String.trim(track), count) |> Enum.join(" ")
    end)
  end

  @spec inline_block_display?(binary() | nil) :: boolean()
  def inline_block_display?(nil), do: false

  def inline_block_display?(display) when is_binary(display) do
    display == "inline-block" or String.downcase(String.trim(display)) == "inline-block"
  end

  @spec parse_grid_span(binary()) :: pos_integer() | nil
  def parse_grid_span(value) do
    down = String.downcase(String.trim(value))

    case Regex.run(~r/\bspan\s+(\d+)\b/, down, capture: :all_but_first) do
      [digits] -> parse_positive_int(digits)
      _ -> parse_grid_line_span(down)
    end
  end

  @spec parse_grid_row_track(binary(), float()) :: float() | :auto
  def parse_grid_row_track(token, px_ratio) do
    down = token |> String.trim() |> String.downcase()

    if down in ["auto", "min-content", "max-content"] do
      :auto
    else
      Values.do_parse_length(down, 10.0, px_ratio) || :auto
    end
  end

  @spec parse_grid_template_areas(binary()) :: map()
  def parse_grid_template_areas(value) do
    rows =
      Regex.scan(~r/"([^"]*)"|'([^']*)'/, value)
      |> Enum.map(fn
        [_, dq] -> dq
        [_, "", sq] -> sq
        _ -> ""
      end)

    bounds =
      rows
      |> Enum.with_index(1)
      |> Enum.reduce(%{}, &accumulate_grid_area_row/2)

    Map.new(bounds, fn {name, {r1, r2, c1, c2}} ->
      {name, {r1, c1, r2 - r1 + 1, c2 - c1 + 1}}
    end)
  end

  defp build_grid_tracks(tracks, px_ratio) do
    count = length(tracks)
    parsed = Enum.map(tracks, &parse_grid_track(&1, px_ratio))

    cond do
      Enum.all?(parsed, &match?({:fr, _}, &1)) ->
        build_fr_grid_tracks(count, parsed)

      Enum.any?(parsed, &is_nil/1) ->
        {count, nil}

      true ->
        widths =
          Enum.map(parsed, fn
            {:fr, _} -> :fill
            spec -> spec
          end)

        {count, widths}
    end
  end

  defp build_fr_grid_tracks(count, parsed) do
    frs = Enum.map(parsed, fn {:fr, n} -> n end)
    first = hd(frs)

    if Enum.all?(frs, &(abs(&1 - first) < 0.0001)) do
      {count, nil}
    else
      total = Enum.sum(frs)
      {count, Enum.map(frs, fn fr -> {:percent, fr / total * 100.0} end)}
    end
  end

  defp parse_grid_track(token, px_ratio) do
    down = String.downcase(String.trim(token))

    cond do
      String.ends_with?(down, "fr") ->
        case Float.parse(String.trim_trailing(down, "fr")) do
          {n, ""} when n > 0 -> {:fr, n}
          _ -> nil
        end

      String.starts_with?(down, "calc(") ->
        Values.parse_calc_width(down, px_ratio)

      String.ends_with?(down, "%") ->
        Values.parse_percent_track(down)

      true ->
        Values.do_parse_length(down, 10.0, px_ratio)
    end
  end

  defp parse_column_width_token(val, px_ratio) do
    down = String.downcase(String.trim(val))

    cond do
      down in ["auto", "100%", "100.0%"] -> :fill
      String.starts_with?(down, "calc(") -> Values.parse_calc_width(down, px_ratio)
      String.ends_with?(down, "%") -> Values.parse_percent_track(down)
      true -> Values.do_parse_length(down, 10.0, px_ratio)
    end
  end

  defp parse_flex_basis_column_width(basis, flex_grow, px_ratio) do
    if auto_or_zero_basis?(basis) do
      case Values.parse_positive_float(flex_grow) do
        n when is_number(n) -> {:fr, n}
        nil -> parse_column_width_token(basis, px_ratio)
      end
    else
      parse_column_width_token(basis, px_ratio)
    end
  end

  defp parse_flex_grow_or_display_width(styles) do
    case Values.parse_positive_float(:maps.get("flex-grow", styles, nil)) do
      n when is_number(n) ->
        {:fr, n}

      nil ->
        if(inline_block_display?(:maps.get("display", styles, nil)), do: :intrinsic, else: nil)
    end
  end

  defp parse_flex_column_width(val, px_ratio) do
    case Values.tokenize_css_value(val) do
      [grow] ->
        flex_grow_or_fill(grow)

      [grow, _shrink] ->
        flex_grow_or_fill(grow)

      [grow, _shrink, basis | _] ->
        parse_flex_triple_width(grow, basis, px_ratio)

      _ ->
        :fill
    end
  end

  defp parse_flex_triple_width(grow, basis, px_ratio) do
    if auto_or_zero_basis?(basis) do
      case Values.parse_positive_float(grow) do
        n when is_number(n) -> {:fr, n}
        nil -> parse_column_width_token(basis, px_ratio)
      end
    else
      parse_column_width_token(basis, px_ratio)
    end
  end

  defp flex_grow_or_fill(grow) do
    case Values.parse_positive_float(grow) do
      n when is_number(n) -> {:fr, n}
      nil -> :fill
    end
  end

  defp auto_or_zero_basis?(basis) when is_binary(basis) do
    String.downcase(String.trim(basis)) in ["auto", "0", "0px", "0pt", "0%"]
  end

  defp accumulate_grid_area_row({row_str, row_idx}, acc) do
    row_str
    |> String.split(~r/\s+/, trim: true)
    |> Enum.with_index(1)
    |> Enum.reduce(acc, &update_grid_area_cell(&1, row_idx, &2))
  end

  defp update_grid_area_cell({cell, col_idx}, row_idx, acc) do
    if dot_placeholder?(cell) do
      acc
    else
      Map.update(acc, cell, {row_idx, row_idx, col_idx, col_idx}, fn {r1, r2, c1, c2} ->
        {min(r1, row_idx), max(r2, row_idx), min(c1, col_idx), max(c2, col_idx)}
      end)
    end
  end

  defp dot_placeholder?(cell), do: String.match?(cell, ~r/^\.+$/)

  defp parse_grid_line_span(down) do
    case String.split(down, "/", parts: 2) do
      [start_s, end_s] ->
        with {s, ""} when s > 0 <- Integer.parse(String.trim(start_s)),
             {e, ""} when e > s <- Integer.parse(String.trim(end_s)) do
          e - s
        else
          _ -> nil
        end

      _ ->
        nil
    end
  end

  defp parse_positive_int(str) do
    case Integer.parse(str) do
      {n, ""} when n > 0 -> n
      _ -> nil
    end
  end
end
