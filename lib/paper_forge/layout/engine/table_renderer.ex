defmodule PaperForge.Layout.Engine.TableRenderer do
  @moduledoc false

  alias PaperForge.Layout.Engine.Tables
  alias PaperForge.Page

  def render_table_placement(page, block, y, width, measured_rows, document) do
    layout = table_render_layout(page, block, y, width, measured_rows, document)
    initial_borders = {%{}, %{}, %{}, []}

    {page, borders, text_ops} =
      render_table_rows(measured_rows, 0, page, initial_borders, [], layout)

    page
    |> emit_table_borders(borders, layout)
    |> Page.prepend_operations(text_ops)
  end

  defp render_table_rows([], _row_index, page, borders, texts, _layout) do
    {page, borders, texts}
  end

  defp render_table_rows(
         [%{plain?: true} = row | rest],
         row_index,
         page,
         borders,
         texts,
         %{fast_plain_rows?: true} = layout
       ) do
    row_style = table_row_style(row_index, layout)
    row_y = elem(layout.row_offsets, row_index)
    row_height = elem(layout.row_offsets, row_index + 1) - row_y
    text_y = row_y + layout.padding_y + row_style.size
    box_height = max(row_height - layout.padding_y_twice, row_style.line_height)

    {next_page, next_texts} =
      case row_style.fill do
        nil ->
          {page,
           collect_plain_row_text_ops(
             row.cells,
             0,
             text_y,
             box_height,
             row_style.base_text_opts,
             layout,
             texts
           )}

        fill_color ->
          row_ctx = {row_y, row_height, text_y, box_height, fill_color, row_style.base_text_opts}
          render_plain_filled_cells(row.cells, 0, row_ctx, layout, page, texts)
      end

    render_table_rows(rest, row_index + 1, next_page, borders, next_texts, layout)
  end

  defp render_table_rows([row | rest], row_index, page, borders, texts, layout) do
    {next_page, next_borders, next_texts} =
      render_table_row(row, row_index, page, borders, texts, layout)

    render_table_rows(rest, row_index + 1, next_page, next_borders, next_texts, layout)
  end

  defp collect_plain_row_text_ops([], _col, _text_y, _box_h, _base_opts, _layout, acc), do: acc

  defp collect_plain_row_text_ops([cell | rest], col, text_y, box_h, base_opts, layout, acc) do
    {cell_text, prewrapped_lines} = cell_lines_and_text(cell.lines)

    options = [
      {:x, elem(layout.col_text_x, col)},
      {:y, text_y},
      {:width, elem(layout.col_text_widths, col)},
      {:height, box_h},
      {:prewrapped_lines, prewrapped_lines}
      | base_opts
    ]

    collect_plain_row_text_ops(
      rest,
      col + 1,
      text_y,
      box_h,
      base_opts,
      layout,
      [{:text_box, cell_text, options} | acc]
    )
  end

  defp render_plain_filled_cells([], _col, _row_ctx, _layout, page, acc), do: {page, acc}

  defp render_plain_filled_cells(
         [cell | rest],
         col,
         {row_y, row_h, text_y, box_h, fill_color, base_opts} = row_ctx,
         layout,
         page,
         acc
       ) do
    cell_x = elem(layout.col_offsets, col)
    cell_w = elem(layout.col_offsets, col + 1) - cell_x
    page = maybe_draw_table_cell_fill(page, fill_color, {cell_x, row_y, cell_w, row_h})
    {cell_text, prewrapped_lines} = cell_lines_and_text(cell.lines)

    options = [
      {:x, elem(layout.col_text_x, col)},
      {:y, text_y},
      {:width, elem(layout.col_text_widths, col)},
      {:height, box_h},
      {:prewrapped_lines, prewrapped_lines}
      | base_opts
    ]

    render_plain_filled_cells(
      rest,
      col + 1,
      row_ctx,
      layout,
      page,
      [{:text_box, cell_text, options} | acc]
    )
  end

  defp cell_lines_and_text([single] = lines), do: {single, lines}
  defp cell_lines_and_text([]), do: {"", [""]}
  defp cell_lines_and_text(many), do: {Enum.join(many, "\n"), many}

  defp table_render_layout(page, block, y, width, measured_rows, document) do
    opts = block.options
    x = Keyword.get(opts, :x, Page.content_left(page))
    padding_x = Tables.table_padding_x(block)
    padding_y = Tables.table_padding_y(block)

    {col_offsets, col_text_x, col_text_widths, col_count} =
      build_table_column_metrics(opts, measured_rows, x, width, padding_x)

    row_offsets = row_heights_offsets_tuple(measured_rows, y)
    row_count = tuple_size(row_offsets) - 1
    default_align = Keyword.get(opts, :cell_align, :left)
    default_valign = Keyword.get(opts, :cell_valign, :top)
    default_border_color = Keyword.get(opts, :stroke_color, PaperForge.Color.gray(0.65))
    line_width = Keyword.get(opts, :line_width, 0.5)
    borders_enabled? = is_number(line_width) and line_width > 0
    default_borders = Keyword.get(opts, :borders, :all)

    uniform_borders? =
      borders_enabled? and not is_nil(default_border_color) and
        uniform_borders_spec?(default_borders) and row_count > 0 and col_count > 0 and
        uniform_table_grid?(measured_rows, col_count, default_border_color)

    {header_row_style, body_row_style, stripe_row_style} =
      build_table_row_styles(block, opts, document, default_align)

    %{
      col_offsets: col_offsets,
      col_text_x: col_text_x,
      col_text_widths: col_text_widths,
      col_count: col_count,
      row_offsets: row_offsets,
      row_count: row_count,
      padding_x: padding_x,
      padding_y: padding_y,
      padding_y_twice: padding_y * 2,
      header?: Tables.table_fragment_header?(block, measured_rows),
      header_row_style: header_row_style,
      body_row_style: body_row_style,
      stripe_row_style: stripe_row_style,
      default_border_color: default_border_color,
      line_width: line_width,
      borders_enabled?: borders_enabled?,
      uniform_borders?: uniform_borders?,
      fast_plain_rows?: uniform_borders? and default_valign == :top and page.origin == :top_left,
      default_borders: default_borders,
      default_align: default_align,
      default_valign: default_valign,
      origin: page.origin
    }
  end

  defp build_table_column_metrics(opts, measured_rows, x, width, padding_x) do
    column_count =
      Enum.reduce(measured_rows, 1, fn row, acc ->
        max(acc, Map.get(row, :cell_count) || length(row.cells))
      end)

    column_widths =
      Keyword.get(opts, :column_widths) || List.duplicate(width / column_count, column_count)

    col_offsets = prefix_offsets_tuple(column_widths, x)
    col_count = tuple_size(col_offsets) - 1
    padding_x_twice = padding_x * 2

    col_text_x =
      for(i <- 0..(col_count - 1), do: elem(col_offsets, i) + padding_x) |> List.to_tuple()

    col_text_widths =
      for(
        i <- 0..(col_count - 1),
        do: max(elem(col_offsets, i + 1) - elem(col_offsets, i) - padding_x_twice, 1)
      )
      |> List.to_tuple()

    {col_offsets, col_text_x, col_text_widths, col_count}
  end

  defp build_table_row_styles(block, opts, document, default_align) do
    body_font = Keyword.get(opts, :font, document.default_font)
    body_size = Keyword.get(opts, :size, 9)
    body_line_height = Tables.table_line_height(block, false)
    body_color = Keyword.get(opts, :color, PaperForge.Color.black())
    body_fill_color = Keyword.get(opts, :body_fill_color)
    stripe_fill_color = resolve_stripe_fill_color(opts)

    header_font = Keyword.get(opts, :header_font, body_font)
    header_size = Keyword.get(opts, :header_size, body_size)
    header_line_height = Tables.table_line_height(block, true)
    header_color = Keyword.get(opts, :header_color, body_color)
    header_fill_color = Keyword.get(opts, :header_fill_color, PaperForge.Color.gray(0.92))

    body_row_style = %{
      fill: body_fill_color,
      font: body_font,
      size: body_size,
      line_height: body_line_height,
      color: body_color,
      base_text_opts:
        build_row_base_text_opts(
          body_font,
          body_size,
          body_line_height,
          body_color,
          default_align
        )
    }

    stripe_row_style =
      if is_nil(stripe_fill_color),
        do: body_row_style,
        else: %{body_row_style | fill: stripe_fill_color}

    header_row_style = %{
      fill: header_fill_color,
      font: header_font,
      size: header_size,
      line_height: header_line_height,
      color: header_color,
      base_text_opts:
        build_row_base_text_opts(
          header_font,
          header_size,
          header_line_height,
          header_color,
          default_align
        )
    }

    {header_row_style, body_row_style, stripe_row_style}
  end

  defp build_row_base_text_opts(font, size, line_height, color, align) do
    opts = [size: size, line_height: line_height, color: color, align: align]
    if font, do: [{:font, font} | opts], else: opts
  end

  defp row_heights_offsets_tuple(rows, start) do
    row_heights_offsets_loop(rows, start, [start])
  end

  defp row_heights_offsets_loop([], _cursor, acc) do
    acc |> Enum.reverse() |> List.to_tuple()
  end

  defp row_heights_offsets_loop([row | rest], cursor, acc) do
    next = cursor + row.height
    row_heights_offsets_loop(rest, next, [next | acc])
  end

  defp resolve_stripe_fill_color(opts) do
    Keyword.get(opts, :stripe_fill_color) ||
      Keyword.get(opts, :stripe_color) ||
      if(Keyword.get(opts, :striped, false), do: PaperForge.Color.rgb(0.96, 0.97, 0.98))
  end

  defp uniform_borders_spec?(:all), do: true

  defp uniform_borders_spec?(borders) when is_list(borders) do
    :top in borders and :right in borders and :bottom in borders and :left in borders
  end

  defp uniform_borders_spec?(_other), do: false

  defp uniform_table_grid?([], _col_count, _default_color), do: true

  defp uniform_table_grid?([%{plain?: true, cell_count: count} | rest], col_count, default_color) do
    count == col_count and uniform_table_grid?(rest, col_count, default_color)
  end

  defp uniform_table_grid?([row | rest], col_count, default_color) do
    uniform_row_cells?(row.cells, 0, col_count, default_color) and
      uniform_table_grid?(rest, col_count, default_color)
  end

  defp uniform_row_cells?([], col, col_count, _default_color), do: col == col_count

  defp uniform_row_cells?([cell | rest], col, col_count, default_color) do
    cell.colspan == 1 and
      cell.rowspan == 1 and
      (is_nil(cell.column) or cell.column == col) and
      (is_nil(cell.border_color) or cell.border_color == default_color) and
      (is_nil(cell.borders) or uniform_borders_spec?(cell.borders)) and
      uniform_row_cells?(rest, col + 1, col_count, default_color)
  end

  defp prefix_offsets_tuple(sizes, start) do
    {reversed, _cursor} =
      Enum.reduce(sizes, {[start], start}, fn size, {acc, cursor} ->
        next = cursor + size
        {[next | acc], next}
      end)

    reversed |> Enum.reverse() |> List.to_tuple()
  end

  defp render_table_row(row, row_index, page, border_acc, texts, layout) do
    row_style = table_row_style(row_index, layout)
    row_y = elem(layout.row_offsets, row_index)

    {page, border_acc, texts, _next_col} =
      Enum.reduce(row.cells, {page, border_acc, texts, 0}, fn cell, acc ->
        render_table_cell(cell, row_index, row_y, row_style, layout, acc)
      end)

    {page, border_acc, texts}
  end

  defp table_row_style(0, %{header?: true} = layout), do: layout.header_row_style

  defp table_row_style(row_index, layout) do
    if rem(row_index, 2) == 1, do: layout.stripe_row_style, else: layout.body_row_style
  end

  defp render_table_cell(cell, row_index, row_y, row_style, layout, acc) do
    {cur_page, cur_borders, cur_texts, next_col} = acc
    column = cell.column || next_col
    colspan = min(cell.colspan, max(layout.col_count - column, 1))
    cell_x = elem(layout.col_offsets, column)
    cell_x2 = elem(layout.col_offsets, column + colspan)
    cell_y2 = elem(layout.row_offsets, min(row_index + cell.rowspan, layout.row_count))
    rect = {cell_x, row_y, cell_x2 - cell_x, cell_y2 - row_y}

    cur_page = maybe_draw_table_cell_fill(cur_page, cell.fill_color || row_style.fill, rect)

    cur_borders =
      collect_cell_borders(cur_borders, cell, {cell_x, row_y, cell_x2, cell_y2}, layout)

    text_op = build_table_cell_text_op(cell, rect, row_style, layout)

    {cur_page, cur_borders, [text_op | cur_texts], column + colspan}
  end

  defp maybe_draw_table_cell_fill(page, nil, _rect), do: page

  defp maybe_draw_table_cell_fill(page, fill_color, {x, y, width, height}) do
    Page.rectangle(page,
      x: x,
      y: y,
      width: width,
      height: height,
      stroke: false,
      fill: true,
      fill_color: fill_color
    )
  end

  defp collect_cell_borders(border_acc, _cell, _bounds, %{borders_enabled?: false}),
    do: border_acc

  defp collect_cell_borders(border_acc, _cell, _bounds, %{uniform_borders?: true}),
    do: border_acc

  defp collect_cell_borders(border_acc, cell, bounds, layout) do
    borders = cell.borders || layout.default_borders
    color = cell.border_color || layout.default_border_color

    cond do
      borders == :none or is_nil(color) ->
        border_acc

      is_nil(cell.border_color) or cell.border_color == layout.default_border_color ->
        {def_h, def_v, overrides, order} = border_acc
        {def_h, def_v} = add_cell_border_segments(def_h, def_v, borders, bounds)
        {def_h, def_v, overrides, order}

      true ->
        collect_override_border(border_acc, color, borders, bounds)
    end
  end

  defp collect_override_border({def_h, def_v, overrides, order}, color, borders, bounds) do
    {bucket_h, bucket_v, order} =
      case Map.fetch(overrides, color) do
        {:ok, {h, v}} -> {h, v, order}
        :error -> {%{}, %{}, [color | order]}
      end

    {bucket_h, bucket_v} = add_cell_border_segments(bucket_h, bucket_v, borders, bounds)
    {def_h, def_v, Map.put(overrides, color, {bucket_h, bucket_v}), order}
  end

  defp add_cell_border_segments(h_map, v_map, :all, {x1, y1, x2, y2}) do
    h_map =
      h_map
      |> prepend_segment(y1, {x1, x2})
      |> prepend_segment(y2, {x1, x2})

    v_map =
      v_map
      |> prepend_segment(x1, {y1, y2})
      |> prepend_segment(x2, {y1, y2})

    {h_map, v_map}
  end

  defp add_cell_border_segments(h_map, v_map, borders, {x1, y1, x2, y2}) do
    Enum.reduce(List.wrap(borders), {h_map, v_map}, fn
      :top, {h, v} -> {prepend_segment(h, y1, {x1, x2}), v}
      :bottom, {h, v} -> {prepend_segment(h, y2, {x1, x2}), v}
      :left, {h, v} -> {h, prepend_segment(v, x1, {y1, y2})}
      :right, {h, v} -> {h, prepend_segment(v, x2, {y1, y2})}
      _unknown, acc -> acc
    end)
  end

  defp prepend_segment(map, key, interval) do
    case Map.fetch(map, key) do
      {:ok, list} -> Map.put(map, key, [interval | list])
      :error -> Map.put(map, key, [interval])
    end
  end

  defp emit_table_borders(page, _borders, %{borders_enabled?: false}), do: page

  defp emit_table_borders(page, _borders, %{uniform_borders?: true} = layout) do
    emit_uniform_table_borders(page, layout)
  end

  defp emit_table_borders(page, {def_h, def_v, overrides, order}, layout) do
    page =
      if map_size(def_h) > 0 or map_size(def_v) > 0 do
        emit_border_bucket(page, def_h, def_v, layout.default_border_color, layout.line_width)
      else
        page
      end

    order
    |> Enum.reverse()
    |> Enum.reduce(page, fn color, current ->
      {h_map, v_map} = Map.fetch!(overrides, color)
      emit_border_bucket(current, h_map, v_map, color, layout.line_width)
    end)
  end

  defp emit_uniform_table_borders(page, layout) do
    col_offsets = layout.col_offsets
    row_offsets = layout.row_offsets
    col_count = layout.col_count
    row_count = layout.row_count

    x_start = elem(col_offsets, 0)
    x_end = elem(col_offsets, col_count)
    y_start = elem(row_offsets, 0)
    y_end = elem(row_offsets, row_count)

    segments =
      col_offsets
      |> prepend_vertical_segments(col_count, y_start, y_end, [])
      |> then(&prepend_horizontal_segments(row_offsets, row_count, x_start, x_end, &1))

    Page.path(page, segments,
      fill: false,
      stroke: true,
      stroke_color: layout.default_border_color,
      line_width: layout.line_width
    )
  end

  defp prepend_vertical_segments(_col_offsets, index, _y_start, _y_end, acc) when index < 0,
    do: acc

  defp prepend_vertical_segments(col_offsets, index, y_start, y_end, acc) do
    x = elem(col_offsets, index)

    prepend_vertical_segments(
      col_offsets,
      index - 1,
      y_start,
      y_end,
      [{:move_to, x, y_start}, {:line_to, x, y_end} | acc]
    )
  end

  defp prepend_horizontal_segments(_row_offsets, index, _x_start, _x_end, acc) when index < 0,
    do: acc

  defp prepend_horizontal_segments(row_offsets, index, x_start, x_end, acc) do
    y = elem(row_offsets, index)

    prepend_horizontal_segments(
      row_offsets,
      index - 1,
      x_start,
      x_end,
      [{:move_to, x_start, y}, {:line_to, x_end, y} | acc]
    )
  end

  defp emit_border_bucket(page, h_map, v_map, color, line_width) do
    lines = merge_horizontal_segments(h_map) ++ merge_vertical_segments(v_map)

    case lines do
      [] ->
        page

      [{x1, y1, x2, y2}] ->
        Page.line(page,
          x1: x1,
          y1: y1,
          x2: x2,
          y2: y2,
          color: color,
          width: line_width
        )

      many ->
        segments =
          Enum.flat_map(many, fn {x1, y1, x2, y2} ->
            [{:move_to, x1, y1}, {:line_to, x2, y2}]
          end)

        Page.path(page, segments,
          fill: false,
          stroke: true,
          stroke_color: color,
          line_width: line_width
        )
    end
  end

  defp merge_horizontal_segments(h_map) when map_size(h_map) == 0, do: []

  defp merge_horizontal_segments(h_map) do
    h_map
    |> Map.to_list()
    |> Enum.sort_by(&elem(&1, 0))
    |> Enum.flat_map(fn {y, intervals} ->
      intervals
      |> Enum.sort()
      |> merge_intervals()
      |> Enum.map(fn {x1, x2} -> {x1, y, x2, y} end)
    end)
  end

  defp merge_vertical_segments(v_map) when map_size(v_map) == 0, do: []

  defp merge_vertical_segments(v_map) do
    v_map
    |> Map.to_list()
    |> Enum.sort_by(&elem(&1, 0))
    |> Enum.flat_map(fn {x, intervals} ->
      intervals
      |> Enum.sort()
      |> merge_intervals()
      |> Enum.map(fn {y1, y2} -> {x, y1, x, y2} end)
    end)
  end

  defp merge_intervals([]), do: []

  defp merge_intervals([{start, stop} | rest]), do: merge_intervals(rest, start, stop, [])

  defp merge_intervals([], start, stop, acc), do: Enum.reverse([{start, stop} | acc])

  defp merge_intervals([{next_start, next_stop} | rest], start, stop, acc)
       when next_start <= stop + 1.0e-6 do
    merge_intervals(rest, start, max(stop, next_stop), acc)
  end

  defp merge_intervals([{next_start, next_stop} | rest], start, stop, acc) do
    merge_intervals(rest, next_start, next_stop, [{start, stop} | acc])
  end

  defp build_table_cell_text_op(
         cell,
         {cell_x, row_y, cell_width, cell_height},
         row_style,
         layout
       ) do
    {cell_text, prewrapped_lines, line_count} =
      case cell.lines do
        [single] = lines -> {single, lines, 1}
        [] -> {"", [""], 1}
        many -> {Enum.join(many, "\n"), many, length(many)}
      end

    text_height = line_count * row_style.line_height
    text_y = table_cell_text_y(cell, row_y, cell_height, text_height, row_style, layout)

    options = [
      x: cell_x + layout.padding_x,
      y: text_y,
      width: max(cell_width - layout.padding_x * 2, 1),
      height: max(cell_height - layout.padding_y * 2, row_style.line_height),
      size: row_style.size,
      line_height: row_style.line_height,
      color: cell.color || row_style.color,
      align: cell.align || layout.default_align,
      prewrapped_lines: prewrapped_lines
    ]

    options = if row_style.font, do: [{:font, row_style.font} | options], else: options
    options = if cell.weight, do: [{:weight, cell.weight} | options], else: options
    {:text_box, cell_text, options}
  end

  defp table_cell_text_y(cell, row_y, cell_height, text_height, row_style, layout) do
    valign = cell.valign || layout.default_valign
    top_offset = table_cell_top_offset(cell_height, text_height, layout.padding_y, valign)

    if layout.origin == :top_left,
      do: row_y + top_offset + row_style.size,
      else: row_y + cell_height - top_offset - row_style.size
  end

  defp table_cell_top_offset(cell_height, text_height, padding, :middle),
    do: max((cell_height - text_height) / 2, padding)

  defp table_cell_top_offset(cell_height, text_height, padding, :bottom),
    do: max(cell_height - text_height - padding, padding)

  defp table_cell_top_offset(_cell_height, _text_height, padding, _valign), do: padding
end
