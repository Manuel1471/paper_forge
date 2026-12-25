defmodule PaperForge.Import.HTML do
  @moduledoc """
  Compiles HTML and modern CSS into PaperForge's native Box Model Layout IR.

  Supports Flexbox (`display: flex`, `flex-direction`, `flex-wrap`,
  `justify-content`, `align-items`, `gap`), CSS Grid (`display: grid`,
  `grid-template-columns`), styled box containers (`Flow.box/3`), rich inline
  text (`Flow.rich_text/3`), tables with `colspan`/`rowspan`, `@page` rules,
  and CSS custom properties (`var(--name)`).
  """

  alias PaperForge.{Color, Flow, Page}
  alias PaperForge.Import.{CSS, XML}

  @container_tags ~w(div section article header footer main aside nav figure dl details)
  @inline_tags ~w(strong b em i u s del sup sub mark a span code small q cite abbr time)
  @ignored_tags ~w(style script head title meta link)
  @visual_wrapper_keys ~w(border-top border-right border-bottom border-left border-radius box-shadow)

  @html_entities %{
    "&nbsp;" => " ",
    "&middot;" => "·",
    "&ndash;" => "–",
    "&mdash;" => "—",
    "&ldquo;" => "“",
    "&rdquo;" => "”",
    "&lsquo;" => "‘",
    "&rsquo;" => "’",
    "&laquo;" => "«",
    "&raquo;" => "»",
    "&copy;" => "©",
    "&reg;" => "®",
    "&trade;" => "™",
    "&bull;" => "•",
    "&hellip;" => "...",
    "&euro;" => "€",
    "&pound;" => "£",
    "&yen;" => "¥",
    "&times;" => "×",
    "&deg;" => "°",
    "&plusmn;" => "±",
    "&sect;" => "§",
    "&para;" => "¶",
    "&rarr;" => "->",
    "&larr;" => "<-",
    "&uarr;" => "^",
    "&darr;" => "v"
  }

  @doc """
  Imports HTML and CSS into a `%PaperForge.Flow{}`.
  """
  @spec parse(binary(), keyword()) :: {:ok, Flow.t()} | {:error, term()}
  def parse(source, options \\ []) when is_binary(source) do
    with {:ok, flow, _page_options} <- parse_document(source, options) do
      {:ok, flow}
    end
  end

  @doc """
  Imports HTML and CSS into `{:ok, flow, page_options}` where `page_options`
  contains `@page` settings (`:size`, `:orientation`, `:margins`).
  """
  @spec parse_document(binary(), keyword()) :: {:ok, Flow.t(), keyword()} | {:error, term()}
  def parse_document(source, options \\ []) when is_binary(source) do
    wrapped = "<paperforge-root>#{preprocess_html(source)}</paperforge-root>"

    with {:ok, root} <- scan(wrapped),
         {:ok, rules} <- css_rules(root, options) do
      nodes = root |> element_content() |> Enum.map(&normalize/1) |> enrich_nodes([])
      page_options = rules |> CSS.page_options() |> finalize_page_options()
      compile_flow(nodes, rules, page_options)
    end
  end

  # -- DOM context enrichment (ancestors & element siblings) --

  defp enrich_nodes(nodes, ancestors) do
    sibling_count = Enum.count(nodes, &element_node?/1)

    {enriched_rev, _idx, _prev} =
      Enum.reduce(nodes, {[], 0, []}, fn node, {acc, idx, prev_siblings} ->
        if element_node?(node) do
          next_idx = idx + 1
          classes = parse_classes(node.attrs["class"])
          summary = node_summary(node, classes, next_idx, sibling_count)
          children = enrich_nodes(node.children, [summary | ancestors])

          enriched =
            node
            |> Map.put(:classes, classes)
            |> Map.put(:children, children)
            |> Map.put(:index, next_idx)
            |> Map.put(:sibling_count, sibling_count)
            |> Map.put(:prev_siblings, prev_siblings)
            |> Map.put(:ancestors, ancestors)

          {[enriched | acc], next_idx, [summary | prev_siblings]}
        else
          {[node | acc], idx, prev_siblings}
        end
      end)

    Enum.reverse(enriched_rev)
  end

  defp element_node?(%{tag: "#text"}), do: false
  defp element_node?(%{tag: tag}), do: tag not in @ignored_tags

  defp node_summary(node, classes, index, sibling_count) do
    %{
      tag: node.tag,
      attrs: node.attrs,
      classes: classes,
      index: index,
      sibling_count: sibling_count,
      children_empty?: node_empty?(node)
    }
  end

  defp parse_classes(nil), do: []
  defp parse_classes(""), do: []

  defp parse_classes(str) when is_binary(str) do
    parts =
      if :binary.match(str, "\t") == :nomatch and :binary.match(str, "\n") == :nomatch and
           :binary.match(str, "\r") == :nomatch do
        :binary.split(str, " ", [:global, :trim_all])
      else
        :binary.split(str, [" ", "\t", "\n", "\r"], [:global, :trim_all])
      end

    case parts do
      [] -> []
      [single] -> [single]
      many -> Enum.uniq(many)
    end
  end

  defp node_empty?(%{children: children}) do
    Enum.all?(children, fn
      %{tag: "#text", text: text} -> (text || "") == ""
      _ -> false
    end)
  end

  # -- @page margin boxes -> native header/footer callbacks --

  defp finalize_page_options(page_options) do
    {margin_boxes, cleaned} = Keyword.pop(page_options, :page_margins_boxes)
    cleaned = Keyword.delete(cleaned, :font_faces)

    case margin_boxes do
      boxes when is_map(boxes) and map_size(boxes) > 0 ->
        cleaned
        |> maybe_put_margin_band(:header, boxes, [
          {:top_left, :left},
          {:top_center, :center},
          {:top_right, :right}
        ])
        |> maybe_put_margin_band(:footer, boxes, [
          {:bottom_left, :left},
          {:bottom_center, :center},
          {:bottom_right, :right}
        ])

      _ ->
        cleaned
    end
  end

  defp maybe_put_margin_band(options, kind, boxes, slots) do
    case extract_margin_entries(boxes, slots) do
      [] -> options
      entries -> Keyword.put(options, kind, margin_band_renderer(kind, entries))
    end
  end

  defp extract_margin_entries(boxes, slots) do
    Enum.flat_map(slots, fn {box_key, align} ->
      case Map.get(boxes, box_key) do
        %{content: tokens} = entry when is_list(tokens) and tokens != [] ->
          [{align, entry}]

        _ ->
          []
      end
    end)
  end

  defp margin_band_renderer(kind, entries) do
    fn page, ctx ->
      Enum.reduce(entries, page, fn {align, entry}, acc ->
        render_margin_box_entry(acc, kind, align, entry, ctx)
      end)
    end
  end

  defp render_margin_box_entry(page, kind, align, entry, ctx) do
    text =
      entry.content
      |> resolve_page_content(ctx)
      |> apply_text_transform(entry.styles["text-transform"])

    if text == "" do
      page
    else
      opts =
        entry.styles
        |> CSS.to_options()
        |> Keyword.take([:color, :size, :font, :weight, :style])

      size = Keyword.get(opts, :size, 9)
      margin = if kind == :header, do: page.margins.top, else: page.margins.bottom
      top = if kind == :header, do: 0, else: Page.content_bottom(page)
      y = top + max(0.0, (margin - size * 1.2) / 2) + size

      text_opts =
        Keyword.merge(
          [
            x: ctx.content_left,
            y: y,
            width: ctx.content_width,
            align: align,
            size: size
          ],
          opts
        )

      Page.text(page, text, text_opts)
    end
  end

  defp resolve_page_content(tokens, ctx) do
    Enum.map_join(tokens, "", fn
      {:counter, :page} -> Integer.to_string(ctx.page_number)
      {:counter, :pages} -> Integer.to_string(ctx.total_pages)
      binary when is_binary(binary) -> binary
      _ -> ""
    end)
  end

  # -- HTML scanning & normalization --

  defp preprocess_html(source) do
    source
    |> String.replace(~r/<!DOCTYPE[^>]*>/i, "")
    |> String.replace(~r/<(hr|br)(\s[^>]*)?(?<!\/)>/i, "<\\1\\2/>")
    |> replace_html_entities()
  end

  defp replace_html_entities(source) do
    if :binary.match(source, "&") == :nomatch do
      source
    else
      Regex.replace(~r/&[a-z]+;/, source, &Map.get(@html_entities, &1, &1))
    end
  end

  defp scan(source) do
    {:ok, XML.parse!(source)}
  rescue
    _ -> {:error, :invalid_html}
  catch
    :exit, _ -> {:error, :invalid_html}
  end

  defp css_rules(root, options) do
    embedded =
      root
      |> element_content()
      |> collect_elements(:style)
      |> Enum.map_join("\n", &element_text/1)

    external = Keyword.get(options, :css, "")
    CSS.parse(embedded <> "\n" <> external, strict: Keyword.get(options, :strict_css, true))
  end

  defp normalize({:xmlText, _parents, _pos, _language, value, _type}) do
    %{tag: "#text", attrs: %{}, children: [], text: to_string(value), raw: nil}
  end

  defp normalize({:xmlElement, name, _, _, _, _, _, _, _, _, _, _} = element) do
    tag = name |> to_string() |> String.downcase()

    %{
      tag: tag,
      attrs: attributes(element),
      children: element |> element_content() |> Enum.map(&normalize/1),
      text: nil,
      raw: if(tag == "svg", do: XML.serialize(element), else: nil)
    }
  end

  defp normalize(_), do: %{tag: "#text", attrs: %{}, children: [], text: "", raw: nil}

  defp attributes({:xmlElement, _, _, _, _, _, _, attributes, _, _, _, _}) do
    Map.new(attributes, fn {:xmlAttribute, name, _, _, _, _, _, _, value, _} ->
      {name |> to_string() |> String.downcase(), to_string(value)}
    end)
  end

  defp element_content({:xmlElement, _, _, _, _, _, _, _, content, _, _, _}), do: content
  defp element_content(_), do: []

  defp collect_elements(nodes, name) do
    Enum.flat_map(nodes, fn
      {:xmlElement, elem_name, _, _, _, _, _, _, _, _, _, _} = element ->
        if elem_name == name or to_string(elem_name) == to_string(name) do
          [element]
        else
          collect_elements(element_content(element), name)
        end

      _ ->
        []
    end)
  end

  defp element_text(element) do
    element
    |> element_content()
    |> Enum.map_join("", fn
      {:xmlText, _, _, _, value, _} -> to_string(value)
      child -> element_text(child)
    end)
  end

  # -- Flow compilation --

  defp compile_flow(nodes, rules, page_options) do
    indexed = CSS.index_rules(rules)
    flow = render_nodes(Flow.new(), nodes, indexed, %{})
    {:ok, flow, page_options}
  rescue
    exception in [ArgumentError] -> {:error, Exception.message(exception)}
  end

  defp render_nodes(flow, nodes, rules, inherited) do
    Enum.reduce(nodes, flow, fn node, current ->
      render_node(current, node, rules, inherited, {false, false})
    end)
  end

  defp render_item_nodes(flow, nodes, rules, inherited, strip_width?) do
    nodes
    |> Enum.reject(&whitespace_text?/1)
    |> Enum.reduce(flow, fn node, current ->
      render_node(current, node, rules, inherited, {true, strip_width?})
    end)
  end

  defp render_node(flow, %{tag: "#text", text: value}, _rules, inherited, _item_mode?) do
    trimmed = value |> String.replace(~r/\s+/, " ") |> String.trim()

    if trimmed == "" do
      flow
    else
      Flow.paragraph(flow, trimmed, CSS.to_options(inherited) |> Keyword.put_new(:space_after, 0))
    end
  end

  defp render_node(flow, %{tag: tag}, _rules, _inherited, _item_mode?)
       when tag in @ignored_tags,
       do: flow

  defp render_node(flow, node, rules, inherited, item_mode?) do
    styles = CSS.styles_for(node, rules, inherited)
    hidden? = styles["display"] == "none" or styles["visibility"] == "hidden"

    if hidden? do
      flow
    else
      flow
      |> maybe_page_break(break_before?(styles))
      |> render_visible_node(node, rules, styles, item_mode?)
      |> maybe_page_break(break_after?(styles))
    end
  end

  defp maybe_page_break(flow, true), do: Flow.page_break(flow)
  defp maybe_page_break(flow, false), do: flow

  defp render_visible_node(flow, %{tag: "h" <> level} = node, rules, styles, _item_mode?)
       when level in ~w(1 2 3 4 5 6) do
    level_int = String.to_integer(level)
    options = CSS.to_options(styles) |> Keyword.put(:level, level_int)

    if needs_visual_wrapper?(styles) do
      box_opts =
        styles
        |> CSS.to_box_options()
        |> maybe_put_absolute_intrinsic(styles)
        |> Keyword.put_new(:padding, 0)
        |> Keyword.put_new(:gap, 0)

      inner_opts =
        Keyword.drop(options, [:space_before, :space_after]) |> Keyword.put(:space_after, 0)

      Flow.box(flow, box_opts, fn inner ->
        render_heading_body(inner, node, level_int, rules, styles, inner_opts)
      end)
    else
      render_heading_body(flow, node, level_int, rules, styles, options)
    end
  end

  defp render_visible_node(flow, %{tag: "p"} = node, rules, styles, _item_mode?) do
    render_paragraph_node(flow, node, rules, styles, [])
  end

  defp render_visible_node(flow, %{tag: "figcaption"} = node, rules, styles, _item_mode?) do
    render_paragraph_node(flow, node, rules, styles, size: 9, color: Color.gray(0.35))
  end

  defp render_visible_node(flow, %{tag: "dt"} = node, rules, styles, _item_mode?) do
    render_paragraph_node(flow, node, rules, styles, weight: :bold, space_after: 2)
  end

  defp render_visible_node(flow, %{tag: "dd"} = node, rules, styles, _item_mode?) do
    render_paragraph_node(flow, node, rules, styles, indent: 18)
  end

  defp render_visible_node(flow, %{tag: "summary"} = node, rules, styles, _item_mode?) do
    render_paragraph_node(flow, node, rules, styles, weight: :bold, space_after: 4)
  end

  defp render_visible_node(flow, %{tag: "address"} = node, rules, styles, item_mode?) do
    render_container(flow, node, rules, Map.put_new(styles, "font-style", "italic"), item_mode?)
  end

  defp render_visible_node(flow, %{tag: "blockquote"} = node, _rules, styles, _item_mode?) do
    options =
      Keyword.merge([indent: 20, color: Color.gray(0.35)], CSS.to_options(styles))

    Flow.paragraph(flow, styled_text(node, styles), options)
  end

  defp render_visible_node(flow, %{tag: "pre"} = node, _rules, styles, _item_mode?) do
    options = Keyword.merge([font: :courier, size: 8.5], CSS.to_options(styles))
    Flow.paragraph(flow, styled_text(node, styles), options)
  end

  defp render_visible_node(flow, %{tag: "hr"}, _rules, styles, _item_mode?) do
    Flow.divider(flow, divider_options(styles))
  end

  defp render_visible_node(flow, %{tag: tag} = node, rules, styles, _item_mode?)
       when tag in ["ul", "ol"] do
    items =
      node.children
      |> Enum.filter(&(&1.tag == "li"))
      |> Enum.map(fn item ->
        item_styles = CSS.styles_for(item, rules, styles)
        list_item_text(item, rules, item_styles)
      end)

    options =
      styles
      |> CSS.to_options()
      |> Keyword.put(:type, list_type(styles["list-style-type"], tag))

    Flow.list(flow, items, options)
  end

  defp render_visible_node(flow, %{tag: "table"} = node, rules, styles, _item_mode?) do
    flow = maybe_render_table_caption(flow, node, rules, styles)
    {columns, rows, css_options} = compile_table(node, rules, styles)

    Flow.table(
      flow,
      columns,
      rows,
      imported_table_options(Keyword.merge(CSS.to_options(styles), css_options))
    )
  end

  defp render_visible_node(flow, %{tag: "img", attrs: %{"src" => src}}, _rules, styles, _item?)
       when is_binary(src) and src != "" do
    Flow.image(flow, src, CSS.to_options(styles))
  end

  defp render_visible_node(flow, %{tag: "img"}, _rules, _styles, _item_mode?), do: flow

  defp render_visible_node(flow, %{tag: "svg", raw: source}, _rules, styles, _item_mode?)
       when is_binary(source) do
    Flow.svg(flow, source, CSS.to_options(styles))
  end

  defp render_visible_node(flow, %{tag: "svg"}, _rules, _styles, _item_mode?), do: flow

  defp render_visible_node(flow, %{tag: tag} = node, rules, styles, item_mode?)
       when tag in @container_tags do
    render_container(flow, node, rules, styles, item_mode?)
  end

  defp render_visible_node(flow, %{tag: tag} = node, rules, styles, _item_mode?)
       when tag in @inline_tags do
    if position_absolute?(styles) do
      box_opts =
        styles
        |> CSS.to_box_options()
        |> maybe_put_absolute_intrinsic(styles)
        |> Keyword.put_new(:padding, 0)
        |> Keyword.put_new(:gap, 0)

      Flow.box(flow, box_opts, fn inner ->
        render_inline_group(inner, [node], rules, styles, {nil, nil})
      end)
    else
      render_inline_group(flow, [node], rules, styles, {nil, nil})
    end
  end

  defp render_visible_node(flow, node, rules, styles, _item_mode?) do
    render_nodes(flow, node.children, rules, styles)
  end

  defp render_paragraph_node(flow, node, rules, styles, defaults) do
    options = Keyword.merge(defaults, CSS.to_options(styles))

    if needs_visual_wrapper?(styles) do
      box_opts =
        styles
        |> CSS.to_box_options()
        |> maybe_put_absolute_intrinsic(styles)
        |> Keyword.put_new(:padding, 0)
        |> Keyword.put_new(:gap, 0)

      inner_opts =
        Keyword.drop(options, [:space_before, :space_after]) |> Keyword.put(:space_after, 0)

      Flow.box(flow, box_opts, fn inner ->
        render_paragraph_body(inner, node, rules, styles, inner_opts)
      end)
    else
      render_paragraph_body(flow, node, rules, styles, options)
    end
  end

  defp render_heading_body(flow, node, level_int, rules, styles, options) do
    before_p = pseudo_content(node, :before, rules, styles)
    after_p = pseudo_content(node, :after, rules, styles)

    if before_p || after_p do
      runs =
        pseudo_runs(before_p) ++
          [styled_text(node, styles)] ++
          pseudo_runs(after_p)

      rich_opts =
        options
        |> Keyword.delete(:level)
        |> Keyword.put_new(:weight, :bold)
        |> Keyword.put_new(:size, default_heading_size(level_int))

      Flow.rich_text(flow, runs, rich_opts)
    else
      Flow.heading(flow, styled_text(node, styles), options)
    end
  end

  defp default_heading_size(1), do: 20
  defp default_heading_size(2), do: 16
  defp default_heading_size(3), do: 14
  defp default_heading_size(4), do: 12
  defp default_heading_size(5), do: 11
  defp default_heading_size(_), do: 10

  defp render_paragraph_body(flow, node, rules, styles, options) do
    before_p = pseudo_content(node, :before, rules, styles)
    after_p = pseudo_content(node, :after, rules, styles)

    if before_p || after_p || contains_inline_element?(node.children) do
      runs =
        pseudo_runs(before_p) ++
          build_rich_runs(node.children, rules, styles) ++
          pseudo_runs(after_p)

      Flow.rich_text(flow, runs, options)
    else
      Flow.paragraph(flow, styled_text(node, styles), options)
    end
  end

  defp needs_visual_wrapper?(styles) do
    position_absolute?(styles) or
      Enum.any?(@visual_wrapper_keys, &Map.has_key?(styles, &1)) or
      String.contains?(styles["background"] || "", "linear-gradient")
  end

  defp position_absolute?(%{"position" => pos}) when is_binary(pos),
    do: String.downcase(String.trim(pos)) == "absolute"

  defp position_absolute?(_), do: false

  defp maybe_put_absolute_intrinsic(opts, styles) do
    if position_absolute?(styles),
      do: Keyword.put_new(opts, :width, :intrinsic),
      else: opts
  end

  # -- Native Box Model containers (flex, grid, box) --

  defp render_container(flow, node, rules, styles, item_mode?) do
    case styles["display"] do
      "flex" -> render_flex_container(flow, node, rules, styles, item_mode?)
      "grid" -> render_grid_container(flow, node, rules, styles, item_mode?)
      _ -> render_block_container(flow, node, rules, styles, item_mode?)
    end
  end

  defp render_flex_container(flow, node, rules, styles, item_mode?) do
    box_opts =
      styles
      |> CSS.to_box_options()
      |> maybe_strip_width(item_mode?)
      |> Keyword.put_new(:padding, 0)
      |> Keyword.put_new(:gap, 0)

    if styles["flex-direction"] == "column" do
      Flow.column(flow, box_opts, fn inner ->
        render_container_children(inner, node, rules, styles)
      end)
    else
      wrap? = Keyword.get(box_opts, :flex_wrap, false)

      col_widths =
        if wrap?, do: nil, else: resolve_flex_column_widths(node.children, rules, styles)

      row_opts = maybe_put(box_opts, :column_widths, col_widths)
      strip_child_width? = not is_nil(col_widths)

      Flow.row(flow, row_opts, fn inner ->
        render_item_nodes(inner, node.children, rules, styles, strip_child_width?)
      end)
    end
  end

  defp render_grid_container(flow, node, rules, styles, item_mode?) do
    {columns, col_widths} = CSS.parse_grid_columns(styles["grid-template-columns"])

    grid_opts =
      styles
      |> CSS.to_box_options()
      |> maybe_strip_width(item_mode?)
      |> Keyword.put(:columns, columns)
      |> Keyword.put_new(:padding, 0)
      |> Keyword.put_new(:gap, 0)
      |> maybe_put(:column_widths, col_widths)

    children_flow = render_item_nodes(Flow.new(), node.children, rules, styles, true)
    Flow.visual(flow, :block_grid, children_flow, grid_opts)
  end

  defp render_block_container(flow, node, rules, styles, {item_mode?, strip_width?}) do
    cond do
      CSS.has_box_styling?(styles) or position_absolute?(styles) or
          inline_block?(styles) ->
        box_opts =
          styles
          |> CSS.to_box_options()
          |> maybe_put_absolute_intrinsic(styles)
          |> maybe_strip_width(strip_width?)
          |> Keyword.put_new(:padding, 0)
          |> Keyword.put_new(:gap, 0)

        Flow.box(flow, box_opts, fn inner ->
          render_container_children(inner, node, rules, styles)
        end)

      item_mode? ->
        col_opts =
          styles
          |> CSS.to_box_options()
          |> maybe_strip_width(strip_width?)
          |> Keyword.put_new(:padding, 0)
          |> Keyword.put_new(:gap, 2)

        Flow.column(flow, col_opts, fn inner ->
          render_container_children(inner, node, rules, styles)
        end)

      true ->
        box_opts = CSS.to_box_options(styles)
        margin_top = Keyword.get(box_opts, :margin_top)
        margin_bottom = Keyword.get(box_opts, :margin_bottom)

        flow
        |> maybe_spacer(margin_top)
        |> render_container_children(node, rules, styles)
        |> maybe_spacer(margin_bottom)
    end
  end

  defp inline_block?(%{"display" => display}) when is_binary(display),
    do: String.downcase(String.trim(display)) == "inline-block"

  defp inline_block?(_), do: false

  defp maybe_spacer(flow, margin) when is_number(margin) and margin > 0,
    do: Flow.spacer(flow, margin)

  defp maybe_spacer(flow, _), do: flow

  defp render_container_children(flow, node, rules, styles) do
    children = node.children
    non_empty = Enum.reject(children, &whitespace_text?/1)
    before_p = pseudo_content(node, :before, rules, styles)
    after_p = pseudo_content(node, :after, rules, styles)

    cond do
      non_empty == [] and is_nil(before_p) and is_nil(after_p) ->
        flow

      non_empty != [] and Enum.all?(non_empty, &inline_or_text?/1) ->
        render_inline_group(flow, children, rules, styles, {before_p, after_p})

      true ->
        flow
        |> maybe_render_pseudo_block(before_p)
        |> render_nodes(children, rules, styles)
        |> maybe_render_pseudo_block(after_p)
    end
  end

  defp render_inline_group(flow, children, rules, styles, {before_p, after_p}) do
    opts =
      styles
      |> CSS.to_options()
      |> Keyword.drop([:padding, :fill_color, :stroke_color, :line_width, :width, :height])
      |> Keyword.put_new(:space_after, 0)

    if before_p || after_p || contains_inline_element?(children) do
      runs =
        pseudo_runs(before_p) ++
          build_rich_runs(children, rules, styles) ++
          pseudo_runs(after_p)

      Flow.rich_text(flow, runs, opts)
    else
      text =
        children
        |> Enum.map_join("", &plain_text/1)
        |> String.replace(~r/\s+/, " ")
        |> String.trim()
        |> apply_text_transform(styles["text-transform"])

      if text == "", do: flow, else: Flow.paragraph(flow, text, opts)
    end
  end

  # -- Pseudo-element helpers (::before / ::after) --

  defp pseudo_content(node, pseudo, rules, styles) do
    case CSS.pseudo_styles_for(node, pseudo, rules, styles) do
      %{"content" => content} = p_styles when is_binary(content) and content != "" ->
        if p_styles["display"] == "none" or p_styles["visibility"] == "hidden",
          do: nil,
          else: p_styles

      _ ->
        nil
    end
  end

  defp pseudo_runs(nil), do: []

  defp pseudo_runs(%{"content" => content} = p_styles) do
    text = apply_text_transform(content, p_styles["text-transform"])
    opts = inline_css_options(p_styles)
    if opts == [], do: [text], else: [{text, opts}]
  end

  defp maybe_render_pseudo_block(flow, nil), do: flow

  defp maybe_render_pseudo_block(flow, %{"content" => content} = p_styles) do
    text = apply_text_transform(content, p_styles["text-transform"])
    p_opts = p_styles |> CSS.to_options() |> Keyword.put_new(:space_after, 0)

    if CSS.has_box_styling?(p_styles) or position_absolute?(p_styles) do
      box_opts =
        p_styles
        |> CSS.to_box_options()
        |> maybe_put_absolute_intrinsic(p_styles)
        |> Keyword.put_new(:padding, 0)
        |> Keyword.put_new(:gap, 0)

      Flow.box(flow, box_opts, fn inner ->
        Flow.paragraph(inner, text, Keyword.drop(p_opts, [:space_before, :space_after]))
      end)
    else
      Flow.paragraph(flow, text, p_opts)
    end
  end

  defp list_item_text(item, rules, item_styles) do
    before_text = pseudo_plain_text(pseudo_content(item, :before, rules, item_styles))
    after_text = pseudo_plain_text(pseudo_content(item, :after, rules, item_styles))
    before_text <> styled_text(item, item_styles) <> after_text
  end

  defp pseudo_plain_text(nil), do: ""

  defp pseudo_plain_text(%{"content" => content} = p_styles),
    do: apply_text_transform(content, p_styles["text-transform"])

  defp resolve_flex_column_widths(children, rules, parent_styles) do
    items = Enum.reject(children, &whitespace_text?/1)

    specs =
      Enum.map(items, fn child ->
        if child.tag == "#text" do
          nil
        else
          child |> CSS.styles_for(rules, parent_styles) |> CSS.child_column_width()
        end
      end)

    if Enum.any?(specs, &(not is_nil(&1))) do
      normalize_flex_specs(specs)
    else
      nil
    end
  end

  defp normalize_flex_specs(specs) do
    if Enum.all?(specs, &match?({:fr, _}, &1)) do
      total = specs |> Enum.map(fn {:fr, n} -> n end) |> Enum.sum()
      Enum.map(specs, fn {:fr, n} -> {:percent, n / total * 100.0} end)
    else
      Enum.map(specs, fn
        nil -> :fill
        {:fr, _} -> :fill
        other -> other
      end)
    end
  end

  defp maybe_strip_width(opts, {_item_mode?, true}), do: Keyword.delete(opts, :width)
  defp maybe_strip_width(opts, true), do: Keyword.delete(opts, :width)
  defp maybe_strip_width(opts, _), do: opts

  # -- Rich inline text compilation --

  defp contains_inline_element?(children) do
    Enum.any?(children, fn child ->
      child.tag in @inline_tags or contains_inline_element?(child.children)
    end)
  end

  defp inline_or_text?(%{tag: "#text"}), do: true
  defp inline_or_text?(%{tag: tag}), do: tag in @inline_tags

  defp build_rich_runs(children, rules, parent_styles) do
    base_size = CSS.parse_length(parent_styles["font-size"]) || 10.0

    children
    |> Enum.flat_map(&collect_runs(&1, rules, parent_styles, [], base_size))
    |> trim_boundary_runs()
  end

  defp collect_runs(%{tag: "#text", text: value}, _rules, _inherited, run_opts, _base_size) do
    collapsed = String.replace(value, ~r/\s+/, " ")

    if collapsed == "" do
      []
    else
      if run_opts == [], do: [collapsed], else: [{collapsed, run_opts}]
    end
  end

  defp collect_runs(%{tag: "br"}, _rules, _inherited, _run_opts, _base_size), do: ["\n"]

  defp collect_runs(node, rules, inherited, run_opts, base_size) do
    node_styles = CSS.styles_for(node, rules, inherited)
    explicit_styles = CSS.styles_for(node, rules, %{})
    tag_opts = inline_tag_options(node, base_size)
    css_opts = inline_css_options(node_styles)
    explicit_css_opts = inline_css_options(explicit_styles)

    merged_opts =
      run_opts
      |> Keyword.merge(css_opts)
      |> Keyword.merge(tag_opts)
      |> Keyword.merge(explicit_css_opts)

    child_runs =
      Enum.flat_map(node.children, &collect_runs(&1, rules, node_styles, merged_opts, base_size))

    if node.tag == "q" do
      wrap_quote_runs(child_runs, merged_opts)
    else
      child_runs
    end
  end

  defp wrap_quote_runs(runs, []), do: ["“"] ++ runs ++ ["”"]
  defp wrap_quote_runs(runs, opts), do: [{"“", opts}] ++ runs ++ [{"”", opts}]

  defp inline_tag_options(%{tag: tag}, _base_size) when tag in ["strong", "b"],
    do: [weight: :bold]

  defp inline_tag_options(%{tag: tag}, _base_size) when tag in ["em", "i", "cite"],
    do: [style: :italic]

  defp inline_tag_options(%{tag: "u"}, _base_size), do: [underline: true]

  defp inline_tag_options(%{tag: tag}, _base_size) when tag in ["s", "del"],
    do: [strikethrough: true]

  defp inline_tag_options(%{tag: "small"}, base_size),
    do: [size: max(base_size * 0.82, 5.0)]

  defp inline_tag_options(%{tag: "sup"}, base_size),
    do: [superscript: true, size: max(base_size * 0.72, 6.0)]

  defp inline_tag_options(%{tag: "sub"}, base_size),
    do: [subscript: true, size: max(base_size * 0.72, 6.0)]

  defp inline_tag_options(%{tag: "mark"}, _base_size),
    do: [background_color: Color.rgb255(254, 240, 138)]

  defp inline_tag_options(%{tag: "code"}, _base_size), do: [font: :courier]

  defp inline_tag_options(%{tag: "a", attrs: attrs}, _base_size) do
    base = [color: Color.rgb255(37, 99, 235), underline: true]

    case Map.get(attrs, "href") do
      href when is_binary(href) and href != "" -> Keyword.put(base, :link, href)
      _ -> base
    end
  end

  defp inline_tag_options(_node, _base_size), do: []

  defp inline_css_options(styles) do
    opts =
      styles
      |> CSS.to_options()
      |> Keyword.take([:color, :size, :font, :weight, :style, :underline, :strikethrough])

    case CSS.parse_color(styles["background-color"] || styles["background"]) do
      nil -> opts
      color -> Keyword.put(opts, :background_color, color)
    end
  end

  defp trim_boundary_runs([]), do: []

  defp trim_boundary_runs(runs) do
    runs
    |> trim_leading_run()
    |> Enum.reverse()
    |> trim_trailing_run()
    |> Enum.reverse()
    |> Enum.reject(&empty_run?/1)
  end

  defp trim_leading_run([text | rest]) when is_binary(text) do
    case String.trim_leading(text) do
      "" -> trim_leading_run(rest)
      trimmed -> [trimmed | rest]
    end
  end

  defp trim_leading_run([{text, opts} | rest]) do
    case String.trim_leading(text) do
      "" -> trim_leading_run(rest)
      trimmed -> [{trimmed, opts} | rest]
    end
  end

  defp trim_leading_run([]), do: []

  defp trim_trailing_run([text | rest]) when is_binary(text) do
    case String.trim_trailing(text) do
      "" -> trim_trailing_run(rest)
      trimmed -> [trimmed | rest]
    end
  end

  defp trim_trailing_run([{text, opts} | rest]) do
    case String.trim_trailing(text) do
      "" -> trim_trailing_run(rest)
      trimmed -> [{trimmed, opts} | rest]
    end
  end

  defp trim_trailing_run([]), do: []

  defp empty_run?(""), do: true
  defp empty_run?({"", _opts}), do: true
  defp empty_run?(_), do: false

  # -- Tables --

  defp maybe_render_table_caption(flow, table_node, rules, table_styles) do
    case Enum.find(table_node.children, &(&1.tag == "caption")) do
      nil ->
        flow

      caption ->
        caption_styles = CSS.styles_for(caption, rules, table_styles)

        opts =
          Keyword.merge([weight: :bold, size: 10, space_after: 4], CSS.to_options(caption_styles))

        render_paragraph_body(flow, caption, rules, caption_styles, opts)
    end
  end

  defp compile_table(node, rules, inherited) do
    rows = table_rows_in_order(node)

    parsed =
      Enum.map(rows, fn {row, footer?} ->
        row_styles = CSS.styles_for(row, rules, inherited)
        row_bg = row_styles["background-color"] || row_styles["background"]

        row.children
        |> Enum.filter(&(&1.tag in ["th", "td"]))
        |> Enum.map(&compile_table_cell(&1, rules, row_styles, row_bg, footer?))
      end)

    header_node = descendants(node, "th") |> List.first()
    cell_node = descendants(node, "td") |> List.first()
    header_styles = if(header_node, do: CSS.styles_for(header_node, rules, %{}), else: %{})
    cell_styles = if(cell_node, do: CSS.styles_for(cell_node, rules, inherited), else: %{})

    stripe_styles =
      CSS.selector_styles(rules, [
        "tr:nth-child(even)",
        "tbody tr:nth-child(even)",
        "tr:nth-child(even) td",
        "tbody tr:nth-child(even) td"
      ])

    css_options = CSS.table_options(inherited, header_styles, cell_styles, stripe_styles)

    case parsed do
      [columns | data] -> {columns, data, css_options}
      [] -> {[], [], css_options}
    end
  end

  defp table_rows_in_order(table_node) do
    thead_rows = table_section_rows(table_node, "thead", false)
    tbody_rows = table_body_rows(table_node)
    tfoot_rows = table_section_rows(table_node, "tfoot", true)
    thead_rows ++ tbody_rows ++ tfoot_rows
  end

  defp table_section_rows(table_node, section_tag, footer?) do
    table_node.children
    |> Enum.filter(&(&1.tag == section_tag))
    |> Enum.flat_map(&descendants(&1, "tr"))
    |> Enum.map(&{&1, footer?})
  end

  defp table_body_rows(table_node) do
    Enum.flat_map(table_node.children, fn
      %{tag: "tr"} = tr -> [{tr, false}]
      %{tag: "tbody"} = tbody -> tbody |> descendants("tr") |> Enum.map(&{&1, false})
      _ -> []
    end)
  end

  defp compile_table_cell(cell, rules, row_styles, row_bg, footer?) do
    cell_styles = CSS.styles_for(cell, rules, row_styles)
    cell_options = CSS.to_options(cell_styles)
    fill = cell_options[:fill_color] || CSS.parse_color(row_bg)

    cell_color =
      if cell.tag == "th" and is_nil(fill) do
        explicit = CSS.styles_for(cell, rules, %{})
        if Map.has_key?(explicit, "color"), do: cell_options[:color], else: nil
      else
        cell_options[:color]
      end

    built =
      Flow.cell(styled_text(cell, cell_styles),
        colspan: parse_span(cell.attrs["colspan"]),
        rowspan: parse_span(cell.attrs["rowspan"]),
        align: cell_options[:align],
        valign: cell_options[:valign],
        fill_color: fill,
        color: cell_color
      )

    if footer? or cell_options[:weight] == :bold do
      Map.put(built, :weight, :bold)
    else
      built
    end
  end

  defp parse_span(nil), do: 1

  defp parse_span(value) when is_binary(value) do
    case Integer.parse(String.trim(value)) do
      {n, ""} when n > 0 -> n
      _ -> 1
    end
  end

  defp imported_table_options(options) do
    defaults = [
      repeat_header: true,
      padding: 9,
      row_height: 32,
      cell_line_height: 12,
      size: 8.5,
      cell_valign: :middle,
      header_fill_color: Color.rgb255(21, 54, 74),
      header_color: Color.white(),
      stripe_fill_color: Color.rgb255(246, 249, 248),
      stroke_color: Color.rgb255(207, 218, 217),
      line_width: 0.4
    ]

    Enum.reduce(defaults, options, fn {key, value}, current ->
      Keyword.put_new(current, key, value)
    end)
  end

  # -- Divider, lists, text & utility helpers --

  defp divider_options(styles) do
    border = CSS.parse_border_shorthand(styles["border-top"] || styles["border"])
    opts = CSS.to_options(styles)

    color =
      CSS.parse_color(styles["border-color"] || styles["color"]) ||
        border[:color] ||
        Color.gray(0.8)

    width = CSS.parse_length(styles["border-width"] || styles["height"]) || border[:width] || 0.75
    style = if border[:style] in [:solid, :dashed, :dotted], do: border[:style], else: :solid

    [color: color, width: width, style: style]
    |> maybe_put(:space_before, opts[:space_before])
    |> maybe_put(:space_after, opts[:space_after])
  end

  defp list_type(style_type, _tag) when style_type in ["decimal", "decimal-leading-zero"],
    do: :ordered

  defp list_type("none", _tag), do: :none
  defp list_type(_style_type, "ol"), do: :ordered
  defp list_type(_style_type, _tag), do: :unordered

  defp descendants(node, tag) do
    direct = Enum.filter(node.children, &(&1.tag == tag))
    direct ++ Enum.flat_map(node.children, &descendants(&1, tag))
  end

  defp plain_text(%{tag: "#text", text: value}), do: value

  defp plain_text(%{tag: "q"} = node) do
    inner =
      node.children
      |> Enum.map_join("", &plain_text/1)
      |> String.replace(~r/\s+/, " ")
      |> String.trim()

    "“" <> inner <> "”"
  end

  defp plain_text(node) do
    node.children
    |> Enum.map_join("", &plain_text/1)
    |> String.replace(~r/\s+/, " ")
    |> String.trim()
  end

  defp styled_text(node, styles) do
    node
    |> plain_text()
    |> apply_text_transform(styles["text-transform"])
  end

  defp apply_text_transform(value, "uppercase"), do: String.upcase(value)
  defp apply_text_transform(value, "lowercase"), do: String.downcase(value)

  defp apply_text_transform(value, "capitalize"),
    do: value |> String.split() |> Enum.map_join(" ", &String.capitalize/1)

  defp apply_text_transform(value, _), do: value

  defp whitespace_text?(%{tag: "#text", text: value}), do: String.trim(value) == ""
  defp whitespace_text?(_), do: false

  defp break_before?(styles),
    do: styles["page-break-before"] == "always" or styles["break-before"] in ["page", "always"]

  defp break_after?(styles),
    do: styles["page-break-after"] == "always" or styles["break-after"] in ["page", "always"]

  defp maybe_put(options, _key, nil), do: options
  defp maybe_put(options, key, value), do: Keyword.put(options, key, value)
end
