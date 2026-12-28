defmodule PaperForge.Import.HTML do
  @moduledoc """
  Compiles HTML and modern CSS into PaperForge's native Box Model Layout IR.

  Supports Flexbox (`display: flex`, `flex-direction`, `flex-wrap`,
  `justify-content`, `align-items`, `gap`), CSS Grid (`display: grid`,
  `grid-template-columns`), styled box containers (`Flow.box/3`), rich inline
  text (`Flow.rich_text/3`), tables with `colspan`/`rowspan`, `@page` rules,
  and CSS custom properties (`var(--name)`).
  """

  alias PaperForge.{Color, Document, Flow, Page}
  alias PaperForge.Import.{CSS, HTMLParser}

  @container_tags ~w(div section article header footer main aside nav figure dl details)
  @inline_tags ~w(strong b em i u s del sup sub mark a span code small q cite abbr time)
  @ignored_tags ~w(style script head title meta link)
  @header_margin_slots [{:top_left, :left}, {:top_center, :center}, {:top_right, :right}]
  @footer_margin_slots [{:bottom_left, :left}, {:bottom_center, :center}, {:bottom_right, :right}]
  @font_face_extensions [".ttf", ".otf"]
  @document_option_keys [
    :compress,
    :compression_level,
    :pdf_version,
    :default_font,
    :limits,
    :theme
  ]
  @font_face_slots [
    :html_font_1,
    :html_font_2,
    :html_font_3,
    :html_font_4,
    :html_font_5,
    :html_font_6,
    :html_font_7,
    :html_font_8,
    :html_font_9,
    :html_font_10,
    :html_font_11,
    :html_font_12,
    :html_font_13,
    :html_font_14,
    :html_font_15,
    :html_font_16,
    :html_font_17,
    :html_font_18,
    :html_font_19,
    :html_font_20,
    :html_font_21,
    :html_font_22,
    :html_font_23,
    :html_font_24,
    :html_font_25,
    :html_font_26,
    :html_font_27,
    :html_font_28,
    :html_font_29,
    :html_font_30,
    :html_font_31,
    :html_font_32
  ]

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
    with {:ok, nodes} <- HTMLParser.parse(source),
         {:ok, indexed, raw_page_options} <- css_index(nodes, options) do
      css_opts = build_css_opts(options, Keyword.get(options, :custom_fonts, %{}))
      prepared = if indexed.needs_context?, do: enrich_nodes(nodes, []), else: nodes
      page_options = finalize_page_options(raw_page_options, css_opts)
      compile_flow(prepared, indexed, page_options, css_opts)
    end
  end

  @doc """
  Parses HTML + CSS, automatically registers valid local `@font-face`
  `.ttf` / `.otf` fonts on a new `%PaperForge.Document{}`, lays out the
  resulting flow with extracted `@page` options, and returns `{:ok, document}`.

  ## Options

  - `:font_base_dir` — base directory for resolving relative `@font-face` `src`
    paths (rejects `..` path traversal and paths outside `:font_base_dir`).
  - `:css_px_ratio` — `px -> pt` conversion ratio (defaults to `0.75` for exact
    W3C 96 DPI browser sizing; pass `1.0` for 1:1 `px -> pt` scaling).
  - `:css` — external stylesheet string to append after embedded `<style>` tags.
  - `:strict_css` — whether to reject unknown CSS properties (defaults to `true`).
  - Document options supported by `PaperForge.new/1` (e.g. `:compress`).
  """
  @spec to_document(binary(), keyword()) :: {:ok, Document.t()} | {:error, term()}
  def to_document(source, options \\ []) when is_binary(source) do
    with {:ok, flow, page_options, registered_faces} <- parse_document_with_fonts(source, options) do
      build_rendered_document(flow, page_options, registered_faces, options)
    end
  end

  @doc false
  @spec parse_document_with_fonts(binary(), keyword()) ::
          {:ok, Flow.t(), keyword(), [{atom(), binary()}]} | {:error, term()}
  def parse_document_with_fonts(source, options \\ []) when is_binary(source) do
    with {:ok, nodes} <- HTMLParser.parse(source),
         {:ok, indexed, raw_page_options} <- css_index(nodes, options) do
      font_faces = Keyword.get(raw_page_options, :font_faces, [])
      base_dir = Keyword.get(options, :font_base_dir)
      {registered_faces, face_fonts} = resolve_font_faces(font_faces, base_dir)
      custom_fonts = Map.merge(face_fonts, Keyword.get(options, :custom_fonts, %{}))
      css_opts = build_css_opts(options, custom_fonts)
      prepared = if indexed.needs_context?, do: enrich_nodes(nodes, []), else: nodes
      page_options = finalize_page_options(raw_page_options, css_opts)

      with {:ok, flow, finalized_page_opts} <-
             compile_flow(prepared, indexed, page_options, css_opts) do
        {:ok, flow, finalized_page_opts, registered_faces}
      end
    end
  end

  defp build_rendered_document(flow, page_options, registered_faces, options) do
    doc_options = extract_document_options(options)

    doc =
      doc_options
      |> PaperForge.new()
      |> register_resolved_fonts(registered_faces)

    {laid_out, _report} = PaperForge.layout(doc, fn _ -> flow end, page_options)
    {:ok, laid_out}
  rescue
    exception in [ArgumentError, File.Error, PaperForge.FontError] ->
      {:error, Exception.message(exception)}
  end

  defp extract_document_options(options) do
    extra = Keyword.get(options, :document_options, [])
    direct = Keyword.take(options, @document_option_keys)
    Keyword.merge(extra, direct)
  end

  defp register_resolved_fonts(doc, faces) do
    Enum.reduce(faces, doc, fn {font_key, path}, acc ->
      PaperForge.register_font(acc, font_key, path: path)
    end)
  end

  defp resolve_font_faces([], _base_dir), do: {[], %{}}

  defp resolve_font_faces(font_faces, base_dir) do
    valid =
      font_faces
      |> Enum.reduce(%{}, &collect_valid_font_face(&1, &2, base_dir))
      |> Map.to_list()
      |> Enum.sort_by(&elem(&1, 0))

    valid
    |> Enum.zip(@font_face_slots)
    |> Enum.reduce({[], %{}}, fn {{down_family, path}, slot}, {reg_acc, map_acc} ->
      {[{slot, path} | reg_acc], Map.put(map_acc, down_family, slot)}
    end)
    |> then(fn {reg, map} -> {Enum.reverse(reg), map} end)
  end

  defp collect_valid_font_face(%{family: family, src: src}, acc, base_dir)
       when is_binary(family) and family != "" and is_binary(src) and src != "" do
    case resolve_local_font_path(src, base_dir) do
      {:ok, path} -> Map.put(acc, String.downcase(String.trim(family)), path)
      :error -> acc
    end
  end

  defp collect_valid_font_face(_face, acc, _base_dir), do: acc

  defp resolve_local_font_path(src, base_dir) do
    ext = src |> Path.extname() |> String.downcase()

    if ext in @font_face_extensions do
      resolve_checked_font_path(src, base_dir)
    else
      :error
    end
  end

  defp resolve_checked_font_path(src, nil) do
    if File.regular?(src), do: {:ok, src}, else: :error
  end

  defp resolve_checked_font_path(src, base_dir) when is_binary(base_dir) do
    if path_traversal?(src) do
      :error
    else
      expanded_base = Path.expand(base_dir)
      expanded = Path.expand(src, expanded_base)

      if within_base_dir?(expanded, expanded_base) and File.regular?(expanded) do
        {:ok, expanded}
      else
        :error
      end
    end
  end

  defp resolve_checked_font_path(_src, _base_dir), do: :error

  defp path_traversal?(path) do
    Path.type(path) == :absolute or ".." in Path.split(path)
  end

  defp within_base_dir?(expanded, expanded_base) do
    expanded == expanded_base or String.starts_with?(expanded, expanded_base <> "/")
  end

  defp build_css_opts(options, custom_fonts) do
    px_ratio = Keyword.get(options, :css_px_ratio, 0.75)

    []
    |> maybe_put_css_opt(:css_px_ratio, if(px_ratio == 0.75, do: nil, else: px_ratio))
    |> maybe_put_css_opt(
      :custom_fonts,
      if(map_size(custom_fonts) == 0, do: nil, else: custom_fonts)
    )
  end

  defp maybe_put_css_opt(opts, _key, nil), do: opts
  defp maybe_put_css_opt(opts, key, value), do: [{key, value} | opts]

  # -- DOM context enrichment (ancestors & element siblings) --

  defp enrich_nodes(nodes, ancestors) do
    {sibling_count, type_counts} = count_element_siblings(nodes)

    {enriched_rev, _idx, _type_seen, _prev} =
      Enum.reduce(nodes, {[], 0, %{}, []}, fn node, {acc, idx, type_seen, prev_siblings} ->
        if element_node?(node) do
          next_idx = idx + 1
          type_idx = Map.get(type_seen, node.tag, 0) + 1
          type_count = Map.fetch!(type_counts, node.tag)
          next_type_seen = Map.put(type_seen, node.tag, type_idx)
          classes = Map.get(node, :classes, [])
          summary = node_summary(node, classes, next_idx, sibling_count, type_idx, type_count)
          children = enrich_nodes(node.children, [summary | ancestors])

          enriched =
            node
            |> Map.put(:children, children)
            |> Map.put(:index, next_idx)
            |> Map.put(:sibling_count, sibling_count)
            |> Map.put(:type_index, type_idx)
            |> Map.put(:type_count, type_count)
            |> Map.put(:prev_siblings, prev_siblings)
            |> Map.put(:ancestors, ancestors)

          {[enriched | acc], next_idx, next_type_seen, [summary | prev_siblings]}
        else
          {[node | acc], idx, type_seen, prev_siblings}
        end
      end)

    Enum.reverse(enriched_rev)
  end

  defp count_element_siblings(nodes) do
    Enum.reduce(nodes, {0, %{}}, fn node, {count, by_tag} ->
      if element_node?(node) do
        {count + 1, Map.update(by_tag, node.tag, 1, &(&1 + 1))}
      else
        {count, by_tag}
      end
    end)
  end

  defp element_node?(%{tag: "#text"}), do: false
  defp element_node?(%{tag: tag}), do: tag not in @ignored_tags

  defp node_summary(node, classes, index, sibling_count, type_index, type_count) do
    %{
      tag: node.tag,
      attrs: node.attrs,
      classes: classes,
      index: index,
      sibling_count: sibling_count,
      type_index: type_index,
      type_count: type_count,
      children_empty?: node_empty?(node)
    }
  end

  defp node_empty?(%{children: children}) do
    Enum.all?(children, fn
      %{tag: "#text", text: text} -> (text || "") == ""
      _ -> false
    end)
  end

  # -- @page margin boxes -> native header/footer callbacks --

  defp finalize_page_options(page_options, css_opts) do
    {margin_boxes, cleaned} = Keyword.pop(page_options, :page_margins_boxes)
    {page_variants, cleaned} = Keyword.pop(cleaned, :page_variants)
    cleaned = Keyword.delete(cleaned, :font_faces)
    base_boxes = if is_map(margin_boxes), do: margin_boxes, else: %{}
    variants = if is_map(page_variants), do: page_variants, else: %{}

    if map_size(base_boxes) == 0 and map_size(variants) == 0 do
      cleaned
    else
      cleaned
      |> maybe_put_margin_band(:header, base_boxes, variants, @header_margin_slots, css_opts)
      |> maybe_put_margin_band(:footer, base_boxes, variants, @footer_margin_slots, css_opts)
    end
  end

  defp maybe_put_margin_band(options, kind, base_boxes, variants, slots, css_opts)
       when map_size(variants) == 0 do
    case extract_margin_entries(base_boxes, slots) do
      [] -> options
      entries -> Keyword.put(options, kind, margin_band_renderer(kind, entries, css_opts))
    end
  end

  defp maybe_put_margin_band(options, kind, base_boxes, variants, slots, css_opts) do
    if any_margin_band_entries?(base_boxes, variants, slots) do
      renderer = variant_margin_band_renderer(kind, base_boxes, variants, slots, css_opts)
      Keyword.put(options, kind, renderer)
    else
      options
    end
  end

  defp any_margin_band_entries?(base_boxes, variants, slots) do
    variant_boxes = Enum.map(Map.values(variants), &Map.get(&1, :page_margins_boxes, %{}))

    Enum.any?([base_boxes | variant_boxes], fn boxes ->
      is_map(boxes) and extract_margin_entries(boxes, slots) != []
    end)
  end

  defp variant_margin_band_renderer(kind, base_boxes, variants, slots, css_opts) do
    fn page, ctx ->
      base_boxes
      |> resolve_page_variant_boxes(variants, ctx.page_number)
      |> extract_margin_entries(slots)
      |> Enum.reduce(page, fn {align, entry}, acc ->
        render_margin_box_entry(acc, kind, align, entry, ctx, css_opts)
      end)
    end
  end

  defp resolve_page_variant_boxes(base_boxes, variants, page_number) do
    side = if rem(page_number, 2) == 0, do: :left, else: :right

    base_boxes
    |> merge_variant_boxes(variant_margin_boxes(variants, side))
    |> maybe_merge_first_variant_boxes(variants, page_number)
  end

  defp maybe_merge_first_variant_boxes(boxes, variants, 1),
    do: merge_variant_boxes(boxes, variant_margin_boxes(variants, :first))

  defp maybe_merge_first_variant_boxes(boxes, _variants, _page_number), do: boxes

  defp variant_margin_boxes(variants, key) do
    case Map.get(variants, key) do
      %{page_margins_boxes: boxes} when is_map(boxes) -> boxes
      _ -> nil
    end
  end

  defp merge_variant_boxes(acc_boxes, nil), do: acc_boxes

  defp merge_variant_boxes(acc_boxes, variant_boxes) when is_map(variant_boxes) do
    Map.merge(acc_boxes, variant_boxes, fn _key, base, override ->
      %{
        content: if(is_nil(override.content), do: base.content, else: override.content),
        styles: Map.merge(base.styles, override.styles)
      }
    end)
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

  defp margin_band_renderer(kind, entries, css_opts) do
    fn page, ctx ->
      Enum.reduce(entries, page, fn {align, entry}, acc ->
        render_margin_box_entry(acc, kind, align, entry, ctx, css_opts)
      end)
    end
  end

  defp render_margin_box_entry(page, kind, align, entry, ctx, css_opts) do
    text =
      entry.content
      |> resolve_page_content(ctx)
      |> apply_text_transform(:maps.get("text-transform", entry.styles, nil))

    if text == "" do
      page
    else
      opts =
        entry.styles
        |> CSS.to_options(css_opts)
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

  # -- Embedded CSS extraction --

  defp css_index(nodes, options) do
    embedded = collect_style_css(nodes)
    external = Keyword.get(options, :css, "")

    combined =
      case {embedded, external} do
        {"", ext} -> ext
        {emb, ""} -> emb
        {emb, ext} -> emb <> "\n" <> ext
      end

    CSS.parse_and_index_cached(combined,
      strict: Keyword.get(options, :strict_css, true),
      css_px_ratio: Keyword.get(options, :css_px_ratio, 0.75)
    )
  end

  defp collect_style_css(nodes) do
    case do_collect_styles(nodes, []) do
      [] -> ""
      [single] -> single
      many -> many |> Enum.reverse() |> Enum.join("\n")
    end
  end

  defp do_collect_styles([], acc), do: acc

  defp do_collect_styles([%{tag: "style", children: children} | rest], acc) do
    text = Enum.map_join(children, "", &Map.get(&1, :text, ""))
    do_collect_styles(rest, [text | acc])
  end

  defp do_collect_styles([%{children: []} | rest], acc), do: do_collect_styles(rest, acc)

  defp do_collect_styles([%{children: children} | rest], acc) do
    acc = do_collect_styles(children, acc)
    do_collect_styles(rest, acc)
  end

  # -- Flow compilation --

  defp compile_flow(nodes, indexed, page_options, css_opts) do
    ctx = %{
      rules: indexed,
      css_opts: css_opts,
      counters: %{},
      has_counters?: Map.get(indexed, :has_counters?, false),
      content_width: resolve_page_content_width(page_options)
    }

    {flow, _ctx} = render_nodes(Flow.new(), nodes, ctx, %{})
    {:ok, flow, page_options}
  rescue
    exception in [ArgumentError] -> {:error, Exception.message(exception)}
  end

  defp resolve_page_content_width(page_options) do
    page_options
    |> Keyword.take([:size, :orientation, :margins])
    |> Page.new()
    |> Page.content_width()
  rescue
    ArgumentError -> Page.new() |> Page.content_width()
  end

  defp render_nodes(flow, nodes, ctx, inherited) do
    Enum.reduce(nodes, {flow, ctx}, fn node, {current, current_ctx} ->
      render_node(current, node, current_ctx, inherited, {false, false})
    end)
  end

  defp render_item_nodes(flow, nodes, ctx, inherited, strip_width?) do
    nodes
    |> Enum.reject(&whitespace_text?/1)
    |> Enum.reduce({flow, ctx}, fn node, {current, current_ctx} ->
      render_node(current, node, current_ctx, inherited, {true, strip_width?})
    end)
  end

  defp render_node(flow, %{tag: "#text", text: value}, ctx, inherited, _item_mode?) do
    trimmed = collapse_and_trim(value)

    if trimmed == "" do
      {flow, ctx}
    else
      opts = CSS.to_options(inherited, ctx.css_opts) |> Keyword.put_new(:space_after, 0)
      {Flow.paragraph(flow, trimmed, opts), ctx}
    end
  end

  defp render_node(flow, %{tag: tag}, ctx, _inherited, _item_mode?)
       when tag in @ignored_tags,
       do: {flow, ctx}

  defp render_node(flow, node, ctx, inherited, item_mode?) do
    styles = CSS.styles_for(node, ctx.rules, inherited)

    hidden? =
      :maps.get("display", styles, nil) == "none" or
        :maps.get("visibility", styles, nil) == "hidden"

    if hidden? do
      {flow, ctx}
    else
      ctx = apply_node_counters(ctx, styles)

      {flow, next_ctx} =
        flow
        |> maybe_page_break(break_before?(styles))
        |> render_visible_node(node, ctx, styles, item_mode?)

      {maybe_page_break(flow, break_after?(styles)), next_ctx}
    end
  end

  defp apply_node_counters(ctx, styles)
       when is_map_key(styles, "counter-reset") or is_map_key(styles, "counter-increment") do
    counters =
      ctx.counters
      |> apply_counter_reset(:maps.get("counter-reset", styles, nil))
      |> apply_counter_increment(:maps.get("counter-increment", styles, nil))

    %{ctx | counters: counters, has_counters?: true}
  end

  defp apply_node_counters(ctx, _styles), do: ctx

  defp apply_counter_reset(counters, nil), do: counters

  defp apply_counter_reset(counters, value) do
    Enum.reduce(CSS.parse_counter_ops(value, 0), counters, fn {name, num}, acc ->
      Map.put(acc, name, num)
    end)
  end

  defp apply_counter_increment(counters, nil), do: counters

  defp apply_counter_increment(counters, value) do
    Enum.reduce(CSS.parse_counter_ops(value, 1), counters, fn {name, delta}, acc ->
      Map.update(acc, name, delta, &(&1 + delta))
    end)
  end

  defp maybe_page_break(flow, true), do: Flow.page_break(flow)
  defp maybe_page_break(flow, false), do: flow

  defp render_visible_node(flow, %{tag: "h" <> level} = node, ctx, styles, _item_mode?)
       when level in ~w(1 2 3 4 5 6) do
    level_int = String.to_integer(level)
    options = CSS.to_options(styles, ctx.css_opts) |> Keyword.put(:level, level_int)

    rendered =
      if needs_visual_wrapper?(styles) do
        box_opts =
          styles
          |> box_options(ctx.css_opts)
          |> maybe_put_absolute_intrinsic(styles)
          |> Keyword.put_new(:padding, 0)
          |> Keyword.put_new(:gap, 0)

        inner_opts =
          Keyword.drop(options, [:space_before, :space_after]) |> Keyword.put(:space_after, 0)

        Flow.box(flow, box_opts, fn inner ->
          render_heading_body(inner, node, level_int, ctx, styles, inner_opts)
        end)
      else
        render_heading_body(flow, node, level_int, ctx, styles, options)
      end

    {rendered, ctx}
  end

  defp render_visible_node(flow, %{tag: "p"} = node, ctx, styles, _item_mode?) do
    {render_paragraph_node(flow, node, ctx, styles, []), ctx}
  end

  defp render_visible_node(flow, %{tag: "figcaption"} = node, ctx, styles, _item_mode?) do
    {render_paragraph_node(flow, node, ctx, styles, size: 9, color: Color.gray(0.35)), ctx}
  end

  defp render_visible_node(flow, %{tag: "dt"} = node, ctx, styles, _item_mode?) do
    {render_paragraph_node(flow, node, ctx, styles, weight: :bold, space_after: 2), ctx}
  end

  defp render_visible_node(flow, %{tag: "dd"} = node, ctx, styles, _item_mode?) do
    {render_paragraph_node(flow, node, ctx, styles, indent: 18), ctx}
  end

  defp render_visible_node(flow, %{tag: "summary"} = node, ctx, styles, _item_mode?) do
    {render_paragraph_node(flow, node, ctx, styles, weight: :bold, space_after: 4), ctx}
  end

  defp render_visible_node(flow, %{tag: "address"} = node, ctx, styles, item_mode?) do
    render_container(flow, node, ctx, Map.put_new(styles, "font-style", "italic"), item_mode?)
  end

  defp render_visible_node(flow, %{tag: "blockquote"} = node, ctx, styles, _item_mode?) do
    options =
      Keyword.merge([indent: 20, color: Color.gray(0.35)], CSS.to_options(styles, ctx.css_opts))

    {Flow.paragraph(flow, styled_text(node, styles), options), ctx}
  end

  defp render_visible_node(flow, %{tag: "pre"} = node, ctx, styles, _item_mode?) do
    options = Keyword.merge([font: :courier, size: 8.5], CSS.to_options(styles, ctx.css_opts))
    {Flow.paragraph(flow, styled_text(node, styles), options), ctx}
  end

  defp render_visible_node(flow, %{tag: "hr"}, ctx, styles, _item_mode?) do
    {Flow.divider(flow, divider_options(styles, ctx.css_opts)), ctx}
  end

  defp render_visible_node(flow, %{tag: tag} = node, ctx, styles, _item_mode?)
       when tag in ["ul", "ol"] do
    {items_rev, next_ctx} =
      node.children
      |> Enum.filter(&(&1.tag == "li"))
      |> Enum.reduce({[], ctx}, fn item, {acc, item_ctx} ->
        item_styles = CSS.styles_for(item, item_ctx.rules, styles)
        item_ctx = apply_node_counters(item_ctx, item_styles)
        {[list_item_text(item, item_ctx, item_styles) | acc], item_ctx}
      end)

    options =
      styles
      |> CSS.to_options(ctx.css_opts)
      |> Keyword.put(:type, list_type(:maps.get("list-style-type", styles, nil), tag))

    {Flow.list(flow, Enum.reverse(items_rev), options), next_ctx}
  end

  defp render_visible_node(flow, %{tag: "table"} = node, ctx, styles, _item_mode?) do
    flow = maybe_render_table_caption(flow, node, ctx, styles)
    {columns, rows, css_options} = compile_table(node, ctx, styles)

    rendered =
      Flow.table(
        flow,
        columns,
        rows,
        imported_table_options(Keyword.merge(CSS.to_options(styles, ctx.css_opts), css_options))
      )

    {rendered, ctx}
  end

  defp render_visible_node(flow, %{tag: "img", attrs: %{"src" => src}}, ctx, styles, _item?)
       when is_binary(src) and src != "" do
    {render_image_node(flow, src, CSS.to_options(styles, ctx.css_opts)), ctx}
  end

  defp render_visible_node(flow, %{tag: "img"}, ctx, _styles, _item_mode?), do: {flow, ctx}

  defp render_visible_node(flow, %{tag: "svg", raw: source}, ctx, styles, _item_mode?)
       when is_binary(source) do
    {Flow.svg(flow, source, CSS.to_options(styles, ctx.css_opts)), ctx}
  end

  defp render_visible_node(flow, %{tag: "svg"}, ctx, _styles, _item_mode?), do: {flow, ctx}

  defp render_visible_node(flow, %{tag: tag} = node, ctx, styles, item_mode?)
       when tag in @container_tags do
    render_container(flow, node, ctx, styles, item_mode?)
  end

  defp render_visible_node(flow, %{tag: tag} = node, ctx, styles, _item_mode?)
       when tag in @inline_tags do
    rendered =
      if position_absolute?(styles) do
        box_opts =
          styles
          |> box_options(ctx.css_opts)
          |> maybe_put_absolute_intrinsic(styles)
          |> Keyword.put_new(:padding, 0)
          |> Keyword.put_new(:gap, 0)

        Flow.box(flow, box_opts, fn inner ->
          render_inline_group(inner, [node], ctx, styles, {nil, nil})
        end)
      else
        render_inline_group(flow, [node], ctx, styles, {nil, nil})
      end

    {rendered, ctx}
  end

  defp render_visible_node(flow, node, ctx, styles, _item_mode?) do
    render_nodes(flow, node.children, ctx, styles)
  end

  defp render_paragraph_node(flow, node, ctx, styles, defaults) do
    options =
      case defaults do
        [] -> CSS.to_options(styles, ctx.css_opts)
        _ -> Keyword.merge(defaults, CSS.to_options(styles, ctx.css_opts))
      end

    if needs_visual_wrapper?(styles) do
      box_opts =
        styles
        |> box_options(ctx.css_opts)
        |> maybe_put_absolute_intrinsic(styles)
        |> Keyword.put_new(:padding, 0)
        |> Keyword.put_new(:gap, 0)

      inner_opts =
        Keyword.drop(options, [:space_before, :space_after]) |> Keyword.put(:space_after, 0)

      Flow.box(flow, box_opts, fn inner ->
        render_paragraph_body(inner, node, ctx, styles, inner_opts)
      end)
    else
      render_paragraph_body(flow, node, ctx, styles, options)
    end
  end

  defp render_heading_body(flow, node, level_int, ctx, styles, options) do
    before_p = pseudo_content(node, :before, ctx, styles)
    after_p = pseudo_content(node, :after, ctx, styles)

    if before_p || after_p do
      runs =
        pseudo_runs(before_p, ctx.css_opts) ++
          [styled_text(node, styles)] ++
          pseudo_runs(after_p, ctx.css_opts)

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

  defp render_paragraph_body(flow, node, ctx, styles, options) do
    before_p = pseudo_content(node, :before, ctx, styles)
    after_p = pseudo_content(node, :after, ctx, styles)

    if before_p || after_p || contains_inline_element?(node.children) do
      runs =
        pseudo_runs(before_p, ctx.css_opts) ++
          build_rich_runs(node.children, ctx, styles) ++
          pseudo_runs(after_p, ctx.css_opts)

      Flow.rich_text(flow, runs, options)
    else
      Flow.paragraph(flow, styled_text(node, styles), options)
    end
  end

  defp needs_visual_wrapper?(styles)
       when is_map_key(styles, "border-top") or is_map_key(styles, "border-right") or
              is_map_key(styles, "border-bottom") or is_map_key(styles, "border-left") or
              is_map_key(styles, "border-radius") or is_map_key(styles, "box-shadow"),
       do: true

  defp needs_visual_wrapper?(styles) do
    position_absolute?(styles) or has_linear_gradient?(:maps.get("background", styles, nil))
  end

  defp has_linear_gradient?(bg) when is_binary(bg), do: String.contains?(bg, "linear-gradient")
  defp has_linear_gradient?(_), do: false

  defp position_absolute?(%{"position" => pos}) when is_binary(pos),
    do: String.downcase(String.trim(pos)) == "absolute"

  defp position_absolute?(_), do: false

  defp maybe_put_absolute_intrinsic(opts, styles) do
    if position_absolute?(styles),
      do: Keyword.put_new(opts, :width, :intrinsic),
      else: opts
  end

  defp box_options(styles, css_opts) do
    styles
    |> CSS.to_box_options(css_opts)
    |> resolve_box_background_image()
  end

  defp resolve_box_background_image(opts) do
    case Keyword.fetch(opts, :background_image) do
      {:ok, src} when is_binary(src) ->
        decode_box_background_image(opts, src)

      _ ->
        opts
    end
  end

  defp decode_box_background_image(opts, src) do
    case decode_data_uri(String.trim(src)) do
      :not_data_uri -> opts
      {:image, bytes} -> Keyword.put(opts, :background_image, bytes)
      _ -> Keyword.delete(opts, :background_image)
    end
  end

  # -- Native Box Model containers (flex, grid, box) --

  defp render_container(flow, node, ctx, styles, item_mode?) do
    case :maps.get("display", styles, nil) do
      "flex" -> render_flex_container(flow, node, ctx, styles, item_mode?)
      "grid" -> render_grid_container(flow, node, ctx, styles, item_mode?)
      _ -> render_block_container(flow, node, ctx, styles, item_mode?)
    end
  end

  defp render_flex_container(flow, node, ctx, styles, item_mode?) do
    box_opts =
      styles
      |> box_options(ctx.css_opts)
      |> maybe_strip_width(item_mode?)
      |> Keyword.put_new(:padding, 0)
      |> Keyword.put_new(:gap, 0)

    if :maps.get("flex-direction", styles, nil) == "column" do
      {children_flow, next_ctx} = render_container_children(Flow.new(), node, ctx, styles)
      {Flow.visual(flow, :column, children_flow, box_opts), next_ctx}
    else
      wrap? = Keyword.get(box_opts, :flex_wrap, false)

      col_widths =
        if wrap?, do: nil, else: resolve_flex_column_widths(node.children, ctx, styles)

      row_opts = maybe_put(box_opts, :column_widths, col_widths)
      strip_child_width? = not is_nil(col_widths)

      {children_flow, next_ctx} =
        render_item_nodes(Flow.new(), node.children, ctx, styles, strip_child_width?)

      {Flow.visual(flow, :row, children_flow, row_opts), next_ctx}
    end
  end

  defp render_grid_container(flow, node, ctx, styles, item_mode?) do
    {columns, col_widths} =
      CSS.parse_grid_columns(:maps.get("grid-template-columns", styles, nil), ctx.css_opts)

    grid_opts =
      styles
      |> box_options(ctx.css_opts)
      |> normalize_grid_areas_for_visual()
      |> maybe_strip_width(item_mode?)
      |> Keyword.put(:columns, columns)
      |> Keyword.put_new(:padding, 0)
      |> Keyword.put_new(:gap, 0)
      |> maybe_put(:column_widths, col_widths)

    {children_flow, next_ctx} = render_item_nodes(Flow.new(), node.children, ctx, styles, true)
    {Flow.visual(flow, :block_grid, children_flow, grid_opts), next_ctx}
  end

  defp normalize_grid_areas_for_visual(opts) do
    case Keyword.fetch(opts, :grid_areas) do
      {:ok, areas} when is_map(areas) and map_size(areas) > 0 ->
        normalized =
          Map.new(areas, fn
            {name, {r, c, rs, cs}} when is_integer(r) and r >= 1 and is_integer(c) and c >= 1 ->
              {name, {r - 1, c - 1, rs, cs}}

            other ->
              other
          end)

        Keyword.put(opts, :grid_areas, normalized)

      _ ->
        opts
    end
  end

  defp render_block_container(flow, node, ctx, styles, {item_mode?, strip_width?}) do
    cond do
      CSS.has_box_styling?(styles) or position_absolute?(styles) or
          inline_block?(styles) ->
        box_opts =
          styles
          |> box_options(ctx.css_opts)
          |> maybe_put_absolute_intrinsic(styles)
          |> maybe_put_inline_block_align(styles)
          |> maybe_strip_width(strip_width?)
          |> Keyword.put_new(:padding, 0)
          |> Keyword.put_new(:gap, 0)

        {children_flow, next_ctx} = render_container_children(Flow.new(), node, ctx, styles)
        box_opts = maybe_put_auto_breakable(box_opts, item_mode?, styles, children_flow)
        {Flow.visual(flow, :box, children_flow, box_opts), next_ctx}

      item_mode? ->
        col_opts =
          styles
          |> box_options(ctx.css_opts)
          |> maybe_strip_width(strip_width?)
          |> Keyword.put_new(:padding, 0)
          |> Keyword.put_new(:gap, 2)

        {children_flow, next_ctx} = render_container_children(Flow.new(), node, ctx, styles)
        {Flow.visual(flow, :column, children_flow, col_opts), next_ctx}

      true ->
        {margin_top, margin_bottom} = CSS.vertical_margins(styles, ctx.css_opts)

        {flow, next_ctx} =
          flow
          |> maybe_spacer(margin_top)
          |> render_container_children(node, ctx, styles)

        {maybe_spacer(flow, margin_bottom), next_ctx}
    end
  end

  defp inline_block?(%{"display" => display}) when is_binary(display),
    do: String.downcase(String.trim(display)) == "inline-block"

  defp inline_block?(_), do: false

  defp maybe_put_inline_block_align(box_opts, styles) do
    if inline_block?(styles) and is_nil(box_opts[:align]) do
      case normalized_text_align(:maps.get("text-align", styles, nil)) do
        :center -> Keyword.put(box_opts, :align, :center)
        :right -> Keyword.put(box_opts, :align, :right)
        _ -> box_opts
      end
    else
      box_opts
    end
  end

  defp normalized_text_align(value) when is_binary(value) do
    case String.downcase(String.trim(value)) do
      "center" -> :center
      "right" -> :right
      _ -> nil
    end
  end

  defp normalized_text_align(_), do: nil

  defp maybe_put_auto_breakable(box_opts, false, styles, %Flow{blocks: [_, _ | _]}) do
    if auto_breakable?(box_opts, styles) do
      Keyword.put_new(box_opts, :breakable, true)
    else
      box_opts
    end
  end

  defp maybe_put_auto_breakable(box_opts, _item_mode?, _styles, _children_flow), do: box_opts

  defp auto_breakable?(box_opts, styles) do
    not Keyword.get(box_opts, :keep_together, false) and
      is_nil(box_opts[:height]) and
      is_nil(box_opts[:max_height]) and
      box_opts[:overflow] != :hidden and
      not position_absolute?(styles) and
      not inline_block?(styles)
  end

  # -- Data URI image helpers --

  defp render_image_node(flow, src, opts) do
    case decode_data_uri(String.trim(src)) do
      :not_data_uri -> Flow.image(flow, src, opts)
      {:image, bytes} -> Flow.image(flow, bytes, opts)
      {:svg, svg_source} -> Flow.svg(flow, svg_source, opts)
      :invalid -> flow
    end
  end

  defp decode_data_uri(src) when byte_size(src) >= 5 do
    if String.downcase(binary_part(src, 0, 5)) == "data:" do
      parse_data_uri_body(binary_part(src, 5, byte_size(src) - 5))
    else
      :not_data_uri
    end
  end

  defp decode_data_uri(_src), do: :not_data_uri

  defp parse_data_uri_body(body) do
    case String.split(body, ",", parts: 2) do
      [meta, payload] ->
        [mime | params] =
          meta
          |> String.downcase()
          |> String.split(";")
          |> Enum.map(&String.trim/1)

        decode_data_uri_payload(mime, "base64" in params, payload)

      _ ->
        :invalid
    end
  end

  defp decode_data_uri_payload(mime, true, payload)
       when mime in ["image/png", "image/jpeg", "image/jpg", "image/webp"] do
    case Base.decode64(payload, ignore: :whitespace) do
      {:ok, bytes} when byte_size(bytes) > 0 -> {:image, bytes}
      _ -> :invalid
    end
  end

  defp decode_data_uri_payload("image/svg+xml", true, payload) do
    case Base.decode64(payload, ignore: :whitespace) do
      {:ok, svg} when svg != "" -> {:svg, svg}
      _ -> :invalid
    end
  end

  defp decode_data_uri_payload("image/svg+xml", false, payload) do
    svg = decode_svg_data_payload(payload)
    if svg == "", do: :invalid, else: {:svg, svg}
  end

  defp decode_data_uri_payload(_mime, _base64?, _payload), do: :invalid

  defp decode_svg_data_payload(payload) do
    trimmed = String.trim(payload)

    if String.contains?(trimmed, "<") and not String.contains?(trimmed, "%3C") and
         not String.contains?(trimmed, "%3c") do
      trimmed
    else
      safe_uri_decode(trimmed)
    end
  end

  defp safe_uri_decode(value) do
    URI.decode(value)
  rescue
    ArgumentError -> value
  end

  defp maybe_spacer(flow, margin) when is_number(margin) and margin > 0,
    do: Flow.spacer(flow, margin)

  defp maybe_spacer(flow, _), do: flow

  defp render_container_children(flow, node, ctx, styles) do
    children = node.children
    non_empty = Enum.reject(children, &whitespace_text?/1)
    before_p = pseudo_content(node, :before, ctx, styles)

    cond do
      non_empty == [] ->
        after_p = pseudo_content(node, :after, ctx, styles)

        flow =
          flow
          |> maybe_render_pseudo_block(before_p, ctx.css_opts)
          |> maybe_render_pseudo_block(after_p, ctx.css_opts)

        {flow, ctx}

      Enum.all?(non_empty, &inline_or_text?/1) ->
        after_p = pseudo_content(node, :after, ctx, styles)
        {render_inline_group(flow, children, ctx, styles, {before_p, after_p}), ctx}

      true ->
        {flow, next_ctx} =
          flow
          |> maybe_render_pseudo_block(before_p, ctx.css_opts)
          |> render_nodes(children, ctx, styles)

        after_p = pseudo_content(node, :after, next_ctx, styles)
        {maybe_render_pseudo_block(flow, after_p, next_ctx.css_opts), next_ctx}
    end
  end

  defp render_inline_group(flow, children, ctx, styles, {before_p, after_p}) do
    opts =
      styles
      |> CSS.to_options(ctx.css_opts)
      |> Keyword.drop([:padding, :fill_color, :stroke_color, :line_width, :width, :height])
      |> Keyword.put_new(:space_after, 0)

    if before_p || after_p || contains_inline_element?(children) do
      runs =
        pseudo_runs(before_p, ctx.css_opts) ++
          build_rich_runs(children, ctx, styles) ++
          pseudo_runs(after_p, ctx.css_opts)

      Flow.rich_text(flow, runs, opts)
    else
      text =
        children
        |> Enum.map_join("", &plain_text/1)
        |> collapse_and_trim()
        |> apply_text_transform(:maps.get("text-transform", styles, nil))

      if text == "", do: flow, else: Flow.paragraph(flow, text, opts)
    end
  end

  # -- Pseudo-element helpers (::before / ::after) --

  defp pseudo_content(node, pseudo, ctx, styles) do
    case CSS.pseudo_styles_for(node, pseudo, ctx.rules, styles) do
      %{"content" => content} = p_styles when is_binary(content) and content != "" ->
        resolve_visible_pseudo(p_styles, content, ctx)

      _ ->
        nil
    end
  end

  defp resolve_visible_pseudo(p_styles, content, ctx) do
    if :maps.get("display", p_styles, nil) == "none" or
         :maps.get("visibility", p_styles, nil) == "hidden" do
      nil
    else
      resolved =
        if CSS.contains_counter_expr?(content),
          do: CSS.resolve_content(content, ctx.counters),
          else: content

      if resolved == "", do: nil, else: Map.put(p_styles, "content", resolved)
    end
  end

  defp pseudo_runs(nil, _css_opts), do: []

  defp pseudo_runs(%{"content" => content} = p_styles, css_opts) do
    text = apply_text_transform(content, :maps.get("text-transform", p_styles, nil))
    opts = inline_css_options(p_styles, css_opts)
    if opts == [], do: [text], else: [{text, opts}]
  end

  defp maybe_render_pseudo_block(flow, nil, _css_opts), do: flow

  defp maybe_render_pseudo_block(flow, %{"content" => content} = p_styles, css_opts) do
    text = apply_text_transform(content, :maps.get("text-transform", p_styles, nil))
    p_opts = p_styles |> CSS.to_options(css_opts) |> Keyword.put_new(:space_after, 0)

    if CSS.has_box_styling?(p_styles) or position_absolute?(p_styles) do
      box_opts =
        p_styles
        |> box_options(css_opts)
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

  defp list_item_text(item, ctx, item_styles) do
    before_text = pseudo_plain_text(pseudo_content(item, :before, ctx, item_styles))
    after_text = pseudo_plain_text(pseudo_content(item, :after, ctx, item_styles))
    before_text <> styled_text(item, item_styles) <> after_text
  end

  defp pseudo_plain_text(nil), do: ""

  defp pseudo_plain_text(%{"content" => content} = p_styles),
    do: apply_text_transform(content, :maps.get("text-transform", p_styles, nil))

  defp resolve_flex_column_widths(children, ctx, parent_styles) do
    items = Enum.reject(children, &whitespace_text?/1)

    specs =
      Enum.map(items, fn child ->
        if child.tag == "#text" do
          nil
        else
          child
          |> CSS.styles_for(ctx.rules, parent_styles)
          |> CSS.child_column_width(ctx.css_opts)
        end
      end)

    if Enum.any?(specs, &(not is_nil(&1))) do
      normalize_flex_specs(specs)
    else
      nil
    end
  end

  defp normalize_flex_specs(specs) do
    cond do
      Enum.all?(specs, &match?({:fr, _}, &1)) ->
        total = specs |> Enum.map(fn {:fr, n} -> n end) |> Enum.sum()
        Enum.map(specs, fn {:fr, n} -> {:percent, n / total * 100.0} end)

      Enum.any?(specs, &match?({:fr, _}, &1)) ->
        Enum.map(specs, fn
          nil -> :intrinsic
          {:fr, _} -> :fill
          other -> other
        end)

      true ->
        Enum.map(specs, fn
          nil -> :fill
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

  defp build_rich_runs(children, ctx, parent_styles) do
    base_size = CSS.parse_length(:maps.get("font-size", parent_styles, nil), ctx.css_opts) || 10.0

    children
    |> Enum.flat_map(&collect_runs(&1, ctx, parent_styles, [], base_size))
    |> trim_boundary_runs()
  end

  defp collect_runs(%{tag: "#text", text: value}, _ctx, _inherited, run_opts, _base_size) do
    collapsed = collapse_whitespace(value)

    if collapsed == "" do
      []
    else
      if run_opts == [], do: [collapsed], else: [{collapsed, run_opts}]
    end
  end

  defp collect_runs(%{tag: "br"}, _ctx, _inherited, _run_opts, _base_size), do: ["\n"]

  defp collect_runs(node, ctx, inherited, run_opts, base_size) do
    node_styles = CSS.styles_for(node, ctx.rules, inherited)
    explicit_styles = CSS.styles_for(node, ctx.rules, %{})
    tag_opts = inline_tag_options(node, base_size)
    css_opts = inline_css_options(node_styles, ctx.css_opts)

    merged_opts =
      run_opts
      |> Keyword.merge(css_opts)
      |> Keyword.merge(tag_opts)
      |> merge_explicit_inline_opts(explicit_styles, ctx.css_opts)

    child_runs =
      Enum.flat_map(node.children, &collect_runs(&1, ctx, node_styles, merged_opts, base_size))

    if node.tag == "q" do
      wrap_quote_runs(child_runs, merged_opts)
    else
      child_runs
    end
  end

  defp merge_explicit_inline_opts(opts, explicit, _css_opts) when map_size(explicit) == 0,
    do: opts

  defp merge_explicit_inline_opts(opts, explicit, css_opts),
    do: Keyword.merge(opts, inline_css_options(explicit, css_opts))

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

    case :maps.get("href", attrs, nil) do
      href when is_binary(href) and href != "" -> Keyword.put(base, :link, href)
      _ -> base
    end
  end

  defp inline_tag_options(_node, _base_size), do: []

  defp inline_css_options(styles, css_opts), do: CSS.inline_options(styles, css_opts)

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

  defp maybe_render_table_caption(flow, table_node, ctx, table_styles) do
    case Enum.find(table_node.children, &(&1.tag == "caption")) do
      nil ->
        flow

      caption ->
        caption_styles = CSS.styles_for(caption, ctx.rules, table_styles)

        opts =
          Keyword.merge(
            [weight: :bold, size: 10, space_after: 4],
            CSS.to_options(caption_styles, ctx.css_opts)
          )

        render_paragraph_body(flow, caption, ctx, caption_styles, opts)
    end
  end

  defp compile_table(node, ctx, inherited) do
    rows = table_rows_in_order(node)

    parsed =
      Enum.map(rows, fn {row, footer?} ->
        row_styles = CSS.styles_for(row, ctx.rules, inherited)

        row_bg_color =
          CSS.parse_color(
            :maps.get("background-color", row_styles, nil) ||
              :maps.get("background", row_styles, nil)
          )

        row.children
        |> Enum.filter(&(&1.tag in ["th", "td"]))
        |> Enum.map(&compile_table_cell(&1, ctx, row_styles, row_bg_color, footer?))
      end)

    header_node = descendants(node, "th") |> List.first()
    cell_node = descendants(node, "td") |> List.first()
    header_styles = if(header_node, do: CSS.styles_for(header_node, ctx.rules, %{}), else: %{})
    cell_styles = if(cell_node, do: CSS.styles_for(cell_node, ctx.rules, inherited), else: %{})

    stripe_styles =
      CSS.selector_styles(ctx.rules, [
        "tr:nth-child(even)",
        "tbody tr:nth-child(even)",
        "tr:nth-child(even) td",
        "tbody tr:nth-child(even) td"
      ])

    css_options =
      CSS.table_options(inherited, header_styles, cell_styles, stripe_styles, ctx.css_opts)

    case parsed do
      [columns | data] ->
        col_widths = extract_table_column_widths(node, rows, columns, ctx, inherited)
        {columns, data, maybe_put(css_options, :column_widths, col_widths)}

      [] ->
        {[], [], css_options}
    end
  end

  defp extract_table_column_widths(table_node, rows, columns, ctx, inherited) do
    col_count = Enum.reduce(columns, 0, fn cell, acc -> acc + Map.get(cell, :colspan, 1) end)

    if col_count <= 0 do
      nil
    else
      specs =
        table_col_width_specs(table_node, ctx, inherited)
        |> fallback_first_row_width_specs(rows, ctx, inherited)

      if Enum.any?(specs, &(not is_nil(&1))) do
        table_width = resolve_table_total_width(table_node, inherited, ctx)
        resolve_table_column_widths(specs, col_count, table_width)
      else
        nil
      end
    end
  end

  defp table_col_width_specs(table_node, ctx, inherited) do
    table_node
    |> table_col_nodes()
    |> Enum.flat_map(fn col ->
      col_styles = CSS.styles_for(col, ctx.rules, inherited)
      raw_width = :maps.get("width", col_styles, nil) || :maps.get("width", col.attrs, nil)
      spec = CSS.parse_table_col_width(raw_width, ctx.css_opts)
      List.duplicate(spec, parse_span(:maps.get("span", col.attrs, nil)))
    end)
  end

  defp table_col_nodes(table_node) do
    Enum.flat_map(table_node.children, fn
      %{tag: "col"} = col -> [col]
      %{tag: "colgroup", children: children} -> Enum.filter(children, &(&1.tag == "col"))
      _ -> []
    end)
  end

  defp fallback_first_row_width_specs(specs, rows, ctx, inherited) do
    if Enum.any?(specs, &(not is_nil(&1))) do
      specs
    else
      first_row_width_specs(rows, ctx, inherited)
    end
  end

  defp first_row_width_specs([], _ctx, _inherited), do: []

  defp first_row_width_specs([{first_row, _footer?} | _], ctx, inherited) do
    row_styles = CSS.styles_for(first_row, ctx.rules, inherited)

    first_row.children
    |> Enum.filter(&(&1.tag in ["th", "td"]))
    |> Enum.flat_map(fn cell ->
      span = parse_span(:maps.get("colspan", cell.attrs, nil))
      cell_styles = CSS.styles_for(cell, ctx.rules, row_styles)
      raw_width = :maps.get("width", cell_styles, nil) || :maps.get("width", cell.attrs, nil)
      spec = if span == 1, do: CSS.parse_table_col_width(raw_width, ctx.css_opts), else: nil
      List.duplicate(spec, span)
    end)
  end

  defp resolve_table_total_width(table_node, inherited, ctx) do
    raw = :maps.get("width", inherited, nil) || :maps.get("width", table_node.attrs, nil)

    case CSS.parse_table_col_width(raw, ctx.css_opts) do
      {:percent, pct} -> ctx.content_width * pct / 100.0
      w when is_number(w) and w > 0 -> min(w * 1.0, ctx.content_width)
      _ -> ctx.content_width
    end
  end

  defp resolve_table_column_widths(specs, col_count, table_width) do
    padded = pad_or_trim_specs(specs, col_count)

    resolved =
      Enum.map(padded, fn
        {:percent, pct} -> table_width * pct / 100.0
        w when is_number(w) and w > 0 -> w * 1.0
        _ -> :auto
      end)

    finalize_table_column_widths(resolved, col_count, table_width)
  end

  defp pad_or_trim_specs(specs, col_count) do
    len = length(specs)

    cond do
      len == col_count -> specs
      len > col_count -> Enum.take(specs, col_count)
      true -> specs ++ List.duplicate(nil, col_count - len)
    end
  end

  defp finalize_table_column_widths(resolved, col_count, table_width) do
    {fixed_sum, auto_count} =
      Enum.reduce(resolved, {0.0, 0}, fn
        :auto, {sum, autos} -> {sum, autos + 1}
        w, {sum, autos} -> {sum + w, autos}
      end)

    cond do
      auto_count > 0 and table_width - fixed_sum > 0.0 ->
        replace_auto_widths(resolved, (table_width - fixed_sum) / auto_count)

      auto_count > 0 ->
        resolved
        |> replace_auto_widths(table_width / col_count)
        |> scale_widths_to_fit(table_width)

      fixed_sum > table_width + 0.001 ->
        scale_widths_to_fit(resolved, table_width)

      true ->
        resolved
    end
  end

  defp replace_auto_widths(resolved, replacement) do
    Enum.map(resolved, fn
      :auto -> replacement
      width -> width
    end)
  end

  defp scale_widths_to_fit(widths, max_width) do
    total = Enum.sum(widths)

    if total > 0.0 do
      factor = max_width / total
      Enum.map(widths, &(&1 * factor))
    else
      widths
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

  defp compile_table_cell(cell, ctx, row_styles, row_bg_color, footer?) do
    cell_styles = CSS.styles_for(cell, ctx.rules, row_styles)
    cell_options = CSS.to_options(cell_styles, ctx.css_opts)
    fill = cell_options[:fill_color] || row_bg_color

    cell_color =
      if cell.tag == "th" and is_nil(fill) do
        explicit = CSS.styles_for(cell, ctx.rules, %{})
        if Map.has_key?(explicit, "color"), do: cell_options[:color], else: nil
      else
        cell_options[:color]
      end

    built =
      Flow.cell(styled_text(cell, cell_styles),
        colspan: parse_span(:maps.get("colspan", cell.attrs, nil)),
        rowspan: parse_span(:maps.get("rowspan", cell.attrs, nil)),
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

  defp divider_options(styles, css_opts) do
    border =
      CSS.parse_border_shorthand(
        :maps.get("border-top", styles, nil) || :maps.get("border", styles, nil),
        css_opts
      )

    opts = CSS.to_options(styles, css_opts)

    color =
      CSS.parse_color(:maps.get("border-color", styles, nil) || :maps.get("color", styles, nil)) ||
        border[:color] ||
        Color.gray(0.8)

    width =
      CSS.parse_length(
        :maps.get("border-width", styles, nil) || :maps.get("height", styles, nil),
        css_opts
      ) ||
        border[:width] || 0.75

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
      |> collapse_and_trim()

    "“" <> inner <> "”"
  end

  defp plain_text(node) do
    node.children
    |> Enum.map_join("", &plain_text/1)
    |> collapse_and_trim()
  end

  defp styled_text(node, styles) do
    node
    |> plain_text()
    |> apply_text_transform(:maps.get("text-transform", styles, nil))
  end

  defp apply_text_transform(value, "uppercase"), do: String.upcase(value)
  defp apply_text_transform(value, "lowercase"), do: String.downcase(value)

  defp apply_text_transform(value, "capitalize"),
    do: value |> String.split() |> Enum.map_join(" ", &String.capitalize/1)

  defp apply_text_transform(value, _), do: value

  defp whitespace_text?(%{tag: "#text", text: value}), do: ascii_blank?(value)
  defp whitespace_text?(_), do: false

  defp ascii_blank?(""), do: true

  defp ascii_blank?(<<ch, rest::binary>>) when ch in [?\s, ?\t, ?\n, ?\r, ?\f, ?\v],
    do: ascii_blank?(rest)

  defp ascii_blank?(_), do: false

  defp collapse_and_trim(value) when is_binary(value) do
    if ascii_blank?(value) do
      ""
    else
      value |> collapse_whitespace() |> trim_ascii_space()
    end
  end

  defp collapse_whitespace(bin) when is_binary(bin) do
    if needs_ws_collapse?(bin, false) do
      bin |> do_collapse_ws(false, []) |> Enum.reverse() |> IO.iodata_to_binary()
    else
      bin
    end
  end

  defp needs_ws_collapse?("", _prev_space?), do: false

  defp needs_ws_collapse?(<<ch, _::binary>>, _prev_space?)
       when ch in [?\n, ?\r, ?\t, ?\f, ?\v],
       do: true

  defp needs_ws_collapse?(<<?\s, _::binary>>, true), do: true
  defp needs_ws_collapse?(<<?\s, rest::binary>>, false), do: needs_ws_collapse?(rest, true)

  defp needs_ws_collapse?(<<_ch, rest::binary>>, _prev_space?),
    do: needs_ws_collapse?(rest, false)

  defp do_collapse_ws("", _in_ws?, acc), do: acc

  defp do_collapse_ws(<<ch, rest::binary>>, true, acc)
       when ch in [?\s, ?\t, ?\n, ?\r, ?\f, ?\v] do
    do_collapse_ws(rest, true, acc)
  end

  defp do_collapse_ws(<<ch, rest::binary>>, false, acc)
       when ch in [?\s, ?\t, ?\n, ?\r, ?\f, ?\v] do
    do_collapse_ws(rest, true, [" " | acc])
  end

  defp do_collapse_ws(<<ch, rest::binary>>, _in_ws?, acc) do
    do_collapse_ws(rest, false, [<<ch>> | acc])
  end

  defp trim_ascii_space(""), do: ""
  defp trim_ascii_space(<<" ", rest::binary>>), do: trim_ascii_space(rest)

  defp trim_ascii_space(bin) do
    size = byte_size(bin)
    if :binary.at(bin, size - 1) == ?\s, do: binary_part(bin, 0, size - 1), else: bin
  end

  defp break_before?(styles),
    do:
      :maps.get("page-break-before", styles, nil) == "always" or
        :maps.get("break-before", styles, nil) in ["page", "always"]

  defp break_after?(styles),
    do:
      :maps.get("page-break-after", styles, nil) == "always" or
        :maps.get("break-after", styles, nil) in ["page", "always"]

  defp maybe_put(options, _key, nil), do: options
  defp maybe_put(options, key, value), do: Keyword.put(options, key, value)
end
