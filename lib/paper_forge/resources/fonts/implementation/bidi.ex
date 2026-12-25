defmodule PaperForge.Fonts.Bidi do
  @moduledoc """
  Pure-Elixir bidirectional (BiDi) visual reordering and Arabic contextual shaping.

  Provides:

  - Fast RTL script detection for Hebrew and Arabic Unicode blocks (`rtl_codepoint?/1`, `has_rtl?/1`).
  - Arabic contextual presentation-form shaping (`shape_arabic/1`) mapping standard Arabic
    letters (`U+0621..U+064A`) to Unicode Presentation Forms-B (`U+FE80..U+FEFC`) plus
    mandatory `Lam + Alef` ligatures (`U+FEF5..U+FEFC`).
  - Visual reordering (`reorder/2`) for `:ltr`, `:rtl`, and `:auto` base directions with
    embedded LTR/number preservation and paired bracket mirroring.

  > #### Experimental {: .warning}
  >
  > Bidirectional (BiDi) visual reordering and Arabic contextual shaping are
  > experimental and evolving. Complex multi-level UAX #9 edge cases and
  > non-Arabic OpenType GSUB/GPOS shaping may change across minor releases.
  """

  @type direction :: :ltr | :rtl | :auto

  # Arabic letter forms: {isolated, final, initial, medial}
  # nil indicates the letter does not have that contextual form.
  @arabic_forms %{
    0x0621 => {0xFE80, nil, nil, nil},
    0x0622 => {0xFE81, 0xFE82, nil, nil},
    0x0623 => {0xFE83, 0xFE84, nil, nil},
    0x0624 => {0xFE85, 0xFE86, nil, nil},
    0x0625 => {0xFE87, 0xFE88, nil, nil},
    0x0626 => {0xFE89, 0xFE8A, 0xFE8B, 0xFE8C},
    0x0627 => {0xFE8D, 0xFE8E, nil, nil},
    0x0628 => {0xFE8F, 0xFE90, 0xFE91, 0xFE92},
    0x0629 => {0xFE93, 0xFE94, nil, nil},
    0x062A => {0xFE95, 0xFE96, 0xFE97, 0xFE98},
    0x062B => {0xFE99, 0xFE9A, 0xFE9B, 0xFE9C},
    0x062C => {0xFE9D, 0xFE9E, 0xFE9F, 0xFEA0},
    0x062D => {0xFEA1, 0xFEA2, 0xFEA3, 0xFEA4},
    0x062E => {0xFEA5, 0xFEA6, 0xFEA7, 0xFEA8},
    0x062F => {0xFEA9, 0xFEAA, nil, nil},
    0x0630 => {0xFEAB, 0xFEAC, nil, nil},
    0x0631 => {0xFEAD, 0xFEAE, nil, nil},
    0x0632 => {0xFEAF, 0xFEB0, nil, nil},
    0x0633 => {0xFEB1, 0xFEB2, 0xFEB3, 0xFEB4},
    0x0634 => {0xFEB5, 0xFEB6, 0xFEB7, 0xFEB8},
    0x0635 => {0xFEB9, 0xFEBA, 0xFEBB, 0xFEBC},
    0x0636 => {0xFEBD, 0xFEBE, 0xFEBF, 0xFEC0},
    0x0637 => {0xFEC1, 0xFEC2, 0xFEC3, 0xFEC4},
    0x0638 => {0xFEC5, 0xFEC6, 0xFEC7, 0xFEC8},
    0x0639 => {0xFEC9, 0xFECA, 0xFECB, 0xFECC},
    0x063A => {0xFECD, 0xFECE, 0xFECF, 0xFED0},
    0x0640 => {0x0640, 0x0640, 0x0640, 0x0640},
    0x0641 => {0xFED1, 0xFED2, 0xFED3, 0xFED4},
    0x0642 => {0xFED5, 0xFED6, 0xFED7, 0xFED8},
    0x0643 => {0xFED9, 0xFEDA, 0xFEDB, 0xFEDC},
    0x0644 => {0xFEDD, 0xFEDE, 0xFEDF, 0xFEE0},
    0x0645 => {0xFEE1, 0xFEE2, 0xFEE3, 0xFEE4},
    0x0646 => {0xFEE5, 0xFEE6, 0xFEE7, 0xFEE8},
    0x0647 => {0xFEE9, 0xFEEA, 0xFEEB, 0xFEEC},
    0x0648 => {0xFEED, 0xFEEE, nil, nil},
    0x0649 => {0xFEEF, 0xFEF0, nil, nil},
    0x064A => {0xFEF1, 0xFEF2, 0xFEF3, 0xFEF4}
  }

  # Mandatory Lam (0x0644) + Alef variant ligatures: {isolated, final, nil, nil}
  @lam_alef_ligatures %{
    0x0622 => {0xFEF5, 0xFEF6, nil, nil},
    0x0623 => {0xFEF7, 0xFEF8, nil, nil},
    0x0625 => {0xFEF9, 0xFEFA, nil, nil},
    0x0627 => {0xFEFB, 0xFEFC, nil, nil}
  }

  @mirrored_brackets %{
    ?( => ?),
    ?) => ?(,
    ?[ => ?],
    ?] => ?[,
    ?{ => ?},
    ?} => ?{,
    ?< => ?>,
    ?> => ?<
  }

  @doc """
  Returns `true` if the given Unicode codepoint belongs to a Hebrew or Arabic RTL block.
  """
  @spec rtl_codepoint?(non_neg_integer()) :: boolean()
  def rtl_codepoint?(cp) when cp in 0x0590..0x05FF, do: true
  def rtl_codepoint?(cp) when cp in 0x0600..0x06FF, do: true
  def rtl_codepoint?(cp) when cp in 0x0750..0x077F, do: true
  def rtl_codepoint?(cp) when cp in 0x08A0..0x08FF, do: true
  def rtl_codepoint?(cp) when cp in 0xFB50..0xFDFF, do: true
  def rtl_codepoint?(cp) when cp in 0xFE70..0xFEFF, do: true
  def rtl_codepoint?(cp) when is_integer(cp) and cp >= 0, do: false

  @doc """
  Performs a fast binary scan and returns `true` if `text` contains any RTL codepoint.
  """
  @spec has_rtl?(binary()) :: boolean()
  def has_rtl?(<<>>), do: false

  def has_rtl?(<<byte, rest::binary>>) when byte < 128 do
    has_rtl?(rest)
  end

  def has_rtl?(<<cp::utf8, rest::binary>>) do
    if rtl_codepoint?(cp), do: true, else: has_rtl?(rest)
  end

  @doc """
  Applies Arabic contextual presentation-form shaping to `text`.

  Maps standard Arabic letters (`U+0621..U+064A`) to their contextual Unicode
  Presentation Forms-B (`U+FE80..U+FEFC`) and combines mandatory `Lam + Alef`
  pairs into their presentation ligatures (`U+FEF5..U+FEFC`).
  """
  @spec shape_arabic(binary()) :: binary()
  def shape_arabic(text) when is_binary(text) do
    if has_arabic_shaping_target?(text) do
      text
      |> utf8_to_codepoints([])
      |> merge_lam_alef([])
      |> shape_entries()
      |> codepoints_to_utf8()
    else
      text
    end
  end

  @doc """
  Reorders `text` into visual left-to-right order according to `direction`.

  Supported directions:

  - `:ltr` — returns `text` unchanged (zero-overhead fast path).
  - `:auto` — returns `text` unchanged if it contains no RTL codepoints; otherwise
    shapes Arabic and visually reorders RTL runs while preserving embedded LTR/digit runs
    and mirroring paired brackets inside RTL runs.
  - `:rtl` — sets base paragraph direction to RTL, shapes Arabic, and reorders runs
    visually so RTL reads right-to-left while keeping embedded Latin words and numbers
    readable left-to-right.
  """
  @spec reorder(binary(), direction()) :: binary()
  def reorder(text, direction \\ :auto)

  def reorder(text, :ltr) when is_binary(text), do: text

  def reorder(text, :auto) when is_binary(text) do
    if has_rtl?(text) do
      do_reorder(text, :auto)
    else
      text
    end
  end

  def reorder(text, :rtl) when is_binary(text) do
    do_reorder(text, :rtl)
  end

  def reorder(text, direction) when is_binary(text) do
    raise ArgumentError,
          "unsupported text direction #{inspect(direction)}. " <>
            "Expected :ltr, :rtl, or :auto"
  end

  # --- Arabic shaping helpers ---

  defp has_arabic_shaping_target?(<<>>), do: false

  defp has_arabic_shaping_target?(<<byte, rest::binary>>) when byte < 128 do
    has_arabic_shaping_target?(rest)
  end

  defp has_arabic_shaping_target?(<<cp::utf8, rest::binary>>) do
    if cp >= 0x0621 and cp <= 0x064A do
      true
    else
      has_arabic_shaping_target?(rest)
    end
  end

  defp utf8_to_codepoints(<<>>, acc), do: Enum.reverse(acc)

  defp utf8_to_codepoints(<<cp::utf8, rest::binary>>, acc) do
    utf8_to_codepoints(rest, [cp | acc])
  end

  defp codepoints_to_utf8(codepoints) do
    for cp <- codepoints, into: <<>>, do: <<cp::utf8>>
  end

  defp merge_lam_alef([], acc), do: Enum.reverse(acc)

  defp merge_lam_alef([0x0644, next | rest], acc) do
    case Map.get(@lam_alef_ligatures, next) do
      nil ->
        merge_lam_alef([next | rest], [{:cp, 0x0644} | acc])

      forms ->
        merge_lam_alef(rest, [{:ligature, forms} | acc])
    end
  end

  defp merge_lam_alef([cp | rest], acc) do
    merge_lam_alef(rest, [{:cp, cp} | acc])
  end

  defp shape_entries(entries) do
    tuple = List.to_tuple(entries)
    size = tuple_size(tuple)
    do_shape_entries(0, size, tuple, [])
  end

  defp do_shape_entries(index, size, _tuple, acc) when index >= size do
    Enum.reverse(acc)
  end

  defp do_shape_entries(index, size, tuple, acc) do
    entry = elem(tuple, index)
    shaped_cp = shape_entry(entry, index, size, tuple)
    do_shape_entries(index + 1, size, tuple, [shaped_cp | acc])
  end

  defp shape_entry({:ligature, forms}, index, size, tuple) do
    select_contextual_form(forms, index, size, tuple)
  end

  defp shape_entry({:cp, cp}, index, size, tuple) do
    case Map.get(@arabic_forms, cp) do
      nil -> cp
      forms -> select_contextual_form(forms, index, size, tuple)
    end
  end

  defp select_contextual_form({isolated, final, initial, medial}, index, size, tuple) do
    prev_joins = prev_joins_left?(index - 1, tuple)
    next_joins = next_joins_right?(index + 1, size, tuple)

    connect_prev = prev_joins and final != nil
    connect_next = next_joins and initial != nil

    pick_form(connect_prev, connect_next, {isolated, final, initial, medial})
  end

  defp pick_form(true, true, {_iso, _fin, _init, medial}) when medial != nil, do: medial
  defp pick_form(true, _next, {_iso, final, _init, _med}) when final != nil, do: final
  defp pick_form(_prev, true, {_iso, _fin, initial, _med}) when initial != nil, do: initial
  defp pick_form(_prev, _next, {isolated, _fin, _init, _med}), do: isolated

  defp prev_joins_left?(index, _tuple) when index < 0, do: false

  defp prev_joins_left?(index, tuple) do
    case elem(tuple, index) do
      {:cp, cp} ->
        if transparent_mark?(cp) do
          prev_joins_left?(index - 1, tuple)
        else
          entry_joins_left?({:cp, cp})
        end

      other ->
        entry_joins_left?(other)
    end
  end

  defp next_joins_right?(index, size, _tuple) when index >= size, do: false

  defp next_joins_right?(index, size, tuple) do
    case elem(tuple, index) do
      {:cp, cp} ->
        if transparent_mark?(cp) do
          next_joins_right?(index + 1, size, tuple)
        else
          entry_joins_right?({:cp, cp})
        end

      other ->
        entry_joins_right?(other)
    end
  end

  defp entry_joins_left?({:ligature, _forms}), do: false

  defp entry_joins_left?({:cp, cp}) do
    case Map.get(@arabic_forms, cp) do
      {_iso, _fin, initial, _med} when initial != nil -> true
      _ -> false
    end
  end

  defp entry_joins_right?({:ligature, _forms}), do: true

  defp entry_joins_right?({:cp, cp}) do
    case Map.get(@arabic_forms, cp) do
      {_iso, final, _init, _med} when final != nil -> true
      _ -> false
    end
  end

  defp transparent_mark?(cp) do
    (cp >= 0x064B and cp <= 0x065F) or
      cp == 0x0670 or
      (cp >= 0x06D6 and cp <= 0x06ED)
  end

  # --- BiDi visual reordering helpers ---

  defp do_reorder("", _direction), do: ""

  defp do_reorder(text, direction) do
    shaped = shape_arabic(text)
    codepoints = utf8_to_codepoints(shaped, [])
    classes = Enum.map(codepoints, &bidi_class/1)
    base_level = resolve_base_level(direction, classes)
    resolved = resolve_neutrals(classes, base_level)
    levels = Enum.map(resolved, &embedding_level(&1, base_level))

    codepoints
    |> Enum.zip(levels)
    |> Enum.map(&maybe_mirror/1)
    |> reorder_levels(2)
    |> Enum.map(&elem(&1, 0))
    |> codepoints_to_utf8()
  end

  defp bidi_class(cp) do
    cond do
      rtl_codepoint?(cp) -> :r
      digit_codepoint?(cp) -> :en
      neutral_codepoint?(cp) -> :n
      true -> :l
    end
  end

  defp digit_codepoint?(cp) do
    (cp >= ?0 and cp <= ?9) or
      (cp >= 0x0660 and cp <= 0x0669) or
      (cp >= 0x06F0 and cp <= 0x06F9)
  end

  defp neutral_codepoint?(cp) when cp <= 0x2F, do: true
  defp neutral_codepoint?(cp) when cp in 0x3A..0x40, do: true
  defp neutral_codepoint?(cp) when cp in 0x5B..0x60, do: true
  defp neutral_codepoint?(cp) when cp in 0x7B..0x7E, do: true
  defp neutral_codepoint?(0x00A0), do: true
  defp neutral_codepoint?(cp) when cp in 0x2000..0x206F, do: true
  defp neutral_codepoint?(_cp), do: false

  defp resolve_base_level(:rtl, _classes), do: 1

  defp resolve_base_level(:auto, classes) do
    case Enum.find(classes, &(&1 in [:r, :l])) do
      :l -> 0
      _ -> 1
    end
  end

  defp resolve_neutrals(classes, base_level) do
    tuple = List.to_tuple(classes)
    size = tuple_size(tuple)
    base_class = if base_level == 1, do: :r, else: :l

    for index <- 0..(size - 1) do
      case elem(tuple, index) do
        :n -> resolve_neutral_at(index, size, tuple, base_class)
        class -> class
      end
    end
  end

  defp resolve_neutral_at(index, size, tuple, base_class) do
    prev_class = nearest_strong(index - 1, -1, size, tuple)
    next_class = nearest_strong(index + 1, 1, size, tuple)

    cond do
      prev_class == :l and next_class == :l -> :l
      prev_class == :r and next_class == :r -> :r
      true -> base_class
    end
  end

  defp nearest_strong(index, _step, size, _tuple) when index < 0 or index >= size, do: nil

  defp nearest_strong(index, step, size, tuple) do
    case elem(tuple, index) do
      :n -> nearest_strong(index + step, step, size, tuple)
      class -> class
    end
  end

  defp embedding_level(:r, 0), do: 1
  defp embedding_level(_class, 0), do: 0
  defp embedding_level(:r, 1), do: 1
  defp embedding_level(_class, 1), do: 2

  defp maybe_mirror({cp, level}) when rem(level, 2) == 1 do
    {Map.get(@mirrored_brackets, cp, cp), level}
  end

  defp maybe_mirror(pair), do: pair

  defp reorder_levels(items, 0), do: items

  defp reorder_levels(items, level) do
    items
    |> reverse_runs_at_least(level, [], [])
    |> reorder_levels(level - 1)
  end

  defp reverse_runs_at_least([], _level, run, acc) do
    Enum.reverse(acc, run)
  end

  defp reverse_runs_at_least([{_cp, item_level} = item | rest], level, run, acc)
       when item_level >= level do
    reverse_runs_at_least(rest, level, [item | run], acc)
  end

  defp reverse_runs_at_least([item | rest], level, [], acc) do
    reverse_runs_at_least(rest, level, [], [item | acc])
  end

  defp reverse_runs_at_least([item | rest], level, run, acc) do
    reverse_runs_at_least(rest, level, [], [item | Enum.reverse(run, acc)])
  end
end
