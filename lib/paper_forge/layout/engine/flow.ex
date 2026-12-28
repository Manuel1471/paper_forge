defmodule PaperForge.Layout.Engine.Flow do
  @moduledoc false

  alias PaperForge.Document
  alias PaperForge.FontRegistry
  alias PaperForge.Layout.Block
  alias PaperForge.Layout.Engine
  alias PaperForge.Layout.Engine.Boxes
  alias PaperForge.Layout.Engine.Grid
  alias PaperForge.Layout.Engine.Navigation
  alias PaperForge.Layout.Engine.Tables
  alias PaperForge.Layout.Geometry
  alias PaperForge.LayoutError
  alias PaperForge.Page
  alias PaperForge.TextMetrics
  alias PaperForge.TextWrapper

  def paginate(blocks, page_options, document, options, sidebar \\ nil) do
    effective_page_options = Engine.apply_sidebar_to_page_options(page_options, 1, sidebar)
    page = Geometry.page!(effective_page_options)

    initial = %{
      pages: [%{options: effective_page_options, render_options: options, placements: []}],
      page_number: 1,
      cursor_y: Page.content_top(page),
      bottom_y: Page.content_bottom(page),
      page: page,
      page_options: effective_page_options,
      base_page_options: page_options,
      sidebar: sidebar,
      render_options: options,
      document: document,
      options: options
    }

    blocks
    |> Enum.reduce(initial, &place_block/2)
    |> Map.fetch!(:pages)
    |> Enum.reverse()
    |> Enum.map(fn page -> %{page | placements: Enum.reverse(page.placements)} end)
    |> Enum.reject(&(&1.placements == []))
  end

  def fit_on_page(_block, height, state) do
    if height > available_height(state) and current_page_has_content?(state),
      do: next_page(state),
      else: state
  end

  def add_fragment(state, fragment) do
    [page | remaining_pages] = state.pages
    page = %{page | placements: [placement(fragment, state) | page.placements]}

    %{
      state
      | pages: [page | remaining_pages],
        cursor_y: state.cursor_y + fragment.height
    }
  end

  def next_page(%{pages: [%{placements: []} | _]} = state), do: state

  def next_page(%{pages: pages, sidebar: nil} = state) do
    next_number = state.page_number + 1
    new_page = state.page

    %{
      state
      | pages: [
          %{options: state.page_options, render_options: state.render_options, placements: []}
          | pages
        ],
        page_number: next_number,
        cursor_y: Page.content_top(new_page),
        bottom_y: Page.content_bottom(new_page)
    }
  end

  def next_page(%{pages: pages} = state) do
    next_number = state.page_number + 1

    next_page_options =
      Engine.apply_sidebar_to_page_options(state.base_page_options, next_number, state.sidebar)

    new_page = Geometry.page!(next_page_options)

    %{
      state
      | pages: [
          %{options: next_page_options, render_options: state.render_options, placements: []}
          | pages
        ],
        page_number: next_number,
        page: new_page,
        page_options: next_page_options,
        cursor_y: Page.content_top(new_page),
        bottom_y: Page.content_bottom(new_page)
    }
  end

  def available_height(state), do: max(state.bottom_y - state.cursor_y, 0)
  def current_page_has_content?(state), do: hd(state.pages).placements != []

  def fragment_width(%{block: block}, page), do: resolved_block_width(block, page)

  def maybe_page_break_before(block, state) do
    state = apply_block_layout_options(block, state)

    if Keyword.get(block.options, :page_break_before, false) and current_page_has_content?(state) do
      next_page(state)
    else
      state
    end
  end

  def maybe_page_break_after(block, state) do
    if Keyword.get(block.options, :page_break_after, false), do: next_page(state), else: state
  end

  def page_options_from(options) do
    nested_options = Keyword.get(options, :page_options, [])

    direct_options =
      Keyword.take(options, [:size, :orientation, :origin, :margins])

    Keyword.merge(direct_options, nested_options)
  end

  def ensure_fits_empty_page!(block, height, state) do
    full_height = Page.content_height(state.page)

    if height > full_height do
      raise LayoutError,
        reason: :block_too_large,
        block_id: block.id,
        page_number: state.page_number,
        block_type: block.type,
        metadata: %{
          required_height: height,
          available_height: full_height
        }
    end
  end

  def resolve_text_indent(opts) do
    case Keyword.get(opts, :text_indent) do
      indent when is_number(indent) and indent > 0 -> indent
      _ -> 0
    end
  end

  def resolve_word_spacing(opts) do
    case Keyword.get(opts, :word_spacing) do
      spacing when is_number(spacing) and spacing > 0 -> spacing
      _ -> 0
    end
  end

  def rich_line_width(line, block, document) do
    Enum.reduce(line, 0, fn %{text: text, options: options}, total ->
      options = normalize_run_options(options)
      size = effective_run_size(options, block)

      total +
        TextMetrics.line_width(text,
          font: metric_font_for_run(text, options, block, document),
          size: size
        )
    end)
  end

  def metric_font_for_run(text, options, block, document) do
    merged = Keyword.merge(block.options, normalize_run_options(options))
    key = Document.resolve_text_font_key(document, merged, text)

    case FontRegistry.fetch(document.font_registry, key) do
      {:ok, font} -> font
      :error -> key
    end
  end

  def normalize_run_options(options) do
    options
    |> maybe_alias_run_opt(:bold, :weight, :bold)
    |> maybe_alias_run_opt(:italic, :style, :italic)
  end

  def effective_run_size(options, block) do
    base = Keyword.get(options, :size, Keyword.get(block.options, :size, default_size(block)))

    if Keyword.get(options, :superscript, false) or Keyword.get(options, :subscript, false),
      do: base * 0.7,
      else: base
  end

  def resolved_block_width(block, page) do
    content_width = Page.content_width(page)

    case Keyword.get(block.options, :width, content_width) do
      value when value in [:content, :fill, :intrinsic] ->
        content_width

      {:percent, pct} when is_number(pct) and pct > 0 ->
        min(content_width, content_width * pct / 100.0)

      {:calc, pct, offset} when is_number(pct) and is_number(offset) ->
        max(1.0, min(content_width, content_width * pct / 100.0 + offset))

      width ->
        width
    end
  end

  def line_height(block),
    do:
      Keyword.get(
        block.options,
        :line_height,
        text_size(block) * 1.35
      )

  def text_size(%Block{type: :rich_text} = block) do
    base = Keyword.get(block.options, :size, default_size(block))

    Enum.reduce(block.content, base, fn run, size ->
      max(size, Keyword.get(run.options, :size, base))
    end)
  end

  def text_size(block), do: Keyword.get(block.options, :size, default_size(block))

  def default_size(%Block{type: :heading, options: options}),
    do: 24 - (Keyword.get(options, :level, 1) - 1) * 2

  def default_size(_block), do: 11

  def metric_font_for_block(block, document) do
    font = Keyword.get(block.options, :font, document.default_font)
    level = Keyword.get(block.options, :level, 1)

    default_weight =
      if(block.type == :heading and level <= 2, do: :bold, else: :regular)

    metric_key =
      builtin_metric_font(
        font,
        Keyword.get(block.options, :weight, default_weight),
        Keyword.get(block.options, :style, :regular)
      )

    case FontRegistry.fetch(document.font_registry, metric_key) do
      {:ok, registered} -> registered
      :error -> metric_key
    end
  end

  defp place_block(%Block{type: :page_break} = block, state) do
    block
    |> apply_block_layout_options(state)
    |> next_page()
  end

  defp place_block(%Block{type: :visual} = block, state) do
    Boxes.place_visual(block, state)
  end

  defp place_block(%Block{type: :container, children: children, options: options} = block, state) do
    state = apply_block_layout_options(block, state)

    placed = place_children(children, state)

    if Keyword.get(options, :keep_together, false) and placed.page_number != state.page_number do
      fresh = if current_page_has_content?(state), do: next_page(state), else: state
      placed = place_children(children, fresh)

      if placed.page_number != fresh.page_number do
        raise LayoutError,
          reason: :block_too_large,
          block_id: block.id,
          page_number: fresh.page_number,
          block_type: block.type,
          metadata: %{available_height: Page.content_height(fresh.page)}
      end

      placed
    else
      placed
    end
  end

  defp place_block(%Block{type: :paragraph} = block, state) do
    state = maybe_page_break_before(block, state)
    block = Navigation.prepare_toc_entry(block, state)
    lines = paragraph_lines(block, state)
    state = place_text_lines(block, lines, state)
    maybe_page_break_after(block, state)
  end

  defp place_block(%Block{type: :rich_text} = block, state) do
    state = maybe_page_break_before(block, state)
    lines = paragraph_lines(block, state)
    state = place_text_lines(block, lines, state)
    maybe_page_break_after(block, state)
  end

  defp place_block(%Block{type: type} = block, state) when type in [:grid, :columns] do
    state = maybe_page_break_before(block, state)
    height = Grid.block_height(block, state) + Keyword.get(block.options, :space_after, 10)
    ensure_fits_empty_page!(block, height, state)

    state =
      if height > available_height(state) and current_page_has_content?(state),
        do: next_page(state),
        else: state

    state =
      add_fragment(state, %{
        id: block.id,
        type: type,
        block: block,
        y: state.cursor_y,
        height: height
      })

    maybe_page_break_after(block, state)
  end

  defp place_block(%Block{type: :heading} = block, state) do
    state = maybe_page_break_before(block, state)
    lines = paragraph_lines(block, state)
    {state, lines} = maybe_keep_heading_with_next(block, lines, state)
    state = place_text_lines(block, lines, state)
    maybe_page_break_after(block, state)
  end

  defp place_block(%Block{type: :list} = block, state) do
    state = maybe_page_break_before(block, state)

    item_blocks =
      block.content
      |> Enum.with_index(1)
      |> Enum.map(fn {item, index} ->
        marker =
          case Keyword.get(block.options, :type, :unordered) do
            :ordered -> "#{index}."
            :none -> ""
            :unordered -> "•"
          end

        Block.new(
          :paragraph,
          if(marker == "", do: to_string(item), else: "#{marker} #{item}"),
          Keyword.merge(block.options,
            id: "#{block.id}-item-#{index}",
            list_id: block.id,
            first_line_indent: Keyword.get(block.options, :marker_width, 24)
          )
        )
      end)

    state = place_children(item_blocks, state)
    maybe_page_break_after(block, state)
  end

  defp place_block(%Block{type: :table} = block, state) do
    Tables.place_table(block, state)
  end

  defp place_block(%Block{type: :footnote} = block, state) do
    size = Keyword.get(block.options, :size, 8)

    unless is_number(size) and size > 0,
      do: raise(ArgumentError, "footnote size must be positive")

    line_height = Keyword.get(block.options, :line_height, size * 1.25)

    unless is_number(line_height) and line_height >= size,
      do:
        raise(
          ArgumentError,
          "footnote size must be positive and line_height must be at least size"
        )

    for {key, default} <- [separator_height: 16, separator_length: 120, separator_width: 0.5] do
      value = Keyword.get(block.options, key, default)

      unless is_number(value) and value >= 0,
        do: raise(ArgumentError, "#{key} must be non-negative")
    end

    text = "#{block.content.number}. #{block.content.text}"

    lines =
      TextWrapper.wrap(text,
        width: fragment_width(%{block: block}, state.page),
        font: metric_font_for_block(block, state.document),
        size: size,
        hyphenate: Keyword.get(block.options, :hyphenate, false)
      )

    place_footnote_lines(block, lines, state, true, line_height)
  end

  defp place_block(%Block{type: type} = block, state)
       when type in [:image, :svg, :chart, :qr_code, :barcode] do
    state = maybe_page_break_before(block, state)

    image_height =
      if type == :qr_code,
        do: PaperForge.QRCode.size!(block.options),
        else: Keyword.get(block.options, :height, if(type == :chart, do: 180, else: 120))

    caption_height =
      if Keyword.has_key?(block.options, :caption),
        do: Keyword.get(block.options, :caption_line_height, 16),
        else: 0

    height = image_height + caption_height + Keyword.get(block.options, :space_after, 14)

    ensure_fits_empty_page!(block, height, state)

    state =
      if height > available_height(state) and current_page_has_content?(state) do
        next_page(state)
      else
        state
      end

    state =
      add_fragment(state, %{
        id: block.id,
        type: type,
        block: block,
        y: state.cursor_y,
        height: min(height, available_height(state)),
        image_height: image_height
      })

    maybe_page_break_after(block, state)
  end

  defp place_block(%Block{type: :separator} = block, state) do
    state = maybe_page_break_before(block, state)
    height = Keyword.get(block.options, :height, 12)

    ensure_fits_empty_page!(block, height, state)
    state = fit_on_page(block, height, state)

    state =
      add_fragment(state, %{
        id: block.id,
        type: :separator,
        block: block,
        y: state.cursor_y,
        height: height
      })

    maybe_page_break_after(block, state)
  end

  defp place_block(%Block{type: :spacer} = block, state) do
    state = maybe_page_break_before(block, state)
    ensure_fits_empty_page!(block, block.content, state)
    state = fit_on_page(block, block.content, state)

    state =
      add_fragment(state, %{
        id: block.id,
        type: :spacer,
        block: block,
        y: state.cursor_y,
        height: block.content
      })

    maybe_page_break_after(block, state)
  end

  defp place_block(%Block{type: :custom} = block, state) do
    state = maybe_page_break_before(block, state)
    height = Keyword.get(block.options, :height, 0)
    ensure_fits_empty_page!(block, height, state)
    state = fit_on_page(block, height, state)

    state =
      add_fragment(state, %{
        id: block.id,
        type: :custom,
        block: block,
        y: state.cursor_y,
        height: height
      })

    maybe_page_break_after(block, state)
  end

  defp place_footnote_lines(_block, [], state, _first?, _line_height), do: state

  defp place_footnote_lines(block, lines, state, first?, line_height) do
    separator_height =
      if first? and Keyword.get(block.options, :show_separator, true),
        do: Keyword.get(block.options, :separator_height, 16),
        else: 0

    ensure_fits_empty_page!(block, separator_height + line_height, state)
    capacity = floor(max(available_height(state) - separator_height, 0) / line_height)

    state =
      if capacity < 1 and current_page_has_content?(state),
        do: next_page(state),
        else: state

    capacity = max(floor(max(available_height(state) - separator_height, 0) / line_height), 1)
    {visible, remaining} = Enum.split(lines, capacity)
    height = length(visible) * line_height + separator_height
    y = state.bottom_y - height

    fragment = %{
      id: "#{block.id}-footnote-#{state.page_number}",
      type: :footnote,
      block: block,
      y: y + separator_height,
      separator_y: y,
      first?: first?,
      height: height - separator_height,
      lines: visible
    }

    state = add_reserved_fragment(state, fragment, y)

    if remaining == [],
      do: state,
      else: place_footnote_lines(block, remaining, next_page(state), false, line_height)
  end

  defp add_reserved_fragment(state, fragment, new_bottom) do
    [page | remaining_pages] = state.pages
    page = %{page | placements: [placement(fragment, state) | page.placements]}

    %{state | pages: [page | remaining_pages], bottom_y: new_bottom}
  end

  defp place_children(children, state) do
    Enum.reduce(children, state, &place_block/2)
  end

  defp place_text_lines(block, lines, state, first_fragment? \\ true) do
    opts = block.options
    line_h = line_height(block)
    padding = Keyword.get(opts, :padding, 0)
    space_before = Keyword.get(opts, :space_before, 0)
    space_after = Keyword.get(opts, :space_after, default_space_after(block))
    overhead = padding * 2 + space_before + space_after
    line_count = length(lines)
    required_height = line_count * line_h + overhead
    full_page_height = Page.content_height(state.page)

    state =
      if Keyword.get(opts, :keep_together, false) and
           required_height > available_height(state) and required_height <= full_page_height and
           current_page_has_content?(state) do
        next_page(state)
      else
        state
      end

    ensure_fits_empty_page!(block, line_h + overhead, state)
    capacity = max(floor((available_height(state) - overhead) / line_h), 0)
    minimum = min(line_count, Keyword.get(opts, :min_lines_at_top, 2))

    {state, capacity} =
      if current_page_has_content?(state) and (capacity == 0 or capacity < minimum) do
        next = next_page(state)
        {next, max(floor((available_height(next) - overhead) / line_h), 0)}
      else
        {state, capacity}
      end

    {visible, remaining} = Enum.split(lines, capacity)

    {visible, remaining, state} =
      apply_widow_orphan_control(block, visible, remaining, lines, state)

    height = length(visible) * line_h + overhead

    fragment = %{
      id: block.id,
      type: block.type,
      block: block,
      y: state.cursor_y + space_before,
      height: height - space_before,
      lines: visible,
      first_fragment?: first_fragment?
    }

    state = add_fragment(%{state | cursor_y: state.cursor_y + space_before}, fragment)

    if remaining == [] do
      state
    else
      place_text_lines(block, remaining, next_page(state), false)
    end
  end

  defp placement(fragment, state) do
    fragment
    |> Map.put(:page_number, state.page_number)
    |> Map.put(:x, fragment_x(fragment, state.page))
    |> Map.put(:y, fragment_y(fragment))
    |> Map.put(:width, fragment_width(fragment, state.page))
    |> Map.put(:section, Keyword.get(fragment.block.options, :section))
  end

  defp fragment_x(%{block: block}, page),
    do: Keyword.get(block.options, :x, Page.content_left(page))

  defp fragment_y(%{block: block, y: flow_y}),
    do: Keyword.get(block.options, :y, flow_y)

  defp apply_block_layout_options(%Block{} = block, state) do
    block.options
    |> Keyword.get(:layout_options, [])
    |> apply_layout_options(state)
  end

  defp apply_layout_options([], state), do: state

  defp apply_layout_options(options, state) do
    new_render_options =
      Keyword.merge(state.render_options, options)

    new_base_page_options =
      case page_options_from(options) do
        [] ->
          state.base_page_options

        page_options ->
          state.base_page_options
          |> Keyword.merge(page_options)
          |> Keyword.put_new(:origin, :top_left)
      end

    if new_base_page_options == state.base_page_options and
         new_render_options == state.render_options do
      state
    else
      state =
        if current_page_has_content?(state), do: next_page(state), else: state

      new_page_options =
        Engine.apply_sidebar_to_page_options(
          new_base_page_options,
          state.page_number,
          state.sidebar
        )

      page = Geometry.page!(new_page_options)

      [page_spec | remaining_pages] = state.pages

      pages = [
        %{page_spec | options: new_page_options, render_options: new_render_options}
        | remaining_pages
      ]

      %{
        state
        | pages: pages,
          page: page,
          page_options: new_page_options,
          base_page_options: new_base_page_options,
          render_options: new_render_options,
          cursor_y: Page.content_top(page),
          bottom_y: Page.content_bottom(page)
      }
    end
  end

  defp maybe_keep_heading_with_next(block, lines, state) do
    if Keyword.get(block.options, :keep_with_next, true) and current_page_has_content?(state) do
      required_height =
        heading_height_for_lines(block, lines) + Keyword.get(block.options, :min_remaining, 48)

      advance_heading_if_needed(block, lines, state, required_height)
    else
      {state, lines}
    end
  end

  defp advance_heading_if_needed(block, lines, state, required_height) do
    if required_height > available_height(state) do
      prev_width = Page.content_width(state.page)
      next = next_page(state)

      next_lines =
        if Page.content_width(next.page) == prev_width,
          do: lines,
          else: paragraph_lines(block, next)

      {next, next_lines}
    else
      {state, lines}
    end
  end

  defp heading_height_for_lines(block, lines) do
    length(lines) * line_height(block) +
      2 * Keyword.get(block.options, :padding, 0) +
      Keyword.get(block.options, :space_before, 0) +
      Keyword.get(block.options, :space_after, default_space_after(block))
  end

  defp paragraph_lines(block, state) do
    padding = Keyword.get(block.options, :padding, 0)
    width = max(resolved_block_width(block, state.page) - padding * 2, 1)
    white_space = Keyword.get(block.options, :white_space, :normal)
    indent = resolve_text_indent(block.options)

    cond do
      block.type == :rich_text ->
        effective_width = if white_space == :nowrap, do: 1.0e9, else: width
        rich_text_lines(block.content, block, effective_width, state.document)

      white_space == :nowrap ->
        block
        |> block_text()
        |> :binary.split("\n", [:global])
        |> maybe_ellipsize_nowrap_lines(block, width, state.document)

      indent > 0 ->
        wrap_indented_text(
          block_text(block),
          width,
          indent,
          font: metric_font_for_block(block, state.document),
          size: Keyword.get(block.options, :size, default_size(block)),
          hyphenate: Keyword.get(block.options, :hyphenate, false)
        )

      true ->
        TextWrapper.wrap(
          block_text(block),
          width: width,
          font: metric_font_for_block(block, state.document),
          size: Keyword.get(block.options, :size, default_size(block)),
          hyphenate: Keyword.get(block.options, :hyphenate, false)
        )
    end
  end

  defp maybe_ellipsize_nowrap_lines(lines, block, width, document) do
    if Keyword.get(block.options, :text_overflow) == :ellipsis do
      font = metric_font_for_block(block, document)
      size = Keyword.get(block.options, :size, default_size(block))
      Enum.map(lines, &ellipsize_nowrap_line(&1, width, font, size))
    else
      lines
    end
  end

  defp ellipsize_nowrap_line(line, width, font, size) do
    if TextMetrics.width(line, font: font, size: size) <= width do
      line
    else
      ellipsis = "..."
      ellipsis_w = TextMetrics.width(ellipsis, font: font, size: size)
      target_w = max(width - ellipsis_w, 0)
      graphemes = String.graphemes(line)
      fit_count = binary_search_prefix(graphemes, 0, length(graphemes), target_w, font, size)

      prefix =
        graphemes |> Enum.take(fit_count) |> IO.iodata_to_binary() |> String.trim_trailing()

      prefix <> ellipsis
    end
  end

  defp binary_search_prefix(_graphemes, low, high, _target_w, _font, _size) when low >= high,
    do: low

  defp binary_search_prefix(graphemes, low, high, target_w, font, size) do
    mid = div(low + high + 1, 2)
    prefix = graphemes |> Enum.take(mid) |> IO.iodata_to_binary()

    if TextMetrics.width(prefix, font: font, size: size) <= target_w do
      binary_search_prefix(graphemes, mid, high, target_w, font, size)
    else
      binary_search_prefix(graphemes, low, mid - 1, target_w, font, size)
    end
  end

  defp wrap_indented_text(text, width, indent, wrap_opts) do
    case :binary.split(text, "\n") do
      [first_para] ->
        wrap_indented_paragraph(first_para, width, indent, wrap_opts)

      [first_para, tail] ->
        wrap_indented_paragraph(first_para, width, indent, wrap_opts) ++
          TextWrapper.wrap(tail, Keyword.put(wrap_opts, :width, width))
    end
  end

  defp wrap_indented_paragraph("", _width, _indent, _wrap_opts), do: [""]

  defp wrap_indented_paragraph(paragraph, width, indent, wrap_opts) do
    first_width = max(width - indent, 1)

    case TextWrapper.wrap(paragraph, Keyword.put(wrap_opts, :width, first_width)) do
      [single] ->
        [single]

      [first_line | rest] ->
        remainder = Enum.join(rest, " ")
        [first_line | TextWrapper.wrap(remainder, Keyword.put(wrap_opts, :width, width))]
    end
  end

  defp rich_text_lines(runs, block, width, document) do
    runs
    |> Enum.flat_map(fn %{text: text, options: options} ->
      ~r/\n|[^\S\n]+|[^\s]+/u
      |> Regex.scan(text)
      |> Enum.map(fn [token] -> %{text: token, options: options} end)
    end)
    |> Enum.reduce([[]], &append_rich_token(&2, &1, block, width, document))
    |> Enum.reverse()
    |> Enum.map(&Enum.reverse/1)
  end

  defp append_rich_token(lines, %{text: "\n"}, _block, _width, _document), do: [[] | lines]

  defp append_rich_token([[] | _rest] = lines, %{text: text}, _block, _width, _document)
       when text in [" ", "\t"],
       do: lines

  defp append_rich_token([line | rest] = lines, fragment, block, width, document) do
    cond do
      rich_line_width(Enum.reverse([fragment | line]), block, document) <= width ->
        [append_rich_fragment(line, fragment) | rest]

      fragment.text =~ ~r/^\s+$/u ->
        [[] | lines]

      line != [] ->
        append_rich_token([[] | lines], fragment, block, width, document)

      String.length(fragment.text) == 1 ->
        [append_rich_fragment(line, fragment) | rest]

      true ->
        fragment.text
        |> String.graphemes()
        |> Enum.reduce(lines, fn grapheme, current ->
          append_rich_token(current, %{fragment | text: grapheme}, block, width, document)
        end)
    end
  end

  defp append_rich_fragment([%{options: options, text: text} = last | rest], %{
         options: options,
         text: next
       }),
       do: [%{last | text: text <> next} | rest]

  defp append_rich_fragment(line, fragment), do: [fragment | line]

  defp maybe_alias_run_opt(options, flag, target, value) do
    if Keyword.get(options, flag, false) and not Keyword.has_key?(options, target),
      do: Keyword.put(options, target, value),
      else: options
  end

  defp apply_widow_orphan_control(block, visible, remaining, _lines, state) do
    min_top = Keyword.get(block.options, :min_lines_at_top, 2)
    min_bottom = Keyword.get(block.options, :min_lines_at_bottom, 2)

    if remaining != [] and length(remaining) < min_bottom and length(visible) > min_top do
      move = min(min_bottom - length(remaining), length(visible) - min_top)
      {kept, moved} = Enum.split(visible, length(visible) - move)
      {kept, moved ++ remaining, state}
    else
      {visible, remaining, state}
    end
  end

  defp block_text(%Block{content: content}), do: content

  defp default_space_after(%Block{type: :heading}), do: 10
  defp default_space_after(_block), do: 4

  defp builtin_metric_font(:helvetica, :bold, style) when style in [:italic, :oblique],
    do: :helvetica_bold_oblique

  defp builtin_metric_font(:helvetica, :bold, _style), do: :helvetica_bold

  defp builtin_metric_font(:helvetica, _weight, style) when style in [:italic, :oblique],
    do: :helvetica_oblique

  defp builtin_metric_font(:times_roman, :bold, style) when style in [:italic, :oblique],
    do: :times_bold_italic

  defp builtin_metric_font(:times_roman, :bold, _style), do: :times_bold

  defp builtin_metric_font(:times_roman, _weight, style) when style in [:italic, :oblique],
    do: :times_italic

  defp builtin_metric_font(:courier, :bold, style) when style in [:italic, :oblique],
    do: :courier_bold_oblique

  defp builtin_metric_font(:courier, :bold, _style), do: :courier_bold

  defp builtin_metric_font(:courier, _weight, style) when style in [:italic, :oblique],
    do: :courier_oblique

  defp builtin_metric_font(font, _weight, _style), do: font
end
