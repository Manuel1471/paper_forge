defmodule PaperForge.Import.CSS.Properties do
  @moduledoc false

  alias PaperForge.Color
  alias PaperForge.Import.CSS.Colors
  alias PaperForge.Import.CSS.Layout
  alias PaperForge.Import.CSS.Values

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

  # -- Whitelist & inheritance --

  @spec valid_property?(binary()) :: boolean()
  def valid_property?(name), do: MapSet.member?(@properties, name)

  @spec non_visual_web_properties() :: [binary()]
  def non_visual_web_properties, do: @non_visual_web_properties

  @spec take_inheritable(map()) :: map()
  def take_inheritable(inherited) when map_size(inherited) == 0, do: %{}
  def take_inheritable(inherited), do: Map.take(inherited, @inheritable)

  # -- Public option conversions --

  @spec to_options(map(), keyword()) :: keyword()
  def to_options(styles, options \\ [])
  def to_options(styles, _options) when map_size(styles) == 0, do: []

  def to_options(styles, options) do
    px_ratio = Values.extract_px_ratio(options)
    custom_fonts = Keyword.get(options, :custom_fonts, %{})
    bg_value = :maps.get("background-color", styles, nil) || :maps.get("background", styles, nil)
    {margin_top, margin_bottom} = Values.parse_vertical_margins(styles, px_ratio)
    font_size = Values.do_parse_length(:maps.get("font-size", styles, nil), 10.0, px_ratio)

    []
    |> cons_color(:color, :maps.get("color", styles, nil))
    |> cons_color(:fill_color, bg_value)
    |> maybe_cons(:size, font_size)
    |> maybe_cons(:space_before, margin_top)
    |> maybe_cons(:space_after, margin_bottom)
    |> cons_width(:maps.get("width", styles, nil), :maps.get("max-width", styles, nil), px_ratio)
    |> cons_length(:height, :maps.get("height", styles, nil), px_ratio)
    |> cons_first_length(:padding, :maps.get("padding", styles, nil), px_ratio)
    |> cons_line_height(:maps.get("line-height", styles, nil), font_size, px_ratio)
    |> cons_options_border(styles, px_ratio)
    |> cons_font(:maps.get("font-family", styles, nil), custom_fonts)
    |> cons_fit(:maps.get("object-fit", styles, nil))
    |> put_object_position(:maps.get("object-position", styles, nil))
    |> cons_boolean(:hyphenate, :maps.get("hyphens", styles, nil), "auto")
    |> cons_boolean(
      :keep_together,
      :maps.get("break-inside", styles, nil) || :maps.get("page-break-inside", styles, nil),
      "avoid"
    )
    |> cons_integer(:min_lines_at_top, :maps.get("widows", styles, nil))
    |> cons_integer(:min_lines_at_bottom, :maps.get("orphans", styles, nil))
    |> cons_enum(:weight, :maps.get("font-weight", styles, nil), @font_weight_values)
    |> cons_enum(:style, :maps.get("font-style", styles, nil), @font_style_values)
    |> put_align_valign(styles)
    |> cons_text_decoration(:maps.get("text-decoration", styles, nil))
    |> cons_enum(:text_overflow, :maps.get("text-overflow", styles, nil), @text_overflow_values)
    |> cons_length(:word_spacing, :maps.get("word-spacing", styles, nil), px_ratio)
    |> cons_enum(:white_space, :maps.get("white-space", styles, nil), @white_space_values)
    |> cons_text_indent(:maps.get("text-indent", styles, nil), font_size, px_ratio)
    |> cons_grid_col_span(:maps.get("grid-column", styles, nil))
  end

  @spec inline_options(map(), keyword()) :: keyword()
  def inline_options(styles, options \\ [])
  def inline_options(styles, _options) when map_size(styles) == 0, do: []

  def inline_options(styles, options) do
    px_ratio = Values.extract_px_ratio(options)
    custom_fonts = Keyword.get(options, :custom_fonts, %{})

    []
    |> cons_color(:color, :maps.get("color", styles, nil))
    |> cons_length(:size, :maps.get("font-size", styles, nil), px_ratio)
    |> cons_font(:maps.get("font-family", styles, nil), custom_fonts)
    |> cons_enum(:weight, :maps.get("font-weight", styles, nil), @font_weight_values)
    |> cons_enum(:style, :maps.get("font-style", styles, nil), @font_style_values)
    |> cons_text_decoration(:maps.get("text-decoration", styles, nil))
    |> cons_color(
      :background_color,
      :maps.get("background-color", styles, nil) || :maps.get("background", styles, nil)
    )
  end

  @spec vertical_margins(map(), keyword()) :: {float() | nil, float() | nil}
  def vertical_margins(styles, options \\ [])
  def vertical_margins(styles, _options) when map_size(styles) == 0, do: {nil, nil}

  def vertical_margins(styles, options),
    do: Values.parse_vertical_margins(styles, Values.extract_px_ratio(options))

  @spec to_box_options(map(), keyword()) :: keyword()
  def to_box_options(styles, options \\ [])
  def to_box_options(styles, _options) when map_size(styles) == 0, do: [space_after: 0]

  def to_box_options(styles, options) do
    px_ratio = Values.extract_px_ratio(options)
    custom_fonts = Keyword.get(options, :custom_fonts, %{})
    {margin_top, margin_bottom} = Values.parse_vertical_margins(styles, px_ratio)
    {gap, row_gap} = Values.parse_gaps(styles, px_ratio)
    font_size = Values.do_parse_length(:maps.get("font-size", styles, nil), 10.0, px_ratio)

    [space_after: 0]
    |> cons_box_background(styles)
    |> cons_enum(
      :background_size,
      :maps.get("background-size", styles, nil),
      @background_size_values
    )
    |> cons_background_position(:maps.get("background-position", styles, nil))
    |> cons_box_padding(styles, px_ratio)
    |> maybe_cons(:margin_top, margin_top)
    |> maybe_cons(:margin_bottom, margin_bottom)
    |> cons_auto_margin_align(styles)
    |> cons_box_border(styles, px_ratio)
    |> cons_side_borders(styles, px_ratio)
    |> cons_border_radius(styles, px_ratio)
    |> cons_box_shadow(:maps.get("box-shadow", styles, nil), px_ratio)
    |> cons_opacity(:maps.get("opacity", styles, nil))
    |> cons_transform_rotate(:maps.get("transform", styles, nil))
    |> cons_box_width(
      :maps.get("width", styles, nil),
      :maps.get("display", styles, nil),
      px_ratio
    )
    |> cons_length_or_percent(:min_width, :maps.get("min-width", styles, nil), px_ratio)
    |> cons_length_or_percent(:max_width, :maps.get("max-width", styles, nil), px_ratio)
    |> cons_position_options(styles, px_ratio)
    |> cons_length(:height, :maps.get("height", styles, nil), px_ratio)
    |> cons_length(:min_height, :maps.get("min-height", styles, nil), px_ratio)
    |> cons_length(:max_height, :maps.get("max-height", styles, nil), px_ratio)
    |> cons_enum(:overflow, :maps.get("overflow", styles, nil), @overflow_values)
    |> cons_enum(:text_overflow, :maps.get("text-overflow", styles, nil), @text_overflow_values)
    |> cons_enum(:white_space, :maps.get("white-space", styles, nil), @white_space_values)
    |> cons_color(:color, :maps.get("color", styles, nil))
    |> cons_font(:maps.get("font-family", styles, nil), custom_fonts)
    |> maybe_cons(:size, font_size)
    |> cons_line_height(:maps.get("line-height", styles, nil), font_size, px_ratio)
    |> cons_boolean(
      :keep_together,
      :maps.get("break-inside", styles, nil) || :maps.get("page-break-inside", styles, nil),
      "avoid"
    )
    |> maybe_cons(:gap, gap)
    |> maybe_cons(:row_gap, row_gap)
    |> cons_flex_wrap(:maps.get("flex-wrap", styles, nil))
    |> cons_enum(:justify, :maps.get("justify-content", styles, nil), @justify_values)
    |> cons_enum(:valign, :maps.get("align-items", styles, nil), @align_items_values)
    |> cons_enum(:align_self, :maps.get("align-self", styles, nil), @align_self_values)
    |> cons_grid_col_span(:maps.get("grid-column", styles, nil))
    |> cons_grid_row_span(:maps.get("grid-row", styles, nil))
    |> cons_grid_area(:maps.get("grid-area", styles, nil))
    |> cons_grid_row_heights(:maps.get("grid-template-rows", styles, nil), px_ratio)
    |> cons_grid_areas(:maps.get("grid-template-areas", styles, nil))
  end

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

  @spec table_options(map(), map(), map(), map(), keyword()) :: keyword()
  def table_options(table, header, cell, stripe, options \\ []) do
    px_ratio = Values.extract_px_ratio(options)

    to_options(table, options)
    |> rename_option(:fill_color, :body_fill_color)
    |> put_color(:stroke_color, :maps.get("border-color", table, nil))
    |> put_length(:line_width, :maps.get("border-width", table, nil), px_ratio)
    |> put_border_style(:maps.get("border-style", table, nil))
    |> put_first_length(:border_spacing, :maps.get("border-spacing", table, nil), px_ratio)
    |> put_color(:header_fill_color, background_value(header))
    |> put_color(:header_color, :maps.get("color", header, nil))
    |> put_color(:body_fill_color, background_value(cell))
    |> put_color(:stripe_fill_color, background_value(stripe))
    |> put_first_length(:padding, first_style([cell, header, table], "padding"), px_ratio)
    |> put_line_height(
      first_style([cell, header, table], "line-height"),
      Values.do_parse_length(first_style([cell, table], "font-size"), 10.0, px_ratio),
      px_ratio
    )
    |> put_enum(:cell_align, first_style([cell, header], "text-align"), @text_align_values)
    |> put_enum(:cell_valign, first_style([cell, header], "vertical-align"), @valign_values)
  end

  defp background_value(styles),
    do: :maps.get("background-color", styles, nil) || :maps.get("background", styles, nil)

  defp first_style(style_maps, key) do
    Enum.find_value(style_maps, &Map.get(&1, key))
  end

  # -- Borders & shadows --

  @spec parse_border_shorthand(binary() | nil, keyword()) :: map()
  def parse_border_shorthand(value, options \\ [])
  def parse_border_shorthand(nil, _options), do: %{}

  def parse_border_shorthand(value, options) when is_binary(value) do
    px_ratio = Values.extract_px_ratio(options)
    trimmed = String.trim(value)

    if String.downcase(trimmed) == "none" do
      %{width: 0.0, style: :solid, style_raw: "none"}
    else
      trimmed
      |> Values.tokenize_css_value()
      |> Enum.reduce(%{}, &apply_border_token(&1, &2, px_ratio))
    end
  end

  defp apply_border_token(token, acc, px_ratio) do
    case Map.fetch(@border_style_values, token) do
      {:ok, style} ->
        acc |> Map.put(:style, style) |> Map.put(:style_raw, token)

      :error ->
        apply_border_non_exact_token(token, acc, px_ratio)
    end
  end

  defp apply_border_non_exact_token(token, acc, px_ratio) do
    case Values.do_parse_length(token, 10.0, px_ratio) do
      w when is_number(w) and w >= 0 ->
        Map.put(acc, :width, w)

      _ ->
        apply_border_color_or_style(token, acc)
    end
  end

  defp apply_border_color_or_style(token, acc) do
    case Colors.parse_color(token) do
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
    raw_border = :maps.get("border", styles, nil)
    border_color = :maps.get("border-color", styles, nil)
    border_width = :maps.get("border-width", styles, nil)
    border_style = :maps.get("border-style", styles, nil)

    if is_nil(raw_border) and is_nil(border_color) and is_nil(border_width) and
         is_nil(border_style) do
      options
    else
      border = parse_border_shorthand(raw_border, css_px_ratio: px_ratio)
      stroke = Colors.parse_color(border_color) || border[:color]
      style_raw = border_style || border[:style_raw]

      line_width =
        if style_raw == "none",
          do: 0,
          else: Values.do_parse_length(border_width, 10.0, px_ratio) || border[:width]

      options
      |> maybe_cons(:stroke_color, stroke)
      |> maybe_cons(:line_width, line_width)
    end
  end

  defp cons_box_border(options, styles, px_ratio) do
    raw_border = :maps.get("border", styles, nil)
    style_val = :maps.get("border-style", styles, nil)
    width_val = :maps.get("border-width", styles, nil)
    color_val = :maps.get("border-color", styles, nil)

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
        else: Values.do_parse_length(width_val, 10.0, px_ratio) || border[:width]

    color = Colors.parse_color(color_val) || border[:color]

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
    |> maybe_cons_side_border(:border_top, :maps.get("border-top", styles, nil), px_ratio)
    |> maybe_cons_side_border(:border_right, :maps.get("border-right", styles, nil), px_ratio)
    |> maybe_cons_side_border(:border_bottom, :maps.get("border-bottom", styles, nil), px_ratio)
    |> maybe_cons_side_border(:border_left, :maps.get("border-left", styles, nil), px_ratio)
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
    tokens = Values.tokenize_css_value(value)

    {lengths_rev, color_token} =
      Enum.reduce(tokens, {[], nil}, fn tok, {lens, col} ->
        case Values.do_parse_length(tok, 10.0, px_ratio) do
          n when is_number(n) -> {[n | lens], col}
          nil -> {lens, col || tok}
        end
      end)

    case Enum.reverse(lengths_rev) do
      [dx, dy | _] ->
        color = Colors.parse_color(color_token) || Color.black()
        opacity = Colors.parse_rgba_alpha(String.downcase(to_string(color_token || ""))) || 0.14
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
      [angle_str] -> Values.parse_angle_degrees(String.downcase(String.trim(angle_str)))
      _ -> nil
    end
  end

  defp cons_flex_wrap(options, "wrap"), do: [{:flex_wrap, true} | options]
  defp cons_flex_wrap(options, "nowrap"), do: [{:flex_wrap, false} | options]
  defp cons_flex_wrap(options, _), do: options

  # -- Option builders --

  defp maybe_cons(options, _key, nil), do: options
  defp maybe_cons(options, key, value), do: [{key, value} | options]

  defp cons_color(options, _key, nil), do: options
  defp cons_color(options, key, value), do: maybe_cons(options, key, Colors.parse_color(value))

  defp cons_length(options, _key, nil, _px_ratio), do: options

  defp cons_length(options, key, value, px_ratio),
    do: maybe_cons(options, key, Values.do_parse_length(value, 10.0, px_ratio))

  defp cons_first_length(options, _key, nil, _px_ratio), do: options

  defp cons_first_length(options, key, value, px_ratio) do
    maybe_cons(options, key, Values.parse_first_length(value, px_ratio))
  end

  defp cons_box_background(options, styles) do
    background = :maps.get("background", styles, nil)
    bg_color = :maps.get("background-color", styles, nil)
    bg_image = :maps.get("background-image", styles, nil)

    cons_bg_image_or_gradient(options, bg_image, background, bg_color)
  end

  defp cons_bg_image_or_gradient(options, nil, nil, nil), do: options

  defp cons_bg_image_or_gradient(options, bg_image, background, bg_color) do
    image_src = bg_image || background
    url = Colors.extract_bg_url(image_src)
    gradient = if is_nil(url), do: Colors.parse_gradient(image_src), else: nil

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

  defp cons_box_padding(options, styles, px_ratio) do
    options =
      case :maps.get("padding", styles, nil) do
        nil -> options
        pad -> cons_padding_shorthand(options, pad, px_ratio)
      end

    options
    |> cons_length(:padding_top, :maps.get("padding-top", styles, nil), px_ratio)
    |> cons_length(:padding_right, :maps.get("padding-right", styles, nil), px_ratio)
    |> cons_length(:padding_bottom, :maps.get("padding-bottom", styles, nil), px_ratio)
    |> cons_length(:padding_left, :maps.get("padding-left", styles, nil), px_ratio)
  end

  defp cons_padding_shorthand(options, pad, px_ratio) do
    case Values.parse_four_sides(pad, px_ratio) do
      {nil, nil, nil, nil} -> options
      {v, v, v, v} -> [{:padding, v} | options]
      {v, h, v, h} -> [{:padding, {v, h}} | options]
      {t, r, b, l} -> [{:padding, {t, r, b, l}} | options]
    end
  end

  defp cons_border_radius(options, styles, px_ratio) do
    {base_tl, base_tr, base_br, base_bl} =
      Values.parse_border_radius_shorthand(:maps.get("border-radius", styles, nil), px_ratio)

    corners = [
      corner_radius(:maps.get("border-top-left-radius", styles, nil), base_tl, px_ratio),
      corner_radius(:maps.get("border-top-right-radius", styles, nil), base_tr, px_ratio),
      corner_radius(:maps.get("border-bottom-right-radius", styles, nil), base_br, px_ratio),
      corner_radius(:maps.get("border-bottom-left-radius", styles, nil), base_bl, px_ratio)
    ]

    if Enum.all?(corners, &is_nil/1) do
      options
    else
      [tl, tr, br, bl] = Enum.map(corners, &(&1 || 0.0))
      finalize_border_radius(options, tl, tr, br, bl)
    end
  end

  defp corner_radius(nil, base, _px_ratio), do: base

  defp corner_radius(value, base, px_ratio),
    do: Values.parse_first_length(value, px_ratio) || base

  defp finalize_border_radius(options, r, r, r, r), do: [{:border_radius, r} | options]

  defp finalize_border_radius(options, tl, tr, br, bl),
    do: [{:border_radius, {tl, tr, br, bl}} | options]

  defp cons_auto_margin_align(options, styles)
       when is_map_key(styles, "margin") or is_map_key(styles, "margin-left") or
              is_map_key(styles, "margin-right") do
    {shorthand_left, shorthand_right} =
      Values.parse_margin_horizontal_tokens(:maps.get("margin", styles, nil))

    left_auto? = auto_token?(:maps.get("margin-left", styles, nil) || shorthand_left)
    right_auto? = auto_token?(:maps.get("margin-right", styles, nil) || shorthand_right)

    cond do
      left_auto? and right_auto? -> [{:align, :center} | options]
      left_auto? -> [{:align, :right} | options]
      true -> options
    end
  end

  defp cons_auto_margin_align(options, _styles), do: options

  defp auto_token?(nil), do: false
  defp auto_token?("auto"), do: true
  defp auto_token?(val) when is_binary(val), do: String.downcase(String.trim(val)) == "auto"

  defp cons_length_or_percent(options, _key, nil, _px_ratio), do: options

  defp cons_length_or_percent(options, key, value, px_ratio) when is_binary(value) do
    trimmed = String.trim(value)

    if String.ends_with?(trimmed, "%") do
      case Values.parse_bare_float(String.trim_trailing(trimmed, "%")) do
        pct when is_number(pct) and pct > 0 -> [{key, {:percent, pct}} | options]
        _ -> options
      end
    else
      cons_length(options, key, trimmed, px_ratio)
    end
  end

  defp cons_text_indent(options, nil, _font_size, _px_ratio), do: options

  defp cons_text_indent(options, value, font_size, px_ratio) do
    maybe_cons(options, :text_indent, Values.do_parse_length(value, font_size || 10.0, px_ratio))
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
    case Values.parse_bare_float(trimmed) do
      multiplier when is_number(multiplier) and multiplier > 0 and multiplier <= 4.0 ->
        multiplier * (font_size || 10.0)

      _ ->
        Values.do_parse_length(trimmed, 10.0, px_ratio)
    end
  end

  defp cons_box_width(options, nil, display, _px_ratio) when is_binary(display) do
    if Layout.inline_block_display?(display), do: [{:width, :intrinsic} | options], else: options
  end

  defp cons_box_width(options, nil, _display, _px_ratio), do: options

  defp cons_box_width(options, value, _display, _px_ratio) when value in ["100%", "100.0%"],
    do: [{:width, :content} | options]

  defp cons_box_width(options, value, _display, px_ratio) do
    trimmed = String.trim(value)
    down = String.downcase(trimmed)

    cond do
      String.starts_with?(down, "calc(") ->
        maybe_cons(options, :width, Values.parse_calc_width(down, px_ratio))

      String.ends_with?(trimmed, "%") ->
        case Values.parse_bare_float(String.trim_trailing(trimmed, "%")) do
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
      |> cons_length(:top, :maps.get("top", styles, nil), px_ratio)
      |> cons_length(:right, :maps.get("right", styles, nil), px_ratio)
      |> cons_length(:bottom, :maps.get("bottom", styles, nil), px_ratio)
      |> cons_length(:left, :maps.get("left", styles, nil), px_ratio)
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
      |> put_enum(:align, :maps.get("text-align", styles, nil), @text_align_values)
      |> put_enum(:valign, :maps.get("vertical-align", styles, nil), @valign_values)
    else
      options
      |> cons_enum(:align, :maps.get("text-align", styles, nil), @text_align_values)
      |> cons_enum(:valign, :maps.get("vertical-align", styles, nil), @valign_values)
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
      candidate = part |> String.trim() |> Values.strip_quotes() |> String.downcase()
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
    maybe_cons(options, :grid_col_span, Layout.parse_grid_span(value))
  end

  defp cons_grid_row_span(options, nil), do: options

  defp cons_grid_row_span(options, value) when is_binary(value) do
    maybe_cons(options, :grid_row_span, Layout.parse_grid_span(value))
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
        |> Layout.expand_grid_repeat()
        |> Values.tokenize_css_value()
        |> Enum.map(&Layout.parse_grid_row_track(&1, px_ratio))

      if heights == [], do: options, else: [{:row_heights, heights} | options]
    end
  end

  defp cons_grid_areas(options, nil), do: options

  defp cons_grid_areas(options, value) when is_binary(value) do
    areas = Layout.parse_grid_template_areas(value)
    if map_size(areas) == 0, do: options, else: [{:grid_areas, areas} | options]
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
    maybe_put(options, key, Colors.parse_color(value))
  end

  defp put_length(options, _key, nil, _px_ratio), do: options

  defp put_length(options, key, value, px_ratio) do
    maybe_put(options, key, Values.do_parse_length(value, 10.0, px_ratio))
  end

  defp put_first_length(options, _key, nil, _px_ratio), do: options

  defp put_first_length(options, key, value, px_ratio) do
    maybe_put(options, key, Values.parse_first_length(value, px_ratio))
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
