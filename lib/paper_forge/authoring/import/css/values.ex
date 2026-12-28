defmodule PaperForge.Import.CSS.Values do
  @moduledoc false

  @fixed_length_units [
    {"pt", 1.0},
    {"in", 72.0},
    {"cm", 28.3464567},
    {"mm", 2.83464567},
    {"rem", 10.0},
    {"vw", 5.9528},
    {"vh", 8.4189}
  ]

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

  @spec parse_angle_degrees(binary()) :: float() | nil
  def parse_angle_degrees("0"), do: 0.0

  def parse_angle_degrees(down) do
    cond do
      String.ends_with?(down, "deg") -> parse_unit(down, "deg", 1.0)
      String.ends_with?(down, "rad") -> parse_unit(down, "rad", 180.0 / :math.pi())
      String.ends_with?(down, "turn") -> parse_unit(down, "turn", 360.0)
      true -> nil
    end
  end

  # -- Lengths, calc(), min(), max(), clamp() & shorthands --

  @spec extract_px_ratio(keyword()) :: float()
  def extract_px_ratio(options) do
    case Keyword.get(options, :css_px_ratio, 0.75) do
      ratio when is_number(ratio) and ratio > 0 -> ratio * 1.0
      _ -> 0.75
    end
  end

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
    do_parse_length(value, base_font_size, 0.75)
  end

  def parse_length(value, options) when is_binary(value) and is_list(options) do
    base = Keyword.get(options, :base_font_size, 10.0)
    px_ratio = extract_px_ratio(options)
    do_parse_length(value, base, px_ratio)
  end

  @spec do_parse_length(binary() | nil, number(), float()) :: float() | nil
  def do_parse_length(nil, _base, _px_ratio), do: nil
  def do_parse_length("0", _base, _px_ratio), do: 0.0
  def do_parse_length("0px", _base, _px_ratio), do: 0.0
  def do_parse_length("0pt", _base, _px_ratio), do: 0.0
  def do_parse_length("auto", _base, _px_ratio), do: nil
  def do_parse_length("none", _base, _px_ratio), do: nil

  def do_parse_length(value, base_font_size, px_ratio) when is_binary(value) do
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

  @spec parse_calc_width(binary(), float()) ::
          float() | {:percent, float()} | {:calc, float(), float()} | nil
  def parse_calc_width(trimmed, px_ratio) do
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

  @spec parse_bare_float(binary()) :: float() | nil
  def parse_bare_float(str) do
    case Float.parse(str) do
      {num, ""} -> num
      _ -> nil
    end
  end

  @spec parse_positive_float(binary() | nil) :: float() | nil
  def parse_positive_float(nil), do: nil

  def parse_positive_float(val) when is_binary(val) do
    case Float.parse(String.trim(val)) do
      {n, ""} when n > 0 -> n
      _ -> nil
    end
  end

  @spec parse_positive_length(binary(), float()) :: float() | nil
  def parse_positive_length(down, px_ratio) do
    case do_parse_length(down, 10.0, px_ratio) do
      n when is_number(n) and n > 0 -> n * 1.0
      _ -> nil
    end
  end

  @spec parse_percent_track(binary()) :: {:percent, float()} | nil
  def parse_percent_track(str) do
    case Float.parse(String.trim_trailing(str, "%")) do
      {pct, ""} when pct > 0 and pct <= 100 -> {:percent, pct}
      _ -> nil
    end
  end

  @spec parse_first_length(binary(), float()) :: float() | nil
  def parse_first_length(value, px_ratio) do
    first =
      if :binary.match(value, " ") == :nomatch and :binary.match(value, "\t") == :nomatch do
        value
      else
        value |> tokenize_css_value() |> List.first()
      end

    do_parse_length(first, 10.0, px_ratio)
  end

  @spec parse_four_sides(binary() | nil, float()) ::
          {float() | nil, float() | nil, float() | nil, float() | nil}
  def parse_four_sides(nil, _px_ratio), do: {nil, nil, nil, nil}

  def parse_four_sides(value, px_ratio) when is_binary(value) do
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

  @spec parse_vertical_margins(map(), float()) :: {float() | nil, float() | nil}
  def parse_vertical_margins(styles, px_ratio) do
    case :maps.get("margin", styles, nil) do
      nil ->
        {do_parse_length(:maps.get("margin-top", styles, nil), 10.0, px_ratio),
         do_parse_length(:maps.get("margin-bottom", styles, nil), 10.0, px_ratio)}

      shorthand ->
        {st, _sr, sb, _sl} = parse_four_sides(shorthand, px_ratio)

        {do_parse_length(:maps.get("margin-top", styles, nil), 10.0, px_ratio) || st,
         do_parse_length(:maps.get("margin-bottom", styles, nil), 10.0, px_ratio) || sb}
    end
  end

  @spec parse_margin_sides(map(), float()) ::
          {float() | nil, float() | nil, float() | nil, float() | nil}
  def parse_margin_sides(styles, px_ratio) do
    {st, sr, sb, sl} = parse_four_sides(:maps.get("margin", styles, nil), px_ratio)

    {
      do_parse_length(:maps.get("margin-top", styles, nil), 10.0, px_ratio) || st,
      do_parse_length(:maps.get("margin-right", styles, nil), 10.0, px_ratio) || sr,
      do_parse_length(:maps.get("margin-bottom", styles, nil), 10.0, px_ratio) || sb,
      do_parse_length(:maps.get("margin-left", styles, nil), 10.0, px_ratio) || sl
    }
  end

  @spec parse_margin_horizontal_tokens(binary() | nil) :: {binary() | nil, binary() | nil}
  def parse_margin_horizontal_tokens(nil), do: {nil, nil}

  def parse_margin_horizontal_tokens(value) when is_binary(value) do
    case tokenize_css_value(value) do
      [all] -> {all, all}
      [_v, h] -> {h, h}
      [_t, h, _b] -> {h, h}
      [_t, r, _b, l | _] -> {l, r}
      _ -> {nil, nil}
    end
  end

  @spec parse_gaps(map(), float()) :: {float() | nil, float() | nil}
  def parse_gaps(styles, px_ratio) do
    {shorthand_row, shorthand_col} = parse_gap_shorthand(:maps.get("gap", styles, nil), px_ratio)

    col_gap =
      do_parse_length(:maps.get("column-gap", styles, nil), 10.0, px_ratio) || shorthand_col

    row_gap = do_parse_length(:maps.get("row-gap", styles, nil), 10.0, px_ratio) || shorthand_row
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

  @spec parse_border_radius_shorthand(binary() | nil, float()) ::
          {float() | nil, float() | nil, float() | nil, float() | nil}
  def parse_border_radius_shorthand(nil, _px_ratio), do: {nil, nil, nil, nil}

  def parse_border_radius_shorthand(value, px_ratio) when is_binary(value) do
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

  # -- Counters & content resolution --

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

  @spec contains_counter_expr?(binary()) :: boolean()
  def contains_counter_expr?(value) when is_binary(value) do
    :binary.match(value, "(") != :nomatch and
      :binary.match(String.downcase(value), "counter(") != :nomatch
  end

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

  # -- Tokenization & quoting helpers --

  @spec split_ascii_whitespace(binary()) :: [binary()]
  def split_ascii_whitespace(str) do
    if :binary.match(str, "\t") == :nomatch and :binary.match(str, "\n") == :nomatch and
         :binary.match(str, "\r") == :nomatch do
      :binary.split(str, " ", [:global, :trim_all])
    else
      :binary.split(str, [" ", "\t", "\n", "\r"], [:global, :trim_all])
    end
  end

  @spec tokenize_css_value(binary()) :: [binary()]
  def tokenize_css_value(value) do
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

  @spec split_top_level_commas(binary()) :: [binary()]
  def split_top_level_commas(value) do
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

  @spec extract_balanced_parens(binary(), pos_integer(), list()) ::
          {:ok, binary(), binary()} | :error
  def extract_balanced_parens("", _depth, _acc), do: :error

  def extract_balanced_parens(")" <> rest, 1, acc),
    do: {:ok, acc |> Enum.reverse() |> IO.iodata_to_binary(), rest}

  def extract_balanced_parens(")" <> rest, depth, acc),
    do: extract_balanced_parens(rest, depth - 1, [")" | acc])

  def extract_balanced_parens("(" <> rest, depth, acc),
    do: extract_balanced_parens(rest, depth + 1, ["(" | acc])

  def extract_balanced_parens(<<ch::utf8, rest::binary>>, depth, acc),
    do: extract_balanced_parens(rest, depth, [<<ch::utf8>> | acc])

  @spec read_quoted_string(binary(), integer(), list()) :: {binary(), binary()}
  def read_quoted_string("", _quote, acc),
    do: {acc |> Enum.reverse() |> IO.iodata_to_binary(), ""}

  def read_quoted_string(<<?\\, ch::utf8, rest::binary>>, quote_ch, acc) do
    read_quoted_string(rest, quote_ch, [<<ch::utf8>> | acc])
  end

  def read_quoted_string(<<ch::utf8, rest::binary>>, quote_ch, acc) when ch == quote_ch do
    {acc |> Enum.reverse() |> IO.iodata_to_binary(), rest}
  end

  def read_quoted_string(<<ch::utf8, rest::binary>>, quote_ch, acc) do
    read_quoted_string(rest, quote_ch, [<<ch::utf8>> | acc])
  end

  @spec strip_quotes_or_nil(binary() | nil) :: binary() | nil
  def strip_quotes_or_nil(nil), do: nil
  def strip_quotes_or_nil(val), do: strip_quotes(String.trim(val))

  @spec strip_quotes(binary()) :: binary()
  def strip_quotes(<<?", rest::binary>>) do
    if String.ends_with?(rest, "\""),
      do: rest |> binary_part(0, byte_size(rest) - 1) |> unescape_quotes(),
      else: "\"" <> rest
  end

  def strip_quotes(<<?', rest::binary>>) do
    if String.ends_with?(rest, "'"),
      do: rest |> binary_part(0, byte_size(rest) - 1) |> unescape_quotes(),
      else: "'" <> rest
  end

  def strip_quotes(val), do: val

  defp unescape_quotes(str) do
    str
    |> String.replace("\\\"", "\"")
    |> String.replace("\\'", "'")
  end
end
