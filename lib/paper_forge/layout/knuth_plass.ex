defmodule PaperForge.Layout.KnuthPlass do
  @moduledoc """
  Optimal paragraph line breaking using the Knuth-Plass (1981) dynamic programming algorithm.

  Paragraphs are modeled as sequences of boxes, glues, and penalties:

    * `{:box, text, width}` — printable text segments (words or hyphenated syllables)
    * `{:glue, width, stretch, shrink}` — flexible inter-word spaces and finishing glue
    * `{:penalty, width, cost, flagged?}` — discretionary hyphenation points and forced breaks

  Line breaks are chosen to minimize total paragraph demerits across all lines
  simultaneously, producing more evenly balanced lines than greedy wrapping.

  > #### Experimental {: .warning}
  >
  > Knuth-Plass optimal paragraph line breaking is experimental and evolving.
  > Demerit heuristics, tolerance fallbacks, and hyphenation interactions may be
  > refined in future releases; standard greedy wrapping remains the default.
  """

  alias PaperForge.Layout.Hyphenation
  alias PaperForge.TextMetrics

  @ascii_whitespace [" ", "\t", "\r", "\n", "\v", "\f"]
  @default_tolerance 2.0
  @relaxed_tolerance 8.0
  @forced_break_penalty -10_000
  @infinite_penalty 10_000
  @hyphen_penalty 50
  @flagged_demerits 3_000
  @fitness_demerits 3_000

  @supported_hyphenate_langs [:en, :es, :fr, :de, :pt]

  @type hyphenate_option :: boolean() | :en | :es | :fr | :de | :pt

  @type option ::
          {:width, number()}
          | {:font, atom()}
          | {:font_instance, PaperForge.Font.t() | nil}
          | {:size, number()}
          | {:hyphenate, hyphenate_option()}
          | {:tolerance, number()}

  @type item ::
          {:box, binary(), float()}
          | {:glue, float(), float() | :infinity, float()}
          | {:penalty, float(), integer(), boolean()}

  @doc """
  Wraps `text` into optimally balanced lines that fit within `:width` (in PDF points).

  ## Options

    * `:width` (required) — maximum line width in PDF points (must be `> 0`)
    * `:font` — built-in font atom (default `:helvetica`)
    * `:font_instance` — loaded `PaperForge.Font` struct (overrides `:font`)
    * `:size` — font size in PDF points (default `12`)
    * `:hyphenate` — `false` (default), `true` (English), `:en`, `:es`, `:fr`, `:de`, or `:pt`
    * `:tolerance` — strict adjustment ratio tolerance for pass 1 (default `2.0`)
  """
  @spec wrap(binary(), [option()]) :: [binary()]
  def wrap(text, options) when is_binary(text) and is_list(options) do
    width = Keyword.fetch!(options, :width)
    validate_width!(width)

    hyphenate = Keyword.get(options, :hyphenate, false)
    validate_hyphenate!(hyphenate)

    tolerance = Keyword.get(options, :tolerance, @default_tolerance)
    validate_tolerance!(tolerance)

    {font, size, space_em} = TextMetrics.prepare_wrap(options)

    if text == "" do
      [""]
    else
      ctx = %{
        width: width * 1.0,
        font: font,
        size: size,
        space_w: space_em * size / 1000.0,
        hyphen_w: TextMetrics.em_width("-", font) * size / 1000.0,
        hyphenate_lang: normalize_hyphenate_lang(hyphenate),
        tolerance: tolerance * 1.0
      }

      text
      |> :binary.split("\n", [:global])
      |> Enum.flat_map(&wrap_paragraph(&1, ctx))
    end
  end

  defp wrap_paragraph("", _ctx), do: [""]

  defp wrap_paragraph(paragraph, ctx) do
    case split_words(paragraph) do
      [] ->
        [""]

      words ->
        items = build_items(words, ctx)
        items_tuple = List.to_tuple(items)
        sums = build_prefix_sums(items)
        breakpoints = solve_breakpoints(items_tuple, sums, ctx)
        reconstruct_lines(items_tuple, breakpoints)
    end
  end

  defp build_items(words, ctx) do
    space_glue = {:glue, ctx.space_w, ctx.space_w * 0.5, ctx.space_w / 3.0}

    body =
      words
      |> Enum.map(&word_items(&1, ctx))
      |> Enum.intersperse([space_glue])
      |> List.flatten()

    body ++ [{:glue, 0.0, :infinity, 0.0}, {:penalty, 0.0, @forced_break_penalty, false}]
  end

  defp word_items(word, %{hyphenate_lang: nil} = ctx) do
    [{:box, word, pt_width(word, ctx)}]
  end

  defp word_items(word, %{hyphenate_lang: lang} = ctx) do
    case hyphenate_word(word, lang) do
      [single] ->
        [{:box, single, pt_width(single, ctx)}]

      syllables ->
        penalty = {:penalty, ctx.hyphen_w, @hyphen_penalty, true}

        syllables
        |> Enum.map(&{:box, &1, pt_width(&1, ctx)})
        |> Enum.intersperse(penalty)
    end
  end

  defp build_prefix_sums(items) do
    {rev_sums, _acc} =
      Enum.reduce(items, {[{0.0, 0.0, 0.0}], {0.0, 0.0, 0.0}}, fn item, {acc_list, {w, y, z}} ->
        next = accumulate_item(item, w, y, z)
        {[next | acc_list], next}
      end)

    rev_sums |> Enum.reverse() |> List.to_tuple()
  end

  defp accumulate_item({:box, _text, bw}, w, y, z), do: {w + bw, y, z}
  defp accumulate_item({:glue, gw, :infinity, gz}, w, _y, z), do: {w + gw, :infinity, z + gz}
  defp accumulate_item({:glue, gw, _gy, gz}, w, :infinity, z), do: {w + gw, :infinity, z + gz}
  defp accumulate_item({:glue, gw, gy, gz}, w, y, z), do: {w + gw, y + gy, z + gz}
  defp accumulate_item({:penalty, _pw, _cost, _flagged}, w, y, z), do: {w, y, z}

  defp solve_breakpoints(items_tuple, sums, ctx) do
    relaxed = max(ctx.tolerance, @relaxed_tolerance)

    with :no_solution <- run_dp(items_tuple, sums, ctx.width, ctx.tolerance),
         :no_solution <- run_dp(items_tuple, sums, ctx.width, relaxed) do
      emergency_greedy_breakpoints(items_tuple, ctx.width)
    end
  end

  defp run_dp(items_tuple, sums, target_w, tolerance) do
    n = tuple_size(items_tuple)
    initial_node = %{index: :start, demerits: 0, fitness: 1, flagged: false, prev: nil}
    dp = %{items: items_tuple, sums: sums, target_w: target_w, tolerance: tolerance}

    final_active =
      Enum.reduce(0..(n - 1), [initial_node], fn idx, active ->
        if active != [] and legal_breakpoint?(items_tuple, idx) do
          step_breakpoint(dp, idx, active)
        else
          active
        end
      end)

    pick_best_final(final_active, n - 1)
  end

  defp legal_breakpoint?(items_tuple, idx) do
    case elem(items_tuple, idx) do
      {:penalty, _w, cost, _flagged} ->
        cost < @infinite_penalty

      {:glue, _w, _y, _z} when idx > 0 ->
        match?({:box, _, _}, elem(items_tuple, idx - 1))

      _ ->
        false
    end
  end

  defp step_breakpoint(dp, idx, active) do
    item = elem(dp.items, idx)
    bp = %{idx: idx, item: item, forced?: forced_break?(item)}

    {kept_rev, best_by_fitness} =
      Enum.reduce(active, {[], {nil, nil, nil, nil}}, fn node, {kept, best} ->
        evaluate_active_node(dp, bp, node, kept, best)
      end)

    new_nodes =
      best_by_fitness
      |> Tuple.to_list()
      |> Enum.reject(&is_nil/1)

    Enum.reverse(kept_rev) ++ new_nodes
  end

  defp evaluate_active_node(dp, bp, node, kept, best) do
    r = adjustment_ratio(dp, node.index, bp.idx, bp.item)
    next_kept = if r < -1.0 or bp.forced?, do: kept, else: [node | kept]

    if r >= -1.0 and r <= dp.tolerance do
      candidate = build_candidate_node(node, bp.idx, bp.item, r)
      {next_kept, update_best_fitness(best, candidate)}
    else
      {next_kept, best}
    end
  end

  defp build_candidate_node(prev_node, idx, item, r) do
    fitness = fitness_class(r)
    badness = compute_badness(r)
    demerits = compute_demerits(badness, item, prev_node, fitness)

    %{
      index: idx,
      demerits: prev_node.demerits + demerits,
      fitness: fitness,
      flagged: flagged_penalty?(item),
      prev: prev_node
    }
  end

  defp update_best_fitness(best_tuple, candidate) do
    slot = candidate.fitness

    case elem(best_tuple, slot) do
      nil ->
        put_elem(best_tuple, slot, candidate)

      existing when candidate.demerits < existing.demerits ->
        put_elem(best_tuple, slot, candidate)

      _existing ->
        best_tuple
    end
  end

  defp adjustment_ratio(dp, prev_idx, idx, item) do
    start_idx = line_start_index(dp.items, prev_idx)
    {w0, y0, z0} = elem(dp.sums, start_idx)
    {w1, y1, z1} = elem(dp.sums, idx)

    line_w = w1 - w0 + penalty_width(item)
    line_y = subtract_stretch(y1, y0)
    line_z = z1 - z0

    compute_ratio(line_w, dp.target_w, line_y, line_z)
  end

  defp compute_ratio(line_w, target_w, :infinity, _line_z) when line_w <= target_w, do: 0.0

  defp compute_ratio(line_w, target_w, line_y, _line_z) when line_w < target_w do
    if line_y > 0.0, do: (target_w - line_w) / line_y, else: 10_000.0
  end

  defp compute_ratio(line_w, target_w, _line_y, line_z) when line_w > target_w do
    if line_z > 0.0, do: (target_w - line_w) / line_z, else: -10_000.0
  end

  defp compute_ratio(_line_w, _target_w, _line_y, _line_z), do: 0.0

  defp subtract_stretch(:infinity, _y0), do: :infinity
  defp subtract_stretch(y1, y0), do: y1 - y0

  defp compute_badness(r) do
    min(10_000, round(100.0 * :math.pow(abs(r), 3)))
  end

  defp compute_demerits(badness, item, prev_node, fitness) do
    base_demerits = penalty_demerits(badness, item_penalty(item))

    flagged_bonus =
      if prev_node.flagged and flagged_penalty?(item), do: @flagged_demerits, else: 0

    fitness_bonus =
      if abs(fitness - prev_node.fitness) > 1, do: @fitness_demerits, else: 0

    base_demerits + flagged_bonus + fitness_bonus
  end

  defp penalty_demerits(badness, p) when p >= 0 do
    base = 1 + badness + p
    base * base
  end

  defp penalty_demerits(badness, p) when p > @forced_break_penalty do
    base = 1 + badness
    base * base - p * p
  end

  defp penalty_demerits(badness, _p) do
    base = 1 + badness
    base * base
  end

  defp fitness_class(r) when r < -0.5, do: 0
  defp fitness_class(r) when r <= 0.5, do: 1
  defp fitness_class(r) when r <= 1.0, do: 2
  defp fitness_class(_r), do: 3

  defp pick_best_final(active, last_idx) do
    candidates = Enum.filter(active, &(&1.index == last_idx))

    case candidates do
      [] ->
        :no_solution

      _ ->
        best = Enum.min_by(candidates, & &1.demerits)
        extract_breakpoints(best, [])
    end
  end

  defp extract_breakpoints(%{index: :start}, acc), do: acc

  defp extract_breakpoints(%{index: idx, prev: prev}, acc) do
    extract_breakpoints(prev, [idx | acc])
  end

  defp emergency_greedy_breakpoints(items_tuple, target_w) do
    state = %{items: items_tuple, last_idx: tuple_size(items_tuple) - 1, target_w: target_w}
    greedy_loop(state, 0, 0.0, nil, [])
  end

  defp greedy_loop(%{last_idx: last_idx}, idx, _line_w, _last_fit, acc)
       when idx >= last_idx do
    Enum.reverse([last_idx | acc])
  end

  defp greedy_loop(state, idx, line_w, last_fit, acc) do
    case elem(state.items, idx) do
      {:box, _text, bw} ->
        handle_greedy_box(state, idx, line_w, bw, last_fit, acc)

      {:glue, gw, _y, _z} ->
        next_fit = if legal_breakpoint?(state.items, idx), do: idx, else: last_fit
        greedy_loop(state, idx + 1, line_w + gw, next_fit, acc)

      {:penalty, pw, cost, _flagged} ->
        next_fit =
          if cost < @infinite_penalty and line_w + pw <= state.target_w,
            do: idx,
            else: last_fit

        greedy_loop(state, idx + 1, line_w, next_fit, acc)
    end
  end

  defp handle_greedy_box(state, idx, line_w, bw, last_fit, acc) do
    if line_w + bw <= state.target_w or is_nil(last_fit) do
      greedy_loop(state, idx + 1, line_w + bw, last_fit, acc)
    else
      restart_idx = line_start_index(state.items, last_fit)
      greedy_loop(state, restart_idx, 0.0, nil, [last_fit | acc])
    end
  end

  defp reconstruct_lines(items_tuple, breakpoints) do
    {lines_rev, _prev} =
      Enum.reduce(breakpoints, {[], :start}, fn bp, {acc, prev_bp} ->
        start_idx = line_start_index(items_tuple, prev_bp)
        line = render_line(items_tuple, start_idx, bp)
        {[line | acc], bp}
      end)

    Enum.reverse(lines_rev)
  end

  defp render_line(items_tuple, start_idx, bp) do
    parts =
      if start_idx < bp do
        Enum.map(start_idx..(bp - 1), &item_iodata(elem(items_tuple, &1)))
      else
        []
      end

    suffix = if flagged_penalty?(elem(items_tuple, bp)), do: "-", else: ""
    IO.iodata_to_binary([parts, suffix])
  end

  defp item_iodata({:box, text, _w}), do: text
  defp item_iodata({:glue, _w, :infinity, _z}), do: ""
  defp item_iodata({:glue, _w, _y, _z}), do: " "
  defp item_iodata({:penalty, _w, _cost, _flagged}), do: ""

  defp line_start_index(_items_tuple, :start), do: 0

  defp line_start_index(items_tuple, prev_bp) do
    skip_discardable(items_tuple, prev_bp + 1, tuple_size(items_tuple))
  end

  defp skip_discardable(_items_tuple, idx, n) when idx >= n, do: n - 1

  defp skip_discardable(items_tuple, idx, n) do
    case elem(items_tuple, idx) do
      {:box, _text, _w} -> idx
      {:penalty, _w, cost, _flagged} when cost <= @forced_break_penalty -> idx
      _ -> skip_discardable(items_tuple, idx + 1, n)
    end
  end

  defp penalty_width({:penalty, pw, _cost, _flagged}), do: pw
  defp penalty_width(_item), do: 0.0

  defp item_penalty({:penalty, _pw, cost, _flagged}), do: cost
  defp item_penalty(_item), do: 0

  defp forced_break?({:penalty, _pw, cost, _flagged}), do: cost <= @forced_break_penalty
  defp forced_break?(_item), do: false

  defp flagged_penalty?({:penalty, _pw, _cost, true}), do: true
  defp flagged_penalty?(_item), do: false

  defp pt_width(text, %{font: font, size: size}) do
    TextMetrics.em_width(text, font) * size / 1000.0
  end

  defp split_words(paragraph) do
    if ascii_only?(paragraph) do
      :binary.split(paragraph, @ascii_whitespace, [:global, :trim_all])
    else
      String.split(paragraph, ~r/\s+/u, trim: true)
    end
  end

  defp ascii_only?(<<>>), do: true
  defp ascii_only?(<<byte, rest::binary>>) when byte < 128, do: ascii_only?(rest)
  defp ascii_only?(_binary), do: false

  defp hyphenate_word(word, lang) do
    Hyphenation.hyphenate(word, lang: lang)
  end

  defp normalize_hyphenate_lang(false), do: nil
  defp normalize_hyphenate_lang(true), do: :en
  defp normalize_hyphenate_lang(lang) when lang in @supported_hyphenate_langs, do: lang

  defp validate_width!(width) when is_number(width) and width > 0, do: :ok

  defp validate_width!(width) do
    raise ArgumentError,
          "text wrapping width must be greater than zero, received: " <> inspect(width)
  end

  defp validate_hyphenate!(value) when value in [false, true | @supported_hyphenate_langs],
    do: :ok

  defp validate_hyphenate!(value) do
    raise ArgumentError,
          "unsupported hyphenate option #{inspect(value)}. " <>
            "Expected false, true, :en, :es, :fr, :de, or :pt"
  end

  defp validate_tolerance!(tolerance) when is_number(tolerance) and tolerance > 0, do: :ok

  defp validate_tolerance!(tolerance) do
    raise ArgumentError,
          "knuth-plass tolerance must be greater than zero, received: " <> inspect(tolerance)
  end
end
