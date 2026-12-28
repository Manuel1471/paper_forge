defmodule PaperForge.Import.CSS.Cascade do
  @moduledoc false

  alias PaperForge.Import.CSS.Properties
  alias PaperForge.Import.CSS.Selectors
  alias PaperForge.Import.CSS.Values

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

  # -- Public stylesheet & cascade entrypoints --

  @spec parse(binary(), keyword()) :: {:ok, list()} | {:error, term()}
  def parse(source, options \\ []) when is_binary(source) do
    strict? = Keyword.get(options, :strict, true)

    source
    |> String.replace(~r{/\*.*?\*/}s, "")
    |> parse_stylesheet_blocks(strict?)
  end

  @spec declarations(binary(), boolean()) :: {:ok, map()} | {:error, term()}
  def declarations(source, strict? \\ true) when is_binary(source) do
    case parse_declarations_layered(source, strict?) do
      {:ok, {normal, important}} -> {:ok, Map.merge(normal, important)}
      error -> error
    end
  end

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
      acc.needs_context? or chain != [] or Selectors.compound_needs_context?(subject)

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
    case Selectors.parse_selector(trimmed) do
      {:selector, subject, chain, nil} = ast ->
        has_non_root_vars? = acc.has_non_root_vars? or has_custom_properties?(decls)

        needs_context? =
          acc.needs_context? or chain != [] or Selectors.compound_needs_context?(subject)

        has_counters? = acc.has_counters? or has_counter_props?(decls)
        by_raw = Map.update(acc.by_raw, trimmed, decls, &fast_merge(&1, decls))
        compact = {:rule, ast, Selectors.selector_specificity(ast), decls, %{}, idx}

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
      {matched_normal, matched_important} =
        Selectors.collect_matched_styles_indexed(node, index, false)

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
    {matched_normal, matched_important} = Selectors.collect_matched_styles(node, rules, nil)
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
    {matched_normal, matched_important} =
      Selectors.collect_matched_styles_indexed(node, index, true)

    inherited_props = Properties.take_inheritable(inherited)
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
    inherited_props = Properties.take_inheritable(inherited)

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
        |> Selectors.collect_matching_bucket(bucket, node, pseudo)
        |> Selectors.sort_matched_rules()

      finalize_pseudo_styles(matching, index.root_vars, inherited)
    end
  end

  def pseudo_styles_for(node, pseudo, rules, inherited)
      when pseudo in [:before, :after] and is_list(rules) do
    matching = Selectors.matching_rules(node, rules, pseudo)
    finalize_pseudo_styles(matching, root_variables(rules), inherited)
  end

  defp finalize_pseudo_styles([], _root_vars, _inherited), do: nil

  defp finalize_pseudo_styles(matching, root_vars, inherited) do
    base_vars = fast_merge(root_vars, custom_properties(inherited))
    {matched_normal, matched_important} = Selectors.merge_matched_layers(matching)
    inherited_props = Properties.take_inheritable(inherited)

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

  defp normalize_pseudo_content(styles) do
    case Map.fetch(styles, "content") do
      {:ok, raw} ->
        trimmed = String.trim(raw)

        normalized =
          cond do
            String.downcase(trimmed) in ["none", "normal"] -> ""
            Values.contains_counter_expr?(trimmed) -> trimmed
            true -> Values.strip_quotes(trimmed)
          end

        Map.put(styles, "content", normalized)

      :error ->
        styles
    end
  end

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

  defp fast_merge(a, b) when map_size(a) == 0, do: b
  defp fast_merge(a, b) when map_size(b) == 0, do: a
  defp fast_merge(a, b), do: Map.merge(a, b)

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
    |> Values.split_top_level_commas()
    |> Enum.map(fn raw ->
      parsed = Selectors.parse_selector(raw)

      %{
        kind: :rule,
        raw: raw,
        ast: parsed,
        pseudo: Selectors.selector_pseudo(parsed),
        specificity: Selectors.selector_specificity(parsed),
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
      Properties.valid_property?(name) ->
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

  @spec resolve_style_vars(map(), map()) :: map()
  def resolve_style_vars(styles, vars) when map_size(vars) == 0, do: styles

  def resolve_style_vars(styles, vars) do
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
    case Values.extract_balanced_parens(rest, 1, []) do
      {:ok, inner, after_call} ->
        resolved = resolve_single_var(inner, vars, depth + 1)
        prefix <> resolved <> resolve_var_calls(after_call, vars, depth)

      :error ->
        prefix <> "var(" <> rest
    end
  end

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
end
