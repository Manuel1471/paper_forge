defmodule PaperForge.Fonts.OpenTypeTables do
  @moduledoc """
  Pure-Elixir parser for OpenType `GPOS` (kerning) and `GSUB` (ligature) tables.

  Extracts horizontal pairwise kerning adjustments from `GPOS` `"kern"` features
  (LookupType 2 Pair Positioning Format 1 & Format 2, including LookupType 9
  Extension Positioning) and standard/contextual ligatures from `GSUB` `"liga"`
  and `"clig"` features (LookupType 4 Ligature Substitution Format 1, including
  Extension Substitution).

  Malformed, truncated, or unsupported tables degrade gracefully and return `%{}`.
  """

  @max_kerning_pairs 50_000
  @max_glyph_entries 65_536

  @type kerning_map :: %{optional({non_neg_integer(), non_neg_integer()}) => integer()}
  @type ligature_map :: %{optional([non_neg_integer()]) => non_neg_integer()}

  @doc """
  Parses an OpenType `GPOS` table binary and returns a map of
  `{left_gid, right_gid} => x_advance` kerning adjustments in font design units.

  Returns `%{}` when `data` is `nil`, malformed, or contains no supported `"kern"`
  pair positioning lookups.
  """
  @spec parse_gpos(binary() | nil) :: kerning_map()
  def parse_gpos(nil), do: %{}

  def parse_gpos(data) when is_binary(data) do
    with {:ok, feature_offset, lookup_offset} <- parse_layout_header(data),
         lookup_indices when lookup_indices != [] <-
           feature_lookup_indices(data, feature_offset, ["kern"]) do
      Enum.reduce_while(lookup_indices, %{}, fn lookup_index, acc ->
        updated = parse_gpos_lookup(data, lookup_offset, lookup_index, acc)
        continue_or_halt(updated)
      end)
    else
      _ -> %{}
    end
  end

  def parse_gpos(_data), do: %{}

  @doc """
  Parses an OpenType `GSUB` table binary and returns a map of
  `[first_gid | component_gids] => ligature_gid` substitutions from `"liga"` and
  `"clig"` features.

  Returns `%{}` when `data` is `nil`, malformed, or contains no supported ligature
  substitution lookups.
  """
  @spec parse_gsub(binary() | nil) :: ligature_map()
  def parse_gsub(nil), do: %{}

  def parse_gsub(data) when is_binary(data) do
    with {:ok, feature_offset, lookup_offset} <- parse_layout_header(data),
         lookup_indices when lookup_indices != [] <-
           feature_lookup_indices(data, feature_offset, ["liga", "clig"]) do
      Enum.reduce(lookup_indices, %{}, fn lookup_index, acc ->
        parse_gsub_lookup(data, lookup_offset, lookup_index, acc)
      end)
    else
      _ -> %{}
    end
  end

  def parse_gsub(_data), do: %{}

  @doc """
  Applies greedy longest-match ligature substitutions to a list of glyph IDs.

  Fast-paths in O(1) when `ligatures` is empty.
  """
  @spec apply_ligatures([non_neg_integer()], ligature_map()) :: [non_neg_integer()]
  def apply_ligatures([], _ligatures), do: []

  def apply_ligatures(gids, ligatures) when is_list(gids) and map_size(ligatures) == 0,
    do: gids

  def apply_ligatures(gids, ligatures) when is_list(gids) and is_map(ligatures) do
    first_glyph_max = build_first_glyph_index(ligatures)
    do_apply_ligatures(gids, ligatures, first_glyph_max, [])
  end

  defp build_first_glyph_index(ligatures) do
    Enum.reduce(ligatures, %{}, fn
      {[first | _rest] = seq, _lig_gid}, acc ->
        len = length(seq)
        Map.update(acc, first, len, &max(&1, len))

      _other, acc ->
        acc
    end)
  end

  defp do_apply_ligatures([], _ligatures, _first_glyph_max, acc), do: Enum.reverse(acc)

  defp do_apply_ligatures([head | tail] = gids, ligatures, first_glyph_max, acc) do
    case Map.get(first_glyph_max, head) do
      nil ->
        do_apply_ligatures(tail, ligatures, first_glyph_max, [head | acc])

      max_len ->
        case match_longest_ligature(gids, ligatures, max_len) do
          {:ok, lig_gid, rest} ->
            do_apply_ligatures(rest, ligatures, first_glyph_max, [lig_gid | acc])

          :nomatch ->
            do_apply_ligatures(tail, ligatures, first_glyph_max, [head | acc])
        end
    end
  end

  defp match_longest_ligature(_gids, _ligatures, len) when len < 2, do: :nomatch

  defp match_longest_ligature(gids, ligatures, len) do
    {candidate, rest} = Enum.split(gids, len)

    if length(candidate) == len do
      case Map.fetch(ligatures, candidate) do
        {:ok, lig_gid} -> {:ok, lig_gid, rest}
        :error -> match_longest_ligature(gids, ligatures, len - 1)
      end
    else
      match_longest_ligature(gids, ligatures, length(candidate))
    end
  end

  # -- Shared OpenType Layout Header, FeatureList & LookupList --

  defp parse_layout_header(
         <<1::16-big, minor::16-big, _script_offset::16-big, feature_offset::16-big,
           lookup_offset::16-big, _rest::binary>>
       )
       when minor in [0, 1] do
    {:ok, feature_offset, lookup_offset}
  end

  defp parse_layout_header(_data), do: :error

  defp feature_lookup_indices(data, feature_list_offset, allowed_tags) do
    case read_uint16(data, feature_list_offset) do
      {:ok, feature_count} when feature_count > 0 ->
        collect_feature_lookups(
          data,
          feature_list_offset,
          feature_count,
          allowed_tags
        )

      _ ->
        []
    end
  end

  defp collect_feature_lookups(data, feature_list_offset, feature_count, allowed_tags) do
    records_start = feature_list_offset + 2

    if records_start + feature_count * 6 <= byte_size(data) do
      0..(feature_count - 1)
      |> Enum.flat_map(fn index ->
        feature_record_lookups(data, feature_list_offset, records_start + index * 6, allowed_tags)
      end)
      |> Enum.uniq()
    else
      []
    end
  end

  defp feature_record_lookups(data, feature_list_offset, record_offset, allowed_tags) do
    <<tag::binary-size(4), rel_offset::16-big>> = binary_part(data, record_offset, 6)

    if tag in allowed_tags do
      read_feature_lookup_list(data, feature_list_offset + rel_offset)
    else
      []
    end
  end

  defp read_feature_lookup_list(data, feature_offset) do
    case read_binary(data, feature_offset, 4) do
      {:ok, <<_params_offset::16-big, count::16-big>>} when count > 0 ->
        read_uint16_list(data, feature_offset + 4, count)

      _ ->
        []
    end
  end

  defp parse_lookup_header(data, lookup_list_offset, lookup_index) do
    with {:ok, lookup_count} <- read_uint16(data, lookup_list_offset),
         true <- lookup_index < lookup_count,
         {:ok, rel_offset} <- read_uint16(data, lookup_list_offset + 2 + lookup_index * 2),
         lookup_offset = lookup_list_offset + rel_offset,
         {:ok, <<lookup_type::16-big, _flag::16-big, subtable_count::16-big>>} <-
           read_binary(data, lookup_offset, 6) do
      subtable_offsets =
        data
        |> read_uint16_list(lookup_offset + 6, subtable_count)
        |> Enum.map(&(lookup_offset + &1))

      {:ok, lookup_type, subtable_offsets}
    else
      _ -> :error
    end
  end

  defp resolve_extension(data, subtable_offset) do
    case read_binary(data, subtable_offset, 8) do
      {:ok, <<1::16-big, ext_lookup_type::16-big, ext_offset::32-big>>} ->
        {:ok, ext_lookup_type, subtable_offset + ext_offset}

      _ ->
        :error
    end
  end

  # -- GPOS Pair Positioning (LookupType 2 & Extension LookupType 9) --

  defp parse_gpos_lookup(data, lookup_list_offset, lookup_index, acc) do
    case parse_lookup_header(data, lookup_list_offset, lookup_index) do
      {:ok, 2, subtable_offsets} ->
        parse_gpos_pair_subtables(data, subtable_offsets, acc)

      {:ok, 9, subtable_offsets} ->
        parse_gpos_extension_subtables(data, subtable_offsets, acc)

      _ ->
        acc
    end
  end

  defp parse_gpos_extension_subtables(data, subtable_offsets, acc) do
    Enum.reduce_while(subtable_offsets, acc, fn offset, current ->
      updated =
        case resolve_extension(data, offset) do
          {:ok, 2, target_offset} -> parse_pair_pos_subtable(data, target_offset, current)
          _ -> current
        end

      continue_or_halt(updated)
    end)
  end

  defp parse_gpos_pair_subtables(data, subtable_offsets, acc) do
    Enum.reduce_while(subtable_offsets, acc, fn offset, current ->
      updated = parse_pair_pos_subtable(data, offset, current)
      continue_or_halt(updated)
    end)
  end

  defp parse_pair_pos_subtable(data, offset, acc) do
    case read_uint16(data, offset) do
      {:ok, 1} -> parse_pair_pos_format1(data, offset, acc)
      {:ok, 2} -> parse_pair_pos_format2(data, offset, acc)
      _ -> acc
    end
  end

  defp parse_pair_pos_format1(data, offset, acc) do
    with {:ok,
          <<1::16-big, cov_offset::16-big, vf1::16-big, vf2::16-big, pair_set_count::16-big>>} <-
           read_binary(data, offset, 10),
         x_adv_offset when is_integer(x_adv_offset) <- x_advance_offset(vf1) do
      val1_size = value_record_size(vf1)
      val2_size = value_record_size(vf2)
      record_size = 2 + val1_size + val2_size
      pair_set_offsets = read_uint16_list(data, offset + 10, pair_set_count)
      coverage = parse_coverage(data, offset + cov_offset)

      parse_pair_sets(
        data,
        offset,
        coverage,
        pair_set_offsets,
        record_size,
        x_adv_offset,
        acc
      )
    else
      _ -> acc
    end
  end

  defp parse_pair_sets(data, offset, coverage, pair_set_offsets, record_size, x_adv_offset, acc) do
    offsets_tuple = List.to_tuple(pair_set_offsets)
    set_count = tuple_size(offsets_tuple)

    Enum.reduce_while(coverage, acc, fn {cov_idx, left_gid}, current ->
      updated =
        if cov_idx < set_count do
          pair_set_abs = offset + elem(offsets_tuple, cov_idx)
          parse_pair_set(data, pair_set_abs, left_gid, record_size, x_adv_offset, current)
        else
          current
        end

      continue_or_halt(updated)
    end)
  end

  defp parse_pair_set(data, pair_set_offset, left_gid, record_size, x_adv_offset, acc) do
    case read_uint16(data, pair_set_offset) do
      {:ok, pair_count} when pair_count > 0 ->
        records_start = pair_set_offset + 2

        parse_pair_records(
          data,
          records_start,
          pair_count,
          left_gid,
          record_size,
          x_adv_offset,
          acc
        )

      _ ->
        acc
    end
  end

  defp parse_pair_records(
         data,
         records_start,
         pair_count,
         left_gid,
         record_size,
         x_adv_offset,
         acc
       ) do
    if records_start + pair_count * record_size <= byte_size(data) do
      Enum.reduce_while(0..(pair_count - 1), acc, fn idx, current ->
        rec_offset = records_start + idx * record_size
        updated = put_pair_record(data, rec_offset, left_gid, x_adv_offset, current)
        continue_or_halt(updated)
      end)
    else
      acc
    end
  end

  defp put_pair_record(data, rec_offset, left_gid, x_adv_offset, acc) do
    <<right_gid::16-big>> = binary_part(data, rec_offset, 2)
    <<x_adv::signed-16-big>> = binary_part(data, rec_offset + 2 + x_adv_offset, 2)

    if x_adv != 0 do
      Map.put_new(acc, {left_gid, right_gid}, x_adv)
    else
      acc
    end
  end

  defp parse_pair_pos_format2(data, offset, acc) do
    with {:ok,
          <<2::16-big, cov_offset::16-big, vf1::16-big, vf2::16-big, class_def1_offset::16-big,
            class_def2_offset::16-big, class1_count::16-big, class2_count::16-big>>} <-
           read_binary(data, offset, 16),
         x_adv_offset when is_integer(x_adv_offset) <- x_advance_offset(vf1),
         true <- class1_count > 0 and class2_count > 0,
         record_size = value_record_size(vf1) + value_record_size(vf2),
         matrix_start = offset + 16,
         true <- matrix_start + class1_count * class2_count * record_size <= byte_size(data) do
      coverage_gids =
        data
        |> parse_coverage(offset + cov_offset)
        |> Enum.map(fn {_idx, gid} -> gid end)

      class_def1 = parse_class_def(data, offset + class_def1_offset)
      class_def2 = parse_class_def(data, offset + class_def2_offset)

      c1_groups = group_covered_class1(coverage_gids, class_def1, class1_count)
      c2_groups = group_class2(class_def2, class2_count)

      expand_class_kerning(
        data,
        matrix_start,
        class2_count,
        record_size,
        x_adv_offset,
        c1_groups,
        c2_groups,
        acc
      )
    else
      _ -> acc
    end
  end

  defp group_covered_class1(coverage_gids, class_def1, class1_count) do
    coverage_gids
    |> Enum.reduce(%{}, fn gid, acc ->
      class_id = Map.get(class_def1, gid, 0)

      if class_id < class1_count do
        Map.update(acc, class_id, [gid], &[gid | &1])
      else
        acc
      end
    end)
    |> Enum.map(fn {class_id, gids} -> {class_id, Enum.sort(gids)} end)
    |> Enum.sort_by(&elem(&1, 0))
  end

  defp group_class2(class_def2, class2_count) do
    class_def2
    |> Enum.reduce(%{}, fn {gid, class_id}, acc ->
      if class_id < class2_count do
        Map.update(acc, class_id, [gid], &[gid | &1])
      else
        acc
      end
    end)
    |> Enum.map(fn {class_id, gids} -> {class_id, Enum.sort(gids)} end)
    |> Enum.sort_by(&elem(&1, 0))
  end

  defp expand_class_kerning(
         data,
         matrix_start,
         class2_count,
         record_size,
         x_adv_offset,
         c1_groups,
         c2_groups,
         acc
       ) do
    Enum.reduce_while(c1_groups, acc, fn {c1, left_gids}, current ->
      row_start = matrix_start + c1 * class2_count * record_size

      updated =
        expand_class1_row(
          data,
          row_start,
          record_size,
          x_adv_offset,
          left_gids,
          c2_groups,
          current
        )

      continue_or_halt(updated)
    end)
  end

  defp expand_class1_row(data, row_start, record_size, x_adv_offset, left_gids, c2_groups, acc) do
    Enum.reduce_while(c2_groups, acc, fn {c2, right_gids}, current ->
      rec_offset = row_start + c2 * record_size
      <<x_adv::signed-16-big>> = binary_part(data, rec_offset + x_adv_offset, 2)

      updated =
        if x_adv != 0 do
          put_class_pairs(left_gids, right_gids, x_adv, current)
        else
          current
        end

      continue_or_halt(updated)
    end)
  end

  defp put_class_pairs(left_gids, right_gids, x_adv, acc) do
    Enum.reduce_while(left_gids, acc, fn left_gid, current ->
      updated = put_right_class_pairs(left_gid, right_gids, x_adv, current)
      continue_or_halt(updated)
    end)
  end

  defp put_right_class_pairs(left_gid, right_gids, x_adv, acc) do
    Enum.reduce_while(right_gids, acc, fn right_gid, current ->
      updated = Map.put_new(current, {left_gid, right_gid}, x_adv)
      continue_or_halt(updated)
    end)
  end

  defp continue_or_halt(map) do
    if map_size(map) >= @max_kerning_pairs do
      {:halt, map}
    else
      {:cont, map}
    end
  end

  defp value_record_size(value_format) do
    masked = Bitwise.band(value_format, 0x00FF)
    popcount8(masked) * 2
  end

  defp popcount8(0), do: 0
  defp popcount8(n), do: Bitwise.band(n, 1) + popcount8(Bitwise.bsr(n, 1))

  defp x_advance_offset(value_format) do
    if Bitwise.band(value_format, 0x0004) == 0 do
      nil
    else
      x_pla = if Bitwise.band(value_format, 0x0001) != 0, do: 2, else: 0
      y_pla = if Bitwise.band(value_format, 0x0002) != 0, do: 2, else: 0
      x_pla + y_pla
    end
  end

  # -- GSUB Ligature Substitution (LookupType 4 & Extension LookupType 7 / 9) --

  defp parse_gsub_lookup(data, lookup_list_offset, lookup_index, acc) do
    case parse_lookup_header(data, lookup_list_offset, lookup_index) do
      {:ok, 4, subtable_offsets} ->
        parse_gsub_ligature_subtables(data, subtable_offsets, acc)

      {:ok, ext_type, subtable_offsets} when ext_type in [7, 9] ->
        parse_gsub_extension_subtables(data, subtable_offsets, acc)

      _ ->
        acc
    end
  end

  defp parse_gsub_extension_subtables(data, subtable_offsets, acc) do
    Enum.reduce(subtable_offsets, acc, fn offset, current ->
      case resolve_extension(data, offset) do
        {:ok, 4, target_offset} -> parse_ligature_subtable(data, target_offset, current)
        _ -> current
      end
    end)
  end

  defp parse_gsub_ligature_subtables(data, subtable_offsets, acc) do
    Enum.reduce(subtable_offsets, acc, fn offset, current ->
      parse_ligature_subtable(data, offset, current)
    end)
  end

  defp parse_ligature_subtable(data, offset, acc) do
    case read_binary(data, offset, 6) do
      {:ok, <<1::16-big, cov_offset::16-big, lig_set_count::16-big>>} when lig_set_count > 0 ->
        offsets_tuple = data |> read_uint16_list(offset + 6, lig_set_count) |> List.to_tuple()
        coverage = parse_coverage(data, offset + cov_offset)
        parse_ligature_sets(data, offset, coverage, offsets_tuple, acc)

      _ ->
        acc
    end
  end

  defp parse_ligature_sets(data, offset, coverage, offsets_tuple, acc) do
    set_count = tuple_size(offsets_tuple)

    Enum.reduce(coverage, acc, fn {cov_idx, first_gid}, current ->
      if cov_idx < set_count do
        parse_ligature_set(data, offset + elem(offsets_tuple, cov_idx), first_gid, current)
      else
        current
      end
    end)
  end

  defp parse_ligature_set(data, lig_set_offset, first_gid, acc) do
    case read_uint16(data, lig_set_offset) do
      {:ok, lig_count} when lig_count > 0 ->
        lig_offsets = read_uint16_list(data, lig_set_offset + 2, lig_count)

        Enum.reduce(lig_offsets, acc, fn rel_offset, current ->
          parse_ligature_entry(data, lig_set_offset + rel_offset, first_gid, current)
        end)

      _ ->
        acc
    end
  end

  defp parse_ligature_entry(data, lig_offset, first_gid, acc) do
    case read_binary(data, lig_offset, 4) do
      {:ok, <<lig_gid::16-big, comp_count::16-big>>} when comp_count >= 2 ->
        remaining = comp_count - 1
        components = read_uint16_list(data, lig_offset + 4, remaining)

        if length(components) == remaining do
          Map.put_new(acc, [first_gid | components], lig_gid)
        else
          acc
        end

      _ ->
        acc
    end
  end

  # -- Coverage & ClassDef Tables --

  defp parse_coverage(data, offset) do
    case read_binary(data, offset, 4) do
      {:ok, <<1::16-big, glyph_count::16-big>>} ->
        data
        |> read_uint16_list(offset + 4, min(glyph_count, @max_glyph_entries))
        |> Enum.with_index()
        |> Enum.map(fn {gid, idx} -> {idx, gid} end)

      {:ok, <<2::16-big, range_count::16-big>>} ->
        parse_coverage_format2(data, offset + 4, range_count)

      _ ->
        []
    end
  end

  defp parse_coverage_format2(data, ranges_start, range_count) do
    if range_count > 0 and ranges_start + range_count * 6 <= byte_size(data) do
      0..(range_count - 1)
      |> Enum.reduce_while([], fn idx, acc ->
        rec_offset = ranges_start + idx * 6

        <<start_gid::16-big, end_gid::16-big, start_cov::16-big>> =
          binary_part(data, rec_offset, 6)

        append_coverage_range(start_gid, end_gid, start_cov, acc)
      end)
      |> Enum.reverse()
    else
      []
    end
  end

  defp append_coverage_range(start_gid, end_gid, start_cov, acc) when end_gid >= start_gid do
    remaining = @max_glyph_entries - length(acc)

    if remaining <= 0 do
      {:halt, acc}
    else
      clamped_end = min(end_gid, start_gid + remaining - 1)

      updated =
        Enum.reduce(start_gid..clamped_end, acc, fn gid, current ->
          [{start_cov + (gid - start_gid), gid} | current]
        end)

      {:cont, updated}
    end
  end

  defp append_coverage_range(_start_gid, _end_gid, _start_cov, acc), do: {:cont, acc}

  defp parse_class_def(data, offset) do
    case read_uint16(data, offset) do
      {:ok, 1} -> parse_class_def_format1(data, offset)
      {:ok, 2} -> parse_class_def_format2(data, offset)
      _ -> %{}
    end
  end

  defp parse_class_def_format1(data, offset) do
    case read_binary(data, offset, 6) do
      {:ok, <<1::16-big, start_gid::16-big, glyph_count::16-big>>} when glyph_count > 0 ->
        data
        |> read_uint16_list(offset + 6, min(glyph_count, @max_glyph_entries))
        |> Enum.with_index()
        |> Map.new(fn {class_id, idx} -> {start_gid + idx, class_id} end)

      _ ->
        %{}
    end
  end

  defp parse_class_def_format2(data, offset) do
    case read_binary(data, offset, 4) do
      {:ok, <<2::16-big, range_count::16-big>>}
      when range_count > 0 and offset + 4 + range_count * 6 <= byte_size(data) ->
        ranges_start = offset + 4

        Enum.reduce_while(0..(range_count - 1), %{}, fn idx, acc ->
          rec_offset = ranges_start + idx * 6

          <<start_gid::16-big, end_gid::16-big, class_id::16-big>> =
            binary_part(data, rec_offset, 6)

          put_class_range(start_gid, end_gid, class_id, acc)
        end)

      _ ->
        %{}
    end
  end

  defp put_class_range(start_gid, end_gid, class_id, acc) when end_gid >= start_gid do
    remaining = @max_glyph_entries - map_size(acc)

    if remaining <= 0 do
      {:halt, acc}
    else
      clamped_end = min(end_gid, start_gid + remaining - 1)

      updated =
        Enum.reduce(start_gid..clamped_end, acc, fn gid, current ->
          Map.put(current, gid, class_id)
        end)

      {:cont, updated}
    end
  end

  defp put_class_range(_start_gid, _end_gid, _class_id, acc), do: {:cont, acc}

  # -- Safe Binary Readers --

  defp read_uint16(data, offset) when offset >= 0 and offset + 2 <= byte_size(data) do
    <<value::16-big>> = binary_part(data, offset, 2)
    {:ok, value}
  end

  defp read_uint16(_data, _offset), do: :error

  defp read_binary(data, offset, length)
       when offset >= 0 and length >= 0 and offset + length <= byte_size(data) do
    {:ok, binary_part(data, offset, length)}
  end

  defp read_binary(_data, _offset, _length), do: :error

  defp read_uint16_list(_data, _offset, count) when count <= 0, do: []

  defp read_uint16_list(data, offset, count)
       when offset >= 0 and offset + count * 2 <= byte_size(data) do
    chunk = binary_part(data, offset, count * 2)
    for <<value::16-big <- chunk>>, do: value
  end

  defp read_uint16_list(_data, _offset, _count), do: []
end
