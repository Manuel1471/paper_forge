defmodule PaperForge.Import.HTML do
  @moduledoc """
  Compiles HTML and modern CSS into PaperForge's native Box Model Layout IR.

  Supports Flexbox (`display: flex`, `flex-direction`, `flex-wrap`,
  `justify-content`, `align-items`, `gap`), CSS Grid (`display: grid`,
  `grid-template-columns`), styled box containers (`Flow.box/3`), rich inline
  text (`Flow.rich_text/3`), tables with `colspan`/`rowspan`, `@page` rules,
  and CSS custom properties (`var(--name)`).
  """

  alias PaperForge.{Color, Flow}
  alias PaperForge.Import.{CSS, XML}

  @container_tags ~w(div section article header footer main aside nav)
  @inline_tags ~w(strong b em i u s del sup sub mark a span code)
  @ignored_tags ~w(style script head title meta link)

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
      nodes = root |> element_content() |> Enum.map(&normalize/1)
      page_options = CSS.page_options(rules)
      compile_flow(nodes, rules, page_options)
    end
  end

  # -- HTML scanning & normalization --

  defp preprocess_html(source) do
    source
    |> String.replace(~r/<!DOCTYPE[^>]*>/i, "")
    |> String.replace(~r/<(hr|br)(\s[^>]*)?(?<!\/)>/i, "<\\1\\2/>")
    |> replace_html_entities()
  end

  defp replace_html_entities(source) do
    source
    |> String.replace("&nbsp;", " ")
    |> String.replace("&middot;", "·")
    |> String.replace("&ndash;", "–")
    |> String.replace("&mdash;", "—")
    |> String.replace("&ldquo;", "“")
    |> String.replace("&rdquo;", "”")
    |> String.replace("&lsquo;", "‘")
    |> String.replace("&rsquo;", "’")
    |> String.replace("&laquo;", "«")
    |> String.replace("&raquo;", "»")
    |> String.replace("&copy;", "©")
    |> String.replace("&reg;", "®")
    |> String.replace("&trade;", "™")
    |> String.replace("&bull;", "•")
    |> String.replace("&hellip;", "...")
    |> String.replace("&euro;", "€")
    |> String.replace("&pound;", "£")
    |> String.replace("&yen;", "¥")
    |> String.replace("&times;", "×")
    |> String.replace("&deg;", "°")
    |> String.replace("&plusmn;", "±")
    |> String.replace("&sect;", "§")
    |> String.replace("&para;", "¶")
    |> String.replace("&rarr;", "->")
    |> String.replace("&larr;", "<-")
    |> String.replace("&uarr;", "^")
    |> String.replace("&darr;", "v")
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
    flow = render_nodes(Flow.new(), nodes, rules, %{})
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

  defp render_visible_node(flow, %{tag: "h" <> level} = node, _rules, styles, _item_mode?)
       when level in ~w(1 2 3 4 5 6) do
    options = CSS.to_options(styles) |> Keyword.put(:level, String.to_integer(level))

    if needs_visual_wrapper?(styles) do
      box_opts =
        styles
        |> CSS.to_box_options()
        |> Keyword.put_new(:padding, 0)
        |> Keyword.put_new(:gap, 0)

      inner_opts =
        Keyword.drop(options, [:space_before, :space_after]) |> Keyword.put(:space_after, 0)

      Flow.box(flow, box_opts, fn inner ->
        Flow.heading(inner, styled_text(node, styles), inner_opts)
      end)
    else
      Flow.heading(flow, styled_text(node, styles), options)
    end
  end

  defp render_visible_node(flow, %{tag: "p"} = node, rules, styles, _item_mode?) do
    options = CSS.to_options(styles)

    if needs_visual_wrapper?(styles) do
      box_opts =
        styles
        |> CSS.to_box_options()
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
      |> Enum.map(fn item -> styled_text(item, CSS.styles_for(item, rules, styles)) end)

    options =
      styles
      |> CSS.to_options()
      |> Keyword.put(:type, list_type(styles["list-style-type"], tag))

    Flow.list(flow, items, options)
  end

  defp render_visible_node(flow, %{tag: "table"} = node, rules, styles, _item_mode?) do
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
    render_inline_group(flow, [node], rules, styles)
  end

  defp render_visible_node(flow, node, rules, styles, _item_mode?) do
    render_nodes(flow, node.children, rules, styles)
  end

  defp render_paragraph_body(flow, node, rules, styles, options) do
    if contains_inline_element?(node.children) do
      runs = build_rich_runs(node.children, rules, styles)
      Flow.rich_text(flow, runs, options)
    else
      Flow.paragraph(flow, styled_text(node, styles), options)
    end
  end

  defp needs_visual_wrapper?(styles) do
    Enum.any?(
      ~w(border-top border-right border-bottom border-left border-radius box-shadow),
      &Map.has_key?(styles, &1)
    ) or String.contains?(styles["background"] || "", "linear-gradient")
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
        render_container_children(inner, node.children, rules, styles)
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
      CSS.has_box_styling?(styles) ->
        box_opts =
          styles
          |> CSS.to_box_options()
          |> maybe_strip_width(strip_width?)
          |> Keyword.put_new(:padding, 0)
          |> Keyword.put_new(:gap, 0)

        Flow.box(flow, box_opts, fn inner ->
          render_container_children(inner, node.children, rules, styles)
        end)

      item_mode? ->
        col_opts =
          styles
          |> CSS.to_box_options()
          |> maybe_strip_width(strip_width?)
          |> Keyword.put_new(:padding, 0)
          |> Keyword.put_new(:gap, 2)

        Flow.column(flow, col_opts, fn inner ->
          render_container_children(inner, node.children, rules, styles)
        end)

      true ->
        box_opts = CSS.to_box_options(styles)
        margin_top = Keyword.get(box_opts, :margin_top)
        margin_bottom = Keyword.get(box_opts, :margin_bottom)

        flow
        |> maybe_spacer(margin_top)
        |> render_container_children(node.children, rules, styles)
        |> maybe_spacer(margin_bottom)
    end
  end

  defp maybe_spacer(flow, margin) when is_number(margin) and margin > 0,
    do: Flow.spacer(flow, margin)

  defp maybe_spacer(flow, _), do: flow

  defp render_container_children(flow, children, rules, styles) do
    non_empty = Enum.reject(children, &whitespace_text?/1)

    cond do
      non_empty == [] ->
        flow

      Enum.all?(non_empty, &inline_or_text?/1) ->
        render_inline_group(flow, children, rules, styles)

      true ->
        render_nodes(flow, children, rules, styles)
    end
  end

  defp render_inline_group(flow, children, rules, styles) do
    opts =
      styles
      |> CSS.to_options()
      |> Keyword.drop([:padding, :fill_color, :stroke_color, :line_width, :width, :height])
      |> Keyword.put_new(:space_after, 0)

    if contains_inline_element?(children) do
      Flow.rich_text(flow, build_rich_runs(children, rules, styles), opts)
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

    Enum.flat_map(node.children, &collect_runs(&1, rules, node_styles, merged_opts, base_size))
  end

  defp inline_tag_options(%{tag: tag}, _base_size) when tag in ["strong", "b"],
    do: [weight: :bold]

  defp inline_tag_options(%{tag: tag}, _base_size) when tag in ["em", "i"],
    do: [style: :italic]

  defp inline_tag_options(%{tag: "u"}, _base_size), do: [underline: true]

  defp inline_tag_options(%{tag: tag}, _base_size) when tag in ["s", "del"],
    do: [strikethrough: true]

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

  defp compile_table(node, rules, inherited) do
    rows = descendants(node, "tr")

    parsed =
      Enum.map(rows, fn row ->
        row_styles = CSS.styles_for(row, rules, inherited)
        row_bg = row_styles["background-color"] || row_styles["background"]

        row.children
        |> Enum.filter(&(&1.tag in ["th", "td"]))
        |> Enum.map(&compile_table_cell(&1, rules, row_styles, row_bg))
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

  defp compile_table_cell(cell, rules, row_styles, row_bg) do
    cell_styles = CSS.styles_for(cell, rules, row_styles)
    cell_options = CSS.to_options(cell_styles)
    fill = cell_options[:fill_color] || CSS.parse_color(row_bg)

    cell_color =
      if cell.tag == "th" do
        explicit = CSS.styles_for(cell, rules, %{})

        if Map.has_key?(explicit, "color") or not is_nil(fill) do
          cell_options[:color]
        else
          nil
        end
      else
        cell_options[:color]
      end

    Flow.cell(styled_text(cell, cell_styles),
      colspan: parse_span(cell.attrs["colspan"]),
      rowspan: parse_span(cell.attrs["rowspan"]),
      align: cell_options[:align],
      valign: cell_options[:valign],
      fill_color: fill,
      color: cell_color
    )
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
