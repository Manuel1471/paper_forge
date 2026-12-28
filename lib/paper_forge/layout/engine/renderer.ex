defmodule PaperForge.Layout.Engine.Renderer do
  @moduledoc false

  alias PaperForge.Layout.Engine.Flow
  alias PaperForge.Layout.Engine.Grid
  alias PaperForge.Layout.Engine.TableRenderer
  alias PaperForge.Layout.Visual
  alias PaperForge.Page

  def render_placements(page, placements, context, document) do
    Enum.reduce(placements, page, fn placement, current_page ->
      render_placement(current_page, placement, context, document)
    end)
  end

  defp render_placement(page, %{type: :visual, plan: plan, x: x, y: y}, _context, document),
    do: Visual.render(page, plan, x, y, document)

  defp render_placement(
         page,
         %{type: :rich_text, block: block, y: y} = placement,
         _context,
         document
       ) do
    padding = Keyword.get(block.options, :padding, 0)
    decorated_height = length(placement.lines) * Flow.line_height(block) + padding * 2

    page
    |> render_text_background(block, placement, y, decorated_height)
    |> render_rich_text_lines(
      placement.lines,
      placement.x + padding,
      y + padding,
      max(placement.width - padding * 2, 1),
      block,
      document,
      if(Map.get(placement, :first_fragment?, true),
        do: Flow.resolve_text_indent(block.options),
        else: 0
      )
    )
    |> maybe_render_block_link(block, placement, y)
  end

  defp render_placement(page, %{type: type, block: block, y: y} = placement, _context, document)
       when type in [:paragraph, :heading] do
    lines = placement.lines
    opts = block.options

    {text, line_count} =
      case lines do
        [single] -> {single, 1}
        many -> {Enum.join(many, "\n"), length(many)}
      end

    level = Keyword.get(opts, :level, 1)
    default_weight = if(type == :heading and level <= 2, do: :bold, else: :regular)
    size = Keyword.get(opts, :size, Flow.default_size(block))
    line_h = Flow.line_height(block)

    destination =
      if type == :heading,
        do: Keyword.get(opts, :destination, block.id),
        else: Keyword.get(opts, :destination, false)

    page = maybe_render_text_destination(page, type, block, destination, y)

    padding = Keyword.get(opts, :padding, 0)
    decorated_height = line_count * line_h + padding * 2

    page = render_text_background(page, block, placement, y, decorated_height)

    indent =
      if Map.get(placement, :first_fragment?, true),
        do: Flow.resolve_text_indent(opts),
        else: 0

    geom =
      {placement.x + padding, y + padding + size, max(placement.width - padding * 2, 1), line_h}

    text_box_opts = [
      font: Keyword.get(opts, :font, document.default_font),
      size: size,
      line_height: line_h,
      align: Keyword.get(opts, :align, :left),
      color: Keyword.get(opts, :color, PaperForge.Color.black()),
      weight: Keyword.get(opts, :weight, default_weight),
      style: Keyword.get(opts, :style, :normal)
    ]

    word_spacing = Flow.resolve_word_spacing(opts)
    page = render_text_box_lines(page, text, lines, geom, text_box_opts, indent, word_spacing)
    maybe_render_block_link(page, block, placement, y)
  end

  defp render_placement(
         page,
         %{type: :footnote, block: block, y: y, lines: lines} = placement,
         _context,
         document
       ) do
    page =
      if placement.first? and Keyword.get(block.options, :show_separator, true) and
           Keyword.get(block.options, :separator_width, 0.5) > 0 do
        Page.line(page,
          x1: placement.x,
          y1: placement.separator_y + 3,
          x2:
            placement.x + min(placement.width, Keyword.get(block.options, :separator_length, 120)),
          y2: placement.separator_y + 3,
          width: Keyword.get(block.options, :separator_width, 0.5),
          color:
            Keyword.get(
              block.options,
              :separator_color,
              Keyword.get(block.options, :color, PaperForge.Color.gray(0.45))
            )
        )
      else
        page
      end

    Page.text_box(page, Enum.join(lines, "\n"),
      x: placement.x,
      y: y + Keyword.get(block.options, :size, 8),
      width: placement.width,
      height:
        length(lines) *
          Keyword.get(block.options, :line_height, Keyword.get(block.options, :size, 8) * 1.25),
      size: Keyword.get(block.options, :size, 8),
      font: Keyword.get(block.options, :font, document.default_font),
      line_height:
        Keyword.get(block.options, :line_height, Keyword.get(block.options, :size, 8) * 1.25),
      color: Keyword.get(block.options, :color, PaperForge.Color.gray(0.3))
    )
  end

  defp render_placement(
         page,
         %{type: :table, block: block, y: y, rows: measured_rows} = placement,
         _context,
         document
       ) do
    TableRenderer.render_table_placement(page, block, y, placement.width, measured_rows, document)
  end

  defp render_placement(
         page,
         %{type: :chart, block: block, y: y, image_height: height},
         _context,
         _document
       ) do
    x = Keyword.get(block.options, :x, Page.content_left(page))
    width = Flow.resolved_block_width(block, page)
    render_chart(page, block.content, x, y, width, height, block.options)
  end

  defp render_placement(page, placement, context, document),
    do: render_special_placement(page, placement, context, document)

  defp render_text_box_lines(
         page,
         _text,
         [first_line | rest_lines],
         geom,
         opts,
         indent,
         word_spacing
       )
       when indent > 0 do
    {box_x, box_y, box_width, line_h} = geom

    page =
      emit_engine_text_box(
        page,
        first_line,
        [first_line],
        {box_x + indent, box_y, max(box_width - indent, 1)},
        opts,
        word_spacing
      )

    if rest_lines == [] do
      page
    else
      emit_engine_text_box(
        page,
        Enum.join(rest_lines, "\n"),
        rest_lines,
        {box_x, box_y + line_h, box_width},
        opts,
        word_spacing
      )
    end
  end

  defp render_text_box_lines(
         page,
         text,
         lines,
         {box_x, box_y, box_width, _line_h},
         opts,
         _indent,
         word_spacing
       ) do
    emit_engine_text_box(page, text, lines, {box_x, box_y, box_width}, opts, word_spacing)
  end

  defp emit_engine_text_box(page, text, lines, {x, y, width}, opts, 0) do
    Page.text_box(page, text, [x: x, y: y, width: width, prewrapped_lines: lines] ++ opts)
  end

  defp emit_engine_text_box(page, _text, lines, {x, y, width}, opts, word_spacing) do
    Page.text_box(
      page,
      Enum.join(lines, "\n"),
      [x: x, y: y, width: width, white_space: :nowrap, word_spacing: word_spacing] ++ opts
    )
  end

  defp render_text_background(page, block, placement, y, height) do
    fill_color =
      Keyword.get(block.options, :fill_color, Keyword.get(block.options, :background_color))

    if not is_nil(fill_color) or Keyword.has_key?(block.options, :stroke_color) do
      Page.rectangle(page,
        x: placement.x,
        y: y,
        width: placement.width,
        height: height,
        fill: not is_nil(fill_color),
        stroke: Keyword.get(block.options, :line_width, 0) > 0,
        fill_color: fill_color || PaperForge.Color.white(),
        stroke_color: Keyword.get(block.options, :stroke_color, PaperForge.Color.gray(0.7)),
        line_width: Keyword.get(block.options, :line_width, 0.5)
      )
    else
      page
    end
  end

  defp maybe_render_block_link(page, block, placement, y) do
    case Keyword.get(block.options, :link_to) do
      nil ->
        page

      destination ->
        Page.link_to(page, destination,
          x: placement.x,
          y: y,
          width: placement.width,
          height: max(length(placement.lines) * Flow.line_height(block), Flow.line_height(block))
        )
    end
  end

  defp render_chart(page, series, x, y, width, height, options) do
    PaperForge.Chart.render(
      page,
      series,
      Keyword.merge(options, x: x, y: y, width: width, height: height)
    )
  end

  defp render_special_placement(
         page,
         %{type: :svg, block: block, y: y, image_height: height},
         _context,
         _document
       ) do
    PaperForge.SVG.render(page, block.content,
      x: Keyword.get(block.options, :x, Page.content_left(page)),
      y: y,
      width: Flow.resolved_block_width(block, page),
      height: height
    )
  end

  defp render_special_placement(
         page,
         %{type: :qr_code, block: block, y: y, image_height: height},
         _context,
         _document
       ) do
    size = height
    available = Page.content_width(page)
    if size > available, do: raise(ArgumentError, "QR size exceeds the available page width")

    offset =
      case Keyword.get(block.options, :align, :left) do
        :left -> 0
        :center -> (available - size) / 2
        :right -> available - size
        other -> raise ArgumentError, "invalid QR alignment: #{inspect(other)}"
      end

    options =
      block.options
      |> Keyword.put(:size, size)
      |> Keyword.put_new(:x, Page.content_left(page) + offset)
      |> Keyword.put(:y, y)

    Page.qr_code(page, block.content, options)
  end

  defp render_special_placement(
         page,
         %{type: :image, block: block, y: y, image_height: image_height},
         _context,
         _document
       ) do
    width =
      case Keyword.get(block.options, :width, :content) do
        :content -> Page.content_width(page)
        value -> value
      end

    x =
      case Keyword.get(block.options, :align, :left) do
        :center -> Page.content_left(page) + (Page.content_width(page) - width) / 2
        :right -> Page.content_left(page) + Page.content_width(page) - width
        _left -> Page.content_left(page)
      end

    image_options =
      block.options
      |> Keyword.take([:fit, :focal_point, :align, :valign, :origin])
      |> Keyword.merge(x: x, y: y, width: width, height: image_height)

    page =
      case Keyword.get(block.options, :destination) do
        nil -> page
        destination -> Page.destination(page, destination, y: y)
      end

    page
    |> Page.image(block.content, image_options)
    |> maybe_render_caption(block, y + image_height + 4, width, x)
  end

  defp render_special_placement(
         page,
         %{type: :barcode, block: block, y: y, image_height: height},
         _context,
         _document
       ) do
    elements = PaperForge.Barcode.interleaved_2_of_5(block.content)
    width = Flow.resolved_block_width(block, page)
    x = Keyword.get(block.options, :x, Page.content_left(page))
    unit = width / Enum.sum(Enum.map(elements, &elem(&1, 1)))

    {page, _} =
      Enum.reduce(elements, {page, x}, fn {bar?, units}, {current, cursor} ->
        element_width = units * unit

        current =
          if bar?,
            do:
              Page.rectangle(current,
                x: cursor,
                y: y,
                width: element_width,
                height: height - 14,
                fill: true,
                fill_color: Keyword.get(block.options, :color, PaperForge.Color.black()),
                stroke: false
              ),
            else: current

        {current, cursor + element_width}
      end)

    Page.text(page, block.content, x: x, y: y + height - 2, width: width, align: :center, size: 9)
  end

  defp render_special_placement(
         page,
         %{type: :separator, block: block, y: y},
         _context,
         _document
       ) do
    Page.line(page,
      x1: Page.content_left(page),
      y1: y + Keyword.get(block.options, :height, 12) / 2,
      x2: Page.content_left(page) + Page.content_width(page),
      y2: y + Keyword.get(block.options, :height, 12) / 2,
      width: Keyword.get(block.options, :line_width, 1)
    )
  end

  defp render_special_placement(page, %{type: :spacer}, _context, _document), do: page

  defp render_special_placement(
         page,
         %{type: :grid, block: block, y: y},
         _context,
         document
       ) do
    Grid.render_grid(page, block, y, document)
  end

  defp render_special_placement(page, %{type: :columns, block: block, y: y}, _context, document) do
    Grid.render_columns(page, block, y, document)
  end

  defp render_special_placement(
         page,
         %{type: :custom, block: block} = placement,
         context,
         _document
       ) do
    block.content.(
      page,
      %{
        context
        | block_x: placement.x,
          block_y: placement.y,
          block_width: placement.width,
          block_height: placement.height
      }
    )
  end

  defp maybe_bookmark(page, block, title, y) do
    if Keyword.get(block.options, :bookmark, true) do
      Page.bookmark(page, title, y: y)
    else
      page
    end
  end

  defp maybe_render_caption(page, block, y, width, x) do
    case Keyword.get(block.options, :caption) do
      nil ->
        page

      caption ->
        Page.text(page, caption,
          x: x,
          y: y,
          width: width,
          align: :center,
          size: Keyword.get(block.options, :caption_size, 9)
        )
    end
  end

  defp render_rich_text_lines(page, lines, x, y, width, block, document, indent) do
    lines
    |> Enum.with_index()
    |> Enum.reduce(page, fn {runs, line_index}, current ->
      {line_x, line_w} =
        if line_index == 0 and indent > 0,
          do: {x + indent, max(width - indent, 1)},
          else: {x, width}

      render_rich_text_line(
        current,
        runs,
        line_x,
        y + line_index * Flow.line_height(block),
        line_w,
        block,
        document
      )
    end)
  end

  defp render_rich_text_line(page, runs, x, y, width, block, document) do
    line_width = Flow.rich_line_width(runs, block, document)

    x =
      case Keyword.get(block.options, :align, :left) do
        :center -> x + max((width - line_width) / 2, 0)
        :right -> x + max(width - line_width, 0)
        _left -> x
      end

    Enum.reduce(runs, {page, x}, fn %{text: text, options: raw_options}, {current, cursor} ->
      options = Flow.normalize_run_options(raw_options)

      base_size =
        Keyword.get(options, :size, Keyword.get(block.options, :size, Flow.default_size(block)))

      size = Flow.effective_run_size(options, block)
      font = Keyword.get(options, :font, Keyword.get(block.options, :font, document.default_font))
      weight = Keyword.get(options, :weight, Keyword.get(block.options, :weight, :regular))
      style = Keyword.get(options, :style, Keyword.get(block.options, :style, :regular))
      metric_font = Flow.metric_font_for_run(text, options, block, document)
      next = cursor + PaperForge.TextMetrics.line_width(text, font: metric_font, size: size)

      color =
        Keyword.get(options, :color, Keyword.get(block.options, :color, PaperForge.Color.black()))

      baseline = rich_run_baseline(y + Flow.text_size(block), base_size, options)

      current =
        maybe_draw_run_background(
          current,
          options,
          cursor,
          next,
          y,
          Flow.line_height(block),
          size
        )

      current =
        Page.text(current, text,
          x: cursor,
          y: baseline,
          font: font,
          size: size,
          color: color,
          weight: weight,
          style: style
        )

      current =
        case Keyword.get(options, :link) || Keyword.get(options, :href) do
          nil ->
            current

          link ->
            Page.link(current, link,
              x: cursor,
              y: y,
              width: max(next - cursor, 1),
              height: Flow.line_height(block)
            )
        end

      current = decorate_run(current, options, cursor, next, baseline, size, color)

      {current, next}
    end)
    |> elem(0)
  end

  defp rich_run_baseline(base_y, base_size, options) do
    cond do
      Keyword.get(options, :superscript, false) -> base_y - base_size * 0.35
      Keyword.get(options, :subscript, false) -> base_y + base_size * 0.18
      true -> base_y
    end
  end

  defp maybe_draw_run_background(page, options, left, right, y, line_h, size) do
    case Keyword.get(options, :background) || Keyword.get(options, :background_color) do
      nil ->
        page

      bg_color ->
        Page.rectangle(page,
          x: left - 1,
          y: y + 1,
          width: max(right - left, 1) + 2,
          height: max(size * 1.2, line_h - 2),
          fill: true,
          fill_color: bg_color,
          stroke: false
        )
    end
  end

  defp decorate_run(page, options, left, right, baseline, size, color) do
    Enum.reduce(
      [{:underline, baseline + size * 0.12}, {:strikethrough, baseline - size * 0.3}],
      page,
      fn {key, y}, current ->
        if Keyword.get(options, key, false),
          do:
            Page.line(current,
              x1: left,
              x2: right,
              y1: y,
              y2: y,
              width: max(size / 16, 0.5),
              color: color
            ),
          else: current
      end
    )
  end

  defp maybe_render_text_destination(page, _type, _block, false, _y), do: page

  defp maybe_render_text_destination(page, :heading, block, destination, y) do
    page
    |> Page.destination(destination, y: y)
    |> maybe_bookmark(block, block.content, y)
  end

  defp maybe_render_text_destination(page, _type, _block, destination, y) do
    Page.destination(page, destination, y: y)
  end
end
