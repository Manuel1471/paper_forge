defmodule PaperForge.Layout.Engine.Navigation do
  @moduledoc false

  alias PaperForge.Layout.Block
  alias PaperForge.Layout.Engine.Flow
  alias PaperForge.NavigationError
  alias PaperForge.Page
  alias PaperForge.TextMetrics

  def paginate_resolved(source_blocks, page_options, document, options, sidebar) do
    if navigation_sensitive?(source_blocks) do
      paginate_until_navigation_stabilizes(
        source_blocks,
        page_options,
        document,
        options,
        sidebar
      )
    else
      {source_blocks, Flow.paginate(source_blocks, page_options, document, options, sidebar)}
    end
  end

  def validate_navigation!(blocks) do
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

  def prepare_toc_entry(block, state) do
    case Keyword.get(block.options, :toc_entry) do
      nil ->
        block

      {text, page, leader, indent} ->
        width = Flow.fragment_width(%{block: block}, state.page) - indent
        font = Flow.metric_font_for_block(block, state.document)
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
      pages = Flow.paginate(blocks, page_options, document, options, sidebar)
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
        {blocks, Flow.paginate(blocks, page_options, document, options, sidebar)}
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

  defp navigation_entry_text(text, options) do
    if Keyword.get(options, :single_line_entries, false),
      do: String.replace(text, "\n", " "),
      else: text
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
end
