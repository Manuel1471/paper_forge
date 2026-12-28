defmodule PaperForge.Layout.Engine do
  @moduledoc false

  alias PaperForge.Compliance
  alias PaperForge.Document
  alias PaperForge.Flow
  alias PaperForge.FontRegistry
  alias PaperForge.Layout.Block
  alias PaperForge.Layout.Geometry
  alias PaperForge.Layout.Visual
  alias PaperForge.LayoutError
  alias PaperForge.NavigationError
  alias PaperForge.Page
  alias PaperForge.PageContext
  alias PaperForge.PageTemplateError
  alias PaperForge.PerformanceCache
  alias PaperForge.TableError
  alias PaperForge.TextMetrics
  alias PaperForge.TextWrapper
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

    validate_navigation!(source_blocks)

    {blocks, pages} =
      paginate_resolved(source_blocks, page_options, document, options, sidebar)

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
          |> render_placements(placements, context, current_document)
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
  def measure_fragment(blocks, width, document) do
    blocks = Enum.map(blocks, &local_block!(&1, width))
    pages = paginate(blocks, [size: {width, 1_000_000}, margins: 0], document, [])

    placements =
      case pages do
        [] -> []
        [page] -> page.placements
        _ -> raise ArgumentError, "visual children cannot contain page breaks"
      end

    height = placements |> Enum.map(&(&1.y + &1.height)) |> Enum.max(fn -> 0 end)
    {placements, height}
  end

  defp local_block!(block, width) do
    forbidden = [
      :page_break,
      :section,
      :footnote,
      :endnotes,
      :table_of_contents,
      :reference
    ]

    opts = block.options

    absolute? = Enum.any?([:x, :y], &Keyword.has_key?(opts, &1))

    page_break? =
      Enum.any?([:page_break_before, :page_break_after], &Keyword.get(opts, &1, false))

    if block.type in forbidden or absolute? or page_break? do
      raise ArgumentError,
            "visual children use local flow coordinates; page navigation and absolute x/y are unsupported"
    end

    validate_local_width!(Keyword.get(opts, :width, width), width)

    %{
      block
      | options: Keyword.drop(opts, [:layout_options, :section]),
        children: Enum.map(block.children, &local_block!(&1, width))
    }
  end

  defp validate_local_width!(:content, _width), do: :ok
  defp validate_local_width!(:intrinsic, _width), do: :ok
  defp validate_local_width!(:fill, _width), do: :ok

  defp validate_local_width!({:percent, pct}, _width)
       when is_number(pct) and pct > 0 and pct <= 100,
       do: :ok

  defp validate_local_width!({:calc, pct, offset}, _width)
       when is_number(pct) and is_number(offset),
       do: :ok

  defp validate_local_width!(value, width)
       when is_number(value) and value > 0 and value <= width,
       do: :ok

  defp validate_local_width!(_value, _width),
    do: raise(ArgumentError, "child width exceeds its visual cell")

  @doc false
  def render_fragment(page, placements, x, y, width, document) do
    margins = page.margins
    local = %{page | margins: %{margins | left: x, right: page.width - x - width}}

    shifted =
      Enum.map(placements, fn placement ->
        %{placement | x: placement.x + x, y: placement.y + y}
      end)

    rendered = render_placements(local, shifted, %PageContext{}, document)
    %{rendered | margins: margins}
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
    |> Keyword.merge(page_options_from(options))
    |> Keyword.put_new(:origin, :top_left)
  end

  defp resolve_initial_page_options(%Document{theme: %Theme{} = theme}, options) do
    @default_page_options
    |> Keyword.merge(Theme.page_options(theme))
    |> Keyword.merge(page_options_from(options))
    |> Keyword.put_new(:origin, :top_left)
  end

  defp paginate_resolved(source_blocks, page_options, document, options, sidebar) do
    if navigation_sensitive?(source_blocks) do
      paginate_until_navigation_stabilizes(
        source_blocks,
        page_options,
        document,
        options,
        sidebar
      )
    else
      {source_blocks, paginate(source_blocks, page_options, document, options, sidebar)}
    end
  end

  defp navigation_sensitive?(blocks) do
    Enum.any?(blocks, &(&1.type in [:table_of_contents, :reference]))
  end

  defp paginate_until_navigation_stabilizes(
         source_blocks,
         page_options,
         document,
         options,
         sidebar
       ) do
    Enum.reduce_while(1..4, {%{}, nil, nil}, fn _pass, {page_map, _blocks, _pages} ->
      blocks = materialize_navigation(source_blocks, page_map)
      pages = paginate(blocks, page_options, document, options, sidebar)
      next_page_map = destination_page_map(pages)

      if next_page_map == page_map do
        {:halt, {blocks, pages}}
      else
        {:cont, {next_page_map, blocks, pages}}
      end
    end)
    |> case do
      {blocks, pages} when is_list(blocks) ->
        {blocks, pages}

      {page_map, _blocks, _pages} ->
        blocks = materialize_navigation(source_blocks, page_map)
        {blocks, paginate(blocks, page_options, document, options, sidebar)}
    end
  end

  defp destination_page_map(pages) do
    pages
    |> Enum.flat_map(&navigation_placements(&1.placements))
    |> Enum.reduce(%{}, fn
      %{type: :heading, block: block, page_number: page_number}, acc ->
        case Keyword.get(block.options, :destination, true) do
          false -> acc
          true -> Map.put(acc, normalize_destination(block.id), page_number)
          destination -> Map.put(acc, normalize_destination(destination), page_number)
        end

      %{block: block, page_number: page_number}, acc ->
        case Keyword.get(block.options, :destination, false) do
          false -> acc
          destination -> Map.put(acc, normalize_destination(destination), page_number)
        end

      _placement, acc ->
        acc
    end)
  end

  defp navigation_blocks(%Block{type: type, children: children})
       when type in [:visual, :container],
       do: Enum.flat_map(children, &navigation_blocks/1)

  defp navigation_blocks(block), do: [block]

  defp navigation_placements(placements) do
    Enum.flat_map(placements, fn
      %{type: :visual, plan: plan, page_number: number} ->
        plan.items
        |> Enum.flat_map(&Map.get(&1, :placements, []))
        |> Enum.map(&Map.put(&1, :page_number, number))
        |> navigation_placements()

      placement ->
        [placement]
    end)
  end

  defp materialize_navigation(blocks, page_map) do
    entries =
      blocks
      |> Enum.flat_map(&navigation_blocks/1)
      |> Enum.filter(&(&1.type == :heading))
      |> Enum.reject(&(Keyword.get(&1.options, :destination, true) == false))
      |> Enum.map(fn heading ->
        destination =
          case Keyword.get(heading.options, :destination, true) do
            true -> heading.id
            value -> value
          end

        {heading.content, Keyword.get(heading.options, :level, 1), destination}
      end)

    Enum.flat_map(blocks, fn
      %Block{type: :table_of_contents} = block ->
        title = Keyword.get(block.options, :title, "Contents")
        levels = Keyword.get(block.options, :levels, 1..6)
        entries = Enum.filter(entries, fn {_text, level, _destination} -> level in levels end)

        title_block =
          Block.new(
            :heading,
            title,
            block.options
            |> Keyword.merge(Keyword.get(block.options, :heading_options, []))
            |> Keyword.merge(destination: false, bookmark: false, level: 2)
          )

        entry_blocks =
          Enum.map(entries, &build_toc_entry_block(&1, block, page_map))

        [title_block | entry_blocks]

      %Block{type: :reference, content: destination} = block ->
        page = Map.get(page_map, normalize_destination(destination), "?")
        prefix = Keyword.get(block.options, :prefix, "See page ")

        text =
          case Keyword.get(block.options, :text) do
            nil -> "#{prefix}#{page}"
            template -> String.replace(template, "{page}", to_string(page))
          end

        [
          %{
            block
            | type: :paragraph,
              content: text,
              options: Keyword.put(block.options, :link_to, destination)
          }
        ]

      block ->
        [block]
    end)
  end

  defp toc_entry_options(entry_options, options, entry) do
    if is_function(Keyword.get(options, :entry_formatter), 1),
      do: entry_options,
      else: Keyword.put(entry_options, :toc_entry, entry)
  end

  defp build_toc_entry_block({text, level, destination}, block, page_map) do
    text = navigation_entry_text(text, block.options)
    page = Map.get(page_map, normalize_destination(destination), "?")
    indent = max(level - 1, 0) * Keyword.get(block.options, :indent, 14)
    leader = Keyword.get(block.options, :leader, ".")

    entry_options =
      Keyword.merge(block.options,
        destination: false,
        bookmark: false,
        link_to: destination,
        space_after: Keyword.get(block.options, :space_after, 2)
      )
      |> Keyword.merge(
        block.options
        |> Keyword.get(:level_styles, %{})
        |> Map.new()
        |> Map.get(level, [])
      )
      |> put_toc_entry_x(block.options, indent)

    entry_text =
      format_toc_entry_text(
        Keyword.get(block.options, :entry_formatter),
        %{title: text, level: level, destination: destination, page: page}
      )

    entry_options = toc_entry_options(entry_options, block.options, {text, page, leader, indent})
    Block.new(:paragraph, entry_text, entry_options)
  end

  defp put_toc_entry_x(entry_options, block_options, indent) do
    case Keyword.fetch(block_options, :x) do
      {:ok, x} -> Keyword.put(entry_options, :x, x + indent)
      :error -> Keyword.delete(entry_options, :x)
    end
  end

  defp format_toc_entry_text(formatter, entry) when is_function(formatter, 1) do
    formatter.(entry)
  end

  defp format_toc_entry_text(_formatter, %{title: text, page: page}), do: "#{text} #{page}"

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

  defp prepare_toc_entry(block, state) do
    case Keyword.get(block.options, :toc_entry) do
      nil ->
        block

      {text, page, leader, indent} ->
        width = fragment_width(%{block: block}, state.page) - indent
        font = metric_font_for_block(block, state.document)
        size = Keyword.get(block.options, :size, 12)
        fixed = TextMetrics.width("#{text}  #{page}", font: font, size: size)
        step = TextMetrics.width(leader, font: font, size: size)
        count = if step > 0, do: max(0, floor((width - fixed) / step)), else: 0

        options =
          block.options
          |> Keyword.put_new(:x, Page.content_left(state.page) + indent)
          |> Keyword.put(:width, width)
          |> Keyword.delete(:toc_entry)

        %{block | content: "#{text} #{String.duplicate(leader, count)} #{page}", options: options}
    end
  end

  defp navigation_entry_text(text, options) do
    if Keyword.get(options, :single_line_entries, false),
      do: String.replace(text, "\n", " "),
      else: text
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

  defp paginate(blocks, page_options, document, options, sidebar \\ nil) do
    effective_page_options = apply_sidebar_to_page_options(page_options, 1, sidebar)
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

  defp place_block(%Block{type: :page_break} = block, state) do
    block
    |> apply_block_layout_options(state)
    |> next_page()
  end

  defp place_block(%Block{type: :visual} = block, state) do
    if block.content in [:box, :column] and Keyword.get(block.options, :breakable, false) do
      place_breakable_visual(block, state)
    else
      place_unbreakable_visual(block, state)
    end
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
    block = prepare_toc_entry(block, state)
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
    height = block_height(block, state) + Keyword.get(block.options, :space_after, 10)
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
    state = maybe_page_break_before(block, state)
    repeat_header = Keyword.get(block.options, :repeat_header, true)
    space_after = Keyword.get(block.options, :space_after, 14)
    measure_ctx = table_measure_context(block, state)
    {header, _header_spans} = measure_table_row(block.content.columns, measure_ctx, true, %{})

    {rows, _active_spans} =
      Enum.map_reduce(block.content.rows, %{}, fn row, spans ->
        measure_table_row(row, measure_ctx, false, spans)
      end)

    place_table_rows(rows, header, {repeat_header, space_after}, block, state, 1, true)
    |> then(&maybe_page_break_after(block, &1))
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

  defp place_unbreakable_visual(block, state) do
    state = maybe_page_break_before(block, state)
    plan = Visual.measure(block, Page.content_width(state.page), state.document)

    before =
      Keyword.get(block.options, :space_before, 0) + Keyword.get(block.options, :margin_top, 0)

    after_space =
      Keyword.get(block.options, :space_after, 12) + Keyword.get(block.options, :margin_bottom, 0)

    state
    |> then(&place_measured_visual(block, plan, before, after_space, &1))
    |> then(&maybe_page_break_after(block, &1))
  end

  defp place_measured_visual(block, plan, before, after_space, state) do
    height = before + plan.height + after_space
    ensure_fits_empty_page!(block, height, state)
    state = fit_on_page(block, height, state)

    offset =
      case Keyword.get(block.options, :align, :left) do
        :left -> 0
        :center -> (Page.content_width(state.page) - plan.width) / 2
        :right -> Page.content_width(state.page) - plan.width
      end

    if Keyword.has_key?(block.options, :y),
      do: raise(ArgumentError, "use overlay offsets instead of absolute visual y")

    left = Keyword.get(block.options, :x, Page.content_left(state.page) + offset)

    if left < Page.content_left(state.page) or
         left + plan.width >
           Page.content_left(state.page) + Page.content_width(state.page) + 0.001,
       do: raise(ArgumentError, "visual x exceeds page bounds")

    block = %{
      block
      | options:
          block.options
          |> Keyword.put(:width, plan.width)
          |> Keyword.put_new(:x, Page.content_left(state.page) + offset)
    }

    add_fragment(%{state | cursor_y: state.cursor_y + before}, %{
      id: block.id,
      type: :visual,
      block: block,
      y: state.cursor_y + before,
      height: height - before,
      plan: plan
    })
  end

  defp place_breakable_visual(block, state) do
    state = maybe_page_break_before(block, state)
    plan = Visual.measure(block, Page.content_width(state.page), state.document)

    before =
      Keyword.get(block.options, :space_before, 0) + Keyword.get(block.options, :margin_top, 0)

    after_space =
      Keyword.get(block.options, :space_after, 12) + Keyword.get(block.options, :margin_bottom, 0)

    height = before + plan.height + after_space

    if height <= available_height(state) or block.children == [] do
      state
      |> then(&place_measured_visual(block, plan, before, after_space, &1))
      |> then(&maybe_page_break_after(block, &1))
    else
      {pad_top, pad_right, pad_bottom, pad_left} = plan.padding_sides
      inner_width = plan.width - pad_left - pad_right

      child_pairs =
        Enum.map(block.children, fn child ->
          {_placements, child_height} = measure_fragment([child], inner_width, state.document)
          {child, child_height}
        end)

      spec = %{
        block: block,
        pad_y: pad_top + pad_bottom,
        gap: Keyword.get(plan.options, :gap, 12),
        before: before,
        after_space: after_space
      }

      place_breakable_slices(child_pairs, spec, true, 1, state)
    end
  end

  defp place_breakable_slices([], _spec, _first?, _part, state), do: state

  defp place_breakable_slices(child_pairs, spec, first?, part, state) do
    slice_before = if first?, do: spec.before, else: 0
    avail = available_height(state) - slice_before

    case take_breakable_slice(child_pairs, avail, spec.pad_y, spec.gap) do
      {[], [{_first_child, first_height} | _]} ->
        if current_page_has_content?(state) do
          place_breakable_slices(child_pairs, spec, first?, part, next_page(state))
        else
          ensure_fits_empty_page!(spec.block, slice_before + spec.pad_y + first_height, state)
        end

      {taken, rest} ->
        last? = rest == []
        slice_after = if last?, do: spec.after_space, else: 0
        slice_block = build_breakable_slice_block(spec.block, taken, part, first?, last?)
        slice_plan = Visual.measure(slice_block, Page.content_width(state.page), state.document)
        state = place_measured_visual(slice_block, slice_plan, slice_before, slice_after, state)

        if last? do
          maybe_page_break_after(spec.block, state)
        else
          place_breakable_slices(rest, spec, false, part + 1, next_page(state))
        end
    end
  end

  defp build_breakable_slice_block(block, children, part, first?, last?) do
    options =
      block.options
      |> Keyword.drop([:height, :breakable, :page_break_before])
      |> maybe_zero_before_spacing(first?)
      |> maybe_zero_after_spacing(last?)

    slice_id = if part == 1, do: block.id, else: "#{block.id}-part-#{part}"
    %{block | id: slice_id, children: children, options: options}
  end

  defp maybe_zero_before_spacing(options, true), do: options

  defp maybe_zero_before_spacing(options, false) do
    options
    |> Keyword.put(:space_before, 0)
    |> Keyword.put(:margin_top, 0)
  end

  defp maybe_zero_after_spacing(options, true), do: options

  defp maybe_zero_after_spacing(options, false) do
    options
    |> Keyword.put(:space_after, 0)
    |> Keyword.put(:margin_bottom, 0)
    |> Keyword.put(:page_break_after, false)
  end

  defp take_breakable_slice(child_pairs, avail, pad_y, gap) do
    do_take_breakable_slice(child_pairs, avail - pad_y, gap, 0, [])
  end

  defp do_take_breakable_slice([], _budget, _gap, _used, acc) do
    {Enum.reverse(acc), []}
  end

  defp do_take_breakable_slice([{child, h} | rest] = pairs, budget, gap, used, acc) do
    step = if acc == [], do: h, else: gap + h

    if used + step <= budget + 0.001 do
      do_take_breakable_slice(rest, budget, gap, used + step, [child | acc])
    else
      {Enum.reverse(acc), pairs}
    end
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
    available = available_height(state)
    full_height = Page.content_height(state.page) - header_height
    first_row = hd(rows)
    first_group_height = first_row_group_height(first_row, rows)

    if current_page_has_content?(state) and first_group_height > available - header_height and
         first_group_height <= full_height do
      place_table_rows(
        rows,
        header,
        table_opts,
        block,
        next_page(state),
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
      if header_height >= available_height(state) and current_page_has_content?(state),
        do: next_page(state),
        else: state

    {placed, placed_height, remaining} =
      take_table_rows(rows, available_height(state) - header_height)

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
      add_fragment(state, %{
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
          next_page(state),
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

        state = fit_on_page(block, minimum_height, state)
        capacity = floor((available_height(state) - header_height - padding * 2) / line_height)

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

  defp table_line_height(block, header? \\ false)

  defp table_line_height(block, true) do
    Keyword.get(
      block.options,
      :header_line_height,
      if(Keyword.has_key?(block.options, :header_size),
        do: table_size(block, true) * 1.3,
        else: Keyword.get(block.options, :cell_line_height, table_size(block, true) * 1.3)
      )
    )
  end

  defp table_line_height(block, false),
    do: Keyword.get(block.options, :cell_line_height, table_size(block, false) * 1.3)

  defp table_padding_x(block),
    do: Keyword.get(block.options, :padding_x, Keyword.get(block.options, :padding, 6))

  defp table_padding_y(block),
    do: Keyword.get(block.options, :padding_y, Keyword.get(block.options, :padding, 6))

  defp table_header_style?(block) do
    Enum.any?(
      [:header_font, :header_size, :header_line_height],
      &Keyword.has_key?(block.options, &1)
    )
  end

  # Header paint follows the row that is actually the header. Repeat is a
  # separate choice: a later page that omitted the header must not restyle
  # its first body row just because header typography was configured.
  # Without those options, the legacy flag remains `repeat_header`.
  defp table_fragment_header?(block, rows) do
    repeat? = Keyword.get(block.options, :repeat_header, true)

    if table_header_style?(block) do
      match?([%{header?: true} | _], rows)
    else
      repeat?
    end
  end

  defp table_column_widths(block, state) do
    count = max(length(block.content.columns), 1)
    width = fragment_width(%{block: block}, state.page)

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

  defp fit_on_page(_block, height, state) do
    if height > available_height(state) and current_page_has_content?(state),
      do: next_page(state),
      else: state
  end

  defp add_fragment(state, fragment) do
    [page | remaining_pages] = state.pages
    page = %{page | placements: [placement(fragment, state) | page.placements]}

    %{
      state
      | pages: [page | remaining_pages],
        cursor_y: state.cursor_y + fragment.height
    }
  end

  defp next_page(%{pages: [%{placements: []} | _]} = state), do: state

  defp next_page(%{pages: pages, sidebar: nil} = state) do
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

  defp next_page(%{pages: pages} = state) do
    next_number = state.page_number + 1

    next_page_options =
      apply_sidebar_to_page_options(state.base_page_options, next_number, state.sidebar)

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

  defp available_height(state), do: max(state.bottom_y - state.cursor_y, 0)
  defp current_page_has_content?(state), do: hd(state.pages).placements != []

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

  defp fragment_width(%{block: block}, page), do: resolved_block_width(block, page)

  defp maybe_page_break_before(block, state) do
    state = apply_block_layout_options(block, state)

    if Keyword.get(block.options, :page_break_before, false) and current_page_has_content?(state) do
      next_page(state)
    else
      state
    end
  end

  defp maybe_page_break_after(block, state) do
    if Keyword.get(block.options, :page_break_after, false), do: next_page(state), else: state
  end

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
        apply_sidebar_to_page_options(new_base_page_options, state.page_number, state.sidebar)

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

  defp page_options_from(options) do
    nested_options = Keyword.get(options, :page_options, [])

    direct_options =
      Keyword.take(options, [:size, :orientation, :origin, :margins])

    Keyword.merge(direct_options, nested_options)
  end

  defp ensure_fits_empty_page!(block, height, state) do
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

  defp block_height(
         %Block{type: :grid, content: %{columns: columns, cells: cells}} = block,
         _state
       ) do
    rows = ceil(length(cells) / columns)

    rows * Keyword.get(block.options, :cell_height, 74) +
      max(rows - 1, 0) * Keyword.get(block.options, :gap, 12)
  end

  defp block_height(
         %Block{type: :columns, content: %{count: count, paragraphs: paragraphs}} = block,
         state
       ) do
    gap = Keyword.get(block.options, :column_gap, Keyword.get(block.options, :gap, 18))

    width =
      (fragment_width(%{block: block}, state.page) -
         (count - 1) * gap) / count

    line_height = line_height(block)

    paragraphs
    |> Enum.map(fn paragraph ->
      TextWrapper.wrap(paragraph,
        width: width,
        font: metric_font_for_block(block, state.document),
        size: Keyword.get(block.options, :size, default_size(block))
      )
      |> length()
    end)
    |> Enum.chunk_every(max(ceil(length(paragraphs) / count), 1))
    |> Enum.map(&Enum.sum/1)
    |> Enum.max(fn -> 1 end)
    |> Kernel.*(line_height)
    |> Kernel.+(max(ceil(length(paragraphs) / count) - 1, 0) * 8)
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

  defp resolve_text_indent(opts) do
    case Keyword.get(opts, :text_indent) do
      indent when is_number(indent) and indent > 0 -> indent
      _ -> 0
    end
  end

  defp resolve_word_spacing(opts) do
    case Keyword.get(opts, :word_spacing) do
      spacing when is_number(spacing) and spacing > 0 -> spacing
      _ -> 0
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

  defp rich_line_width(line, block, document) do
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

  defp metric_font_for_run(text, options, block, document) do
    merged = Keyword.merge(block.options, normalize_run_options(options))
    key = Document.resolve_text_font_key(document, merged, text)

    case FontRegistry.fetch(document.font_registry, key) do
      {:ok, font} -> font
      :error -> key
    end
  end

  defp normalize_run_options(options) do
    options
    |> maybe_alias_run_opt(:bold, :weight, :bold)
    |> maybe_alias_run_opt(:italic, :style, :italic)
  end

  defp maybe_alias_run_opt(options, flag, target, value) do
    if Keyword.get(options, flag, false) and not Keyword.has_key?(options, target),
      do: Keyword.put(options, target, value),
      else: options
  end

  defp effective_run_size(options, block) do
    base = Keyword.get(options, :size, Keyword.get(block.options, :size, default_size(block)))

    if Keyword.get(options, :superscript, false) or Keyword.get(options, :subscript, false),
      do: base * 0.7,
      else: base
  end

  defp resolved_block_width(block, page) do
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

  defp line_height(block),
    do:
      Keyword.get(
        block.options,
        :line_height,
        text_size(block) * 1.35
      )

  defp text_size(%Block{type: :rich_text} = block) do
    base = Keyword.get(block.options, :size, default_size(block))

    Enum.reduce(block.content, base, fn run, size ->
      max(size, Keyword.get(run.options, :size, base))
    end)
  end

  defp text_size(block), do: Keyword.get(block.options, :size, default_size(block))

  defp default_size(%Block{type: :heading, options: options}),
    do: 24 - (Keyword.get(options, :level, 1) - 1) * 2

  defp default_size(_block), do: 11
  defp default_space_after(%Block{type: :heading}), do: 10
  defp default_space_after(_block), do: 4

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

  defp validate_navigation!(blocks) do
    destinations =
      blocks
      |> Enum.flat_map(&destination_names/1)
      |> Enum.reject(&is_nil/1)
      |> Enum.map(&normalize_destination/1)

    duplicate =
      destinations
      |> Enum.frequencies()
      |> Enum.find_value(fn
        {destination, count} when count > 1 -> destination
        _entry -> nil
      end)

    if duplicate do
      raise NavigationError,
        reason: :duplicate_destination,
        destination: duplicate
    end

    links =
      blocks
      |> Enum.flat_map(&link_targets/1)
      |> Enum.map(&normalize_destination/1)

    case Enum.find(links, &(&1 not in destinations)) do
      nil ->
        :ok

      missing ->
        raise NavigationError,
          reason: :unresolved_destination,
          destination: missing
    end
  end

  defp destination_names(%Block{type: type, children: children})
       when type in [:container, :visual] do
    Enum.flat_map(children, &destination_names/1)
  end

  defp destination_names(%Block{type: :heading} = block) do
    case Keyword.get(block.options, :destination, true) do
      false -> []
      true -> [block.id]
      destination -> [destination]
    end
  end

  defp destination_names(%Block{} = block) do
    block.options
    |> Keyword.get(:destination, false)
    |> case do
      false -> []
      destination -> [destination]
    end
  end

  defp link_targets(%Block{type: type, children: children}) when type in [:container, :visual] do
    Enum.flat_map(children, &link_targets/1)
  end

  defp link_targets(%Block{type: :reference, content: destination}), do: [destination]

  defp link_targets(%Block{} = block) do
    block.options
    |> Keyword.get(:link_to)
    |> List.wrap()
  end

  defp normalize_destination(destination) when is_atom(destination),
    do: Atom.to_string(destination)

  defp normalize_destination(destination), do: destination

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

  defp render_placements(page, placements, context, document) do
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
    decorated_height = length(placement.lines) * line_height(block) + padding * 2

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
        do: resolve_text_indent(block.options),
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
    size = Keyword.get(opts, :size, default_size(block))
    line_h = line_height(block)

    destination =
      if type == :heading,
        do: Keyword.get(opts, :destination, block.id),
        else: Keyword.get(opts, :destination, false)

    page = maybe_render_text_destination(page, type, block, destination, y)

    padding = Keyword.get(opts, :padding, 0)
    decorated_height = line_count * line_h + padding * 2

    page = render_text_background(page, block, placement, y, decorated_height)
    indent = if Map.get(placement, :first_fragment?, true), do: resolve_text_indent(opts), else: 0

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

    word_spacing = resolve_word_spacing(opts)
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
    render_table_placement(page, block, y, placement.width, measured_rows, document)
  end

  defp render_placement(
         page,
         %{type: :chart, block: block, y: y, image_height: height},
         _context,
         _document
       ) do
    x = Keyword.get(block.options, :x, Page.content_left(page))
    width = resolved_block_width(block, page)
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

  defp render_table_placement(page, block, y, width, measured_rows, document) do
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
    padding_x = table_padding_x(block)
    padding_y = table_padding_y(block)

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
      header?: table_fragment_header?(block, measured_rows),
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
    body_line_height = table_line_height(block, false)
    body_color = Keyword.get(opts, :color, PaperForge.Color.black())
    body_fill_color = Keyword.get(opts, :body_fill_color)
    stripe_fill_color = resolve_stripe_fill_color(opts)

    header_font = Keyword.get(opts, :header_font, body_font)
    header_size = Keyword.get(opts, :header_size, body_size)
    header_line_height = table_line_height(block, true)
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
          height: max(length(placement.lines) * line_height(block), line_height(block))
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
      width: resolved_block_width(block, page),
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
    width = resolved_block_width(block, page)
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
    %{columns: columns, cells: cells} = block.content
    gap = Keyword.get(block.options, :gap, 12)
    width = resolved_block_width(block, page)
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

  defp render_special_placement(page, %{type: :columns, block: block, y: y}, _context, document) do
    %{count: count, paragraphs: paragraphs} = block.content
    gap = Keyword.get(block.options, :column_gap, Keyword.get(block.options, :gap, 18))
    width = resolved_block_width(block, page)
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
              font: metric_font_for_block(block, document),
              size: Keyword.get(block.options, :size, default_size(block))
            )

          line_height = line_height(block)

          {Page.text_box(column_page, paragraph,
             x: x + index * (column_width + gap),
             y: cursor + text_size(block),
             width: column_width,
             height: length(lines) * line_height,
             font: Keyword.get(block.options, :font, document.default_font),
             size: Keyword.get(block.options, :size, default_size(block)),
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
        y + line_index * line_height(block),
        line_w,
        block,
        document
      )
    end)
  end

  defp render_rich_text_line(page, runs, x, y, width, block, document) do
    line_width = rich_line_width(runs, block, document)

    x =
      case Keyword.get(block.options, :align, :left) do
        :center -> x + max((width - line_width) / 2, 0)
        :right -> x + max(width - line_width, 0)
        _left -> x
      end

    Enum.reduce(runs, {page, x}, fn %{text: text, options: raw_options}, {current, cursor} ->
      options = normalize_run_options(raw_options)

      base_size =
        Keyword.get(options, :size, Keyword.get(block.options, :size, default_size(block)))

      size = effective_run_size(options, block)
      font = Keyword.get(options, :font, Keyword.get(block.options, :font, document.default_font))
      weight = Keyword.get(options, :weight, Keyword.get(block.options, :weight, :regular))
      style = Keyword.get(options, :style, Keyword.get(block.options, :style, :regular))
      metric_font = metric_font_for_run(text, options, block, document)
      next = cursor + PaperForge.TextMetrics.line_width(text, font: metric_font, size: size)

      color =
        Keyword.get(options, :color, Keyword.get(block.options, :color, PaperForge.Color.black()))

      baseline = rich_run_baseline(y + text_size(block), base_size, options)

      current =
        maybe_draw_run_background(current, options, cursor, next, y, line_height(block), size)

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
              height: line_height(block)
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

  defp metric_font_for_block(block, document) do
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

  defp extend_row_spans(spans, _column, _colspan, rowspan) when rowspan <= 1, do: spans

  defp extend_row_spans(spans, column, colspan, rowspan) do
    Enum.reduce(column..(column + colspan - 1), spans, fn index, acc ->
      Map.put(acc, index, rowspan - 1)
    end)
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

  defp grid_cell_text(cell) when is_list(cell) do
    Enum.map_join(cell, "", fn
      %{text: text} -> text
      text -> to_string(text)
    end)
  end

  defp grid_cell_text(cell), do: to_string(cell)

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

  defp apply_sidebar_to_page_options(page_options, _page_number, nil), do: page_options

  defp apply_sidebar_to_page_options(page_options, page_number, sidebar) do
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
