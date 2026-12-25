defmodule PaperForge.Layout.Visual do
  @moduledoc false
  alias PaperForge.{Color, Document, FontRegistry, Page, TextMetrics}
  alias PaperForge.Layout.{Block, Engine}

  @kinds [
    :box,
    :row,
    :column,
    :block_grid,
    :overlay,
    :shape,
    :icon,
    :badge,
    :button,
    :framed_image
  ]
  def kinds, do: @kinds

  @justify_modes [:start, :center, :end, :space_between, :space_around, :space_evenly]
  @border_styles [:solid, :dashed, :dotted]
  @gradient_steps 24

  def measure(%Block{content: kind} = block, available, document) when kind in @kinds do
    opts = defaults(kind, block.options)
    {pad_top, pad_right, pad_bottom, pad_left} = resolve_padding!(opts)
    pad_x = pad_left + pad_right
    pad_y = pad_top + pad_bottom
    gap = nonnegative!(Keyword.get(opts, :gap, 12), :gap)
    width = width!(kind, opts, block.children, available, document)
    inner = width - pad_x
    if inner <= 0, do: raise(ArgumentError, "visual padding consumes the available width")
    validate_style!(opts)
    children = inherit(kind, block.children, opts)
    {items, natural} = contents(kind, children, inner, gap, opts, document)
    min_height = Keyword.get(opts, :min_height, 0)
    height = Keyword.get(opts, :height, max(min_height, natural + pad_y))
    positive!(height, :height)

    if height + 0.001 < natural + pad_y,
      do: raise(ArgumentError, "visual height is smaller than its content")

    items = append_anchored_items(kind, items, children, {inner, height - pad_y}, opts, document)

    %{
      kind: kind,
      width: width,
      height: height,
      padding: pad_left,
      padding_sides: {pad_top, pad_right, pad_bottom, pad_left},
      items: items,
      options: opts
    }
  end

  defp defaults(kind, opts) when kind in [:badge, :button] do
    Keyword.merge(
      [
        padding: 8,
        border_radius: 8,
        size: 10,
        background_color: Color.rgb(0.91, 0.95, 0.96),
        color: Color.rgb(0.08, 0.24, 0.28)
      ],
      opts
    )
  end

  defp defaults(:box, opts), do: Keyword.put_new(opts, :padding, 14)
  defp defaults(_, opts), do: opts

  defp width!(kind, opts, children, available, document) do
    default = default_visual_width(kind, opts, children, available, document)

    width =
      case Keyword.get(opts, :width, default) do
        :intrinsic -> intrinsic_box_width(opts, children, available, document)
        other -> resolve_width_option(other, available)
      end

    if width > available + 0.001, do: raise(ArgumentError, "visual width exceeds available width")
    width
  end

  defp default_visual_width(:icon, opts, _children, _available, _document),
    do: Keyword.get(opts, :size, 24)

  defp default_visual_width(kind, opts, children, available, document)
       when kind in [:badge, :button],
       do: intrinsic_box_width(opts, children, available, document)

  defp default_visual_width(_kind, _opts, _children, available, _document), do: available

  defp intrinsic_box_width(opts, children, available, document) do
    {_pt, pad_r, _pb, pad_l} = resolve_padding!(opts)
    content_w = children_intrinsic_width(children, opts, document)
    min(available, max(1.0, content_w + pad_l + pad_r + 2 + icon_width(opts)))
  end

  defp children_intrinsic_width([], _opts, _document), do: 0.0

  defp children_intrinsic_width(children, opts, document) do
    children
    |> Enum.map(&child_intrinsic_width(&1, opts, document))
    |> Enum.max(fn -> 0.0 end)
  end

  defp child_intrinsic_width(%Block{type: :rich_text, content: runs} = child, opts, document)
       when is_list(runs) do
    base_opts = Keyword.merge(opts, child.options)

    Enum.reduce(runs, 0.0, fn
      {text, run_opts}, acc when is_binary(text) ->
        merged = Keyword.merge(base_opts, run_opts)
        acc + measure_text_width(text, merged, document)

      text, acc when is_binary(text) ->
        acc + measure_text_width(text, base_opts, document)

      _, acc ->
        acc
    end)
  end

  defp child_intrinsic_width(%Block{type: type, content: text} = child, opts, document)
       when type in [:paragraph, :heading] and is_binary(text) do
    default_size = if type == :heading, do: 14, else: 11
    merged = opts |> Keyword.put_new(:size, default_size) |> Keyword.merge(child.options)
    measure_text_width(text, merged, document)
  end

  defp child_intrinsic_width(%Block{content: text}, opts, document) when is_binary(text) do
    measure_text_width(text, opts, document)
  end

  defp child_intrinsic_width(_child, _opts, _document), do: 0.0

  defp measure_text_width(text, opts, document) do
    TextMetrics.width(text,
      font: metric_font(document, opts, text),
      size: Keyword.get(opts, :size, 11)
    )
  end

  defp resolve_width_option(:content, available), do: available

  defp resolve_width_option({:percent, pct}, available) when is_number(pct) and pct > 0,
    do: min(available, available * pct / 100.0)

  defp resolve_width_option({:calc, pct, offset}, available)
       when is_number(pct) and is_number(offset),
       do: max(1.0, min(available, available * pct / 100.0 + offset))

  defp resolve_width_option(value, _available), do: positive!(value, :width)

  defp metric_font(document, opts, text) do
    key = Document.resolve_text_font_key(document, opts, text)

    case FontRegistry.fetch(document.font_registry, key) do
      {:ok, font} -> font
      :error -> key
    end
  end

  defp contents(kind, children, width, gap, opts, doc)
       when kind in [:box, :column, :badge, :button] do
    if kind in [:badge, :button] and Keyword.has_key?(opts, :icon) do
      inline_icon(children, width, opts, doc)
    else
      flow_children =
        if kind in [:box, :column],
          do: Enum.reject(children, &anchored_child?/1),
          else: children

      flow_children = Enum.intersperse(flow_children, Block.new(:spacer, gap))
      {placements, height} = Engine.measure_fragment(flow_children, width, doc)
      {[%{x: 0, y: 0, width: width, height: height, placements: placements}], height}
    end
  end

  defp contents(:row, children, width, gap, opts, doc) do
    if Keyword.get(opts, :flex_wrap, false) do
      contents_flex_wrap(children, width, gap, opts, doc)
    else
      contents_grid(:row, children, width, gap, opts, doc)
    end
  end

  defp contents(:block_grid, children, width, gap, opts, doc) do
    contents_grid(:block_grid, children, width, gap, opts, doc)
  end

  defp contents(:overlay, children, width, _gap, _opts, doc) do
    items =
      Enum.map(children, fn child ->
        x = nonnegative!(Keyword.get(child.options, :offset_x, 0), :offset_x)
        y = nonnegative!(Keyword.get(child.options, :offset_y, 0), :offset_y)
        if x >= width, do: raise(ArgumentError, "overlay offset exceeds width")
        {placements, h} = Engine.measure_fragment([child], width - x, doc)
        %{x: x, y: y, width: width - x, height: h, placements: placements}
      end)

    {items, items |> Enum.map(&(&1.y + &1.height)) |> Enum.max(fn -> 0 end)}
  end

  defp contents(kind, children, width, _gap, opts, _doc)
       when kind in [:shape, :icon, :framed_image] do
    height = Keyword.get(opts, :height, if(kind == :icon, do: width, else: 100))
    positive!(height, :height)
    caption = Keyword.get(opts, :caption)
    # Captions are ordinary measured children appended by the declarative compiler.
    if caption && kind == :framed_image,
      do: raise(ArgumentError, "use a column with a caption paragraph around framed_image")

    {children, height}
  end

  defp contents_grid(kind, children, width, gap, opts, doc) do
    count = if kind == :row, do: max(length(children), 1), else: Keyword.get(opts, :columns, 2)

    unless is_integer(count) and count > 0 and count <= 64,
      do: raise(ArgumentError, "columns must be an integer from 1 to 64")

    widths = resolve_column_widths!(opts, width, gap, count)
    justify = if kind == :row, do: Keyword.get(opts, :justify, :start), else: :start
    {start_x, step_gap} = row_x_and_gap(justify, width, widths, gap, count)
    alignment = Keyword.get(opts, :valign, :top)

    grid_rows =
      if kind == :block_grid and Enum.any?(children, &has_grid_col_span?/1) do
        pack_spanned_grid_rows(children, count, widths, start_x, step_gap)
      else
        pack_uniform_grid_rows(children, count, widths, start_x, step_gap)
      end

    {rows, height} =
      Enum.map_reduce(grid_rows, 0, fn row, y ->
        cells =
          Enum.map(row, fn {child, x, w} ->
            {placements, h} = Engine.measure_fragment([child], w, doc)
            %{x: x, y: y, width: w, height: h, placements: placements}
          end)

        row_height = cells |> Enum.map(& &1.height) |> Enum.max(fn -> 0 end)
        aligned = Enum.map(cells, &align_cell(&1, alignment, y, row_height))
        {aligned, y + row_height + gap}
      end)

    {List.flatten(rows), max(height - gap, 0)}
  end

  defp has_grid_col_span?(child) do
    case Keyword.get(child.options, :grid_col_span, 1) do
      span when is_integer(span) and span > 1 -> true
      _ -> false
    end
  end

  defp pack_uniform_grid_rows(children, count, widths, start_x, step_gap) do
    children
    |> Enum.chunk_every(count)
    |> Enum.map(fn row ->
      {items, _x} =
        Enum.zip(row, widths)
        |> Enum.map_reduce(start_x, fn {child, w}, x ->
          {{child, x, w}, x + w + step_gap}
        end)

      items
    end)
  end

  defp pack_spanned_grid_rows(children, count, widths, start_x, step_gap) do
    {col_xs, _} = Enum.map_reduce(widths, start_x, fn w, x -> {x, x + w + step_gap} end)
    grid = %{count: count, widths: widths, col_x: List.to_tuple(col_xs), step_gap: step_gap}

    {rows_rev, current_rev, _col} =
      Enum.reduce(children, {[], [], 0}, &place_spanned_child(&1, &2, grid))

    rows_rev
    |> finalize_spanned_rows(current_rev)
    |> Enum.reverse()
  end

  defp place_spanned_child(child, {rows, current, col}, grid) do
    span = normalize_grid_col_span(Keyword.get(child.options, :grid_col_span, 1), grid.count)

    if col > 0 and col + span > grid.count do
      item = build_spanned_item(child, 0, span, grid)
      append_spanned_item([Enum.reverse(current) | rows], [], item, span, grid.count)
    else
      item = build_spanned_item(child, col, span, grid)
      append_spanned_item(rows, current, item, col + span, grid.count)
    end
  end

  defp append_spanned_item(rows, current, item, next_col, count) when next_col >= count do
    {[Enum.reverse([item | current]) | rows], [], 0}
  end

  defp append_spanned_item(rows, current, item, next_col, _count) do
    {rows, [item | current], next_col}
  end

  defp finalize_spanned_rows(rows_rev, []), do: rows_rev
  defp finalize_spanned_rows(rows_rev, pending), do: [Enum.reverse(pending) | rows_rev]

  defp build_spanned_item(child, col_start, span, grid) do
    x = elem(grid.col_x, col_start)
    w = (grid.widths |> Enum.slice(col_start, span) |> Enum.sum()) + (span - 1) * grid.step_gap
    {child, x, w}
  end

  defp normalize_grid_col_span(span, count) when is_integer(span) and span > 0,
    do: min(span, count)

  defp normalize_grid_col_span(_span, _count), do: 1

  defp icon_width(opts) do
    if Keyword.has_key?(opts, :icon),
      do:
        positive!(Keyword.get(opts, :icon_size, 14), :icon_size) +
          nonnegative!(Keyword.get(opts, :icon_gap, 6), :icon_gap),
      else: 0
  end

  defp inline_icon(children, width, opts, doc) do
    size = positive!(Keyword.get(opts, :icon_size, 14), :icon_size)
    occupied = icon_width(opts)
    if width <= occupied, do: raise(ArgumentError, "button is too narrow for its icon")

    icon =
      Block.new(:visual, :icon,
        source: Keyword.fetch!(opts, :icon),
        width: size,
        height: size,
        color: Keyword.get(opts, :color, Color.black()),
        space_after: 0
      )

    {icon_placements, icon_height} = Engine.measure_fragment([icon], size, doc)
    {text_placements, text_height} = Engine.measure_fragment(children, width - occupied, doc)
    height = max(icon_height, text_height)

    {[
       %{
         x: 0,
         y: (height - icon_height) / 2,
         width: size,
         height: icon_height,
         placements: icon_placements
       },
       %{
         x: occupied,
         y: (height - text_height) / 2,
         width: width - occupied,
         height: text_height,
         placements: text_placements
       }
     ], height}
  end

  defp inherit(kind, children, opts) do
    defaults = Keyword.take(opts, [:font, :size, :color, :line_height])

    defaults =
      if kind in [:badge, :button],
        do: Keyword.merge([space_before: 0, space_after: 0], defaults),
        else: defaults

    Enum.map(children, fn block -> %{block | options: Keyword.merge(defaults, block.options)} end)
  end

  defp align_cell(cell, :stretch, y, row_height) do
    placements =
      case cell.placements do
        [%{block: %Block{type: :visual}, plan: %{height: h} = plan} = placement]
        when h < row_height ->
          [%{placement | plan: %{plan | height: row_height}, height: row_height}]

        other ->
          other
      end

    %{cell | y: y, height: row_height, placements: placements}
  end

  defp align_cell(cell, alignment, y, row_height) do
    %{cell | y: y + valign(alignment, row_height - cell.height)}
  end

  def render(page, plan, x, y, document) do
    opts = plan.options

    page =
      if plan.kind in [:shape, :framed_image],
        do: page,
        else: decoration(page, x, y, plan.width, plan.height, opts)

    page =
      case plan.kind do
        :shape ->
          shape(page, x, y, plan.width, plan.height, opts)

        :icon ->
          icon(page, x, y, plan.width, plan.height, opts)

        :framed_image ->
          framed_image(page, plan, x, y)

        _ ->
          {pad_top, _pad_right, _pad_bottom, pad_left} =
            Map.get(
              plan,
              :padding_sides,
              {plan.padding, plan.padding, plan.padding, plan.padding}
            )

          Enum.reduce(plan.items, page, fn item, current ->
            Engine.render_fragment(
              current,
              item.placements,
              x + pad_left + item.x,
              y + pad_top + item.y,
              item.width,
              document
            )
          end)
      end

    case Keyword.get(opts, :link) do
      nil -> page
      uri -> Page.link(page, uri, x: x, y: y, width: plan.width, height: plan.height)
    end
  end

  defp framed_image(page, plan, x, y) do
    opts = plan.options

    radius =
      if Keyword.get(opts, :shape) == :circle,
        do: min(plan.width, plan.height) / 2,
        else: Keyword.get(opts, :border_radius, 0)

    if Keyword.get(opts, :shape) == :circle and plan.width != plan.height,
      do: raise(ArgumentError, "circular image requires equal width and height")

    path = rounded_path(x, y, plan.width, plan.height, radius)
    source = Keyword.fetch!(opts, :source)

    page =
      Page.clip(page, path, fn clipped ->
        Page.image(clipped, source,
          x: x,
          y: y,
          width: plan.width,
          height: plan.height,
          fit: Keyword.get(opts, :fit, :cover),
          focal_point: Keyword.get(opts, :focal_point, {0.5, 0.5})
        )
      end)

    decoration(
      page,
      x,
      y,
      plan.width,
      plan.height,
      opts |> Keyword.delete(:background_color) |> Keyword.put(:border_radius, radius)
    )
  end

  @doc false
  def draw_box_chrome(page, x, y, width, height, opts),
    do: decoration(page, x, y, width, height, opts)

  defp decoration(page, x, y, width, height, opts) do
    if extended_decoration?(opts) do
      extended_decoration(page, x, y, width, height, opts)
    else
      color = Keyword.get(opts, :background_color)
      border = Keyword.get(opts, :border_width, 0)

      if color || border > 0 do
        Page.path(page, rounded_path(x, y, width, height, Keyword.get(opts, :border_radius, 0)),
          fill: not is_nil(color),
          fill_color: color || Color.white(),
          stroke: border > 0,
          stroke_color: Keyword.get(opts, :border_color, Color.gray(0.8)),
          line_width: border
        )
      else
        page
      end
    end
  end

  defp shape(page, x, y, w, h, opts) do
    kind = Keyword.get(opts, :shape, :rectangle)

    path =
      case kind do
        :rectangle ->
          rounded_path(x, y, w, h, Keyword.get(opts, :border_radius, 0))

        :circle ->
          diameter = min(w, h)
          ellipse_path(x + (w - diameter) / 2, y + (h - diameter) / 2, diameter, diameter)

        :ellipse ->
          ellipse_path(x, y, w, h)

        :line ->
          [{:move_to, x, y + h / 2}, {:line_to, x + w, y + h / 2}]

        :polygon ->
          polygon_path(Keyword.get(opts, :points, []), x, y, w, h)

        _ ->
          raise ArgumentError, "unsupported shape"
      end

    Page.path(page, path,
      fill: kind != :line,
      fill_color: Keyword.get(opts, :color, Color.rgb(0.05, 0.45, 0.48)),
      stroke: kind == :line or Keyword.get(opts, :border_width, 0) > 0,
      stroke_color: Keyword.get(opts, :border_color, Keyword.get(opts, :color, Color.black())),
      line_width:
        if(kind == :line,
          do: Keyword.get(opts, :line_width, 1),
          else: Keyword.get(opts, :border_width, 0)
        )
    )
  end

  defp polygon_path(points, x, y, w, h) when length(points) >= 3 do
    mapped =
      Enum.map(points, fn
        [px, py]
        when is_number(px) and is_number(py) and px >= 0 and px <= 1 and py >= 0 and py <= 1 ->
          {x + px * w, y + py * h}

        _ ->
          raise ArgumentError, "polygon points must be normalized [x,y] pairs between 0 and 1"
      end)

    [{first_x, first_y} | rest] = mapped

    [{:move_to, first_x, first_y}] ++
      Enum.map(rest, fn {px, py} -> {:line_to, px, py} end) ++ [:close]
  end

  defp polygon_path(_, _, _, _, _),
    do: raise(ArgumentError, "polygon requires at least three points")

  defp icon(page, x, y, w, h, opts) do
    source = Keyword.fetch!(opts, :source)

    svg =
      if String.starts_with?(String.trim_leading(source), "<"),
        do: source,
        else: icon_svg(source, Keyword.get(opts, :color, Color.rgb(0.05, 0.45, 0.48)))

    PaperForge.SVG.render(page, svg, x: x, y: y, width: w, height: h)
  end

  defp icon_svg(name, color) do
    path =
      case name do
        "check" ->
          "M4 12 L9 17 L20 6"

        "arrow_right" ->
          "M4 12 L20 12 M13 5 L20 12 L13 19"

        "mail" ->
          "M3 5 L21 5 L21 19 L3 19 Z M3 5 L12 13 L21 5"

        "star" ->
          "M12 2 L15 9 L22 9 L17 14 L19 22 L12 18 L5 22 L7 14 L2 9 L9 9 Z"

        "user" ->
          "M7 7 C7 0 17 0 17 7 C17 14 7 14 7 7 M3 22 C3 10 21 10 21 22"

        _ ->
          raise ArgumentError,
                "unknown icon #{inspect(name)}; provide SVG content for custom icons"
      end

    # Color is already a validated core color, not an interpolated SVG attribute.
    [r, g, b] =
      case color do
        %Color{space: :rgb, components: values} -> values
        %Color{space: :gray, components: [value]} -> [value, value, value]
      end

    "<svg viewBox=\"0 0 24 24\"><path d=\"#{path}\" fill=\"none\" stroke=\"rgb(#{round(r * 255)},#{round(g * 255)},#{round(b * 255)})\" stroke-width=\"1.8\"/></svg>"
  end

  def rounded_path(x, y, w, h, radius) do
    r = min(max(radius, 0), min(w, h) / 2)
    k = r * 0.5522847498

    [
      {:move_to, x + r, y},
      {:line_to, x + w - r, y},
      {:curve_to, x + w - r + k, y, x + w, y + r - k, x + w, y + r},
      {:line_to, x + w, y + h - r},
      {:curve_to, x + w, y + h - r + k, x + w - r + k, y + h, x + w - r, y + h},
      {:line_to, x + r, y + h},
      {:curve_to, x + r - k, y + h, x, y + h - r + k, x, y + h - r},
      {:line_to, x, y + r},
      {:curve_to, x, y + r - k, x + r - k, y, x + r, y},
      :close
    ]
  end

  defp ellipse_path(x, y, w, h) do
    k = 0.5522847498
    rx = w / 2
    ry = h / 2
    cx = x + rx
    cy = y + ry

    [
      {:move_to, cx + rx, cy},
      {:curve_to, cx + rx, cy + ry * k, cx + rx * k, cy + ry, cx, cy + ry},
      {:curve_to, cx - rx * k, cy + ry, cx - rx, cy + ry * k, cx - rx, cy},
      {:curve_to, cx - rx, cy - ry * k, cx - rx * k, cy - ry, cx, cy - ry},
      {:curve_to, cx + rx * k, cy - ry, cx + rx, cy - ry * k, cx + rx, cy},
      :close
    ]
  end

  defp validate_style!(opts) do
    case Keyword.get(opts, :link) do
      nil ->
        :ok

      uri when is_binary(uri) and byte_size(uri) > 0 ->
        unless URI.parse(uri).scheme in ["https", "http", "mailto", "tel"],
          do: raise(ArgumentError, "unsupported visual link scheme")

      _ ->
        raise ArgumentError, "visual link must be a nonempty URI"
    end

    for key <- [
          :border_width,
          :border_radius,
          :space_after,
          :space_before,
          :margin_top,
          :margin_bottom
        ],
        do: nonnegative!(Keyword.get(opts, key, 0), key)

    validate_alignments!(opts)
    validate_extended_style!(opts)
    validate_layout_flags!(opts)
  end

  defp validate_layout_flags!(opts) do
    unless is_boolean(Keyword.get(opts, :flex_wrap, false)),
      do: raise(ArgumentError, "flex_wrap must be a boolean")

    unless is_boolean(Keyword.get(opts, :breakable, false)),
      do: raise(ArgumentError, "breakable must be a boolean")

    if Keyword.has_key?(opts, :row_gap),
      do: nonnegative!(Keyword.get(opts, :row_gap), :row_gap)
  end

  defp validate_alignments!(opts) do
    unless Keyword.get(opts, :align, :left) in [:left, :center, :right],
      do: raise(ArgumentError, "invalid visual alignment")

    unless Keyword.get(opts, :valign, :top) in [:top, :middle, :bottom, :stretch],
      do: raise(ArgumentError, "invalid visual vertical alignment")

    unless Keyword.get(opts, :justify, :start) in @justify_modes,
      do: raise(ArgumentError, "invalid visual justify")
  end

  defp validate_extended_style!(opts) do
    unless Keyword.get(opts, :border_style, :solid) in @border_styles,
      do: raise(ArgumentError, "invalid visual border_style")

    validate_opacity!(Keyword.get(opts, :opacity, 1.0))
    validate_shadow!(Keyword.get(opts, :shadow))
    validate_gradient!(Keyword.get(opts, :background_gradient))

    for side <- [:border_top, :border_right, :border_bottom, :border_left] do
      validate_border_side!(Keyword.get(opts, side), side)
    end
  end

  defp resolve_padding!(opts) do
    {t, r, b, l} =
      opts
      |> base_padding!()
      |> apply_axis_padding(opts)

    t = Keyword.get(opts, :padding_top, t)
    r = Keyword.get(opts, :padding_right, r)
    b = Keyword.get(opts, :padding_bottom, b)
    l = Keyword.get(opts, :padding_left, l)

    {nonnegative!(t, :padding_top), nonnegative!(r, :padding_right),
     nonnegative!(b, :padding_bottom), nonnegative!(l, :padding_left)}
  end

  defp base_padding!(opts) do
    case Keyword.get(opts, :padding, 0) do
      n when is_number(n) -> {n, n, n, n}
      {v, h} -> {v, h, v, h}
      [v, h] -> {v, h, v, h}
      {t, r, b, l} -> {t, r, b, l}
      [t, r, b, l] -> {t, r, b, l}
      _ -> raise(ArgumentError, "invalid padding")
    end
  end

  defp apply_axis_padding({t, r, b, l}, opts) do
    {t, b} =
      case Keyword.fetch(opts, :padding_y) do
        {:ok, py} -> {py, py}
        :error -> {t, b}
      end

    {l, r} =
      case Keyword.fetch(opts, :padding_x) do
        {:ok, px} -> {px, px}
        :error -> {l, r}
      end

    {t, r, b, l}
  end

  defp resolve_column_widths!(opts, width, gap, count) do
    case Keyword.fetch(opts, :column_widths) do
      :error ->
        List.duplicate((width - gap * (count - 1)) / count, count)

      {:ok, specs} ->
        unless is_list(specs) and length(specs) == count,
          do: raise(ArgumentError, "column_widths must match the column count")

        avail = width - gap * (count - 1)
        parsed = Enum.map(specs, &parse_column_width!(&1, avail))
        widths = fill_column_widths!(parsed, avail)

        if Enum.sum(widths) + gap * (count - 1) > width + 0.001,
          do: raise(ArgumentError, "columns and gaps exceed available width")

        widths
    end
  end

  defp parse_column_width!(:fill, _avail), do: :fill

  defp parse_column_width!(n, _avail) when is_number(n),
    do: {:fixed, positive!(n, :column_width)}

  defp parse_column_width!({:percent, p}, avail) when is_number(p) and p > 0 and p <= 100,
    do: {:fixed, avail * (p / 100.0)}

  defp parse_column_width!({:calc, pct, offset}, avail)
       when is_number(pct) and is_number(offset),
       do: {:fixed, max(1.0, min(avail, avail * pct / 100.0 + offset))}

  defp parse_column_width!(str, avail) when is_binary(str) do
    if String.ends_with?(str, "%") do
      case Float.parse(String.trim_trailing(str, "%")) do
        {pct, ""} when pct > 0 and pct <= 100 -> {:fixed, avail * (pct / 100.0)}
        _ -> raise(ArgumentError, "invalid percentage column_width: #{inspect(str)}")
      end
    else
      raise(ArgumentError, "invalid column_width: #{inspect(str)}")
    end
  end

  defp parse_column_width!(other, _avail),
    do: raise(ArgumentError, "invalid column_width: #{inspect(other)}")

  defp fill_column_widths!(parsed, avail) do
    {fixed_sum, fill_count} =
      Enum.reduce(parsed, {0.0, 0}, fn
        {:fixed, w}, {sum, fills} -> {sum + w, fills}
        :fill, {sum, fills} -> {sum, fills + 1}
      end)

    if fill_count > 0 do
      remaining = avail - fixed_sum
      if remaining <= 0, do: raise(ArgumentError, "columns and gaps exceed available width")
      fill_w = remaining / fill_count

      Enum.map(parsed, fn
        {:fixed, w} -> w
        :fill -> fill_w
      end)
    else
      Enum.map(parsed, fn {:fixed, w} -> w end)
    end
  end

  defp row_x_and_gap(:start, _width, _widths, gap, _count), do: {0, gap}

  defp row_x_and_gap(justify, width, widths, gap, count) do
    leftover = max(width - Enum.sum(widths) - gap * max(count - 1, 0), 0)

    case justify do
      :center -> {leftover / 2, gap}
      :end -> {leftover, gap}
      :space_between -> {0, if(count > 1, do: gap + leftover / (count - 1), else: gap)}
      :space_around -> {leftover / count / 2, gap + leftover / count}
      :space_evenly -> {leftover / (count + 1), gap + leftover / (count + 1)}
    end
  end

  defp extended_decoration?(opts) do
    Keyword.get(opts, :border_style, :solid) != :solid or
      Keyword.get(opts, :opacity, 1.0) < 1.0 or
      Enum.any?(
        [:shadow, :background_gradient, :border_top, :border_right, :border_bottom, :border_left],
        &(not is_nil(Keyword.get(opts, &1)))
      )
  end

  defp extended_decoration(page, x, y, width, height, opts) do
    radius = Keyword.get(opts, :border_radius, 0)
    opacity = Keyword.get(opts, :opacity, 1.0)

    page
    |> maybe_draw_shadow(x, y, width, height, radius, opts)
    |> draw_box_background(x, y, width, height, radius, opacity, opts)
    |> draw_box_borders(x, y, width, height, radius, opacity, opts)
  end

  defp maybe_draw_shadow(page, x, y, width, height, radius, opts) do
    case Keyword.get(opts, :shadow) do
      nil ->
        page

      false ->
        page

      shadow ->
        {dx, dy, color, opacity} = normalize_shadow(shadow)
        fill = blend_with_white(color, opacity)

        Page.path(page, rounded_path(x + dx, y + dy, width, height, radius),
          fill: true,
          fill_color: fill,
          stroke: false
        )
    end
  end

  defp draw_box_background(page, x, y, width, height, radius, opacity, opts) do
    case Keyword.get(opts, :background_gradient) do
      nil ->
        case Keyword.get(opts, :background_color) do
          nil ->
            page

          color ->
            Page.path(page, rounded_path(x, y, width, height, radius),
              fill: true,
              fill_color: apply_opacity(color, opacity),
              stroke: false
            )
        end

      gradient ->
        draw_gradient_fill(
          page,
          {x, y, width, height},
          radius,
          normalize_gradient(gradient),
          opacity
        )
    end
  end

  defp draw_gradient_fill(page, {x, y, width, height}, radius, {from_c, to_c, direction}, opacity) do
    path = rounded_path(x, y, width, height, radius)

    Page.clip(page, path, fn clipped ->
      Enum.reduce(0..(@gradient_steps - 1), clipped, fn i, acc ->
        t = i / (@gradient_steps - 1)
        band_color = from_c |> interpolate_color(to_c, t) |> apply_opacity(opacity)

        {bx, by, bw, bh} =
          gradient_band_rect(direction, x, y, width, height, i, @gradient_steps)

        Page.rectangle(acc,
          x: bx,
          y: by,
          width: bw,
          height: bh,
          fill: true,
          fill_color: band_color,
          stroke: false
        )
      end)
    end)
  end

  defp gradient_band_rect(:vertical, x, y, width, height, i, steps) do
    step_h = height / steps
    {x, y + i * step_h, width, step_h + 0.5}
  end

  defp gradient_band_rect(:horizontal, x, y, width, height, i, steps) do
    step_w = width / steps
    {x + i * step_w, y, step_w + 0.5, height}
  end

  defp draw_box_borders(page, x, y, width, height, radius, opacity, opts) do
    per_side? =
      Enum.any?(
        [:border_top, :border_right, :border_bottom, :border_left],
        &(not is_nil(Keyword.get(opts, &1)))
      )

    default_w = Keyword.get(opts, :border_width, 0)
    default_c = opts |> Keyword.get(:border_color, Color.gray(0.8)) |> apply_opacity(opacity)
    default_s = Keyword.get(opts, :border_style, :solid)

    if per_side? do
      sides = [
        {:border_top, {x, y, x + width, y}},
        {:border_right, {x + width, y, x + width, y + height}},
        {:border_bottom, {x, y + height, x + width, y + height}},
        {:border_left, {x, y, x, y + height}}
      ]

      Enum.reduce(sides, page, fn {key, coords}, acc ->
        draw_side_border(
          acc,
          Keyword.get(opts, key),
          coords,
          default_w,
          default_c,
          default_s,
          opacity
        )
      end)
    else
      draw_full_border(page, {x, y, width, height}, radius, default_w, default_c, default_s)
    end
  end

  defp draw_side_border(page, nil, _coords, default_w, _default_c, _default_s, _opacity)
       when default_w <= 0,
       do: page

  defp draw_side_border(page, nil, {x1, y1, x2, y2}, default_w, default_c, default_s, _opacity),
    do: draw_styled_line(page, x1, y1, x2, y2, default_w, default_c, default_s)

  defp draw_side_border(page, spec, {x1, y1, x2, y2}, default_w, default_c, default_s, opacity) do
    {w, c, s} = normalize_border_side(spec, default_w, default_c, default_s, opacity)
    if w > 0, do: draw_styled_line(page, x1, y1, x2, y2, w, c, s), else: page
  end

  defp draw_full_border(page, _rect, _r, border_w, _c, _s) when border_w <= 0, do: page

  defp draw_full_border(page, {x, y, width, height}, radius, border_w, color, :solid) do
    Page.path(page, rounded_path(x, y, width, height, radius),
      fill: false,
      stroke: true,
      stroke_color: color,
      line_width: border_w
    )
  end

  defp draw_full_border(page, {x, y, width, height}, _radius, border_w, color, style) do
    page
    |> draw_styled_line(x, y, x + width, y, border_w, color, style)
    |> draw_styled_line(x + width, y, x + width, y + height, border_w, color, style)
    |> draw_styled_line(x, y + height, x + width, y + height, border_w, color, style)
    |> draw_styled_line(x, y, x, y + height, border_w, color, style)
  end

  defp draw_styled_line(page, x1, y1, x2, y2, width, color, :solid),
    do: Page.line(page, x1: x1, y1: y1, x2: x2, y2: y2, width: width, color: color)

  defp draw_styled_line(page, x1, y1, x2, y2, width, color, style) do
    dx = x2 - x1
    dy = y2 - y1
    len = :math.sqrt(dx * dx + dy * dy)

    if len <= 0 do
      page
    else
      {dash_len, gap_len} =
        if style == :dashed,
          do: {max(width * 4, 4.0), max(width * 2.5, 3.0)},
          else: {max(width, 1.0), max(width * 2.0, 2.5)}

      draw_dash_segments(
        page,
        {x1, y1, dx / len, dy / len, len},
        0.0,
        {dash_len, gap_len, width, color}
      )
    end
  end

  defp draw_dash_segments(page, {_x1, _y1, _ux, _uy, len}, pos, _style)
       when pos >= len,
       do: page

  defp draw_dash_segments(
         page,
         {x1, y1, ux, uy, len} = geom,
         pos,
         {dash, gap, width, color} = style
       ) do
    seg_end = min(pos + dash, len)

    page =
      Page.line(page,
        x1: x1 + ux * pos,
        y1: y1 + uy * pos,
        x2: x1 + ux * seg_end,
        y2: y1 + uy * seg_end,
        width: width,
        color: color
      )

    draw_dash_segments(page, geom, pos + dash + gap, style)
  end

  defp normalize_shadow(true), do: {2, 2, Color.black(), 0.12}

  defp normalize_shadow(opts) when is_list(opts) do
    {
      Keyword.get(opts, :dx, 2),
      Keyword.get(opts, :dy, 2),
      Keyword.get(opts, :color, Color.black()),
      Keyword.get(opts, :opacity, 0.12)
    }
  end

  defp normalize_shadow(%{} = opts) do
    {
      Map.get(opts, :dx, 2),
      Map.get(opts, :dy, 2),
      Map.get(opts, :color, Color.black()),
      Map.get(opts, :opacity, 0.12)
    }
  end

  defp normalize_gradient({from_c, to_c}), do: {from_c, to_c, :vertical}

  defp normalize_gradient(opts) when is_list(opts) do
    {
      Keyword.fetch!(opts, :from),
      Keyword.fetch!(opts, :to),
      Keyword.get(opts, :direction, :vertical)
    }
  end

  defp normalize_gradient(%{} = opts) do
    {
      Map.fetch!(opts, :from),
      Map.fetch!(opts, :to),
      Map.get(opts, :direction, :vertical)
    }
  end

  defp normalize_border_side(spec, default_w, default_c, default_s, opacity)
       when is_list(spec) do
    w = Keyword.get(spec, :width, default_w)
    c = spec |> Keyword.get(:color, default_c) |> apply_opacity(opacity)
    s = Keyword.get(spec, :style, default_s)
    {w, c, s}
  end

  defp normalize_border_side(%{} = spec, default_w, default_c, default_s, opacity) do
    w = Map.get(spec, :width, default_w)
    c = spec |> Map.get(:color, default_c) |> apply_opacity(opacity)
    s = Map.get(spec, :style, default_s)
    {w, c, s}
  end

  defp to_rgb(%Color{space: :rgb, components: [r, g, b]}), do: {r, g, b}
  defp to_rgb(%Color{space: :gray, components: [v]}), do: {v, v, v}

  defp interpolate_color(c1, c2, t) do
    {r1, g1, b1} = to_rgb(c1)
    {r2, g2, b2} = to_rgb(c2)
    Color.rgb(r1 + (r2 - r1) * t, g1 + (g2 - g1) * t, b1 + (b2 - b1) * t)
  end

  defp apply_opacity(color, opacity) when opacity >= 1.0, do: color
  defp apply_opacity(color, opacity), do: blend_with_white(color, opacity)

  defp blend_with_white(color, opacity) do
    {r, g, b} = to_rgb(color)
    inv = 1.0 - opacity
    Color.rgb(r * opacity + inv, g * opacity + inv, b * opacity + inv)
  end

  defp validate_opacity!(v) when is_number(v) and v >= 0 and v <= 1, do: :ok
  defp validate_opacity!(_), do: raise(ArgumentError, "opacity must be between 0.0 and 1.0")

  defp validate_shadow!(nil), do: :ok
  defp validate_shadow!(v) when is_boolean(v), do: :ok

  defp validate_shadow!(opts) when is_list(opts) or is_map(opts) do
    {_dx, _dy, color, opacity} = normalize_shadow(opts)
    unless match?(%Color{}, color), do: raise(ArgumentError, "shadow color must be a Color")
    validate_opacity!(opacity)
  end

  defp validate_shadow!(_), do: raise(ArgumentError, "invalid shadow option")

  defp validate_gradient!(nil), do: :ok

  defp validate_gradient!(spec) do
    {from_c, to_c, dir} = normalize_gradient(spec)

    unless match?(%Color{}, from_c) and match?(%Color{}, to_c),
      do: raise(ArgumentError, "gradient colors must be Color structs")

    unless dir in [:vertical, :horizontal],
      do: raise(ArgumentError, "gradient direction must be :vertical or :horizontal")
  end

  defp validate_border_side!(nil, _side), do: :ok

  defp validate_border_side!(spec, side) when is_list(spec) or is_map(spec) do
    w = if is_list(spec), do: Keyword.get(spec, :width, 0), else: Map.get(spec, :width, 0)
    nonnegative!(w, side)

    s =
      if is_list(spec), do: Keyword.get(spec, :style, :solid), else: Map.get(spec, :style, :solid)

    unless s in @border_styles, do: raise(ArgumentError, "invalid border style for #{side}")
  end

  defp validate_border_side!(_, side), do: raise(ArgumentError, "invalid #{side} option")

  defp contents_flex_wrap([], _width, _gap, _opts, _doc), do: {[], 0}

  defp contents_flex_wrap(children, width, gap, opts, doc) do
    row_gap = nonnegative!(Keyword.get(opts, :row_gap, gap), :row_gap)
    justify = Keyword.get(opts, :justify, :start)
    alignment = Keyword.get(opts, :valign, :top)

    measured =
      Enum.map(children, fn child ->
        {w, h, placements} = measure_natural_child(child, width, doc)
        %{width: w, height: h, placements: placements}
      end)

    lines = pack_flex_lines(measured, width, gap)

    {rows, total_y} =
      Enum.map_reduce(lines, 0, fn line, y ->
        cells = layout_flex_line(line, width, gap, y, {justify, alignment})
        line_height = cells |> Enum.map(& &1.height) |> Enum.max(fn -> 0 end)
        {cells, y + line_height + row_gap}
      end)

    {List.flatten(rows), max(total_y - row_gap, 0)}
  end

  defp pack_flex_lines(items, max_width, gap) do
    {lines, last_line, _last_w} =
      Enum.reduce(items, {[], [], 0}, fn item, {lines, current, current_w} ->
        cond do
          current == [] ->
            {lines, [item], item.width}

          current_w + gap + item.width <= max_width + 0.001 ->
            {lines, [item | current], current_w + gap + item.width}

          true ->
            {[Enum.reverse(current) | lines], [item], item.width}
        end
      end)

    all_lines =
      if last_line == [],
        do: lines,
        else: [Enum.reverse(last_line) | lines]

    Enum.reverse(all_lines)
  end

  defp layout_flex_line(line, width, gap, y, {justify, alignment}) do
    widths = Enum.map(line, & &1.width)
    {start_x, step_gap} = row_x_and_gap(justify, width, widths, gap, length(line))

    {cells, _x} =
      Enum.map_reduce(line, start_x, fn item, x ->
        {%{x: x, y: y, width: item.width, height: item.height, placements: item.placements},
         x + item.width + step_gap}
      end)

    line_height = cells |> Enum.map(& &1.height) |> Enum.max(fn -> 0 end)
    Enum.map(cells, &align_cell(&1, alignment, y, line_height))
  end

  defp measure_natural_child(child, max_width, doc) do
    case Keyword.get(child.options, :width) do
      w when is_number(w) ->
        positive!(w, :width)

        if w > max_width + 0.001,
          do: raise(ArgumentError, "child width exceeds its visual cell")

        {placements, h} = Engine.measure_fragment([child], w, doc)
        {w, h, placements}

      :intrinsic ->
        measure_visual_intrinsic(child, max_width, doc)

      {:percent, pct} when is_number(pct) and pct > 0 ->
        measure_computed_width_child(child, min(max_width, max_width * pct / 100.0), doc)

      {:calc, pct, offset} when is_number(pct) and is_number(offset) ->
        w = max(1.0, min(max_width, max_width * pct / 100.0 + offset))
        measure_computed_width_child(child, w, doc)

      _ ->
        measure_intrinsic_child(child, max_width, doc)
    end
  end

  defp measure_computed_width_child(child, w, doc) do
    resolved = %{child | options: Keyword.put(child.options, :width, w)}
    {placements, h} = Engine.measure_fragment([resolved], w, doc)
    {w, h, placements}
  end

  defp measure_visual_intrinsic(child, max_width, doc) do
    {placements, h} = Engine.measure_fragment([child], max_width, doc)

    w =
      case placements do
        [%{plan: %{width: measured_w}}] -> measured_w
        _ -> max_width
      end

    {w, h, placements}
  end

  defp measure_intrinsic_child(%Block{type: :visual, content: kind} = child, max_width, doc)
       when kind in [:badge, :button, :icon] do
    measure_visual_intrinsic(child, max_width, doc)
  end

  defp measure_intrinsic_child(%Block{type: :visual, content: kind} = child, max_width, doc)
       when kind in [:box, :column] do
    if inline_text_children?(child.children) do
      intrinsic_child = %{child | options: Keyword.put(child.options, :width, :intrinsic)}
      measure_visual_intrinsic(intrinsic_child, max_width, doc)
    else
      {placements, h} = Engine.measure_fragment([child], max_width, doc)
      {max_width, h, placements}
    end
  end

  defp measure_intrinsic_child(%Block{type: type, content: text} = child, max_width, doc)
       when type in [:paragraph, :heading] and is_binary(text) do
    default_size = if type == :heading, do: 14, else: 10
    size = Keyword.get(child.options, :size, default_size)
    font = metric_font(doc, child.options, text)
    natural_w = TextMetrics.width(text, font: font, size: size) + 2
    w = min(max_width, max(natural_w, 1))
    {placements, h} = Engine.measure_fragment([child], w, doc)
    {w, h, placements}
  end

  defp measure_intrinsic_child(child, max_width, doc) do
    {placements, h} = Engine.measure_fragment([child], max_width, doc)
    {max_width, h, placements}
  end

  defp inline_text_children?([]), do: false

  defp inline_text_children?(children) do
    Enum.all?(children, fn
      %Block{type: type} -> type in [:paragraph, :heading, :rich_text]
      _ -> false
    end)
  end

  defp anchored_child?(%Block{options: opts}) do
    pos = Keyword.get(opts, :position, :static)
    unless pos in [:static, :absolute], do: raise(ArgumentError, "invalid visual position")
    pos == :absolute or not is_nil(Keyword.get(opts, :anchor))
  end

  defp append_anchored_items(kind, items, children, {inner_w, inner_h}, _opts, doc)
       when kind in [:box, :column] do
    case Enum.filter(children, &anchored_child?/1) do
      [] ->
        items

      anchored ->
        anchored_items = Enum.map(anchored, &measure_anchored(&1, inner_w, inner_h, doc))
        items ++ anchored_items
    end
  end

  defp append_anchored_items(_kind, items, _children, _dims, _opts, _doc), do: items

  defp measure_anchored(child, inner_w, inner_h, doc) do
    validate_anchored_opts!(child.options)

    clean_opts =
      child.options
      |> Keyword.put_new(:space_before, 0)
      |> Keyword.put_new(:space_after, 0)

    clean_child = %{child | options: clean_opts}
    {child_w, child_h, placements} = measure_natural_child(clean_child, inner_w, doc)
    {ax, ay} = resolve_anchor_coords(clean_opts, child_w, child_h, inner_w, inner_h)
    %{x: ax, y: ay, width: child_w, height: child_h, placements: placements}
  end

  defp resolve_anchor_coords(opts, child_w, child_h, inner_w, inner_h) do
    {def_top, def_right, def_bottom, def_left} = anchor_defaults(Keyword.get(opts, :anchor))

    top = Keyword.get(opts, :top, def_top)
    right = Keyword.get(opts, :right, def_right)
    bottom = Keyword.get(opts, :bottom, def_bottom)
    left = Keyword.get(opts, :left, def_left)

    ax =
      cond do
        is_number(left) -> left
        is_number(right) -> inner_w - child_w - right
        true -> 0
      end

    ay =
      cond do
        is_number(top) -> top
        is_number(bottom) -> inner_h - child_h - bottom
        true -> 0
      end

    {ax, ay}
  end

  defp anchor_defaults(nil), do: {nil, nil, nil, nil}
  defp anchor_defaults(:top_left), do: {8, nil, nil, 8}
  defp anchor_defaults(:top_right), do: {8, 8, nil, nil}
  defp anchor_defaults(:bottom_left), do: {nil, nil, 8, 8}
  defp anchor_defaults(:bottom_right), do: {nil, 8, 8, nil}

  defp validate_anchored_opts!(opts) do
    unless Keyword.get(opts, :position, :static) in [:static, :absolute],
      do: raise(ArgumentError, "invalid visual position")

    anchor = Keyword.get(opts, :anchor)

    unless is_nil(anchor) or anchor in [:top_right, :top_left, :bottom_right, :bottom_left],
      do: raise(ArgumentError, "invalid visual anchor")

    for key <- [:top, :right, :bottom, :left] do
      case Keyword.get(opts, key) do
        nil -> :ok
        val when is_number(val) -> :ok
        _ -> raise(ArgumentError, "#{key} offset must be a number")
      end
    end
  end

  defp valign(:top, _), do: 0
  defp valign(:middle, delta), do: delta / 2
  defp valign(:bottom, delta), do: delta
  defp positive!(value, _) when is_number(value) and value > 0, do: value
  defp positive!(_, key), do: raise(ArgumentError, "#{key} must be positive")
  defp nonnegative!(value, _) when is_number(value) and value >= 0, do: value
  defp nonnegative!(_, key), do: raise(ArgumentError, "#{key} must be nonnegative")
end
