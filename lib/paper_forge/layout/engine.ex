defmodule PaperForge.Layout.Engine do
  @moduledoc false

  alias PaperForge.Compliance
  alias PaperForge.Document
  alias PaperForge.Flow
  alias PaperForge.Layout.Block
  alias PaperForge.Layout.Engine.Boxes
  alias PaperForge.Layout.Engine.Flow, as: FlowEngine
  alias PaperForge.Layout.Engine.Navigation
  alias PaperForge.Layout.Engine.Renderer
  alias PaperForge.Layout.Geometry
  alias PaperForge.LayoutError
  alias PaperForge.Page
  alias PaperForge.PageContext
  alias PaperForge.PageTemplateError
  alias PaperForge.Theme

  @default_page_options [size: :a4, origin: :top_left, margins: 72]

  @spec render(Document.t(), Flow.t(), keyword()) :: {Document.t(), map()}
  def render(%Document{} = document, %Flow{} = flow, options \\ []) do
    page_options = resolve_initial_page_options(document, options)
    sidebar = options |> Keyword.get(:sidebar) |> normalize_sidebar()
    sidebar_placements = measure_sidebar_content(sidebar, document)

    source_blocks =
      flow.blocks
      |> Enum.reverse()
      |> expand_blocks(nil, options, document)
      |> materialize_notes()
      |> materialize_document_numbering()

    Navigation.validate_navigation!(source_blocks)

    {blocks, pages} =
      Navigation.paginate_resolved(source_blocks, page_options, document, options, sidebar)

    total_pages =
      length(pages)

    section_contexts = section_page_contexts(pages)

    {_running_heading, document, rendered_pages, _remaining_sections} =
      pages
      |> Enum.with_index(1)
      |> Enum.reduce({nil, document, [], section_contexts}, fn {page_spec, page_number},
                                                               {running_heading, current_document,
                                                                rendered,
                                                                [section_ctx | rest_sections]} ->
        placements = page_spec.placements
        page_options = page_spec.options
        render_options = page_spec.render_options
        next_running_heading = latest_heading(placements) || running_heading
        base_page = Geometry.page!(page_options)

        context =
          page_context(
            base_page,
            page_number,
            total_pages,
            placements,
            section_ctx,
            next_running_heading
          )

        page =
          base_page
          |> render_sidebar(sidebar, sidebar_placements, context, current_document)
          |> render_template(:header, render_options, context)
          |> Renderer.render_placements(placements, context, current_document)
          |> render_template(:footer, render_options, context)

        {
          next_running_heading,
          PaperForge.add_page(current_document, page),
          [page | rendered],
          rest_sections
        }
      end)

    placements = Enum.flat_map(pages, & &1.placements)

    document =
      if Keyword.get(options, :auto_tag, false) do
        Compliance.tag_from_layout(document, placements, options)
      else
        document
      end

    report =
      %{
        pages: total_pages,
        blocks: length(blocks),
        placements: placements,
        warnings: [],
        measurements:
          Enum.map(placements, fn placement ->
            Map.take(placement, [:id, :type, :page_number, :width, :height, :x, :y])
          end),
        rendered_pages: Enum.reverse(rendered_pages)
      }

    {document, report}
  end

  @doc false
  def measure_fragment(blocks, width, document),
    do: Boxes.measure_fragment(blocks, width, document)

  @doc false
  def render_fragment(page, placements, x, y, width, document),
    do: Boxes.render_fragment(page, placements, x, y, width, document)

  @doc false
  def apply_sidebar_to_page_options(page_options, _page_number, nil), do: page_options

  def apply_sidebar_to_page_options(page_options, page_number, sidebar) do
    if sidebar_active?(sidebar, page_number) do
      base_page = Geometry.page!(page_options)
      margins = base_page.margins
      inset = sidebar.width + sidebar.gap

      new_margins =
        case sidebar.side do
          :left ->
            [
              top: margins.top,
              right: margins.right,
              bottom: margins.bottom,
              left: max(margins.left, inset)
            ]

          :right ->
            [
              top: margins.top,
              right: max(margins.right, inset),
              bottom: margins.bottom,
              left: margins.left
            ]
        end

      if base_page.width - new_margins[:left] - new_margins[:right] <= 0 do
        raise ArgumentError, "sidebar width and gap exceed page content width"
      end

      Keyword.put(page_options, :margins, new_margins)
    else
      page_options
    end
  end

  defp materialize_notes(blocks) do
    {_next, _notes, materialized} =
      Enum.reduce(blocks, {1, [], []}, fn
        %Block{type: :footnote, content: %{number: number, text: text}} = block,
        {next, notes, acc} ->
          assigned = if number == :auto, do: next, else: number
          next = max(next, assigned + 1)
          note = %{number: assigned, text: text}
          {next, [note | notes], [%{block | content: note} | acc]}

        %Block{type: :endnotes} = block, {next, notes, acc} ->
          title =
            Block.new(
              :heading,
              Keyword.get(block.options, :title, "Endnotes"),
              Keyword.merge(
                [level: 2, size: 12, space_after: 8],
                Keyword.get(block.options, :heading_options, [])
              )
            )

          selected_notes = endnote_entries(block.content, notes)

          entries =
            selected_notes
            |> Enum.map(fn note ->
              Block.new(
                :paragraph,
                "#{note.number}. #{note.text}",
                [
                  size: 9,
                  line_height: Keyword.get(block.options, :size, 9) * 1.35,
                  space_after: 4
                ]
                |> Keyword.merge(Keyword.drop(block.options, [:title, :heading_options]))
              )
            end)

          {next, notes, Enum.reverse([title | entries], acc)}

        block, state ->
          {next, notes, acc} = state
          {next, notes, [block | acc]}
      end)

    Enum.reverse(materialized)
  end

  defp endnote_entries(value, notes) when value in [nil, []], do: Enum.reverse(notes)

  defp endnote_entries(values, _notes),
    do: Enum.map(values, fn {number, text} -> %{number: number, text: text} end)

  defp materialize_document_numbering(blocks) do
    {numbered, _counters} =
      Enum.map_reduce(blocks, %{figure: 0, table: 0}, fn block, counters ->
        case {block.type, Keyword.get(block.options, :numbered, false)} do
          {:image, true} ->
            number = counters.figure + 1
            label = Keyword.get(block.options, :caption_label, "Figure")
            caption = Keyword.get(block.options, :caption, "")
            destination = Keyword.get(block.options, :destination, "figure-#{number}")

            block =
              %{
                block
                | options:
                    block.options
                    |> Keyword.put(:caption, numbered_caption(label, number, caption))
                    |> Keyword.put(:destination, destination)
                    |> Keyword.put(:number, number)
              }

            {block, %{counters | figure: number}}

          {:table, true} ->
            number = counters.table + 1
            label = Keyword.get(block.options, :caption_label, "Table")
            caption = Keyword.get(block.options, :caption, "")
            destination = Keyword.get(block.options, :destination, "table-#{number}")

            caption_block =
              Block.new(
                :paragraph,
                numbered_caption(label, number, caption),
                destination: destination,
                size: Keyword.get(block.options, :caption_size, 9),
                space_after: Keyword.get(block.options, :caption_space_after, 6),
                keep_together: true
              )

            {[caption_block, %{block | options: Keyword.put(block.options, :number, number)}],
             %{counters | table: number}}

          _other ->
            {block, counters}
        end
      end)

    List.flatten(numbered)
  end

  defp numbered_caption(label, number, ""), do: "#{label} #{number}"
  defp numbered_caption(label, number, caption), do: "#{label} #{number}. #{caption}"

  defp expand_blocks(blocks, section, options, document) do
    Enum.flat_map(blocks, fn
      %Block{type: :component, content: %{name: name, assigns: assigns}} = block ->
        expand_component_block(block, name, assigns, section, options, document)

      %Block{type: :section, content: section_id, children: children, options: block_options} =
          block ->
        section_options =
          options
          |> Keyword.merge(resolve_section_template_options(block_options, document))
          |> Keyword.merge(Keyword.drop(block_options, [:title, :children]))

        heading =
          case Keyword.get(block_options, :title) do
            nil ->
              []

            title ->
              section_heading_blocks(
                block.id,
                title,
                section_id,
                block_options,
                section_options,
                document
              )
          end

        expanded_children =
          expand_blocks(children, section_id, section_options, document)

        page_break =
          if Keyword.get(block_options, :page_break_after, false) do
            [Block.new(:page_break, nil, layout_options: section_options)]
          else
            []
          end

        heading ++ expanded_children ++ page_break

      %Block{type: :visual, children: children} = block ->
        [
          %{
            apply_style(block, document)
            | children: expand_blocks(children, section, options, document)
          }
        ]

      %Block{type: :container, children: children} = block ->
        [
          %{
            block
            | children:
                children
                |> expand_blocks(section, options, document),
              options:
                block.options
                |> Keyword.put_new(:section, section)
                |> Keyword.put_new(:layout_options, options)
          }
        ]

      %Block{} = block ->
        styled = apply_style(block, document)

        [
          %{
            styled
            | options:
                styled.options
                |> Keyword.put_new(:section, section)
                |> Keyword.put_new(:layout_options, options)
          }
        ]
    end)
  end

  defp section_heading_blocks(id, title, section_id, block_options, section_options, document) do
    heading_block =
      Block.new(:heading, title,
        id: "#{id}-heading",
        level: 1,
        destination: section_id,
        bookmark: true,
        page_break_before: Keyword.get(block_options, :page_break_before, false),
        section: section_id,
        layout_options: section_options
      )

    if document.theme, do: [apply_style(heading_block, document)], else: [heading_block]
  end

  defp apply_style(%Block{} = block, document) do
    named_style = Keyword.get(block.options, :style)
    type_style = Map.get(document.styles, block.type, [])

    selected_style =
      if is_atom(named_style) or is_binary(named_style),
        do: Map.get(document.styles, named_style, []),
        else: []

    merged =
      Keyword.merge(
        type_style,
        Keyword.merge(selected_style, Keyword.delete(block.options, :style))
      )

    options =
      case document.theme do
        nil ->
          merged

        %Theme{} = theme ->
          theme_opts = theme_block_options(block, theme)

          theme_opts =
            if Keyword.has_key?(merged, :size) and not Keyword.has_key?(merged, :line_height) do
              Keyword.delete(theme_opts, :line_height)
            else
              theme_opts
            end

          Keyword.merge(theme_opts, merged)
      end

    %{block | options: options}
  end

  defp theme_block_options(%Block{type: :heading} = block, theme) do
    level = Keyword.get(block.options, :level, 1)
    Theme.heading_options(theme, level)
  end

  defp theme_block_options(%Block{type: :paragraph}, theme), do: Theme.paragraph_options(theme)
  defp theme_block_options(%Block{type: :table}, theme), do: Theme.table_options(theme)
  defp theme_block_options(%Block{type: :chart}, theme), do: Theme.chart_options(theme)
  defp theme_block_options(_block, _theme), do: []

  defp resolve_initial_page_options(%Document{theme: nil}, options) do
    @default_page_options
    |> Keyword.merge(FlowEngine.page_options_from(options))
    |> Keyword.put_new(:origin, :top_left)
  end

  defp resolve_initial_page_options(%Document{theme: %Theme{} = theme}, options) do
    @default_page_options
    |> Keyword.merge(Theme.page_options(theme))
    |> Keyword.merge(FlowEngine.page_options_from(options))
    |> Keyword.put_new(:origin, :top_left)
  end

  defp expand_component_block(block, name, assigns, section, options, document) do
    case Map.fetch(document.components, name) do
      {:ok, renderer} ->
        renderer.(assigns)
        |> Map.fetch!(:blocks)
        |> Enum.reverse()
        |> Enum.map(fn child ->
          %{child | options: Keyword.merge(block.options, child.options)}
        end)
        |> expand_blocks(section, Keyword.merge(options, block.options), document)

      :error ->
        raise LayoutError,
          reason: :unknown_component,
          block_id: block.id,
          block_type: :component,
          metadata: %{component: name}
    end
  end

  defp resolve_section_template_options(block_options, document) do
    case Keyword.get(block_options, :template) do
      nil ->
        []

      template ->
        case Document.resolve_page_template(document, template) do
          {:ok, template_options} ->
            template_options

          :error ->
            raise PageTemplateError,
              reason: :unknown_template,
              template: template

          {:error, :cycle} ->
            raise PageTemplateError,
              reason: :template_cycle,
              template: template
        end
    end
  end

  defp page_context(
         page,
         page_number,
         total_pages,
         placements,
         section_context,
         running_heading
       ) do
    heading = running_heading || latest_heading(placements)

    %PageContext{
      page_number: page_number,
      total_pages: total_pages,
      section_page_number: section_context.page_number,
      section_total_pages: section_context.total_pages,
      page_width: page.width,
      page_height: page.height,
      content_left: Page.content_left(page),
      content_top: Page.content_top(page),
      content_right: Page.content_left(page) + Page.content_width(page),
      content_bottom: Page.content_bottom(page),
      content_width: Page.content_width(page),
      content_height: Page.content_height(page),
      section: current_section(placements),
      current_heading: heading
    }
  end

  defp latest_heading(placements) do
    Enum.reduce(placements, nil, fn
      %{type: :heading, block: %Block{content: text}}, _acc when is_binary(text) -> text
      %{type: :heading, lines: [heading | _rest]}, _acc -> heading
      _placement, acc -> acc
    end)
  end

  defp current_section(placements) do
    placements
    |> Enum.find_value(fn placement ->
      Keyword.get(placement.block.options, :section)
    end)
  end

  defp section_page_contexts(pages) do
    sections = Enum.map(pages, &current_section(&1.placements))
    totals = Enum.frequencies(sections)

    {contexts, _counts} =
      Enum.map_reduce(sections, %{}, fn section, counts ->
        page_number = Map.get(counts, section, 0) + 1

        {
          %{section: section, page_number: page_number, total_pages: Map.fetch!(totals, section)},
          Map.put(counts, section, page_number)
        }
      end)

    contexts
  end

  defp render_template(page, _key, [], _context), do: page

  defp render_template(page, key, options, context) do
    case template_value(key, options, context) do
      nil -> page
      fun when is_function(fun, 2) -> fun.(page, context)
      text when is_binary(text) -> render_template_text(page, key, text, context)
    end
  end

  defp template_value(key, options, context) do
    {first_key, last_key, even_key, odd_key} = template_variant_keys(key)

    variant_key =
      [
        {context.page_number == 1, first_key},
        {context.page_number == context.total_pages, last_key},
        {rem(context.page_number, 2) == 0, even_key},
        {rem(context.page_number, 2) == 1, odd_key}
      ]
      |> Enum.find_value(key, fn {matches?, candidate} ->
        if matches? and Keyword.has_key?(options, candidate), do: candidate
      end)

    options
    |> Keyword.get(variant_key)
    |> resolve_conditional_template(context)
  end

  defp template_variant_keys(:header),
    do: {:first_header, :last_header, :even_header, :odd_header}

  defp template_variant_keys(:footer),
    do: {:first_footer, :last_footer, :even_footer, :odd_footer}

  defp resolve_conditional_template(value, context) when is_map(value) do
    selected_key =
      [
        {context.page_number == 1, :first},
        {context.page_number == context.total_pages, :last},
        {rem(context.page_number, 2) == 0, :even},
        {rem(context.page_number, 2) == 1, :odd}
      ]
      |> Enum.find_value(:default, fn {matches?, candidate} ->
        if matches? and Map.has_key?(value, candidate), do: candidate
      end)

    Map.get(value, selected_key)
  end

  defp resolve_conditional_template(value, context) when is_list(value) do
    if Keyword.keyword?(value) do
      value |> Map.new() |> resolve_conditional_template(context)
    else
      value
    end
  end

  defp resolve_conditional_template(value, _context), do: value

  defp render_template_text(page, :header, text, context) do
    Page.text(page, interpolate_template_text(text, context),
      x: context.content_left,
      y: Geometry.template_baseline!(page, :header, 9),
      width: context.content_width,
      align: :center,
      size: 9
    )
  end

  defp render_template_text(page, :footer, text, context) do
    Page.text(page, interpolate_template_text(text, context),
      x: context.content_left,
      y: Geometry.template_baseline!(page, :footer, 9),
      width: context.content_width,
      align: :center,
      size: 9
    )
  end

  defp interpolate_template_text(text, context) do
    text
    |> String.replace("{page}", Integer.to_string(context.page_number))
    |> String.replace("{total}", Integer.to_string(context.total_pages))
    |> String.replace("{section_page}", Integer.to_string(context.section_page_number))
    |> String.replace("{section_total}", Integer.to_string(context.section_total_pages))
  end

  defp normalize_sidebar(nil), do: nil

  defp normalize_sidebar(opts) when is_list(opts) do
    opts |> Map.new() |> normalize_sidebar()
  end

  defp normalize_sidebar(opts) when is_map(opts) do
    width = Map.get(opts, :width)

    unless is_number(width) and width > 0 do
      raise ArgumentError, "sidebar :width must be a positive number, got: #{inspect(width)}"
    end

    side = Map.get(opts, :side, :left)

    unless side in [:left, :right] do
      raise ArgumentError, "sidebar :side must be :left or :right, got: #{inspect(side)}"
    end

    padding = Map.get(opts, :padding, 18)
    gap = Map.get(opts, :gap, 18)
    inner_width = width - padding * 2

    if inner_width <= 0 do
      raise ArgumentError, "sidebar padding consumes the entire sidebar width"
    end

    pages = validate_sidebar_pages!(Map.get(opts, :pages, :all))
    content = validate_sidebar_content!(Map.get(opts, :content))

    %{
      width: width,
      side: side,
      background: Map.get(opts, :background),
      padding: padding,
      gap: gap,
      inner_width: inner_width,
      pages: pages,
      content: content
    }
  end

  defp normalize_sidebar(other) do
    raise ArgumentError, "sidebar must be a keyword list or map, got: #{inspect(other)}"
  end

  defp validate_sidebar_pages!(pages) when pages in [:all, :first], do: pages
  defp validate_sidebar_pages!(%Range{} = pages), do: pages

  defp validate_sidebar_pages!(pages) when is_list(pages) do
    if Enum.all?(pages, &(is_integer(&1) and &1 > 0)) do
      pages
    else
      raise ArgumentError, "sidebar :pages list must contain positive integers"
    end
  end

  defp validate_sidebar_pages!(other) do
    raise ArgumentError,
          "sidebar :pages must be :all, :first, a Range, or a list of page numbers, got: #{inspect(other)}"
  end

  defp validate_sidebar_content!(nil), do: nil

  defp validate_sidebar_content!(fun)
       when is_function(fun, 1) or is_function(fun, 3),
       do: fun

  defp validate_sidebar_content!(other) do
    raise ArgumentError,
          "sidebar :content must be nil, a 1-arity flow builder, or a 3-arity drawer, got: #{inspect(other)}"
  end

  defp sidebar_active?(%{pages: :all}, _page_number), do: true
  defp sidebar_active?(%{pages: :first}, page_number), do: page_number == 1
  defp sidebar_active?(%{pages: %Range{} = range}, page_number), do: page_number in range
  defp sidebar_active?(%{pages: pages}, page_number), do: page_number in pages

  defp measure_sidebar_content(nil, _document), do: []

  defp measure_sidebar_content(%{content: fun, inner_width: inner_width}, document)
       when is_function(fun, 1) do
    flow = Flow.new() |> fun.()
    blocks = flow.blocks |> Enum.reverse() |> expand_blocks(nil, [], document)
    {placements, _height} = measure_fragment(blocks, inner_width, document)
    placements
  end

  defp measure_sidebar_content(_sidebar, _document), do: []

  defp render_sidebar(page, nil, _placements, _context, _document), do: page

  defp render_sidebar(page, sidebar, placements, context, document) do
    if sidebar_active?(sidebar, context.page_number) do
      x = if sidebar.side == :left, do: 0, else: page.width - sidebar.width

      rect = %{
        x: x,
        y: 0,
        width: sidebar.width,
        height: page.height,
        padding: sidebar.padding,
        side: sidebar.side
      }

      page
      |> maybe_draw_sidebar_background(rect, sidebar.background)
      |> draw_sidebar_content(sidebar, placements, rect, context, document)
    else
      page
    end
  end

  defp maybe_draw_sidebar_background(page, _rect, nil), do: page

  defp maybe_draw_sidebar_background(page, rect, color) do
    Page.rectangle(page,
      x: rect.x,
      y: rect.y,
      width: rect.width,
      height: rect.height,
      fill: true,
      stroke: false,
      fill_color: color
    )
  end

  defp draw_sidebar_content(page, %{content: nil}, _placements, _rect, _context, _document),
    do: page

  defp draw_sidebar_content(page, %{content: fun}, _placements, rect, context, _document)
       when is_function(fun, 3) do
    fun.(page, rect, context)
  end

  defp draw_sidebar_content(page, sidebar, placements, rect, _context, document) do
    render_fragment(
      page,
      placements,
      rect.x + sidebar.padding,
      sidebar.padding,
      sidebar.inner_width,
      document
    )
  end
end
