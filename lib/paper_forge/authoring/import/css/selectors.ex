defmodule PaperForge.Import.CSS.Selectors do
  @moduledoc false

  alias PaperForge.Import.CSS.Values

  @interactive_pseudos MapSet.new(~w(hover focus active visited focus-within focus-visible))

  # -- Pre-parsed Selector AST --

  @spec parse_selector(binary()) ::
          {:selector, map(), list(), :before | :after | nil} | :root | :at_rule | :invalid
  def parse_selector(raw) do
    trimmed = String.trim(raw)

    cond do
      trimmed == "" -> :invalid
      trimmed == ":root" -> :root
      String.starts_with?(trimmed, "@") -> :at_rule
      true -> build_selector_ast(tokenize_selector(trimmed))
    end
  end

  @spec compound_needs_context?(map()) :: boolean()
  def compound_needs_context?(%{pseudos: pseudos}) do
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
    with {:ok, arg, tail} <- Values.extract_balanced_parens(paren_rest, 1, []),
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
    case Values.extract_balanced_parens(paren_rest, 1, []) do
      {:ok, _arg, tail} ->
        parse_compound_parts(tail, %{compound | pseudos: [:never | compound.pseudos]}, pseudo_el)

      :error ->
        :error
    end
  end

  defp parse_nth_functional_pseudo(tag, paren_rest, compound, pseudo_el) do
    case Values.extract_balanced_parens(paren_rest, 1, []) do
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
        val = Values.strip_quotes(String.trim(raw_val))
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

  @spec selector_pseudo(term()) :: :before | :after | nil
  def selector_pseudo({:selector, _subject, _chain, pseudo}), do: pseudo
  def selector_pseudo(_), do: nil

  @spec selector_specificity(term()) :: {non_neg_integer(), non_neg_integer(), non_neg_integer()}
  def selector_specificity({:selector, subject, chain, pseudo}) do
    base =
      Enum.reduce(chain, compound_specificity(subject), fn {_comb, comp}, acc ->
        add_spec(acc, compound_specificity(comp))
      end)

    if pseudo in [:before, :after], do: add_spec(base, {0, 0, 1}), else: base
  end

  def selector_specificity(_), do: {0, 0, 0}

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

  @spec collect_matched_styles_indexed(map(), map(), boolean()) :: {map(), map()}
  def collect_matched_styles_indexed(node, index, preresolved?) do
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

  @spec collect_matching_bucket(list(), list() | nil, map(), :before | :after | nil) :: list()
  def collect_matching_bucket(acc, nil, _node, _pseudo), do: acc
  def collect_matching_bucket(acc, [], _node, _pseudo), do: acc

  def collect_matching_bucket(acc, [entry | rest], node, pseudo) do
    next_acc = if compact_rule_matches?(entry, node, pseudo), do: [entry | acc], else: acc
    collect_matching_bucket(next_acc, rest, node, pseudo)
  end

  defp collect_matching_class_buckets(acc, [], _by_class, _node), do: acc

  defp collect_matching_class_buckets(acc, [cls | rest], by_class, node) do
    next_acc = collect_matching_bucket(acc, Map.get(by_class, cls), node, nil)
    collect_matching_class_buckets(next_acc, rest, by_class, node)
  end

  @spec sort_matched_rules(list()) :: list()
  def sort_matched_rules([]), do: []
  def sort_matched_rules([_single] = matched), do: matched

  def sort_matched_rules(matched) do
    Enum.sort_by(matched, &matched_sort_key/1)
  end

  defp matched_sort_key({:rule, _ast, spec, _norm, _imp, idx}), do: {spec, idx}

  defp matched_sort_key({:resolved_rule, _ast, spec, _rn, _ri, _n, _i, idx}),
    do: {spec, idx}

  defp matched_sort_key({rule, idx}), do: {rule_specificity(rule), idx}

  @spec collect_matched_styles(map(), list(), :before | :after | nil) :: {map(), map()}
  def collect_matched_styles(node, rules, pseudo) do
    node
    |> matching_rules(rules, pseudo)
    |> merge_matched_layers()
  end

  @spec matching_rules(map(), list(), :before | :after | nil) :: list()
  def matching_rules(node, rules, target_pseudo) do
    rules
    |> Enum.with_index()
    |> Enum.filter(fn {rule, _idx} -> rule_matches?(rule, node, target_pseudo) end)
    |> sort_matched_rules()
  end

  @spec merge_matched_layers(list(), boolean()) :: {map(), map()}
  def merge_matched_layers(matched, preresolved? \\ false)
  def merge_matched_layers([], _preresolved?), do: {%{}, %{}}

  def merge_matched_layers([{:rule, _ast, _spec, normal, important, _idx}], _preresolved?),
    do: {normal, important}

  def merge_matched_layers(
        [{:resolved_rule, _ast, _spec, res_norm, res_imp, _n, _i, _idx}],
        true
      ),
      do: {res_norm, res_imp}

  def merge_matched_layers(
        [{:resolved_rule, _ast, _spec, _rn, _ri, normal, important, _idx}],
        false
      ),
      do: {normal, important}

  def merge_matched_layers(
        [{%{kind: :rule, normal: normal, important: important}, _idx}],
        _preresolved?
      ),
      do: {normal, important}

  def merge_matched_layers(matched, true) do
    Enum.reduce(matched, {%{}, %{}}, fn entry, {norm_acc, imp_acc} ->
      {normal, important} = extract_matched_layers(entry, true)
      {fast_merge(norm_acc, normal), fast_merge(imp_acc, important)}
    end)
  end

  def merge_matched_layers(matched, false) do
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

  defp fast_merge(a, b) when map_size(a) == 0, do: b
  defp fast_merge(a, b) when map_size(b) == 0, do: a
  defp fast_merge(a, b), do: Map.merge(a, b)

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
    parts = Values.split_ascii_whitespace(str)

    case parts do
      [] -> []
      [single] -> [single]
      many -> Enum.uniq(many)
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
end
