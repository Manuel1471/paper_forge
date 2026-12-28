defmodule PaperForge.PDF.TextExtractor.ReadingOrder do
  @moduledoc """
  Geometric XY-Cut reading-order engine for multi-column PDF text extraction.

  Separates full-width spanning bands (headers, titles, section banners, footers)
  from column body spans, projects span X-intervals to locate vertical whitespace
  gutters, and recursively orders regions top-to-bottom within each column and
  left-to-right across columns.
  """

  @default_min_gutter 12.0
  @line_y_tolerance 3.0
  @max_depth 16

  @type span :: %{
          required(:text) => binary(),
          required(:x) => float(),
          required(:y) => float(),
          required(:font_size) => number(),
          optional(:width) => float(),
          optional(:height) => float()
        }

  @type mode :: :auto | :columns | :layout | :stream

  @doc """
  Orders `spans` according to the requested reading-order `mode`.

  Returns `{ordered_spans, reordered?}` where `reordered?` is `true` when
  multi-column XY-Cut ordering was applied (or when `:columns` / `:layout`
  explicitly requested geometric ordering).
  """
  @spec order([span()], mode(), keyword()) :: {[span()], boolean()}
  def order(spans, mode \\ :auto, opts \\ [])

  def order([], _mode, _opts), do: {[], false}
  def order(spans, :stream, _opts), do: {spans, false}
  def order(spans, :layout, _opts), do: {sort_layout(spans), true}

  def order(spans, :columns, opts) do
    min_gutter = Keyword.get(opts, :min_gutter, @default_min_gutter) * 1.0
    {ordered, _detected?} = xy_cut(spans, min_gutter, :columns, 0)
    {ordered, true}
  end

  def order(spans, :auto, opts) do
    min_gutter = Keyword.get(opts, :min_gutter, @default_min_gutter) * 1.0

    if single_column_fast?(spans, min_gutter) do
      {sort_layout(spans), false}
    else
      case xy_cut(spans, min_gutter, :auto, 0) do
        {ordered, true} -> {ordered, true}
        {_ordered, false} -> {sort_layout(spans), false}
      end
    end
  end

  # Single-pass O(N) bailout with zero allocations: if fewer than 4 spans exist or
  # all span left edges lie within `min_gutter` of each other, no multi-column gutter
  # can exist.
  defp single_column_fast?(spans, min_gutter) do
    check_single_column(spans, min_gutter, 0, nil, nil)
  end

  defp check_single_column([], _min_gutter, count, _min_x, _max_x) when count < 4, do: true

  defp check_single_column([], min_gutter, _count, min_x, max_x) do
    max_x - min_x < min_gutter * 2.0
  end

  defp check_single_column([%{x: x} | rest], min_gutter, count, nil, nil) do
    check_single_column(rest, min_gutter, count + 1, x, x)
  end

  defp check_single_column([%{x: x} | rest], min_gutter, count, min_x, max_x) do
    next_min = if x < min_x, do: x, else: min_x
    next_max = if x > max_x, do: x, else: max_x
    check_single_column(rest, min_gutter, count + 1, next_min, next_max)
  end

  @doc """
  Sorts spans in standard top-to-bottom, left-to-right layout order.
  """
  @spec sort_layout([span()]) :: [span()]
  def sort_layout(spans) do
    Enum.sort(spans, fn a, b ->
      a.y > b.y or (a.y == b.y and a.x <= b.x)
    end)
  end

  @doc """
  Joins ordered spans into clean text, preserving line breaks and spaces between
  horizontally separated spans on the same baseline.
  """
  @spec spans_to_text([span()]) :: binary()
  def spans_to_text([]), do: ""

  def spans_to_text([first | rest]) do
    {iodata, _prev} =
      Enum.reduce(rest, {[first.text], first}, fn span, {acc, prev} ->
        if same_line?(prev, span) do
          sep = inline_separator(prev, span)
          {[span.text, sep | acc], span}
        else
          {[span.text, "\n" | acc], span}
        end
      end)

    iodata
    |> Enum.reverse()
    |> IO.iodata_to_binary()
  end

  @doc """
  Returns the effective horizontal width of a span in user-space points.
  """
  @spec span_width(span()) :: float()
  def span_width(%{width: width}) when is_number(width) and width > 0, do: width * 1.0

  def span_width(%{text: text, font_size: size}) do
    effective_size = if is_number(size) and size > 0, do: size * 1.0, else: 10.0
    max(String.length(text) * effective_size * 0.52, 1.0)
  end

  # --- Recursive XY-Cut Engine ---

  defp xy_cut(spans, _min_gutter, _mode, depth) when length(spans) <= 1 or depth >= @max_depth do
    {sort_layout(spans), false}
  end

  defp xy_cut(spans, min_gutter, mode, depth) do
    case find_direct_vertical_gutter(spans, min_gutter, mode) do
      {:ok, cut_x} ->
        {left, right} = split_by_x(spans, cut_x)
        {ordered_left, _} = xy_cut(left, min_gutter, mode, depth + 1)
        {ordered_right, _} = xy_cut(right, min_gutter, mode, depth + 1)
        {ordered_left ++ ordered_right, true}

      :none ->
        split_via_spanning_bands(spans, min_gutter, mode, depth)
    end
  end

  defp find_direct_vertical_gutter(spans, min_gutter, mode) do
    intervals =
      spans
      |> Enum.map(fn span -> {span.x, span.x + span_width(span)} end)
      |> Enum.sort_by(&elem(&1, 0))
      |> merge_intervals()

    gutters =
      intervals
      |> Enum.chunk_every(2, 1, :discard)
      |> Enum.filter(fn [{_a0, a1}, {b0, _b1}] -> b0 - a1 >= min_gutter end)
      |> Enum.map(fn [{_a0, a1}, {b0, _b1}] -> {(a1 + b0) / 2.0, b0 - a1} end)

    gutters
    |> Enum.filter(fn {cut_x, _width} ->
      {left, right} = split_by_x(spans, cut_x)
      valid_column_split?(left, right, mode)
    end)
    |> case do
      [] ->
        :none

      valid ->
        # Pick the leftmost valid gutter so multi-column splits proceed cleanly left-to-right.
        {cut_x, _width} = Enum.min_by(valid, &elem(&1, 0))
        {:ok, cut_x}
    end
  end

  defp split_via_spanning_bands(spans, min_gutter, mode, depth) do
    lines = group_into_lines(spans)

    case find_consensus_gutter(lines, min_gutter, mode) do
      {:ok, cut_x} ->
        order_partitioned_bands(
          partition_into_bands(lines, cut_x),
          spans,
          min_gutter,
          mode,
          depth
        )

      :none ->
        {sort_layout(spans), false}
    end
  end

  defp order_partitioned_bands(bands, spans, _min_gutter, _mode, _depth)
       when length(bands) <= 1 do
    {sort_layout(spans), false}
  end

  defp order_partitioned_bands(bands, _spans, min_gutter, mode, depth) do
    {ordered_rev, any_columns?} =
      Enum.reduce(bands, {[], false}, fn {kind, band_spans}, {acc, cols?} ->
        process_band(kind, band_spans, min_gutter, mode, depth, acc, cols?)
      end)

    {ordered_rev |> Enum.reverse() |> List.flatten(), any_columns?}
  end

  defp process_band(:spanning, band_spans, _min_gutter, _mode, _depth, acc, cols?) do
    {[sort_layout(band_spans) | acc], cols?}
  end

  defp process_band(:column, band_spans, min_gutter, mode, depth, acc, cols?) do
    {ordered, band_cols?} = xy_cut(band_spans, min_gutter, mode, depth + 1)
    {[ordered | acc], cols? or band_cols?}
  end

  defp find_consensus_gutter(lines, min_gutter, mode) do
    candidates =
      lines
      |> Enum.flat_map(&line_internal_gaps(&1, min_gutter))
      |> deduplicate_cuts(4.0)

    scored =
      Enum.reduce(candidates, [], fn cut_x, acc ->
        case score_candidate_gutter(lines, cut_x, min_gutter, mode) do
          {:ok, score} -> [{cut_x, score} | acc]
          :skip -> acc
        end
      end)

    case scored do
      [] ->
        :none

      list ->
        {best_cut, _score} = Enum.max_by(list, &elem(&1, 1))
        {:ok, best_cut}
    end
  end

  defp score_candidate_gutter(lines, cut_x, min_gutter, mode) do
    non_spanning = Enum.reject(lines, &line_crosses_x?(&1, cut_x))
    band_spans = List.flatten(non_spanning)

    if band_spans == [] do
      :skip
    else
      {left, right} = split_by_x(band_spans, cut_x)
      evaluate_gutter_partitions(left, right, min_gutter, mode)
    end
  end

  defp evaluate_gutter_partitions([], _right, _min_gutter, _mode), do: :skip
  defp evaluate_gutter_partitions(_left, [], _min_gutter, _mode), do: :skip

  defp evaluate_gutter_partitions(left, right, min_gutter, mode) do
    max_left_x1 = left |> Enum.map(&(&1.x + span_width(&1))) |> Enum.max()
    min_right_x0 = right |> Enum.map(& &1.x) |> Enum.min()
    actual_gap = min_right_x0 - max_left_x1

    if actual_gap >= min_gutter and valid_column_split?(left, right, mode) do
      left_rows = distinct_row_count(left)
      right_rows = distinct_row_count(right)
      {:ok, min(left_rows, right_rows) * 1000.0 + actual_gap}
    else
      :skip
    end
  end

  defp line_internal_gaps(line_spans, min_gutter) do
    line_spans
    |> Enum.sort_by(& &1.x)
    |> Enum.chunk_every(2, 1, :discard)
    |> Enum.flat_map(fn [a, b] ->
      a1 = a.x + span_width(a)
      gap = b.x - a1
      if gap >= min_gutter, do: [(a1 + b.x) / 2.0], else: []
    end)
  end

  defp deduplicate_cuts([], _tol), do: []

  defp deduplicate_cuts(cuts, tol) do
    cuts
    |> Enum.sort()
    |> Enum.reduce([], fn x, acc ->
      case acc do
        [prev | _] when x - prev <= tol -> acc
        _ -> [x | acc]
      end
    end)
    |> Enum.reverse()
  end

  defp partition_into_bands(lines, cut_x) do
    lines
    |> Enum.map(fn line_spans ->
      kind = if line_crosses_x?(line_spans, cut_x), do: :spanning, else: :column
      {kind, line_spans}
    end)
    |> Enum.chunk_by(&elem(&1, 0))
    |> Enum.map(fn chunk ->
      [{kind, _} | _] = chunk
      {kind, Enum.flat_map(chunk, &elem(&1, 1))}
    end)
  end

  defp line_crosses_x?(line_spans, cut_x) do
    Enum.any?(line_spans, fn span ->
      span.x < cut_x and span.x + span_width(span) > cut_x
    end)
  end

  defp split_by_x(spans, cut_x) do
    Enum.split_with(spans, fn span ->
      span.x + span_width(span) / 2.0 <= cut_x
    end)
  end

  defp valid_column_split?([], _right, _mode), do: false
  defp valid_column_split?(_left, [], _mode), do: false
  defp valid_column_split?(_left, _right, :columns), do: true

  defp valid_column_split?(left, right, :auto) do
    left_rows = distinct_row_count(left)
    right_rows = distinct_row_count(right)
    left_rows >= 2 and right_rows >= 2 and y_ranges_overlap?(left, right)
  end

  defp distinct_row_count(spans) do
    spans
    |> group_into_lines()
    |> length()
  end

  defp y_ranges_overlap?(left, right) do
    {l_min, l_max} = y_bounds(left)
    {r_min, r_max} = y_bounds(right)
    min(l_max, r_max) >= max(l_min, r_min) - @line_y_tolerance
  end

  defp y_bounds(spans) do
    ys = Enum.map(spans, & &1.y)
    {Enum.min(ys), Enum.max(ys)}
  end

  defp group_into_lines([]), do: []

  defp group_into_lines(spans) do
    [first | rest] = sort_layout(spans)

    {lines, {_y, current}} =
      Enum.reduce(rest, {[], {first.y, [first]}}, fn span, {acc, {row_y, items}} ->
        if abs(span.y - row_y) <= @line_y_tolerance do
          {acc, {row_y, [span | items]}}
        else
          {[Enum.sort_by(items, & &1.x) | acc], {span.y, [span]}}
        end
      end)

    Enum.reverse([Enum.sort_by(current, & &1.x) | lines])
  end

  defp merge_intervals([]), do: []

  defp merge_intervals([first | rest]) do
    rest
    |> Enum.reduce([first], fn {x0, x1}, [{p0, p1} | tail] = acc ->
      if x0 <= p1 do
        [{p0, max(p1, x1)} | tail]
      else
        [{x0, x1} | acc]
      end
    end)
    |> Enum.reverse()
  end

  defp same_line?(prev, curr) do
    abs(curr.y - prev.y) <= @line_y_tolerance and curr.x >= prev.x - 1.0
  end

  defp inline_separator(prev, curr) do
    cond do
      String.ends_with?(prev.text, " ") or String.starts_with?(curr.text, " ") -> ""
      curr.x - (prev.x + span_width(prev)) > 1.5 -> " "
      true -> ""
    end
  end
end
