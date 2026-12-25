defmodule PaperForge.Chart do
  @moduledoc """
  Native vector charts for top-left pages. Used by `PaperForge.Flow.chart/3`.

  Supports categorical vertical and horizontal bars (including grouped multi-series
  bars and rounded bar corners), single- and multi-series lines (with optional smooth
  monotone cubic Bezier curves and haloed data points), areas, scatter plots, pies,
  and donuts with optional center KPI callouts. Signed Cartesian data uses a shared
  linear scale including zero. Labels are shortened or sampled to fit; data points
  are never silently dropped.
  """
  alias PaperForge.{Color, Page, TextMetrics, TextWrapper, Theme}

  @types [
    :bar,
    :horizontal_bar,
    :stacked_bar,
    :stacked_horizontal_bar,
    :line,
    :area,
    :scatter,
    :pie,
    :donut,
    :sparkline
  ]
  @annotation_types [
    :bar,
    :horizontal_bar,
    :stacked_bar,
    :stacked_horizontal_bar,
    :line,
    :area,
    :scatter
  ]
  @annotation_styles [:dashed, :solid]
  @value_formatters [:currency, :percent, :compact]
  @palette [0x00887A, 0x176B87, 0xE8AD35, 0xE76554, 0x6653A5, 0x4A9BC3]
  @kappa 0.5522847498

  def render(page, series, options) do
    type = Keyword.get(options, :chart_type, :bar)
    options = apply_theme(options, type)
    validate!(page, series, options)
    box = box(options, type)
    page = background(page, box, options)
    {page, box} = titles(page, box, options)

    dispatch(page, series, box, type, options)
  end

  defp dispatch(page, [], box, _type, options), do: empty(page, box, "No data", options)

  defp dispatch(page, series, box, :sparkline, options),
    do: sparkline(page, series, box, options)

  defp dispatch(page, series, box, type, options) when type in [:pie, :donut],
    do: radial(page, series, box, type, options)

  defp dispatch(page, series, box, type, options) do
    cond do
      multi_series?(series) ->
        render_multi(page, normalize_multi(series), box, type, options)

      type in [:horizontal_bar, :stacked_horizontal_bar] ->
        horizontal_bar(page, series, box, options)

      true ->
        cartesian(page, series, box, type, options)
    end
  end

  defp validate!(page, series, options) do
    unless page.origin == :top_left, do: raise(ArgumentError, "charts require a top-left page")
    type = Keyword.get(options, :chart_type, :bar)
    unless type in @types, do: raise(ArgumentError, "unsupported chart type")

    validate_series!(series, type)
    validate_dimensions!(options)
    integer_range!(Keyword.get(options, :tick_count, 5), 2..10, :tick_count)
    integer_range!(Keyword.get(options, :value_decimals, 1), 0..6, :value_decimals)
    validate_ratio!(Keyword.get(options, :inner_radius, 0.55))
    validate_value_formatter!(Keyword.get(options, :value_formatter))
    validate_annotations!(Keyword.get(options, :annotations, []), type)

    unless is_boolean(Keyword.get(options, :smooth, false)),
      do: raise(ArgumentError, "chart smooth option must be a boolean")
  end

  defp validate_value_formatter!(nil), do: :ok
  defp validate_value_formatter!(fun) when is_function(fun, 1), do: :ok
  defp validate_value_formatter!(preset) when preset in @value_formatters, do: :ok

  defp validate_value_formatter!(other),
    do: raise(ArgumentError, "unsupported value_formatter: #{inspect(other)}")

  defp validate_annotations!(nil, _type), do: :ok
  defp validate_annotations!([], _type), do: :ok

  defp validate_annotations!(annotations, type) when is_list(annotations) do
    unless type in @annotation_types do
      raise ArgumentError, "annotations are not supported for #{type} charts"
    end

    Enum.each(annotations, &validate_annotation!/1)
  end

  defp validate_annotations!(_, _type),
    do: raise(ArgumentError, "annotations must be a list of maps")

  defp validate_annotation!(ann) when is_map(ann) do
    value = Map.get(ann, :value, Map.get(ann, "value"))
    style = Map.get(ann, :style, Map.get(ann, "style", :dashed))

    unless is_number(value), do: raise(ArgumentError, "annotation :value must be a number")

    unless style in @annotation_styles,
      do: raise(ArgumentError, "annotation :style must be :dashed or :solid")
  end

  defp validate_annotation!(_), do: raise(ArgumentError, "each annotation must be a map")

  defp validate_series!([], _type), do: :ok

  defp validate_series!(series, :sparkline) when is_list(series) do
    if Enum.all?(series, &is_number/1) or Enum.all?(series, &valid_pair?/1) do
      :ok
    else
      raise ArgumentError,
            "sparkline data must be a list of numbers or {label, numeric_value} pairs"
    end
  end

  defp validate_series!(series, type) when is_list(series) do
    cond do
      Enum.all?(series, &valid_pair?/1) ->
        :ok

      multi_series?(series) and type in [:pie, :donut] ->
        raise ArgumentError, "pie and donut charts require {label, numeric_value} pairs"

      multi_series?(series) ->
        :ok

      true ->
        raise ArgumentError,
              "chart data must be {label, numeric_value} pairs or multi-series maps"
    end
  end

  defp validate_series!(_, _type) do
    raise ArgumentError, "chart data must be {label, numeric_value} pairs or multi-series maps"
  end

  defp multi_series?([_ | _] = series), do: Enum.all?(series, &valid_series_map?/1)
  defp multi_series?(_), do: false

  defp valid_series_map?({name, data}),
    do: valid_label?(name) and is_list(data) and Enum.all?(data, &valid_pair?/1)

  defp valid_series_map?(%{name: name, data: data}),
    do: valid_label?(name) and is_list(data) and Enum.all?(data, &valid_pair?/1)

  defp valid_series_map?(%{"name" => name, "data" => data}),
    do: valid_label?(name) and is_list(data) and Enum.all?(data, &valid_pair?/1)

  defp valid_series_map?(_), do: false

  defp valid_pair?({label, value}), do: valid_label?(label) and is_number(value)
  defp valid_pair?(_), do: false

  defp valid_label?(label), do: is_binary(label) or is_number(label)

  defp normalize_multi(series) do
    Enum.map(series, fn
      {name, data} ->
        %{name: to_string(name), data: data, color: nil}

      %{name: name, data: data} = entry ->
        %{name: to_string(name), data: data, color: Map.get(entry, :color)}

      %{"name" => name, "data" => data} = entry ->
        %{name: to_string(name), data: data, color: Map.get(entry, "color")}
    end)
  end

  defp validate_dimensions!(options) do
    for key <- [:width, :height], do: positive!(Keyword.fetch!(options, key), key)

    for {key, default} <- [
          chart_padding: 12,
          gap: 12,
          point_radius: 3,
          line_width: 2,
          title_gap: 8,
          legend_gap: 8,
          bar_radius: 3,
          border_width: 0.75,
          border_radius: 0
        ],
        do: nonnegative!(Keyword.get(options, key, default), key)

    for {key, default} <- [
          label_size: 8,
          value_size: 8,
          title_size: 14,
          subtitle_size: 8,
          legend_size: 8,
          legend_marker_size: 7
        ],
        do: positive!(Keyword.get(options, key, default), key)
  end

  defp positive!(value, _) when is_number(value) and value > 0, do: :ok
  defp positive!(_, key), do: raise(ArgumentError, "chart #{key} must be positive")
  defp nonnegative!(value, _) when is_number(value) and value >= 0, do: :ok
  defp nonnegative!(_, key), do: raise(ArgumentError, "chart #{key} must be non-negative")

  defp integer_range!(value, range, key) do
    unless is_integer(value) and value in range,
      do: raise(ArgumentError, "#{key} must be between #{range.first} and #{range.last}")
  end

  defp validate_ratio!(ratio) when is_number(ratio) and ratio > 0 and ratio < 1, do: :ok
  defp validate_ratio!(_), do: raise(ArgumentError, "inner_radius must be between 0 and 1")

  defp box(options, type) do
    default_padding = if type == :sparkline, do: 2, else: 12
    padding = Keyword.get(options, :chart_padding, default_padding)

    box = %{
      x: Keyword.get(options, :x, 0) + padding,
      y: Keyword.get(options, :y, 0) + padding,
      w: Keyword.fetch!(options, :width) - 2 * padding,
      h: Keyword.fetch!(options, :height) - 2 * padding
    }

    ensure_space!(box, type)
    box
  end

  defp ensure_space!(box, :sparkline) do
    if box.w < 4 or box.h < 4,
      do: raise(ArgumentError, "sparkline is too small for its padding")
  end

  defp ensure_space!(box, _type), do: ensure_space!(box)

  defp ensure_space!(%{w: w, h: h}) do
    if w < 16 or h < 16,
      do: raise(ArgumentError, "chart is too small for its padding, title and labels")
  end

  defp background(page, _box, options) do
    fill_color = Keyword.get(options, :background_color)
    border_color = Keyword.get(options, :border_color)

    if is_nil(fill_color) and is_nil(border_color) do
      page
    else
      draw_background(page, fill_color, border_color, options)
    end
  end

  defp draw_background(page, fill_color, border_color, options) do
    x = Keyword.get(options, :x, 0)
    y = Keyword.get(options, :y, 0)
    w = options[:width]
    h = options[:height]
    radius = Keyword.get(options, :border_radius, 0)

    draw_opts = [
      fill: not is_nil(fill_color),
      stroke: not is_nil(border_color),
      fill_color: fill_color || Color.white(),
      stroke_color: border_color || Color.black(),
      line_width: Keyword.get(options, :border_width, 0.75)
    ]

    if is_number(radius) and radius > 0 do
      Page.path(page, chart_rounded_rect(x, y, w, h, min(radius, min(w, h) / 2)), draw_opts)
    else
      Page.rectangle(page, [x: x, y: y, width: w, height: h] ++ draw_opts)
    end
  end

  defp chart_rounded_rect(x, y, w, h, r) do
    k = @kappa * r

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

  defp titles(page, box, options) do
    Enum.reduce([:title, :subtitle], {page, box}, fn key, {current, area} ->
      render_title(current, area, key, Keyword.get(options, key), options)
    end)
  end

  defp render_title(page, box, _, nil, _), do: {page, box}

  defp render_title(page, box, key, text, options) do
    size =
      if key == :title,
        do: Keyword.get(options, :title_size, 14),
        else: Keyword.get(options, :subtitle_size, Keyword.get(options, :label_size, 8))

    font =
      if key == :title,
        do: Keyword.get(options, :title_font, :helvetica_bold),
        else: Keyword.get(options, :subtitle_font, :helvetica)

    lines = TextWrapper.wrap(to_string(text), width: box.w, size: size, font: font)
    height = length(lines) * size * 1.3 + Keyword.get(options, :title_gap, 8)
    next = %{box | y: box.y + height, h: box.h - height}
    ensure_space!(next)

    {Page.text_box(page, Enum.join(lines, "\n"),
       x: box.x,
       y: box.y + size,
       width: box.w,
       size: size,
       line_height: size * 1.3,
       font: font,
       color: label_color(options)
     ), next}
  end

  # Single-series vertical Cartesian charts (:bar, :line, :area, :scatter)

  defp cartesian(page, series, box, type, options) do
    values = Enum.map(series, &elem(&1, 1)) ++ annotation_scale_values(options)
    {low, high, ticks, options} = prepare_scale(values, options)
    plot = vertical_plot(box, ticks, low, options)
    project = fn value -> plot.y + plot.h * (high - value) / (high - low) end
    page = axes(page, plot, ticks, project, options)
    slot = plot.w / length(series)
    gap = min(Keyword.get(options, :gap, 12), slot * 0.4)
    bar_width = slot - gap
    colors = colors(options)

    points =
      series
      |> Enum.with_index()
      |> Enum.map(fn {{label, value}, index} ->
        %{
          x: plot.x + slot * (index + 0.5),
          y: project.(value),
          label: to_string(label),
          value: value,
          index: index
        }
      end)

    page =
      page
      |> draw_data(points, type, project.(0), bar_width, colors, options)
      |> draw_annotations(plot, project, :vertical, options)

    labels(page, points, plot, slot, options)
  end

  defp vertical_plot(box, ticks, low, options) do
    size = Keyword.get(options, :label_size, 8)
    axis? = Keyword.get(options, :show_axes, true)

    axis_width =
      if axis?, do: Enum.max(Enum.map(ticks, &text_width(number(&1, options), size))) + 9, else: 0

    value_space =
      if Keyword.get(options, :show_values, true),
        do: Keyword.get(options, :value_size, 8) + 7,
        else: 4

    plot = %{
      x: box.x + axis_width,
      y: box.y + value_space,
      w: box.w - axis_width,
      h: box.h - size * 1.8 - 4 - value_space - if(low < 0, do: value_space, else: 0),
      label_y: box.y + box.h - 2
    }

    ensure_space!(plot)
    plot
  end

  # Single-series Horizontal Bar Chart (:horizontal_bar)

  defp horizontal_bar(page, series, box, options) do
    values = Enum.map(series, &elem(&1, 1))

    {low, high, ticks, options} =
      prepare_scale(values ++ annotation_scale_values(options), options)

    categories = Enum.map(series, fn {label, _} -> to_string(label) end)
    {plot, cat_width} = horizontal_plot(box, categories, values, low, options)
    project_x = fn value -> plot.x + plot.w * (value - low) / (high - low) end
    zero_x = project_x.(0)
    page = horizontal_axes(page, plot, ticks, project_x, zero_x, options)

    slot = plot.h / length(series)
    gap = min(Keyword.get(options, :gap, 12), slot * 0.4)
    bar_h = slot - gap
    palette = colors(options)
    bar_radius = Keyword.get(options, :bar_radius, 3)

    page =
      series
      |> Enum.with_index()
      |> Enum.reduce(page, fn {{label, value}, i}, current ->
        cy = plot.y + slot * (i + 0.5)
        color = Enum.at(palette, rem(i, length(palette)))
        bar_x = project_x.(value)

        current
        |> draw_horizontal_bar(zero_x, bar_x, cy - bar_h / 2, bar_h, value, color, bar_radius)
        |> horizontal_category_label(to_string(label), box.x, cat_width, cy, options)
        |> horizontal_value_label(value, bar_x, cy, options)
      end)

    draw_annotations(page, plot, project_x, :horizontal, options)
  end

  defp horizontal_plot(box, categories, values, low, options) do
    size = Keyword.get(options, :label_size, 8)
    val_size = Keyword.get(options, :value_size, 8)
    axis? = Keyword.get(options, :show_axes, true)
    show_vals? = Keyword.get(options, :show_values, true)

    max_label_w = categories |> Enum.map(&text_width(&1, size)) |> Enum.max()
    cat_width = min(max(max_label_w + 10, 48), box.w * 0.38)

    max_val_w = values |> Enum.map(&text_width(number(&1, options), val_size)) |> Enum.max()
    right_space = if show_vals?, do: max_val_w + 8, else: 4
    left_space = if show_vals? and low < 0, do: max_val_w + 8, else: 0
    bottom_h = if axis?, do: size * 1.6 + 4, else: 0

    plot = %{
      x: box.x + cat_width + left_space,
      y: box.y,
      w: box.w - cat_width - left_space - right_space,
      h: box.h - bottom_h
    }

    ensure_space!(plot)
    {plot, cat_width}
  end

  defp horizontal_axes(page, plot, ticks, project_x, zero_x, options) do
    size = Keyword.get(options, :label_size, 8)
    grid_color = Keyword.get(options, :grid_color, Color.gray(0.88))
    axis_color = Keyword.get(options, :axis_color, Color.gray(0.55))
    show_grid? = Keyword.get(options, :show_grid, true)
    show_axes? = Keyword.get(options, :show_axes, true)

    page =
      Enum.reduce(ticks, page, fn value, current ->
        x = project_x.(value)

        current =
          if show_grid?,
            do:
              Page.line(current,
                x1: x,
                y1: plot.y,
                x2: x,
                y2: plot.y + plot.h,
                color: grid_color,
                width: 0.5
              ),
            else: current

        if show_axes?,
          do: horizontal_tick_label(current, value, x, plot, size, options),
          else: current
      end)

    if show_axes?,
      do:
        Page.line(page,
          x1: zero_x,
          y1: plot.y,
          x2: zero_x,
          y2: plot.y + plot.h,
          color: axis_color,
          width: 0.8
        ),
      else: page
  end

  defp horizontal_tick_label(page, value, x, plot, size, options) do
    text = number(value, options)
    w = max(text_width(text, size) + 4, 18)

    Page.text(page, text,
      x: x - w / 2,
      y: plot.y + plot.h + size + 3,
      width: w,
      align: :center,
      size: size,
      font: :helvetica,
      color: label_color(options)
    )
  end

  defp draw_horizontal_bar(page, _zero_x, _bar_x, _y, _h, 0, _color, _radius), do: page

  defp draw_horizontal_bar(page, zero_x, bar_x, y, h, value, color, radius) do
    x = min(zero_x, bar_x)
    w = abs(bar_x - zero_x)
    side = if value >= 0, do: :right, else: :left
    draw_bar_shape(page, x, y, w, h, color, side, radius)
  end

  defp horizontal_category_label(page, label, box_x, cat_width, cy, options) do
    size = Keyword.get(options, :label_size, 8)
    avail = max(cat_width - 8, 8)

    Page.text(page, shorten(label, avail, size),
      x: box_x,
      y: cy + size * 0.35,
      width: avail,
      align: :right,
      size: size,
      font: :helvetica,
      color: label_color(options)
    )
  end

  defp horizontal_value_label(page, value, bar_x, cy, options) do
    if Keyword.get(options, :show_values, true) do
      size = Keyword.get(options, :value_size, 8)
      text = number(value, options)
      w = text_width(text, size) + 2
      {x, align} = if value >= 0, do: {bar_x + 5, :left}, else: {bar_x - w - 5, :right}

      Page.text(page, text,
        x: x,
        y: cy + size * 0.35,
        width: w,
        align: align,
        size: size,
        font: :helvetica,
        color: label_color(options)
      )
    else
      page
    end
  end

  # Multi-Series Charts (grouped :bar, grouped :horizontal_bar, multi :line / :area / :scatter)

  defp render_multi(page, series_list, box, type, options) do
    if Enum.all?(series_list, &(&1.data == [])) do
      empty(page, box, "No data", options)
    else
      palette = colors(options)
      series_list = assign_series_colors(series_list, palette)
      {page, box} = maybe_series_legend(page, series_list, box, options)

      case type do
        :horizontal_bar -> multi_horizontal_bar(page, series_list, box, options)
        :stacked_horizontal_bar -> stacked_horizontal_bar(page, series_list, box, options)
        :stacked_bar -> stacked_bar(page, series_list, box, options)
        _ -> multi_cartesian(page, series_list, box, type, options)
      end
    end
  end

  defp assign_series_colors(series_list, palette) do
    series_list
    |> Enum.with_index()
    |> Enum.map(fn {entry, i} ->
      color = entry.color || Enum.at(palette, rem(i, length(palette)))
      %{entry | color: color}
    end)
  end

  defp maybe_series_legend(page, series_list, box, options) do
    if Keyword.get(options, :show_legend, true) do
      draw_series_legend(page, series_list, box, options)
    else
      {page, box}
    end
  end

  defp draw_series_legend(page, series_list, box, options) do
    size = Keyword.get(options, :legend_size, Keyword.get(options, :label_size, 8))
    marker = Keyword.get(options, :legend_marker_size, 7)
    gap = Keyword.get(options, :legend_gap, 8)
    item_gap = max(gap, 10)

    items =
      Enum.map(series_list, fn s ->
        w = marker + 4 + text_width(s.name, size)
        %{name: s.name, color: s.color, width: w}
      end)

    rows = wrap_legend_items(items, box.w, item_gap)
    row_h = max(size * 1.3, marker) + 4
    total_h = length(rows) * row_h + 4
    next = %{box | y: box.y + total_h, h: box.h - total_h}
    ensure_space!(next)

    page =
      rows
      |> Enum.with_index()
      |> Enum.reduce(page, fn {row, r_idx}, current ->
        y = box.y + r_idx * row_h
        draw_legend_row(current, row, box, y, size, marker, item_gap, options)
      end)

    {page, next}
  end

  defp wrap_legend_items(items, max_w, item_gap) do
    {rows, current_row, _} =
      Enum.reduce(items, {[], [], 0}, fn item, {rows, row, row_w} ->
        added = if row == [], do: item.width, else: item_gap + item.width

        if row != [] and row_w + added > max_w do
          {[Enum.reverse(row) | rows], [item], item.width}
        else
          {rows, [item | row], row_w + added}
        end
      end)

    rows = if current_row == [], do: rows, else: [Enum.reverse(current_row) | rows]
    Enum.reverse(rows)
  end

  defp draw_legend_row(page, row, box, y, size, marker, item_gap, options) do
    row_w =
      Enum.sum(Enum.map(row, & &1.width)) + max(length(row) - 1, 0) * item_gap

    start_x = max(box.x, box.x + box.w - row_w)

    {page, _} =
      Enum.reduce(row, {page, start_x}, fn item, {current, x} ->
        text_w = max(item.width - marker - 4, 8)

        current =
          current
          |> Page.rectangle(
            x: x,
            y: y + max((size - marker) / 2, 0),
            width: marker,
            height: marker,
            fill: true,
            stroke: false,
            fill_color: item.color
          )
          |> Page.text(item.name,
            x: x + marker + 4,
            y: y + size,
            width: text_w,
            align: :left,
            size: size,
            font: :helvetica,
            color: label_color(options)
          )

        {current, x + item.width + item_gap}
      end)

    page
  end

  defp multi_cartesian(page, series_list, box, type, options) do
    categories = ordered_categories(series_list)
    values = for(s <- series_list, {_, v} <- s.data, do: v) ++ annotation_scale_values(options)
    {low, high, ticks, options} = prepare_scale(values, options)

    show_vals_default = type == :bar
    opts = Keyword.put_new(options, :show_values, show_vals_default)
    plot = vertical_plot(box, ticks, low, opts)
    project = fn value -> plot.y + plot.h * (high - value) / (high - low) end
    page = axes(page, plot, ticks, project, opts)
    slot = plot.w / length(categories)
    zero = project.(0)

    page =
      if type == :bar do
        draw_grouped_bars(page, series_list, categories, plot, slot, zero, project, opts)
      else
        ctx = %{plot: plot, slot: slot, zero: zero, project: project, type: type}
        draw_multi_lines(page, series_list, categories, ctx, opts)
      end

    page
    |> draw_annotations(plot, project, :vertical, opts)
    |> draw_category_labels(categories, plot, slot, opts)
  end

  defp draw_grouped_bars(page, series_list, categories, plot, slot, zero, project, options) do
    s_count = length(series_list)
    group_gap = min(Keyword.get(options, :gap, 12), slot * 0.4)
    group_w = slot - group_gap
    intra_gap = if s_count > 1, do: min(3, group_w / (s_count * 4)), else: 0
    bar_w = (group_w - intra_gap * (s_count - 1)) / s_count
    bar_radius = Keyword.get(options, :bar_radius, 3)

    series_maps =
      Enum.map(series_list, fn s ->
        Map.new(s.data, fn {k, v} -> {to_string(k), v} end)
      end)

    categories
    |> Enum.with_index()
    |> Enum.reduce(page, fn {cat, c_idx}, current ->
      group_left = plot.x + slot * c_idx + group_gap / 2

      series_list
      |> Enum.zip(series_maps)
      |> Enum.with_index()
      |> Enum.reduce(current, fn {{s, data_map}, s_idx}, acc ->
        value = Map.get(data_map, cat)

        geom = %{
          bx: group_left + s_idx * (bar_w + intra_gap),
          bw: bar_w,
          zero: zero,
          project: project,
          radius: bar_radius
        }

        draw_grouped_bar_item(acc, value, geom, s.color, options)
      end)
    end)
  end

  defp draw_grouped_bar_item(page, nil, _geom, _color, _options), do: page
  defp draw_grouped_bar_item(page, 0, _geom, _color, _options), do: page

  defp draw_grouped_bar_item(page, value, geom, color, options) do
    py = geom.project.(value)
    side = if value >= 0, do: :top, else: :bottom

    page
    |> draw_bar_shape(
      geom.bx,
      min(geom.zero, py),
      geom.bw,
      abs(geom.zero - py),
      color,
      side,
      geom.radius
    )
    |> grouped_bar_value_label(value, geom.bx, geom.bw, py, options)
  end

  defp grouped_bar_value_label(page, value, bx, bw, py, options) do
    if Keyword.get(options, :show_values, true) do
      draw_grouped_value(page, value, bx, bw, py, options)
    else
      page
    end
  end

  defp draw_grouped_value(page, value, bx, bw, py, options) do
    size = Keyword.get(options, :value_size, 8)
    text = number(value, options)
    tw = text_width(text, size)

    if tw <= bw + 4 do
      y = if value < 0, do: py + size + 4, else: py - 4

      Page.text(page, text,
        x: bx + bw / 2 - max(tw, bw) / 2,
        y: y,
        width: max(tw, bw),
        align: :center,
        size: size,
        font: :helvetica,
        color: label_color(options)
      )
    else
      page
    end
  end

  defp draw_multi_lines(page, series_list, categories, ctx, options) do
    cat_index = categories |> Enum.with_index() |> Map.new()
    smooth? = Keyword.get(options, :smooth, false)

    series_points =
      Enum.map(series_list, fn s ->
        pts =
          s.data
          |> Enum.map(fn {label, value} ->
            idx = Map.fetch!(cat_index, to_string(label))

            %{
              x: ctx.plot.x + ctx.slot * (idx + 0.5),
              y: ctx.project.(value),
              value: value,
              index: idx
            }
          end)
          |> Enum.sort_by(& &1.index)

        {s, pts}
      end)

    page =
      if ctx.type == :area do
        Enum.reduce(series_points, page, fn {s, pts}, current ->
          draw_area_fill(current, pts, ctx.zero, smooth?, series_area_fill(s.color, options))
        end)
      else
        page
      end

    page =
      if ctx.type in [:line, :area] do
        Enum.reduce(series_points, page, fn {s, pts}, current ->
          draw_line_stroke(current, pts, smooth?, s.color, options)
        end)
      else
        page
      end

    radius = min(Keyword.get(options, :point_radius, 3), ctx.slot / 3)
    halo? = ctx.type in [:line, :area]

    Enum.reduce(series_points, page, fn {s, pts}, current ->
      current
      |> draw_points(pts, radius, s.color, halo?, options)
      |> maybe_multi_point_values(pts, ctx.plot, ctx.slot, options)
    end)
  end

  defp maybe_multi_point_values(page, pts, plot, slot, options) do
    if Keyword.get(options, :show_values, false) do
      size = Keyword.get(options, :value_size, 8)

      val_w =
        pts |> Enum.map(&text_width(number(&1.value, options), size)) |> Enum.max(fn -> 0 end)

      step = max(ceil((val_w + 6) / slot), 1)

      Enum.reduce(pts, page, fn p, current ->
        value_label(current, p, plot, slot, step, val_w, size, options)
      end)
    else
      page
    end
  end

  defp multi_horizontal_bar(page, series_list, box, options) do
    categories = ordered_categories(series_list)
    values = for s <- series_list, {_, v} <- s.data, do: v

    {low, high, ticks, options} =
      prepare_scale(values ++ annotation_scale_values(options), options)

    {plot, cat_width} = horizontal_plot(box, categories, values, low, options)
    project_x = fn value -> plot.x + plot.w * (value - low) / (high - low) end
    zero_x = project_x.(0)
    page = horizontal_axes(page, plot, ticks, project_x, zero_x, options)

    slot = plot.h / length(categories)
    s_count = length(series_list)
    group_gap = min(Keyword.get(options, :gap, 12), slot * 0.4)
    group_h = slot - group_gap
    intra_gap = if s_count > 1, do: min(2.5, group_h / (s_count * 4)), else: 0
    bar_h = (group_h - intra_gap * (s_count - 1)) / s_count
    bar_radius = Keyword.get(options, :bar_radius, 3)

    series_maps =
      Enum.map(series_list, fn s ->
        Map.new(s.data, fn {k, v} -> {to_string(k), v} end)
      end)

    page =
      categories
      |> Enum.with_index()
      |> Enum.reduce(page, fn {cat, c_idx}, current ->
        group_top = plot.y + slot * c_idx + group_gap / 2
        cy = plot.y + slot * (c_idx + 0.5)
        current = horizontal_category_label(current, cat, box.x, cat_width, cy, options)

        series_list
        |> Enum.zip(series_maps)
        |> Enum.with_index()
        |> Enum.reduce(current, fn {{s, data_map}, s_idx}, acc ->
          geom = %{
            zero_x: zero_x,
            project_x: project_x,
            by: group_top + s_idx * (bar_h + intra_gap),
            bar_h: bar_h,
            radius: bar_radius
          }

          draw_multi_horizontal_item(acc, Map.get(data_map, cat), geom, s.color, options)
        end)
      end)

    draw_annotations(page, plot, project_x, :horizontal, options)
  end

  defp draw_multi_horizontal_item(page, nil, _geom, _color, _options), do: page

  defp draw_multi_horizontal_item(page, value, geom, color, options) do
    bar_x = geom.project_x.(value)

    page
    |> draw_horizontal_bar(geom.zero_x, bar_x, geom.by, geom.bar_h, value, color, geom.radius)
    |> horizontal_value_label(value, bar_x, geom.by + geom.bar_h / 2, options)
  end

  defp ordered_categories(series_list) do
    series_list
    |> Enum.flat_map(fn s -> Enum.map(s.data, fn {label, _} -> to_string(label) end) end)
    |> Enum.uniq()
  end

  # Stacked Bar Charts (:stacked_bar, :stacked_horizontal_bar)

  defp stacked_bar(page, series_list, box, options) do
    categories = ordered_categories(series_list)
    series_maps = series_value_maps(series_list)
    bounds = category_stack_bounds(categories, series_maps)
    stack_vals = Enum.flat_map(bounds, fn {pos, neg} -> [pos, neg] end)

    {low, high, ticks, opts} =
      prepare_scale(stack_vals ++ annotation_scale_values(options), options)

    opts = Keyword.put_new(opts, :show_values, true)
    plot = vertical_plot(box, ticks, low, opts)
    project = fn value -> plot.y + plot.h * (high - value) / (high - low) end
    page = axes(page, plot, ticks, project, opts)

    slot = plot.w / length(categories)
    gap = min(Keyword.get(opts, :gap, 12), slot * 0.4)
    bar_w = slot - gap
    bar_radius = Keyword.get(opts, :bar_radius, 3)

    page =
      categories
      |> Enum.zip(bounds)
      |> Enum.with_index()
      |> Enum.reduce(page, fn {{cat, {pos_total, neg_total}}, c_idx}, current ->
        bx = plot.x + slot * c_idx + gap / 2
        segments = stack_segments(series_list, series_maps, cat, :vertical)

        current
        |> draw_vertical_stack(segments, bx, bar_w, project, bar_radius)
        |> maybe_stack_vertical_totals(pos_total, neg_total, bx, bar_w, project, opts)
      end)

    page
    |> draw_annotations(plot, project, :vertical, opts)
    |> draw_category_labels(categories, plot, slot, opts)
  end

  defp stacked_horizontal_bar(page, series_list, box, options) do
    categories = ordered_categories(series_list)
    series_maps = series_value_maps(series_list)
    bounds = category_stack_bounds(categories, series_maps)
    stack_vals = Enum.flat_map(bounds, fn {pos, neg} -> [pos, neg] end)

    {low, high, ticks, opts} =
      prepare_scale(stack_vals ++ annotation_scale_values(options), options)

    {plot, cat_width} = horizontal_plot(box, categories, stack_vals, low, opts)
    project_x = fn value -> plot.x + plot.w * (value - low) / (high - low) end
    zero_x = project_x.(0)
    page = horizontal_axes(page, plot, ticks, project_x, zero_x, opts)

    slot = plot.h / length(categories)
    gap = min(Keyword.get(opts, :gap, 12), slot * 0.4)
    bar_h = slot - gap
    bar_radius = Keyword.get(opts, :bar_radius, 3)

    page =
      categories
      |> Enum.zip(bounds)
      |> Enum.with_index()
      |> Enum.reduce(page, fn {{cat, {pos_total, neg_total}}, c_idx}, current ->
        cy = plot.y + slot * (c_idx + 0.5)
        by = cy - bar_h / 2
        segments = stack_segments(series_list, series_maps, cat, :horizontal)

        current
        |> horizontal_category_label(cat, box.x, cat_width, cy, opts)
        |> draw_horizontal_stack(segments, by, bar_h, project_x, bar_radius)
        |> maybe_stack_horizontal_totals(pos_total, neg_total, cy, project_x, opts)
      end)

    draw_annotations(page, plot, project_x, :horizontal, opts)
  end

  defp series_value_maps(series_list) do
    Enum.map(series_list, fn s ->
      Map.new(s.data, fn {k, v} -> {to_string(k), v} end)
    end)
  end

  defp category_stack_bounds(categories, series_maps) do
    Enum.map(categories, fn cat ->
      Enum.reduce(series_maps, {0, 0}, &accumulate_bound(Map.get(&1, cat, 0), &2))
    end)
  end

  defp accumulate_bound(val, {pos, neg}) when val >= 0, do: {pos + val, neg}
  defp accumulate_bound(val, {pos, neg}), do: {pos, neg + val}

  defp stack_segments(series_list, series_maps, cat, orientation) do
    {pos_side, neg_side} = if orientation == :vertical, do: {:top, :bottom}, else: {:right, :left}

    {pos_segs, neg_segs, _pos_acc, _neg_acc} =
      series_list
      |> Enum.zip(series_maps)
      |> Enum.reduce({[], [], 0, 0}, fn {s, data_map}, {pos, neg, p_acc, n_acc} ->
        accumulate_segment(Map.get(data_map, cat, 0), s.color, pos, neg, p_acc, n_acc)
      end)

    tag_outermost(pos_segs, pos_side) ++ tag_outermost(neg_segs, neg_side)
  end

  defp accumulate_segment(val, color, pos, neg, p_acc, n_acc) when val > 0 do
    seg = %{from: p_acc, to: p_acc + val, color: color}
    {[seg | pos], neg, p_acc + val, n_acc}
  end

  defp accumulate_segment(val, color, pos, neg, p_acc, n_acc) when val < 0 do
    seg = %{from: n_acc, to: n_acc + val, color: color}
    {pos, [seg | neg], p_acc, n_acc + val}
  end

  defp accumulate_segment(_val, _color, pos, neg, p_acc, n_acc), do: {pos, neg, p_acc, n_acc}

  defp tag_outermost([], _side), do: []

  defp tag_outermost([outer | rest], side) do
    [Map.put(outer, :side, side) | Enum.map(rest, &Map.put(&1, :side, :none))]
    |> Enum.reverse()
  end

  defp draw_vertical_stack(page, segments, bx, bar_w, project, bar_radius) do
    Enum.reduce(segments, page, fn seg, acc ->
      y1 = project.(seg.from)
      y2 = project.(seg.to)
      draw_bar_shape(acc, bx, min(y1, y2), bar_w, abs(y2 - y1), seg.color, seg.side, bar_radius)
    end)
  end

  defp draw_horizontal_stack(page, segments, by, bar_h, project_x, bar_radius) do
    Enum.reduce(segments, page, fn seg, acc ->
      x1 = project_x.(seg.from)
      x2 = project_x.(seg.to)
      draw_bar_shape(acc, min(x1, x2), by, abs(x2 - x1), bar_h, seg.color, seg.side, bar_radius)
    end)
  end

  defp maybe_stack_vertical_totals(page, pos_total, neg_total, bx, bar_w, project, opts) do
    if Keyword.get(opts, :show_values, true) do
      page
      |> maybe_stack_v_label(pos_total, neg_total == 0, bx, bar_w, project, opts)
      |> maybe_stack_v_label(neg_total, false, bx, bar_w, project, opts)
    else
      page
    end
  end

  defp maybe_stack_v_label(page, 0, false, _bx, _bar_w, _project, _opts), do: page

  defp maybe_stack_v_label(page, value, _force?, bx, bar_w, project, opts) do
    draw_grouped_value(page, value, bx, bar_w, project.(value), opts)
  end

  defp maybe_stack_horizontal_totals(page, pos_total, neg_total, cy, project_x, opts) do
    if Keyword.get(opts, :show_values, true) do
      page
      |> maybe_stack_h_label(pos_total, neg_total == 0, cy, project_x, opts)
      |> maybe_stack_h_label(neg_total, false, cy, project_x, opts)
    else
      page
    end
  end

  defp maybe_stack_h_label(page, 0, false, _cy, _project_x, _opts), do: page

  defp maybe_stack_h_label(page, value, _force?, cy, project_x, opts) do
    horizontal_value_label(page, value, project_x.(value), cy, opts)
  end

  # Sparkline (:sparkline)

  defp sparkline(page, series, box, options) do
    values =
      Enum.map(series, fn
        {_label, v} -> v
        v -> v
      end)

    color = hd(colors(options))
    smooth? = Keyword.get(options, :smooth, false)
    fill? = Keyword.get(options, :fill, false)
    endpoint? = Keyword.get(options, :endpoint_dot, false)
    dot_r = Keyword.get(options, :point_radius, min(max(box.h * 0.12, 1.5), 3.0))
    pad_x = if endpoint?, do: dot_r, else: 0
    pad_y = min(max(dot_r, 1.0), box.h * 0.15)
    points = sparkline_points(values, box, pad_x, pad_y)
    spark_opts = Keyword.put_new(options, :line_width, 1.25)

    page =
      if fill? and length(points) > 1 do
        draw_area_fill(page, points, box.y + box.h, smooth?, series_area_fill(color, options))
      else
        page
      end

    page = draw_line_stroke(page, points, smooth?, color, spark_opts)

    if endpoint? and points != [] do
      last = List.last(points)

      Page.circle(page,
        x: last.x,
        y: last.y,
        radius: dot_r,
        fill: true,
        stroke: false,
        fill_color: color
      )
    else
      page
    end
  end

  defp sparkline_points([_val], box, _pad_x, _pad_y) do
    [%{x: box.x + box.w / 2, y: box.y + box.h / 2}]
  end

  defp sparkline_points(values, box, pad_x, pad_y) do
    min_v = Enum.min(values)
    max_v = Enum.max(values)
    span = max_v - min_v
    inner_w = max(box.w - 2 * pad_x, 1)
    inner_h = max(box.h - 2 * pad_y, 1)
    count = length(values)

    values
    |> Enum.with_index()
    |> Enum.map(fn {v, idx} ->
      x = box.x + pad_x + inner_w * idx / (count - 1)
      y = if span == 0, do: box.y + box.h / 2, else: box.y + pad_y + inner_h * (max_v - v) / span
      %{x: x, y: y}
    end)
  end

  # Annotations (Reference / Threshold Lines)

  defp annotation_scale_values(options) do
    if Keyword.has_key?(options, :y_min) or Keyword.has_key?(options, :y_max) do
      []
    else
      options |> normalize_annotations() |> Enum.map(& &1.value)
    end
  end

  defp normalize_annotations(options) do
    options
    |> Keyword.get(:annotations, [])
    |> List.wrap()
    |> Enum.map(fn ann ->
      %{
        value: Map.get(ann, :value, Map.get(ann, "value")),
        label: Map.get(ann, :label, Map.get(ann, "label")),
        color: Map.get(ann, :color, Map.get(ann, "color")) || Color.gray(0.35),
        style: Map.get(ann, :style, Map.get(ann, "style", :dashed))
      }
    end)
  end

  defp draw_annotations(page, plot, project, orientation, options) do
    options
    |> normalize_annotations()
    |> Enum.reduce(page, fn ann, current ->
      draw_annotation(current, ann, plot, project, orientation, options)
    end)
  end

  defp draw_annotation(page, ann, plot, project, :vertical, options) do
    y = project.(ann.value)

    if y >= plot.y - 0.5 and y <= plot.y + plot.h + 0.5 do
      page
      |> draw_ref_line(plot.x, y, plot.x + plot.w, y, ann.color, ann.style)
      |> draw_h_annotation_label(ann.label, ann.color, plot, y, options)
    else
      page
    end
  end

  defp draw_annotation(page, ann, plot, project_x, :horizontal, options) do
    x = project_x.(ann.value)

    if x >= plot.x - 0.5 and x <= plot.x + plot.w + 0.5 do
      page
      |> draw_ref_line(x, plot.y, x, plot.y + plot.h, ann.color, ann.style)
      |> draw_v_annotation_label(ann.label, ann.color, plot, x, options)
    else
      page
    end
  end

  defp draw_ref_line(page, x1, y1, x2, y2, color, :solid) do
    Page.line(page, x1: x1, y1: y1, x2: x2, y2: y2, color: color, width: 1.0)
  end

  defp draw_ref_line(page, x1, y1, x2, y2, color, :dashed) do
    dx = x2 - x1
    dy = y2 - y1
    len = :math.sqrt(dx * dx + dy * dy)

    if len <= 0 do
      page
    else
      draw_dash_segments(page, {x1, y1, dx / len, dy / len, len}, 0.0, color)
    end
  end

  defp draw_dash_segments(page, {_x1, _y1, _ux, _uy, len}, pos, _color) when pos >= len, do: page

  defp draw_dash_segments(page, {x1, y1, ux, uy, len} = geom, pos, color) do
    seg_end = min(pos + 4.0, len)

    page =
      Page.line(page,
        x1: x1 + ux * pos,
        y1: y1 + uy * pos,
        x2: x1 + ux * seg_end,
        y2: y1 + uy * seg_end,
        color: color,
        width: 1.0
      )

    draw_dash_segments(page, geom, pos + 7.0, color)
  end

  defp draw_h_annotation_label(page, nil, _color, _plot, _y, _options), do: page
  defp draw_h_annotation_label(page, "", _color, _plot, _y, _options), do: page

  defp draw_h_annotation_label(page, label, color, plot, y, options) do
    text = to_string(label)
    size = max(Keyword.get(options, :label_size, 8) - 1, 6.5)
    tw = text_width(text, size)
    lx = max(plot.x + 2, plot.x + plot.w - tw - 4)
    ly = if y - size - 2 >= plot.y, do: y - 3, else: y + size + 2

    Page.text(page, text,
      x: lx,
      y: ly,
      width: tw + 2,
      align: :right,
      size: size,
      font: :helvetica,
      color: color
    )
  end

  defp draw_v_annotation_label(page, nil, _color, _plot, _x, _options), do: page
  defp draw_v_annotation_label(page, "", _color, _plot, _x, _options), do: page

  defp draw_v_annotation_label(page, label, color, plot, x, options) do
    text = to_string(label)
    size = max(Keyword.get(options, :label_size, 8) - 1, 6.5)
    tw = text_width(text, size)
    lx = if x + 3 + tw <= plot.x + plot.w, do: x + 3, else: max(plot.x, x - tw - 3)

    Page.text(page, text,
      x: lx,
      y: plot.y + size + 2,
      width: tw + 2,
      align: :left,
      size: size,
      font: :helvetica,
      color: color
    )
  end

  # Scale & Axes

  defp prepare_scale(values, options) do
    {low, high, ticks} = scale_values(values, options)
    interval = Enum.at(ticks, 1, high) - hd(ticks)
    decimals = min(max(ceil(-:math.log10(interval)) + 1, 1), 6)
    {low, high, ticks, Keyword.put_new(options, :value_decimals, decimals)}
  end

  defp scale_values(values, options) do
    minimum = min(Enum.min(values), 0)
    maximum = max(Enum.max(values), 0)
    span = if minimum == maximum, do: 1, else: maximum - minimum
    step = nice_step(span / (Keyword.get(options, :tick_count, 5) - 1))
    low = Keyword.get(options, :y_min, Float.floor(minimum / step) * step)

    high =
      Keyword.get(
        options,
        :y_max,
        Float.ceil(if(minimum == maximum, do: maximum + 1, else: maximum) / step) * step
      )

    unless is_number(low) and is_number(high) and low < high and low <= minimum and
             high >= maximum do
      raise ArgumentError,
            "y_min/y_max must contain zero and every data value, with y_min < y_max"
    end

    step = nice_step((high - low) / (Keyword.get(options, :tick_count, 5) - 1))
    first = ceil(low / step)
    last = floor(high / step)
    ticks = for i <- first..last, do: i * step
    {low, high, ticks}
  end

  defp nice_step(raw) do
    power = :math.pow(10, Float.floor(:math.log10(raw)))
    fraction = raw / power
    multiplier = Enum.find([1, 2, 2.5, 5, 10], &(&1 >= fraction))
    multiplier * power
  end

  defp axes(page, plot, ticks, project, options) do
    size = Keyword.get(options, :label_size, 8)
    grid_color = Keyword.get(options, :grid_color, Color.gray(0.88))
    axis_color = Keyword.get(options, :axis_color, Color.gray(0.55))

    page =
      Enum.reduce(ticks, page, fn value, current ->
        y = project.(value)
        current = maybe_grid_line(current, plot, y, grid_color, options)
        maybe_y_tick(current, value, plot, y, size, options)
      end)

    if Keyword.get(options, :show_axes, true),
      do:
        Page.line(page,
          x1: plot.x,
          y1: project.(0),
          x2: plot.x + plot.w,
          y2: project.(0),
          font: :helvetica,
          color: axis_color,
          width: 0.8
        ),
      else: page
  end

  defp maybe_grid_line(page, plot, y, grid_color, options) do
    if Keyword.get(options, :show_grid, true) do
      Page.line(page,
        x1: plot.x,
        y1: y,
        x2: plot.x + plot.w,
        y2: y,
        color: grid_color,
        width: 0.5
      )
    else
      page
    end
  end

  defp maybe_y_tick(page, value, plot, y, size, options) do
    if Keyword.get(options, :show_axes, true) do
      left = Keyword.get(options, :x, 0) + Keyword.get(options, :chart_padding, 12)

      Page.text(page, number(value, options),
        x: left,
        y: y + size * 0.35,
        width: plot.x - left - 7,
        align: :right,
        size: size,
        font: :helvetica,
        color: label_color(options)
      )
    else
      page
    end
  end

  # Data Rendering (Single-Series Cartesian)

  defp draw_data(page, points, :bar, zero, width, colors, options) do
    bar_radius = Keyword.get(options, :bar_radius, 3)

    Enum.reduce(points, page, fn p, current ->
      draw_vertical_bar(current, p, zero, width, colors, bar_radius)
    end)
  end

  defp draw_data(page, points, type, zero, width, colors, options) do
    color = hd(colors)
    smooth? = Keyword.get(options, :smooth, false)

    page =
      if type == :area do
        fill_color = Keyword.get(options, :fill_color, Color.gray(0.9))
        draw_area_fill(page, points, zero, smooth?, fill_color)
      else
        page
      end

    page =
      if type in [:line, :area] do
        draw_line_stroke(page, points, smooth?, color, options)
      else
        page
      end

    radius = min(Keyword.get(options, :point_radius, 3), width / 3)
    draw_points(page, points, radius, color, type in [:line, :area], options)
  end

  defp draw_vertical_bar(page, %{value: 0}, _zero, _width, _colors, _bar_radius), do: page

  defp draw_vertical_bar(page, p, zero, width, colors, bar_radius) do
    color = Enum.at(colors, rem(p.index, length(colors)))
    side = if p.value >= 0, do: :top, else: :bottom

    draw_bar_shape(
      page,
      p.x - width / 2,
      min(zero, p.y),
      width,
      abs(zero - p.y),
      color,
      side,
      bar_radius
    )
  end

  defp draw_area_fill(page, points, _zero, _smooth?, _fill_color) when length(points) <= 1,
    do: page

  defp draw_area_fill(page, points, zero, smooth?, fill_color) do
    path = series_path(points, smooth?)
    area = path ++ [{:line_to, List.last(points).x, zero}, {:line_to, hd(points).x, zero}, :close]
    Page.path(page, area, fill: true, stroke: false, fill_color: fill_color)
  end

  defp draw_line_stroke(page, points, _smooth?, _color, _options) when length(points) <= 1,
    do: page

  defp draw_line_stroke(page, points, smooth?, color, options) do
    Page.path(page, series_path(points, smooth?),
      fill: false,
      stroke: true,
      stroke_color: color,
      line_width: Keyword.get(options, :line_width, 2)
    )
  end

  defp draw_points(page, _points, radius, _color, _halo?, _options) when radius <= 0, do: page

  defp draw_points(page, points, radius, color, halo?, options) do
    halo_color = Keyword.get(options, :background_color, Color.white())

    Enum.reduce(points, page, fn p, current ->
      current =
        if halo? do
          Page.circle(current,
            x: p.x,
            y: p.y,
            radius: radius + 1.2,
            fill: true,
            stroke: false,
            fill_color: halo_color
          )
        else
          current
        end

      Page.circle(current,
        x: p.x,
        y: p.y,
        radius: radius,
        fill: true,
        stroke: false,
        fill_color: color
      )
    end)
  end

  # Rounded Bar Geometry

  defp draw_bar_shape(page, x, y, w, h, color, side, bar_radius) do
    r = if side == :none, do: 0, else: min(bar_radius, min(w / 2, h / 2))

    if r <= 0.01 do
      Page.rectangle(page,
        x: x,
        y: y,
        width: w,
        height: h,
        fill: true,
        stroke: false,
        fill_color: color
      )
    else
      Page.path(page, rounded_bar_path(x, y, w, h, r, side),
        fill: true,
        stroke: false,
        fill_color: color
      )
    end
  end

  defp rounded_bar_path(x, y, w, h, r, :top) do
    k = @kappa * r

    [
      {:move_to, x, y + h},
      {:line_to, x, y + r},
      {:curve_to, x, y + r - k, x + r - k, y, x + r, y},
      {:line_to, x + w - r, y},
      {:curve_to, x + w - r + k, y, x + w, y + r - k, x + w, y + r},
      {:line_to, x + w, y + h},
      :close
    ]
  end

  defp rounded_bar_path(x, y, w, h, r, :bottom) do
    k = @kappa * r

    [
      {:move_to, x, y},
      {:line_to, x + w, y},
      {:line_to, x + w, y + h - r},
      {:curve_to, x + w, y + h - r + k, x + w - r + k, y + h, x + w - r, y + h},
      {:line_to, x + r, y + h},
      {:curve_to, x + r - k, y + h, x, y + h - r + k, x, y + h - r},
      :close
    ]
  end

  defp rounded_bar_path(x, y, w, h, r, :right) do
    k = @kappa * r

    [
      {:move_to, x, y},
      {:line_to, x + w - r, y},
      {:curve_to, x + w - r + k, y, x + w, y + r - k, x + w, y + r},
      {:line_to, x + w, y + h - r},
      {:curve_to, x + w, y + h - r + k, x + w - r + k, y + h, x + w - r, y + h},
      {:line_to, x, y + h},
      :close
    ]
  end

  defp rounded_bar_path(x, y, w, h, r, :left) do
    k = @kappa * r

    [
      {:move_to, x + w, y},
      {:line_to, x + w, y + h},
      {:line_to, x + r, y + h},
      {:curve_to, x + r - k, y + h, x, y + h - r + k, x, y + h - r},
      {:line_to, x, y + r},
      {:curve_to, x, y + r - k, x + r - k, y, x + r, y},
      :close
    ]
  end

  # Smooth Monotone Cubic Bezier Spline (Fritsch-Carlson)

  defp series_path(points, false) do
    points
    |> Enum.with_index()
    |> Enum.map(fn {p, i} ->
      if i == 0, do: {:move_to, p.x, p.y}, else: {:line_to, p.x, p.y}
    end)
  end

  defp series_path([p], true), do: [{:move_to, p.x, p.y}]

  defp series_path(points, true) do
    slopes = secant_slopes(points)
    tangents = monotone_tangents(slopes)

    curves =
      points
      |> Enum.chunk_every(2, 1, :discard)
      |> Enum.zip(Enum.chunk_every(tangents, 2, 1, :discard))
      |> Enum.map(fn {[p1, p2], [m1, m2]} ->
        dx = p2.x - p1.x

        {:curve_to, p1.x + dx / 3, p1.y + m1 * dx / 3, p2.x - dx / 3, p2.y - m2 * dx / 3, p2.x,
         p2.y}
      end)

    [{:move_to, hd(points).x, hd(points).y} | curves]
  end

  defp secant_slopes(points) do
    points
    |> Enum.chunk_every(2, 1, :discard)
    |> Enum.map(fn [p1, p2] ->
      dx = p2.x - p1.x
      if dx == 0, do: 0.0, else: (p2.y - p1.y) / dx
    end)
  end

  defp monotone_tangents([d]), do: [d, d]

  defp monotone_tangents(slopes) do
    initial =
      [hd(slopes)] ++
        (slopes
         |> Enum.chunk_every(2, 1, :discard)
         |> Enum.map(fn [d0, d1] ->
           if d0 * d1 <= 0, do: 0.0, else: (d0 + d1) / 2
         end)) ++ [List.last(slopes)]

    clamp_tangents(initial, slopes)
  end

  defp clamp_tangents(tangents, slopes) do
    arr = :array.from_list(tangents)

    clamped =
      slopes
      |> Enum.with_index()
      |> Enum.reduce(arr, fn {d, i}, acc ->
        clamp_segment(acc, i, d)
      end)

    :array.to_list(clamped)
  end

  defp clamp_segment(acc, i, d) when d == 0 do
    acc = :array.set(i, 0.0, acc)
    :array.set(i + 1, 0.0, acc)
  end

  defp clamp_segment(acc, i, d) do
    a = :array.get(i, acc) / d
    b = :array.get(i + 1, acc) / d
    sq = a * a + b * b

    if sq > 9.0 do
      tau = 3.0 / :math.sqrt(sq)
      acc = :array.set(i, tau * a * d, acc)
      :array.set(i + 1, tau * b * d, acc)
    else
      acc
    end
  end

  # Labels

  defp labels(page, points, plot, slot, options) do
    size = Keyword.get(options, :label_size, 8)
    value_size = Keyword.get(options, :value_size, 8)
    label_width = points |> Enum.map(&text_width(&1.label, size)) |> Enum.max()
    label_step = max(ceil((min(label_width, 100) + 10) / slot), 1)

    value_width =
      points |> Enum.map(&text_width(number(&1.value, options), value_size)) |> Enum.max()

    value_step = max(ceil((value_width + 6) / slot), 1)

    Enum.reduce(points, page, fn p, current ->
      current
      |> category_label(p, plot, slot, label_step, size, options)
      |> value_label(p, plot, slot, value_step, value_width, value_size, options)
    end)
  end

  defp draw_category_labels(page, categories, plot, slot, options) do
    size = Keyword.get(options, :label_size, 8)
    label_width = categories |> Enum.map(&text_width(&1, size)) |> Enum.max()
    label_step = max(ceil((min(label_width, 100) + 10) / slot), 1)

    categories
    |> Enum.with_index()
    |> Enum.reduce(page, fn {label, index}, current ->
      p = %{x: plot.x + slot * (index + 0.5), label: label, index: index}
      category_label(current, p, plot, slot, label_step, size, options)
    end)
  end

  defp category_label(page, p, plot, slot, step, size, options) do
    if rem(p.index, step) == 0 do
      width = min(slot * step - 4, plot.x + plot.w - (p.x - slot / 2))

      Page.text(page, shorten(p.label, width, size),
        x: p.x - slot / 2,
        y: plot.label_y,
        width: width,
        align: if(step == 1, do: :center, else: :left),
        size: size,
        font: :helvetica,
        color: label_color(options)
      )
    else
      page
    end
  end

  defp value_label(page, p, plot, slot, step, value_width, size, options) do
    if Keyword.get(options, :show_values, true) and rem(p.index, step) == 0 do
      width = min(max(value_width, slot), plot.w)
      x = max(plot.x, min(p.x - width / 2, plot.x + plot.w - width))
      y = if p.value < 0, do: p.y + size + 4, else: p.y - 5

      Page.text(page, shorten(number(p.value, options), width, size),
        x: x,
        y: y,
        width: width,
        align: :center,
        size: size,
        font: :helvetica,
        color: label_color(options)
      )
    else
      page
    end
  end

  # Radial Charts (:pie, :donut)

  defp radial(page, series, box, type, options) do
    if Enum.any?(series, &(elem(&1, 1) < 0)),
      do: raise(ArgumentError, "pie and donut values must be non-negative")

    total = Enum.sum(Enum.map(series, &elem(&1, 1)))

    if total == 0 do
      empty(page, box, "No positive values", options)
    else
      radial_data(page, series, box, type, total, options)
    end
  end

  defp radial_data(page, series, box, type, total, options) do
    legend? = Keyword.get(options, :show_legend, true)
    diameter = min(box.h, if(legend?, do: box.w * 0.46, else: box.w))
    requested = Keyword.get(options, :radial_size, diameter)
    positive!(requested, :radial_size)
    diameter = min(diameter, requested)
    radius = diameter / 2
    cx = if legend?, do: box.x + radius, else: box.x + box.w / 2
    cy = box.y + box.h / 2
    palette = colors(options)

    {page, _} =
      series
      |> Enum.with_index()
      |> Enum.reduce({page, -90}, fn {{_, value}, i}, {current, angle} ->
        sweep = value / total * 360

        {wedge(current, cx, cy, radius, angle, sweep, Enum.at(palette, rem(i, length(palette)))),
         angle + sweep}
      end)

    page = maybe_donut_hole(page, type, cx, cy, radius, options)

    if legend?,
      do:
        legend(
          page,
          series,
          %{box | x: cx + radius + 16, w: box.w - diameter - 16},
          total,
          options
        ),
      else: page
  end

  defp maybe_donut_hole(page, :donut, cx, cy, radius, options) do
    inner_r = radius * Keyword.get(options, :inner_radius, 0.55)

    page
    |> Page.circle(
      x: cx,
      y: cy,
      radius: inner_r,
      fill: true,
      stroke: false,
      fill_color: Keyword.get(options, :background_color, Color.white())
    )
    |> donut_center_callout(cx, cy, inner_r, options)
  end

  defp maybe_donut_hole(page, _type, _cx, _cy, _radius, _options), do: page

  defp donut_center_callout(page, cx, cy, inner_r, options) do
    center_value = Keyword.get(options, :center_value)
    center_label = Keyword.get(options, :center_label)

    if is_nil(center_value) and is_nil(center_label) do
      page
    else
      hole_w = inner_r * 1.7

      val_size =
        fit_callout_size(center_value, :helvetica_bold, hole_w, min(max(inner_r * 0.42, 10), 22))

      lbl_size =
        fit_callout_size(center_label, :helvetica, hole_w, min(max(inner_r * 0.22, 7), 11))

      callout = %{
        cx: cx,
        cy: cy,
        hole_w: hole_w,
        value: center_value,
        label: center_label,
        val_size: val_size,
        lbl_size: lbl_size
      }

      render_callout(page, callout, options)
    end
  end

  defp fit_callout_size(nil, _font, _width, default_size), do: default_size

  defp fit_callout_size(text, font, width, default_size) do
    measured = TextMetrics.line_width(to_string(text), font: font, size: default_size)

    if measured > width and measured > 0,
      do: max(default_size * width / measured, 7),
      else: default_size
  end

  defp render_callout(page, callout, options) do
    x = callout.cx - callout.hole_w / 2
    val_color = Keyword.get(options, :label_color, Color.gray(0.15))
    lbl_color = Color.gray(0.45)

    case {callout.value, callout.label} do
      {v, l} when not is_nil(v) and not is_nil(l) ->
        page
        |> Page.text(
          shorten_font(to_string(v), callout.hole_w, callout.val_size, :helvetica_bold),
          x: x,
          y: callout.cy - 1,
          width: callout.hole_w,
          align: :center,
          size: callout.val_size,
          font: :helvetica_bold,
          color: val_color
        )
        |> Page.text(shorten(to_string(l), callout.hole_w, callout.lbl_size),
          x: x,
          y: callout.cy + callout.lbl_size + 2,
          width: callout.hole_w,
          align: :center,
          size: callout.lbl_size,
          font: :helvetica,
          color: lbl_color
        )

      {v, nil} ->
        Page.text(
          page,
          shorten_font(to_string(v), callout.hole_w, callout.val_size, :helvetica_bold),
          x: x,
          y: callout.cy + callout.val_size * 0.35,
          width: callout.hole_w,
          align: :center,
          size: callout.val_size,
          font: :helvetica_bold,
          color: val_color
        )

      {nil, l} ->
        Page.text(page, shorten(to_string(l), callout.hole_w, callout.lbl_size),
          x: x,
          y: callout.cy + callout.lbl_size * 0.35,
          width: callout.hole_w,
          align: :center,
          size: callout.lbl_size,
          font: :helvetica,
          color: lbl_color
        )
    end
  end

  defp legend(page, series, box, total, options) do
    size = Keyword.get(options, :legend_size, Keyword.get(options, :label_size, 8))
    gap = Keyword.get(options, :legend_gap, 8)
    marker = Keyword.get(options, :legend_marker_size, 7)
    indent = marker + 7
    width = box.w - indent

    if width < 16,
      do:
        raise(
          ArgumentError,
          "chart is too narrow for its legend; increase width or disable show_legend"
        )

    rows =
      Enum.map(series, fn {label, value} ->
        text = legend_label(label, value, total, options)
        TextWrapper.wrap(text, width: width, size: size, font: :helvetica)
      end)

    required = Enum.sum(Enum.map(rows, &(max(length(&1) * size * 1.3, marker) + gap)))

    if required > box.h,
      do:
        raise(ArgumentError, "chart legend does not fit; increase height or disable show_legend")

    palette = colors(options)

    {page, _} =
      rows
      |> Enum.with_index()
      |> Enum.reduce({page, box.y + (box.h - required) / 2}, fn {lines, i}, {current, y} ->
        current =
          current
          |> Page.rectangle(
            x: box.x,
            y: y + max((size - marker) / 2, 0),
            width: marker,
            height: marker,
            fill: true,
            stroke: false,
            fill_color: Enum.at(palette, rem(i, length(palette)))
          )
          |> Page.text_box(Enum.join(lines, "\n"),
            x: box.x + indent,
            y: y + size,
            width: width,
            size: size,
            line_height: size * 1.3,
            font: :helvetica,
            color: label_color(options)
          )

        {current, y + max(length(lines) * size * 1.3, marker) + gap}
      end)

    page
  end

  defp legend_label(label, value, total, options) do
    if Keyword.get(options, :show_values, true) do
      formatted = number(value, options)
      format_legend_value(label, formatted, value, total)
    else
      to_string(label)
    end
  end

  defp format_legend_value(label, formatted, value, total) do
    if String.ends_with?(formatted, "%") do
      "#{label}  #{formatted}"
    else
      "#{label}  #{formatted} (#{Float.round(value / total * 100, 1)}%)"
    end
  end

  defp wedge(page, _, _, _, _, sweep, _) when sweep <= 0, do: page

  defp wedge(page, cx, cy, radius, _, sweep, color) when sweep >= 359.999999 do
    Page.circle(page, x: cx, y: cy, radius: radius, fill: true, stroke: false, fill_color: color)
  end

  defp wedge(page, cx, cy, radius, start, sweep, color) do
    steps = ceil(sweep / 90)
    delta = sweep / steps * :math.pi() / 180
    angle = start * :math.pi() / 180
    first = {:line_to, cx + radius * :math.cos(angle), cy + radius * :math.sin(angle)}

    curves =
      Enum.map(0..(steps - 1), fn i ->
        a = angle + i * delta
        b = a + delta
        k = 4 / 3 * :math.tan(delta / 4)

        {:curve_to, cx + radius * (:math.cos(a) - k * :math.sin(a)),
         cy + radius * (:math.sin(a) + k * :math.cos(a)),
         cx + radius * (:math.cos(b) + k * :math.sin(b)),
         cy + radius * (:math.sin(b) - k * :math.cos(b)), cx + radius * :math.cos(b),
         cy + radius * :math.sin(b)}
      end)

    Page.path(page, [{:move_to, cx, cy}, first] ++ curves ++ [:close],
      fill: true,
      stroke: false,
      fill_color: color
    )
  end

  # Utilities

  defp empty(page, box, text, options),
    do:
      Page.text(page, text,
        x: box.x,
        y: box.y + box.h / 2 + 4,
        width: box.w,
        align: :center,
        size: Keyword.get(options, :label_size, 8),
        font: :helvetica,
        color: label_color(options)
      )

  defp shorten(text, width, size), do: shorten_font(text, width, size, :helvetica)

  defp shorten_font(text, width, size, font) do
    if TextMetrics.line_width(text, font: font, size: size) <= width do
      text
    else
      text
      |> String.graphemes()
      |> Enum.reduce_while("", &fit_grapheme(&1, &2, width, size, font))
      |> then(&if(&1 == "", do: "", else: &1 <> "…"))
    end
  end

  defp fit_grapheme(glyph, acc, width, size, font) do
    if TextMetrics.line_width(acc <> glyph <> "…", font: font, size: size) <= width,
      do: {:cont, acc <> glyph},
      else: {:halt, acc}
  end

  defp text_width(text, size), do: TextMetrics.line_width(text, font: :helvetica, size: size)

  defp number(value, options) do
    case Keyword.get(options, :value_formatter) do
      nil -> format_default_number(value, options)
      fun when is_function(fun, 1) -> to_string(fun.(value))
      :currency -> format_currency(value)
      :percent -> format_percent(value, options)
      :compact -> format_compact(value)
    end
  end

  defp format_default_number(value, options) do
    decimals = Keyword.get(options, :value_decimals, 1)
    rounded = Float.round(value * 1.0, decimals)

    text =
      if rounded == trunc(rounded),
        do: Integer.to_string(trunc(rounded)),
        else: Float.to_string(rounded)

    "#{Keyword.get(options, :value_prefix, "")}#{text}#{Keyword.get(options, :value_suffix, "")}"
  end

  defp format_currency(value) do
    sign = if value < 0, do: "-", else: ""
    rounded = Float.round(abs(value) * 1.0, 2)
    whole = trunc(rounded)

    if rounded == whole do
      "#{sign}$#{format_thousands(whole)}"
    else
      cents = round((rounded - whole) * 100)
      cents_str = cents |> Integer.to_string() |> String.pad_leading(2, "0")
      "#{sign}$#{format_thousands(whole)}.#{cents_str}"
    end
  end

  defp format_thousands(int) do
    int
    |> Integer.to_string()
    |> String.reverse()
    |> String.replace(~r/(\d{3})(?=\d)/, "\\1,")
    |> String.reverse()
  end

  defp format_percent(value, options) do
    decimals = Keyword.get(options, :value_decimals, 1)
    rounded = Float.round(value * 1.0, decimals)

    text =
      if rounded == trunc(rounded),
        do: Integer.to_string(trunc(rounded)),
        else: Float.to_string(rounded)

    "#{text}%"
  end

  defp format_compact(value) do
    abs_val = abs(value)

    cond do
      abs_val >= 1_000_000_000 -> format_compact_unit(value / 1_000_000_000, "B")
      abs_val >= 1_000_000 -> format_compact_unit(value / 1_000_000, "M")
      abs_val >= 1_000 -> format_compact_unit(value / 1_000, "K")
      true -> format_compact_unit(value, "")
    end
  end

  defp format_compact_unit(scaled, suffix) do
    rounded = Float.round(scaled * 1.0, 1)

    text =
      if rounded == trunc(rounded),
        do: Integer.to_string(trunc(rounded)),
        else: Float.to_string(rounded)

    "#{text}#{suffix}"
  end

  defp apply_theme(options, type) do
    case Keyword.get(options, :theme) do
      nil ->
        options

      theme ->
        resolved = resolve_theme!(theme)
        theme_opts = theme_chart_options(resolved, type, options)
        Keyword.merge(theme_opts, options)
    end
  end

  defp resolve_theme!(%Theme{} = theme), do: theme

  defp resolve_theme!(name) when is_atom(name) or is_binary(name), do: Theme.get!(name)

  defp resolve_theme!(other),
    do: raise(ArgumentError, "unsupported chart theme: #{inspect(other)}")

  defp theme_chart_options(theme, :sparkline, options) do
    if Keyword.has_key?(options, :color) or Keyword.has_key?(options, :colors) do
      []
    else
      [colors: theme.chart_palette]
    end
  end

  defp theme_chart_options(theme, _type, options) do
    opts = Theme.chart_options(theme)

    if Keyword.has_key?(options, :color) and not Keyword.has_key?(options, :colors) do
      Keyword.delete(opts, :colors)
    else
      opts
    end
  end

  defp label_color(options), do: Keyword.get(options, :label_color, Color.gray(0.3))

  defp colors(options) do
    case Keyword.get(options, :colors) do
      [_ | _] = colors -> colors
      _ -> default_colors(Keyword.get(options, :color))
    end
  end

  defp default_colors(nil), do: Enum.map(@palette, &hex_color/1)
  defp default_colors(color), do: [color]

  defp series_area_fill(series_color, options) do
    case Keyword.get(options, :fill_color) do
      nil -> tint_color(series_color, 0.82)
      explicit -> explicit
    end
  end

  defp tint_color(%Color{space: :rgb, components: [r, g, b]}, amount) do
    Color.rgb(r + (1 - r) * amount, g + (1 - g) * amount, b + (1 - b) * amount)
  end

  defp tint_color(%Color{space: :gray, components: [g]}, amount) do
    Color.gray(g + (1 - g) * amount)
  end

  defp tint_color(_color, _amount), do: Color.gray(0.92)

  defp hex_color(hex),
    do:
      Color.rgb255(
        Bitwise.bsr(hex, 16),
        Bitwise.band(Bitwise.bsr(hex, 8), 255),
        Bitwise.band(hex, 255)
      )
end
