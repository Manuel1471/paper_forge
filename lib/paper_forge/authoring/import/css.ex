defmodule PaperForge.Import.CSS do
  @moduledoc """
  Validated CSS engine used by the HTML importer.

  Supports element, `.class`, `#id`, compound (`tag.class#id`), `:root`,
  `@page`, and comma-separated selectors with CSS specificity ordering
  (tag < class < id < inline style). Also supports CSS custom properties
  (`--var`) with `var(--name)` / `var(--name, fallback)` resolution, modern
  Flexbox and Grid declarations, gradients, shadows, per-side padding and
  borders, colors (`#RGB`, `#RRGGBB`, `rgb()`, `rgba()`, and named colors),
  and page-break controls without dynamic atom creation.
  """

  import Bitwise

  alias PaperForge.Color

  @properties MapSet.new(~w(
    color background background-color font-family font-size font-weight font-style
    text-align text-transform text-decoration vertical-align line-height letter-spacing
    padding padding-top padding-right padding-bottom padding-left
    margin margin-top margin-right margin-bottom margin-left
    border border-top border-right border-bottom border-left
    border-color border-width border-style border-radius border-collapse border-spacing
    box-shadow box-sizing opacity width min-width max-width height min-height max-height
    display visibility overflow white-space word-break overflow-wrap cursor table-layout
    flex flex-direction flex-wrap flex-grow flex-basis
    justify-content align-items gap row-gap column-gap grid-template-columns
    list-style list-style-type object-fit object-position hyphens widows orphans
    break-before break-after break-inside page-break-before page-break-after page-break-inside
    size
  ))

  @inheritable ~w(color font-family font-size font-weight font-style text-align line-height)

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

  @spec parse(binary(), keyword()) :: {:ok, list()} | {:error, term()}
  def parse(source, options \\ []) when is_binary(source) do
    strict? = Keyword.get(options, :strict, true)

    source
    |> String.replace(~r{/\*.*?\*/}s, "")
    |> then(&Regex.scan(~r/([^{}]+)\{([^{}]*)\}/, &1, capture: :all_but_first))
    |> Enum.reduce_while({:ok, []}, &parse_rule(&1, &2, strict?))
  end

  @spec declarations(binary(), boolean()) :: {:ok, map()} | {:error, term()}
  def declarations(source, strict? \\ true) when is_binary(source) do
    source
    |> String.split(";")
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.reduce_while({:ok, %{}}, &apply_declaration(&1, &2, strict?))
  end

  @doc "Extracts custom properties (`--*`) defined on `:root` rules."
  @spec root_variables(list()) :: map()
  def root_variables(rules) do
    Enum.reduce(rules, %{}, fn {selector, decls}, acc ->
      if String.trim(selector) == ":root" do
        Map.merge(acc, custom_properties(decls))
      else
        acc
      end
    end)
  end

  @doc "Extracts `PaperForge` page options (`:size`, `:orientation`, `:margins`) from `@page` rules."
  @spec page_options(list()) :: keyword()
  def page_options(rules) do
    vars = root_variables(rules)

    page_styles =
      rules
      |> Enum.reduce(%{}, fn {selector, decls}, acc ->
        if String.trim(selector) == "@page", do: Map.merge(acc, decls), else: acc
      end)
      |> resolve_style_vars(vars)

    []
    |> put_page_size(page_styles["size"])
    |> put_page_margins(page_styles)
  end

  @spec styles_for(map(), list(), map()) :: map()
  def styles_for(node, rules, inherited \\ %{}) do
    base_vars = Map.merge(root_variables(rules), custom_properties(inherited))

    matched =
      rules
      |> Enum.with_index()
      |> Enum.filter(fn {{selector, _decls}, _idx} -> matches?(node, selector) end)
      |> Enum.sort_by(fn {{selector, _decls}, idx} -> {specificity(selector), idx} end)
      |> Enum.reduce(%{}, fn {{_selector, decls}, _idx}, acc -> Map.merge(acc, decls) end)

    inline_styles =
      node.attrs
      |> Map.get("style", "")
      |> parse_inline_declarations()

    inherited_props = Map.take(inherited, @inheritable)

    merged =
      base_vars
      |> Map.merge(inherited_props)
      |> Map.merge(matched)
      |> Map.merge(inline_styles)

    resolve_style_vars(merged, custom_properties(merged))
  end

  @spec to_options(map()) :: keyword()
  def to_options(styles) do
    bg_value = styles["background-color"] || styles["background"]
    {margin_top, _mr, margin_bottom, _ml} = parse_margin_sides(styles)
    border = parse_border_shorthand(styles["border"])
    font_size = parse_length(styles["font-size"])

    []
    |> put_color(:color, styles["color"])
    |> put_color(:fill_color, bg_value)
    |> put_length(:size, styles["font-size"])
    |> maybe_put(:space_before, margin_top)
    |> maybe_put(:space_after, margin_bottom)
    |> put_width(styles["width"])
    |> put_max_width(styles["width"], styles["max-width"])
    |> put_length(:height, styles["height"])
    |> put_first_length(:padding, styles["padding"])
    |> put_line_height(styles["line-height"], font_size)
    |> maybe_put(:stroke_color, border[:color])
    |> maybe_put(:line_width, border[:width])
    |> put_color(:stroke_color, styles["border-color"])
    |> put_length(:line_width, styles["border-width"])
    |> put_border_style(styles["border-style"] || border[:style_raw])
    |> put_font(styles["font-family"])
    |> put_fit(styles["object-fit"])
    |> put_object_position(styles["object-position"])
    |> put_boolean(:hyphenate, styles["hyphens"], "auto")
    |> put_boolean(:keep_together, styles["break-inside"] || styles["page-break-inside"], "avoid")
    |> put_integer(:min_lines_at_top, styles["widows"])
    |> put_integer(:min_lines_at_bottom, styles["orphans"])
    |> put_enum(:weight, styles["font-weight"], @font_weight_values)
    |> put_enum(:style, styles["font-style"], @font_style_values)
    |> put_enum(:align, styles["text-align"], @text_align_values)
    |> put_enum(:valign, styles["vertical-align"], @valign_values)
    |> put_text_decoration(styles["text-decoration"])
  end

  @doc "Converts resolved CSS styles into `PaperForge.Flow.box/2` container options."
  @spec to_box_options(map()) :: keyword()
  def to_box_options(styles) do
    {margin_top, _mr, margin_bottom, _ml} = parse_margin_sides(styles)
    {gap, row_gap} = parse_gaps(styles)
    border = parse_border_shorthand(styles["border"])
    font_size = parse_length(styles["font-size"])

    [space_after: 0]
    |> put_box_background(styles["background"], styles["background-color"])
    |> put_box_padding(styles)
    |> maybe_put(:margin_top, margin_top)
    |> maybe_put(:margin_bottom, margin_bottom)
    |> put_box_border(border, styles)
    |> put_side_borders(styles)
    |> put_first_length(:border_radius, styles["border-radius"])
    |> put_box_shadow(styles["box-shadow"])
    |> put_opacity(styles["opacity"])
    |> put_box_width(styles["width"])
    |> put_length(:height, styles["height"])
    |> put_length(:min_height, styles["min-height"])
    |> put_color(:color, styles["color"])
    |> put_font(styles["font-family"])
    |> put_length(:size, styles["font-size"])
    |> put_line_height(styles["line-height"], font_size)
    |> put_boolean(:keep_together, styles["break-inside"] || styles["page-break-inside"], "avoid")
    |> maybe_put(:gap, gap)
    |> maybe_put(:row_gap, row_gap)
    |> put_flex_wrap(styles["flex-wrap"])
    |> put_enum(:justify, styles["justify-content"], @justify_values)
    |> put_enum(:valign, styles["align-items"], @align_items_values)
  end

  @doc "Parses `grid-template-columns` into `{column_count, column_widths | nil}`."
  @spec parse_grid_columns(binary() | nil) :: {pos_integer(), list() | nil}
  def parse_grid_columns(nil), do: {2, nil}

  def parse_grid_columns(value) when is_binary(value) do
    expanded = expand_grid_repeat(String.trim(value))
    tokens = String.split(expanded, ~r/\s+/, trim: true)

    case tokens do
      [] -> {2, nil}
      tracks -> build_grid_tracks(tracks)
    end
  end

  @doc "Parses a child's width or flex specification for parent row `column_widths`."
  @spec child_column_width(map()) :: term()
  def child_column_width(styles) do
    cond do
      is_binary(styles["width"]) -> parse_column_width_token(styles["width"])
      is_binary(styles["flex-basis"]) -> parse_column_width_token(styles["flex-basis"])
      is_binary(styles["flex"]) -> parse_flex_column_width(styles["flex"])
      true -> nil
    end
  end

  @doc "Returns `true` when styles contain visual box properties."
  @spec has_box_styling?(map()) :: boolean()
  def has_box_styling?(styles) do
    Enum.any?(
      ~w(
        background background-color border border-top border-right border-bottom border-left
        border-color border-width border-radius box-shadow opacity
        padding padding-top padding-right padding-bottom padding-left
        height min-height
        break-inside page-break-inside
      ),
      &Map.has_key?(styles, &1)
    )
  end

  @doc "Parses a CSS color string (`#RGB`, `#RRGGBB`, `rgb()`, `rgba()`, or named color)."
  @spec parse_color(binary() | nil) :: Color.t() | nil
  def parse_color(nil), do: nil

  def parse_color(value) when is_binary(value) do
    trimmed = value |> String.trim() |> String.downcase()
    parse_color_value(trimmed)
  end

  @doc "Parses a CSS length string (`px`, `pt`, `in`, `cm`, `mm`, `em`, `rem`, or `0`)."
  @spec parse_length(binary() | nil) :: float() | nil
  def parse_length(nil), do: nil

  def parse_length(value) when is_binary(value) do
    trimmed = value |> String.trim() |> String.downcase()
    parse_length_value(trimmed)
  end

  @doc "Parses a CSS border shorthand such as `1px solid #e2e8f0`."
  @spec parse_border_shorthand(binary() | nil) :: map()
  def parse_border_shorthand(nil), do: %{}

  def parse_border_shorthand(value) when is_binary(value) do
    trimmed = String.trim(value)

    if String.downcase(trimmed) == "none" do
      %{width: 0.0, style: :solid, style_raw: "none"}
    else
      trimmed
      |> tokenize_css_value()
      |> Enum.reduce(%{}, &apply_border_token/2)
    end
  end

  @doc false
  @spec selector_styles(list(), [binary()]) :: map()
  def selector_styles(rules, selectors) do
    vars = root_variables(rules)

    rules
    |> Enum.reduce(%{}, fn {selector, decls}, styles ->
      if String.trim(selector) in selectors,
        do: Map.merge(styles, decls),
        else: styles
    end)
    |> resolve_style_vars(vars)
  end

  @doc false
  @spec table_options(map(), map(), map(), map()) :: keyword()
  def table_options(table, header, cell, stripe) do
    to_options(table)
    |> rename_option(:fill_color, :body_fill_color)
    |> put_color(:stroke_color, table["border-color"])
    |> put_length(:line_width, table["border-width"])
    |> put_border_style(table["border-style"])
    |> put_color(:header_fill_color, background_value(header))
    |> put_color(:header_color, header["color"])
    |> put_color(:body_fill_color, background_value(cell))
    |> put_color(:stripe_fill_color, background_value(stripe))
    |> put_first_length(:padding, first_style([cell, header, table], "padding"))
    |> put_line_height(
      first_style([cell, header, table], "line-height"),
      parse_length(first_style([cell, table], "font-size"))
    )
    |> put_enum(:cell_align, first_style([cell, header], "text-align"), @text_align_values)
    |> put_enum(:cell_valign, first_style([cell, header], "vertical-align"), @valign_values)
  end

  defp background_value(styles), do: styles["background-color"] || styles["background"]

  defp first_style(style_maps, key) do
    Enum.find_value(style_maps, &Map.get(&1, key))
  end

  # -- Rule & declaration parsing --

  defp parse_rule([selectors, body], {:ok, rules}, strict?) do
    case declarations(body, strict?) do
      {:ok, decls} ->
        {:cont, {:ok, rules ++ selectors_with_declarations(selectors, decls)}}

      error ->
        {:halt, error}
    end
  end

  defp selectors_with_declarations(selectors, decls) do
    selectors
    |> String.split(",", trim: true)
    |> Enum.map(&{String.trim(&1), decls})
  end

  defp apply_declaration(declaration, {:ok, styles}, strict?) do
    case parse_declaration(declaration) do
      {:ok, "--" <> _ = name, value} ->
        {:cont, {:ok, Map.put(styles, name, value)}}

      {:ok, name, value} ->
        apply_standard_declaration(name, value, styles, strict?)

      error ->
        {:halt, error}
    end
  end

  defp apply_standard_declaration(name, value, styles, strict?) do
    cond do
      MapSet.member?(@properties, name) ->
        {:cont, {:ok, Map.put(styles, name, value)}}

      strict? ->
        {:halt, {:error, {:unsupported_css_property, name}}}

      true ->
        {:cont, {:ok, styles}}
    end
  end

  defp parse_declaration(declaration) do
    case String.split(declaration, ":", parts: 2) do
      [name, value] ->
        trimmed_name = String.trim(name)

        normalized =
          if String.starts_with?(trimmed_name, "--"),
            do: trimmed_name,
            else: String.downcase(trimmed_name)

        {:ok, normalized, String.trim(value)}

      _ ->
        {:error, {:invalid_css_declaration, String.trim(declaration)}}
    end
  end

  defp parse_inline_declarations(""), do: %{}

  defp parse_inline_declarations(inline) do
    case declarations(inline, false) do
      {:ok, styles} -> styles
      _ -> %{}
    end
  end

  # -- Custom properties & var() resolution --

  defp custom_properties(map) do
    Map.filter(map, fn {k, _v} -> String.starts_with?(k, "--") end)
  end

  defp resolve_style_vars(styles, vars) when map_size(vars) == 0, do: styles

  defp resolve_style_vars(styles, vars) do
    Map.new(styles, fn
      {"--" <> _ = k, v} -> {k, v}
      {k, v} -> {k, resolve_var_calls(v, vars, 0)}
    end)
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

  # -- Selector matching & specificity --

  defp matches?(_node, ":root"), do: false
  defp matches?(_node, "@" <> _), do: false
  defp matches?(_node, "*"), do: true

  defp matches?(node, selector) do
    trimmed = String.trim(selector)

    if trimmed == "" or String.contains?(trimmed, ":") or String.contains?(trimmed, " ") do
      false
    else
      matches_simple_selector?(node, trimmed)
    end
  end

  defp matches_simple_selector?(node, selector) do
    {tag_and_classes, id} =
      case String.split(selector, "#", parts: 2) do
        [left, right] -> {left, right}
        [left] -> {left, nil}
      end

    [tag | classes] = String.split(tag_and_classes, ".", trim: false)
    node_classes = String.split(Map.get(node.attrs, "class", ""), ~r/\s+/, trim: true)

    tag_matches? = tag == "" or node.tag == String.downcase(tag)
    classes_match? = Enum.all?(classes, &(&1 in node_classes))
    id_matches? = is_nil(id) or Map.get(node.attrs, "id") == id

    tag_matches? and classes_match? and id_matches?
  end

  defp specificity("*"), do: {0, 0, 0}

  defp specificity(selector) do
    trimmed = String.trim(selector)

    {tag_and_classes, id} =
      case String.split(trimmed, "#", parts: 2) do
        [left, right] -> {left, right}
        [left] -> {left, nil}
      end

    [tag | classes] = String.split(tag_and_classes, ".", trim: false)
    id_count = if(is_binary(id) and id != "", do: 1, else: 0)
    class_count = Enum.count(classes, &(&1 != ""))
    tag_count = if(tag != "" and tag != "*", do: 1, else: 0)
    {id_count, class_count, tag_count}
  end

  # -- @page extraction --

  defp put_page_size(options, nil), do: options

  defp put_page_size(options, value) do
    tokens = value |> String.downcase() |> String.split(~r/\s+/, trim: true)
    apply_page_size_tokens(options, tokens)
  end

  defp apply_page_size_tokens(options, [w_str, h_str]) do
    case {parse_length(w_str), parse_length(h_str)} do
      {w, h} when is_number(w) and is_number(h) and w > 0 and h > 0 ->
        Keyword.put(options, :size, {w, h})

      _ ->
        apply_named_page_tokens(options, [w_str, h_str])
    end
  end

  defp apply_page_size_tokens(options, tokens), do: apply_named_page_tokens(options, tokens)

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

  defp put_page_margins(options, styles) do
    {t, r, b, l} = parse_margin_sides(styles)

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
  defp parse_color_value("rgba(" <> rest), do: parse_rgba_fn(rest)

  defp parse_color_value(name) do
    case Map.fetch(@named_colors, name) do
      {:ok, {r, g, b}} -> Color.rgb255(r, g, b)
      :error -> nil
    end
  end

  defp parse_rgb_fn(rest) do
    parts =
      rest
      |> String.trim_trailing(")")
      |> String.split([",", " "], trim: true)

    with [rs, gs, bs] <- parts,
         {r, ""} <- Float.parse(rs),
         {g, ""} <- Float.parse(gs),
         {b, ""} <- Float.parse(bs) do
      Color.rgb255(clamp_byte(r), clamp_byte(g), clamp_byte(b))
    else
      _ -> nil
    end
  end

  defp parse_rgba_fn(rest) do
    parts =
      rest
      |> String.trim_trailing(")")
      |> String.split(",", trim: true)
      |> Enum.map(&String.trim/1)

    with [rs, gs, bs, _as] <- parts,
         {r, ""} <- Float.parse(rs),
         {g, ""} <- Float.parse(gs),
         {b, ""} <- Float.parse(bs) do
      Color.rgb255(clamp_byte(r), clamp_byte(g), clamp_byte(b))
    else
      _ -> nil
    end
  end

  defp parse_rgba_alpha("rgba(" <> rest) do
    parts =
      rest
      |> String.trim_trailing(")")
      |> String.split(",", trim: true)
      |> Enum.map(&String.trim/1)

    with [_, _, _, as] <- parts,
         {a, ""} <- Float.parse(as) do
      a |> max(0.0) |> min(1.0)
    else
      _ -> nil
    end
  end

  defp parse_rgba_alpha(_), do: nil

  defp clamp_byte(n), do: n |> round() |> max(0) |> min(255)

  defp put_box_background(options, background, bg_color) do
    value = background || bg_color

    if is_binary(value) and String.contains?(String.downcase(value), "linear-gradient(") do
      maybe_put(options, :background_gradient, parse_linear_gradient(value))
    else
      put_color(options, :background_color, bg_color || background)
    end
  end

  defp parse_linear_gradient(value) do
    case Regex.run(~r/linear-gradient\((.*)\)/is, value, capture: :all_but_first) do
      [inner] ->
        parts = split_top_level_commas(inner)
        build_gradient_spec(parts)

      _ ->
        nil
    end
  end

  defp build_gradient_spec([first | rest] = parts) do
    case parse_gradient_direction(first) do
      {:ok, direction} -> extract_gradient_stops(rest, direction)
      :none -> extract_gradient_stops(parts, :vertical)
    end
  end

  defp build_gradient_spec(_), do: nil

  defp parse_gradient_direction(token) do
    down = token |> String.trim() |> String.downcase()

    cond do
      down in ["to right", "to left", "90deg", "270deg", "45deg", "135deg"] ->
        {:ok, :horizontal}

      down in ["to bottom", "to top", "180deg", "0deg"] ->
        {:ok, :vertical}

      String.ends_with?(down, "deg") ->
        {:ok, :vertical}

      true ->
        :none
    end
  end

  defp extract_gradient_stops(stops, direction) do
    colors =
      stops
      |> Enum.map(&extract_stop_color/1)
      |> Enum.reject(&is_nil/1)

    case colors do
      [from_c | [_ | _] = rest] -> [from: from_c, to: List.last(rest), direction: direction]
      _ -> nil
    end
  end

  defp extract_stop_color(stop) do
    stop
    |> tokenize_css_value()
    |> Enum.find_value(&parse_color/1)
  end

  # -- Padding, margin, gaps, lengths --

  defp parse_length_value("0"), do: 0.0

  defp parse_length_value(trimmed) do
    cond do
      String.ends_with?(trimmed, "pt") -> parse_unit(trimmed, "pt", 1.0)
      String.ends_with?(trimmed, "px") -> parse_unit(trimmed, "px", 1.0)
      String.ends_with?(trimmed, "in") -> parse_unit(trimmed, "in", 72.0)
      String.ends_with?(trimmed, "cm") -> parse_unit(trimmed, "cm", 28.3464567)
      String.ends_with?(trimmed, "mm") -> parse_unit(trimmed, "mm", 2.83464567)
      String.ends_with?(trimmed, "rem") -> parse_unit(trimmed, "rem", 12.0)
      String.ends_with?(trimmed, "em") -> parse_unit(trimmed, "em", 12.0)
      true -> parse_bare_float(trimmed)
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

  defp parse_four_sides(nil), do: {nil, nil, nil, nil}

  defp parse_four_sides(value) when is_binary(value) do
    nums =
      value
      |> String.split(~r/\s+/, trim: true)
      |> Enum.map(&parse_length/1)
      |> Enum.reject(&is_nil/1)

    case nums do
      [all] -> {all, all, all, all}
      [v, h] -> {v, h, v, h}
      [t, h, b] -> {t, h, b, h}
      [t, r, b, l | _] -> {t, r, b, l}
      _ -> {nil, nil, nil, nil}
    end
  end

  defp parse_margin_sides(styles) do
    {st, sr, sb, sl} = parse_four_sides(styles["margin"])

    {
      parse_length(styles["margin-top"]) || st,
      parse_length(styles["margin-right"]) || sr,
      parse_length(styles["margin-bottom"]) || sb,
      parse_length(styles["margin-left"]) || sl
    }
  end

  defp put_box_padding(options, styles) do
    options =
      case parse_four_sides(styles["padding"]) do
        {nil, nil, nil, nil} -> options
        {v, v, v, v} -> Keyword.put(options, :padding, v)
        {v, h, v, h} -> Keyword.put(options, :padding, {v, h})
        {t, r, b, l} -> Keyword.put(options, :padding, {t, r, b, l})
      end

    options
    |> put_length(:padding_top, styles["padding-top"])
    |> put_length(:padding_right, styles["padding-right"])
    |> put_length(:padding_bottom, styles["padding-bottom"])
    |> put_length(:padding_left, styles["padding-left"])
  end

  defp parse_gaps(styles) do
    {shorthand_row, shorthand_col} =
      case styles["gap"] do
        nil ->
          {nil, nil}

        val ->
          nums =
            val
            |> String.split(~r/\s+/, trim: true)
            |> Enum.map(&parse_length/1)
            |> Enum.reject(&is_nil/1)

          case nums do
            [g] -> {g, g}
            [rg, cg | _] -> {rg, cg}
            _ -> {nil, nil}
          end
      end

    col_gap = parse_length(styles["column-gap"]) || shorthand_col
    row_gap = parse_length(styles["row-gap"]) || shorthand_row
    {col_gap, row_gap}
  end

  # -- Borders & shadows --

  defp apply_border_token(token, acc) do
    down = String.downcase(token)

    cond do
      Map.has_key?(@border_style_values, down) ->
        acc
        |> Map.put(:style, @border_style_values[down])
        |> Map.put(:style_raw, down)

      match?({:ok, _}, parse_nonneg_length(down)) ->
        {:ok, w} = parse_nonneg_length(down)
        Map.put(acc, :width, w)

      not is_nil(parse_color(token)) ->
        Map.put(acc, :color, parse_color(token))

      true ->
        acc
    end
  end

  defp parse_nonneg_length(str) do
    case parse_length_value(str) do
      n when is_number(n) and n >= 0 -> {:ok, n}
      _ -> :error
    end
  end

  defp put_box_border(options, border, styles) do
    style_val = styles["border-style"] || border[:style_raw]
    border_style = Map.get(@border_style_values, String.downcase(to_string(style_val || "")))

    options =
      options
      |> maybe_put(:border_width, border[:width])
      |> maybe_put(:border_color, border[:color])
      |> put_length(:border_width, styles["border-width"])
      |> put_color(:border_color, styles["border-color"])

    case border_style do
      :none -> Keyword.put(options, :border_width, 0)
      s when s in [:solid, :dashed, :dotted] -> Keyword.put(options, :border_style, s)
      _ -> options
    end
  end

  defp put_side_borders(options, styles) do
    Enum.reduce(
      [
        {"border-top", :border_top},
        {"border-right", :border_right},
        {"border-bottom", :border_bottom},
        {"border-left", :border_left}
      ],
      options,
      fn {css_key, opt_key}, acc ->
        case styles[css_key] do
          nil -> acc
          val -> maybe_put(acc, opt_key, build_side_border(val))
        end
      end
    )
  end

  defp build_side_border(val) do
    parsed = parse_border_shorthand(val)

    case parsed[:style] do
      :none ->
        [width: 0]

      style ->
        []
        |> maybe_put(:width, parsed[:width] || 1.0)
        |> maybe_put(:color, parsed[:color])
        |> maybe_put(:style, if(style in [:solid, :dashed, :dotted], do: style, else: :solid))
    end
  end

  defp put_box_shadow(options, nil), do: options

  defp put_box_shadow(options, value) do
    trimmed = String.trim(value)

    if String.downcase(trimmed) == "none" do
      options
    else
      maybe_put(options, :shadow, parse_box_shadow(trimmed))
    end
  end

  defp parse_box_shadow(value) do
    tokens = tokenize_css_value(value)

    {lengths, color_token} =
      Enum.reduce(tokens, {[], nil}, fn tok, {lens, col} ->
        case parse_length(tok) do
          n when is_number(n) -> {lens ++ [n], col}
          nil -> {lens, col || tok}
        end
      end)

    case lengths do
      [dx, dy | _] ->
        color = parse_color(color_token) || Color.black()
        opacity = parse_rgba_alpha(String.downcase(to_string(color_token || ""))) || 0.14
        [dx: dx, dy: dy, color: color, opacity: opacity]

      _ ->
        nil
    end
  end

  defp put_opacity(options, nil), do: options

  defp put_opacity(options, value) do
    case Float.parse(String.trim(value)) do
      {num, ""} -> Keyword.put(options, :opacity, num |> max(0.0) |> min(1.0))
      _ -> options
    end
  end

  # -- Grid & Flex helpers --

  defp expand_grid_repeat(value) do
    Regex.replace(~r/repeat\(\s*(\d+)\s*,\s*([^)]+)\)/i, value, fn _, count_str, track ->
      count = String.to_integer(count_str) |> max(1) |> min(64)
      List.duplicate(String.trim(track), count) |> Enum.join(" ")
    end)
  end

  defp build_grid_tracks(tracks) do
    count = length(tracks)
    parsed = Enum.map(tracks, &parse_grid_track/1)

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

  defp parse_grid_track(token) do
    down = String.downcase(String.trim(token))

    cond do
      String.ends_with?(down, "fr") ->
        case Float.parse(String.trim_trailing(down, "fr")) do
          {n, ""} when n > 0 -> {:fr, n}
          _ -> nil
        end

      String.ends_with?(down, "%") ->
        parse_percent_track(down)

      true ->
        parse_length(down)
    end
  end

  defp parse_percent_track(str) do
    case Float.parse(String.trim_trailing(str, "%")) do
      {pct, ""} when pct > 0 and pct <= 100 -> {:percent, pct}
      _ -> nil
    end
  end

  defp parse_column_width_token(val) do
    down = String.downcase(String.trim(val))

    cond do
      down in ["auto", "100%", "100.0%"] -> :fill
      String.ends_with?(down, "%") -> parse_percent_track(down)
      true -> parse_length(down)
    end
  end

  defp parse_flex_column_width(val) do
    case String.split(String.trim(val), ~r/\s+/, trim: true) do
      [grow] ->
        case Float.parse(grow) do
          {n, ""} when n > 0 -> {:fr, n}
          _ -> :fill
        end

      [_grow, _shrink, basis | _] ->
        parse_column_width_token(basis)

      _ ->
        :fill
    end
  end

  defp put_flex_wrap(options, "wrap"), do: Keyword.put(options, :flex_wrap, true)
  defp put_flex_wrap(options, "nowrap"), do: Keyword.put(options, :flex_wrap, false)
  defp put_flex_wrap(options, _), do: options

  # -- Tokenization helpers --

  defp tokenize_css_value(value) do
    value
    |> String.trim()
    |> do_tokenize(0, [], [])
    |> Enum.reverse()
    |> Enum.reject(&(&1 == ""))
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
    |> do_split_commas(0, [], [])
    |> Enum.reverse()
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
  end

  defp do_split_commas("", _depth, current, acc),
    do: [current |> Enum.reverse() |> IO.iodata_to_binary() | acc]

  defp do_split_commas("(" <> rest, depth, current, acc),
    do: do_split_commas(rest, depth + 1, ["(" | current], acc)

  defp do_split_commas(")" <> rest, depth, current, acc),
    do: do_split_commas(rest, max(depth - 1, 0), [")" | current], acc)

  defp do_split_commas("," <> rest, 0, current, acc) do
    part = current |> Enum.reverse() |> IO.iodata_to_binary()
    do_split_commas(rest, 0, [], [part | acc])
  end

  defp do_split_commas(<<ch::utf8, rest::binary>>, depth, current, acc),
    do: do_split_commas(rest, depth, [<<ch::utf8>> | current], acc)

  # -- Option builders --

  defp put_color(options, _key, nil), do: options

  defp put_color(options, key, value) do
    maybe_put(options, key, parse_color(value))
  end

  defp put_length(options, _key, nil), do: options

  defp put_length(options, key, value) do
    maybe_put(options, key, parse_length(value))
  end

  defp put_first_length(options, _key, nil), do: options

  defp put_first_length(options, key, value) do
    first = value |> String.split(~r/\s+/, trim: true) |> List.first()
    maybe_put(options, key, parse_length(first))
  end

  defp put_line_height(options, nil, _font_size), do: options

  defp put_line_height(options, value, font_size) do
    trimmed = String.trim(value)

    case parse_bare_float(trimmed) do
      multiplier when is_number(multiplier) and multiplier > 0 and multiplier <= 4.0 ->
        Keyword.put(options, :line_height, multiplier * (font_size || 10.0))

      _ ->
        put_length(options, :line_height, trimmed)
    end
  end

  defp put_box_width(options, nil), do: options

  defp put_box_width(options, value) when value in ["100%", "100.0%"],
    do: Keyword.put(options, :width, :content)

  defp put_box_width(options, value) do
    trimmed = String.trim(value)

    if String.ends_with?(trimmed, "%") do
      case parse_bare_float(String.trim_trailing(trimmed, "%")) do
        pct when is_number(pct) and pct > 0 -> Keyword.put(options, :width, {:percent, pct})
        _ -> options
      end
    else
      put_length(options, :width, trimmed)
    end
  end

  defp put_width(options, nil), do: options

  defp put_width(options, value) when value in ["100%", "100.0%"],
    do: Keyword.put(options, :width, :content)

  defp put_width(options, "%" <> _value), do: options

  defp put_width(options, value) do
    if String.ends_with?(String.trim(value), "%"),
      do: options,
      else: put_length(options, :width, value)
  end

  defp put_max_width(options, width, value) when not is_nil(width) or is_nil(value), do: options
  defp put_max_width(options, _width, value), do: put_width(options, value)

  defp put_enum(options, _key, nil, _values), do: options

  defp put_enum(options, key, value, values),
    do: maybe_put(options, key, values[String.downcase(String.trim(value))])

  defp maybe_put(options, _key, nil), do: options
  defp maybe_put(options, key, value), do: Keyword.put(options, key, value)

  defp rename_option(options, old, new) do
    case Keyword.pop(options, old) do
      {nil, remaining} -> remaining
      {value, remaining} -> Keyword.put(remaining, new, value)
    end
  end

  defp put_border_style(options, "none"), do: Keyword.put(options, :line_width, 0)
  defp put_border_style(options, _style), do: options

  defp put_text_decoration(options, nil), do: options

  defp put_text_decoration(options, value) do
    down = String.downcase(value)

    options
    |> maybe_put(:underline, if(String.contains?(down, "underline"), do: true, else: nil))
    |> maybe_put(:strikethrough, if(String.contains?(down, "line-through"), do: true, else: nil))
  end

  defp put_font(options, nil), do: options

  defp put_font(options, value) do
    family = value |> String.trim(~s("')) |> String.downcase()

    font =
      cond do
        Enum.any?(~w(courier monospace), &String.contains?(family, &1)) ->
          :courier

        Enum.any?(~w(helvetica sans-serif arial inter system-ui), &String.contains?(family, &1)) ->
          :helvetica

        Enum.any?(~w(times serif), &String.contains?(family, &1)) ->
          :times_roman

        true ->
          nil
      end

    maybe_put(options, :font, font)
  end

  defp put_fit(options, "contain"), do: Keyword.put(options, :fit, :contain)
  defp put_fit(options, "cover"), do: Keyword.put(options, :fit, :cover)
  defp put_fit(options, "fill"), do: Keyword.put(options, :fit, :fill)
  defp put_fit(options, _value), do: options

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

  defp put_boolean(options, _key, nil, _truthy), do: options
  defp put_boolean(options, key, value, truthy), do: Keyword.put(options, key, value == truthy)

  defp put_integer(options, _key, nil), do: options

  defp put_integer(options, key, value) do
    case Integer.parse(value) do
      {number, ""} when number > 0 -> Keyword.put(options, key, number)
      _ -> options
    end
  end
end
