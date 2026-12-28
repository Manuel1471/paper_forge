defmodule PaperForge.Declarative.Expression do
  @moduledoc false

  @operators ~w(eq neq gt gte lt lte and or not contains empty)
  @currency_symbols %{
    "USD" => "$",
    "EUR" => "€",
    "GBP" => "£",
    "JPY" => "¥",
    "CHF" => "CHF ",
    "CAD" => "CA$",
    "AUD" => "A$"
  }

  @spec evaluate(term(), map(), (map(), binary() -> term())) ::
          {:ok, boolean()} | {:error, term()}
  def evaluate(expression, context, lookup) when is_binary(expression),
    do: {:ok, truthy?(lookup.(context, expression))}

  def evaluate(%{"operator" => operator} = expression, context, lookup)
      when operator in @operators do
    evaluate_operator(operator, expression, context, lookup)
  end

  def evaluate(value, _context, _lookup) when is_boolean(value), do: {:ok, value}
  def evaluate(expression, _context, _lookup), do: {:error, {:invalid_expression, expression}}

  defp evaluate_operator("not", expression, context, lookup) do
    with {:ok, value} <- evaluate(Map.get(expression, "value"), context, lookup),
         do: {:ok, not value}
  end

  defp evaluate_operator(operator, expression, context, lookup) when operator in ["and", "or"] do
    values = Map.get(expression, "values", [])

    with results when is_list(results) <- Enum.map(values, &evaluate(&1, context, lookup)),
         nil <- Enum.find(results, &match?({:error, _}, &1)) do
      booleans = Enum.map(results, fn {:ok, value} -> value end)
      {:ok, if(operator == "and", do: Enum.all?(booleans), else: Enum.any?(booleans))}
    else
      {:error, reason} -> {:error, reason}
    end
  end

  defp evaluate_operator("empty", expression, context, lookup) do
    {:ok, empty?(resolve(Map.get(expression, "value"), context, lookup))}
  end

  defp evaluate_operator("contains", expression, context, lookup) do
    left = resolve(Map.get(expression, "left"), context, lookup)
    right = resolve(Map.get(expression, "right"), context, lookup)

    {:ok,
     cond do
       is_binary(left) -> String.contains?(left, to_string(right))
       is_list(left) -> right in left
       is_map(left) -> Map.has_key?(left, right)
       true -> false
     end}
  end

  defp evaluate_operator(operator, expression, context, lookup) do
    left = resolve(Map.get(expression, "left"), context, lookup)
    right = resolve(Map.get(expression, "right"), context, lookup)

    {:ok, compare_values(operator, left, right)}
  end

  defp compare_values("eq", left, right), do: left == right
  defp compare_values("neq", left, right), do: left != right

  defp compare_values(op, left, right),
    do: comparable?(left, right) && compare_ordered(op, left, right)

  defp compare_ordered("gt", left, right), do: left > right
  defp compare_ordered("gte", left, right), do: left >= right
  defp compare_ordered("lt", left, right), do: left < right
  defp compare_ordered("lte", left, right), do: left <= right

  defp resolve("{{" <> _ = interpolation, context, lookup) do
    case Regex.run(~r/^\{\{\s*([^}]+?)\s*\}\}$/, interpolation) do
      [_, expr] -> resolve_interpolation(expr, context, lookup)
      _ -> interpolation
    end
  end

  defp resolve(value, _context, _lookup), do: value

  @doc """
  Resolves an interpolation expression (path with optional `|` pipe filters).

  Supported filters:
  - `currency` / `currency:EUR` — formats numbers with thousands separators and 2 decimals
  - `number` / `number:2` — formats numbers with thousands separators and optional decimals
  - `percent` / `percent:1` — formats ratios (`0.425` -> `"42.5%"`) or percentages (`42.5` -> `"42.5%"`)
  - `upper`, `lower`, `capitalize` — string case transforms
  - `default:N/A` — fallback when value is `nil` or `""`
  """
  @spec resolve_interpolation(binary(), map(), (map(), binary() -> term())) :: term()
  def resolve_interpolation(expr, context, lookup) when is_binary(expr) do
    [path_part | filter_parts] = String.split(expr, "|")
    value = lookup.(context, String.trim(path_part))
    apply_filters(value, filter_parts)
  end

  defp apply_filters(value, []), do: value

  defp apply_filters(value, [filter_expr | rest]) do
    {name, arg} = parse_filter(filter_expr)
    value |> apply_filter(name, arg) |> apply_filters(rest)
  end

  defp parse_filter(filter_expr) do
    case String.split(String.trim(filter_expr), ":", parts: 2) do
      [name] -> {String.trim(name), nil}
      [name, arg] -> {String.trim(name), String.trim(arg)}
    end
  end

  defp apply_filter(value, "default", arg) when value in [nil, ""], do: arg || ""
  defp apply_filter(value, "default", _arg), do: value

  defp apply_filter(nil, filter, _arg) when filter in ~w(upper lower capitalize), do: nil
  defp apply_filter(value, "upper", _arg), do: value |> to_string() |> String.upcase()
  defp apply_filter(value, "lower", _arg), do: value |> to_string() |> String.downcase()
  defp apply_filter(value, "capitalize", _arg), do: value |> to_string() |> String.capitalize()

  defp apply_filter(value, filter, _arg)
       when value in [nil, ""] and filter in ~w(currency number percent),
       do: value

  defp apply_filter(value, "currency", arg) do
    case parse_number(value) do
      {:ok, num} ->
        symbol = Map.get(@currency_symbols, arg || "USD", arg || "$")
        format_currency(num, symbol)

      :error ->
        to_string(value)
    end
  end

  defp apply_filter(value, "number", arg) do
    case parse_number(value) do
      {:ok, num} -> format_number(num, parse_decimals(arg))
      :error -> to_string(value)
    end
  end

  defp apply_filter(value, "percent", arg) do
    case parse_number(value) do
      {:ok, num} -> format_percent(num, parse_decimals(arg))
      :error -> to_string(value)
    end
  end

  defp apply_filter(_value, name, _arg) do
    raise ArgumentError, "unknown expression filter #{inspect(name)}"
  end

  defp parse_number(value) when is_number(value), do: {:ok, value}

  defp parse_number(value) when is_binary(value) do
    trimmed = String.trim(value)

    case Float.parse(trimmed) do
      {num, ""} ->
        {:ok, if(String.contains?(trimmed, "."), do: num, else: trunc(num))}

      _ ->
        :error
    end
  end

  defp parse_number(_value), do: :error

  defp parse_decimals(nil), do: nil

  defp parse_decimals(arg) do
    case Integer.parse(arg) do
      {decimals, ""} when decimals >= 0 and decimals <= 10 ->
        decimals

      _ ->
        raise ArgumentError, "invalid decimal precision #{inspect(arg)}"
    end
  end

  defp format_currency(num, symbol) when num < 0,
    do: "-" <> symbol <> format_number(abs(num), 2)

  defp format_currency(num, symbol), do: symbol <> format_number(num, 2)

  defp format_number(num, nil) when is_integer(num), do: group_thousands(Integer.to_string(num))

  defp format_number(num, nil) when is_float(num) do
    [int_part, dec_part] = num |> Float.to_string() |> String.split(".", parts: 2)
    group_thousands(int_part) <> "." <> dec_part
  end

  defp format_number(num, 0) do
    num |> round() |> Integer.to_string() |> group_thousands()
  end

  defp format_number(num, decimals) when is_integer(decimals) and decimals > 0 do
    formatted = :erlang.float_to_binary(num / 1, decimals: decimals)
    [int_part, dec_part] = String.split(formatted, ".", parts: 2)
    group_thousands(int_part) <> "." <> dec_part
  end

  defp format_percent(num, decimals) do
    scaled =
      if is_float(num) and abs(num) > 0.0 and abs(num) < 1.0 do
        Float.round(num * 100.0, 6)
      else
        num
      end

    format_percent_value(scaled, decimals) <> "%"
  end

  defp format_percent_value(val, nil) when is_integer(val), do: Integer.to_string(val)

  defp format_percent_value(val, nil) when is_float(val) do
    if val == trunc(val) do
      Integer.to_string(trunc(val))
    else
      Float.to_string(val)
    end
  end

  defp format_percent_value(val, decimals), do: format_number(val, decimals)

  defp group_thousands("-" <> rest), do: "-" <> group_thousands(rest)

  defp group_thousands(digits) do
    digits
    |> String.graphemes()
    |> Enum.reverse()
    |> Enum.chunk_every(3)
    |> Enum.map_join(",", &Enum.join/1)
    |> String.reverse()
  end

  defp comparable?(left, right),
    do: (is_number(left) && is_number(right)) || (is_binary(left) && is_binary(right))

  defp empty?(value), do: value in [nil, "", []] || value == %{}
  defp truthy?(value), do: value not in [nil, false, 0, "", []]
end
