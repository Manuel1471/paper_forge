defmodule PaperForge.QRCode.Native do
  @moduledoc """
  Pure-Elixir ISO/IEC 18004 Byte-mode QR Code encoder (Versions 1 through 40).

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
    {10, :h} => {28, [{6, 15}, {2, 16}]},
    {11, :l} => {20, [{4, 81}]},
    {11, :m} => {30, [{1, 50}, {4, 51}]},
    {11, :q} => {28, [{4, 22}, {4, 23}]},
    {11, :h} => {24, [{3, 12}, {8, 13}]},
    {12, :l} => {24, [{2, 92}, {2, 93}]},
    {12, :m} => {22, [{6, 36}, {2, 37}]},
    {12, :q} => {26, [{4, 20}, {6, 21}]},
    {12, :h} => {28, [{7, 14}, {4, 15}]},
    {13, :l} => {26, [{4, 107}]},
    {13, :m} => {22, [{8, 37}, {1, 38}]},
    {13, :q} => {24, [{8, 20}, {4, 21}]},
    {13, :h} => {22, [{12, 11}, {4, 12}]},
    {14, :l} => {30, [{3, 115}, {1, 116}]},
    {14, :m} => {24, [{4, 40}, {5, 41}]},
    {14, :q} => {20, [{11, 16}, {5, 17}]},
    {14, :h} => {24, [{11, 12}, {5, 13}]},
    {15, :l} => {22, [{5, 87}, {1, 88}]},
    {15, :m} => {24, [{5, 41}, {5, 42}]},
    {15, :q} => {30, [{5, 24}, {7, 25}]},
    {15, :h} => {24, [{11, 12}, {7, 13}]},
    {16, :l} => {24, [{5, 98}, {1, 99}]},
    {16, :m} => {28, [{7, 45}, {3, 46}]},
    {16, :q} => {24, [{15, 19}, {2, 20}]},
    {16, :h} => {30, [{3, 15}, {13, 16}]},
    {17, :l} => {28, [{1, 107}, {5, 108}]},
    {17, :m} => {28, [{10, 46}, {1, 47}]},
    {17, :q} => {28, [{1, 22}, {15, 23}]},
    {17, :h} => {28, [{2, 14}, {17, 15}]},
    {18, :l} => {30, [{5, 120}, {1, 121}]},
    {18, :m} => {26, [{9, 43}, {4, 44}]},
    {18, :q} => {28, [{17, 22}, {1, 23}]},
    {18, :h} => {28, [{2, 14}, {19, 15}]},
    {19, :l} => {28, [{3, 113}, {4, 114}]},
    {19, :m} => {26, [{3, 44}, {11, 45}]},
    {19, :q} => {26, [{17, 21}, {4, 22}]},
    {19, :h} => {26, [{9, 13}, {16, 14}]},
    {20, :l} => {28, [{3, 107}, {5, 108}]},
    {20, :m} => {26, [{3, 41}, {13, 42}]},
    {20, :q} => {30, [{15, 24}, {5, 25}]},
    {20, :h} => {28, [{15, 15}, {10, 16}]},
    {21, :l} => {28, [{4, 116}, {4, 117}]},
    {21, :m} => {26, [{17, 42}]},
    {21, :q} => {28, [{17, 22}, {6, 23}]},
    {21, :h} => {30, [{19, 16}, {6, 17}]},
    {22, :l} => {28, [{2, 111}, {7, 112}]},
    {22, :m} => {28, [{17, 46}]},
    {22, :q} => {30, [{7, 24}, {16, 25}]},
    {22, :h} => {24, [{34, 13}]},
    {23, :l} => {30, [{4, 121}, {5, 122}]},
    {23, :m} => {28, [{4, 47}, {14, 48}]},
    {23, :q} => {30, [{11, 24}, {14, 25}]},
    {23, :h} => {30, [{16, 15}, {14, 16}]},
    {24, :l} => {30, [{6, 117}, {4, 118}]},
    {24, :m} => {28, [{6, 45}, {14, 46}]},
    {24, :q} => {30, [{11, 24}, {16, 25}]},
    {24, :h} => {30, [{30, 16}, {2, 17}]},
    {25, :l} => {26, [{8, 106}, {4, 107}]},
    {25, :m} => {28, [{8, 47}, {13, 48}]},
    {25, :q} => {30, [{7, 24}, {22, 25}]},
    {25, :h} => {30, [{22, 15}, {13, 16}]},
    {26, :l} => {28, [{10, 114}, {2, 115}]},
    {26, :m} => {28, [{19, 46}, {4, 47}]},
    {26, :q} => {28, [{28, 22}, {6, 23}]},
    {26, :h} => {30, [{33, 16}, {4, 17}]},
    {27, :l} => {30, [{8, 122}, {4, 123}]},
    {27, :m} => {28, [{22, 45}, {3, 46}]},
    {27, :q} => {30, [{8, 23}, {26, 24}]},
    {27, :h} => {30, [{12, 15}, {28, 16}]},
    {28, :l} => {30, [{3, 117}, {10, 118}]},
    {28, :m} => {28, [{3, 45}, {23, 46}]},
    {28, :q} => {30, [{4, 24}, {31, 25}]},
    {28, :h} => {30, [{11, 15}, {31, 16}]},
    {29, :l} => {30, [{7, 116}, {7, 117}]},
    {29, :m} => {28, [{21, 45}, {7, 46}]},
    {29, :q} => {30, [{1, 23}, {37, 24}]},
    {29, :h} => {30, [{19, 15}, {26, 16}]},
    {30, :l} => {30, [{5, 115}, {10, 116}]},
    {30, :m} => {28, [{19, 47}, {10, 48}]},
    {30, :q} => {30, [{15, 24}, {25, 25}]},
    {30, :h} => {30, [{23, 15}, {25, 16}]},
    {31, :l} => {30, [{13, 115}, {3, 116}]},
    {31, :m} => {28, [{2, 46}, {29, 47}]},
    {31, :q} => {30, [{42, 24}, {1, 25}]},
    {31, :h} => {30, [{23, 15}, {28, 16}]},
    {32, :l} => {30, [{17, 115}]},
    {32, :m} => {28, [{10, 46}, {23, 47}]},
    {32, :q} => {30, [{10, 24}, {35, 25}]},
    {32, :h} => {30, [{19, 15}, {35, 16}]},
    {33, :l} => {30, [{17, 115}, {1, 116}]},
    {33, :m} => {28, [{14, 46}, {21, 47}]},
    {33, :q} => {30, [{29, 24}, {19, 25}]},
    {33, :h} => {30, [{11, 15}, {46, 16}]},
    {34, :l} => {30, [{13, 115}, {6, 116}]},
    {34, :m} => {28, [{14, 46}, {23, 47}]},
    {34, :q} => {30, [{44, 24}, {7, 25}]},
    {34, :h} => {30, [{59, 16}, {1, 17}]},
    {35, :l} => {30, [{12, 121}, {7, 122}]},
    {35, :m} => {28, [{12, 47}, {26, 48}]},
    {35, :q} => {30, [{39, 24}, {14, 25}]},
    {35, :h} => {30, [{22, 15}, {41, 16}]},
    {36, :l} => {30, [{6, 121}, {14, 122}]},
    {36, :m} => {28, [{6, 47}, {34, 48}]},
    {36, :q} => {30, [{46, 24}, {10, 25}]},
    {36, :h} => {30, [{2, 15}, {64, 16}]},
    {37, :l} => {30, [{17, 122}, {4, 123}]},
    {37, :m} => {28, [{29, 46}, {14, 47}]},
    {37, :q} => {30, [{49, 24}, {10, 25}]},
    {37, :h} => {30, [{24, 15}, {46, 16}]},
    {38, :l} => {30, [{4, 122}, {18, 123}]},
    {38, :m} => {28, [{13, 46}, {32, 47}]},
    {38, :q} => {30, [{48, 24}, {14, 25}]},
    {38, :h} => {30, [{42, 15}, {32, 16}]},
    {39, :l} => {30, [{20, 117}, {4, 118}]},
    {39, :m} => {28, [{40, 47}, {7, 48}]},
    {39, :q} => {30, [{43, 24}, {22, 25}]},
    {39, :h} => {30, [{10, 15}, {67, 16}]},
    {40, :l} => {30, [{19, 118}, {6, 119}]},
    {40, :m} => {28, [{18, 47}, {31, 48}]},
    {40, :q} => {30, [{34, 24}, {34, 25}]},
    {40, :h} => {30, [{20, 15}, {61, 16}]}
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
    10 => [6, 28, 50],
    11 => [6, 30, 54],
    12 => [6, 32, 58],
    13 => [6, 34, 62],
    14 => [6, 26, 46, 66],
    15 => [6, 26, 48, 70],
    16 => [6, 26, 50, 74],
    17 => [6, 30, 54, 78],
    18 => [6, 30, 56, 82],
    19 => [6, 30, 58, 86],
    20 => [6, 34, 62, 90],
    21 => [6, 28, 50, 72, 94],
    22 => [6, 26, 50, 74, 98],
    23 => [6, 30, 54, 78, 102],
    24 => [6, 28, 54, 80, 106],
    25 => [6, 32, 58, 84, 110],
    26 => [6, 30, 58, 86, 114],
    27 => [6, 34, 62, 90, 118],
    28 => [6, 26, 50, 74, 98, 122],
    29 => [6, 30, 54, 78, 102, 126],
    30 => [6, 26, 52, 78, 104, 130],
    31 => [6, 30, 56, 82, 108, 134],
    32 => [6, 34, 60, 86, 112, 138],
    33 => [6, 30, 58, 86, 114, 142],
    34 => [6, 34, 62, 90, 118, 146],
    35 => [6, 30, 54, 78, 102, 126, 150],
    36 => [6, 24, 50, 76, 102, 128, 154],
    37 => [6, 28, 54, 80, 106, 132, 158],
    38 => [6, 32, 58, 84, 110, 136, 162],
    39 => [6, 26, 54, 82, 110, 138, 166],
    40 => [6, 30, 58, 86, 114, 142, 170]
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
    10 => 0,
    11 => 0,
    12 => 0,
    13 => 0,
    14 => 3,
    15 => 3,
    16 => 3,
    17 => 3,
    18 => 3,
    19 => 3,
    20 => 3,
    21 => 4,
    22 => 4,
    23 => 4,
    24 => 4,
    25 => 4,
    26 => 4,
    27 => 4,
    28 => 3,
    29 => 3,
    30 => 3,
    31 => 3,
    32 => 3,
    33 => 3,
    34 => 3,
    35 => 0,
    36 => 0,
    37 => 0,
    38 => 0,
    39 => 0,
    40 => 0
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
    Enum.find(1..40, fn v ->
      {_ec, groups} = Map.fetch!(@ec_table, {v, level})
      count_bits = if v <= 9, do: 8, else: 16
      4 + count_bits + byte_count * 8 <= total_data_codewords(groups) * 8
    end) ||
      raise(
        ArgumentError,
        "QR payload of #{byte_count} bytes exceeds version 40 capacity for level #{inspect(level)}"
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

  defp interleave(lists), do: interleave_loop(lists, [])

  defp interleave_loop([], acc), do: Enum.reverse(acc)

  defp interleave_loop(lists, acc) do
    {heads, tails} = take_heads(lists, [], [])
    interleave_loop(tails, Enum.reverse(heads, acc))
  end

  defp take_heads([], heads, tails), do: {Enum.reverse(heads), Enum.reverse(tails)}
  defp take_heads([[] | rest], heads, tails), do: take_heads(rest, heads, tails)

  defp take_heads([[h | t] | rest], heads, tails) do
    take_heads(rest, [h | heads], [t | tails])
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
    raw_rows = matrix_to_rows(raw_matrix, size)
    fixed_rows = fixed_to_rows(fixed, size)

    0..7
    |> Enum.map(fn mask_id ->
      rows = build_masked_rows(raw_rows, fixed_rows, level, mask_id, size)
      {penalty_score(rows, size), mask_id, rows}
    end)
    |> Enum.min_by(fn {score, mask_id, _rows} -> {score, mask_id} end)
    |> elem(2)
  end

  defp matrix_to_rows(grid, size) do
    for r <- 0..(size - 1) do
      for c <- 0..(size - 1), do: Map.fetch!(grid, {r, c})
    end
  end

  defp fixed_to_rows(fixed, size) do
    for r <- 0..(size - 1) do
      for c <- 0..(size - 1), do: Map.has_key?(fixed, {r, c})
    end
  end

  defp build_masked_rows(raw_rows, fixed_rows, level, mask_id, size) do
    raw_rows
    |> Enum.zip(fixed_rows)
    |> Enum.with_index()
    |> Enum.map(fn {{raw_row, fixed_row}, r} ->
      mask_row(raw_row, fixed_row, mask_id, r, 0, [])
    end)
    |> write_format_info(level, mask_id, size)
  end

  defp mask_row([], [], _mask_id, _r, _c, acc), do: Enum.reverse(acc)

  defp mask_row([val | r_rest], [true | f_rest], mask_id, r, c, acc) do
    mask_row(r_rest, f_rest, mask_id, r, c + 1, [val | acc])
  end

  defp mask_row([val | r_rest], [false | f_rest], mask_id, r, c, acc) do
    next_val = if mask_match?(mask_id, r, c), do: bxor(val, 1), else: val
    mask_row(r_rest, f_rest, mask_id, r, c + 1, [next_val | acc])
  end

  defp mask_match?(0, r, c), do: rem(r + c, 2) == 0
  defp mask_match?(1, r, _c), do: rem(r, 2) == 0
  defp mask_match?(2, _r, c), do: rem(c, 3) == 0
  defp mask_match?(3, r, c), do: rem(r + c, 3) == 0
  defp mask_match?(4, r, c), do: rem(div(r, 2) + div(c, 3), 2) == 0
  defp mask_match?(5, r, c), do: rem(r * c, 2) + rem(r * c, 3) == 0
  defp mask_match?(6, r, c), do: rem(rem(r * c, 2) + rem(r * c, 3), 2) == 0
  defp mask_match?(7, r, c), do: rem(rem(r + c, 2) + rem(r * c, 3), 2) == 0

  defp write_format_info(rows, level, mask_id, size) do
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

    grid_tuple = rows |> Enum.map(&List.to_tuple/1) |> List.to_tuple()

    grid_tuple
    |> write_format_bits(tl_coords, encoded)
    |> write_format_bits(split_coords, encoded)
    |> Tuple.to_list()
    |> Enum.map(&Tuple.to_list/1)
  end

  defp write_format_bits(grid_tuple, coords, encoded) do
    coords
    |> Enum.with_index()
    |> Enum.reduce(grid_tuple, fn {{r, c}, idx}, acc ->
      bit = encoded |> bsr(14 - idx) |> band(1)
      row_tuple = elem(acc, r)
      put_elem(acc, r, put_elem(row_tuple, c, bit))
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

  defp transpose([[] | _]), do: []

  defp transpose(rows) do
    {heads, tails} = peel_heads(rows, [], [])
    [heads | transpose(tails)]
  end

  defp peel_heads([], heads, tails), do: {Enum.reverse(heads), Enum.reverse(tails)}

  defp peel_heads([[h | t] | rest], heads, tails) do
    peel_heads(rest, [h | heads], [t | tails])
  end

  defp penalty_n1(lines) do
    Enum.reduce(lines, 0, fn [first | rest], acc ->
      acc + line_n1(rest, first, 1, 0)
    end)
  end

  defp line_n1([], _prev, run, acc) do
    if run >= 5, do: acc + run - 2, else: acc
  end

  defp line_n1([h | t], h, run, acc), do: line_n1(t, h, run + 1, acc)

  defp line_n1([h | t], _prev, run, acc) do
    next_acc = if run >= 5, do: acc + run - 2, else: acc
    line_n1(t, h, 1, next_acc)
  end

  defp penalty_n2([r1, r2 | rest]) do
    row_pair_n2(r1, r2, 0) + penalty_n2([r2 | rest])
  end

  defp penalty_n2(_), do: 0

  defp row_pair_n2([a1, a2 | r1], [b1, b2 | r2], acc) do
    hit = if a1 == a2 and a1 == b1 and a1 == b2, do: 3, else: 0
    row_pair_n2([a2 | r1], [b2 | r2], acc + hit)
  end

  defp row_pair_n2(_, _, acc), do: acc

  defp penalty_n3(lines) do
    Enum.reduce(lines, 0, fn line, acc -> acc + line_n3(line, 0) end)
  end

  defp line_n3([1, 0, 1, 1, 1, 0, 1, 0, 0, 0, 0 | _] = [_ | rest], acc) do
    line_n3(rest, acc + 40)
  end

  defp line_n3([0, 0, 0, 0, 1, 0, 1, 1, 1, 0, 1 | _] = [_ | rest], acc) do
    line_n3(rest, acc + 40)
  end

  defp line_n3([_ | rest], acc), do: line_n3(rest, acc)
  defp line_n3([], acc), do: acc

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
