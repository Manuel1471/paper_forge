defmodule PaperForge.Import.CSS do
  @moduledoc """
  Validated CSS engine used by the HTML importer.

  Supports full CSS selectors (element, `.class`, `#id`, compound, attribute
  selectors, combinators ` `, `>`, `+`, `~`, pseudo-classes `:first-child`,
  `:last-child`, `:only-child`, `:nth-child()`, `:empty`, `:not()`,
  pseudo-elements `::before` / `::after`, `:root`, comma-separated lists),
  `!important` cascade layers, CSS specificity ordering, `@media` print/all
  unwrapping, `@page` rules with margin boxes (`@top-left`, etc.), `@font-face`,
  CSS custom properties (`--var`) with `var(--name, fallback)` resolution,
  `calc()`, modern Flexbox and Grid declarations, gradients, shadows, per-side
  padding and borders, colors (`#RGB`, `#RRGGBB`, `rgb()`, `rgba()`, `hsl()`,
  `hsla()`, and named colors), and page-break controls without dynamic atom
  creation.
  """

  import Bitwise

  alias PaperForge.Color

  @properties MapSet.new(~w(
    color background background-color background-image background-size background-position background-repeat
    font-family font-size font-weight font-style
    text-align text-transform text-decoration text-indent text-overflow vertical-align
    line-height letter-spacing word-spacing
    padding padding-top padding-right padding-bottom padding-left
    margin margin-top margin-right margin-bottom margin-left
    border border-top border-right border-bottom border-left
    border-color border-width border-style border-radius
    border-top-left-radius border-top-right-radius border-bottom-right-radius border-bottom-left-radius
    border-collapse border-spacing
    box-shadow box-sizing opacity width min-width max-width height min-height max-height
    display visibility overflow white-space word-break overflow-wrap cursor table-layout
    position top right bottom left z-index float clear outline transform
    flex flex-direction flex-wrap flex-grow flex-shrink flex-basis
    justify-content align-items align-self justify-self
    gap row-gap column-gap grid-template-columns grid-template-rows grid-template-areas
    grid-column grid-row grid-area
    list-style list-style-type object-fit object-position hyphens widows orphans
    break-before break-after break-inside page-break-before page-break-after page-break-inside
    content counter-reset counter-increment size src
  ))

  @inheritable ~w(color font-family font-size font-weight font-style text-align text-overflow line-height white-space text-indent)

  @non_visual_web_properties ~w(cursor box-sizing table-layout float clear z-index outline transform)

  @page_margin_boxes %{
    "@top-left" => :top_left,
    "@top-center" => :top_center,
    "@top-right" => :top_right,
    "@bottom-left" => :bottom_left,
    "@bottom-center" => :bottom_center,
    "@bottom-right" => :bottom_right
  }

  @page_variants %{
    ":first" => :first,
    ":left" => :left,
    ":right" => :right
  }

  @background_size_values %{
    "cover" => :cover,
    "contain" => :contain,
    "auto" => :auto
  }

  @background_position_values %{
    "center" => :center,
    "center center" => :center,
    "top" => :top,
    "bottom" => :bottom,
    "left" => :left,
    "right" => :right,
    "top left" => :top_left,
    "left top" => :top_left,
    "top center" => :top_center,
    "center top" => :top_center,
    "top right" => :top_right,
    "right top" => :top_right,
    "center left" => :center_left,
    "left center" => :center_left,
    "center right" => :center_right,
    "right center" => :center_right,
    "bottom left" => :bottom_left,
    "left bottom" => :bottom_left,
    "bottom center" => :bottom_center,
    "center bottom" => :bottom_center,
    "bottom right" => :bottom_right,
    "right bottom" => :bottom_right
  }

  @text_overflow_values %{
    "ellipsis" => :ellipsis,
    "clip" => :clip
  }

  @interactive_pseudos MapSet.new(~w(hover focus active visited focus-within focus-visible))

  @allowed_counters %{
    "page" => :page,
    "pages" => :pages
  }

  @named_colors %{
    "black" => {0, 0, 0},
    "white" => {255, 255, 255},
    "red" => {220, 38, 38},
    "green" => {22, 163, 74},
    "blue" => {37, 99, 235},
    "gray" => {107, 114, 128},
    "grey" => {107, 114, 128},
    "silver" => {192, 192, 192},
    "navy" => {15, 23, 42},
    "teal" => {15, 118, 110},
    "orange" => {234, 88, 12},
    "yellow" => {234, 179, 8},
    "purple" => {147, 51, 234},
    "pink" => {219, 39, 119},
    "cyan" => {6, 182, 212},
    "aqua" => {0, 255, 255},
    "lime" => {132, 204, 22},
    "maroon" => {128, 0, 0},
    "olive" => {128, 128, 0},
    "indigo" => {79, 70, 229},
    "coral" => {255, 127, 80},
    "crimson" => {220, 20, 60},
    "gold" => {255, 215, 0},
    "salmon" => {250, 128, 114},
    "slategray" => {100, 116, 139},
    "lightgray" => {211, 211, 211},
    "darkgray" => {169, 169, 169},
    "whitesmoke" => {245, 245, 245},
    "ivory" => {255, 255, 240},
    "beige" => {245, 245, 220}
  }

  @page_sizes %{
    "a3" => :a3,
    "a4" => :a4,
    "a5" => :a5,
    "letter" => :letter,
    "legal" => :legal
  }

  @justify_values %{
    "flex-start" => :start,
    "start" => :start,
    "center" => :center,
    "flex-end" => :end,
    "end" => :end,
    "space-between" => :space_between,
    "space-around" => :space_around,
    "space-evenly" => :space_evenly
  }

  @align_items_values %{
    "flex-start" => :top,
    "start" => :top,
    "center" => :middle,
    "flex-end" => :bottom,
    "end" => :bottom,
    "stretch" => :stretch
  }

  @align_self_values %{
    "flex-start" => :top,
    "start" => :top,
    "top" => :top,
    "center" => :center,
    "flex-end" => :bottom,
    "end" => :bottom,
    "bottom" => :bottom,
    "stretch" => :stretch
  }

  @white_space_values %{
    "nowrap" => :nowrap,
    "pre" => :pre,
    "pre-wrap" => :pre_wrap,
    "normal" => :normal
  }

  @overflow_values %{
    "hidden" => :hidden
  }

  @text_align_values %{
    "left" => :left,
    "center" => :center,
    "right" => :right,
    "justify" => :justify
  }

  @valign_values %{
    "top" => :top,
    "middle" => :middle,
    "bottom" => :bottom
  }

  @font_weight_values %{
    "bold" => :bold,
    "600" => :bold,
    "700" => :bold,
    "800" => :bold,
    "900" => :bold
  }

  @font_style_values %{
    "italic" => :italic,
    "oblique" => :italic
  }

  @border_style_values %{
    "solid" => :solid,
    "dashed" => :dashed,
    "dotted" => :dotted,
    "none" => :none
  }

  @css_cache_table :paper_forge_css_cache
  @css_cache_max_entries 256

  @doc false
  @spec non_visual_web_properties() :: [binary()]
  def non_visual_web_properties, do: @non_visual_web_properties

  @spec parse(binary(), keyword()) :: {:ok, list()} | {:error, term()}
  def parse(source, options \\ []) when is_binary(source) do
    strict? = Keyword.get(options, :strict, true)

    source
    |> String.replace(~r{/\*.*?\*/}s, "")
    |> parse_stylesheet_blocks(strict?)
  end

  @doc false
  @spec parse_and_index_cached(binary(), keyword()) ::
          {:ok, map(), keyword()} | {:error, term()}
  def parse_and_index_cached(css, options \\ []) when is_binary(css) do
    strict? = Keyword.get(options, :strict, true)
    px_ratio = extract_px_ratio(options)
    table = ensure_css_cache_table()
    key = {:erlang.phash2({css, strict?, px_ratio}), byte_size(css)}
    css_hash = :crypto.hash(:sha256, css)

    case lookup_css_cache(table, key, css_hash, strict?, px_ratio) do
      {:hit, indexed, page_opts} ->
        {:ok, indexed, page_opts}

      :miss ->
        parse_and_cache(table, key, css_hash, css, strict?, px_ratio, options)
    end
  end

  defp lookup_css_cache(table, key, css_hash, strict?, px_ratio) do
    case :ets.lookup(table, key) do
      [{^key, ^css_hash, ^strict?, ^px_ratio, indexed, page_opts}] -> {:hit, indexed, page_opts}
      _ -> :miss
    end
  rescue
    ArgumentError -> :miss
  end

  defp parse_and_cache(table, key, css_hash, css, strict?, px_ratio, options) do
    case parse(css, options) do
      {:ok, rules} ->
        indexed = index_rules(rules)
        page_opts = page_options(rules, css_px_ratio: px_ratio)
        maybe_insert_css_cache(table, {key, css_hash, strict?, px_ratio, indexed, page_opts})
        {:ok, indexed, page_opts}

      error ->
        error
    end
  end

  defp maybe_insert_css_cache(table, entry) do
    if :ets.info(table, :size) >= @css_cache_max_entries do
      :ets.delete_all_objects(table)
    end

    :ets.insert(table, entry)
    :ok
  rescue
    ArgumentError -> :ok
  end

  defp ensure_css_cache_table do
    case :ets.whereis(@css_cache_table) do
      :undefined -> create_css_cache_table()
      _ref -> @css_cache_table
    end
  end

  defp create_css_cache_table do
    :ets.new(@css_cache_table, [
      :named_table,
      :public,
      :set,
      {:read_concurrency, true}
    ])
  rescue
    ArgumentError -> @css_cache_table
  end

  @spec declarations(binary(), boolean()) :: {:ok, map()} | {:error, term()}
  def declarations(source, strict? \\ true) when is_binary(source) do
    case parse_declarations_layered(source, strict?) do
      {:ok, {normal, important}} -> {:ok, Map.merge(normal, important)}
      error -> error
    end
  end

  @doc "Extracts custom properties (`--*`) defined on `:root` rules."
  @spec root_variables(list()) :: map()
  def root_variables(rules) do
    Enum.reduce(rules, %{}, &merge_root_rule/2)
  end

  defp merge_root_rule(%{kind: :rule, raw: ":root", normal: normal, important: important}, acc) do
    acc
    |> Map.merge(custom_properties(normal))
    |> Map.merge(custom_properties(important))
  end

  defp merge_root_rule({selector, decls}, acc) when is_binary(selector) do
    if String.trim(selector) == ":root",
      do: Map.merge(acc, custom_properties(decls)),
      else: acc
  end

  defp merge_root_rule(_rule, acc), do: acc

  @doc """
  Extracts `PaperForge` page options (`:size`, `:orientation`, `:margins`,
  optional `:page_margins_boxes`, optional `:page_variants`, and optional
  `:font_faces`) from `@page` and `@font-face` rules.
  """
  @spec page_options(list(), keyword()) :: keyword()
  def page_options(rules, options \\ []) do
    px_ratio = extract_px_ratio(options)
    vars = root_variables(rules)

    {page_decls, margin_boxes, page_variants, font_faces} =
      Enum.reduce(rules, {%{}, %{}, %{}, []}, &collect_page_rule(&1, &2, vars))

    page_styles = resolve_style_vars(page_decls, vars)
    built_variants = build_page_variants(page_variants, vars, px_ratio)

    []
    |> put_page_size(page_styles["size"], px_ratio)
    |> put_page_margins(page_styles, px_ratio)
    |> put_page_margin_boxes(margin_boxes)
    |> put_page_variants(built_variants)
    |> put_font_faces(Enum.reverse(font_faces))
  end

  @doc false
  @spec index_rules(list()) :: map()
  def index_rules(rules) when is_list(rules) do
    initial = %{
      root_vars: %{},
      has_non_root_vars?: false,
      needs_context?: false,
      has_counters?: false,
      by_id: %{},
      by_class: %{},
      by_tag: %{},
      universal: [],
      before_rules: [],
      after_rules: [],
      by_raw: %{}
    }

    acc =
      rules
      |> Enum.with_index()
      |> Enum.reduce(initial, &index_single_rule/2)

    has_root_vars? = map_size(acc.root_vars) > 0
    preresolve? = has_root_vars? and not acc.has_non_root_vars?

    %{
      __css_index__: true,
      root_vars: acc.root_vars,
      has_vars?: acc.has_non_root_vars? or has_root_vars?,
      has_non_root_vars?: acc.has_non_root_vars?,
      needs_context?: acc.needs_context?,
      has_counters?: acc.has_counters?,
      preresolved?: preresolve?,
      by_id: finalize_bucket_map(acc.by_id, preresolve?, acc.root_vars),
      by_class: finalize_bucket_map(acc.by_class, preresolve?, acc.root_vars),
      by_tag: finalize_bucket_map(acc.by_tag, preresolve?, acc.root_vars),
      universal: finalize_bucket_list(acc.universal, preresolve?, acc.root_vars),
      before_rules: finalize_bucket_list(acc.before_rules, preresolve?, acc.root_vars),
      after_rules: finalize_bucket_list(acc.after_rules, preresolve?, acc.root_vars),
      by_raw: acc.by_raw
    }
  end

  defp index_single_rule(
         {%{kind: :rule, raw: ":root", normal: normal, important: important}, _idx},
         acc
       ) do
    root_vars =
      acc.root_vars
      |> merge_custom_props(normal)
      |> merge_custom_props(important)

    %{acc | root_vars: root_vars}
  end

  defp index_single_rule(
         {%{kind: :rule, raw: raw, ast: {:selector, subject, chain, pseudo}} = rule, idx},
         acc
       ) do
    has_non_root_vars? =
      acc.has_non_root_vars? or has_custom_properties?(rule.normal) or
        has_custom_properties?(rule.important)

    needs_context? =
      acc.needs_context? or chain != [] or compound_needs_context?(subject)

    has_counters? = acc.has_counters? or rule_has_counters?(rule.normal, rule.important)

    merged_raw = fast_merge(rule.normal, rule.important)
    by_raw = Map.update(acc.by_raw, raw, merged_raw, &fast_merge(&1, merged_raw))

    acc = %{
      acc
      | has_non_root_vars?: has_non_root_vars?,
        needs_context?: needs_context?,
        has_counters?: has_counters?,
        by_raw: by_raw
    }

    compact = {:rule, rule.ast, rule.specificity, rule.normal, rule.important, idx}

    case pseudo do
      :before -> %{acc | before_rules: [compact | acc.before_rules]}
      :after -> %{acc | after_rules: [compact | acc.after_rules]}
      nil -> bucket_selector_rule(acc, subject, compact)
    end
  end

  defp index_single_rule({{selector, decls}, idx}, acc) when is_binary(selector) do
    trimmed = String.trim(selector)

    if trimmed == ":root" do
      %{acc | root_vars: merge_custom_props(acc.root_vars, decls)}
    else
      index_legacy_selector(trimmed, decls, idx, acc)
    end
  end

  defp index_single_rule(_entry, acc), do: acc

  defp index_legacy_selector(trimmed, decls, idx, acc) do
    case parse_selector(trimmed) do
      {:selector, subject, chain, nil} = ast ->
        has_non_root_vars? = acc.has_non_root_vars? or has_custom_properties?(decls)

        needs_context? =
          acc.needs_context? or chain != [] or compound_needs_context?(subject)

        has_counters? = acc.has_counters? or has_counter_props?(decls)
        by_raw = Map.update(acc.by_raw, trimmed, decls, &fast_merge(&1, decls))
        compact = {:rule, ast, selector_specificity(ast), decls, %{}, idx}

        bucket_selector_rule(
          %{
            acc
            | has_non_root_vars?: has_non_root_vars?,
              needs_context?: needs_context?,
              has_counters?: has_counters?,
              by_raw: by_raw
          },
          subject,
          compact
        )

      _ ->
        acc
    end
  end

  defp rule_has_counters?(normal, important),
    do: has_counter_props?(normal) or has_counter_props?(important)

  defp has_counter_props?(decls) when map_size(decls) == 0, do: false

  defp has_counter_props?(decls),
    do: Map.has_key?(decls, "counter-reset") or Map.has_key?(decls, "counter-increment")

  defp compound_needs_context?(%{pseudos: pseudos}) do
    Enum.any?(pseudos, &pseudo_needs_context?/1)
  end

  defp pseudo_needs_context?(:first_child), do: true
  defp pseudo_needs_context?(:last_child), do: true
  defp pseudo_needs_context?(:only_child), do: true
  defp pseudo_needs_context?(:first_of_type), do: true
  defp pseudo_needs_context?(:last_of_type), do: true
  defp pseudo_needs_context?(:only_of_type), do: true
  defp pseudo_needs_context?(:empty), do: true
  defp pseudo_needs_context?({:nth_child, _, _}), do: true
  defp pseudo_needs_context?({:nth_of_type, _, _}), do: true
  defp pseudo_needs_context?({:nth_last_child, _, _}), do: true
  defp pseudo_needs_context?({:not, inner}), do: compound_needs_context?(inner)
  defp pseudo_needs_context?(_), do: false

  defp bucket_selector_rule(acc, %{ids: [id | _]}, entry) do
    %{acc | by_id: Map.update(acc.by_id, id, [entry], &[entry | &1])}
  end

  defp bucket_selector_rule(acc, %{classes: [cls | _]}, entry) do
    %{acc | by_class: Map.update(acc.by_class, cls, [entry], &[entry | &1])}
  end

  defp bucket_selector_rule(acc, %{tag: tag}, entry) when is_binary(tag) do
    %{acc | by_tag: Map.update(acc.by_tag, tag, [entry], &[entry | &1])}
  end

  defp bucket_selector_rule(acc, _subject, entry) do
    %{acc | universal: [entry | acc.universal]}
  end

  defp finalize_bucket_map(map, _preresolve?, _vars) when map_size(map) == 0, do: map

  defp finalize_bucket_map(map, preresolve?, vars) do
    Map.new(map, fn {k, list} -> {k, finalize_bucket_list(list, preresolve?, vars)} end)
  end

  defp finalize_bucket_list([], _preresolve?, _vars), do: []
  defp finalize_bucket_list(list, false, _vars), do: Enum.reverse(list)

  defp finalize_bucket_list(list, true, vars) do
    list
    |> Enum.reverse()
    |> Enum.map(&attach_preresolved_rule(&1, vars))
  end

  defp attach_preresolved_rule({:rule, ast, spec, normal, important, idx}, vars) do
    res_norm = resolve_style_vars(normal, vars)
    res_imp = resolve_style_vars(important, vars)

    if res_norm === normal and res_imp === important do
      {:rule, ast, spec, normal, important, idx}
    else
      {:resolved_rule, ast, spec, res_norm, res_imp, normal, important, idx}
    end
  end

  defp attach_preresolved_rule(entry, _vars), do: entry

  @spec styles_for(map(), list() | map(), map()) :: map()
  def styles_for(node, rules_or_index, inherited \\ %{})

  def styles_for(node, %{__css_index__: true} = index, inherited) do
    {inline_normal, inline_important} = parse_inline_layered(node)

    if index.preresolved? and not has_custom_properties?(inherited) and
         not has_custom_properties?(inline_normal) and
         not has_custom_properties?(inline_important) do
      styles_for_preresolved(node, index, inherited, inline_normal, inline_important)
    else
      {matched_normal, matched_important} = collect_matched_styles_indexed(node, index, false)

      merge_resolved_styles(
        index.root_vars,
        index.has_vars?,
        inherited,
        matched_normal,
        matched_important,
        inline_normal,
        inline_important
      )
    end
  end

  def styles_for(node, rules, inherited) when is_list(rules) do
    root_vars = root_variables(rules)
    {matched_normal, matched_important} = collect_matched_styles(node, rules, nil)
    {inline_normal, inline_important} = parse_inline_layered(node)

    merge_resolved_styles(
      root_vars,
      true,
      inherited,
      matched_normal,
      matched_important,
      inline_normal,
      inline_important
    )
  end

  defp styles_for_preresolved(node, index, inherited, inline_normal, inline_important) do
    {matched_normal, matched_important} = collect_matched_styles_indexed(node, index, true)
    inherited_props = take_inheritable(inherited)
    res_inline_normal = resolve_inline_if_needed(inline_normal, index.root_vars)
    res_inline_important = resolve_inline_if_needed(inline_important, index.root_vars)

    inherited_props
    |> fast_merge(matched_normal)
    |> fast_merge(res_inline_normal)
    |> fast_merge(matched_important)
    |> fast_merge(res_inline_important)
  end

  defp resolve_inline_if_needed(map, _vars) when map_size(map) == 0, do: map
  defp resolve_inline_if_needed(map, vars), do: resolve_style_vars(map, vars)

  defp merge_resolved_styles(
         root_vars,
         rules_have_vars?,
         inherited,
         matched_normal,
         matched_important,
         inline_normal,
         inline_important
       ) do
    base_vars = fast_merge(root_vars, custom_properties(inherited))
    inherited_props = take_inheritable(inherited)

    merged =
      base_vars
      |> fast_merge(inherited_props)
      |> fast_merge(matched_normal)
      |> fast_merge(inline_normal)
      |> fast_merge(matched_important)
      |> fast_merge(inline_important)

    vars =
      collect_layer_vars(
        base_vars,
        rules_have_vars?,
        matched_normal,
        inline_normal,
        matched_important,
        inline_important
      )

    resolve_style_vars(merged, vars)
  end

  defp collect_layer_vars(
         base_vars,
         true,
         matched_normal,
         inline_normal,
         matched_important,
         inline_important
       ) do
    base_vars
    |> merge_custom_props(matched_normal)
    |> merge_custom_props(inline_normal)
    |> merge_custom_props(matched_important)
    |> merge_custom_props(inline_important)
  end

  defp collect_layer_vars(
         base_vars,
         false,
         _matched_normal,
         inline_normal,
         _matched_important,
         inline_important
       ) do
    base_vars
    |> merge_custom_props(inline_normal)
    |> merge_custom_props(inline_important)
  end

  @doc """
  Resolves styles for a `::before` or `::after` pseudo-element on `node`.

  Returns the resolved styles map (with quotes stripped from `"content"`)
  when at least one matching pseudo-element rule exists, or `nil` otherwise.
  """
  @spec pseudo_styles_for(map(), :before | :after, list() | map(), map()) :: map() | nil
  def pseudo_styles_for(node, pseudo, rules_or_index, inherited \\ %{})

  def pseudo_styles_for(node, pseudo, %{__css_index__: true} = index, inherited)
      when pseudo in [:before, :after] do
    bucket = if pseudo == :before, do: index.before_rules, else: index.after_rules

    if bucket == [] do
      nil
    else
      matching =
        []
        |> collect_matching_bucket(bucket, node, pseudo)
        |> sort_matched_rules()

      finalize_pseudo_styles(matching, index.root_vars, inherited)
    end
  end

  def pseudo_styles_for(node, pseudo, rules, inherited)
      when pseudo in [:before, :after] and is_list(rules) do
    matching = matching_rules(node, rules, pseudo)
    finalize_pseudo_styles(matching, root_variables(rules), inherited)
  end

  defp finalize_pseudo_styles([], _root_vars, _inherited), do: nil

  defp finalize_pseudo_styles(matching, root_vars, inherited) do
    base_vars = fast_merge(root_vars, custom_properties(inherited))
    {matched_normal, matched_important} = merge_matched_layers(matching)
    inherited_props = take_inheritable(inherited)

    merged =
      base_vars
      |> fast_merge(inherited_props)
      |> fast_merge(matched_normal)
      |> fast_merge(matched_important)

    vars =
      base_vars
      |> merge_custom_props(matched_normal)
      |> merge_custom_props(matched_important)

    merged
    |> resolve_style_vars(vars)
    |> normalize_pseudo_content()
  end

  @doc false
  @spec parse_counter_ops(binary() | nil, integer()) :: [{binary(), integer()}]
  def parse_counter_ops(nil, _default_num), do: []

  def parse_counter_ops(value, default_num) when is_binary(value) and is_integer(default_num) do
    trimmed = String.trim(value)

    if trimmed == "" or String.downcase(trimmed) == "none" do
      []
    else
      trimmed
      |> String.split(~r/\s+/, trim: true)
      |> do_parse_counter_ops(default_num, [])
      |> Enum.reverse()
    end
  end

  defp do_parse_counter_ops([], _default_num, acc), do: acc

  defp do_parse_counter_ops([token | rest], default_num, acc) do
    case Integer.parse(token) do
      {_num, ""} ->
        do_parse_counter_ops(rest, default_num, acc)

      _ ->
        consume_counter_pair(token, rest, default_num, acc)
    end
  end

  defp consume_counter_pair(name, [next | rest], default_num, acc) do
    case Integer.parse(next) do
      {num, ""} -> do_parse_counter_ops(rest, default_num, [{name, num} | acc])
      _ -> do_parse_counter_ops([next | rest], default_num, [{name, default_num} | acc])
    end
  end

  defp consume_counter_pair(name, [], default_num, acc) do
    [{name, default_num} | acc]
  end

  @doc false
  @spec contains_counter_expr?(binary()) :: boolean()
  def contains_counter_expr?(value) when is_binary(value) do
    :binary.match(value, "(") != :nomatch and
      :binary.match(String.downcase(value), "counter(") != :nomatch
  end

  @doc false
  @spec resolve_content(binary() | nil, map()) :: binary()
  def resolve_content(value, counters \\ %{})
  def resolve_content(nil, _counters), do: ""
  def resolve_content("", _counters), do: ""

  def resolve_content(value, counters) when is_binary(value) and is_map(counters) do
    trimmed = String.trim(value)

    cond do
      trimmed == "" or String.downcase(trimmed) in ["none", "normal"] ->
        ""

      contains_counter_expr?(trimmed) ->
        trimmed
        |> scan_resolved_content(counters, [])
        |> Enum.reverse()
        |> IO.iodata_to_binary()

      true ->
        strip_quotes(trimmed)
    end
  end

  defp scan_resolved_content("", _counters, acc), do: acc

  defp scan_resolved_content(<<ch, rest::binary>>, counters, acc)
       when ch in [?\s, ?\t, ?\n, ?\r] do
    scan_resolved_content(rest, counters, acc)
  end

  defp scan_resolved_content(<<ch, rest::binary>>, counters, acc) when ch in [?", ?'] do
    {str, remaining} = read_quoted_string(rest, ch, [])
    scan_resolved_content(remaining, counters, [str | acc])
  end

  defp scan_resolved_content(bin, counters, acc) do
    case Regex.run(
           ~r/^counter\(\s*([a-zA-Z0-9_-]+)(?:\s*,\s*([a-zA-Z0-9_-]+))?\s*\)(.*)$/is,
           bin
         ) do
      [_, name, style, rest] ->
        val = Map.get(counters, name, 0)
        formatted = format_counter_value(val, style)
        scan_resolved_content(rest, counters, [formatted | acc])

      _ ->
        skip_to_next_resolved_token(bin, counters, acc)
    end
  end

  defp skip_to_next_resolved_token(bin, counters, acc) do
    case String.split(bin, ~r/\s+/, parts: 2) do
      [_, rest] -> scan_resolved_content(rest, counters, acc)
      _ -> acc
    end
  end

  defp format_counter_value(val, style) when is_binary(style) do
    case String.downcase(String.trim(style)) do
      "upper-roman" -> to_roman(val)
      "lower-roman" -> val |> to_roman() |> String.downcase()
      "upper-alpha" -> to_alpha(val, ?A)
      "upper-latin" -> to_alpha(val, ?A)
      "lower-alpha" -> to_alpha(val, ?a)
      "lower-latin" -> to_alpha(val, ?a)
      _ -> Integer.to_string(val)
    end
  end

  defp format_counter_value(val, _style), do: Integer.to_string(val)

  @roman_numerals [
    {1000, "M"},
    {900, "CM"},
    {500, "D"},
    {400, "CD"},
    {100, "C"},
    {90, "XC"},
    {50, "L"},
    {40, "XL"},
    {10, "X"},
    {9, "IX"},
    {5, "V"},
    {4, "IV"},
    {1, "I"}
  ]

  defp to_roman(n) when is_integer(n) and n >= 1 and n <= 3999 do
    do_to_roman(n, @roman_numerals, []) |> IO.iodata_to_binary()
  end

  defp to_roman(n), do: Integer.to_string(n)

  defp do_to_roman(0, _table, acc), do: Enum.reverse(acc)

  defp do_to_roman(n, [{val, sym} | _rest] = table, acc) when n >= val do
    do_to_roman(n - val, table, [sym | acc])
  end

  defp do_to_roman(n, [_ | rest], acc), do: do_to_roman(n, rest, acc)

  defp to_alpha(n, base) when is_integer(n) and n >= 1 do
    do_to_alpha(n, base, []) |> IO.iodata_to_binary()
  end

  defp to_alpha(n, _base), do: Integer.to_string(n)

  defp do_to_alpha(0, _base, acc), do: acc

  defp do_to_alpha(n, base, acc) do
    rem_val = rem(n - 1, 26)
    do_to_alpha(div(n - 1, 26), base, [<<base + rem_val>> | acc])
  end

  defp fast_merge(a, b) when map_size(a) == 0, do: b
  defp fast_merge(a, b) when map_size(b) == 0, do: a
  defp fast_merge(a, b), do: Map.merge(a, b)

  defp take_inheritable(inherited) when map_size(inherited) == 0, do: %{}
  defp take_inheritable(inherited), do: Map.take(inherited, @inheritable)

  @spec to_options(map(), keyword()) :: keyword()
  def to_options(styles, options \\ [])
  def to_options(styles, _options) when map_size(styles) == 0, do: []

  def to_options(styles, options) do
    px_ratio = extract_px_ratio(options)
    custom_fonts = Keyword.get(options, :custom_fonts, %{})
    bg_value = styles["background-color"] || styles["background"]
    {margin_top, margin_bottom} = parse_vertical_margins(styles, px_ratio)
    font_size = do_parse_length(styles["font-size"], 10.0, px_ratio)

    []
    |> cons_color(:color, styles["color"])
    |> cons_color(:fill_color, bg_value)
    |> maybe_cons(:size, font_size)
    |> maybe_cons(:space_before, margin_top)
    |> maybe_cons(:space_after, margin_bottom)
    |> cons_width(styles["width"], styles["max-width"], px_ratio)
    |> cons_length(:height, styles["height"], px_ratio)
    |> cons_first_length(:padding, styles["padding"], px_ratio)
    |> cons_line_height(styles["line-height"], font_size, px_ratio)
    |> cons_options_border(styles, px_ratio)
    |> cons_font(styles["font-family"], custom_fonts)
    |> cons_fit(styles["object-fit"])
    |> put_object_position(styles["object-position"])
    |> cons_boolean(:hyphenate, styles["hyphens"], "auto")
    |> cons_boolean(
      :keep_together,
      styles["break-inside"] || styles["page-break-inside"],
      "avoid"
    )
    |> cons_integer(:min_lines_at_top, styles["widows"])
    |> cons_integer(:min_lines_at_bottom, styles["orphans"])
    |> cons_enum(:weight, styles["font-weight"], @font_weight_values)
    |> cons_enum(:style, styles["font-style"], @font_style_values)
    |> put_align_valign(styles)
    |> cons_text_decoration(styles["text-decoration"])
    |> cons_enum(:text_overflow, styles["text-overflow"], @text_overflow_values)
    |> cons_length(:word_spacing, styles["word-spacing"], px_ratio)
    |> cons_enum(:white_space, styles["white-space"], @white_space_values)
    |> cons_text_indent(styles["text-indent"], font_size, px_ratio)
    |> cons_grid_col_span(styles["grid-column"])
  end

  @doc false
  @spec inline_options(map(), keyword()) :: keyword()
  def inline_options(styles, options \\ [])
  def inline_options(styles, _options) when map_size(styles) == 0, do: []

  def inline_options(styles, options) do
    px_ratio = extract_px_ratio(options)
    custom_fonts = Keyword.get(options, :custom_fonts, %{})

    []
    |> cons_color(:color, styles["color"])
    |> cons_length(:size, styles["font-size"], px_ratio)
    |> cons_font(styles["font-family"], custom_fonts)
    |> cons_enum(:weight, styles["font-weight"], @font_weight_values)
    |> cons_enum(:style, styles["font-style"], @font_style_values)
    |> cons_text_decoration(styles["text-decoration"])
    |> cons_color(:background_color, styles["background-color"] || styles["background"])
  end

  @doc false
  @spec vertical_margins(map(), keyword()) :: {float() | nil, float() | nil}
  def vertical_margins(styles, options \\ [])
  def vertical_margins(styles, _options) when map_size(styles) == 0, do: {nil, nil}

  def vertical_margins(styles, options),
    do: parse_vertical_margins(styles, extract_px_ratio(options))

  @doc "Converts resolved CSS styles into `PaperForge.Flow.box/2` container options."
  @spec to_box_options(map(), keyword()) :: keyword()
  def to_box_options(styles, options \\ [])
  def to_box_options(styles, _options) when map_size(styles) == 0, do: [space_after: 0]

  def to_box_options(styles, options) do
    px_ratio = extract_px_ratio(options)
    custom_fonts = Keyword.get(options, :custom_fonts, %{})
    {margin_top, margin_bottom} = parse_vertical_margins(styles, px_ratio)
    {gap, row_gap} = parse_gaps(styles, px_ratio)
    font_size = do_parse_length(styles["font-size"], 10.0, px_ratio)

    [space_after: 0]
    |> cons_box_background(styles)
    |> cons_enum(:background_size, styles["background-size"], @background_size_values)
    |> cons_background_position(styles["background-position"])
    |> cons_box_padding(styles, px_ratio)
    |> maybe_cons(:margin_top, margin_top)
    |> maybe_cons(:margin_bottom, margin_bottom)
    |> cons_auto_margin_align(styles)
    |> cons_box_border(styles, px_ratio)
    |> cons_side_borders(styles, px_ratio)
    |> cons_border_radius(styles, px_ratio)
    |> cons_box_shadow(styles["box-shadow"], px_ratio)
    |> cons_opacity(styles["opacity"])
    |> cons_transform_rotate(styles["transform"])
    |> cons_box_width(styles["width"], styles["display"], px_ratio)
    |> cons_length_or_percent(:min_width, styles["min-width"], px_ratio)
    |> cons_length_or_percent(:max_width, styles["max-width"], px_ratio)
    |> cons_position_options(styles, px_ratio)
    |> cons_length(:height, styles["height"], px_ratio)
    |> cons_length(:min_height, styles["min-height"], px_ratio)
    |> cons_length(:max_height, styles["max-height"], px_ratio)
    |> cons_enum(:overflow, styles["overflow"], @overflow_values)
    |> cons_enum(:text_overflow, styles["text-overflow"], @text_overflow_values)
    |> cons_enum(:white_space, styles["white-space"], @white_space_values)
    |> cons_color(:color, styles["color"])
    |> cons_font(styles["font-family"], custom_fonts)
    |> maybe_cons(:size, font_size)
    |> cons_line_height(styles["line-height"], font_size, px_ratio)
    |> cons_boolean(
      :keep_together,
      styles["break-inside"] || styles["page-break-inside"],
      "avoid"
    )
    |> maybe_cons(:gap, gap)
    |> maybe_cons(:row_gap, row_gap)
    |> cons_flex_wrap(styles["flex-wrap"])
    |> cons_enum(:justify, styles["justify-content"], @justify_values)
    |> cons_enum(:valign, styles["align-items"], @align_items_values)
    |> cons_enum(:align_self, styles["align-self"], @align_self_values)
    |> cons_grid_col_span(styles["grid-column"])
    |> cons_grid_row_span(styles["grid-row"])
    |> cons_grid_area(styles["grid-area"])
    |> cons_grid_row_heights(styles["grid-template-rows"], px_ratio)
    |> cons_grid_areas(styles["grid-template-areas"])
  end

  @doc "Parses `grid-template-columns` into `{column_count, column_widths | nil}`."
  @spec parse_grid_columns(binary() | nil, keyword()) :: {pos_integer(), list() | nil}
  def parse_grid_columns(value, options \\ [])
  def parse_grid_columns(nil, _options), do: {2, nil}

  def parse_grid_columns(value, options) when is_binary(value) do
    px_ratio = extract_px_ratio(options)
    expanded = expand_grid_repeat(String.trim(value))
    tokens = tokenize_css_value(expanded)

    case tokens do
      [] -> {2, nil}
      tracks -> build_grid_tracks(tracks, px_ratio)
    end
  end

  @doc "Parses a child's width or flex specification for parent row `column_widths`."
  @spec child_column_width(map(), keyword()) :: term()
  def child_column_width(styles, options \\ []) do
    px_ratio = extract_px_ratio(options)

    cond do
      is_binary(styles["width"]) ->
        parse_column_width_token(styles["width"], px_ratio)

      is_binary(styles["flex-basis"]) ->
        parse_flex_basis_column_width(styles["flex-basis"], styles["flex-grow"], px_ratio)

      is_binary(styles["flex"]) ->
        parse_flex_column_width(styles["flex"], px_ratio)

      true ->
        parse_flex_grow_or_display_width(styles)
    end
  end

  @doc false
  @spec parse_table_col_width(binary() | nil, keyword()) :: {:percent, float()} | float() | nil
  def parse_table_col_width(value, options \\ [])
  def parse_table_col_width(nil, _options), do: nil

  def parse_table_col_width(value, options) when is_binary(value) do
    px_ratio = extract_px_ratio(options)
    down = value |> String.trim() |> String.downcase()

    cond do
      down == "" or down in ["auto", "none"] ->
        nil

      String.ends_with?(down, "%") ->
        parse_percent_track(down)

      true ->
        parse_positive_length(down, px_ratio)
    end
  end

  @doc "Returns `true` when styles contain visual box properties."
  @spec has_box_styling?(map()) :: boolean()
  def has_box_styling?(styles)
      when is_map_key(styles, "background") or is_map_key(styles, "background-color") or
             is_map_key(styles, "background-image") or is_map_key(styles, "border") or
             is_map_key(styles, "border-radius") or is_map_key(styles, "box-shadow") or
             is_map_key(styles, "opacity") or is_map_key(styles, "transform"),
      do: true

  def has_box_styling?(styles)
      when is_map_key(styles, "padding") or is_map_key(styles, "padding-top") or
             is_map_key(styles, "padding-right") or is_map_key(styles, "padding-bottom") or
             is_map_key(styles, "padding-left"),
      do: true

  def has_box_styling?(styles)
      when is_map_key(styles, "border-top") or is_map_key(styles, "border-right") or
             is_map_key(styles, "border-bottom") or is_map_key(styles, "border-left") or
             is_map_key(styles, "border-color") or is_map_key(styles, "border-width"),
      do: true

  def has_box_styling?(styles)
      when is_map_key(styles, "height") or is_map_key(styles, "min-height") or
             is_map_key(styles, "break-inside") or is_map_key(styles, "page-break-inside"),
      do: true

  def has_box_styling?(_styles), do: false

  @doc """
  Parses a CSS color string (`#RGB`, `#RRGGBB`, `rgb()`, `rgba()`, `hsl()`,
  `hsla()`, or named color).
  """
  @spec parse_color(binary() | nil) :: Color.t() | nil
  def parse_color(nil), do: nil

  def parse_color(<<"#", hex::binary-size(6)>>) do
    case Integer.parse(hex, 16) do
      {value, ""} -> Color.rgb255(value >>> 16, value >>> 8 &&& 255, value &&& 255)
      _ -> nil
    end
  end

  def parse_color(<<"#", r, g, b>>) do
    parse_color(<<"#", r, r, g, g, b, b>>)
  end

  def parse_color(value) when is_binary(value) do
    trimmed = value |> String.trim() |> String.downcase()
    parse_color_value(trimmed)
  end

  @doc """
  Parses a CSS length string (`px`, `pt`, `in`, `cm`, `mm`, `em`, `rem`,
  `calc(...)`, or `0`).

  The optional second argument may be a numeric `base_font_size` (default `10.0`)
  or a keyword list with `:base_font_size` and `:css_px_ratio` (default `1.0`;
  pass `0.75` for exact W3C 96 DPI `px -> pt` conversion).
  """
  @spec parse_length(binary() | nil, number() | keyword()) :: float() | nil
  def parse_length(value, opts_or_base \\ 10.0)
  def parse_length(nil, _opts_or_base), do: nil
  def parse_length("0", _opts_or_base), do: 0.0
  def parse_length("0px", _opts_or_base), do: 0.0
  def parse_length("0pt", _opts_or_base), do: 0.0
  def parse_length("auto", _opts_or_base), do: nil
  def parse_length("none", _opts_or_base), do: nil

  def parse_length(value, base_font_size)
      when is_binary(value) and is_number(base_font_size) do
    do_parse_length(value, base_font_size, 1.0)
  end

  def parse_length(value, options) when is_binary(value) and is_list(options) do
    base = Keyword.get(options, :base_font_size, 10.0)
    px_ratio = extract_px_ratio(options)
    do_parse_length(value, base, px_ratio)
  end

  defp do_parse_length(nil, _base, _px_ratio), do: nil
  defp do_parse_length("0", _base, _px_ratio), do: 0.0
  defp do_parse_length("0px", _base, _px_ratio), do: 0.0
  defp do_parse_length("0pt", _base, _px_ratio), do: 0.0
  defp do_parse_length("auto", _base, _px_ratio), do: nil
  defp do_parse_length("none", _base, _px_ratio), do: nil

  defp do_parse_length(value, base_font_size, px_ratio) when is_binary(value) do
    case Float.parse(value) do
      {num, unit} -> scale_length_unit(num, unit, base_font_size, px_ratio, value)
      :error -> parse_length_fallback(value, base_font_size, px_ratio)
    end
  end

  defp scale_length_unit(num, "px", _base, px_ratio, _raw), do: num * px_ratio * 1.0
  defp scale_length_unit(num, "pt", _base, _px_ratio, _raw), do: num * 1.0
  defp scale_length_unit(num, "", _base, _px_ratio, _raw), do: num * 1.0
  defp scale_length_unit(num, "rem", _base, _px_ratio, _raw), do: num * 10.0
  defp scale_length_unit(num, "em", base, _px_ratio, _raw), do: num * base * 1.0
  defp scale_length_unit(num, "in", _base, _px_ratio, _raw), do: num * 72.0
  defp scale_length_unit(num, "cm", _base, _px_ratio, _raw), do: num * 28.3464567
  defp scale_length_unit(num, "mm", _base, _px_ratio, _raw), do: num * 2.83464567
  defp scale_length_unit(num, "vw", _base, _px_ratio, _raw), do: num * 5.9528
  defp scale_length_unit(num, "vh", _base, _px_ratio, _raw), do: num * 8.4189
  defp scale_length_unit(num, "ch", base, _px_ratio, _raw), do: num * 0.55 * base
  defp scale_length_unit(_num, "%", _base, _px_ratio, _raw), do: nil

  defp scale_length_unit(_num, _unit, base, px_ratio, raw),
    do: parse_length_fallback(raw, base, px_ratio)

  defp parse_length_fallback(value, base_font_size, px_ratio) do
    value |> String.trim() |> String.downcase() |> parse_length_value(base_font_size, px_ratio)
  end

  defp extract_px_ratio(options) do
    case Keyword.get(options, :css_px_ratio, 1.0) do
      ratio when is_number(ratio) and ratio > 0 -> ratio * 1.0
      _ -> 1.0
    end
  end

  @doc "Parses a CSS border shorthand such as `1px solid #e2e8f0`."
  @spec parse_border_shorthand(binary() | nil, keyword()) :: map()
  def parse_border_shorthand(value, options \\ [])
  def parse_border_shorthand(nil, _options), do: %{}

  def parse_border_shorthand(value, options) when is_binary(value) do
    px_ratio = extract_px_ratio(options)
    trimmed = String.trim(value)

    if String.downcase(trimmed) == "none" do
      %{width: 0.0, style: :solid, style_raw: "none"}
    else
      trimmed
      |> tokenize_css_value()
      |> Enum.reduce(%{}, &apply_border_token(&1, &2, px_ratio))
    end
  end

  @doc false
  @spec selector_styles(list() | map(), [binary()]) :: map()
  def selector_styles(%{__css_index__: true, by_raw: by_raw, root_vars: vars}, selectors) do
    selectors
    |> Enum.reduce(%{}, fn sel, styles ->
      case Map.fetch(by_raw, sel) do
        {:ok, decls} -> fast_merge(styles, decls)
        :error -> styles
      end
    end)
    |> resolve_style_vars(vars)
  end

  def selector_styles(rules, selectors) when is_list(rules) do
    vars = root_variables(rules)

    rules
    |> Enum.reduce(%{}, fn rule, styles ->
      merge_matching_raw_selector(rule, selectors, styles)
    end)
    |> resolve_style_vars(vars)
  end

  @doc false
  @spec table_options(map(), map(), map(), map(), keyword()) :: keyword()
  def table_options(table, header, cell, stripe, options \\ []) do
    px_ratio = extract_px_ratio(options)

    to_options(table, options)
    |> rename_option(:fill_color, :body_fill_color)
    |> put_color(:stroke_color, table["border-color"])
    |> put_length(:line_width, table["border-width"], px_ratio)
    |> put_border_style(table["border-style"])
    |> put_first_length(:border_spacing, table["border-spacing"], px_ratio)
    |> put_color(:header_fill_color, background_value(header))
    |> put_color(:header_color, header["color"])
    |> put_color(:body_fill_color, background_value(cell))
    |> put_color(:stripe_fill_color, background_value(stripe))
    |> put_first_length(:padding, first_style([cell, header, table], "padding"), px_ratio)
    |> put_line_height(
      first_style([cell, header, table], "line-height"),
      do_parse_length(first_style([cell, table], "font-size"), 10.0, px_ratio),
      px_ratio
    )
    |> put_enum(:cell_align, first_style([cell, header], "text-align"), @text_align_values)
    |> put_enum(:cell_valign, first_style([cell, header], "vertical-align"), @valign_values)
  end

  defp background_value(styles), do: styles["background-color"] || styles["background"]

  defp first_style(style_maps, key) do
    Enum.find_value(style_maps, &Map.get(&1, key))
  end

  defp merge_matching_raw_selector(
         %{kind: :rule, raw: raw, normal: normal, important: important},
         selectors,
         styles
       ) do
    if raw in selectors do
      styles |> Map.merge(normal) |> Map.merge(important)
    else
      styles
    end
  end

  defp merge_matching_raw_selector({selector, decls}, selectors, styles)
       when is_binary(selector) do
    if String.trim(selector) in selectors, do: Map.merge(styles, decls), else: styles
  end

  defp merge_matching_raw_selector(_rule, _selectors, styles), do: styles

  # -- Stylesheet block parser (supports nested @media and @page blocks) --

  defp parse_stylesheet_blocks(source, strict?) do
    source
    |> extract_top_level_blocks()
    |> Enum.reduce_while({:ok, []}, &process_block(&1, &2, strict?))
  end

  defp extract_top_level_blocks(source) do
    source
    |> scan_blocks([], nil, [])
    |> Enum.reverse()
  end

  defp scan_blocks("", _prelude, _quote, acc), do: acc

  defp scan_blocks(<<?\\, ch::utf8, rest::binary>>, prelude, quote_ch, acc)
       when not is_nil(quote_ch) do
    scan_blocks(rest, [<<ch::utf8>>, "\\" | prelude], quote_ch, acc)
  end

  defp scan_blocks(<<ch::utf8, rest::binary>>, prelude, quote_ch, acc)
       when ch == quote_ch do
    scan_blocks(rest, [<<ch::utf8>> | prelude], nil, acc)
  end

  defp scan_blocks(<<ch::utf8, rest::binary>>, prelude, quote_ch, acc)
       when not is_nil(quote_ch) do
    scan_blocks(rest, [<<ch::utf8>> | prelude], quote_ch, acc)
  end

  defp scan_blocks(<<ch, rest::binary>>, prelude, nil, acc) when ch in [?", ?'] do
    scan_blocks(rest, [<<ch>> | prelude], ch, acc)
  end

  defp scan_blocks(<<?;, rest::binary>>, prelude, nil, acc) do
    trimmed = prelude |> Enum.reverse() |> IO.iodata_to_binary() |> String.trim()

    if String.starts_with?(trimmed, "@") do
      scan_blocks(rest, [], nil, acc)
    else
      scan_blocks(rest, [";" | prelude], nil, acc)
    end
  end

  defp scan_blocks(<<?{, rest::binary>>, prelude, nil, acc) do
    header = prelude |> Enum.reverse() |> IO.iodata_to_binary() |> String.trim()

    case extract_balanced_braces(rest, 1, nil, []) do
      {:ok, body, remaining} ->
        scan_blocks(remaining, [], nil, [{header, body} | acc])

      :error ->
        acc
    end
  end

  defp scan_blocks(<<ch::utf8, rest::binary>>, prelude, nil, acc) do
    scan_blocks(rest, [<<ch::utf8>> | prelude], nil, acc)
  end

  defp extract_balanced_braces("", _depth, _quote, _acc), do: :error

  defp extract_balanced_braces(<<?\\, ch::utf8, rest::binary>>, depth, quote_ch, acc)
       when not is_nil(quote_ch) do
    extract_balanced_braces(rest, depth, quote_ch, [<<ch::utf8>>, "\\" | acc])
  end

  defp extract_balanced_braces(<<ch::utf8, rest::binary>>, depth, quote_ch, acc)
       when ch == quote_ch do
    extract_balanced_braces(rest, depth, nil, [<<ch::utf8>> | acc])
  end

  defp extract_balanced_braces(<<ch::utf8, rest::binary>>, depth, quote_ch, acc)
       when not is_nil(quote_ch) do
    extract_balanced_braces(rest, depth, quote_ch, [<<ch::utf8>> | acc])
  end

  defp extract_balanced_braces(<<ch, rest::binary>>, depth, nil, acc) when ch in [?", ?'] do
    extract_balanced_braces(rest, depth, ch, [<<ch>> | acc])
  end

  defp extract_balanced_braces(<<?}, rest::binary>>, 1, nil, acc) do
    {:ok, acc |> Enum.reverse() |> IO.iodata_to_binary(), rest}
  end

  defp extract_balanced_braces(<<?}, rest::binary>>, depth, nil, acc) do
    extract_balanced_braces(rest, depth - 1, nil, ["}" | acc])
  end

  defp extract_balanced_braces(<<?{, rest::binary>>, depth, nil, acc) do
    extract_balanced_braces(rest, depth + 1, nil, ["{" | acc])
  end

  defp extract_balanced_braces(<<ch::utf8, rest::binary>>, depth, nil, acc) do
    extract_balanced_braces(rest, depth, nil, [<<ch::utf8>> | acc])
  end

  defp process_block({"", _body}, acc, _strict?), do: {:cont, acc}

  defp process_block({prelude, body}, {:ok, rules}, strict?) do
    down = String.downcase(prelude)

    if String.starts_with?(down, "@") do
      process_at_rule_block(down, body, rules, strict?)
    else
      process_style_rule(prelude, body, rules, strict?)
    end
  end

  defp process_at_rule_block(down, body, rules, strict?) do
    cond do
      String.starts_with?(down, "@media") ->
        process_media_block(down, body, rules, strict?)

      page_at_rule?(down) ->
        process_page_block(down, body, rules, strict?)

      down == "@font-face" ->
        process_font_face_block(body, rules, strict?)

      true ->
        {:cont, {:ok, rules}}
    end
  end

  defp page_at_rule?("@page"), do: true
  defp page_at_rule?("@page " <> _), do: true
  defp page_at_rule?("@page:" <> _), do: true
  defp page_at_rule?(_), do: false

  defp process_media_block(down, body, rules, strict?) do
    query = down |> String.trim_leading("@media") |> String.trim()

    if print_media_query?(query) do
      case parse_stylesheet_blocks(body, strict?) do
        {:ok, inner_rules} -> {:cont, {:ok, rules ++ inner_rules}}
        error -> {:halt, error}
      end
    else
      {:cont, {:ok, rules}}
    end
  end

  defp print_media_query?(query) do
    query
    |> String.split(",", trim: true)
    |> Enum.any?(fn part ->
      trimmed = String.trim(part)
      trimmed in ["print", "all", "only print", "only all"]
    end)
  end

  defp process_page_block(down, body, rules, strict?) do
    variant = parse_page_variant(down)
    {direct_str, nested_blocks} = split_page_body(body)

    with {:ok, {normal, important}} <- parse_declarations_layered(direct_str, strict?),
         {:ok, margin_boxes} <- parse_page_margin_boxes(nested_blocks, strict?) do
      page_rule = %{
        kind: :page,
        variant: variant,
        decls: Map.merge(normal, important),
        margin_boxes: margin_boxes
      }

      {:cont, {:ok, rules ++ [page_rule]}}
    else
      error -> {:halt, error}
    end
  end

  defp parse_page_variant(down) do
    suffix = down |> String.trim_leading("@page") |> String.trim()
    Map.get(@page_variants, suffix)
  end

  defp split_page_body(body) do
    {direct_rev, nested_rev} = scan_page_body(body, [], nil, [], [])

    direct =
      direct_rev
      |> Enum.reverse()
      |> IO.iodata_to_binary()
      |> String.trim()

    {direct, Enum.reverse(nested_rev)}
  end

  defp scan_page_body("", buf, _quote, direct, nested) do
    {[buf |> Enum.reverse() |> IO.iodata_to_binary() | direct], nested}
  end

  defp scan_page_body(<<?\\, ch::utf8, rest::binary>>, buf, quote_ch, direct, nested)
       when not is_nil(quote_ch) do
    scan_page_body(rest, [<<ch::utf8>>, "\\" | buf], quote_ch, direct, nested)
  end

  defp scan_page_body(<<ch::utf8, rest::binary>>, buf, quote_ch, direct, nested)
       when ch == quote_ch do
    scan_page_body(rest, [<<ch::utf8>> | buf], nil, direct, nested)
  end

  defp scan_page_body(<<ch::utf8, rest::binary>>, buf, quote_ch, direct, nested)
       when not is_nil(quote_ch) do
    scan_page_body(rest, [<<ch::utf8>> | buf], quote_ch, direct, nested)
  end

  defp scan_page_body(<<ch, rest::binary>>, buf, nil, direct, nested) when ch in [?", ?'] do
    scan_page_body(rest, [<<ch>> | buf], ch, direct, nested)
  end

  defp scan_page_body(<<?;, rest::binary>>, buf, nil, direct, nested) do
    stmt = buf |> Enum.reverse() |> IO.iodata_to_binary()
    scan_page_body(rest, [], nil, [stmt <> ";" | direct], nested)
  end

  defp scan_page_body(<<?{, rest::binary>>, buf, nil, direct, nested) do
    header = buf |> Enum.reverse() |> IO.iodata_to_binary() |> String.trim()

    case extract_balanced_braces(rest, 1, nil, []) do
      {:ok, inner, remaining} ->
        scan_page_body(remaining, [], nil, direct, [{header, inner} | nested])

      :error ->
        {direct, nested}
    end
  end

  defp scan_page_body(<<ch::utf8, rest::binary>>, buf, nil, direct, nested) do
    scan_page_body(rest, [<<ch::utf8>> | buf], nil, direct, nested)
  end

  defp parse_page_margin_boxes(blocks, strict?) do
    Enum.reduce_while(blocks, {:ok, %{}}, fn {header, inner}, {:ok, acc} ->
      case Map.fetch(@page_margin_boxes, String.downcase(header)) do
        {:ok, box_key} ->
          parse_single_margin_box(box_key, inner, acc, strict?)

        :error ->
          {:cont, {:ok, acc}}
      end
    end)
  end

  defp parse_single_margin_box(box_key, inner, acc, strict?) do
    case parse_declarations_layered(inner, strict?) do
      {:ok, {normal, important}} ->
        decls = Map.merge(normal, important)
        {:cont, {:ok, Map.put(acc, box_key, decls)}}

      error ->
        {:halt, error}
    end
  end

  defp process_font_face_block(body, rules, strict?) do
    case parse_declarations_layered(body, strict?) do
      {:ok, {normal, important}} ->
        face = %{kind: :font_face, decls: Map.merge(normal, important)}
        {:cont, {:ok, rules ++ [face]}}

      error ->
        {:halt, error}
    end
  end

  defp process_style_rule(prelude, body, rules, strict?) do
    case parse_declarations_layered(body, strict?) do
      {:ok, {normal, important}} ->
        new_rules = build_selector_rules(prelude, normal, important)
        {:cont, {:ok, rules ++ new_rules}}

      error ->
        {:halt, error}
    end
  end

  defp build_selector_rules(prelude, normal, important) do
    prelude
    |> split_top_level_commas()
    |> Enum.map(fn raw ->
      parsed = parse_selector(raw)

      %{
        kind: :rule,
        raw: raw,
        ast: parsed,
        pseudo: selector_pseudo(parsed),
        specificity: selector_specificity(parsed),
        normal: normal,
        important: important
      }
    end)
  end

  # -- Declaration parsing with !important support --

  defp parse_declarations_layered(source, strict?) do
    source
    |> split_top_level_semicolons()
    |> Enum.reduce_while({:ok, {%{}, %{}}}, &apply_layered_declaration(&1, &2, strict?))
  end

  defp apply_layered_declaration(declaration, {:ok, {normal, important}}, strict?) do
    case parse_declaration(declaration) do
      {:ok, "--" <> _ = name, value, is_important?} ->
        {:cont, {:ok, put_layered(normal, important, name, value, is_important?)}}

      {:ok, name, value, is_important?} ->
        apply_standard_layered(name, value, is_important?, normal, important, strict?)

      error ->
        {:halt, error}
    end
  end

  defp apply_standard_layered(name, value, is_important?, normal, important, strict?) do
    cond do
      MapSet.member?(@properties, name) ->
        {:cont, {:ok, put_layered(normal, important, name, value, is_important?)}}

      strict? ->
        {:halt, {:error, {:unsupported_css_property, name}}}

      true ->
        {:cont, {:ok, {normal, important}}}
    end
  end

  defp put_layered(normal, important, name, value, true),
    do: {normal, Map.put(important, name, value)}

  defp put_layered(normal, important, name, value, false),
    do: {Map.put(normal, name, value), important}

  defp parse_declaration(declaration) do
    case String.split(declaration, ":", parts: 2) do
      [name, value] ->
        trimmed_name = String.trim(name)

        normalized =
          if String.starts_with?(trimmed_name, "--"),
            do: trimmed_name,
            else: String.downcase(trimmed_name)

        {clean_value, is_important?} = split_important(String.trim(value))
        {:ok, normalized, clean_value, is_important?}

      _ ->
        {:error, {:invalid_css_declaration, String.trim(declaration)}}
    end
  end

  defp split_important(value) do
    if :binary.match(value, "!") == :nomatch do
      {value, false}
    else
      case Regex.run(~r/^(.*?)\s*!\s*important$/is, value, capture: :all_but_first) do
        [clean] -> {String.trim(clean), true}
        _ -> {value, false}
      end
    end
  end

  defp parse_inline_layered(%{attrs: %{"style" => inline}})
       when is_binary(inline) and inline != "" do
    case parse_declarations_layered(inline, false) do
      {:ok, layers} -> layers
      _ -> {%{}, %{}}
    end
  end

  defp parse_inline_layered(_node), do: {%{}, %{}}

  defp split_top_level_semicolons(source) do
    source
    |> do_split_semicolons(0, nil, [], [])
    |> Enum.reverse()
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
  end

  defp do_split_semicolons("", _depth, _quote, current, acc),
    do: [current |> Enum.reverse() |> IO.iodata_to_binary() | acc]

  defp do_split_semicolons(<<?\\, ch::utf8, rest::binary>>, depth, quote_ch, current, acc)
       when not is_nil(quote_ch) do
    do_split_semicolons(rest, depth, quote_ch, [<<ch::utf8>>, "\\" | current], acc)
  end

  defp do_split_semicolons(<<ch::utf8, rest::binary>>, depth, quote_ch, current, acc)
       when ch == quote_ch do
    do_split_semicolons(rest, depth, nil, [<<ch::utf8>> | current], acc)
  end

  defp do_split_semicolons(<<ch::utf8, rest::binary>>, depth, quote_ch, current, acc)
       when not is_nil(quote_ch) do
    do_split_semicolons(rest, depth, quote_ch, [<<ch::utf8>> | current], acc)
  end

  defp do_split_semicolons(<<ch, rest::binary>>, depth, nil, current, acc) when ch in [?", ?'] do
    do_split_semicolons(rest, depth, ch, [<<ch>> | current], acc)
  end

  defp do_split_semicolons("(" <> rest, depth, nil, current, acc),
    do: do_split_semicolons(rest, depth + 1, nil, ["(" | current], acc)

  defp do_split_semicolons(")" <> rest, depth, nil, current, acc),
    do: do_split_semicolons(rest, max(depth - 1, 0), nil, [")" | current], acc)

  defp do_split_semicolons(";" <> rest, 0, nil, current, acc) do
    part = current |> Enum.reverse() |> IO.iodata_to_binary()
    do_split_semicolons(rest, 0, nil, [], [part | acc])
  end

  defp do_split_semicolons(<<ch::utf8, rest::binary>>, depth, nil, current, acc),
    do: do_split_semicolons(rest, depth, nil, [<<ch::utf8>> | current], acc)

  # -- Custom properties & var() resolution --

  defp custom_properties(map) when map_size(map) == 0, do: %{}

  defp custom_properties(map) do
    :maps.fold(
      fn
        "--" <> _ = k, v, acc -> Map.put(acc, k, v)
        _k, _v, acc -> acc
      end,
      %{},
      map
    )
  end

  defp merge_custom_props(acc, map) when map_size(map) == 0, do: acc

  defp merge_custom_props(acc, map) do
    :maps.fold(
      fn
        "--" <> _ = k, v, current -> Map.put(current, k, v)
        _k, _v, current -> current
      end,
      acc,
      map
    )
  end

  defp has_custom_properties?(map) when map_size(map) == 0, do: false

  defp has_custom_properties?(map) do
    Enum.any?(map, fn {k, _v} -> String.starts_with?(k, "--") end)
  end

  defp resolve_style_vars(styles, vars) when map_size(vars) == 0, do: styles

  defp resolve_style_vars(styles, vars) do
    :maps.fold(
      fn
        "--" <> _, _v, acc ->
          acc

        k, v, acc ->
          if :binary.match(v, "var(") == :nomatch do
            acc
          else
            Map.put(acc, k, resolve_var_calls(v, vars, 0))
          end
      end,
      styles,
      styles
    )
  end

  defp resolve_var_calls(value, _vars, depth) when depth >= 8, do: value

  defp resolve_var_calls(value, vars, depth) do
    case :binary.match(value, "var(") do
      :nomatch ->
        value

      {idx, 4} ->
        prefix = binary_part(value, 0, idx)
        rest = binary_part(value, idx + 4, byte_size(value) - idx - 4)
        replace_first_var(prefix, rest, vars, depth)
    end
  end

  defp replace_first_var(prefix, rest, vars, depth) do
    case extract_balanced_parens(rest, 1, []) do
      {:ok, inner, after_call} ->
        resolved = resolve_single_var(inner, vars, depth + 1)
        prefix <> resolved <> resolve_var_calls(after_call, vars, depth)

      :error ->
        prefix <> "var(" <> rest
    end
  end

  defp extract_balanced_parens("", _depth, _acc), do: :error

  defp extract_balanced_parens(")" <> rest, 1, acc),
    do: {:ok, acc |> Enum.reverse() |> IO.iodata_to_binary(), rest}

  defp extract_balanced_parens(")" <> rest, depth, acc),
    do: extract_balanced_parens(rest, depth - 1, [")" | acc])

  defp extract_balanced_parens("(" <> rest, depth, acc),
    do: extract_balanced_parens(rest, depth + 1, ["(" | acc])

  defp extract_balanced_parens(<<ch::utf8, rest::binary>>, depth, acc),
    do: extract_balanced_parens(rest, depth, [<<ch::utf8>> | acc])

  defp resolve_single_var(inner, vars, depth) do
    {var_name, fallback} = split_var_args(inner)

    case Map.fetch(vars, var_name) do
      {:ok, raw} -> resolve_var_calls(raw, vars, depth)
      :error when is_binary(fallback) -> resolve_var_calls(fallback, vars, depth)
      :error -> ""
    end
  end

  defp split_var_args(inner) do
    case String.split(inner, ",", parts: 2) do
      [name, fallback] -> {String.trim(name), String.trim(fallback)}
      [name] -> {String.trim(name), nil}
    end
  end

  # -- Pre-parsed Selector AST --

  defp parse_selector(raw) do
    trimmed = String.trim(raw)

    cond do
      trimmed == "" -> :invalid
      trimmed == ":root" -> :root
      String.starts_with?(trimmed, "@") -> :at_rule
      true -> build_selector_ast(tokenize_selector(trimmed))
    end
  end

  defp tokenize_selector(bin) do
    bin
    |> do_tok_sel(0, 0, nil, [], false, [])
    |> Enum.reverse()
  end

  defp do_tok_sel("", _dp, _db, _q, current, _space?, acc) do
    flush_compound_token(current, acc)
  end

  defp do_tok_sel(<<?\\, ch::utf8, rest::binary>>, dp, db, q, current, space?, acc)
       when not is_nil(q) do
    do_tok_sel(rest, dp, db, q, [<<ch::utf8>>, "\\" | current], space?, acc)
  end

  defp do_tok_sel(<<ch::utf8, rest::binary>>, dp, db, q, current, space?, acc) when ch == q do
    do_tok_sel(rest, dp, db, nil, [<<ch::utf8>> | current], space?, acc)
  end

  defp do_tok_sel(<<ch::utf8, rest::binary>>, dp, db, q, current, space?, acc)
       when not is_nil(q) do
    do_tok_sel(rest, dp, db, q, [<<ch::utf8>> | current], space?, acc)
  end

  defp do_tok_sel(<<ch, rest::binary>>, dp, db, nil, current, space?, acc)
       when (dp > 0 or db > 0) and ch in [?", ?'] do
    do_tok_sel(rest, dp, db, ch, [<<ch>> | current], space?, acc)
  end

  defp do_tok_sel(<<?(, rest::binary>>, dp, db, nil, current, space?, acc) do
    acc = maybe_emit_descendant(space?, current, acc)
    do_tok_sel(rest, dp + 1, db, nil, ["(" | current], false, acc)
  end

  defp do_tok_sel(<<?), rest::binary>>, dp, db, nil, current, space?, acc) when dp > 0 do
    do_tok_sel(rest, dp - 1, db, nil, [")" | current], space?, acc)
  end

  defp do_tok_sel(<<?[, rest::binary>>, dp, db, nil, current, space?, acc) do
    acc = maybe_emit_descendant(space?, current, acc)
    do_tok_sel(rest, dp, db + 1, nil, ["[" | current], false, acc)
  end

  defp do_tok_sel(<<?], rest::binary>>, dp, db, nil, current, space?, acc) when db > 0 do
    do_tok_sel(rest, dp, db - 1, nil, ["]" | current], space?, acc)
  end

  defp do_tok_sel(<<ch::utf8, rest::binary>>, dp, db, nil, current, space?, acc)
       when dp > 0 or db > 0 do
    do_tok_sel(rest, dp, db, nil, [<<ch::utf8>> | current], space?, acc)
  end

  defp do_tok_sel(<<ch, rest::binary>>, 0, 0, nil, current, space?, acc)
       when ch in [?\s, ?\t, ?\n, ?\r] do
    case current do
      [] ->
        has_prev? = match?([{:compound, _} | _], acc)
        do_tok_sel(rest, 0, 0, nil, [], space? or has_prev?, acc)

      _ ->
        do_tok_sel(rest, 0, 0, nil, [], true, flush_compound_token(current, acc))
    end
  end

  defp do_tok_sel(<<ch, rest::binary>>, 0, 0, nil, current, _space?, acc)
       when ch in [?>, ?+, ?~] do
    comb =
      case ch do
        ?> -> :child
        ?+ -> :adjacent
        ?~ -> :sibling
      end

    acc = flush_compound_token(current, acc)
    do_tok_sel(rest, 0, 0, nil, [], false, [{:combinator, comb} | acc])
  end

  defp do_tok_sel(<<ch::utf8, rest::binary>>, 0, 0, nil, current, space?, acc) do
    acc = maybe_emit_descendant(space?, current, acc)
    do_tok_sel(rest, 0, 0, nil, [<<ch::utf8>> | current], false, acc)
  end

  defp maybe_emit_descendant(true, [], acc), do: [{:combinator, :descendant} | acc]
  defp maybe_emit_descendant(_space?, _current, acc), do: acc

  defp flush_compound_token([], acc), do: acc

  defp flush_compound_token(current, acc) do
    [{:compound, current |> Enum.reverse() |> IO.iodata_to_binary()} | acc]
  end

  defp build_selector_ast([{:compound, first} | rest]) do
    case parse_compound(first) do
      {:ok, first_compound, first_pseudo} ->
        build_selector_chain(rest, first_compound, first_pseudo, [])

      :error ->
        :invalid
    end
  end

  defp build_selector_ast(_), do: :invalid

  defp build_selector_chain([], subject, pseudo, chain) do
    {:selector, subject, chain, pseudo}
  end

  defp build_selector_chain(
         [{:combinator, comb}, {:compound, next_str} | rest],
         prev_compound,
         nil,
         chain
       ) do
    case parse_compound(next_str) do
      {:ok, next_compound, next_pseudo} ->
        build_selector_chain(rest, next_compound, next_pseudo, [{comb, prev_compound} | chain])

      :error ->
        :invalid
    end
  end

  defp build_selector_chain(_, _, _, _), do: :invalid

  defp parse_compound(str) do
    {tag, rest} = consume_leading_tag(str)

    initial = %{
      tag: tag,
      ids: [],
      classes: [],
      attrs: [],
      pseudos: []
    }

    parse_compound_parts(rest, initial, nil)
  end

  defp consume_leading_tag("*" <> rest), do: {nil, rest}

  defp consume_leading_tag(str) do
    {ident, rest} = take_selector_ident(str, [])

    case ident do
      "" -> {nil, rest}
      name -> {String.downcase(name), rest}
    end
  end

  defp parse_compound_parts("", compound, pseudo_el), do: {:ok, compound, pseudo_el}

  defp parse_compound_parts("." <> rest, compound, pseudo_el) do
    case take_selector_ident(rest, []) do
      {"", _} ->
        :error

      {cls, tail} ->
        parse_compound_parts(tail, %{compound | classes: [cls | compound.classes]}, pseudo_el)
    end
  end

  defp parse_compound_parts("#" <> rest, compound, pseudo_el) do
    case take_selector_ident(rest, []) do
      {"", _} -> :error
      {id, tail} -> parse_compound_parts(tail, %{compound | ids: [id | compound.ids]}, pseudo_el)
    end
  end

  defp parse_compound_parts("[" <> rest, compound, pseudo_el) do
    with {:ok, inner, tail} <- extract_balanced_brackets(rest, nil, []),
         {:ok, attr_matcher} <- parse_attr_selector(inner) do
      parse_compound_parts(tail, %{compound | attrs: [attr_matcher | compound.attrs]}, pseudo_el)
    else
      _ -> :error
    end
  end

  defp parse_compound_parts("::" <> rest, compound, _pseudo_el) do
    {name, tail} = take_selector_ident(rest, [])

    case String.downcase(name) do
      "before" -> parse_compound_parts(tail, compound, :before)
      "after" -> parse_compound_parts(tail, compound, :after)
      _ -> {:ok, %{compound | pseudos: [:never | compound.pseudos]}, nil}
    end
  end

  defp parse_compound_parts(":" <> rest, compound, pseudo_el) do
    {name, after_name} = take_selector_ident(rest, [])
    down = String.downcase(name)

    case after_name do
      "(" <> paren_rest ->
        parse_functional_pseudo(down, paren_rest, compound, pseudo_el)

      tail ->
        parse_simple_pseudo(down, tail, compound, pseudo_el)
    end
  end

  defp parse_compound_parts(_other, _compound, _pseudo_el), do: :error

  defp parse_simple_pseudo("before", tail, compound, _pseudo_el),
    do: parse_compound_parts(tail, compound, :before)

  defp parse_simple_pseudo("after", tail, compound, _pseudo_el),
    do: parse_compound_parts(tail, compound, :after)

  defp parse_simple_pseudo("first-child", tail, compound, pseudo_el),
    do:
      parse_compound_parts(
        tail,
        %{compound | pseudos: [:first_child | compound.pseudos]},
        pseudo_el
      )

  defp parse_simple_pseudo("last-child", tail, compound, pseudo_el),
    do:
      parse_compound_parts(
        tail,
        %{compound | pseudos: [:last_child | compound.pseudos]},
        pseudo_el
      )

  defp parse_simple_pseudo("only-child", tail, compound, pseudo_el),
    do:
      parse_compound_parts(
        tail,
        %{compound | pseudos: [:only_child | compound.pseudos]},
        pseudo_el
      )

  defp parse_simple_pseudo("first-of-type", tail, compound, pseudo_el),
    do:
      parse_compound_parts(
        tail,
        %{compound | pseudos: [:first_of_type | compound.pseudos]},
        pseudo_el
      )

  defp parse_simple_pseudo("last-of-type", tail, compound, pseudo_el),
    do:
      parse_compound_parts(
        tail,
        %{compound | pseudos: [:last_of_type | compound.pseudos]},
        pseudo_el
      )

  defp parse_simple_pseudo("only-of-type", tail, compound, pseudo_el),
    do:
      parse_compound_parts(
        tail,
        %{compound | pseudos: [:only_of_type | compound.pseudos]},
        pseudo_el
      )

  defp parse_simple_pseudo("empty", tail, compound, pseudo_el),
    do: parse_compound_parts(tail, %{compound | pseudos: [:empty | compound.pseudos]}, pseudo_el)

  defp parse_simple_pseudo(name, tail, compound, pseudo_el) do
    _interactive? = MapSet.member?(@interactive_pseudos, name)
    parse_compound_parts(tail, %{compound | pseudos: [:never | compound.pseudos]}, pseudo_el)
  end

  defp parse_functional_pseudo("nth-child", paren_rest, compound, pseudo_el) do
    parse_nth_functional_pseudo(:nth_child, paren_rest, compound, pseudo_el)
  end

  defp parse_functional_pseudo("nth-of-type", paren_rest, compound, pseudo_el) do
    parse_nth_functional_pseudo(:nth_of_type, paren_rest, compound, pseudo_el)
  end

  defp parse_functional_pseudo("nth-last-child", paren_rest, compound, pseudo_el) do
    parse_nth_functional_pseudo(:nth_last_child, paren_rest, compound, pseudo_el)
  end

  defp parse_functional_pseudo("not", paren_rest, compound, pseudo_el) do
    with {:ok, arg, tail} <- extract_balanced_parens(paren_rest, 1, []),
         {:ok, inner, nil} <- parse_compound(String.trim(arg)) do
      parse_compound_parts(
        tail,
        %{compound | pseudos: [{:not, inner} | compound.pseudos]},
        pseudo_el
      )
    else
      _ -> :error
    end
  end

  defp parse_functional_pseudo(_unknown, paren_rest, compound, pseudo_el) do
    case extract_balanced_parens(paren_rest, 1, []) do
      {:ok, _arg, tail} ->
        parse_compound_parts(tail, %{compound | pseudos: [:never | compound.pseudos]}, pseudo_el)

      :error ->
        :error
    end
  end

  defp parse_nth_functional_pseudo(tag, paren_rest, compound, pseudo_el) do
    case extract_balanced_parens(paren_rest, 1, []) do
      {:ok, arg, tail} ->
        matcher = parse_nth_formula(arg, tag)
        parse_compound_parts(tail, %{compound | pseudos: [matcher | compound.pseudos]}, pseudo_el)

      :error ->
        :error
    end
  end

  defp take_selector_ident("", acc), do: {acc |> Enum.reverse() |> IO.iodata_to_binary(), ""}

  defp take_selector_ident(<<ch, _::binary>> = rest, acc)
       when ch in [?., ?#, ?[, ?:, ?(, ?), ?\s, ?\t, ?>, ?+, ?~] do
    {acc |> Enum.reverse() |> IO.iodata_to_binary(), rest}
  end

  defp take_selector_ident(<<ch::utf8, rest::binary>>, acc) do
    take_selector_ident(rest, [<<ch::utf8>> | acc])
  end

  defp extract_balanced_brackets("", _q, _acc), do: :error

  defp extract_balanced_brackets(<<?\\, ch::utf8, rest::binary>>, q, acc) when not is_nil(q),
    do: extract_balanced_brackets(rest, q, [<<ch::utf8>>, "\\" | acc])

  defp extract_balanced_brackets(<<ch::utf8, rest::binary>>, q, acc) when ch == q,
    do: extract_balanced_brackets(rest, nil, [<<ch::utf8>> | acc])

  defp extract_balanced_brackets(<<ch::utf8, rest::binary>>, q, acc) when not is_nil(q),
    do: extract_balanced_brackets(rest, q, [<<ch::utf8>> | acc])

  defp extract_balanced_brackets(<<ch, rest::binary>>, nil, acc) when ch in [?", ?'],
    do: extract_balanced_brackets(rest, ch, [<<ch>> | acc])

  defp extract_balanced_brackets("]" <> rest, nil, acc),
    do: {:ok, acc |> Enum.reverse() |> IO.iodata_to_binary(), rest}

  defp extract_balanced_brackets(<<ch::utf8, rest::binary>>, nil, acc),
    do: extract_balanced_brackets(rest, nil, [<<ch::utf8>> | acc])

  defp parse_attr_selector(inner) do
    trimmed = String.trim(inner)

    case Regex.run(~r/^([a-zA-Z0-9_-]+)\s*(?:(\^=|\$=|\*=|=)\s*(.+))?$/s, trimmed) do
      [_, attr] ->
        {:ok, {:exists, String.downcase(attr)}}

      [_, attr, op, raw_val] ->
        val = strip_quotes(String.trim(raw_val))
        {:ok, {attr_op_tag(op), String.downcase(attr), val}}

      _ ->
        :error
    end
  end

  defp attr_op_tag("="), do: :eq
  defp attr_op_tag("^="), do: :prefix
  defp attr_op_tag("$="), do: :suffix
  defp attr_op_tag("*="), do: :substr

  defp parse_nth_formula(raw, tag) do
    compact = raw |> String.downcase() |> String.replace(~r/\s+/, "")

    cond do
      compact == "odd" -> {tag, 2, 1}
      compact == "even" -> {tag, 2, 0}
      true -> parse_nth_an_plus_b(compact, tag)
    end
  end

  defp parse_nth_an_plus_b(compact, tag) do
    case Integer.parse(compact) do
      {b, ""} ->
        {tag, 0, b}

      _ ->
        case Regex.run(~r/^([+-]?\d*)n([+-]\d+)?$/, compact) do
          [_, a_str] -> {tag, parse_nth_a(a_str), 0}
          [_, a_str, b_str] -> {tag, parse_nth_a(a_str), String.to_integer(b_str)}
          _ -> :never
        end
    end
  end

  defp parse_nth_a(""), do: 1
  defp parse_nth_a("+"), do: 1
  defp parse_nth_a("-"), do: -1
  defp parse_nth_a(str), do: String.to_integer(str)

  defp selector_pseudo({:selector, _subject, _chain, pseudo}), do: pseudo
  defp selector_pseudo(_), do: nil

  defp selector_specificity({:selector, subject, chain, pseudo}) do
    base =
      Enum.reduce(chain, compound_specificity(subject), fn {_comb, comp}, acc ->
        add_spec(acc, compound_specificity(comp))
      end)

    if pseudo in [:before, :after], do: add_spec(base, {0, 0, 1}), else: base
  end

  defp selector_specificity(_), do: {0, 0, 0}

  defp compound_specificity(compound) do
    id_count = length(compound.ids)
    class_count = length(compound.classes) + length(compound.attrs)
    tag_count = if(is_nil(compound.tag), do: 0, else: 1)

    Enum.reduce(compound.pseudos, {id_count, class_count, tag_count}, fn
      {:not, inner}, acc -> add_spec(acc, compound_specificity(inner))
      _pseudo, acc -> add_spec(acc, {0, 1, 0})
    end)
  end

  defp add_spec({a1, b1, c1}, {a2, b2, c2}), do: {a1 + a2, b1 + b2, c1 + c2}

  # -- Selector matching --

  defp collect_matched_styles_indexed(node, index, preresolved?) do
    attrs = Map.get(node, :attrs, %{})
    classes = node_classes(node, attrs)
    tag = Map.get(node, :tag)
    id = Map.get(attrs, "id")

    []
    |> collect_matching_bucket(index.universal, node, nil)
    |> collect_matching_bucket(Map.get(index.by_tag, tag), node, nil)
    |> collect_matching_class_buckets(classes, index.by_class, node)
    |> collect_matching_bucket(if(id, do: Map.get(index.by_id, id)), node, nil)
    |> sort_matched_rules()
    |> merge_matched_layers(preresolved?)
  end

  defp collect_matching_bucket(acc, nil, _node, _pseudo), do: acc
  defp collect_matching_bucket(acc, [], _node, _pseudo), do: acc

  defp collect_matching_bucket(acc, [entry | rest], node, pseudo) do
    next_acc = if compact_rule_matches?(entry, node, pseudo), do: [entry | acc], else: acc
    collect_matching_bucket(next_acc, rest, node, pseudo)
  end

  defp collect_matching_class_buckets(acc, [], _by_class, _node), do: acc

  defp collect_matching_class_buckets(acc, [cls | rest], by_class, node) do
    next_acc = collect_matching_bucket(acc, Map.get(by_class, cls), node, nil)
    collect_matching_class_buckets(next_acc, rest, by_class, node)
  end

  defp sort_matched_rules([]), do: []
  defp sort_matched_rules([_single] = matched), do: matched

  defp sort_matched_rules(matched) do
    Enum.sort_by(matched, &matched_sort_key/1)
  end

  defp matched_sort_key({:rule, _ast, spec, _norm, _imp, idx}), do: {spec, idx}

  defp matched_sort_key({:resolved_rule, _ast, spec, _rn, _ri, _n, _i, idx}),
    do: {spec, idx}

  defp matched_sort_key({rule, idx}), do: {rule_specificity(rule), idx}

  defp collect_matched_styles(node, rules, pseudo) do
    node
    |> matching_rules(rules, pseudo)
    |> merge_matched_layers()
  end

  defp matching_rules(node, rules, target_pseudo) do
    rules
    |> Enum.with_index()
    |> Enum.filter(fn {rule, _idx} -> rule_matches?(rule, node, target_pseudo) end)
    |> sort_matched_rules()
  end

  defp merge_matched_layers(matched, preresolved? \\ false)
  defp merge_matched_layers([], _preresolved?), do: {%{}, %{}}

  defp merge_matched_layers([{:rule, _ast, _spec, normal, important, _idx}], _preresolved?),
    do: {normal, important}

  defp merge_matched_layers(
         [{:resolved_rule, _ast, _spec, res_norm, res_imp, _n, _i, _idx}],
         true
       ),
       do: {res_norm, res_imp}

  defp merge_matched_layers(
         [{:resolved_rule, _ast, _spec, _rn, _ri, normal, important, _idx}],
         false
       ),
       do: {normal, important}

  defp merge_matched_layers(
         [{%{kind: :rule, normal: normal, important: important}, _idx}],
         _preresolved?
       ),
       do: {normal, important}

  defp merge_matched_layers(matched, true) do
    Enum.reduce(matched, {%{}, %{}}, fn entry, {norm_acc, imp_acc} ->
      {normal, important} = extract_matched_layers(entry, true)
      {fast_merge(norm_acc, normal), fast_merge(imp_acc, important)}
    end)
  end

  defp merge_matched_layers(matched, false) do
    Enum.reduce(matched, {%{}, %{}}, fn entry, {norm_acc, imp_acc} ->
      {normal, important} = extract_matched_layers(entry, false)
      {fast_merge(norm_acc, normal), fast_merge(imp_acc, important)}
    end)
  end

  defp extract_matched_layers({:rule, _ast, _spec, normal, important, _idx}, _preresolved?),
    do: {normal, important}

  defp extract_matched_layers(
         {:resolved_rule, _ast, _spec, res_norm, res_imp, _n, _i, _idx},
         true
       ),
       do: {res_norm, res_imp}

  defp extract_matched_layers(
         {:resolved_rule, _ast, _spec, _rn, _ri, normal, important, _idx},
         false
       ),
       do: {normal, important}

  defp extract_matched_layers(
         {%{kind: :rule, normal: normal, important: important}, _idx},
         _preresolved?
       ),
       do: {normal, important}

  defp extract_matched_layers({{_selector, decls}, _idx}, _preresolved?), do: {decls, %{}}

  defp compact_rule_matches?(
         {:rule, {:selector, subject, chain, pseudo}, _spec, _n, _i, _idx},
         node,
         target_pseudo
       ) do
    pseudo == target_pseudo and matches_compound?(node, subject) and matches_chain?(node, chain)
  end

  defp compact_rule_matches?(
         {:resolved_rule, {:selector, subject, chain, pseudo}, _spec, _rn, _ri, _n, _i, _idx},
         node,
         target_pseudo
       ) do
    pseudo == target_pseudo and matches_compound?(node, subject) and matches_chain?(node, chain)
  end

  defp compact_rule_matches?({rule, _idx}, node, target_pseudo) do
    rule_matches?(rule, node, target_pseudo)
  end

  defp rule_specificity(%{kind: :rule, specificity: spec}), do: spec

  defp rule_specificity({selector, _decls}) when is_binary(selector) do
    selector |> parse_selector() |> selector_specificity()
  end

  defp rule_specificity(_), do: {0, 0, 0}

  defp rule_matches?(
         %{kind: :rule, ast: {:selector, subject, chain, pseudo}},
         node,
         target_pseudo
       ) do
    pseudo == target_pseudo and
      matches_compound?(node, subject) and
      matches_chain?(node, chain)
  end

  defp rule_matches?({selector, _decls}, node, nil) when is_binary(selector) do
    case parse_selector(selector) do
      {:selector, subject, chain, nil} ->
        matches_compound?(node, subject) and matches_chain?(node, chain)

      _ ->
        false
    end
  end

  defp rule_matches?(_rule, _node, _target_pseudo), do: false

  defp matches_compound?(node, compound) do
    attrs = Map.get(node, :attrs, %{})

    tag_matches?(node, compound.tag) and
      ids_match?(attrs, compound.ids) and
      classes_match?(node, attrs, compound.classes) and
      attrs_match?(attrs, compound.attrs) and
      pseudos_match?(node, compound.pseudos)
  end

  defp tag_matches?(_node, nil), do: true
  defp tag_matches?(node, tag), do: Map.get(node, :tag) == tag

  defp ids_match?(_attrs, []), do: true

  defp ids_match?(attrs, ids) do
    node_id = Map.get(attrs, "id")
    Enum.all?(ids, &(&1 == node_id))
  end

  defp classes_match?(_node, _attrs, []), do: true

  defp classes_match?(node, attrs, classes) do
    node_classes = node_classes(node, attrs)
    Enum.all?(classes, &(&1 in node_classes))
  end

  defp node_classes(%{classes: classes}, _attrs) when is_list(classes), do: classes
  defp node_classes(_node, attrs), do: parse_classes(Map.get(attrs, "class"))

  defp parse_classes(nil), do: []
  defp parse_classes(""), do: []

  defp parse_classes(str) when is_binary(str) do
    parts = split_ascii_whitespace(str)

    case parts do
      [] -> []
      [single] -> [single]
      many -> Enum.uniq(many)
    end
  end

  defp split_ascii_whitespace(str) do
    if :binary.match(str, "\t") == :nomatch and :binary.match(str, "\n") == :nomatch and
         :binary.match(str, "\r") == :nomatch do
      :binary.split(str, " ", [:global, :trim_all])
    else
      :binary.split(str, [" ", "\t", "\n", "\r"], [:global, :trim_all])
    end
  end

  defp attrs_match?(_attrs, []), do: true

  defp attrs_match?(attrs, matchers) do
    Enum.all?(matchers, &match_attr?(attrs, &1))
  end

  defp match_attr?(attrs, {:exists, key}), do: Map.has_key?(attrs, key)
  defp match_attr?(attrs, {:eq, key, val}), do: Map.get(attrs, key) == val

  defp match_attr?(attrs, {:prefix, key, val}) do
    case Map.get(attrs, key) do
      v when is_binary(v) and val != "" -> String.starts_with?(v, val)
      _ -> false
    end
  end

  defp match_attr?(attrs, {:suffix, key, val}) do
    case Map.get(attrs, key) do
      v when is_binary(v) and val != "" -> String.ends_with?(v, val)
      _ -> false
    end
  end

  defp match_attr?(attrs, {:substr, key, val}) do
    case Map.get(attrs, key) do
      v when is_binary(v) and val != "" -> String.contains?(v, val)
      _ -> false
    end
  end

  defp pseudos_match?(_node, []), do: true

  defp pseudos_match?(node, pseudos) do
    Enum.all?(pseudos, &match_pseudo?(node, &1))
  end

  defp match_pseudo?(_node, :never), do: false
  defp match_pseudo?(node, :first_child), do: Map.get(node, :index) == 1

  defp match_pseudo?(node, :last_child) do
    idx = Map.get(node, :index)
    is_integer(idx) and idx == Map.get(node, :sibling_count)
  end

  defp match_pseudo?(node, :only_child) do
    Map.get(node, :index) == 1 and Map.get(node, :sibling_count) == 1
  end

  defp match_pseudo?(node, :first_of_type), do: Map.get(node, :type_index) == 1

  defp match_pseudo?(node, :last_of_type) do
    idx = Map.get(node, :type_index)
    is_integer(idx) and idx == Map.get(node, :type_count)
  end

  defp match_pseudo?(node, :only_of_type) do
    Map.get(node, :type_index) == 1 and Map.get(node, :type_count) == 1
  end

  defp match_pseudo?(node, {:nth_child, a, b}) do
    matches_nth?(Map.get(node, :index), a, b)
  end

  defp match_pseudo?(node, {:nth_of_type, a, b}) do
    matches_nth?(Map.get(node, :type_index), a, b)
  end

  defp match_pseudo?(node, {:nth_last_child, a, b}) do
    idx = Map.get(node, :index)
    count = Map.get(node, :sibling_count)

    if is_integer(idx) and is_integer(count) and idx >= 1 and count >= idx do
      matches_nth?(count - idx + 1, a, b)
    else
      false
    end
  end

  defp match_pseudo?(node, :empty) do
    node
    |> Map.get(:children, [])
    |> Enum.all?(fn child ->
      Map.get(child, :tag) == "#text" and (Map.get(child, :text) || "") == ""
    end)
  end

  defp match_pseudo?(node, {:not, inner}), do: not matches_compound?(node, inner)

  defp matches_nth?(idx, _a, _b) when not is_integer(idx) or idx < 1, do: false
  defp matches_nth?(idx, 0, b), do: idx == b

  defp matches_nth?(idx, a, b) do
    diff = idx - b
    rem(diff, a) == 0 and div(diff, a) >= 0
  end

  defp matches_chain?(_node, []), do: true

  defp matches_chain?(node, [{:child, compound} | rest]) do
    case Map.get(node, :ancestors, []) do
      [parent | older] ->
        parent_ctx = maybe_attach_ancestors(parent, older)
        matches_compound?(parent_ctx, compound) and matches_chain?(parent_ctx, rest)

      _ ->
        false
    end
  end

  defp matches_chain?(node, [{:descendant, compound} | rest]) do
    match_any_ancestor(Map.get(node, :ancestors, []), compound, rest)
  end

  defp matches_chain?(node, [{:adjacent, compound} | rest]) do
    case Map.get(node, :prev_siblings, []) do
      [prev | earlier] ->
        prev_ctx =
          prev
          |> maybe_attach_prev_siblings(earlier)
          |> maybe_attach_ancestors(Map.get(node, :ancestors, []))

        matches_compound?(prev_ctx, compound) and matches_chain?(prev_ctx, rest)

      _ ->
        false
    end
  end

  defp matches_chain?(node, [{:sibling, compound} | rest]) do
    ancestors = Map.get(node, :ancestors, [])
    match_any_prev_sibling(Map.get(node, :prev_siblings, []), ancestors, compound, rest)
  end

  defp match_any_ancestor([], _compound, _rest), do: false

  defp match_any_ancestor([anc | older], compound, rest) do
    anc_ctx = maybe_attach_ancestors(anc, older)

    if matches_compound?(anc_ctx, compound) and matches_chain?(anc_ctx, rest) do
      true
    else
      match_any_ancestor(older, compound, rest)
    end
  end

  defp match_any_prev_sibling([], _ancestors, _compound, _rest), do: false

  defp match_any_prev_sibling([prev | earlier], ancestors, compound, rest) do
    prev_ctx =
      prev
      |> maybe_attach_prev_siblings(earlier)
      |> maybe_attach_ancestors(ancestors)

    if matches_compound?(prev_ctx, compound) and matches_chain?(prev_ctx, rest) do
      true
    else
      match_any_prev_sibling(earlier, ancestors, compound, rest)
    end
  end

  defp maybe_attach_ancestors(node, ancestors) do
    if Map.has_key?(node, :ancestors), do: node, else: Map.put(node, :ancestors, ancestors)
  end

  defp maybe_attach_prev_siblings(node, prevs) do
    if Map.has_key?(node, :prev_siblings), do: node, else: Map.put(node, :prev_siblings, prevs)
  end

  defp normalize_pseudo_content(styles) do
    case Map.fetch(styles, "content") do
      {:ok, raw} ->
        trimmed = String.trim(raw)

        normalized =
          cond do
            String.downcase(trimmed) in ["none", "normal"] -> ""
            contains_counter_expr?(trimmed) -> trimmed
            true -> strip_quotes(trimmed)
          end

        Map.put(styles, "content", normalized)

      :error ->
        styles
    end
  end

  # -- @page, margin boxes & @font-face extraction --

  defp collect_page_rule(
         %{kind: :page, variant: variant, decls: decls, margin_boxes: boxes},
         {page_acc, box_acc, variants_acc, face_acc},
         vars
       )
       when variant in [:first, :left, :right] do
    {prev_decls, prev_boxes} = Map.get(variants_acc, variant, {%{}, %{}})
    merged_boxes = merge_page_margin_boxes(prev_boxes, boxes, vars)
    next_variants = Map.put(variants_acc, variant, {Map.merge(prev_decls, decls), merged_boxes})
    {page_acc, box_acc, next_variants, face_acc}
  end

  defp collect_page_rule(
         %{kind: :page, decls: decls, margin_boxes: boxes},
         {page_acc, box_acc, variants_acc, face_acc},
         vars
       ) do
    merged_boxes = merge_page_margin_boxes(box_acc, boxes, vars)
    {Map.merge(page_acc, decls), merged_boxes, variants_acc, face_acc}
  end

  defp collect_page_rule(
         %{kind: :font_face, decls: decls},
         {page_acc, box_acc, variants_acc, face_acc},
         vars
       ) do
    resolved = resolve_style_vars(decls, vars)
    face = build_font_face(resolved)
    {page_acc, box_acc, variants_acc, [face | face_acc]}
  end

  defp collect_page_rule({selector, decls}, {page_acc, box_acc, variants_acc, face_acc}, _vars)
       when is_binary(selector) do
    if String.trim(selector) == "@page",
      do: {Map.merge(page_acc, decls), box_acc, variants_acc, face_acc},
      else: {page_acc, box_acc, variants_acc, face_acc}
  end

  defp collect_page_rule(_rule, acc, _vars), do: acc

  defp merge_page_margin_boxes(box_acc, boxes, vars) do
    Enum.reduce(boxes, box_acc, fn {box_key, box_decls}, acc ->
      resolved = resolve_style_vars(box_decls, vars)
      entry = %{content: parse_page_content(resolved["content"]), styles: resolved}
      Map.put(acc, box_key, entry)
    end)
  end

  defp build_page_variants(variants_acc, _vars, _px_ratio) when map_size(variants_acc) == 0,
    do: %{}

  defp build_page_variants(variants_acc, vars, px_ratio) do
    Map.new(variants_acc, fn {variant, {decls, boxes}} ->
      resolved = resolve_style_vars(decls, vars)

      variant_map =
        []
        |> put_page_size(resolved["size"], px_ratio)
        |> put_page_margins(resolved, px_ratio)
        |> put_page_margin_boxes(boxes)
        |> Map.new()

      {variant, variant_map}
    end)
  end

  defp build_font_face(decls) do
    %{}
    |> maybe_put_map(:family, strip_quotes_or_nil(decls["font-family"]))
    |> maybe_put_map(:src, extract_font_src(decls["src"]))
    |> maybe_put_map(:weight, decls["font-weight"])
    |> maybe_put_map(:style, decls["font-style"])
  end

  defp extract_font_src(nil), do: nil

  defp extract_font_src(value) do
    case Regex.run(~r/url\(\s*([^)]+)\s*\)/i, value, capture: :all_but_first) do
      [raw_url] -> strip_quotes(String.trim(raw_url))
      _ -> strip_quotes(String.trim(value))
    end
  end

  defp parse_page_content(nil), do: nil

  defp parse_page_content(value) do
    trimmed = String.trim(value)
    down = String.downcase(trimmed)

    cond do
      down == "none" ->
        :none

      down == "normal" ->
        nil

      true ->
        trimmed
        |> scan_content_tokens([])
        |> Enum.reverse()
    end
  end

  defp scan_content_tokens("", acc), do: acc

  defp scan_content_tokens(<<ch, rest::binary>>, acc) when ch in [?\s, ?\t, ?\n, ?\r] do
    scan_content_tokens(rest, acc)
  end

  defp scan_content_tokens(<<ch, rest::binary>>, acc) when ch in [?", ?'] do
    {str, remaining} = read_quoted_string(rest, ch, [])
    scan_content_tokens(remaining, [str | acc])
  end

  defp scan_content_tokens(bin, acc) do
    case Regex.run(~r/^counter\(\s*([a-zA-Z0-9_-]+)\s*\)(.*)$/is, bin) do
      [_, name, rest] ->
        token = {:counter, Map.get(@allowed_counters, String.downcase(name), name)}
        scan_content_tokens(rest, [token | acc])

      _ ->
        skip_to_next_content_token(bin, acc)
    end
  end

  defp skip_to_next_content_token(bin, acc) do
    case String.split(bin, ~r/\s+/, parts: 2) do
      [_, rest] -> scan_content_tokens(rest, acc)
      _ -> acc
    end
  end

  defp read_quoted_string("", _quote, acc),
    do: {acc |> Enum.reverse() |> IO.iodata_to_binary(), ""}

  defp read_quoted_string(<<?\\, ch::utf8, rest::binary>>, quote_ch, acc) do
    read_quoted_string(rest, quote_ch, [<<ch::utf8>> | acc])
  end

  defp read_quoted_string(<<ch::utf8, rest::binary>>, quote_ch, acc) when ch == quote_ch do
    {acc |> Enum.reverse() |> IO.iodata_to_binary(), rest}
  end

  defp read_quoted_string(<<ch::utf8, rest::binary>>, quote_ch, acc) do
    read_quoted_string(rest, quote_ch, [<<ch::utf8>> | acc])
  end

  defp put_page_size(options, nil, _px_ratio), do: options

  defp put_page_size(options, value, px_ratio) do
    tokens = value |> String.downcase() |> String.split(~r/\s+/, trim: true)
    apply_page_size_tokens(options, tokens, px_ratio)
  end

  defp apply_page_size_tokens(options, [w_str, h_str], px_ratio) do
    case {do_parse_length(w_str, 10.0, px_ratio), do_parse_length(h_str, 10.0, px_ratio)} do
      {w, h} when is_number(w) and is_number(h) and w > 0 and h > 0 ->
        Keyword.put(options, :size, {w, h})

      _ ->
        apply_named_page_tokens(options, [w_str, h_str])
    end
  end

  defp apply_page_size_tokens(options, tokens, _px_ratio),
    do: apply_named_page_tokens(options, tokens)

  defp apply_named_page_tokens(options, tokens) do
    Enum.reduce(tokens, options, fn token, acc ->
      cond do
        Map.has_key?(@page_sizes, token) -> Keyword.put(acc, :size, @page_sizes[token])
        token == "landscape" -> Keyword.put(acc, :orientation, :landscape)
        token == "portrait" -> Keyword.put(acc, :orientation, :portrait)
        true -> acc
      end
    end)
  end

  defp put_page_margins(options, styles, px_ratio) do
    {t, r, b, l} = parse_margin_sides(styles, px_ratio)

    if Enum.any?([t, r, b, l], &(not is_nil(&1))) do
      Keyword.put(options, :margins,
        top: t || 0.0,
        right: r || 0.0,
        bottom: b || 0.0,
        left: l || 0.0
      )
    else
      options
    end
  end

  defp put_page_margin_boxes(options, boxes) when map_size(boxes) == 0, do: options

  defp put_page_margin_boxes(options, boxes),
    do: Keyword.put(options, :page_margins_boxes, boxes)

  defp put_page_variants(options, variants) when map_size(variants) == 0, do: options
  defp put_page_variants(options, variants), do: Keyword.put(options, :page_variants, variants)

  defp put_font_faces(options, []), do: options
  defp put_font_faces(options, faces), do: Keyword.put(options, :font_faces, faces)

  # -- Colors & gradients --

  defp parse_color_value("transparent"), do: nil

  defp parse_color_value("#" <> hex) when byte_size(hex) == 6 do
    case Integer.parse(hex, 16) do
      {value, ""} -> Color.rgb255(value >>> 16, value >>> 8 &&& 255, value &&& 255)
      _ -> nil
    end
  end

  defp parse_color_value("#" <> hex) when byte_size(hex) == 3 do
    <<r::binary-size(1), g::binary-size(1), b::binary-size(1)>> = hex
    parse_color_value("#" <> r <> r <> g <> g <> b <> b)
  end

  defp parse_color_value("rgb(" <> rest), do: parse_rgb_fn(rest)
  defp parse_color_value("rgba(" <> rest), do: parse_rgb_fn(rest)
  defp parse_color_value("hsl(" <> rest), do: parse_hsl_fn(rest)
  defp parse_color_value("hsla(" <> rest), do: parse_hsl_fn(rest)

  defp parse_color_value(name) do
    case Map.fetch(@named_colors, name) do
      {:ok, {r, g, b}} -> Color.rgb255(r, g, b)
      :error -> nil
    end
  end

  defp parse_rgb_fn(rest) do
    inner = rest |> String.trim_trailing(")") |> strip_slash_alpha()

    parts =
      inner
      |> String.split([",", " "], trim: true)
      |> Enum.take(3)

    with [rs, gs, bs] <- parts,
         {r, ""} <- Float.parse(rs),
         {g, ""} <- Float.parse(gs),
         {b, ""} <- Float.parse(bs) do
      Color.rgb255(clamp_byte(r), clamp_byte(g), clamp_byte(b))
    else
      _ -> nil
    end
  end

  defp parse_hsl_fn(rest) do
    inner = rest |> String.trim_trailing(")") |> strip_slash_alpha()

    parts =
      inner
      |> String.split([",", " "], trim: true)
      |> Enum.take(3)

    with [hs, ss, ls] <- parts,
         h when is_number(h) <- parse_hue_degrees(hs),
         s when is_number(s) <- parse_unit_percent(ss),
         l when is_number(l) <- parse_unit_percent(ls) do
      hsl_to_rgb(h, s, l)
    else
      _ -> nil
    end
  end

  defp strip_slash_alpha(inner) do
    case String.split(inner, "/", parts: 2) do
      [rgb_part, _alpha] -> rgb_part
      [rgb_part] -> rgb_part
    end
  end

  defp parse_hue_degrees(str) do
    clean = str |> String.trim() |> String.trim_trailing("deg")

    case Float.parse(clean) do
      {num, ""} -> normalize_hue(num)
      _ -> nil
    end
  end

  defp normalize_hue(h) do
    rem_h = :math.fmod(h, 360.0)
    if rem_h < 0.0, do: rem_h + 360.0, else: rem_h
  end

  defp parse_unit_percent(str) do
    trimmed = String.trim(str)

    if String.ends_with?(trimmed, "%") do
      case Float.parse(String.trim_trailing(trimmed, "%")) do
        {num, ""} -> (num / 100.0) |> max(0.0) |> min(1.0)
        _ -> nil
      end
    else
      nil
    end
  end

  defp hsl_to_rgb(h, s, l) do
    c = (1.0 - abs(2.0 * l - 1.0)) * s
    x = c * (1.0 - abs(:math.fmod(h / 60.0, 2.0) - 1.0))
    m = l - c / 2.0
    {r1, g1, b1} = hsl_sector(h, c, x)

    Color.rgb255(
      clamp_byte((r1 + m) * 255.0),
      clamp_byte((g1 + m) * 255.0),
      clamp_byte((b1 + m) * 255.0)
    )
  end

  defp hsl_sector(h, c, x) when h < 60.0, do: {c, x, 0.0}
  defp hsl_sector(h, c, x) when h < 120.0, do: {x, c, 0.0}
  defp hsl_sector(h, c, x) when h < 180.0, do: {0.0, c, x}
  defp hsl_sector(h, c, x) when h < 240.0, do: {0.0, x, c}
  defp hsl_sector(h, c, x) when h < 300.0, do: {x, 0.0, c}
  defp hsl_sector(_h, c, x), do: {c, 0.0, x}

  defp parse_rgba_alpha(color_str) when is_binary(color_str) do
    cond do
      String.starts_with?(color_str, ["rgba(", "hsla("]) ->
        extract_alpha_from_fn(color_str)

      String.starts_with?(color_str, ["rgb(", "hsl("]) and String.contains?(color_str, "/") ->
        extract_alpha_from_fn(color_str)

      true ->
        nil
    end
  end

  defp parse_rgba_alpha(_), do: nil

  defp extract_alpha_from_fn(str) do
    inner =
      str
      |> strip_color_fn_prefix()
      |> String.trim_trailing(")")

    alpha_str =
      case :binary.split(inner, "/") do
        [_, after_slash] ->
          String.trim(after_slash)

        [_] ->
          case :binary.split(inner, ",", [:global]) do
            [_, _, _, fourth | _] -> String.trim(fourth)
            _ -> ""
          end
      end

    parse_alpha_value(alpha_str)
  end

  defp strip_color_fn_prefix("rgba(" <> rest), do: rest
  defp strip_color_fn_prefix("hsla(" <> rest), do: rest
  defp strip_color_fn_prefix("rgb(" <> rest), do: rest
  defp strip_color_fn_prefix("hsl(" <> rest), do: rest
  defp strip_color_fn_prefix(str), do: String.replace(str, ~r/^[a-z]+\(/, "")

  defp parse_alpha_value(""), do: nil

  defp parse_alpha_value(str) do
    if String.ends_with?(str, "%") do
      parse_unit_percent(str)
    else
      case Float.parse(str) do
        {a, ""} -> a |> max(0.0) |> min(1.0)
        _ -> nil
      end
    end
  end

  defp clamp_byte(n), do: n |> round() |> max(0) |> min(255)

  defp cons_box_background(options, styles) do
    background = styles["background"]
    bg_color = styles["background-color"]
    bg_image = styles["background-image"]

    options
    |> cons_bg_image_or_gradient(bg_image, background, bg_color)
  end

  defp cons_bg_image_or_gradient(options, nil, nil, nil), do: options

  defp cons_bg_image_or_gradient(options, bg_image, background, bg_color) do
    image_src = bg_image || background
    url = extract_bg_url(image_src)
    gradient = if is_nil(url), do: parse_gradient(image_src), else: nil

    color_src =
      cond do
        is_binary(bg_color) -> bg_color
        is_nil(url) and is_nil(gradient) -> background
        true -> nil
      end

    options
    |> cons_color(:background_color, color_src)
    |> maybe_cons(:background_image, url)
    |> maybe_cons(:background_gradient, gradient)
  end

  defp cons_background_position(options, nil), do: options

  defp cons_background_position(options, value) when is_binary(value) do
    normalized = value |> String.trim() |> String.downcase() |> String.replace(~r/\s+/, " ")
    maybe_cons(options, :background_position, Map.get(@background_position_values, normalized))
  end

  defp extract_bg_url(value) when is_binary(value) do
    if :binary.match(value, "(") == :nomatch do
      nil
    else
      case Regex.run(~r/url\(\s*(?:"([^"]+)"|'([^']+)'|([^)]+))\s*\)/i, value) do
        [_, dq] when dq != "" -> dq
        [_, "", sq] when sq != "" -> sq
        [_, "", "", uq] -> non_empty_trimmed(uq)
        _ -> nil
      end
    end
  end

  defp extract_bg_url(_), do: nil

  defp non_empty_trimmed(str) do
    trimmed = String.trim(str)
    if trimmed == "", do: nil, else: trimmed
  end

  defp parse_gradient(value) when is_binary(value) do
    if :binary.match(value, "(") == :nomatch do
      nil
    else
      down = String.downcase(value)

      cond do
        String.contains?(down, "linear-gradient(") -> parse_linear_gradient(value)
        String.contains?(down, "radial-gradient(") -> parse_radial_gradient(value)
        true -> nil
      end
    end
  end

  defp parse_gradient(_), do: nil

  defp parse_linear_gradient(value) do
    case extract_gradient_inner(value, "linear-gradient(") do
      {:ok, inner} ->
        inner
        |> split_top_level_commas()
        |> build_linear_gradient_spec()

      :error ->
        nil
    end
  end

  defp parse_radial_gradient(value) do
    case extract_gradient_inner(value, "radial-gradient(") do
      {:ok, inner} ->
        inner
        |> split_top_level_commas()
        |> build_radial_gradient_spec()

      :error ->
        nil
    end
  end

  defp extract_gradient_inner(value, prefix) do
    down = String.downcase(value)

    case :binary.match(down, prefix) do
      {idx, len} ->
        rest = binary_part(value, idx + len, byte_size(value) - idx - len)

        case extract_balanced_parens(rest, 1, []) do
          {:ok, inner, _after} -> {:ok, inner}
          :error -> :error
        end

      :nomatch ->
        :error
    end
  end

  defp build_linear_gradient_spec([first | rest] = parts) do
    case parse_gradient_direction(first) do
      {:ok, dir_spec} -> finalize_linear_gradient(rest, dir_spec)
      :none -> finalize_linear_gradient(parts, {:vertical, 180.0, false})
    end
  end

  defp build_linear_gradient_spec(_), do: nil

  defp build_radial_gradient_spec([first | rest] = parts) do
    stop_parts = if is_nil(extract_stop_color(first)), do: rest, else: parts

    case parse_gradient_stops(stop_parts) do
      [{_, from_c} | [_ | _]] = stops ->
        {_, to_c} = List.last(stops)
        %{type: :radial, from: from_c, to: to_c, stops: stops}

      _ ->
        nil
    end
  end

  defp build_radial_gradient_spec(_), do: nil

  @gradient_directions %{
    "to right" => {:horizontal, 90.0, false},
    "to left" => {:horizontal, 270.0, false},
    "to bottom" => {:vertical, 180.0, false},
    "to top" => {:vertical, 0.0, false},
    "to top right" => {:horizontal, 45.0, true},
    "to right top" => {:horizontal, 45.0, true},
    "to bottom right" => {:horizontal, 135.0, true},
    "to right bottom" => {:horizontal, 135.0, true},
    "to bottom left" => {:horizontal, 225.0, true},
    "to left bottom" => {:horizontal, 225.0, true},
    "to top left" => {:horizontal, 315.0, true},
    "to left top" => {:horizontal, 315.0, true}
  }

  defp parse_gradient_direction(token) do
    down = token |> String.trim() |> String.downcase() |> String.replace(~r/\s+/, " ")

    case Map.fetch(@gradient_directions, down) do
      {:ok, spec} -> {:ok, spec}
      :error -> parse_gradient_angle(down)
    end
  end

  defp parse_gradient_angle(down) do
    case parse_angle_degrees(down) do
      nil -> :none
      deg -> {:ok, classify_gradient_angle(normalize_hue(deg))}
    end
  end

  defp classify_gradient_angle(angle) do
    cond do
      abs(angle - 90.0) < 0.01 or abs(angle - 270.0) < 0.01 ->
        {:horizontal, angle, false}

      abs(angle) < 0.01 or abs(angle - 180.0) < 0.01 ->
        {:vertical, angle, false}

      true ->
        dir = if angle_near_horizontal?(angle), do: :horizontal, else: :vertical
        {dir, angle, true}
    end
  end

  defp angle_near_horizontal?(angle) do
    (angle > 45.0 and angle < 135.0) or (angle > 225.0 and angle < 315.0)
  end

  defp finalize_linear_gradient(stop_parts, {direction, angle, diagonal?}) do
    case parse_gradient_stops(stop_parts) do
      [{_, from_c}, {_, to_c}] when not diagonal? ->
        %{direction: direction, from: from_c, to: to_c}

      [{_, from_c} | [_ | _]] = stops ->
        {_, to_c} = List.last(stops)
        %{direction: direction, from: from_c, to: to_c, angle: angle, stops: stops}

      _ ->
        nil
    end
  end

  defp parse_gradient_stops(stop_parts) do
    raw =
      stop_parts
      |> Enum.map(&parse_single_stop/1)
      |> Enum.reject(&is_nil/1)

    assign_stop_positions(raw)
  end

  defp parse_single_stop(stop) do
    tokens = tokenize_css_value(stop)
    color = Enum.find_value(tokens, &parse_color/1)

    if is_nil(color) do
      nil
    else
      pos = Enum.find_value(tokens, &parse_unit_percent/1)
      {pos, color}
    end
  end

  defp assign_stop_positions([]), do: []
  defp assign_stop_positions([_single]), do: []

  defp assign_stop_positions(raw_stops) do
    count = length(raw_stops)

    raw_stops
    |> Enum.with_index()
    |> Enum.map(fn
      {{nil, color}, 0} -> {0.0, color}
      {{nil, color}, idx} when idx == count - 1 -> {1.0, color}
      {{pos, color}, _idx} -> {pos, color}
    end)
    |> fill_missing_stop_positions()
  end

  defp fill_missing_stop_positions(stops) do
    indexed = Enum.with_index(stops)

    Enum.map(indexed, fn
      {{nil, color}, idx} -> {interpolate_stop_pos(indexed, idx), color}
      {{pos, color}, _idx} -> {pos, color}
    end)
  end

  defp interpolate_stop_pos(indexed, idx) do
    {prev_idx, prev_pos} = find_prev_stop_pos(indexed, idx)
    {next_idx, next_pos} = find_next_stop_pos(indexed, idx)
    prev_pos + (next_pos - prev_pos) * (idx - prev_idx) / (next_idx - prev_idx)
  end

  defp find_prev_stop_pos(indexed, idx) do
    indexed
    |> Enum.filter(fn {{pos, _}, i} -> i < idx and is_number(pos) end)
    |> List.last()
    |> case do
      {{pos, _}, i} -> {i, pos}
      nil -> {0, 0.0}
    end
  end

  defp find_next_stop_pos(indexed, idx) do
    indexed
    |> Enum.find(fn {{pos, _}, i} -> i > idx and is_number(pos) end)
    |> case do
      {{pos, _}, i} -> {i, pos}
      nil -> {length(indexed) - 1, 1.0}
    end
  end

  defp extract_stop_color(stop) do
    stop
    |> tokenize_css_value()
    |> Enum.find_value(&parse_color/1)
  end

  # -- Padding, margin, gaps, lengths & calc() --

  defp parse_length_value("0", _base_font_size, _px_ratio), do: 0.0

  defp parse_length_value("calc(" <> _ = expr, base_font_size, px_ratio) do
    case evaluate_calc(expr, {base_font_size, px_ratio}) do
      {:ok, {:dim, pct, pt}} when abs(pct) < 1.0e-9 -> pt
      {:ok, {:scalar, val}} -> val
      _ -> nil
    end
  end

  defp parse_length_value("min(" <> rest, base_font_size, px_ratio) do
    evaluate_math_fn(:min, rest, base_font_size, px_ratio)
  end

  defp parse_length_value("max(" <> rest, base_font_size, px_ratio) do
    evaluate_math_fn(:max, rest, base_font_size, px_ratio)
  end

  defp parse_length_value("clamp(" <> rest, base_font_size, px_ratio) do
    evaluate_math_fn(:clamp, rest, base_font_size, px_ratio)
  end

  @fixed_length_units [
    {"pt", 1.0},
    {"in", 72.0},
    {"cm", 28.3464567},
    {"mm", 2.83464567},
    {"rem", 10.0},
    {"vw", 5.9528},
    {"vh", 8.4189}
  ]

  defp parse_length_value(trimmed, base_font_size, px_ratio) do
    cond do
      String.ends_with?(trimmed, "px") -> parse_unit(trimmed, "px", px_ratio * 1.0)
      String.ends_with?(trimmed, "em") -> parse_unit(trimmed, "em", base_font_size * 1.0)
      String.ends_with?(trimmed, "ch") -> parse_unit(trimmed, "ch", 0.55 * base_font_size)
      true -> parse_fixed_unit_or_float(trimmed)
    end
  end

  defp parse_fixed_unit_or_float(trimmed) do
    Enum.find_value(@fixed_length_units, fn {suffix, factor} ->
      if String.ends_with?(trimmed, suffix), do: parse_unit(trimmed, suffix, factor)
    end) || parse_bare_float(trimmed)
  end

  defp evaluate_math_fn(kind, rest, base_font_size, px_ratio) do
    case extract_balanced_parens(rest, 1, []) do
      {:ok, inner, ""} ->
        args = split_top_level_commas(inner)
        values = Enum.map(args, &evaluate_math_arg(&1, base_font_size, px_ratio))

        if values != [] and Enum.all?(values, &is_number/1) do
          apply_math_fn(kind, values)
        else
          nil
        end

      _ ->
        nil
    end
  end

  defp evaluate_math_arg(arg, base_font_size, px_ratio) do
    down = arg |> String.trim() |> String.downcase()

    case parse_length_value(down, base_font_size, px_ratio) do
      val when is_number(val) -> val
      nil -> evaluate_bare_calc(down, base_font_size, px_ratio)
    end
  end

  defp evaluate_bare_calc(down, base_font_size, px_ratio) do
    case evaluate_calc("calc(" <> down <> ")", {base_font_size, px_ratio}) do
      {:ok, {:dim, pct, pt}} when abs(pct) < 1.0e-9 -> pt
      {:ok, {:scalar, val}} -> val
      _ -> nil
    end
  end

  defp apply_math_fn(:min, values), do: Enum.min(values)
  defp apply_math_fn(:max, values), do: Enum.max(values)
  defp apply_math_fn(:clamp, [min_v, val, max_v]), do: max(min_v, min(val, max_v))
  defp apply_math_fn(:clamp, _), do: nil

  defp evaluate_calc("calc(" <> rest, calc_ctx) do
    case extract_balanced_parens(rest, 1, []) do
      {:ok, inner, ""} ->
        inner
        |> tokenize_calc()
        |> parse_calc_add_sub(calc_ctx)
        |> finish_calc()

      _ ->
        :error
    end
  end

  defp evaluate_calc(_, _), do: :error

  defp finish_calc({:ok, val, []}), do: {:ok, val}
  defp finish_calc(_), do: :error

  defp tokenize_calc(str) do
    str
    |> String.trim()
    |> do_tok_calc([], [])
    |> Enum.reverse()
  end

  defp do_tok_calc("", current, acc), do: flush_calc_tok(current, acc)

  defp do_tok_calc(<<ch, rest::binary>>, current, acc) when ch in [?\s, ?\t, ?\n, ?\r] do
    do_tok_calc(rest, [], flush_calc_tok(current, acc))
  end

  defp do_tok_calc(<<?(, rest::binary>>, current, acc) do
    do_tok_calc(rest, [], [:lparen | flush_calc_tok(current, acc)])
  end

  defp do_tok_calc(<<?), rest::binary>>, current, acc) do
    do_tok_calc(rest, [], [:rparen | flush_calc_tok(current, acc)])
  end

  defp do_tok_calc(<<ch, rest::binary>>, [], acc) when ch in [?*, ?/] do
    op = if(ch == ?*, do: :mul, else: :div)
    do_tok_calc(rest, [], [op | acc])
  end

  defp do_tok_calc(<<ch, rest::binary>>, current, acc) when ch in [?*, ?/] do
    op = if(ch == ?*, do: :mul, else: :div)
    do_tok_calc(rest, [], [op | flush_calc_tok(current, acc)])
  end

  defp do_tok_calc(<<ch, ?\s, rest::binary>>, [], acc) when ch in [?+, ?-] do
    op = if(ch == ?+, do: :add, else: :sub)
    do_tok_calc(rest, [], [op | acc])
  end

  defp do_tok_calc(<<ch, rest::binary>>, current, acc)
       when ch in [?+, ?-] and current != [] do
    op = if(ch == ?+, do: :add, else: :sub)
    do_tok_calc(rest, [], [op | flush_calc_tok(current, acc)])
  end

  defp do_tok_calc(<<ch::utf8, rest::binary>>, current, acc) do
    do_tok_calc(rest, [<<ch::utf8>> | current], acc)
  end

  defp flush_calc_tok([], acc), do: acc

  defp flush_calc_tok(current, acc) do
    [{:val, current |> Enum.reverse() |> IO.iodata_to_binary()} | acc]
  end

  defp parse_calc_add_sub(tokens, base) do
    with {:ok, left, rest} <- parse_calc_mul_div(tokens, base) do
      parse_calc_add_sub_loop(left, rest, base)
    end
  end

  defp parse_calc_add_sub_loop(left, [op | rest], base) when op in [:add, :sub] do
    with {:ok, right, tail} <- parse_calc_mul_div(rest, base),
         {:ok, combined} <- calc_apply(op, left, right) do
      parse_calc_add_sub_loop(combined, tail, base)
    end
  end

  defp parse_calc_add_sub_loop(left, rest, _base), do: {:ok, left, rest}

  defp parse_calc_mul_div(tokens, base) do
    with {:ok, left, rest} <- parse_calc_primary(tokens, base) do
      parse_calc_mul_div_loop(left, rest, base)
    end
  end

  defp parse_calc_mul_div_loop(left, [op | rest], base) when op in [:mul, :div] do
    with {:ok, right, tail} <- parse_calc_primary(rest, base),
         {:ok, combined} <- calc_apply(op, left, right) do
      parse_calc_mul_div_loop(combined, tail, base)
    end
  end

  defp parse_calc_mul_div_loop(left, rest, _base), do: {:ok, left, rest}

  defp parse_calc_primary([:lparen | rest], base) do
    case parse_calc_add_sub(rest, base) do
      {:ok, val, [:rparen | tail]} -> {:ok, val, tail}
      _ -> :error
    end
  end

  defp parse_calc_primary([{:val, token} | rest], base) do
    case parse_calc_atom(token, base) do
      {:ok, val} -> {:ok, val, rest}
      :error -> :error
    end
  end

  defp parse_calc_primary(_, _base), do: :error

  defp parse_calc_atom(token, base) do
    down = String.downcase(token)

    cond do
      String.ends_with?(down, "%") -> parse_calc_percent(down)
      has_length_unit?(down) -> parse_calc_length(down, base)
      true -> parse_calc_scalar(down)
    end
  end

  defp parse_calc_percent(down) do
    case Float.parse(String.trim_trailing(down, "%")) do
      {pct, ""} -> {:ok, {:dim, pct, 0.0}}
      _ -> :error
    end
  end

  defp parse_calc_length(down, {base, px_ratio}) do
    case parse_length_value(down, base, px_ratio) do
      n when is_number(n) -> {:ok, {:dim, 0.0, n}}
      _ -> :error
    end
  end

  defp parse_calc_scalar(down) do
    case Float.parse(down) do
      {n, ""} -> {:ok, {:scalar, n}}
      _ -> :error
    end
  end

  defp has_length_unit?(str) do
    Enum.any?(~w(pt px in cm mm rem em vw vh ch), &String.ends_with?(str, &1))
  end

  defp calc_apply(:add, {:dim, p1, l1}, {:dim, p2, l2}), do: {:ok, {:dim, p1 + p2, l1 + l2}}
  defp calc_apply(:add, {:scalar, a}, {:scalar, b}), do: {:ok, {:scalar, a + b}}
  defp calc_apply(:sub, {:dim, p1, l1}, {:dim, p2, l2}), do: {:ok, {:dim, p1 - p2, l1 - l2}}
  defp calc_apply(:sub, {:scalar, a}, {:scalar, b}), do: {:ok, {:scalar, a - b}}
  defp calc_apply(:mul, {:dim, p, l}, {:scalar, s}), do: {:ok, {:dim, p * s, l * s}}
  defp calc_apply(:mul, {:scalar, s}, {:dim, p, l}), do: {:ok, {:dim, p * s, l * s}}
  defp calc_apply(:mul, {:scalar, a}, {:scalar, b}), do: {:ok, {:scalar, a * b}}
  defp calc_apply(:div, {:dim, p, l}, {:scalar, s}) when s != 0, do: {:ok, {:dim, p / s, l / s}}
  defp calc_apply(:div, {:scalar, a}, {:scalar, b}) when b != 0, do: {:ok, {:scalar, a / b}}
  defp calc_apply(_, _, _), do: :error

  defp parse_calc_width(trimmed, px_ratio) do
    case evaluate_calc(String.downcase(trimmed), {10.0, px_ratio}) do
      {:ok, {:dim, pct, pt}} when abs(pct) < 1.0e-9 -> pt
      {:ok, {:dim, pct, pt}} when abs(pt) < 1.0e-9 -> {:percent, pct}
      {:ok, {:dim, pct, pt}} -> {:calc, pct, pt}
      {:ok, {:scalar, n}} -> n
      _ -> nil
    end
  end

  defp parse_unit(str, suffix, factor) do
    case Float.parse(String.trim_trailing(str, suffix)) do
      {num, ""} -> num * factor
      _ -> nil
    end
  end

  defp parse_bare_float(str) do
    case Float.parse(str) do
      {num, ""} -> num
      _ -> nil
    end
  end

  defp parse_four_sides(nil, _px_ratio), do: {nil, nil, nil, nil}

  defp parse_four_sides(value, px_ratio) when is_binary(value) do
    if :binary.match(value, " ") == :nomatch and :binary.match(value, "\t") == :nomatch do
      case do_parse_length(value, 10.0, px_ratio) do
        nil -> {nil, nil, nil, nil}
        all -> {all, all, all, all}
      end
    else
      parse_four_sides_multi(value, px_ratio)
    end
  end

  defp parse_four_sides_multi(value, px_ratio) do
    nums =
      value
      |> tokenize_css_value()
      |> Enum.map(&do_parse_length(&1, 10.0, px_ratio))
      |> Enum.reject(&is_nil/1)

    case nums do
      [all] -> {all, all, all, all}
      [v, h] -> {v, h, v, h}
      [t, h, b] -> {t, h, b, h}
      [t, r, b, l | _] -> {t, r, b, l}
      _ -> {nil, nil, nil, nil}
    end
  end

  defp parse_vertical_margins(styles, px_ratio) do
    case styles["margin"] do
      nil ->
        {do_parse_length(styles["margin-top"], 10.0, px_ratio),
         do_parse_length(styles["margin-bottom"], 10.0, px_ratio)}

      shorthand ->
        {st, _sr, sb, _sl} = parse_four_sides(shorthand, px_ratio)

        {do_parse_length(styles["margin-top"], 10.0, px_ratio) || st,
         do_parse_length(styles["margin-bottom"], 10.0, px_ratio) || sb}
    end
  end

  defp parse_margin_sides(styles, px_ratio) do
    {st, sr, sb, sl} = parse_four_sides(styles["margin"], px_ratio)

    {
      do_parse_length(styles["margin-top"], 10.0, px_ratio) || st,
      do_parse_length(styles["margin-right"], 10.0, px_ratio) || sr,
      do_parse_length(styles["margin-bottom"], 10.0, px_ratio) || sb,
      do_parse_length(styles["margin-left"], 10.0, px_ratio) || sl
    }
  end

  defp cons_box_padding(options, styles, px_ratio) do
    options =
      case styles["padding"] do
        nil -> options
        pad -> cons_padding_shorthand(options, pad, px_ratio)
      end

    options
    |> cons_length(:padding_top, styles["padding-top"], px_ratio)
    |> cons_length(:padding_right, styles["padding-right"], px_ratio)
    |> cons_length(:padding_bottom, styles["padding-bottom"], px_ratio)
    |> cons_length(:padding_left, styles["padding-left"], px_ratio)
  end

  defp cons_padding_shorthand(options, pad, px_ratio) do
    case parse_four_sides(pad, px_ratio) do
      {nil, nil, nil, nil} -> options
      {v, v, v, v} -> [{:padding, v} | options]
      {v, h, v, h} -> [{:padding, {v, h}} | options]
      {t, r, b, l} -> [{:padding, {t, r, b, l}} | options]
    end
  end

  defp parse_gaps(styles, px_ratio) do
    {shorthand_row, shorthand_col} = parse_gap_shorthand(styles["gap"], px_ratio)
    col_gap = do_parse_length(styles["column-gap"], 10.0, px_ratio) || shorthand_col
    row_gap = do_parse_length(styles["row-gap"], 10.0, px_ratio) || shorthand_row
    {col_gap, row_gap}
  end

  defp parse_gap_shorthand(nil, _px_ratio), do: {nil, nil}

  defp parse_gap_shorthand(val, px_ratio) do
    if :binary.match(val, " ") == :nomatch and :binary.match(val, "\t") == :nomatch do
      case do_parse_length(val, 10.0, px_ratio) do
        nil -> {nil, nil}
        g -> {g, g}
      end
    else
      nums =
        val
        |> tokenize_css_value()
        |> Enum.map(&do_parse_length(&1, 10.0, px_ratio))
        |> Enum.reject(&is_nil/1)

      case nums do
        [g] -> {g, g}
        [rg, cg | _] -> {rg, cg}
        _ -> {nil, nil}
      end
    end
  end

  # -- Borders & shadows --

  defp apply_border_token(token, acc, px_ratio) do
    case Map.fetch(@border_style_values, token) do
      {:ok, style} ->
        acc |> Map.put(:style, style) |> Map.put(:style_raw, token)

      :error ->
        apply_border_non_exact_token(token, acc, px_ratio)
    end
  end

  defp apply_border_non_exact_token(token, acc, px_ratio) do
    case do_parse_length(token, 10.0, px_ratio) do
      w when is_number(w) and w >= 0 ->
        Map.put(acc, :width, w)

      _ ->
        apply_border_color_or_style(token, acc)
    end
  end

  defp apply_border_color_or_style(token, acc) do
    case parse_color(token) do
      nil ->
        down = String.downcase(token)

        case Map.fetch(@border_style_values, down) do
          {:ok, style} -> acc |> Map.put(:style, style) |> Map.put(:style_raw, down)
          :error -> acc
        end

      color ->
        Map.put(acc, :color, color)
    end
  end

  defp cons_options_border(options, styles, px_ratio) do
    raw_border = styles["border"]
    border_color = styles["border-color"]
    border_width = styles["border-width"]
    border_style = styles["border-style"]

    if is_nil(raw_border) and is_nil(border_color) and is_nil(border_width) and
         is_nil(border_style) do
      options
    else
      border = parse_border_shorthand(raw_border, css_px_ratio: px_ratio)
      stroke = parse_color(border_color) || border[:color]
      style_raw = border_style || border[:style_raw]

      line_width =
        if style_raw == "none",
          do: 0,
          else: do_parse_length(border_width, 10.0, px_ratio) || border[:width]

      options
      |> maybe_cons(:stroke_color, stroke)
      |> maybe_cons(:line_width, line_width)
    end
  end

  defp cons_box_border(options, styles, px_ratio) do
    raw_border = styles["border"]
    style_val = styles["border-style"]
    width_val = styles["border-width"]
    color_val = styles["border-color"]

    if is_nil(raw_border) and is_nil(style_val) and is_nil(width_val) and is_nil(color_val) do
      options
    else
      border = parse_border_shorthand(raw_border, css_px_ratio: px_ratio)

      apply_box_border(
        options,
        border,
        style_val || border[:style_raw],
        width_val,
        color_val,
        px_ratio
      )
    end
  end

  defp apply_box_border(options, border, style_val, width_val, color_val, px_ratio) do
    border_style =
      if is_binary(style_val) do
        Map.get(@border_style_values, style_val) ||
          Map.get(@border_style_values, String.downcase(style_val))
      else
        nil
      end

    width =
      if border_style == :none,
        do: 0,
        else: do_parse_length(width_val, 10.0, px_ratio) || border[:width]

    color = parse_color(color_val) || border[:color]

    options =
      options
      |> maybe_cons(:border_width, width)
      |> maybe_cons(:border_color, color)

    if border_style in [:solid, :dashed, :dotted] do
      [{:border_style, border_style} | options]
    else
      options
    end
  end

  defp cons_side_borders(options, styles, px_ratio) do
    options
    |> maybe_cons_side_border(:border_top, styles["border-top"], px_ratio)
    |> maybe_cons_side_border(:border_right, styles["border-right"], px_ratio)
    |> maybe_cons_side_border(:border_bottom, styles["border-bottom"], px_ratio)
    |> maybe_cons_side_border(:border_left, styles["border-left"], px_ratio)
  end

  defp maybe_cons_side_border(options, _opt_key, nil, _px_ratio), do: options

  defp maybe_cons_side_border(options, opt_key, val, px_ratio) do
    maybe_cons(options, opt_key, build_side_border(val, px_ratio))
  end

  defp build_side_border(val, px_ratio) do
    parsed = parse_border_shorthand(val, css_px_ratio: px_ratio)

    case parsed[:style] do
      :none ->
        [width: 0]

      style ->
        []
        |> maybe_cons(:width, parsed[:width] || 1.0)
        |> maybe_cons(:color, parsed[:color])
        |> maybe_cons(:style, if(style in [:solid, :dashed, :dotted], do: style, else: :solid))
    end
  end

  defp cons_box_shadow(options, nil, _px_ratio), do: options

  defp cons_box_shadow(options, value, px_ratio) do
    trimmed = String.trim(value)

    if String.downcase(trimmed) == "none" do
      options
    else
      maybe_cons(options, :shadow, parse_box_shadow(trimmed, px_ratio))
    end
  end

  defp parse_box_shadow(value, px_ratio) do
    tokens = tokenize_css_value(value)

    {lengths_rev, color_token} =
      Enum.reduce(tokens, {[], nil}, fn tok, {lens, col} ->
        case do_parse_length(tok, 10.0, px_ratio) do
          n when is_number(n) -> {[n | lens], col}
          nil -> {lens, col || tok}
        end
      end)

    case Enum.reverse(lengths_rev) do
      [dx, dy | _] ->
        color = parse_color(color_token) || Color.black()
        opacity = parse_rgba_alpha(String.downcase(to_string(color_token || ""))) || 0.14
        [dx: dx, dy: dy, color: color, opacity: opacity]

      _ ->
        nil
    end
  end

  defp cons_opacity(options, nil), do: options

  defp cons_opacity(options, value) do
    case Float.parse(String.trim(value)) do
      {num, ""} -> [{:opacity, num |> max(0.0) |> min(1.0)} | options]
      _ -> options
    end
  end

  defp cons_transform_rotate(options, nil), do: options

  defp cons_transform_rotate(options, value) when is_binary(value) do
    if :binary.match(value, "(") == :nomatch do
      options
    else
      maybe_cons(options, :rotate, parse_transform_rotate(value))
    end
  end

  defp parse_transform_rotate(value) do
    case Regex.run(~r/rotate\(\s*([^)]+)\s*\)/i, value, capture: :all_but_first) do
      [angle_str] -> parse_angle_degrees(String.downcase(String.trim(angle_str)))
      _ -> nil
    end
  end

  defp parse_angle_degrees("0"), do: 0.0

  defp parse_angle_degrees(down) do
    cond do
      String.ends_with?(down, "deg") -> parse_unit(down, "deg", 1.0)
      String.ends_with?(down, "rad") -> parse_unit(down, "rad", 180.0 / :math.pi())
      String.ends_with?(down, "turn") -> parse_unit(down, "turn", 360.0)
      true -> nil
    end
  end

  # -- Grid & Flex helpers --

  defp expand_grid_repeat(value) do
    Regex.replace(~r/repeat\(\s*(\d+)\s*,\s*([^)]+)\)/i, value, fn _, count_str, track ->
      count = String.to_integer(count_str) |> max(1) |> min(64)
      List.duplicate(String.trim(track), count) |> Enum.join(" ")
    end)
  end

  defp build_grid_tracks(tracks, px_ratio) do
    count = length(tracks)
    parsed = Enum.map(tracks, &parse_grid_track(&1, px_ratio))

    cond do
      Enum.all?(parsed, &match?({:fr, _}, &1)) ->
        build_fr_grid_tracks(count, parsed)

      Enum.any?(parsed, &is_nil/1) ->
        {count, nil}

      true ->
        widths =
          Enum.map(parsed, fn
            {:fr, _} -> :fill
            spec -> spec
          end)

        {count, widths}
    end
  end

  defp build_fr_grid_tracks(count, parsed) do
    frs = Enum.map(parsed, fn {:fr, n} -> n end)
    first = hd(frs)

    if Enum.all?(frs, &(abs(&1 - first) < 0.0001)) do
      {count, nil}
    else
      total = Enum.sum(frs)
      {count, Enum.map(frs, fn fr -> {:percent, fr / total * 100.0} end)}
    end
  end

  defp parse_grid_track(token, px_ratio) do
    down = String.downcase(String.trim(token))

    cond do
      String.ends_with?(down, "fr") ->
        case Float.parse(String.trim_trailing(down, "fr")) do
          {n, ""} when n > 0 -> {:fr, n}
          _ -> nil
        end

      String.starts_with?(down, "calc(") ->
        parse_calc_width(down, px_ratio)

      String.ends_with?(down, "%") ->
        parse_percent_track(down)

      true ->
        do_parse_length(down, 10.0, px_ratio)
    end
  end

  defp parse_percent_track(str) do
    case Float.parse(String.trim_trailing(str, "%")) do
      {pct, ""} when pct > 0 and pct <= 100 -> {:percent, pct}
      _ -> nil
    end
  end

  defp parse_column_width_token(val, px_ratio) do
    down = String.downcase(String.trim(val))

    cond do
      down in ["auto", "100%", "100.0%"] -> :fill
      String.starts_with?(down, "calc(") -> parse_calc_width(down, px_ratio)
      String.ends_with?(down, "%") -> parse_percent_track(down)
      true -> do_parse_length(down, 10.0, px_ratio)
    end
  end

  defp parse_flex_basis_column_width(basis, flex_grow, px_ratio) do
    if auto_or_zero_basis?(basis) do
      case parse_positive_float(flex_grow) do
        n when is_number(n) -> {:fr, n}
        nil -> parse_column_width_token(basis, px_ratio)
      end
    else
      parse_column_width_token(basis, px_ratio)
    end
  end

  defp parse_flex_grow_or_display_width(styles) do
    case parse_positive_float(styles["flex-grow"]) do
      n when is_number(n) -> {:fr, n}
      nil -> if(inline_block_display?(styles["display"]), do: :intrinsic, else: nil)
    end
  end

  defp parse_flex_column_width(val, px_ratio) do
    case tokenize_css_value(val) do
      [grow] ->
        flex_grow_or_fill(grow)

      [grow, _shrink] ->
        flex_grow_or_fill(grow)

      [grow, _shrink, basis | _] ->
        parse_flex_triple_width(grow, basis, px_ratio)

      _ ->
        :fill
    end
  end

  defp parse_flex_triple_width(grow, basis, px_ratio) do
    if auto_or_zero_basis?(basis) do
      case parse_positive_float(grow) do
        n when is_number(n) -> {:fr, n}
        nil -> parse_column_width_token(basis, px_ratio)
      end
    else
      parse_column_width_token(basis, px_ratio)
    end
  end

  defp flex_grow_or_fill(grow) do
    case parse_positive_float(grow) do
      n when is_number(n) -> {:fr, n}
      nil -> :fill
    end
  end

  defp auto_or_zero_basis?(basis) when is_binary(basis) do
    String.downcase(String.trim(basis)) in ["auto", "0", "0px", "0pt", "0%"]
  end

  defp parse_positive_float(nil), do: nil

  defp parse_positive_float(val) when is_binary(val) do
    case Float.parse(String.trim(val)) do
      {n, ""} when n > 0 -> n
      _ -> nil
    end
  end

  defp parse_positive_length(down, px_ratio) do
    case do_parse_length(down, 10.0, px_ratio) do
      n when is_number(n) and n > 0 -> n * 1.0
      _ -> nil
    end
  end

  defp inline_block_display?(nil), do: false

  defp inline_block_display?(display) when is_binary(display) do
    display == "inline-block" or String.downcase(String.trim(display)) == "inline-block"
  end

  defp cons_flex_wrap(options, "wrap"), do: [{:flex_wrap, true} | options]
  defp cons_flex_wrap(options, "nowrap"), do: [{:flex_wrap, false} | options]
  defp cons_flex_wrap(options, _), do: options

  # -- Tokenization & quoting helpers --

  defp tokenize_css_value(value) do
    if :binary.match(value, "(") == :nomatch do
      split_ascii_whitespace(value)
    else
      value
      |> String.trim()
      |> do_tokenize(0, [], [])
      |> Enum.reverse()
      |> Enum.reject(&(&1 == ""))
    end
  end

  defp do_tokenize("", _depth, current, acc),
    do: [current |> Enum.reverse() |> IO.iodata_to_binary() | acc]

  defp do_tokenize("(" <> rest, depth, current, acc),
    do: do_tokenize(rest, depth + 1, ["(" | current], acc)

  defp do_tokenize(")" <> rest, depth, current, acc),
    do: do_tokenize(rest, max(depth - 1, 0), [")" | current], acc)

  defp do_tokenize(<<ch, rest::binary>>, 0, current, acc) when ch in [?\s, ?\t, ?\n, ?\r] do
    token = current |> Enum.reverse() |> IO.iodata_to_binary()
    do_tokenize(rest, 0, [], [token | acc])
  end

  defp do_tokenize(<<ch::utf8, rest::binary>>, depth, current, acc),
    do: do_tokenize(rest, depth, [<<ch::utf8>> | current], acc)

  defp split_top_level_commas(value) do
    value
    |> do_split_commas(0, 0, nil, [], [])
    |> Enum.reverse()
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
  end

  defp do_split_commas("", _dp, _db, _q, current, acc),
    do: [current |> Enum.reverse() |> IO.iodata_to_binary() | acc]

  defp do_split_commas(<<?\\, ch::utf8, rest::binary>>, dp, db, q, current, acc)
       when not is_nil(q),
       do: do_split_commas(rest, dp, db, q, [<<ch::utf8>>, "\\" | current], acc)

  defp do_split_commas(<<ch::utf8, rest::binary>>, dp, db, q, current, acc) when ch == q,
    do: do_split_commas(rest, dp, db, nil, [<<ch::utf8>> | current], acc)

  defp do_split_commas(<<ch::utf8, rest::binary>>, dp, db, q, current, acc) when not is_nil(q),
    do: do_split_commas(rest, dp, db, q, [<<ch::utf8>> | current], acc)

  defp do_split_commas(<<ch, rest::binary>>, dp, db, nil, current, acc) when ch in [?", ?'],
    do: do_split_commas(rest, dp, db, ch, [<<ch>> | current], acc)

  defp do_split_commas("(" <> rest, dp, db, nil, current, acc),
    do: do_split_commas(rest, dp + 1, db, nil, ["(" | current], acc)

  defp do_split_commas(")" <> rest, dp, db, nil, current, acc),
    do: do_split_commas(rest, max(dp - 1, 0), db, nil, [")" | current], acc)

  defp do_split_commas("[" <> rest, dp, db, nil, current, acc),
    do: do_split_commas(rest, dp, db + 1, nil, ["[" | current], acc)

  defp do_split_commas("]" <> rest, dp, db, nil, current, acc),
    do: do_split_commas(rest, dp, max(db - 1, 0), nil, ["]" | current], acc)

  defp do_split_commas("," <> rest, 0, 0, nil, current, acc) do
    part = current |> Enum.reverse() |> IO.iodata_to_binary()
    do_split_commas(rest, 0, 0, nil, [], [part | acc])
  end

  defp do_split_commas(<<ch::utf8, rest::binary>>, dp, db, nil, current, acc),
    do: do_split_commas(rest, dp, db, nil, [<<ch::utf8>> | current], acc)

  defp strip_quotes_or_nil(nil), do: nil
  defp strip_quotes_or_nil(val), do: strip_quotes(String.trim(val))

  defp strip_quotes(<<?", rest::binary>>) do
    if String.ends_with?(rest, "\""),
      do: rest |> binary_part(0, byte_size(rest) - 1) |> unescape_quotes(),
      else: "\"" <> rest
  end

  defp strip_quotes(<<?', rest::binary>>) do
    if String.ends_with?(rest, "'"),
      do: rest |> binary_part(0, byte_size(rest) - 1) |> unescape_quotes(),
      else: "'" <> rest
  end

  defp strip_quotes(val), do: val

  defp unescape_quotes(str) do
    str
    |> String.replace("\\\"", "\"")
    |> String.replace("\\'", "'")
  end

  # -- Option builders --

  defp maybe_cons(options, _key, nil), do: options
  defp maybe_cons(options, key, value), do: [{key, value} | options]

  defp cons_color(options, _key, nil), do: options
  defp cons_color(options, key, value), do: maybe_cons(options, key, parse_color(value))

  defp cons_length(options, _key, nil, _px_ratio), do: options

  defp cons_length(options, key, value, px_ratio),
    do: maybe_cons(options, key, do_parse_length(value, 10.0, px_ratio))

  defp cons_first_length(options, _key, nil, _px_ratio), do: options

  defp cons_first_length(options, key, value, px_ratio) do
    maybe_cons(options, key, parse_first_length(value, px_ratio))
  end

  defp parse_first_length(value, px_ratio) do
    first =
      if :binary.match(value, " ") == :nomatch and :binary.match(value, "\t") == :nomatch do
        value
      else
        value |> tokenize_css_value() |> List.first()
      end

    do_parse_length(first, 10.0, px_ratio)
  end

  defp cons_border_radius(options, styles, px_ratio) do
    {base_tl, base_tr, base_br, base_bl} =
      parse_border_radius_shorthand(styles["border-radius"], px_ratio)

    corners = [
      corner_radius(styles["border-top-left-radius"], base_tl, px_ratio),
      corner_radius(styles["border-top-right-radius"], base_tr, px_ratio),
      corner_radius(styles["border-bottom-right-radius"], base_br, px_ratio),
      corner_radius(styles["border-bottom-left-radius"], base_bl, px_ratio)
    ]

    if Enum.all?(corners, &is_nil/1) do
      options
    else
      [tl, tr, br, bl] = Enum.map(corners, &(&1 || 0.0))
      finalize_border_radius(options, tl, tr, br, bl)
    end
  end

  defp corner_radius(nil, base, _px_ratio), do: base
  defp corner_radius(value, base, px_ratio), do: parse_first_length(value, px_ratio) || base

  defp finalize_border_radius(options, r, r, r, r), do: [{:border_radius, r} | options]

  defp finalize_border_radius(options, tl, tr, br, bl),
    do: [{:border_radius, {tl, tr, br, bl}} | options]

  defp parse_border_radius_shorthand(nil, _px_ratio), do: {nil, nil, nil, nil}

  defp parse_border_radius_shorthand(value, px_ratio) when is_binary(value) do
    horizontal =
      case String.split(value, "/", parts: 2) do
        [first | _] -> first
        _ -> value
      end

    nums =
      horizontal
      |> tokenize_css_value()
      |> Enum.map(&do_parse_length(&1, 10.0, px_ratio))
      |> Enum.reject(&is_nil/1)

    case nums do
      [a] -> {a, a, a, a}
      [a, b] -> {a, b, a, b}
      [a, b, c] -> {a, b, c, b}
      [a, b, c, d | _] -> {a, b, c, d}
      _ -> {nil, nil, nil, nil}
    end
  end

  defp cons_auto_margin_align(options, styles)
       when is_map_key(styles, "margin") or is_map_key(styles, "margin-left") or
              is_map_key(styles, "margin-right") do
    {shorthand_left, shorthand_right} = parse_margin_horizontal_tokens(styles["margin"])
    left_auto? = auto_token?(styles["margin-left"] || shorthand_left)
    right_auto? = auto_token?(styles["margin-right"] || shorthand_right)

    cond do
      left_auto? and right_auto? -> [{:align, :center} | options]
      left_auto? -> [{:align, :right} | options]
      true -> options
    end
  end

  defp cons_auto_margin_align(options, _styles), do: options

  defp parse_margin_horizontal_tokens(nil), do: {nil, nil}

  defp parse_margin_horizontal_tokens(value) when is_binary(value) do
    case tokenize_css_value(value) do
      [all] -> {all, all}
      [_v, h] -> {h, h}
      [_t, h, _b] -> {h, h}
      [_t, r, _b, l | _] -> {l, r}
      _ -> {nil, nil}
    end
  end

  defp auto_token?(nil), do: false
  defp auto_token?("auto"), do: true
  defp auto_token?(val) when is_binary(val), do: String.downcase(String.trim(val)) == "auto"

  defp cons_length_or_percent(options, _key, nil, _px_ratio), do: options

  defp cons_length_or_percent(options, key, value, px_ratio) when is_binary(value) do
    trimmed = String.trim(value)

    if String.ends_with?(trimmed, "%") do
      case parse_bare_float(String.trim_trailing(trimmed, "%")) do
        pct when is_number(pct) and pct > 0 -> [{key, {:percent, pct}} | options]
        _ -> options
      end
    else
      cons_length(options, key, trimmed, px_ratio)
    end
  end

  defp cons_text_indent(options, nil, _font_size, _px_ratio), do: options

  defp cons_text_indent(options, value, font_size, px_ratio) do
    maybe_cons(options, :text_indent, do_parse_length(value, font_size || 10.0, px_ratio))
  end

  defp cons_line_height(options, nil, _font_size, _px_ratio), do: options

  defp cons_line_height(options, value, font_size, px_ratio) do
    case parse_line_height_value(value, font_size, px_ratio) do
      nil -> options
      lh -> [{:line_height, lh} | options]
    end
  end

  defp parse_line_height_value(value, font_size, px_ratio) do
    case Float.parse(value) do
      {multiplier, ""} when multiplier > 0 and multiplier <= 4.0 ->
        multiplier * (font_size || 10.0)

      _ ->
        parse_line_height_trimmed(String.trim(value), font_size, px_ratio)
    end
  end

  defp parse_line_height_trimmed(trimmed, font_size, px_ratio) do
    case parse_bare_float(trimmed) do
      multiplier when is_number(multiplier) and multiplier > 0 and multiplier <= 4.0 ->
        multiplier * (font_size || 10.0)

      _ ->
        do_parse_length(trimmed, 10.0, px_ratio)
    end
  end

  defp cons_box_width(options, nil, display, _px_ratio) when is_binary(display) do
    if inline_block_display?(display), do: [{:width, :intrinsic} | options], else: options
  end

  defp cons_box_width(options, nil, _display, _px_ratio), do: options

  defp cons_box_width(options, value, _display, _px_ratio) when value in ["100%", "100.0%"],
    do: [{:width, :content} | options]

  defp cons_box_width(options, value, _display, px_ratio) do
    trimmed = String.trim(value)
    down = String.downcase(trimmed)

    cond do
      String.starts_with?(down, "calc(") ->
        maybe_cons(options, :width, parse_calc_width(down, px_ratio))

      String.ends_with?(trimmed, "%") ->
        case parse_bare_float(String.trim_trailing(trimmed, "%")) do
          pct when is_number(pct) and pct > 0 -> [{:width, {:percent, pct}} | options]
          _ -> options
        end

      true ->
        cons_length(options, :width, trimmed, px_ratio)
    end
  end

  defp cons_position_options(options, %{"position" => pos} = styles, px_ratio)
       when is_binary(pos) do
    if pos == "absolute" or String.downcase(String.trim(pos)) == "absolute" do
      [{:position, :absolute} | options]
      |> cons_length(:top, styles["top"], px_ratio)
      |> cons_length(:right, styles["right"], px_ratio)
      |> cons_length(:bottom, styles["bottom"], px_ratio)
      |> cons_length(:left, styles["left"], px_ratio)
    else
      options
    end
  end

  defp cons_position_options(options, _styles, _px_ratio), do: options

  defp cons_width(options, nil, nil, _px_ratio), do: options

  defp cons_width(options, nil, max_width, px_ratio),
    do: cons_single_width(options, max_width, px_ratio)

  defp cons_width(options, width, _max_width, px_ratio),
    do: cons_single_width(options, width, px_ratio)

  defp cons_single_width(options, value, _px_ratio) when value in ["100%", "100.0%"],
    do: [{:width, :content} | options]

  defp cons_single_width(options, "%" <> _value, _px_ratio), do: options

  defp cons_single_width(options, value, px_ratio) do
    if String.ends_with?(String.trim(value), "%"),
      do: options,
      else: cons_length(options, :width, value, px_ratio)
  end

  defp put_align_valign(options, styles) do
    if Map.has_key?(styles, "object-position") do
      options
      |> put_enum(:align, styles["text-align"], @text_align_values)
      |> put_enum(:valign, styles["vertical-align"], @valign_values)
    else
      options
      |> cons_enum(:align, styles["text-align"], @text_align_values)
      |> cons_enum(:valign, styles["vertical-align"], @valign_values)
    end
  end

  defp cons_enum(options, _key, nil, _values), do: options

  defp cons_enum(options, key, value, values) do
    resolved =
      case Map.fetch(values, value) do
        {:ok, v} -> v
        :error -> Map.get(values, value |> String.trim() |> String.downcase())
      end

    maybe_cons(options, key, resolved)
  end

  defp cons_text_decoration(options, nil), do: options

  defp cons_text_decoration(options, value) do
    down = String.downcase(value)

    options
    |> maybe_cons(:underline, if(String.contains?(down, "underline"), do: true, else: nil))
    |> maybe_cons(:strikethrough, if(String.contains?(down, "line-through"), do: true, else: nil))
  end

  defp cons_font(options, nil, _custom_fonts), do: options

  defp cons_font(options, value, custom_fonts) when map_size(custom_fonts) == 0 do
    cons_builtin_font(options, value)
  end

  defp cons_font(options, value, custom_fonts) do
    case match_custom_font(value, custom_fonts) do
      nil -> cons_builtin_font(options, value)
      font_name -> [{:font, font_name} | options]
    end
  end

  defp match_custom_font(value, custom_fonts) do
    value
    |> String.split(",")
    |> Enum.find_value(fn part ->
      candidate = part |> String.trim() |> strip_quotes() |> String.downcase()
      Map.get(custom_fonts, candidate)
    end)
  end

  defp cons_builtin_font(options, value)
       when value in [
              "Helvetica, sans-serif",
              "Helvetica,sans-serif",
              "Helvetica, Arial, sans-serif",
              "helvetica, sans-serif",
              "sans-serif",
              "Arial, sans-serif"
            ],
       do: [{:font, :helvetica} | options]

  defp cons_builtin_font(options, value)
       when value in ["Courier, monospace", "monospace", "courier, monospace"],
       do: [{:font, :courier} | options]

  defp cons_builtin_font(options, value) do
    maybe_cons(options, :font, match_font_family(String.downcase(value)))
  end

  defp cons_grid_col_span(options, nil), do: options

  defp cons_grid_col_span(options, value) when is_binary(value) do
    maybe_cons(options, :grid_col_span, parse_grid_span(value))
  end

  defp cons_grid_row_span(options, nil), do: options

  defp cons_grid_row_span(options, value) when is_binary(value) do
    maybe_cons(options, :grid_row_span, parse_grid_span(value))
  end

  defp cons_grid_area(options, nil), do: options

  defp cons_grid_area(options, value) when is_binary(value) do
    trimmed = String.trim(value)
    down = String.downcase(trimmed)

    if trimmed == "" or down in ["auto", "none"] or String.contains?(trimmed, "/") do
      options
    else
      [{:grid_area, trimmed} | options]
    end
  end

  defp cons_grid_row_heights(options, nil, _px_ratio), do: options

  defp cons_grid_row_heights(options, value, px_ratio) when is_binary(value) do
    trimmed = String.trim(value)

    if trimmed == "" or String.downcase(trimmed) == "none" do
      options
    else
      heights =
        trimmed
        |> expand_grid_repeat()
        |> tokenize_css_value()
        |> Enum.map(&parse_grid_row_track(&1, px_ratio))

      if heights == [], do: options, else: [{:row_heights, heights} | options]
    end
  end

  defp parse_grid_row_track(token, px_ratio) do
    down = token |> String.trim() |> String.downcase()

    if down in ["auto", "min-content", "max-content"] do
      :auto
    else
      do_parse_length(down, 10.0, px_ratio) || :auto
    end
  end

  defp cons_grid_areas(options, nil), do: options

  defp cons_grid_areas(options, value) when is_binary(value) do
    areas = parse_grid_template_areas(value)
    if map_size(areas) == 0, do: options, else: [{:grid_areas, areas} | options]
  end

  defp parse_grid_template_areas(value) do
    rows =
      Regex.scan(~r/"([^"]*)"|'([^']*)'/, value)
      |> Enum.map(fn
        [_, dq] -> dq
        [_, "", sq] -> sq
        _ -> ""
      end)

    bounds =
      rows
      |> Enum.with_index(1)
      |> Enum.reduce(%{}, &accumulate_grid_area_row/2)

    Map.new(bounds, fn {name, {r1, r2, c1, c2}} ->
      {name, {r1, c1, r2 - r1 + 1, c2 - c1 + 1}}
    end)
  end

  defp accumulate_grid_area_row({row_str, row_idx}, acc) do
    row_str
    |> String.split(~r/\s+/, trim: true)
    |> Enum.with_index(1)
    |> Enum.reduce(acc, &update_grid_area_cell(&1, row_idx, &2))
  end

  defp update_grid_area_cell({cell, col_idx}, row_idx, acc) do
    if dot_placeholder?(cell) do
      acc
    else
      Map.update(acc, cell, {row_idx, row_idx, col_idx, col_idx}, fn {r1, r2, c1, c2} ->
        {min(r1, row_idx), max(r2, row_idx), min(c1, col_idx), max(c2, col_idx)}
      end)
    end
  end

  defp dot_placeholder?(cell), do: String.match?(cell, ~r/^\.+$/)

  defp parse_grid_span(value) do
    down = String.downcase(String.trim(value))

    case Regex.run(~r/\bspan\s+(\d+)\b/, down, capture: :all_but_first) do
      [digits] -> parse_positive_int(digits)
      _ -> parse_grid_line_span(down)
    end
  end

  defp parse_grid_line_span(down) do
    case String.split(down, "/", parts: 2) do
      [start_s, end_s] ->
        with {s, ""} when s > 0 <- Integer.parse(String.trim(start_s)),
             {e, ""} when e > s <- Integer.parse(String.trim(end_s)) do
          e - s
        else
          _ -> nil
        end

      _ ->
        nil
    end
  end

  defp parse_positive_int(str) do
    case Integer.parse(str) do
      {n, ""} when n > 0 -> n
      _ -> nil
    end
  end

  defp cons_fit(options, "contain"), do: [{:fit, :contain} | options]
  defp cons_fit(options, "cover"), do: [{:fit, :cover} | options]
  defp cons_fit(options, "fill"), do: [{:fit, :fill} | options]
  defp cons_fit(options, _value), do: options

  defp cons_boolean(options, _key, nil, _truthy), do: options
  defp cons_boolean(options, key, value, truthy), do: [{key, value == truthy} | options]

  defp cons_integer(options, _key, nil), do: options

  defp cons_integer(options, key, value) do
    case Integer.parse(value) do
      {number, ""} when number > 0 -> [{key, number} | options]
      _ -> options
    end
  end

  defp put_color(options, _key, nil), do: options

  defp put_color(options, key, value) do
    maybe_put(options, key, parse_color(value))
  end

  defp put_length(options, _key, nil, _px_ratio), do: options

  defp put_length(options, key, value, px_ratio) do
    maybe_put(options, key, do_parse_length(value, 10.0, px_ratio))
  end

  defp put_first_length(options, _key, nil, _px_ratio), do: options

  defp put_first_length(options, key, value, px_ratio) do
    first =
      if :binary.match(value, " ") == :nomatch and :binary.match(value, "\t") == :nomatch do
        value
      else
        value |> tokenize_css_value() |> List.first()
      end

    maybe_put(options, key, do_parse_length(first, 10.0, px_ratio))
  end

  defp put_line_height(options, nil, _font_size, _px_ratio), do: options

  defp put_line_height(options, value, font_size, px_ratio) do
    maybe_put(options, :line_height, parse_line_height_value(value, font_size, px_ratio))
  end

  defp put_enum(options, _key, nil, _values), do: options

  defp put_enum(options, key, value, values) do
    resolved =
      case Map.fetch(values, value) do
        {:ok, v} -> v
        :error -> Map.get(values, value |> String.trim() |> String.downcase())
      end

    maybe_put(options, key, resolved)
  end

  defp maybe_put(options, _key, nil), do: options
  defp maybe_put(options, key, value), do: Keyword.put(options, key, value)

  defp maybe_put_map(map, _key, nil), do: map
  defp maybe_put_map(map, key, value), do: Map.put(map, key, value)

  defp rename_option(options, old, new) do
    case Keyword.pop(options, old) do
      {nil, remaining} -> remaining
      {value, remaining} -> Keyword.put(remaining, new, value)
    end
  end

  defp put_border_style(options, "none"), do: Keyword.put(options, :line_width, 0)
  defp put_border_style(options, _style), do: options

  defp match_font_family(family) do
    cond do
      courier_family?(family) -> :courier
      sans_family?(family) -> :helvetica
      serif_family?(family) -> :times_roman
      true -> nil
    end
  end

  defp courier_family?(family) do
    contains_substr?(family, "courier") or contains_substr?(family, "monospace")
  end

  defp sans_family?(family) do
    contains_substr?(family, "helvetica") or contains_substr?(family, "sans-serif") or
      contains_substr?(family, "arial") or contains_substr?(family, "inter") or
      contains_substr?(family, "system-ui")
  end

  defp serif_family?(family) do
    contains_substr?(family, "times") or contains_substr?(family, "serif")
  end

  defp contains_substr?(bin, sub), do: :binary.match(bin, sub) != :nomatch

  defp put_object_position(options, nil), do: options

  defp put_object_position(options, value) do
    words = String.split(String.downcase(value), ~r/\s+/, trim: true)

    options
    |> maybe_put(
      :align,
      Enum.find_value(
        words,
        &Map.get(%{"left" => :left, "center" => :center, "right" => :right}, &1)
      )
    )
    |> maybe_put(
      :valign,
      Enum.find_value(
        words,
        &Map.get(%{"top" => :top, "center" => :middle, "bottom" => :bottom}, &1)
      )
    )
  end
end
