defmodule PaperForge.Fonts.Subsetter do
  @moduledoc """
  Pure-Elixir TrueType (SFNT) physical font subsetter.

  Given a raw TrueType binary (or parsed `PaperForge.Fonts.TrueType` map) and a
  set of used glyph IDs, produces a smaller, deterministic, PDF-ready TrueType
  binary:

  - Retains only essential PDF TrueType rendering tables (`head`, `hhea`,
    `maxp`, `OS/2`, `hmtx`, `loca`, `glyf`, `name`, `post`, `cmap`, plus
    optional hinting tables `cvt `, `fpgm`, `prep` when present) and drops
    non-PDF tables such as `gvar`, `GSUB`, `GPOS`, `GDEF`, `STAT`, `fvar`,
    `HVAR`, `MVAR`, `DSIG`, `meta`, `morx`, `mort`, and `kern`.
  - Always preserves GID `0` (`.notdef`) and recursively resolves all composite
    glyph component dependencies in `glyf`.
  - Preserves `numGlyphs` and all original glyph IDs (zero-length entries for
    unused glyphs) with 4-byte padded glyph records and long 32-bit `loca`
    offsets (`head.indexToLocFormat = 1`).
  - Rebuilds a sorted SFNT table directory with exact table checksums and
    `head.checkSumAdjustment`.
  - Falls back gracefully to the original binary if the input is not a
    `glyf`/`loca`-based TrueType font or contains malformed tables.
  """

  import Bitwise

  @essential_tables MapSet.new([
                      "head",
                      "hhea",
                      "maxp",
                      "OS/2",
                      "hmtx",
                      "loca",
                      "glyf",
                      "name",
                      "post",
                      "cmap",
                      "cvt ",
                      "fpgm",
                      "prep"
                    ])

  @static_essential_tables MapSet.difference(
                             @essential_tables,
                             MapSet.new(["head", "glyf", "loca", "post"])
                           )

  @arg_1_and_2_are_words 0x0001
  @we_have_a_scale 0x0008
  @more_components 0x0020
  @we_have_an_x_and_y_scale 0x0040
  @we_have_a_two_by_two 0x0080

  @doc """
  Subsets a raw TrueType font binary to the given collection of used glyph IDs.

  Always includes GID `0` (`.notdef`) and all recursive composite glyph
  components. Returns the original binary unchanged if the font lacks valid
  `head`, `maxp`, `loca`, or `glyf` tables.
  """
  @spec subset(binary(), Enumerable.t()) :: binary()
  def subset(ttf_binary, used_gids) when is_binary(ttf_binary) do
    with {:ok, raw_tables} <- parse_sfnt_tables(ttf_binary),
         {:ok, head} <- Map.fetch(raw_tables, "head"),
         {:ok, maxp} <- Map.fetch(raw_tables, "maxp"),
         {:ok, loca} <- Map.fetch(raw_tables, "loca"),
         {:ok, glyf} <- Map.fetch(raw_tables, "glyf"),
         {:ok, index_to_loc_format} <- parse_index_to_loc_format(head),
         {:ok, num_glyphs} <- parse_num_glyphs(maxp),
         :ok <- validate_loca_size(loca, index_to_loc_format, num_glyphs),
         {:ok, prepared_head} <- prepare_head(head) do
      build_subset(
        raw_tables,
        prepared_head,
        glyf,
        loca,
        index_to_loc_format,
        num_glyphs,
        used_gids,
        %{}
      )
    else
      _ -> ttf_binary
    end
  end

  @doc """
  Subsets an already-parsed `PaperForge.Fonts.TrueType` map to the given
  collection of used glyph IDs.

  Produces byte-for-byte identical output to `subset/2` while reusing
  pre-sliced tables and precomputed static table checksums.
  """
  @spec subset_parsed(map(), Enumerable.t()) :: binary()
  def subset_parsed(
        %{
          data: original_data,
          raw_tables: raw_tables,
          number_of_glyphs: num_glyphs,
          index_to_loc_format: index_to_loc_format
        } = font,
        used_gids
      ) do
    with {:ok, head} <- Map.fetch(raw_tables, "head"),
         {:ok, loca} <- Map.fetch(raw_tables, "loca"),
         {:ok, glyf} <- Map.fetch(raw_tables, "glyf"),
         :ok <- validate_loca_size(loca, index_to_loc_format, num_glyphs),
         {:ok, prepared_head} <- prepare_head(head) do
      static_checksums = Map.get(font, :static_table_checksums, %{})

      build_subset(
        raw_tables,
        prepared_head,
        glyf,
        loca,
        index_to_loc_format,
        num_glyphs,
        used_gids,
        static_checksums
      )
    else
      _ -> original_data
    end
  end

  @doc """
  Precomputes checksums for essential TrueType tables that are copied verbatim
  across subsets of the same font.
  """
  @spec static_table_checksums(%{optional(binary()) => binary()}) :: %{
          optional(binary()) => non_neg_integer()
        }
  def static_table_checksums(raw_tables) when is_map(raw_tables) do
    Enum.reduce(raw_tables, %{}, fn {tag, data}, acc ->
      if MapSet.member?(@static_essential_tables, tag) do
        Map.put(acc, tag, checksum(data))
      else
        acc
      end
    end)
  end

  @doc """
  Computes the OpenType 32-bit big-endian word checksum of a table binary,
  zero-padding to a 4-byte boundary.
  """
  @spec checksum(binary()) :: non_neg_integer()
  def checksum(data) when is_binary(data) do
    data
    |> pad4()
    |> checksum_words(0)
  end

  defp build_subset(
         raw_tables,
         prepared_head,
         glyf,
         loca,
         index_to_loc_format,
         num_glyphs,
         used_gids,
         static_checksums
       ) do
    initial_gids = normalize_used_gids(used_gids, num_glyphs)

    expanded_gids =
      expand_composites(initial_gids, glyf, loca, index_to_loc_format, num_glyphs)

    {new_glyf, new_loca} =
      rebuild_glyf_and_loca(glyf, loca, index_to_loc_format, num_glyphs, expanded_gids)

    kept_tables =
      raw_tables
      |> filter_essential_tables()
      |> maybe_compact_post()
      |> Map.put("head", prepared_head)
      |> Map.put("glyf", new_glyf)
      |> Map.put("loca", new_loca)

    assemble_sfnt(kept_tables, static_checksums)
  end

  defp parse_sfnt_tables(<<sfnt_version::32, num_tables::16, _rest::binary>> = data)
       when sfnt_version in [0x00010000, 0x74727565] and num_tables > 0 do
    records_size = num_tables * 16

    if byte_size(data) < 12 + records_size do
      :error
    else
      data
      |> binary_part(12, records_size)
      |> extract_tables(data, %{})
    end
  end

  defp parse_sfnt_tables(_data), do: :error

  defp extract_tables(<<>>, _data, tables), do: {:ok, tables}

  defp extract_tables(
         <<tag::binary-size(4), _checksum::32, offset::32, length::32, rest::binary>>,
         data,
         tables
       ) do
    if offset + length <= byte_size(data) do
      extract_tables(rest, data, Map.put(tables, tag, binary_part(data, offset, length)))
    else
      :error
    end
  end

  defp parse_index_to_loc_format(
         <<_prefix::binary-size(12), 0x5F0F3CF5::32, _mid::binary-size(34),
           index_to_loc_format::signed-16, _rest::binary>>
       )
       when index_to_loc_format in [0, 1] do
    {:ok, index_to_loc_format}
  end

  defp parse_index_to_loc_format(_head), do: :error

  defp parse_num_glyphs(<<_version::32, num_glyphs::16, _rest::binary>>) when num_glyphs > 0 do
    {:ok, num_glyphs}
  end

  defp parse_num_glyphs(_maxp), do: :error

  defp validate_loca_size(loca, 0, num_glyphs) do
    if byte_size(loca) >= (num_glyphs + 1) * 2, do: :ok, else: :error
  end

  defp validate_loca_size(loca, 1, num_glyphs) do
    if byte_size(loca) >= (num_glyphs + 1) * 4, do: :ok, else: :error
  end

  defp validate_loca_size(_loca, _format, _num_glyphs), do: :error

  defp prepare_head(
         <<prefix::binary-size(8), _adj::32, middle::binary-size(38), _loc_format::16,
           rest::binary>>
       ) do
    {:ok, <<prefix::binary, 0::32, middle::binary, 1::16-signed-big, rest::binary>>}
  end

  defp prepare_head(_head), do: :error

  defp normalize_used_gids(used_gids, num_glyphs) do
    Enum.reduce(used_gids, MapSet.new([0]), fn gid, acc ->
      if is_integer(gid) and gid >= 0 and gid < num_glyphs do
        MapSet.put(acc, gid)
      else
        acc
      end
    end)
  end

  defp expand_composites(initial_gids, glyf, loca, format, num_glyphs) do
    expand_queue(MapSet.to_list(initial_gids), initial_gids, glyf, loca, format, num_glyphs)
  end

  defp expand_queue([], visited, _glyf, _loca, _format, _num_glyphs), do: visited

  defp expand_queue([gid | rest], visited, glyf, loca, format, num_glyphs) do
    components = composite_components(glyph_slice(glyf, loca, format, gid))

    {next_queue, next_visited} =
      Enum.reduce(components, {rest, visited}, fn comp_gid, {queue, seen} ->
        if comp_gid >= 0 and comp_gid < num_glyphs and not MapSet.member?(seen, comp_gid) do
          {[comp_gid | queue], MapSet.put(seen, comp_gid)}
        else
          {queue, seen}
        end
      end)

    expand_queue(next_queue, next_visited, glyf, loca, format, num_glyphs)
  end

  defp composite_components(
         <<number_of_contours::16-signed-big, _bbox::binary-size(8), components::binary>>
       )
       when number_of_contours < 0 do
    walk_components(components, [])
  end

  defp composite_components(_glyph_bytes), do: []

  defp walk_components(<<flags::16-big, component_gid::16-big, rest::binary>>, acc) do
    arg_bytes = if band(flags, @arg_1_and_2_are_words) != 0, do: 4, else: 2

    transform_bytes =
      cond do
        band(flags, @we_have_a_scale) != 0 -> 2
        band(flags, @we_have_an_x_and_y_scale) != 0 -> 4
        band(flags, @we_have_a_two_by_two) != 0 -> 8
        true -> 0
      end

    skip = arg_bytes + transform_bytes
    next_acc = [component_gid | acc]

    if byte_size(rest) >= skip and band(flags, @more_components) != 0 do
      next_rest = binary_part(rest, skip, byte_size(rest) - skip)
      walk_components(next_rest, next_acc)
    else
      next_acc
    end
  end

  defp walk_components(_rest, acc), do: acc

  defp rebuild_glyf_and_loca(glyf, loca, format, num_glyphs, expanded_gids) do
    ctx = {glyf, loca, format, num_glyphs}

    {glyf_parts, loca_parts} =
      do_rebuild_glyf_and_loca(0, ctx, expanded_gids, [], [<<0::32>>], 0)

    glyf_bin = glyf_parts |> Enum.reverse() |> IO.iodata_to_binary()
    loca_bin = loca_parts |> Enum.reverse() |> IO.iodata_to_binary()
    {glyf_bin, loca_bin}
  end

  defp do_rebuild_glyf_and_loca(
         gid,
         {_glyf, _loca, _format, num_glyphs},
         _expanded_gids,
         glyf_parts,
         loca_parts,
         _offset
       )
       when gid == num_glyphs do
    {glyf_parts, loca_parts}
  end

  defp do_rebuild_glyf_and_loca(
         gid,
         {glyf, loca, format, _num_glyphs} = ctx,
         expanded_gids,
         glyf_parts,
         loca_parts,
         offset
       ) do
    if MapSet.member?(expanded_gids, gid) do
      padded = glyf |> glyph_slice(loca, format, gid) |> pad4()
      next_offset = offset + byte_size(padded)

      do_rebuild_glyf_and_loca(
        gid + 1,
        ctx,
        expanded_gids,
        [padded | glyf_parts],
        [<<next_offset::32>> | loca_parts],
        next_offset
      )
    else
      do_rebuild_glyf_and_loca(
        gid + 1,
        ctx,
        expanded_gids,
        glyf_parts,
        [<<offset::32>> | loca_parts],
        offset
      )
    end
  end

  defp glyph_slice(glyf, loca, format, gid) do
    start_offset = loca_offset(loca, format, gid)
    end_offset = loca_offset(loca, format, gid + 1)
    length = end_offset - start_offset

    if length > 0 and start_offset >= 0 and end_offset <= byte_size(glyf) do
      binary_part(glyf, start_offset, length)
    else
      <<>>
    end
  end

  defp loca_offset(loca, 0, gid) do
    <<offset::16-big>> = binary_part(loca, gid * 2, 2)
    offset * 2
  end

  defp loca_offset(loca, 1, gid) do
    <<offset::32-big>> = binary_part(loca, gid * 4, 4)
    offset
  end

  defp filter_essential_tables(raw_tables) do
    Enum.reduce(raw_tables, %{}, fn {tag, data}, acc ->
      if MapSet.member?(@essential_tables, tag) do
        Map.put(acc, tag, data)
      else
        acc
      end
    end)
  end

  defp maybe_compact_post(
         %{"post" => <<_version::32, header_rest::binary-size(28), _::binary>>} = tables
       ) do
    Map.put(tables, "post", <<0x00030000::32, header_rest::binary>>)
  end

  defp maybe_compact_post(tables), do: tables

  defp assemble_sfnt(tables, static_checksums) do
    tags = tables |> Map.keys() |> Enum.sort()
    num_tables = length(tags)
    {highest_pow2, entry_selector} = sfnt_search_params(num_tables)
    search_range = highest_pow2 * 16
    range_shift = num_tables * 16 - search_range

    header =
      <<0x00010000::32, num_tables::16, search_range::16, entry_selector::16, range_shift::16>>

    table_start = 12 + num_tables * 16

    {directory_entries, _next_offset, tables_checksum_sum} =
      Enum.reduce(tags, {[], table_start, 0}, fn tag, {entries, offset, sum} ->
        data = Map.fetch!(tables, tag)
        table_checksum = Map.get_lazy(static_checksums, tag, fn -> checksum(data) end)
        length = byte_size(data)
        padded_size = padded4_size(length)
        record = <<tag::binary-size(4), table_checksum::32, offset::32, length::32>>
        {[record | entries], offset + padded_size, band(sum + table_checksum, 0xFFFF_FFFF)}
      end)

    header_and_directory = IO.iodata_to_binary([header | Enum.reverse(directory_entries)])

    total_checksum =
      band(checksum_words(header_and_directory, 0) + tables_checksum_sum, 0xFFFF_FFFF)

    adjustment = band(0xB1B0AFBA - total_checksum, 0xFFFF_FFFF)

    final_head = put_check_sum_adjustment(Map.fetch!(tables, "head"), adjustment)
    final_tables = Map.put(tables, "head", final_head)

    body = Enum.map(tags, fn tag -> pad4(Map.fetch!(final_tables, tag)) end)
    IO.iodata_to_binary([header_and_directory | body])
  end

  defp put_check_sum_adjustment(<<prefix::binary-size(8), _::32, rest::binary>>, adjustment) do
    <<prefix::binary, adjustment::32, rest::binary>>
  end

  defp sfnt_search_params(count) do
    do_sfnt_search_params(count, 1, 0)
  end

  defp do_sfnt_search_params(count, pow2, selector) when pow2 * 2 <= count do
    do_sfnt_search_params(count, pow2 * 2, selector + 1)
  end

  defp do_sfnt_search_params(_count, pow2, selector), do: {pow2, selector}

  defp padded4_size(length) do
    length + rem(4 - rem(length, 4), 4)
  end

  defp pad4(data) do
    case rem(byte_size(data), 4) do
      0 -> data
      1 -> <<data::binary, 0, 0, 0>>
      2 -> <<data::binary, 0, 0>>
      3 -> <<data::binary, 0>>
    end
  end

  defp checksum_words(<<w1::32, w2::32, w3::32, w4::32, rest::binary>>, total) do
    checksum_words(rest, band(total + w1 + w2 + w3 + w4, 0xFFFF_FFFF))
  end

  defp checksum_words(<<word::32, rest::binary>>, total) do
    checksum_words(rest, band(total + word, 0xFFFF_FFFF))
  end

  defp checksum_words(<<>>, total), do: total
end
