defmodule PaperForge.QRCode.Native do
  @moduledoc """
  Pure-Elixir ISO/IEC 18004 Byte-mode QR Code encoder (Versions 1 through 10).

  Provides a zero-dependency fallback for `PaperForge.QRCode` when the optional
  `:qiroex` dependency is not installed. Supports error correction levels `:l`,
  `:m`, `:q`, and `:h`, and quiet zones from 4 to 32 modules.
  """

  import Bitwise

  @valid_levels [:l, :m, :q, :h]

  # ISO/IEC 18004 Table 9: {version, level} => {ec_per_block, [{blocks, data_per_block}, ...]}
  @ec_table %{
    {1, :l} => {7, [{1, 19}]},
    {1, :m} => {10, [{1, 16}]},
    {1, :q} => {13, [{1, 13}]},
    {1, :h} => {17, [{1, 9}]},
    {2, :l} => {10, [{1, 34}]},
    {2, :m} => {16, [{1, 28}]},
    {2, :q} => {22, [{1, 22}]},
    {2, :h} => {28, [{1, 16}]},
    {3, :l} => {15, [{1, 55}]},
    {3, :m} => {26, [{1, 44}]},
    {3, :q} => {18, [{2, 17}]},
    {3, :h} => {22, [{2, 13}]},
    {4, :l} => {20, [{1, 80}]},
    {4, :m} => {18, [{2, 32}]},
    {4, :q} => {26, [{2, 24}]},
    {4, :h} => {16, [{4, 9}]},
    {5, :l} => {26, [{1, 108}]},
    {5, :m} => {24, [{2, 43}]},
    {5, :q} => {18, [{2, 15}, {2, 16}]},
    {5, :h} => {22, [{2, 11}, {2, 12}]},
    {6, :l} => {18, [{2, 68}]},
    {6, :m} => {16, [{4, 27}]},
    {6, :q} => {24, [{4, 19}]},
    {6, :h} => {28, [{4, 15}]},
    {7, :l} => {20, [{2, 78}]},
    {7, :m} => {18, [{4, 31}]},
    {7, :q} => {18, [{2, 14}, {4, 15}]},
    {7, :h} => {26, [{4, 13}, {1, 14}]},
    {8, :l} => {24, [{2, 97}]},
    {8, :m} => {22, [{2, 38}, {2, 39}]},
    {8, :q} => {22, [{4, 18}, {2, 19}]},
    {8, :h} => {26, [{4, 14}, {2, 15}]},
    {9, :l} => {30, [{2, 116}]},
    {9, :m} => {22, [{3, 36}, {2, 37}]},
    {9, :q} => {20, [{4, 16}, {4, 17}]},
    {9, :h} => {24, [{4, 12}, {4, 13}]},
    {10, :l} => {18, [{2, 68}, {2, 69}]},
    {10, :m} => {26, [{4, 43}, {1, 44}]},
    {10, :q} => {24, [{6, 19}, {2, 20}]},
    {10, :h} => {28, [{6, 15}, {2, 16}]}
  }

  @alignment_coords %{
    1 => [],
    2 => [6, 18],
    3 => [6, 22],
    4 => [6, 26],
    5 => [6, 30],
    6 => [6, 34],
    7 => [6, 22, 38],
    8 => [6, 24, 42],
    9 => [6, 26, 46],
    10 => [6, 28, 50]
  }

  @remainder_bits %{
    1 => 0,
    2 => 7,
    3 => 7,
    4 => 7,
    5 => 7,
    6 => 7,
    7 => 0,
    8 => 0,
    9 => 0,
    10 => 0
  }

  @gf_tables (
               {exp_map, log_map, _} =
                 Enum.reduce(0..254, {%{}, %{}, 1}, fn i, {exp, log, val} ->
                   next = Bitwise.bsl(val, 1)
                   next = if next >= 256, do: Bitwise.bxor(next, 0x11D), else: next
                   {Map.put(exp, i, val), Map.put(log, val, i), next}
                 end)

               exp_tuple =
                 0..510
                 |> Enum.map(fn i -> Map.fetch!(exp_map, rem(i, 255)) end)
                 |> List.to_tuple()

               log_tuple =
                 [0 | Enum.map(1..255, fn i -> Map.fetch!(log_map, i) end)]
                 |> List.to_tuple()

               {exp_tuple, log_tuple}
             )
  @gf_exp elem(@gf_tables, 0)
  @gf_log elem(@gf_tables, 1)

  @n3_pattern_a [1, 0, 1, 1, 1, 0, 1, 0, 0, 0, 0]
  @n3_pattern_b [0, 0, 0, 0, 1, 0, 1, 1, 1, 0, 1]

  @doc """
  Encodes `data` into a 2D QR code matrix (`[[0 | 1]]`) including the quiet zone border.

  ## Options

    * `:level` - Error correction level: `:l`, `:m` (default), `:q`, or `:h`.
    * `:quiet_zone` - Quiet zone width in modules: integer `4..32` (default `4`).
  """
  @spec to_matrix!(binary(), keyword()) :: [[0 | 1]]
  def to_matrix!(data, options \\ [])

  def to_matrix!(data, options) when is_binary(data) and byte_size(data) > 0 do
    level = Keyword.get(options, :level, :m)
    quiet = Keyword.get(options, :quiet_zone, 4)

    unless level in @valid_levels, do: raise(ArgumentError, "invalid QR correction level")

    unless is_integer(quiet) and quiet >= 4 and quiet <= 32,
      do: raise(ArgumentError, "QR quiet_zone must be an integer from 4 to 32")

    version = select_version!(byte_size(data), level)
    {ec_per_block, groups} = Map.fetch!(@ec_table, {version, level})
    total_data_cw = total_data_codewords(groups)

    data_codewords = encode_byte_mode(data, version, total_data_cw)
    all_codewords = build_codewords(data_codewords, ec_per_block, groups)
    bits = codewords_to_bits(all_codewords, Map.fetch!(@remainder_bits, version))

    size = 17 + 4 * version
    fixed = build_function_modules(version, size)
    raw_matrix = place_data_bits(fixed, bits, size)

    best_matrix = select_best_mask(raw_matrix, fixed, level, size)
    add_quiet_zone(best_matrix, size, quiet)
  end

  def to_matrix!(_data, _options),
    do: raise(ArgumentError, "QR payload must be a nonempty string")

  # -- Version Selection & Bitstream Encoding --

  defp select_version!(byte_count, level) do
    Enum.find(1..10, fn v ->
      {_ec, groups} = Map.fetch!(@ec_table, {v, level})
      count_bits = if v <= 9, do: 8, else: 16
      4 + count_bits + byte_count * 8 <= total_data_codewords(groups) * 8
    end) ||
      raise(
        ArgumentError,
        "QR payload of #{byte_count} bytes exceeds version 10 capacity for level #{inspect(level)}"
      )
  end

  defp total_data_codewords(groups) do
    Enum.reduce(groups, 0, fn {blocks, cw}, acc -> acc + blocks * cw end)
  end

  defp encode_byte_mode(data, version, total_data_cw) do
    count_bits = if version <= 9, do: 8, else: 16
    payload_len = byte_size(data)
    capacity_bits = total_data_cw * 8

    header_and_data = <<0b0100::4, payload_len::size(count_bits), data::binary>>
    used_bits = bit_size(header_and_data)
    term_len = min(4, capacity_bits - used_bits)
    rem_bits = rem(8 - rem(used_bits + term_len, 8), 8)

    padded_bytes = <<header_and_data::bitstring, 0::size(term_len), 0::size(rem_bits)>>
    pad_count = total_data_cw - byte_size(padded_bytes)
    pad_bytes = build_pad_bytes(pad_count)

    :binary.bin_to_list(padded_bytes) ++ pad_bytes
  end

  defp build_pad_bytes(0), do: []

  defp build_pad_bytes(count) do
    Enum.map(0..(count - 1), fn i -> if rem(i, 2) == 0, do: 0xEC, else: 0x11 end)
  end

  # -- Reed-Solomon & Interleaving --

  defp build_codewords(data_codewords, ec_per_block, groups) do
    blocks = split_blocks(data_codewords, groups)
    gen = rs_generator(ec_per_block)

    block_pairs =
      Enum.map(blocks, fn block ->
        {block, rs_remainder(block, gen, ec_per_block)}
      end)

    interleaved_data = interleave(Enum.map(block_pairs, &elem(&1, 0)))
    interleaved_ec = interleave(Enum.map(block_pairs, &elem(&1, 1)))
    interleaved_data ++ interleaved_ec
  end

  defp split_blocks(data, groups) do
    {blocks, _rest} =
      Enum.reduce(groups, {[], data}, fn {count, size}, acc ->
        split_group(count, size, acc)
      end)

    Enum.reverse(blocks)
  end

  defp split_group(0, _size, acc), do: acc

  defp split_group(count, size, {blocks, rest}) do
    {chunk, tail} = Enum.split(rest, size)
    split_group(count - 1, size, {[chunk | blocks], tail})
  end

  defp interleave(lists) do
    max_len = lists |> Enum.map(&length/1) |> Enum.max(fn -> 0 end)
    Enum.flat_map(0..(max_len - 1), &column_bytes(lists, &1))
  end

  defp column_bytes(lists, idx) do
    Enum.flat_map(lists, fn list ->
      case Enum.fetch(list, idx) do
        {:ok, val} -> [val]
        :error -> []
      end
    end)
  end

  defp rs_generator(degree) do
    Enum.reduce(0..(degree - 1), [1], fn i, poly ->
      gf_poly_mul(poly, [1, elem(@gf_exp, i)])
    end)
  end

  defp gf_poly_mul(p, q) do
    len = length(p) + length(q) - 1
    init = :array.new(len, default: 0)

    result =
      p
      |> Enum.with_index()
      |> Enum.reduce(init, fn {pi, i}, acc ->
        q
        |> Enum.with_index()
        |> Enum.reduce(acc, fn {qj, j}, inner ->
          cur = :array.get(i + j, inner)
          :array.set(i + j, bxor(cur, gf_mul(pi, qj)), inner)
        end)
      end)

    :array.to_list(result)
  end

  defp rs_remainder(data, gen, ec_len) do
    gen_tail = tl(gen)
    init = List.duplicate(0, ec_len)

    Enum.reduce(data, init, fn byte, [head | tail] ->
      factor = bxor(byte, head)
      shifted = tail ++ [0]
      if factor == 0, do: shifted, else: xor_scaled(shifted, gen_tail, factor)
    end)
  end

  defp xor_scaled([], [], _factor), do: []

  defp xor_scaled([s | s_rest], [g | g_rest], factor) do
    [bxor(s, gf_mul(factor, g)) | xor_scaled(s_rest, g_rest, factor)]
  end

  defp gf_mul(0, _b), do: 0
  defp gf_mul(_a, 0), do: 0
  defp gf_mul(a, b), do: elem(@gf_exp, elem(@gf_log, a) + elem(@gf_log, b))

  defp codewords_to_bits(codewords, remainder_count) do
    cw_bits =
      Enum.flat_map(codewords, fn byte ->
        for shift <- 7..0//-1, do: bsr(byte, shift) |> band(1)
      end)

    cw_bits ++ List.duplicate(0, remainder_count)
  end

  # -- Function Module Placement --

  defp build_function_modules(version, size) do
    %{}
    |> place_finder_and_separator(0, 0, size)
    |> place_finder_and_separator(0, size - 7, size)
    |> place_finder_and_separator(size - 7, 0, size)
    |> place_timing_patterns(size)
    |> place_alignment_patterns(version, size)
    |> Map.put({4 * version + 9, 8}, 1)
    |> reserve_format_areas(size)
    |> place_version_info(version, size)
  end

  defp place_finder_and_separator(grid, r0, c0, size) do
    for r <- max(0, r0 - 1)..min(size - 1, r0 + 7),
        c <- max(0, c0 - 1)..min(size - 1, c0 + 7),
        reduce: grid do
      acc ->
        dr = r - r0
        dc = c - c0
        val = finder_module_value(dr, dc)
        Map.put(acc, {r, c}, val)
    end
  end

  defp finder_module_value(dr, dc) when dr < 0 or dr > 6 or dc < 0 or dc > 6, do: 0
  defp finder_module_value(dr, dc) when dr in [0, 6] or dc in [0, 6], do: 1
  defp finder_module_value(dr, dc) when dr in 2..4 and dc in 2..4, do: 1
  defp finder_module_value(_dr, _dc), do: 0

  defp place_timing_patterns(grid, size) do
    Enum.reduce(8..(size - 9), grid, fn i, acc ->
      bit = if rem(i, 2) == 0, do: 1, else: 0
      acc |> Map.put({6, i}, bit) |> Map.put({i, 6}, bit)
    end)
  end

  defp place_alignment_patterns(grid, version, size) do
    coords = Map.fetch!(@alignment_coords, version)

    for r <- coords, c <- coords, not overlaps_finder?(r, c, size), reduce: grid do
      acc -> stamp_alignment(acc, r, c)
    end
  end

  defp overlaps_finder?(r, c, size) do
    (r <= 8 and c <= 8) or
      (r <= 8 and c >= size - 9) or
      (r >= size - 9 and c <= 8)
  end

  defp stamp_alignment(grid, cr, cc) do
    for dr <- -2..2, dc <- -2..2, reduce: grid do
      acc ->
        val = if max(abs(dr), abs(dc)) == 1, do: 0, else: 1
        Map.put(acc, {cr + dr, cc + dc}, val)
    end
  end

  defp reserve_format_areas(grid, size) do
    coords =
      for(c <- 0..8, c != 6, do: {8, c}) ++
        for(r <- 0..7, r != 6, do: {r, 8}) ++
        for(r <- (size - 7)..(size - 1), do: {r, 8}) ++
        for(c <- (size - 8)..(size - 1), do: {8, c})

    Enum.reduce(coords, grid, &Map.put(&2, &1, 0))
  end

  defp place_version_info(grid, version, _size) when version < 7, do: grid

  defp place_version_info(grid, version, size) do
    bits = bch_encode(version, 12, 0x1F25)

    Enum.reduce(0..17, grid, fn i, acc ->
      bit = bits |> bsr(i) |> band(1)
      r_bl = size - 11 + rem(i, 3)
      c_bl = div(i, 3)
      acc |> Map.put({r_bl, c_bl}, bit) |> Map.put({c_bl, r_bl}, bit)
    end)
  end

  # -- Zigzag Data Bit Placement --

  defp place_data_bits(fixed, bits, size) do
    coords = zigzag_coords(size, fixed)
    {grid, _rem_bits} = Enum.reduce(coords, {fixed, bits}, &place_next_bit/2)
    grid
  end

  defp place_next_bit(coord, {grid, [bit | rest]}), do: {Map.put(grid, coord, bit), rest}
  defp place_next_bit(coord, {grid, []}), do: {Map.put(grid, coord, 0), []}

  defp zigzag_coords(size, fixed) do
    zigzag_columns(size - 1, true, size, fixed, [])
    |> Enum.reverse()
  end

  defp zigzag_columns(col, _up?, _size, _fixed, acc) when col < 0, do: acc

  defp zigzag_columns(6, up?, size, fixed, acc) do
    zigzag_columns(5, up?, size, fixed, acc)
  end

  defp zigzag_columns(col, up?, size, fixed, acc) do
    rows = if up?, do: (size - 1)..0//-1, else: 0..(size - 1)

    next_acc =
      Enum.reduce(rows, acc, fn r, row_acc ->
        row_acc
        |> maybe_push_coord({r, col}, fixed)
        |> maybe_push_coord({r, col - 1}, fixed)
      end)

    zigzag_columns(col - 2, not up?, size, fixed, next_acc)
  end

  defp maybe_push_coord(acc, coord, fixed) do
    if Map.has_key?(fixed, coord), do: acc, else: [coord | acc]
  end

  # -- Masking, Format Info & Penalty Scoring --

  defp select_best_mask(raw_matrix, fixed, level, size) do
    0..7
    |> Enum.map(fn mask_id ->
      rows = build_masked_rows(raw_matrix, fixed, level, mask_id, size)
      {penalty_score(rows, size), mask_id, rows}
    end)
    |> Enum.min_by(fn {score, mask_id, _rows} -> {score, mask_id} end)
    |> elem(2)
  end

  defp build_masked_rows(raw_matrix, fixed, level, mask_id, size) do
    masked =
      Enum.reduce(0..(size - 1), raw_matrix, fn r, acc ->
        apply_mask_row(acc, fixed, mask_id, r, size)
      end)
      |> write_format_info(level, mask_id, size)

    for r <- 0..(size - 1) do
      for c <- 0..(size - 1), do: Map.fetch!(masked, {r, c})
    end
  end

  defp apply_mask_row(grid, fixed, mask_id, r, size) do
    Enum.reduce(0..(size - 1), grid, fn c, acc ->
      coord = {r, c}

      if Map.has_key?(fixed, coord) or not mask_match?(mask_id, r, c) do
        acc
      else
        Map.update!(acc, coord, &bxor(&1, 1))
      end
    end)
  end

  defp mask_match?(0, r, c), do: rem(r + c, 2) == 0
  defp mask_match?(1, r, _c), do: rem(r, 2) == 0
  defp mask_match?(2, _r, c), do: rem(c, 3) == 0
  defp mask_match?(3, r, c), do: rem(r + c, 3) == 0
  defp mask_match?(4, r, c), do: rem(div(r, 2) + div(c, 3), 2) == 0
  defp mask_match?(5, r, c), do: rem(r * c, 2) + rem(r * c, 3) == 0
  defp mask_match?(6, r, c), do: rem(rem(r * c, 2) + rem(r * c, 3), 2) == 0
  defp mask_match?(7, r, c), do: rem(rem(r + c, 2) + rem(r * c, 3), 2) == 0

  defp write_format_info(grid, level, mask_id, size) do
    ec_bits = format_ec_bits(level)
    format_val = bor(bsl(ec_bits, 3), mask_id)
    encoded = bxor(bch_encode(format_val, 10, 0x537), 0x5412)

    tl_coords = [
      {8, 0},
      {8, 1},
      {8, 2},
      {8, 3},
      {8, 4},
      {8, 5},
      {8, 7},
      {8, 8},
      {7, 8},
      {5, 8},
      {4, 8},
      {3, 8},
      {2, 8},
      {1, 8},
      {0, 8}
    ]

    split_coords =
      for(r <- (size - 1)..(size - 7)//-1, do: {r, 8}) ++
        for(c <- (size - 8)..(size - 1), do: {8, c})

    grid
    |> write_format_bits(tl_coords, encoded)
    |> write_format_bits(split_coords, encoded)
  end

  defp write_format_bits(grid, coords, encoded) do
    coords
    |> Enum.with_index()
    |> Enum.reduce(grid, fn {coord, idx}, acc ->
      bit = encoded |> bsr(14 - idx) |> band(1)
      Map.put(acc, coord, bit)
    end)
  end

  defp format_ec_bits(:l), do: 0b01
  defp format_ec_bits(:m), do: 0b00
  defp format_ec_bits(:q), do: 0b11
  defp format_ec_bits(:h), do: 0b10

  defp bch_encode(value, shift, poly) do
    shifted = bsl(value, shift)
    rem_bits = bch_remainder(shifted, poly, shift + 5, shift)
    bor(shifted, rem_bits)
  end

  defp bch_remainder(acc, _poly, bit, shift) when bit < shift, do: acc

  defp bch_remainder(acc, poly, bit, shift) do
    next =
      if band(acc, bsl(1, bit)) != 0 do
        bxor(acc, bsl(poly, bit - shift))
      else
        acc
      end

    bch_remainder(next, poly, bit - 1, shift)
  end

  defp penalty_score(rows, size) do
    cols = transpose(rows)
    n1 = penalty_n1(rows) + penalty_n1(cols)
    n2 = penalty_n2(rows)
    n3 = penalty_n3(rows) + penalty_n3(cols)
    n4 = penalty_n4(rows, size)
    n1 + n2 + n3 + n4
  end

  defp transpose(rows) do
    rows |> Enum.zip() |> Enum.map(&Tuple.to_list/1)
  end

  defp penalty_n1(lines) do
    Enum.reduce(lines, 0, fn line, acc -> acc + line_n1(line) end)
  end

  defp line_n1(line) do
    line
    |> Enum.chunk_by(& &1)
    |> Enum.reduce(0, fn run, acc ->
      len = length(run)
      if len >= 5, do: acc + len - 2, else: acc
    end)
  end

  defp penalty_n2(rows) do
    rows
    |> Enum.chunk_every(2, 1, :discard)
    |> Enum.reduce(0, fn [r1, r2], acc -> acc + row_pair_n2(r1, r2) end)
  end

  defp row_pair_n2([a1, a2 | r1], [b1, b2 | r2]) do
    hit = if a1 == a2 and a1 == b1 and a1 == b2, do: 3, else: 0
    hit + row_pair_n2([a2 | r1], [b2 | r2])
  end

  defp row_pair_n2(_, _), do: 0

  defp penalty_n3(lines) do
    Enum.reduce(lines, 0, fn line, acc ->
      hits =
        line
        |> Enum.chunk_every(11, 1, :discard)
        |> Enum.count(&(&1 == @n3_pattern_a or &1 == @n3_pattern_b))

      acc + hits * 40
    end)
  end

  defp penalty_n4(rows, size) do
    total = size * size
    dark = rows |> Enum.map(&Enum.sum/1) |> Enum.sum()
    percent = dark * 100 / total
    prev5 = trunc(percent / 5) * 5
    next5 = prev5 + 5
    min(div(abs(prev5 - 50), 5), div(abs(next5 - 50), 5)) * 10
  end

  # -- Quiet Zone --

  defp add_quiet_zone(rows, size, quiet) do
    blank_row = List.duplicate(0, size + 2 * quiet)
    pad_side = List.duplicate(0, quiet)
    top_bottom = List.duplicate(blank_row, quiet)
    padded_rows = Enum.map(rows, fn row -> pad_side ++ row ++ pad_side end)
    top_bottom ++ padded_rows ++ top_bottom
  end
end
