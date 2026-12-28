defmodule PaperForge.Layout.Engine.Tables do
  @moduledoc false

  alias PaperForge.FontRegistry
  alias PaperForge.Layout.Block
  alias PaperForge.Layout.Engine.Flow
  alias PaperForge.Page
  alias PaperForge.PerformanceCache
  alias PaperForge.TableError
  alias PaperForge.TextWrapper

  def place_table(block, state) do
    state = Flow.maybe_page_break_before(block, state)
    repeat_header = Keyword.get(block.options, :repeat_header, true)
    space_after = Keyword.get(block.options, :space_after, 14)
    measure_ctx = table_measure_context(block, state)
    {header, _header_spans} = measure_table_row(block.content.columns, measure_ctx, true, %{})

    {rows, _active_spans} =
      Enum.map_reduce(block.content.rows, %{}, fn row, spans ->
        measure_table_row(row, measure_ctx, false, spans)
      end)

    place_table_rows(rows, header, {repeat_header, space_after}, block, state, 1, true)
    |> then(&Flow.maybe_page_break_after(block, &1))
  end

  def table_line_height(block, header? \\ false)

  def table_line_height(block, true) do
    Keyword.get(
      block.options,
      :header_line_height,
      if(Keyword.has_key?(block.options, :header_size),
        do: table_size(block, true) * 1.3,
        else: Keyword.get(block.options, :cell_line_height, table_size(block, true) * 1.3)
      )
    )
  end

  def table_line_height(block, false),
    do: Keyword.get(block.options, :cell_line_height, table_size(block, false) * 1.3)

  def table_padding_x(block),
    do: Keyword.get(block.options, :padding_x, Keyword.get(block.options, :padding, 6))

  def table_padding_y(block),
    do: Keyword.get(block.options, :padding_y, Keyword.get(block.options, :padding, 6))

  # Header paint follows the row that is actually the header. Repeat is a
  # separate choice: a later page that omitted the header must not restyle
  # its first body row just because header typography was configured.
  # Without those options, the legacy flag remains `repeat_header`.
  def table_fragment_header?(block, rows) do
    repeat? = Keyword.get(block.options, :repeat_header, true)

    if table_header_style?(block) do
      match?([%{header?: true} | _], rows)
    else
      repeat?
    end
  end

  defp place_table_rows([], _header, _table_opts, _block, state, _part, _first),
    do: state

  defp place_table_rows(
         rows,
         header,
         {repeat_header, _space_after} = table_opts,
         block,
         state,
         part,
         first?
       ) do
    include_header? = repeat_header or first?
    header_height = if include_header?, do: header.height, else: 0
    available = Flow.available_height(state)
    full_height = Page.content_height(state.page) - header_height
    first_row = hd(rows)
    first_group_height = first_row_group_height(first_row, rows)

    if Flow.current_page_has_content?(state) and first_group_height > available - header_height and
         first_group_height <= full_height do
      place_table_rows(
        rows,
        header,
        table_opts,
        block,
        Flow.next_page(state),
        part,
        first?
      )
    else
      do_place_table_rows(
        rows,
        header,
        table_opts,
        block,
        state,
        part,
        first?,
        header_height
      )
    end
  end

  defp first_row_group_height(%{span_rows: span_rows, height: height}, _rows)
       when span_rows <= 1,
       do: height

  defp first_row_group_height(first_row, rows) do
    rows
    |> Enum.take(max(Map.get(first_row, :span_rows, 1), 1))
    |> Enum.reduce(0, fn row, acc -> acc + row.height end)
  end

  defp do_place_table_rows(
         rows,
         header,
         {repeat_header, space_after} = table_opts,
         block,
         state,
         part,
         first?,
         header_height
       ) do
    include_header? = repeat_header or first?

    state =
      if header_height >= Flow.available_height(state) and Flow.current_page_has_content?(state),
        do: Flow.next_page(state),
        else: state

    {placed, placed_height, remaining} =
      take_table_rows(rows, Flow.available_height(state) - header_height)

    {placed, placed_height, remaining, state} =
      if placed == [] do
        {oversized, rest_rows, next_state} =
          place_oversized_table_row(rows, header_height, block, state)

        oversized_height = Enum.reduce(oversized, 0, fn row, acc -> acc + row.height end)
        {oversized, oversized_height, rest_rows, next_state}
      else
        {placed, placed_height, remaining, state}
      end

    {fragment_rows, content_height} =
      if include_header?,
        do: {[header | placed], header_height + placed_height},
        else: {placed, placed_height}

    final? = remaining == []
    trailing_space = if final?, do: space_after, else: 0

    state =
      Flow.add_fragment(state, %{
        id: "#{block.id}-part-#{part}",
        type: :table,
        block: block,
        y: state.cursor_y,
        height: content_height + trailing_space,
        rows: fragment_rows
      })

    if final?,
      do: state,
      else:
        place_table_rows(
          remaining,
          header,
          table_opts,
          block,
          Flow.next_page(state),
          part + 1,
          false
        )
  end

  defp take_table_rows(rows, available) do
    take_table_row_groups(rows, available, 0, [])
  end

  defp take_table_row_groups([], _available, taken_height, taken),
    do: {Enum.reverse(taken), taken_height, []}

  defp take_table_row_groups(
         [%{span_rows: span_rows} = row | rest] = rows,
         available,
         taken_height,
         taken
       )
       when span_rows <= 1 do
    if row.height <= available do
      take_table_row_groups(rest, available - row.height, taken_height + row.height, [row | taken])
    else
      {Enum.reverse(taken), taken_height, rows}
    end
  end

  defp take_table_row_groups([row | _rest] = rows, available, taken_height, taken) do
    group_size = max(Map.get(row, :span_rows, 1), 1)
    group = Enum.take(rows, group_size)
    group_height = Enum.reduce(group, 0, fn item, acc -> acc + item.height end)

    if length(group) == group_size and group_height <= available do
      take_table_row_groups(
        Enum.drop(rows, group_size),
        available - group_height,
        taken_height + group_height,
        Enum.reverse(group, taken)
      )
    else
      {Enum.reverse(taken), taken_height, rows}
    end
  end

  defp place_oversized_table_row([row | rest], header_height, block, state) do
    policy = Keyword.get(block.options, :row_split, :keep)
    full_height = Page.content_height(state.page) - header_height
    span_rows = max(Map.get(row, :span_rows, 1), 1)

    cond do
      span_rows > 1 ->
        group = Enum.take([row | rest], span_rows)
        group_height = Enum.sum(Enum.map(group, & &1.height))

        if length(group) == span_rows and group_height <= full_height do
          {group, Enum.drop([row | rest], span_rows), state}
        else
          raise TableError, reason: :row_too_large, block_id: block.id, row: row.index
        end

      row.height <= full_height ->
        {[row], rest, state}

      policy == :split ->
        line_height = table_line_height(block)
        padding = table_padding_y(block)

        minimum_height = header_height + padding * 2 + line_height

        if minimum_height > Page.content_height(state.page) do
          raise TableError, reason: :row_too_large, block_id: block.id, row: row.index
        end

        state = Flow.fit_on_page(block, minimum_height, state)

        capacity =
          floor((Flow.available_height(state) - header_height - padding * 2) / line_height)

        {visible, continuation} = split_table_row(row, capacity, block)
        remaining = if continuation, do: [continuation | rest], else: rest
        {[visible], remaining, state}

      true ->
        raise TableError, reason: :row_too_large, block_id: block.id, row: row.index
    end
  end

  defp split_table_row(row, line_capacity, block) do
    {visible_cells, remaining_cells} =
      row.cells
      |> Enum.map(fn cell ->
        {visible, remaining} = Enum.split(cell.lines, line_capacity)
        {%{cell | lines: visible}, %{cell | lines: remaining}}
      end)
      |> Enum.unzip()

    visible = %{
      row
      | cells: visible_cells,
        height: table_row_height(visible_cells, block, row.header?)
    }

    continuation =
      unless Enum.all?(remaining_cells, &(&1.lines == [])),
        do: %{
          row
          | cells: remaining_cells,
            height: table_row_height(remaining_cells, block, row.header?)
        }

    {visible, continuation}
  end

  defp table_measure_context(block, state) do
    widths = table_column_widths(block, state)
    widths_tuple = List.to_tuple(widths)
    padding_x = table_padding_x(block)
    padding_y = table_padding_y(block)
    padding_x_twice = padding_x * 2
    padding_y_twice = padding_y * 2
    content_widths_tuple = widths |> Enum.map(&max(&1 - padding_x_twice, 1)) |> List.to_tuple()
    default_font = state.document.default_font
    font_registry = state.document.font_registry
    header_font_key = table_font(block, true, default_font)
    body_font_key = table_font(block, false, default_font)
    hyphenate? = Keyword.get(block.options, :hyphenate, false)
    header_line_height = table_line_height(block, true)
    body_line_height = table_line_height(block, false)

    header_wrap =
      table_base_text_options(
        header_font_key,
        table_size(block, true),
        hyphenate?,
        font_registry
      )
      |> TextWrapper.prepare()

    body_wrap =
      table_base_text_options(
        body_font_key,
        table_size(block, false),
        hyphenate?,
        font_registry
      )
      |> TextWrapper.prepare()

    %{
      widths: widths,
      widths_tuple: widths_tuple,
      content_widths_tuple: content_widths_tuple,
      column_count: tuple_size(widths_tuple),
      padding_x: padding_x,
      padding_y: padding_y,
      padding_x_twice: padding_x_twice,
      padding_y_twice: padding_y_twice,
      minimum_row_height: Keyword.get(block.options, :row_height, 24),
      header_line_height: header_line_height,
      body_line_height: body_line_height,
      header_single_line_height: (header_line_height + padding_y_twice) / 1,
      body_single_line_height: (body_line_height + padding_y_twice) / 1,
      header_wrap: header_wrap,
      body_wrap: body_wrap
    }
  end

  defp table_base_text_options(font_key, size, hyphenate?, font_registry) do
    base = [font: font_key, size: size, hyphenate: hyphenate?]

    case FontRegistry.fetch(font_registry, font_key) do
      {:ok, font} -> [{:font_instance, font} | base]
      :error -> base
    end
  end

  defp measure_table_row(cells, ctx, header?, active_spans) do
    row_cfg =
      if header? do
        {ctx.header_line_height, ctx.header_single_line_height, ctx.header_wrap}
      else
        {ctx.body_line_height, ctx.body_single_line_height, ctx.body_wrap}
      end

    no_active_spans? = map_size(active_spans) == 0

    {measured_rev, cell_count, new_spans, max_height, max_rowspan, plain?} =
      measure_table_cells(
        cells,
        0,
        ctx,
        row_cfg,
        active_spans,
        no_active_spans?,
        {[], 0, %{}, ctx.minimum_row_height, 1, no_active_spans?}
      )

    next_spans = advance_active_spans(active_spans, new_spans)

    {
      %{
        cells: Enum.reverse(measured_rev),
        cell_count: cell_count,
        height: max_height,
        span_rows: max_rowspan,
        header?: header?,
        plain?: plain?,
        index: if(header?, do: 0, else: :body)
      },
      next_spans
    }
  end

  defp measure_table_cells([], _column, _ctx, _row_cfg, _active_spans, _no_spans?, acc), do: acc

  defp measure_table_cells(
         [raw_cell | rest],
         column,
         ctx,
         {line_height, single_height, wrap_ctx} = row_cfg,
         active_spans,
         true,
         {measured, count, spans, row_height, row_span, plain?}
       )
       when not is_map(raw_cell) and column < ctx.column_count do
    lines =
      TextWrapper.wrap_prepared(
        table_cell_text(raw_cell),
        elem(ctx.content_widths_tuple, column),
        wrap_ctx
      )

    cell_height =
      case lines do
        [_] -> single_height
        _ -> (length(lines) * line_height + ctx.padding_y_twice) / 1
      end

    measured_cell = %{
      content: raw_cell,
      colspan: 1,
      rowspan: 1,
      align: nil,
      valign: nil,
      borders: nil,
      border_color: nil,
      fill_color: nil,
      color: nil,
      weight: nil,
      lines: lines,
      column: column
    }

    measure_table_cells(
      rest,
      column + 1,
      ctx,
      row_cfg,
      active_spans,
      true,
      {[measured_cell | measured], count + 1, spans, max(row_height, cell_height), row_span,
       plain?}
    )
  end

  defp measure_table_cells(
         [raw_cell | rest],
         column,
         ctx,
         {line_height, _single_height, wrap_ctx} = row_cfg,
         active_spans,
         no_spans?,
         {measured, count, spans, row_height, row_span, _plain?}
       ) do
    cell = normalize_table_cell(raw_cell)
    column = if no_spans?, do: column, else: next_available_column(column, active_spans)
    colspan = min(cell.colspan, max(ctx.column_count - column, 1))
    width = table_span_width(ctx.widths, ctx.widths_tuple, ctx.column_count, column, colspan)

    lines =
      TextWrapper.wrap_prepared(
        table_cell_text(cell.content),
        max(width - ctx.padding_x_twice, 1),
        wrap_ctx
      )

    measured_cell = %{cell | lines: lines, column: column, colspan: colspan}
    cell_height = (length(lines) * line_height + ctx.padding_y_twice) / cell.rowspan

    spans =
      if cell.rowspan > 1,
        do: extend_row_spans(spans, column, colspan, cell.rowspan),
        else: spans

    measure_table_cells(
      rest,
      column + colspan,
      ctx,
      row_cfg,
      active_spans,
      no_spans?,
      {[measured_cell | measured], count + 1, spans, max(row_height, cell_height),
       max(row_span, cell.rowspan), false}
    )
  end

  defp table_span_width(_widths, widths_tuple, column_count, column, 1)
       when column < column_count do
    elem(widths_tuple, column)
  end

  defp table_span_width(widths, _widths_tuple, _column_count, column, colspan) do
    widths |> Enum.slice(column, colspan) |> Enum.sum()
  end

  defp advance_active_spans(active_spans, new_spans)
       when map_size(active_spans) == 0 and map_size(new_spans) == 0,
       do: %{}

  defp advance_active_spans(active_spans, new_spans) do
    active_spans
    |> Enum.flat_map(fn
      {column, remaining} when remaining > 1 -> [{column, remaining - 1}]
      _entry -> []
    end)
    |> Map.new()
    |> Map.merge(new_spans)
  end

  defp table_row_height(cells, block, header?) do
    padding_y = table_padding_y(block)
    minimum = Keyword.get(block.options, :row_height, 24)
    line_height = table_line_height(block, header?)

    Enum.reduce(cells, minimum, fn cell, acc ->
      max(acc, (length(cell.lines) * line_height + padding_y * 2) / cell.rowspan)
    end)
  end

  defp normalize_table_cell(%{content: _content} = cell) do
    %{
      content: cell.content,
      colspan: Map.get(cell, :colspan, 1),
      rowspan: Map.get(cell, :rowspan, 1),
      align: Map.get(cell, :align),
      valign: Map.get(cell, :valign),
      borders: Map.get(cell, :borders),
      border_color: Map.get(cell, :border_color),
      fill_color: Map.get(cell, :fill_color),
      color: Map.get(cell, :color),
      weight: Map.get(cell, :weight),
      lines: [],
      column: 0
    }
  end

  defp normalize_table_cell(content) do
    %{
      content: content,
      colspan: 1,
      rowspan: 1,
      align: nil,
      valign: nil,
      borders: nil,
      border_color: nil,
      fill_color: nil,
      color: nil,
      weight: nil,
      lines: [],
      column: 0
    }
  end

  defp table_cell_text(content) when is_binary(content), do: content
  defp table_cell_text(content) when is_integer(content), do: Integer.to_string(content)
  defp table_cell_text(%Block{content: content}), do: table_cell_text(content)

  defp table_cell_text(blocks) when is_list(blocks) do
    blocks
    |> Enum.map(&table_cell_text/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.join("\n")
  end

  defp table_cell_text(%{text: text}) when is_binary(text), do: text
  defp table_cell_text(nil), do: ""
  defp table_cell_text(content), do: to_string(content)

  defp next_available_column(column, spans) do
    if Map.has_key?(spans, column),
      do: next_available_column(column + 1, spans),
      else: column
  end

  defp table_font(block, true, default),
    do: Keyword.get(block.options, :header_font, Keyword.get(block.options, :font, default))

  defp table_font(block, false, default), do: Keyword.get(block.options, :font, default)

  defp table_size(block, true),
    do: Keyword.get(block.options, :header_size, Keyword.get(block.options, :size, 9))

  defp table_size(block, false), do: Keyword.get(block.options, :size, 9)

  defp table_header_style?(block) do
    Enum.any?(
      [:header_font, :header_size, :header_line_height],
      &Keyword.has_key?(block.options, &1)
    )
  end

  defp table_column_widths(block, state) do
    count = max(length(block.content.columns), 1)
    width = Flow.fragment_width(%{block: block}, state.page)

    case Keyword.fetch(block.options, :column_widths) do
      {:ok, widths} ->
        widths

      :error ->
        PerformanceCache.fetch(
          :table_column_widths,
          {block.id, width, count},
          fn -> List.duplicate(width / count, count) end,
          256
        )
    end
  end

  defp extend_row_spans(spans, _column, _colspan, rowspan) when rowspan <= 1, do: spans

  defp extend_row_spans(spans, column, colspan, rowspan) do
    Enum.reduce(column..(column + colspan - 1), spans, fn index, acc ->
      Map.put(acc, index, rowspan - 1)
    end)
  end
end
