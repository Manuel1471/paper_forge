defmodule PaperForge.Layout.Components do
  @moduledoc """
  High-level themed layout components built on `PaperForge.Flow` and
  `PaperForge.Flow.visual/4`.

  Every component takes a `PaperForge.Flow.t()` and returns an updated
  `PaperForge.Flow.t()`, so components compose naturally inside flows,
  rows, columns, and keep-together containers with automatic pagination.
  """

  alias PaperForge.{Color, Flow, Page, TextMetrics, TextWrapper, Theme}
  alias PaperForge.Layout.Visual

  @variants [:info, :success, :warning, :danger, :neutral]
  @trends [:up, :down, :flat]
  @divider_styles [:solid, :dashed, :dotted]

  @doc """
  Wraps child flow blocks in a `Visual` `:box` container.
  """
  @spec box(Flow.t(), keyword(), (Flow.t() -> Flow.t())) :: Flow.t()
  def box(%Flow{} = flow, opts \\ [], fun) when is_list(opts) and is_function(fun, 1) do
    children = Flow.new() |> fun.()
    Flow.visual(flow, :box, children, opts)
  end

  @doc """
  Arranges child flow blocks horizontally in a `Visual` `:row` container.
  """
  @spec row(Flow.t(), keyword(), (Flow.t() -> Flow.t())) :: Flow.t()
  def row(%Flow{} = flow, opts \\ [], fun) when is_list(opts) and is_function(fun, 1) do
    children = Flow.new() |> fun.()
    Flow.visual(flow, :row, children, opts)
  end

  @doc """
  Arranges child flow blocks vertically in a `Visual` `:column` container.
  """
  @spec column(Flow.t(), keyword(), (Flow.t() -> Flow.t())) :: Flow.t()
  def column(%Flow{} = flow, opts \\ [], fun) when is_list(opts) and is_function(fun, 1) do
    children = Flow.new() |> fun.()
    Flow.visual(flow, :column, children, opts)
  end

  @doc """
  Adds a themed callout box with a tinted background, border, optional title,
  and body text or nested flow builder.

  Supported `:variant` values: `:info`, `:success`, `:warning`, `:danger`, `:neutral`.
  """
  @spec callout(Flow.t(), binary() | (Flow.t() -> Flow.t()), keyword()) :: Flow.t()
  def callout(%Flow{} = flow, text_or_fun, opts \\ [])
      when (is_binary(text_or_fun) or is_function(text_or_fun, 1)) and is_list(opts) do
    theme = resolve_theme(opts)
    variant = validate_member!(Keyword.get(opts, :variant, :info), @variants, :variant)
    {accent, bg} = variant_colors(theme, variant)

    padding = Keyword.get(opts, :padding, Map.get(theme.spacing, :md, 12))
    radius = Keyword.get(opts, :border_radius, Map.get(theme.radii, :card, 4))
    title = Keyword.get(opts, :title)
    body_opts = Theme.paragraph_options(theme) |> Keyword.put(:space_after, 0)

    inner =
      Flow.new()
      |> maybe_callout_title(title, theme, accent)
      |> callout_body(text_or_fun, body_opts)

    box_opts =
      [
        background_color: bg,
        border_color: accent,
        border_width: Keyword.get(opts, :border_width, 1),
        border_radius: radius,
        padding: padding,
        space_before: Keyword.get(opts, :space_before, 4),
        space_after: Keyword.get(opts, :space_after, 8)
      ]
      |> maybe_put_opt(:width, Keyword.get(opts, :width))

    Flow.visual(flow, :box, inner, box_opts)
  end

  @doc """
  Adds a KPI metric card with a label, prominent value, optional delta/trend,
  and optional subtitle.

  Supported `:trend` values: `:up`, `:down`, `:flat`.
  """
  @spec kpi_card(Flow.t(), binary(), binary() | number(), keyword()) :: Flow.t()
  def kpi_card(%Flow{} = flow, label, value, opts \\ [])
      when is_binary(label) and (is_binary(value) or is_number(value)) and is_list(opts) do
    theme = resolve_theme(opts)
    radius = Keyword.get(opts, :border_radius, Map.get(theme.radii, :card, 6))
    padding = Keyword.get(opts, :padding, Map.get(theme.spacing, :md, 12))
    body_font = Map.get(theme.typography, :body_font, :helvetica)
    heading_font = Map.get(theme.typography, :heading_font, :helvetica_bold)

    inner =
      Flow.new()
      |> Flow.paragraph(label,
        font: heading_font,
        size: 8.5,
        color: Theme.color(theme, :muted),
        space_after: 4
      )
      |> Flow.paragraph(to_string(value),
        font: heading_font,
        size: 20,
        color: Theme.color(theme, :heading, Theme.color(theme, :text)),
        space_after: 4
      )
      |> maybe_kpi_delta(opts, theme, heading_font)
      |> maybe_kpi_subtitle(opts, theme, body_font)

    box_opts =
      [
        background_color: Theme.color(theme, :surface, Color.gray(0.98)),
        border_color: Theme.color(theme, :border, Color.gray(0.85)),
        border_width: Keyword.get(opts, :border_width, 0.75),
        border_radius: radius,
        padding: padding,
        space_before: Keyword.get(opts, :space_before, 4),
        space_after: Keyword.get(opts, :space_after, 8)
      ]
      |> maybe_put_opt(:width, Keyword.get(opts, :width))

    Flow.visual(flow, :box, inner, box_opts)
  end

  @doc """
  Adds a vector progress bar clamping `percent` to `0..100`.
  """
  @spec progress_bar(Flow.t(), number(), keyword()) :: Flow.t()
  def progress_bar(%Flow{} = flow, percent, opts \\ [])
      when is_number(percent) and is_list(opts) do
    theme = resolve_theme(opts)
    clamped = percent |> max(0) |> min(100)
    label = Keyword.get(opts, :label)
    show_percent? = Keyword.get(opts, :show_percent, true)
    bar_height = Keyword.get(opts, :height, 8)
    fill_color = Keyword.get(opts, :color, Theme.color(theme, :primary))

    track_color =
      Keyword.get(opts, :track_color, Theme.color(theme, :surface_alt, Color.gray(0.9)))

    text_color = Keyword.get(opts, :label_color, Theme.color(theme, :text))
    font = Map.get(theme.typography, :body_font, :helvetica)

    has_header? = is_binary(label) or show_percent?
    header_height = if has_header?, do: 14, else: 0
    total_height = header_height + bar_height

    custom_opts = [
      height: total_height,
      space_before: Keyword.get(opts, :space_before, 4),
      space_after: Keyword.get(opts, :space_after, 8)
    ]

    Flow.custom(
      flow,
      fn page, ctx ->
        page =
          if has_header? do
            draw_progress_header(page, ctx, label, clamped, show_percent?, font, text_color)
          else
            page
          end

        draw_progress_track(
          page,
          ctx.block_x,
          ctx.block_y + header_height,
          ctx.block_width,
          bar_height,
          clamped,
          track_color,
          fill_color
        )
      end,
      custom_opts
    )
  end

  @doc """
  Adds a horizontal divider line with optional centered label and line style.

  Supported `:style` values: `:solid`, `:dashed`, `:dotted`.
  """
  @spec divider(Flow.t(), keyword()) :: Flow.t()
  def divider(%Flow{} = flow, opts \\ []) when is_list(opts) do
    theme = resolve_theme(opts)
    style = validate_member!(Keyword.get(opts, :style, :solid), @divider_styles, :style)
    color = Keyword.get(opts, :color, Theme.color(theme, :border, Color.gray(0.8)))
    thickness = Keyword.get(opts, :width, 0.75)
    label = Keyword.get(opts, :label)
    font = Map.get(theme.typography, :body_font, :helvetica)
    label_color = Theme.color(theme, :muted)
    block_height = if is_binary(label) and label != "", do: 14, else: max(thickness, 4)

    custom_opts = [
      height: block_height,
      space_before: Keyword.get(opts, :space_before, 8),
      space_after: Keyword.get(opts, :space_after, 8)
    ]

    Flow.custom(
      flow,
      fn page, ctx ->
        mid_y = ctx.block_y + block_height / 2

        divider_style = %{
          font: font,
          label_color: label_color,
          color: color,
          thickness: thickness,
          style: style
        }

        if is_binary(label) and label != "" do
          draw_labeled_divider(page, ctx, mid_y, label, divider_style)
        else
          draw_styled_line(
            page,
            ctx.block_x,
            mid_y,
            ctx.block_x + ctx.block_width,
            mid_y,
            divider_style
          )
        end
      end,
      custom_opts
    )
  end

  @doc """
  Adds a vertical timeline with circular markers, a connecting rail, dates,
  titles, and descriptions.
  """
  @spec timeline(Flow.t(), [map()], keyword()) :: Flow.t()
  def timeline(%Flow{} = flow, entries, opts \\ []) when is_list(entries) and is_list(opts) do
    theme = resolve_theme(opts)
    accent = Keyword.get(opts, :color, Theme.color(theme, :primary))
    rail_color = Theme.color(theme, :border, Color.gray(0.82))
    body_font = Map.get(theme.typography, :body_font, :helvetica)
    heading_font = Map.get(theme.typography, :heading_font, :helvetica_bold)
    text_color = Keyword.get(opts, :label_color, Theme.color(theme, :text))
    muted_color = Theme.color(theme, :muted)
    measure_width = max(Keyword.get(opts, :width, 400) - 28, 120)

    measured =
      Enum.map(entries, fn entry ->
        measure_timeline_entry(entry, measure_width, body_font)
      end)

    total_height = measured |> Enum.map(& &1.height) |> Enum.sum() |> max(1)

    custom_opts = [
      height: total_height,
      space_before: Keyword.get(opts, :space_before, 4),
      space_after: Keyword.get(opts, :space_after, 8)
    ]

    timeline_style = %{
      accent: accent,
      rail_color: rail_color,
      heading_font: heading_font,
      body_font: body_font,
      text_color: text_color,
      muted_color: muted_color
    }

    Flow.custom(
      flow,
      fn page, ctx ->
        render_timeline_entries(page, measured, ctx, timeline_style)
      end,
      custom_opts
    )
  end

  @doc """
  Adds an inline pill badge styled by `:variant` and `:theme`.

  Supported `:variant` values: `:info`, `:success`, `:warning`, `:danger`, `:neutral`.
  """
  @spec badge(Flow.t(), binary(), keyword()) :: Flow.t()
  def badge(%Flow{} = flow, text, opts \\ []) when is_binary(text) and is_list(opts) do
    theme = resolve_theme(opts)
    variant = validate_member!(Keyword.get(opts, :variant, :neutral), @variants, :variant)
    {fg, bg} = variant_colors(theme, variant)

    badge_opts =
      Keyword.merge(
        [
          font: Map.get(theme.typography, :heading_font, :helvetica_bold),
          size: 8.5,
          color: fg,
          background_color: bg,
          border_radius: Map.get(theme.radii, :badge, 6),
          padding: 6
        ],
        Keyword.drop(opts, [:variant, :theme])
      )

    children =
      Flow.paragraph(Flow.new(), text,
        font: Keyword.get(badge_opts, :font, :helvetica_bold),
        size: Keyword.get(badge_opts, :size, 8.5),
        color: Keyword.get(badge_opts, :color, fg),
        space_before: 0,
        space_after: 0
      )

    Flow.visual(flow, :badge, children, badge_opts)
  end

  # --- Private Helpers ---

  defp resolve_theme(opts) do
    case Keyword.get(opts, :theme) do
      nil -> Theme.get!(:minimal)
      %Theme{} = theme -> theme
      name when is_atom(name) or is_binary(name) -> Theme.get!(name)
    end
  end

  defp validate_member!(value, allowed, key) do
    if value in allowed do
      value
    else
      raise ArgumentError, "invalid #{key} #{inspect(value)}; expected one of #{inspect(allowed)}"
    end
  end

  defp variant_colors(theme, :info),
    do: {Theme.color(theme, :info), Theme.color(theme, :info_bg, Color.rgb255(239, 246, 255))}

  defp variant_colors(theme, :success),
    do:
      {Theme.color(theme, :success), Theme.color(theme, :success_bg, Color.rgb255(240, 253, 244))}

  defp variant_colors(theme, :warning),
    do:
      {Theme.color(theme, :warning), Theme.color(theme, :warning_bg, Color.rgb255(254, 252, 232))}

  defp variant_colors(theme, :danger),
    do: {Theme.color(theme, :danger), Theme.color(theme, :danger_bg, Color.rgb255(254, 242, 242))}

  defp variant_colors(theme, :neutral),
    do:
      {Theme.color(theme, :neutral), Theme.color(theme, :neutral_bg, Color.rgb255(243, 244, 246))}

  defp maybe_callout_title(flow, nil, _theme, _accent), do: flow

  defp maybe_callout_title(flow, title, theme, accent) when is_binary(title) do
    Flow.paragraph(flow, title,
      font: Map.get(theme.typography, :heading_font, :helvetica_bold),
      size: Map.get(theme.typography, :body_size, 10) + 0.5,
      color: accent,
      space_after: 4
    )
  end

  defp callout_body(flow, text, body_opts) when is_binary(text) do
    Flow.paragraph(flow, text, body_opts)
  end

  defp callout_body(flow, fun, _body_opts) when is_function(fun, 1) do
    fun.(flow)
  end

  defp maybe_kpi_delta(flow, opts, theme, font) do
    case Keyword.get(opts, :delta) do
      nil ->
        flow

      delta ->
        color = resolve_delta_color(opts, theme)

        Flow.paragraph(flow, to_string(delta),
          font: font,
          size: 9.5,
          color: color,
          space_after: 2
        )
    end
  end

  defp resolve_delta_color(opts, theme) do
    case Keyword.get(opts, :delta_color) do
      %Color{} = color ->
        color

      nil ->
        trend = validate_member!(Keyword.get(opts, :trend, :flat), @trends, :trend)
        trend_color(theme, trend)
    end
  end

  defp trend_color(theme, :up), do: Theme.color(theme, :success)
  defp trend_color(theme, :down), do: Theme.color(theme, :danger)
  defp trend_color(theme, :flat), do: Theme.color(theme, :muted)

  defp maybe_kpi_subtitle(flow, opts, theme, font) do
    case Keyword.get(opts, :subtitle) do
      nil ->
        flow

      subtitle ->
        Flow.paragraph(flow, to_string(subtitle),
          font: font,
          size: 8.5,
          color: Theme.color(theme, :muted),
          space_after: 0
        )
    end
  end

  defp maybe_put_opt(opts, _key, nil), do: opts
  defp maybe_put_opt(opts, key, value), do: Keyword.put(opts, key, value)

  defp draw_progress_header(page, ctx, label, clamped, show_percent?, font, text_color) do
    baseline = ctx.block_y + 9

    page =
      if is_binary(label) and label != "" do
        Page.text(page, label,
          x: ctx.block_x,
          y: baseline,
          font: font,
          size: 9,
          color: text_color
        )
      else
        page
      end

    if show_percent? do
      pct_text = "#{round(clamped)}%"
      pct_width = TextMetrics.width(pct_text, font: font, size: 9)

      Page.text(page, pct_text,
        x: ctx.block_x + ctx.block_width - pct_width,
        y: baseline,
        font: font,
        size: 9,
        color: text_color
      )
    else
      page
    end
  end

  defp draw_progress_track(page, x, y, width, height, clamped, track_color, fill_color) do
    radius = height / 2
    track_path = Visual.rounded_path(x, y, width, height, radius)

    page =
      Page.path(page, track_path,
        fill: true,
        fill_color: track_color,
        stroke: false
      )

    if clamped > 0 do
      fill_width = max(width * clamped / 100, min(height, width))
      fill_path = Visual.rounded_path(x, y, fill_width, height, radius)

      Page.path(page, fill_path,
        fill: true,
        fill_color: fill_color,
        stroke: false
      )
    else
      page
    end
  end

  defp draw_labeled_divider(page, ctx, mid_y, label, style_opts) do
    label_width = TextMetrics.width(label, font: style_opts.font, size: 8.5)
    gap = 8
    center_x = ctx.block_x + ctx.block_width / 2
    left_end = center_x - label_width / 2 - gap
    right_start = center_x + label_width / 2 + gap
    right_end = ctx.block_x + ctx.block_width

    page
    |> maybe_draw_segment(ctx.block_x, mid_y, left_end, style_opts)
    |> Page.text(label,
      x: center_x - label_width / 2,
      y: mid_y + 3,
      font: style_opts.font,
      size: 8.5,
      color: style_opts.label_color
    )
    |> maybe_draw_segment(right_start, mid_y, right_end, style_opts)
  end

  defp maybe_draw_segment(page, x1, y, x2, style_opts) when x2 > x1 do
    draw_styled_line(page, x1, y, x2, y, style_opts)
  end

  defp maybe_draw_segment(page, _x1, _y, _x2, _style_opts), do: page

  defp draw_styled_line(page, x1, y1, x2, y2, %{style: :solid} = style_opts) do
    Page.line(page,
      x1: x1,
      y1: y1,
      x2: x2,
      y2: y2,
      color: style_opts.color,
      width: style_opts.thickness
    )
  end

  defp draw_styled_line(page, x1, y1, x2, _y2, %{style: :dashed} = style_opts) do
    draw_segments(page, x1, y1, x2, 6, 4, style_opts)
  end

  defp draw_styled_line(page, x1, y1, x2, _y2, %{style: :dotted} = style_opts) do
    draw_segments(page, x1, y1, x2, 1.5, 3, style_opts)
  end

  defp draw_segments(page, x1, y1, x2, dash, gap, style_opts) do
    Stream.unfold(x1, fn curr ->
      if curr >= x2 do
        nil
      else
        seg_end = min(curr + dash, x2)
        {{curr, seg_end}, seg_end + gap}
      end
    end)
    |> Enum.reduce(page, fn {sx, ex}, acc ->
      Page.line(acc,
        x1: sx,
        y1: y1,
        x2: ex,
        y2: y1,
        color: style_opts.color,
        width: style_opts.thickness
      )
    end)
  end

  defp measure_timeline_entry(entry, width, body_font) do
    date = entry_field(entry, :date, "date")
    title = entry_field(entry, :title, "title") || ""
    description = entry_field(entry, :description, "description")

    desc_lines =
      if is_binary(description) and description != "" do
        TextWrapper.wrap(description, width: width, font: body_font, size: 9)
      else
        []
      end

    date_height = if is_binary(date) and date != "", do: 12, else: 0
    title_height = 15
    desc_height = length(desc_lines) * 12.5
    entry_height = date_height + title_height + desc_height + 12

    %{
      date: date,
      title: title,
      description: description,
      desc_lines: desc_lines,
      height: entry_height
    }
  end

  defp entry_field(entry, atom_key, string_key) when is_map(entry) do
    Map.get(entry, atom_key, Map.get(entry, string_key))
  end

  defp render_timeline_entries(page, measured, ctx, style) do
    rail_x = ctx.block_x + 8
    text_x = ctx.block_x + 24
    text_width = max(ctx.block_width - 24, 60)
    count = length(measured)

    {page, _final_y} =
      measured
      |> Enum.with_index()
      |> Enum.reduce({page, ctx.block_y}, fn {item, idx}, {acc_page, curr_y} ->
        marker_y = curr_y + 6

        acc_page =
          if idx < count - 1 do
            Page.line(acc_page,
              x1: rail_x,
              y1: marker_y,
              x2: rail_x,
              y2: curr_y + item.height + 6,
              color: style.rail_color,
              width: 1.25
            )
          else
            acc_page
          end

        acc_page =
          Page.circle(acc_page,
            x: rail_x,
            y: marker_y,
            radius: 4,
            fill: true,
            fill_color: style.accent,
            stroke: false
          )

        {acc_page, next_y} =
          draw_timeline_text(acc_page, item, text_x, curr_y, text_width, style)

        {acc_page, next_y + 10}
      end)

    page
  end

  defp draw_timeline_text(page, item, x, y, width, style) do
    {page, y} =
      if is_binary(item.date) and item.date != "" do
        p =
          Page.text(page, item.date,
            x: x,
            y: y + 8,
            font: style.body_font,
            size: 8,
            color: style.muted_color
          )

        {p, y + 12}
      else
        {page, y}
      end

    page =
      Page.text(page, item.title,
        x: x,
        y: y + 10,
        font: style.heading_font,
        size: 10.5,
        color: style.text_color
      )

    y = y + 15

    if is_binary(item.description) and item.description != "" do
      lines = TextWrapper.wrap(item.description, width: width, font: style.body_font, size: 9)

      {page, final_y} =
        Enum.reduce(lines, {page, y}, fn line, {acc, ly} ->
          updated =
            Page.text(acc, line,
              x: x,
              y: ly + 9,
              font: style.body_font,
              size: 9,
              color: style.muted_color
            )

          {updated, ly + 12.5}
        end)

      {page, final_y}
    else
      {page, y}
    end
  end
end
