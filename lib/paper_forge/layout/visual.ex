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
  @nonnegative_style_keys [
    :border_width,
    :border_radius,
    :space_after,
    :space_before,
    :margin_top,
    :margin_bottom,
    :row_gap
  ]
  @border_side_keys [:border_top, :border_right, :border_bottom, :border_left]
  @gradient_steps 24

  def measure(%Block{content: kind} = block, available, document) when kind in @kinds do
    opts = defaults(kind, block.options)
    opts_map = opts_to_map(opts)
    {pad_top, pad_right, pad_bottom, pad_left} = resolve_padding!(opts_map)
    pad_x = pad_left + pad_right
    pad_y = pad_top + pad_bottom
    gap = nonnegative!(Map.get(opts_map, :gap, 12), :gap)
    width = width!(kind, opts, opts_map, pad_x, block.children, available, document)
    inner = width - pad_x
    if inner <= 0, do: raise(ArgumentError, "visual padding consumes the available width")
    validate_style!(opts_map)
    children = inherit(kind, block.children, opts_map)
    {flow_children, anchored_children} = split_anchored_children(kind, children)
    {items, natural} = contents(kind, flow_children, inner, gap, opts, opts_map, document)
    height = resolve_visual_height!(opts_map, natural, pad_y)

    items =
      case anchored_children do
        [] ->
          items

        anchored ->
          items ++ Enum.map(anchored, &measure_anchored(&1, inner, height - pad_y, document))
      end

    %{
      kind: kind,
      width: width,
      height: height,
      padding: pad_left,
      padding_sides: {pad_top, pad_right, pad_bottom, pad_left},
      items: items,
      options: opts,
      opts_map: opts_map,
      extended_decoration: extended_decoration_map?(opts_map)
    }
  end

  defp resolve_visual_height!(opts_map, natural, pad_y) do
    min_height = Map.get(opts_map, :min_height, 0)
    max_height = Map.get(opts_map, :max_height)
    overflow = Map.get(opts_map, :overflow, :visible)
    height = Map.get(opts_map, :height, max(min_height, natural + pad_y))
    height = apply_max_height!(height, max_height, overflow)
    positive!(height, :height)

    if overflow != :hidden and height + 0.001 < natural + pad_y,
      do: raise(ArgumentError, "visual height is smaller than its content")

    height
  end

  defp apply_max_height!(height, nil, _overflow), do: height

  defp apply_max_height!(height, max_height, overflow) do
    positive!(max_height, :max_height)
    if overflow == :hidden, do: min(height, max_height), else: height
  end

  defp opts_to_map(opts), do: opts_to_map(opts, %{})
  defp opts_to_map([], acc), do: acc

  defp opts_to_map([{key, _value} | rest], acc) when is_map_key(acc, key),
    do: opts_to_map(rest, acc)

  defp opts_to_map([{key, value} | rest], acc),
    do: opts_to_map(rest, Map.put(acc, key, value))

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

  defp width!(kind, opts, opts_map, pad_x, children, available, document) do
    width =
      case Map.fetch(opts_map, :width) do
        :error ->
          default_visual_width(kind, opts, opts_map, pad_x, children, available, document)

        {:ok, :intrinsic} ->
          intrinsic_box_width(opts, opts_map, pad_x, children, available, document)

        {:ok, other} ->
          resolve_width_option(other, available)
      end

    apply_width_bounds!(width, opts_map, available)
  end

  defp apply_width_bounds!(width, opts_map, available) do
    min_w = Map.get(opts_map, :min_width)
    max_w = Map.get(opts_map, :max_width)

    if is_nil(min_w) and is_nil(max_w) do
      if width > available + 0.001,
        do: raise(ArgumentError, "visual width exceeds available width")

      width
    else
      width =
        if is_nil(min_w),
          do: width,
          else: max(width, resolve_bound_width!(min_w, available, :min_width))

      width =
        if is_nil(max_w),
          do: width,
          else: min(width, resolve_bound_width!(max_w, available, :max_width))

      width |> min(available) |> max(1.0)
    end
  end

  defp resolve_bound_width!({:percent, pct}, available, _key)
       when is_number(pct) and pct > 0,
       do: available * pct / 100.0

  defp resolve_bound_width!({:calc, pct, offset}, available, _key)
       when is_number(pct) and is_number(offset),
       do: max(1.0, available * pct / 100.0 + offset)

  defp resolve_bound_width!(value, _available, :min_width),
    do: nonnegative!(value, :min_width)

  defp resolve_bound_width!(value, _available, :max_width),
    do: positive!(value, :max_width)

  defp default_visual_width(:icon, _opts, opts_map, _pad_x, _children, _available, _document),
    do: Map.get(opts_map, :size, 24)

  defp default_visual_width(kind, opts, opts_map, pad_x, children, available, document)
       when kind in [:badge, :button],
       do: intrinsic_box_width(opts, opts_map, pad_x, children, available, document)

  defp default_visual_width(_kind, _opts, _opts_map, _pad_x, _children, available, _document),
    do: available

  defp intrinsic_box_width(opts, opts_map, pad_x, children, available, document) do
    content_w = children_intrinsic_width(children, opts, document)
    min(available, max(1.0, content_w + pad_x + 2 + icon_width(opts_map)))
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
  defp resolve_width_option(:fill, available), do: available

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

  defp contents(kind, children, width, gap, _opts, opts_map, doc)
       when kind in [:box, :column, :badge, :button] do
    if kind in [:badge, :button] and is_map_key(opts_map, :icon) do
      inline_icon(children, width, opts_map, doc)
    else
      flow_children = Enum.intersperse(children, Block.new(:spacer, gap))
      {placements, height} = Engine.measure_fragment(flow_children, width, doc)
      {[%{x: 0, y: 0, width: width, height: height, placements: placements}], height}
    end
  end

  defp contents(:row, children, width, gap, _opts, opts_map, doc) do
    if Map.get(opts_map, :flex_wrap, false) do
      contents_flex_wrap(children, width, gap, opts_map, doc)
    else
      contents_grid(:row, children, width, gap, opts_map, doc)
    end
  end

  defp contents(:block_grid, children, width, gap, _opts, opts_map, doc) do
    contents_grid(:block_grid, children, width, gap, opts_map, doc)
  end

  defp contents(:overlay, children, width, _gap, _opts, _opts_map, doc) do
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

  defp contents(kind, children, width, _gap, _opts, opts_map, _doc)
       when kind in [:shape, :icon, :framed_image] do
    height = Map.get(opts_map, :height, if(kind == :icon, do: width, else: 100))
    positive!(height, :height)
    caption = Map.get(opts_map, :caption)
    # Captions are ordinary measured children appended by the declarative compiler.
    if caption && kind == :framed_image,
      do: raise(ArgumentError, "use a column with a caption paragraph around framed_image")

    {children, height}
  end

  defp contents_grid(kind, children, width, gap, opts_map, doc) do
    count = if kind == :row, do: max(length(children), 1), else: Map.get(opts_map, :columns, 2)

    unless is_integer(count) and count > 0 and count <= 64,
      do: raise(ArgumentError, "columns must be an integer from 1 to 64")

    widths = resolve_column_widths!(opts_map, width, gap, count, children, doc)
    justify = if kind == :row, do: Map.get(opts_map, :justify, :start), else: :start
    {start_x, step_gap} = row_x_and_gap(justify, width, widths, gap, count)
    alignment = Map.get(opts_map, :valign, :top)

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

            %{
              x: x,
              y: y,
              width: w,
              height: h,
              placements: placements,
              align_self: Keyword.get(child.options, :align_self)
            }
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

  defp icon_width(opts_map) do
    if is_map_key(opts_map, :icon),
      do:
        positive!(Map.get(opts_map, :icon_size, 14), :icon_size) +
          nonnegative!(Map.get(opts_map, :icon_gap, 6), :icon_gap),
      else: 0
  end

  defp inline_icon(children, width, opts_map, doc) do
    size = positive!(Map.get(opts_map, :icon_size, 14), :icon_size)
    occupied = icon_width(opts_map)
    if width <= occupied, do: raise(ArgumentError, "button is too narrow for its icon")

    icon =
      Block.new(:visual, :icon,
        source: Map.fetch!(opts_map, :icon),
        width: size,
        height: size,
        color: Map.get(opts_map, :color, Color.black()),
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

  defp inherit(_kind, [], _opts_map), do: []

  defp inherit(kind, children, opts_map) do
    defaults =
      []
      |> maybe_put_inherited(opts_map, :line_height)
      |> maybe_put_inherited(opts_map, :color)
      |> maybe_put_inherited(opts_map, :size)
      |> maybe_put_inherited(opts_map, :font)

    defaults =
      if kind in [:badge, :button],
        do: [{:space_before, 0}, {:space_after, 0} | defaults],
        else: defaults

    case defaults do
      [] ->
        children

      _ ->
        Enum.map(children, fn block ->
          %{block | options: Keyword.merge(defaults, block.options)}
        end)
    end
  end

  defp maybe_put_inherited(acc, opts_map, key) do
    case opts_map do
      %{^key => value} -> [{key, value} | acc]
      _ -> acc
    end
  end

  defp align_cell(cell, parent_alignment, y, row_height) do
    alignment = resolve_cell_alignment(cell, parent_alignment)
    do_align_cell(cell, alignment, y, row_height)
  end

  defp resolve_cell_alignment(%{align_self: nil}, parent_alignment), do: parent_alignment
  defp resolve_cell_alignment(%{align_self: :center}, _parent_alignment), do: :middle

  defp resolve_cell_alignment(%{align_self: self_align}, _parent_alignment)
       when self_align in [:top, :middle, :bottom, :stretch],
       do: self_align

  defp resolve_cell_alignment(%{align_self: invalid}, _parent_alignment),
    do: raise(ArgumentError, "invalid visual align_self: #{inspect(invalid)}")

  defp resolve_cell_alignment(_cell, parent_alignment), do: parent_alignment

  defp do_align_cell(cell, :stretch, y, row_height) do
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

  defp do_align_cell(cell, alignment, y, row_height) do
    %{cell | y: y + valign(alignment, row_height - cell.height)}
  end

  def render(page, plan, x, y, document) do
    opts_map =
      case plan do
        %{opts_map: map} -> map
        _ -> opts_to_map(plan.options)
      end

    extended? =
      case plan do
        %{extended_decoration: flag} -> flag
        _ -> extended_decoration_map?(opts_map)
      end

    page =
      if plan.kind in [:shape, :framed_image],
        do: page,
        else: decoration_map(page, x, y, plan.width, plan.height, opts_map, extended?)

    page = render_plan_body(page, plan, x, y, opts_map, document)

    case Map.get(opts_map, :link) do
      nil -> page
      uri -> Page.link(page, uri, x: x, y: y, width: plan.width, height: plan.height)
    end
  end

  defp render_plan_body(page, %{kind: :shape} = plan, x, y, opts_map, _document),
    do: shape(page, x, y, plan.width, plan.height, opts_map)

  defp render_plan_body(page, %{kind: :icon} = plan, x, y, opts_map, _document),
    do: icon(page, x, y, plan.width, plan.height, opts_map)

  defp render_plan_body(page, %{kind: :framed_image} = plan, x, y, opts_map, _document),
    do: framed_image(page, plan, x, y, opts_map)

  defp render_plan_body(page, plan, x, y, opts_map, document) do
    {pad_top, pad_right, pad_bottom, pad_left} =
      case plan do
        %{padding_sides: sides} -> sides
        _ -> {plan.padding, plan.padding, plan.padding, plan.padding}
      end

    if Map.get(opts_map, :overflow) == :hidden do
      clip_x = x + pad_left
      clip_y = y + pad_top
      clip_w = max(plan.width - pad_left - pad_right, 0)
      clip_h = max(plan.height - pad_top - pad_bottom, 0)
      radius = max(Map.get(opts_map, :border_radius, 0) - min(pad_left, pad_top), 0)
      clip_path = rounded_path(clip_x, clip_y, clip_w, clip_h, radius)

      Page.clip(page, clip_path, fn clipped ->
        render_plan_items(clipped, plan.items, clip_x, clip_y, document)
      end)
    else
      render_plan_items(page, plan.items, x + pad_left, y + pad_top, document)
    end
  end

  defp render_plan_items(page, items, base_x, base_y, document) do
    Enum.reduce(items, page, fn item, current ->
      Engine.render_fragment(
        current,
        item.placements,
        base_x + item.x,
        base_y + item.y,
        item.width,
        document
      )
    end)
  end

  defp framed_image(page, plan, x, y, opts_map) do
    shape_kind = Map.get(opts_map, :shape)

    radius =
      if shape_kind == :circle,
        do: min(plan.width, plan.height) / 2,
        else: Map.get(opts_map, :border_radius, 0)

    if shape_kind == :circle and plan.width != plan.height,
      do: raise(ArgumentError, "circular image requires equal width and height")

    path = rounded_path(x, y, plan.width, plan.height, radius)
    source = Map.fetch!(opts_map, :source)

    page =
      Page.clip(page, path, fn clipped ->
        Page.image(clipped, source,
          x: x,
          y: y,
          width: plan.width,
          height: plan.height,
          fit: Map.get(opts_map, :fit, :cover),
          focal_point: Map.get(opts_map, :focal_point, {0.5, 0.5})
        )
      end)

    chrome_map = opts_map |> Map.delete(:background_color) |> Map.put(:border_radius, radius)

    decoration_map(
      page,
      x,
      y,
      plan.width,
      plan.height,
      chrome_map,
      extended_decoration_map?(chrome_map)
    )
  end

  @doc false
  def draw_box_chrome(page, x, y, width, height, opts) do
    opts_map = opts_to_map(opts)
    decoration_map(page, x, y, width, height, opts_map, extended_decoration_map?(opts_map))
  end

  defp decoration_map(page, x, y, width, height, opts_map, true) do
    extended_decoration(page, x, y, width, height, opts_map)
  end

  defp decoration_map(page, x, y, width, height, opts_map, false) do
    color = Map.get(opts_map, :background_color)
    border = Map.get(opts_map, :border_width, 0)

    if color || border > 0 do
      Page.path(page, rounded_path(x, y, width, height, Map.get(opts_map, :border_radius, 0)),
        fill: not is_nil(color),
        fill_color: color || Color.white(),
        stroke: border > 0,
        stroke_color: Map.get(opts_map, :border_color, Color.gray(0.8)),
        line_width: border
      )
    else
      page
    end
  end

  defp shape(page, x, y, w, h, opts_map) do
    kind = Map.get(opts_map, :shape, :rectangle)

    path =
      case kind do
        :rectangle ->
          rounded_path(x, y, w, h, Map.get(opts_map, :border_radius, 0))

        :circle ->
          diameter = min(w, h)
          ellipse_path(x + (w - diameter) / 2, y + (h - diameter) / 2, diameter, diameter)

        :ellipse ->
          ellipse_path(x, y, w, h)

        :line ->
          [{:move_to, x, y + h / 2}, {:line_to, x + w, y + h / 2}]

        :polygon ->
          polygon_path(Map.get(opts_map, :points, []), x, y, w, h)

        _ ->
          raise ArgumentError, "unsupported shape"
      end

    border_width = Map.get(opts_map, :border_width, 0)

    Page.path(page, path,
      fill: kind != :line,
      fill_color: Map.get(opts_map, :color, Color.rgb(0.05, 0.45, 0.48)),
      stroke: kind == :line or border_width > 0,
      stroke_color: Map.get(opts_map, :border_color, Map.get(opts_map, :color, Color.black())),
      line_width: if(kind == :line, do: Map.get(opts_map, :line_width, 1), else: border_width)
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

  defp icon(page, x, y, w, h, opts_map) do
    source = Map.fetch!(opts_map, :source)

    svg =
      if String.starts_with?(String.trim_leading(source), "<"),
        do: source,
        else: icon_svg(source, Map.get(opts_map, :color, Color.rgb(0.05, 0.45, 0.48)))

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

  defp validate_style!(opts_map) do
    Enum.each(opts_map, &validate_style_entry!/1)
  end

  defp validate_style_entry!({:link, nil}), do: :ok

  defp validate_style_entry!({:link, uri}) when is_binary(uri) and byte_size(uri) > 0 do
    unless URI.parse(uri).scheme in ["https", "http", "mailto", "tel"],
      do: raise(ArgumentError, "unsupported visual link scheme")
  end

  defp validate_style_entry!({:link, _}),
    do: raise(ArgumentError, "visual link must be a nonempty URI")

  defp validate_style_entry!({key, value}) when key in @nonnegative_style_keys,
    do: nonnegative!(value, key)

  defp validate_style_entry!({:align, value}) when value in [:left, :center, :right], do: :ok
  defp validate_style_entry!({:align, _}), do: raise(ArgumentError, "invalid visual alignment")

  defp validate_style_entry!({:valign, value}) when value in [:top, :middle, :bottom, :stretch],
    do: :ok

  defp validate_style_entry!({:valign, _}),
    do: raise(ArgumentError, "invalid visual vertical alignment")

  defp validate_style_entry!({:justify, value}) when value in @justify_modes, do: :ok
  defp validate_style_entry!({:justify, _}), do: raise(ArgumentError, "invalid visual justify")

  defp validate_style_entry!({:border_style, value}) when value in @border_styles, do: :ok

  defp validate_style_entry!({:border_style, _}),
    do: raise(ArgumentError, "invalid visual border_style")

  defp validate_style_entry!({:opacity, value}), do: validate_opacity!(value)
  defp validate_style_entry!({:shadow, value}), do: validate_shadow!(value)
  defp validate_style_entry!({:background_gradient, value}), do: validate_gradient!(value)

  defp validate_style_entry!({side, value}) when side in @border_side_keys,
    do: validate_border_side!(value, side)

  defp validate_style_entry!({:flex_wrap, value}) when is_boolean(value), do: :ok

  defp validate_style_entry!({:flex_wrap, _}),
    do: raise(ArgumentError, "flex_wrap must be a boolean")

  defp validate_style_entry!({:breakable, value}) when is_boolean(value), do: :ok

  defp validate_style_entry!({:breakable, _}),
    do: raise(ArgumentError, "breakable must be a boolean")

  defp validate_style_entry!({:overflow, value})
       when value in [nil, :visible, :hidden, :auto, :clip],
       do: :ok

  defp validate_style_entry!({:overflow, _}),
    do: raise(ArgumentError, "invalid visual overflow")

  defp validate_style_entry!({:align_self, value})
       when value in [nil, :top, :center, :middle, :bottom, :stretch],
       do: :ok

  defp validate_style_entry!({:align_self, _}),
    do: raise(ArgumentError, "invalid visual align_self")

  defp validate_style_entry!(_other), do: :ok

  defp resolve_padding!(opts_map) do
    if has_padding_override?(opts_map) do
      resolve_overridden_padding!(opts_map)
    else
      fast_base_padding!(Map.get(opts_map, :padding, 0))
    end
  end

  defp has_padding_override?(opts_map) do
    is_map_key(opts_map, :padding_x) or is_map_key(opts_map, :padding_y) or
      is_map_key(opts_map, :padding_top) or is_map_key(opts_map, :padding_right) or
      is_map_key(opts_map, :padding_bottom) or is_map_key(opts_map, :padding_left)
  end

  defp fast_base_padding!(n) when is_number(n) and n >= 0, do: {n, n, n, n}

  defp fast_base_padding!({v, h}) when is_number(v) and v >= 0 and is_number(h) and h >= 0,
    do: {v, h, v, h}

  defp fast_base_padding!([v, h]) when is_number(v) and v >= 0 and is_number(h) and h >= 0,
    do: {v, h, v, h}

  defp fast_base_padding!(other), do: validate_padding_sides!(base_padding_value!(other))

  defp resolve_overridden_padding!(opts_map) do
    {t, r, b, l} =
      opts_map
      |> Map.get(:padding, 0)
      |> base_padding_value!()
      |> apply_axis_padding(opts_map)

    t = Map.get(opts_map, :padding_top, t)
    r = Map.get(opts_map, :padding_right, r)
    b = Map.get(opts_map, :padding_bottom, b)
    l = Map.get(opts_map, :padding_left, l)

    validate_padding_sides!({t, r, b, l})
  end

  defp validate_padding_sides!({t, r, b, l}) do
    {nonnegative!(t, :padding_top), nonnegative!(r, :padding_right),
     nonnegative!(b, :padding_bottom), nonnegative!(l, :padding_left)}
  end

  defp base_padding_value!(n) when is_number(n), do: {n, n, n, n}
  defp base_padding_value!({v, h}), do: {v, h, v, h}
  defp base_padding_value!([v, h]), do: {v, h, v, h}
  defp base_padding_value!({t, r, b, l}), do: {t, r, b, l}
  defp base_padding_value!([t, r, b, l]), do: {t, r, b, l}
  defp base_padding_value!(_), do: raise(ArgumentError, "invalid padding")

  defp apply_axis_padding({t, r, b, l}, opts_map) do
    {t, b} =
      case opts_map do
        %{padding_y: py} -> {py, py}
        _ -> {t, b}
      end

    {l, r} =
      case opts_map do
        %{padding_x: px} -> {px, px}
        _ -> {l, r}
      end

    {t, r, b, l}
  end

  defp resolve_column_widths!(opts_map, width, gap, count, children, doc) do
    case Map.fetch(opts_map, :column_widths) do
      :error ->
        List.duplicate((width - gap * (count - 1)) / count, count)

      {:ok, specs} ->
        unless is_list(specs) and length(specs) == count,
          do: raise(ArgumentError, "column_widths must match the column count")

        avail = width - gap * (count - 1)

        widths =
          specs
          |> Enum.map(&parse_column_width!(&1, avail))
          |> resolve_intrinsic_columns(children, count, avail, doc)
          |> fill_column_widths!(avail)

        if Enum.sum(widths) + gap * (count - 1) > width + 0.001,
          do: raise(ArgumentError, "columns and gaps exceed available width")

        widths
    end
  end

  defp resolve_intrinsic_columns(parsed, children, count, avail, doc) do
    if Enum.any?(parsed, &(&1 == :intrinsic)) do
      parsed
      |> Enum.with_index()
      |> Enum.map(fn
        {:intrinsic, col_idx} ->
          col_children = children |> Enum.drop(col_idx) |> Enum.take_every(count)
          {:fixed, measure_intrinsic_column_width(col_children, avail, doc)}

        {other, _col_idx} ->
          other
      end)
    else
      parsed
    end
  end

  defp measure_intrinsic_column_width([], avail, _doc), do: max(avail, 1.0)

  defp measure_intrinsic_column_width(col_children, avail, doc) do
    col_children
    |> Enum.map(fn child ->
      {w, _h, _placements} = measure_natural_child(child, avail, doc)
      w
    end)
    |> Enum.max(fn -> 1.0 end)
  end

  defp parse_column_width!(:fill, _avail), do: :fill
  defp parse_column_width!(:intrinsic, _avail), do: :intrinsic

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

  defp extended_decoration_map?(opts_map) do
    Map.get(opts_map, :border_style, :solid) != :solid or
      Map.get(opts_map, :opacity, 1.0) < 1.0 or
      not is_nil(Map.get(opts_map, :shadow)) or
      not is_nil(Map.get(opts_map, :background_gradient)) or
      not is_nil(Map.get(opts_map, :border_top)) or
      not is_nil(Map.get(opts_map, :border_right)) or
      not is_nil(Map.get(opts_map, :border_bottom)) or
      not is_nil(Map.get(opts_map, :border_left))
  end

  defp extended_decoration(page, x, y, width, height, opts_map) do
    radius = Map.get(opts_map, :border_radius, 0)
    opacity = Map.get(opts_map, :opacity, 1.0)

    page
    |> maybe_draw_shadow(x, y, width, height, radius, opts_map)
    |> draw_box_background(x, y, width, height, radius, opacity, opts_map)
    |> draw_box_borders(x, y, width, height, radius, opacity, opts_map)
  end

  defp maybe_draw_shadow(page, x, y, width, height, radius, opts_map) do
    case Map.get(opts_map, :shadow) do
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

  defp draw_box_background(page, x, y, width, height, radius, opacity, opts_map) do
    case Map.get(opts_map, :background_gradient) do
      nil ->
        case Map.get(opts_map, :background_color) do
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

  defp draw_box_borders(page, x, y, width, height, radius, opacity, opts_map) do
    per_side? =
      not is_nil(Map.get(opts_map, :border_top)) or
        not is_nil(Map.get(opts_map, :border_right)) or
        not is_nil(Map.get(opts_map, :border_bottom)) or
        not is_nil(Map.get(opts_map, :border_left))

    default_w = Map.get(opts_map, :border_width, 0)
    default_c = opts_map |> Map.get(:border_color, Color.gray(0.8)) |> apply_opacity(opacity)
    default_s = Map.get(opts_map, :border_style, :solid)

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
          Map.get(opts_map, key),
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

  defp contents_flex_wrap([], _width, _gap, _opts_map, _doc), do: {[], 0}

  defp contents_flex_wrap(children, width, gap, opts_map, doc) do
    row_gap = nonnegative!(Map.get(opts_map, :row_gap, gap), :row_gap)
    justify = Map.get(opts_map, :justify, :start)
    alignment = Map.get(opts_map, :valign, :top)

    measured =
      Enum.map(children, fn child ->
        {w, h, placements} = measure_natural_child(child, width, doc)

        %{
          width: w,
          height: h,
          placements: placements,
          align_self: Keyword.get(child.options, :align_self)
        }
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
        {%{
           x: x,
           y: y,
           width: item.width,
           height: item.height,
           placements: item.placements,
           align_self: item.align_self
         }, x + item.width + step_gap}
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

  defp split_anchored_children(kind, children) when kind in [:box, :column] and children != [] do
    if any_anchored_child?(children) do
      partition_anchored_children(children, [], [])
    else
      {children, []}
    end
  end

  defp split_anchored_children(_kind, children), do: {children, []}

  defp any_anchored_child?([]), do: false

  defp any_anchored_child?([child | rest]) do
    if anchored_child?(child), do: true, else: any_anchored_child?(rest)
  end

  defp partition_anchored_children([], flow_acc, anchored_acc) do
    {Enum.reverse(flow_acc), Enum.reverse(anchored_acc)}
  end

  defp partition_anchored_children([child | rest], flow_acc, anchored_acc) do
    if anchored_child?(child) do
      partition_anchored_children(rest, flow_acc, [child | anchored_acc])
    else
      partition_anchored_children(rest, [child | flow_acc], anchored_acc)
    end
  end

  defp anchored_child?(%Block{options: opts}), do: scan_anchored_opts(opts, :unset, :unset)

  defp scan_anchored_opts([], pos, anchor) do
    pos = if pos == :unset, do: :static, else: pos
    unless pos in [:static, :absolute], do: raise(ArgumentError, "invalid visual position")
    pos == :absolute or (anchor != :unset and not is_nil(anchor))
  end

  defp scan_anchored_opts(_rest, pos, anchor) when pos != :unset and anchor != :unset do
    unless pos in [:static, :absolute], do: raise(ArgumentError, "invalid visual position")
    pos == :absolute or not is_nil(anchor)
  end

  defp scan_anchored_opts([{:position, val} | rest], :unset, anchor),
    do: scan_anchored_opts(rest, val, anchor)

  defp scan_anchored_opts([{:anchor, val} | rest], pos, :unset),
    do: scan_anchored_opts(rest, pos, val)

  defp scan_anchored_opts([_other | rest], pos, anchor),
    do: scan_anchored_opts(rest, pos, anchor)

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
