defmodule PaperForge.Import.Markup do
  @moduledoc false

  alias PaperForge.Flow
  alias PaperForge.Import.CSS

  @spec to_flow([map()], keyword()) :: {:ok, Flow.t()} | {:error, term()}
  def to_flow(nodes, options \\ []) do
    rules = Keyword.get(options, :css_rules, [])
    {:ok, render_nodes(Flow.new(), nodes, rules, %{})}
  rescue
    exception in [ArgumentError] -> {:error, Exception.message(exception)}
  end

  defp render_nodes(flow, nodes, rules, inherited) do
    Enum.reduce(nodes, flow, fn node, current -> render_node(current, node, rules, inherited) end)
  end

  defp render_node(flow, %{tag: "#text"}, _rules, _inherited), do: flow

  defp render_node(flow, node, rules, inherited) do
    styles = CSS.styles_for(node, rules, inherited)
    options = CSS.to_options(styles)
    hidden? = styles["display"] == "none" or styles["visibility"] == "hidden"

    if hidden? do
      flow
    else
      flow
      |> maybe_page_break(break_before?(styles))
      |> render_visible_node(node, rules, styles, options)
      |> maybe_page_break(break_after?(styles))
    end
  end

  defp maybe_page_break(flow, true), do: Flow.page_break(flow)
  defp maybe_page_break(flow, false), do: flow

  defp render_visible_node(flow, %{tag: "h" <> level} = node, _rules, styles, options)
       when level in ~w(1 2 3 4 5 6) do
    Flow.heading(
      flow,
      styled_text(node, styles),
      Keyword.put(options, :level, String.to_integer(level))
    )
  end

  defp render_visible_node(flow, %{tag: "p"} = node, _rules, styles, options) do
    Flow.paragraph(flow, styled_text(node, styles), options)
  end

  defp render_visible_node(flow, %{tag: "blockquote"} = node, _rules, styles, options) do
    Flow.paragraph(
      flow,
      styled_text(node, styles),
      Keyword.merge([indent: 20, color: PaperForge.Color.gray(0.35)], options)
    )
  end

  defp render_visible_node(flow, %{tag: "pre"} = node, _rules, styles, options) do
    Flow.paragraph(
      flow,
      styled_text(node, styles),
      Keyword.merge([font: :courier, size: 8.5], options)
    )
  end

  defp render_visible_node(flow, %{tag: tag} = node, rules, styles, options)
       when tag in ["ul", "ol"] do
    items =
      node.children
      |> Enum.filter(&(&1.tag == "li"))
      |> Enum.map(fn item -> styled_text(item, CSS.styles_for(item, rules, styles)) end)

    Flow.list(
      flow,
      items,
      Keyword.put(options, :type, list_type(styles["list-style-type"], tag))
    )
  end

  defp render_visible_node(flow, %{tag: "table"} = node, rules, styles, options) do
    {columns, rows, css_options} = table(node, rules, styles)

    Flow.table(
      flow,
      columns,
      rows,
      imported_table_options(Keyword.merge(options, css_options))
    )
  end

  defp render_visible_node(
         flow,
         %{tag: "img", attrs: %{"src" => source}},
         _rules,
         _styles,
         options
       )
       when not is_nil(source) do
    Flow.image(flow, source, options)
  end

  defp render_visible_node(flow, %{tag: "img"}, _rules, _styles, _options), do: flow

  defp render_visible_node(flow, %{tag: "svg", raw: source}, _rules, _styles, options)
       when not is_nil(source) do
    Flow.svg(flow, source, options)
  end

  defp render_visible_node(flow, %{tag: "svg"}, _rules, _styles, _options), do: flow

  defp render_visible_node(flow, %{tag: tag}, _rules, _styles, _options)
       when tag in ["style", "script", "head", "title"],
       do: flow

  defp render_visible_node(flow, node, rules, styles, _options) do
    render_nodes(flow, node.children, rules, styles)
  end

  defp list_type(style_type, _tag) when style_type in ["decimal", "decimal-leading-zero"],
    do: :ordered

  defp list_type("none", _tag), do: :none
  defp list_type(_style_type, "ol"), do: :ordered
  defp list_type(_style_type, _tag), do: :unordered

  defp table(node, rules, inherited) do
    rows = descendants(node, "tr")

    parsed =
      Enum.map(rows, fn row ->
        row.children
        |> Enum.filter(&(&1.tag in ["th", "td"]))
        |> Enum.map(fn cell ->
          cell_styles = CSS.styles_for(cell, rules, inherited)
          cell_options = CSS.to_options(cell_styles)

          Flow.cell(styled_text(cell, cell_styles),
            align: cell_options[:align],
            valign: cell_options[:valign],
            fill_color: cell_options[:fill_color],
            color: cell_options[:color]
          )
        end)
      end)

    header_node = descendants(node, "th") |> List.first()
    cell_node = descendants(node, "td") |> List.first()
    header_styles = if(header_node, do: CSS.styles_for(header_node, rules, inherited), else: %{})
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

  defp imported_table_options(options) do
    defaults = [
      repeat_header: true,
      padding: 9,
      row_height: 32,
      cell_line_height: 12,
      size: 8.5,
      cell_valign: :middle,
      header_fill_color: PaperForge.Color.rgb255(21, 54, 74),
      header_color: PaperForge.Color.white(),
      stripe_fill_color: PaperForge.Color.rgb255(246, 249, 248),
      stroke_color: PaperForge.Color.rgb255(207, 218, 217),
      line_width: 0.4
    ]

    Enum.reduce(defaults, options, fn {key, value}, current ->
      Keyword.put_new(current, key, value)
    end)
  end

  defp descendants(node, tag) do
    direct = Enum.filter(node.children, &(&1.tag == tag))
    direct ++ Enum.flat_map(node.children, &descendants(&1, tag))
  end

  defp text(%{tag: "#text", text: value}), do: value

  defp text(node) do
    node.children
    |> Enum.map_join("", &text/1)
    |> String.replace(~r/\s+/, " ")
    |> String.trim()
  end

  defp styled_text(node, styles) do
    value = text(node)

    case styles["text-transform"] do
      "uppercase" -> String.upcase(value)
      "lowercase" -> String.downcase(value)
      "capitalize" -> value |> String.split() |> Enum.map_join(" ", &String.capitalize/1)
      _ -> value
    end
  end

  defp break_before?(styles),
    do: styles["page-break-before"] == "always" or styles["break-before"] in ["page", "always"]

  defp break_after?(styles),
    do: styles["page-break-after"] == "always" or styles["break-after"] in ["page", "always"]
end
