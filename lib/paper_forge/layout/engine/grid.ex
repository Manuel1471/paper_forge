defmodule PaperForge.Layout.Engine.Grid do
  @moduledoc false

  alias PaperForge.Layout.Block
  alias PaperForge.Layout.Engine.Flow
  alias PaperForge.Page
  alias PaperForge.TextWrapper

  def block_height(
        %Block{type: :grid, content: %{columns: columns, cells: cells}} = block,
        _state
      ) do
    rows = ceil(length(cells) / columns)

    rows * Keyword.get(block.options, :cell_height, 74) +
      max(rows - 1, 0) * Keyword.get(block.options, :gap, 12)
  end

  def block_height(
        %Block{type: :columns, content: %{count: count, paragraphs: paragraphs}} = block,
        state
      ) do
    gap = Keyword.get(block.options, :column_gap, Keyword.get(block.options, :gap, 18))

    width =
      (Flow.fragment_width(%{block: block}, state.page) -
         (count - 1) * gap) / count

    line_height = Flow.line_height(block)

    paragraphs
    |> Enum.map(fn paragraph ->
      TextWrapper.wrap(paragraph,
        width: width,
        font: Flow.metric_font_for_block(block, state.document),
        size: Keyword.get(block.options, :size, Flow.default_size(block))
      )
      |> length()
    end)
    |> Enum.chunk_every(max(ceil(length(paragraphs) / count), 1))
    |> Enum.map(&Enum.sum/1)
    |> Enum.max(fn -> 1 end)
    |> Kernel.*(line_height)
    |> Kernel.+(max(ceil(length(paragraphs) / count) - 1, 0) * 8)
  end

  def render_grid(page, block, y, document) do
    %{columns: columns, cells: cells} = block.content
    gap = Keyword.get(block.options, :gap, 12)
    width = Flow.resolved_block_width(block, page)
    cell_width = (width - (columns - 1) * gap) / columns
    cell_height = Keyword.get(block.options, :cell_height, 74)
    x = Keyword.get(block.options, :x, Page.content_left(page))

    cells
    |> Enum.with_index()
    |> Enum.reduce(page, fn {cell, index}, current ->
      column = rem(index, columns)
      row = div(index, columns)
      cell_x = x + column * (cell_width + gap)
      cell_y = y + row * (cell_height + gap)

      text = grid_cell_text(cell)

      current
      |> Page.rectangle(
        x: cell_x,
        y: cell_y,
        width: cell_width,
        height: cell_height,
        fill: true,
        fill_color: Keyword.get(block.options, :fill_color, PaperForge.Color.gray(0.97)),
        stroke: true,
        stroke_color: Keyword.get(block.options, :stroke_color, PaperForge.Color.gray(0.82))
      )
      |> Page.text_box(text,
        x: cell_x + 10,
        y: cell_y + 10 + Keyword.get(block.options, :size, 10),
        width: cell_width - 20,
        height: cell_height - 20,
        size: Keyword.get(block.options, :size, 10),
        line_height: Keyword.get(block.options, :line_height, 13),
        font: Keyword.get(block.options, :font, document.default_font),
        weight: Keyword.get(block.options, :weight, :regular),
        style: Keyword.get(block.options, :style, :normal),
        color: Keyword.get(block.options, :color, PaperForge.Color.black()),
        align: Keyword.get(block.options, :align, :left)
      )
    end)
  end

  def render_columns(page, block, y, document) do
    %{count: count, paragraphs: paragraphs} = block.content
    gap = Keyword.get(block.options, :column_gap, Keyword.get(block.options, :gap, 18))
    width = Flow.resolved_block_width(block, page)
    column_width = (width - (count - 1) * gap) / count
    per_column = max(ceil(length(paragraphs) / count), 1)
    x = Keyword.get(block.options, :x, Page.content_left(page))

    paragraphs
    |> Enum.chunk_every(per_column)
    |> Enum.with_index()
    |> Enum.reduce(page, fn {column, index}, current ->
      {current, _cursor} =
        Enum.reduce(column, {current, y}, fn paragraph, {column_page, cursor} ->
          lines =
            TextWrapper.wrap(paragraph,
              width: column_width,
              font: Flow.metric_font_for_block(block, document),
              size: Keyword.get(block.options, :size, Flow.default_size(block))
            )

          line_height = Flow.line_height(block)

          {Page.text_box(column_page, paragraph,
             x: x + index * (column_width + gap),
             y: cursor + Flow.text_size(block),
             width: column_width,
             height: length(lines) * line_height,
             font: Keyword.get(block.options, :font, document.default_font),
             size: Keyword.get(block.options, :size, Flow.default_size(block)),
             line_height: line_height,
             align: Keyword.get(block.options, :align, :left),
             color: Keyword.get(block.options, :color, PaperForge.Color.black()),
             weight: Keyword.get(block.options, :weight, :regular),
             style: Keyword.get(block.options, :style, :regular)
           ), cursor + length(lines) * line_height + 8}
        end)

      current
    end)
  end

  defp grid_cell_text(cell) when is_list(cell) do
    Enum.map_join(cell, "", fn
      %{text: text} -> text
      text -> to_string(text)
    end)
  end

  defp grid_cell_text(cell), do: to_string(cell)
end
