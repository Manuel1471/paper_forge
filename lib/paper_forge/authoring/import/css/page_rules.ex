defmodule PaperForge.Import.CSS.PageRules do
  @moduledoc false

  alias PaperForge.Import.CSS.Cascade
  alias PaperForge.Import.CSS.Values

  @allowed_counters %{
    "page" => :page,
    "pages" => :pages
  }

  @page_sizes %{
    "a3" => :a3,
    "a4" => :a4,
    "a5" => :a5,
    "letter" => :letter,
    "legal" => :legal
  }

  @spec page_options(list(), keyword()) :: keyword()
  def page_options(rules, options \\ []) do
    px_ratio = Values.extract_px_ratio(options)
    vars = Cascade.root_variables(rules)

    {page_decls, margin_boxes, page_variants, font_faces} =
      Enum.reduce(rules, {%{}, %{}, %{}, []}, &collect_page_rule(&1, &2, vars))

    page_styles = Cascade.resolve_style_vars(page_decls, vars)
    built_variants = build_page_variants(page_variants, vars, px_ratio)

    []
    |> put_page_size(:maps.get("size", page_styles, nil), px_ratio)
    |> put_page_margins(page_styles, px_ratio)
    |> put_page_margin_boxes(margin_boxes)
    |> put_page_variants(built_variants)
    |> put_font_faces(Enum.reverse(font_faces))
  end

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
    resolved = Cascade.resolve_style_vars(decls, vars)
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
      resolved = Cascade.resolve_style_vars(box_decls, vars)

      entry = %{
        content: parse_page_content(:maps.get("content", resolved, nil)),
        styles: resolved
      }

      Map.put(acc, box_key, entry)
    end)
  end

  defp build_page_variants(variants_acc, _vars, _px_ratio) when map_size(variants_acc) == 0,
    do: %{}

  defp build_page_variants(variants_acc, vars, px_ratio) do
    Map.new(variants_acc, fn {variant, {decls, boxes}} ->
      resolved = Cascade.resolve_style_vars(decls, vars)

      variant_map =
        []
        |> put_page_size(:maps.get("size", resolved, nil), px_ratio)
        |> put_page_margins(resolved, px_ratio)
        |> put_page_margin_boxes(boxes)
        |> Map.new()

      {variant, variant_map}
    end)
  end

  defp build_font_face(decls) do
    %{}
    |> maybe_put_map(:family, Values.strip_quotes_or_nil(:maps.get("font-family", decls, nil)))
    |> maybe_put_map(:src, extract_font_src(:maps.get("src", decls, nil)))
    |> maybe_put_map(:weight, :maps.get("font-weight", decls, nil))
    |> maybe_put_map(:style, :maps.get("font-style", decls, nil))
  end

  defp maybe_put_map(map, _key, nil), do: map
  defp maybe_put_map(map, key, value), do: Map.put(map, key, value)

  defp extract_font_src(nil), do: nil

  defp extract_font_src(value) do
    case Regex.run(~r/url\(\s*([^)]+)\s*\)/i, value, capture: :all_but_first) do
      [raw_url] -> Values.strip_quotes(String.trim(raw_url))
      _ -> Values.strip_quotes(String.trim(value))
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
    {str, remaining} = Values.read_quoted_string(rest, ch, [])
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

  defp put_page_size(options, nil, _px_ratio), do: options

  defp put_page_size(options, value, px_ratio) do
    tokens = value |> String.downcase() |> String.split(~r/\s+/, trim: true)
    apply_page_size_tokens(options, tokens, px_ratio)
  end

  defp apply_page_size_tokens(options, [w_str, h_str], px_ratio) do
    case {Values.do_parse_length(w_str, 10.0, px_ratio),
          Values.do_parse_length(h_str, 10.0, px_ratio)} do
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
    {t, r, b, l} = Values.parse_margin_sides(styles, px_ratio)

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
end
