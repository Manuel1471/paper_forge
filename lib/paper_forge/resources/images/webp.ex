defmodule PaperForge.Images.WebP do
  @moduledoc """
  Decodes pure-Elixir lossless (`VP8L`) and lossy (`VP8 `) WebP images for native PDF embedding.

  Supports RIFF `WEBP` containers with:
  - `VP8L` lossless bitstreams (LSB-first canonical Huffman coding, color cache,
    LZ77 backward references with 2D distance codes, and all four VP8L image transforms)
  - `VP8 ` lossy keyframe bitstreams (RFC 6386 via `PaperForge.Images.VP8`)
  - Extended `VP8X` containers including `"ALPH"` alpha chunks (uncompressed and
    VP8L-compressed with none, horizontal, vertical, and gradient filtering)

  > #### Experimental {: .warning}
  >
  > Pure-Elixir `VP8 ` lossy decoding (`PaperForge.Images.VP8`) is experimental
  > and evolving. Lossless `VP8L` decoding is stable; for mission-critical lossy
  > photographic assets, prefer JPEG or PNG inputs.
  """

  import Bitwise

  alias PaperForge.Images.VP8

  @vp8l_signature 0x2F
  @code_length_order [17, 18, 0, 1, 2, 3, 4, 5, 16, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15]
  @color_cache_multiplier 0x1E35A7BD

  @distance_map {
    {0, 1},
    {1, 0},
    {1, 1},
    {-1, 1},
    {0, 2},
    {2, 0},
    {1, 2},
    {-1, 2},
    {2, 1},
    {-2, 1},
    {2, 2},
    {-2, 2},
    {0, 3},
    {3, 0},
    {1, 3},
    {-1, 3},
    {3, 1},
    {-3, 1},
    {2, 3},
    {-2, 3},
    {3, 2},
    {-3, 2},
    {0, 4},
    {4, 0},
    {1, 4},
    {-1, 4},
    {4, 1},
    {-4, 1},
    {3, 3},
    {-3, 3},
    {2, 4},
    {-2, 4},
    {4, 2},
    {-4, 2},
    {0, 5},
    {3, 4},
    {-3, 4},
    {4, 3},
    {-4, 3},
    {5, 0},
    {1, 5},
    {-1, 5},
    {5, 1},
    {-5, 1},
    {2, 5},
    {-2, 5},
    {5, 2},
    {-5, 2},
    {4, 4},
    {-4, 4},
    {3, 5},
    {-3, 5},
    {5, 3},
    {-5, 3},
    {0, 6},
    {6, 0},
    {1, 6},
    {-1, 6},
    {6, 1},
    {-6, 1},
    {2, 6},
    {-2, 6},
    {6, 2},
    {-6, 2},
    {4, 5},
    {-4, 5},
    {5, 4},
    {-5, 4},
    {3, 6},
    {-3, 6},
    {6, 3},
    {-6, 3},
    {0, 7},
    {7, 0},
    {1, 7},
    {-1, 7},
    {5, 5},
    {-5, 5},
    {7, 1},
    {-7, 1},
    {4, 6},
    {-4, 6},
    {6, 4},
    {-6, 4},
    {2, 7},
    {-2, 7},
    {7, 2},
    {-7, 2},
    {3, 7},
    {-3, 7},
    {7, 3},
    {-7, 3},
    {5, 6},
    {-5, 6},
    {6, 5},
    {-6, 5},
    {8, 0},
    {4, 7},
    {-4, 7},
    {7, 4},
    {-7, 4},
    {8, 1},
    {8, 2},
    {6, 6},
    {-6, 6},
    {8, 3},
    {5, 7},
    {-5, 7},
    {7, 5},
    {-7, 5},
    {8, 4},
    {6, 7},
    {-6, 7},
    {7, 6},
    {-7, 6},
    {8, 5},
    {7, 7},
    {-7, 7},
    {8, 6},
    {8, 7}
  }

  @type metadata :: %{
          width: pos_integer(),
          height: pos_integer(),
          rgb_data: binary(),
          alpha_data: binary() | nil,
          has_alpha: boolean(),
          color_space: :device_rgb,
          bits_per_component: 8
        }

  @type error_reason ::
          :invalid_webp
          | :truncated_riff
          | :truncated_chunk
          | :invalid_webp_lossy
          | :unsupported_vp8_interframe
          | :truncated_vp8_frame
          | :invalid_alpha_chunk
          | :unsupported_alpha_compression
          | :missing_vp8l_chunk
          | :invalid_vp8l_signature
          | :unexpected_eof
          | :invalid_color_cache_bits
          | :invalid_huffman_code
          | :invalid_lz77_reference
          | :duplicate_transform
          | {:unsupported_vp8l_version, non_neg_integer()}

  @doc """
  Returns whether a binary starts with a RIFF `WEBP` container signature.
  """
  @spec webp?(binary()) :: boolean()
  def webp?(<<"RIFF", _size::32-little, "WEBP", _rest::binary>>), do: true
  def webp?(_data), do: false

  @doc """
  Parses and decodes a lossless (`VP8L`) or lossy (`VP8 `) WebP binary into RGB and optional alpha planes.
  """
  @spec parse(binary()) :: {:ok, metadata()} | {:error, error_reason()}
  def parse(<<"RIFF", riff_size::32-little, "WEBP", rest::binary>>) do
    payload_size = riff_size - 4

    cond do
      riff_size < 4 ->
        {:error, :truncated_riff}

      byte_size(rest) < payload_size ->
        {:error, :truncated_riff}

      true ->
        <<chunks::binary-size(^payload_size), _trailing::binary>> = rest

        with {:ok, extracted} <- extract_chunks(chunks, %{vp8l: nil, vp8: nil, alph: nil}) do
          decode_extracted_chunks(extracted)
        end
    end
  end

  def parse(_data), do: {:error, :invalid_webp}

  @doc """
  Parses and decodes a WebP binary, raising `ArgumentError` on failure.
  """
  @spec parse!(binary()) :: metadata()
  def parse!(data) when is_binary(data) do
    case parse(data) do
      {:ok, metadata} ->
        metadata

      {:error, reason} ->
        raise ArgumentError, "invalid WebP image: #{format_error(reason)}"
    end
  end

  @doc false
  @spec encode_vp8l_uncompressed(pos_integer(), pos_integer(), binary(), keyword()) :: binary()
  def encode_vp8l_uncompressed(width, height, pixel_bytes, options \\ [])
      when is_integer(width) and width > 0 and is_integer(height) and height > 0 and
             is_binary(pixel_bytes) and is_list(options) do
    has_alpha = Keyword.get(options, :has_alpha, false)
    subtract_green = Keyword.get(options, :subtract_green, false)
    pixels = bytes_to_argb_list(pixel_bytes, has_alpha)

    encoded_pixels =
      if subtract_green do
        Enum.map(pixels, fn {a, r, g, b} ->
          {a, band(r - g, 0xFF), g, band(b - g, 0xFF)}
        end)
      else
        pixels
      end

    writer =
      {[], 0, 0}
      |> write_bits(@vp8l_signature, 8)
      |> write_bits(width - 1, 14)
      |> write_bits(height - 1, 14)
      |> write_bits(if(has_alpha, do: 1, else: 0), 1)
      |> write_bits(0, 3)

    writer =
      if subtract_green do
        writer
        |> write_bits(1, 1)
        |> write_bits(2, 2)
        |> write_bits(0, 1)
      else
        write_bits(writer, 0, 1)
      end

    # use_color_cache = 0, use_meta_huffman = 0
    writer =
      writer
      |> write_bits(0, 1)
      |> write_bits(0, 1)

    greens = Enum.map(encoded_pixels, &elem(&1, 2))
    reds = Enum.map(encoded_pixels, &elem(&1, 1))
    blues = Enum.map(encoded_pixels, &elem(&1, 3))
    alphas = Enum.map(encoded_pixels, &elem(&1, 0))

    {writer, green_codes} = write_channel_huffman(writer, greens, 256 + 24)
    {writer, red_codes} = write_channel_huffman(writer, reds, 256)
    {writer, blue_codes} = write_channel_huffman(writer, blues, 256)
    {writer, alpha_codes} = write_channel_huffman(writer, alphas, 256)
    # Distance tree: simple 1-symbol tree with symbol 0
    writer = write_simple_one_symbol(writer, 0)

    writer =
      Enum.reduce(encoded_pixels, writer, fn {a, r, g, b}, acc ->
        acc
        |> write_huffman_symbol(green_codes, g)
        |> write_huffman_symbol(red_codes, r)
        |> write_huffman_symbol(blue_codes, b)
        |> write_huffman_symbol(alpha_codes, a)
      end)

    vp8l_data = flush_bits(writer)
    wrap_riff_chunk("VP8L", vp8l_data)
  end

  # --- RIFF Chunk Parsing ---

  defp extract_chunks(<<>>, acc), do: {:ok, acc}

  defp extract_chunks(data, _acc) when byte_size(data) < 8 do
    {:error, :truncated_chunk}
  end

  defp extract_chunks(<<fourcc::binary-size(4), chunk_size::32-little, rest::binary>>, acc) do
    if byte_size(rest) < chunk_size do
      {:error, :truncated_chunk}
    else
      <<payload::binary-size(^chunk_size), after_payload::binary>> = rest
      remaining = skip_riff_padding(after_payload, chunk_size)
      next_acc = record_chunk(fourcc, payload, acc)
      extract_chunks(remaining, next_acc)
    end
  end

  defp record_chunk("VP8L", payload, %{vp8l: nil} = acc), do: %{acc | vp8l: payload}
  defp record_chunk("VP8 ", payload, %{vp8: nil} = acc), do: %{acc | vp8: payload}
  defp record_chunk("ALPH", payload, %{alph: nil} = acc), do: %{acc | alph: payload}
  defp record_chunk(_fourcc, _payload, acc), do: acc

  defp decode_extracted_chunks(%{vp8l: vp8l}) when is_binary(vp8l), do: decode_vp8l(vp8l)

  defp decode_extracted_chunks(%{vp8: vp8, alph: alph}) when is_binary(vp8) do
    with {:ok, decoded} <- VP8.decode(vp8) do
      maybe_apply_alpha(decoded, alph)
    end
  end

  defp decode_extracted_chunks(_extracted), do: {:error, :missing_vp8l_chunk}

  # --- VP8X ALPH Chunk Decoding ---

  defp maybe_apply_alpha(decoded, nil), do: {:ok, decoded}
  defp maybe_apply_alpha(_decoded, <<>>), do: {:error, :invalid_alpha_chunk}

  defp maybe_apply_alpha(decoded, <<header, payload::binary>>) do
    filter = band(bsr(header, 2), 3)
    compression = band(header, 3)

    with {:ok, raw_alpha} <-
           decode_alpha_payload(compression, payload, decoded.width, decoded.height) do
      filtered = apply_alpha_filter(filter, raw_alpha, decoded.width, decoded.height)
      attach_alpha_plane(decoded, filtered)
    end
  end

  defp decode_alpha_payload(0, payload, width, height) do
    expected = width * height

    if byte_size(payload) < expected do
      {:error, :invalid_alpha_chunk}
    else
      <<alpha_bytes::binary-size(^expected), _rest::binary>> = payload
      {:ok, alpha_bytes}
    end
  end

  defp decode_alpha_payload(1, payload, width, height) do
    reader = new_reader(payload)

    with {:ok, transforms, encoded_width, reader} <-
           read_transforms(reader, width, height, [], MapSet.new()),
         {:ok, pixels, _reader} <-
           decode_image_stream(reader, encoded_width, height, true),
         {:ok, final_pixels} <-
           apply_inverse_transforms(transforms, pixels, height) do
      num_pixels = width * height

      alpha_bytes =
        for idx <- 0..(num_pixels - 1), into: <<>> do
          <<band(bsr(:array.get(idx, final_pixels), 8), 0xFF)>>
        end

      {:ok, alpha_bytes}
    end
  end

  defp decode_alpha_payload(_other, _payload, _width, _height) do
    {:error, :unsupported_alpha_compression}
  end

  defp apply_alpha_filter(0, raw_alpha, _width, _height), do: raw_alpha

  defp apply_alpha_filter(filter, raw_alpha, width, height) do
    total = width * height
    out = :array.new(total, default: 0)

    final_arr =
      Enum.reduce(0..(height - 1), out, fn y, arr ->
        apply_alpha_filter_row(filter, raw_alpha, width, y, arr)
      end)

    for idx <- 0..(total - 1), into: <<>>, do: <<:array.get(idx, final_arr)>>
  end

  defp apply_alpha_filter_row(filter, raw_alpha, width, y, arr) do
    row_off = y * width

    Enum.reduce(0..(width - 1), arr, fn x, a ->
      idx = row_off + x
      src = :binary.at(raw_alpha, idx)
      pred = alpha_predictor(filter, x, y, idx, width, a)
      :array.set(idx, band(src + pred, 0xFF), a)
    end)
  end

  defp alpha_predictor(_filter, 0, 0, _idx, _width, _arr), do: 0
  defp alpha_predictor(1, 0, _y, idx, width, arr), do: :array.get(idx - width, arr)
  defp alpha_predictor(1, _x, _y, idx, _width, arr), do: :array.get(idx - 1, arr)
  defp alpha_predictor(2, _x, 0, idx, _width, arr), do: :array.get(idx - 1, arr)
  defp alpha_predictor(2, _x, _y, idx, width, arr), do: :array.get(idx - width, arr)
  defp alpha_predictor(3, _x, 0, idx, _width, arr), do: :array.get(idx - 1, arr)
  defp alpha_predictor(3, 0, _y, idx, width, arr), do: :array.get(idx - width, arr)

  defp alpha_predictor(3, _x, _y, idx, width, arr) do
    left = :array.get(idx - 1, arr)
    top = :array.get(idx - width, arr)
    top_left = :array.get(idx - width - 1, arr)
    clamp255(left + top - top_left)
  end

  defp attach_alpha_plane(decoded, alpha_bin) do
    if all_opaque?(alpha_bin) do
      {:ok, decoded}
    else
      {:ok, %{decoded | alpha_data: alpha_bin, has_alpha: true}}
    end
  end

  defp all_opaque?(<<>>), do: true
  defp all_opaque?(<<0xFF, rest::binary>>), do: all_opaque?(rest)
  defp all_opaque?(_bin), do: false

  defp skip_riff_padding(<<_pad, rest::binary>>, chunk_size) when rem(chunk_size, 2) == 1,
    do: rest

  defp skip_riff_padding(rest, _chunk_size), do: rest

  # --- VP8L Bitstream Decoding ---

  defp decode_vp8l(vp8l_payload) do
    reader = new_reader(vp8l_payload)

    with {:ok, header, reader} <- read_vp8l_header(reader),
         {:ok, transforms, encoded_width, reader} <-
           read_transforms(reader, header.width, header.height, [], MapSet.new()),
         {:ok, pixels, _reader} <-
           decode_image_stream(reader, encoded_width, header.height, true),
         {:ok, final_pixels} <-
           apply_inverse_transforms(transforms, pixels, header.height) do
      {rgb_data, alpha_data, has_alpha} =
        split_argb_pixels(final_pixels, header.width * header.height, header.alpha_is_used)

      {:ok,
       %{
         width: header.width,
         height: header.height,
         rgb_data: rgb_data,
         alpha_data: alpha_data,
         has_alpha: has_alpha,
         color_space: :device_rgb,
         bits_per_component: 8
       }}
    end
  end

  defp read_vp8l_header(reader) do
    with {:ok, sig, reader} <- read_bits(reader, 8),
         :ok <- validate_signature(sig),
         {:ok, width_minus_1, reader} <- read_bits(reader, 14),
         {:ok, height_minus_1, reader} <- read_bits(reader, 14),
         {:ok, alpha_bit, reader} <- read_bits(reader, 1),
         {:ok, version, reader} <- read_bits(reader, 3),
         :ok <- validate_version(version) do
      {:ok,
       %{
         width: width_minus_1 + 1,
         height: height_minus_1 + 1,
         alpha_is_used: alpha_bit == 1
       }, reader}
    end
  end

  defp validate_signature(@vp8l_signature), do: :ok
  defp validate_signature(_other), do: {:error, :invalid_vp8l_signature}

  defp validate_version(0), do: :ok
  defp validate_version(version), do: {:error, {:unsupported_vp8l_version, version}}

  # --- Transforms ---

  defp read_transforms(reader, width, height, acc, seen) do
    with {:ok, has_transform, reader} <- read_bits(reader, 1) do
      if has_transform == 0 do
        {:ok, acc, width, reader}
      else
        read_next_transform(reader, width, height, acc, seen)
      end
    end
  end

  defp read_next_transform(reader, width, height, acc, seen) do
    with {:ok, transform_type, reader} <- read_bits(reader, 2),
         :ok <- ensure_unique_transform(seen, transform_type),
         {:ok, transform, next_width, reader} <-
           parse_transform(transform_type, reader, width, height) do
      read_transforms(
        reader,
        next_width,
        height,
        [transform | acc],
        MapSet.put(seen, transform_type)
      )
    end
  end

  defp ensure_unique_transform(seen, transform_type) do
    if MapSet.member?(seen, transform_type) do
      {:error, :duplicate_transform}
    else
      :ok
    end
  end

  defp parse_transform(0, reader, width, height) do
    with {:ok, bits_raw, reader} <- read_bits(reader, 3) do
      size_bits = bits_raw + 2
      t_width = subsample_size(width, size_bits)
      t_height = subsample_size(height, size_bits)

      with {:ok, data, reader} <- decode_image_stream(reader, t_width, t_height, false) do
        {:ok, {:predictor, size_bits, t_width, width, data}, width, reader}
      end
    end
  end

  defp parse_transform(1, reader, width, height) do
    with {:ok, bits_raw, reader} <- read_bits(reader, 3) do
      size_bits = bits_raw + 2
      t_width = subsample_size(width, size_bits)
      t_height = subsample_size(height, size_bits)

      with {:ok, data, reader} <- decode_image_stream(reader, t_width, t_height, false) do
        {:ok, {:color, size_bits, t_width, width, data}, width, reader}
      end
    end
  end

  defp parse_transform(2, reader, width, _height) do
    {:ok, {:subtract_green, width}, width, reader}
  end

  defp parse_transform(3, reader, width, _height) do
    with {:ok, table_size_minus_1, reader} <- read_bits(reader, 8) do
      color_table_size = table_size_minus_1 + 1

      with {:ok, raw_palette, reader} <-
             decode_image_stream(reader, color_table_size, 1, false) do
        palette = decode_color_palette(raw_palette, color_table_size)
        width_bits = color_indexing_width_bits(color_table_size)
        next_width = subsample_size(width, width_bits)

        {:ok, {:color_indexing, width_bits, next_width, width, palette}, next_width, reader}
      end
    end
  end

  defp color_indexing_width_bits(size) when size <= 2, do: 3
  defp color_indexing_width_bits(size) when size <= 4, do: 2
  defp color_indexing_width_bits(size) when size <= 16, do: 1
  defp color_indexing_width_bits(_size), do: 0

  defp decode_color_palette(raw_palette, size) do
    {palette, _prev} =
      Enum.reduce(0..(size - 1), {:array.new(size, default: 0), 0}, fn idx, {arr, prev} ->
        raw = :array.get(idx, raw_palette)
        entry = if idx == 0, do: raw, else: add_pixels(raw, prev)
        {:array.set(idx, entry, arr), entry}
      end)

    palette
  end

  # --- Image Stream Decoding ---

  defp decode_image_stream(reader, width, height, is_top_level) do
    with {:ok, cache_bits, reader} <- read_color_cache_bits(reader),
         {:ok, meta, reader} <- read_meta_huffman(reader, width, height, is_top_level),
         {:ok, groups, reader} <-
           read_huffman_groups(reader, meta.num_groups, cache_size(cache_bits)) do
      ctx = %{
        width: width,
        num_pixels: width * height,
        cache_bits: cache_bits,
        meta: meta,
        groups: groups
      }

      pixels = :array.new(ctx.num_pixels, default: 0)
      color_cache = if cache_bits > 0, do: :array.new(bsl(1, cache_bits), default: 0), else: nil
      decode_pixels(reader, 0, pixels, color_cache, ctx)
    end
  end

  defp read_color_cache_bits(reader) do
    with {:ok, use_cache, reader} <- read_bits(reader, 1) do
      if use_cache == 0, do: {:ok, 0, reader}, else: read_enabled_color_cache_bits(reader)
    end
  end

  defp read_enabled_color_cache_bits(reader) do
    with {:ok, bits, reader} <- read_bits(reader, 4) do
      if bits in 1..11, do: {:ok, bits, reader}, else: {:error, :invalid_color_cache_bits}
    end
  end

  defp cache_size(0), do: 0
  defp cache_size(bits), do: bsl(1, bits)

  defp read_meta_huffman(reader, _width, _height, false) do
    {:ok, %{bits: 0, xsize: 0, image: nil, num_groups: 1}, reader}
  end

  defp read_meta_huffman(reader, width, height, true) do
    with {:ok, use_meta, reader} <- read_bits(reader, 1) do
      if use_meta == 0 do
        {:ok, %{bits: 0, xsize: 0, image: nil, num_groups: 1}, reader}
      else
        decode_meta_huffman_image(reader, width, height)
      end
    end
  end

  defp decode_meta_huffman_image(reader, width, height) do
    with {:ok, bits_raw, reader} <- read_bits(reader, 3),
         huff_bits = bits_raw + 2,
         xsize = subsample_size(width, huff_bits),
         ysize = subsample_size(height, huff_bits),
         {:ok, huff_img, reader} <- decode_image_stream(reader, xsize, ysize, false) do
      max_group = max_huffman_group_index(huff_img, xsize * ysize)

      {:ok,
       %{
         bits: huff_bits,
         xsize: xsize,
         image: huff_img,
         num_groups: max_group + 1
       }, reader}
    end
  end

  defp max_huffman_group_index(huff_img, count) do
    Enum.reduce(0..(count - 1), 0, fn idx, acc ->
      pixel = :array.get(idx, huff_img)
      group_id = band(bsr(pixel, 8), 0xFFFF)
      max(acc, group_id)
    end)
  end

  defp read_huffman_groups(reader, num_groups, color_cache_size) do
    read_huffman_groups_loop(reader, num_groups, color_cache_size, [])
  end

  defp read_huffman_groups_loop(reader, 0, _cache_size, acc) do
    {:ok, acc |> Enum.reverse() |> List.to_tuple(), reader}
  end

  defp read_huffman_groups_loop(reader, remaining, cache_size, acc) do
    with {:ok, green_tree, reader} <- read_huffman_code(reader, 256 + 24 + cache_size),
         {:ok, red_tree, reader} <- read_huffman_code(reader, 256),
         {:ok, blue_tree, reader} <- read_huffman_code(reader, 256),
         {:ok, alpha_tree, reader} <- read_huffman_code(reader, 256),
         {:ok, dist_tree, reader} <- read_huffman_code(reader, 40) do
      group = {green_tree, red_tree, blue_tree, alpha_tree, dist_tree}
      read_huffman_groups_loop(reader, remaining - 1, cache_size, [group | acc])
    end
  end

  # --- Pixel Decoding Loop ---

  defp decode_pixels(reader, pos, pixels, _color_cache, %{num_pixels: num_pixels})
       when pos >= num_pixels do
    {:ok, pixels, reader}
  end

  defp decode_pixels(reader, pos, pixels, color_cache, ctx) do
    group = select_huffman_group(pos, ctx)
    {green_tree, _red_tree, _blue_tree, _alpha_tree, dist_tree} = group

    with {:ok, symbol, reader} <- decode_symbol(reader, green_tree) do
      cond do
        symbol < 256 ->
          decode_literal_pixel(reader, pos, symbol, group, pixels, color_cache, ctx)

        symbol < 280 ->
          decode_lz77_pixels(reader, pos, symbol - 256, dist_tree, pixels, color_cache, ctx)

        true ->
          decode_cache_pixel(reader, pos, symbol - 280, pixels, color_cache, ctx)
      end
    end
  end

  defp select_huffman_group(_pos, %{meta: %{image: nil}, groups: groups}), do: elem(groups, 0)

  defp select_huffman_group(pos, %{width: width, meta: meta, groups: groups}) do
    x = rem(pos, width)
    y = div(pos, width)
    idx = bsr(y, meta.bits) * meta.xsize + bsr(x, meta.bits)
    group_id = band(bsr(:array.get(idx, meta.image), 8), 0xFFFF)
    elem(groups, group_id)
  end

  defp decode_literal_pixel(
         reader,
         pos,
         green,
         {_green_tree, red_tree, blue_tree, alpha_tree, _dist_tree},
         pixels,
         color_cache,
         ctx
       ) do
    with {:ok, red, reader} <- decode_symbol(reader, red_tree),
         {:ok, blue, reader} <- decode_symbol(reader, blue_tree),
         {:ok, alpha, reader} <- decode_symbol(reader, alpha_tree) do
      argb = pack_argb(alpha, red, green, blue)
      pixels = :array.set(pos, argb, pixels)
      color_cache = maybe_insert_cache(color_cache, ctx.cache_bits, argb)
      decode_pixels(reader, pos + 1, pixels, color_cache, ctx)
    end
  end

  defp decode_lz77_pixels(reader, pos, length_prefix, dist_tree, pixels, color_cache, ctx) do
    with {:ok, length, reader} <- decode_prefix_code(reader, length_prefix),
         {:ok, dist_prefix, reader} <- decode_symbol(reader, dist_tree),
         {:ok, dist_code, reader} <- decode_prefix_code(reader, dist_prefix) do
      distance = plane_code_to_distance(ctx.width, dist_code)

      if distance > pos or pos + length > ctx.num_pixels do
        {:error, :invalid_lz77_reference}
      else
        {pixels, color_cache} =
          copy_lz77(pos, distance, length, pixels, color_cache, ctx.cache_bits)

        decode_pixels(reader, pos + length, pixels, color_cache, ctx)
      end
    end
  end

  defp decode_cache_pixel(_reader, _pos, _cache_idx, _pixels, nil, _ctx) do
    {:error, :invalid_color_cache_bits}
  end

  defp decode_cache_pixel(reader, pos, cache_idx, pixels, color_cache, ctx) do
    if cache_idx >= :array.size(color_cache) do
      {:error, :invalid_color_cache_bits}
    else
      argb = :array.get(cache_idx, color_cache)
      pixels = :array.set(pos, argb, pixels)
      decode_pixels(reader, pos + 1, pixels, color_cache, ctx)
    end
  end

  defp copy_lz77(_pos, _distance, 0, pixels, color_cache, _cache_bits) do
    {pixels, color_cache}
  end

  defp copy_lz77(pos, distance, remaining, pixels, color_cache, cache_bits) do
    argb = :array.get(pos - distance, pixels)
    pixels = :array.set(pos, argb, pixels)
    color_cache = maybe_insert_cache(color_cache, cache_bits, argb)
    copy_lz77(pos + 1, distance, remaining - 1, pixels, color_cache, cache_bits)
  end

  defp maybe_insert_cache(nil, 0, _argb), do: nil

  defp maybe_insert_cache(cache, cache_bits, argb) do
    idx = bsr(band(@color_cache_multiplier * argb, 0xFFFFFFFF), 32 - cache_bits)
    :array.set(idx, argb, cache)
  end

  defp decode_prefix_code(reader, prefix_code) when prefix_code < 4 do
    {:ok, prefix_code + 1, reader}
  end

  defp decode_prefix_code(reader, prefix_code) do
    extra_bits = bsr(prefix_code - 2, 1)
    offset = bsl(2 + band(prefix_code, 1), extra_bits)

    with {:ok, extra, reader} <- read_bits(reader, extra_bits) do
      {:ok, offset + extra + 1, reader}
    end
  end

  defp plane_code_to_distance(_xsize, plane_code) when plane_code > 120 do
    plane_code - 120
  end

  defp plane_code_to_distance(xsize, plane_code) do
    {xi, yi} = elem(@distance_map, plane_code - 1)
    dist = yi * xsize + xi
    if dist < 1, do: 1, else: dist
  end

  # --- Canonical Huffman Decoding ---

  defp read_huffman_code(reader, alphabet_size) do
    with {:ok, simple_code, reader} <- read_bits(reader, 1) do
      if simple_code == 1 do
        read_simple_huffman(reader, alphabet_size)
      else
        read_normal_huffman(reader, alphabet_size)
      end
    end
  end

  defp read_simple_huffman(reader, alphabet_size) do
    with {:ok, num_symbols_bit, reader} <- read_bits(reader, 1),
         {:ok, is_first_8bits, reader} <- read_bits(reader, 1),
         {:ok, sym0, reader} <- read_bits(reader, if(is_first_8bits == 1, do: 8, else: 1)) do
      build_simple_huffman(reader, num_symbols_bit, sym0, alphabet_size)
    end
  end

  defp build_simple_huffman(reader, 0, sym0, alphabet_size) when sym0 < alphabet_size do
    {:ok, {:leaf, sym0}, reader}
  end

  defp build_simple_huffman(reader, 1, sym0, alphabet_size) when sym0 < alphabet_size do
    with {:ok, sym1, reader} <- read_bits(reader, 8) do
      if sym1 < alphabet_size do
        {:ok, {:node, {:leaf, sym0}, {:leaf, sym1}}, reader}
      else
        {:error, :invalid_huffman_code}
      end
    end
  end

  defp build_simple_huffman(_reader, _num_symbols_bit, _sym0, _alphabet_size) do
    {:error, :invalid_huffman_code}
  end

  defp read_normal_huffman(reader, alphabet_size) do
    with {:ok, num_cl_raw, reader} <- read_bits(reader, 4),
         {:ok, cl_lengths, reader} <- read_code_length_code_lengths(reader, num_cl_raw + 4),
         {:ok, cl_tree} <- build_huffman_tree(cl_lengths),
         {:ok, max_symbol, reader} <- read_max_symbol(reader, alphabet_size),
         {:ok, sym_lengths, reader} <-
           decode_symbol_code_lengths(reader, cl_tree, alphabet_size, max_symbol),
         {:ok, tree} <- build_huffman_tree(sym_lengths) do
      {:ok, tree, reader}
    end
  end

  defp read_code_length_code_lengths(reader, count) do
    order = Enum.take(@code_length_order, count)

    with {:ok, lengths_map, reader} <- read_cl_entries(reader, order, %{}) do
      lengths = Enum.map(0..18, &Map.get(lengths_map, &1, 0))
      {:ok, lengths, reader}
    end
  end

  defp read_cl_entries(reader, [], acc), do: {:ok, acc, reader}

  defp read_cl_entries(reader, [idx | rest], acc) do
    with {:ok, len, reader} <- read_bits(reader, 3) do
      read_cl_entries(reader, rest, Map.put(acc, idx, len))
    end
  end

  defp read_max_symbol(reader, alphabet_size) do
    with {:ok, use_max, reader} <- read_bits(reader, 1) do
      if use_max == 0 do
        {:ok, alphabet_size, reader}
      else
        decode_max_symbol(reader, alphabet_size)
      end
    end
  end

  defp decode_max_symbol(reader, alphabet_size) do
    with {:ok, nbits_raw, reader} <- read_bits(reader, 3),
         {:ok, max_raw, reader} <- read_bits(reader, 2 + 2 * nbits_raw) do
      max_sym = 2 + max_raw

      if max_sym <= alphabet_size do
        {:ok, max_sym, reader}
      else
        {:error, :invalid_huffman_code}
      end
    end
  end

  defp decode_symbol_code_lengths(reader, cl_tree, alphabet_size, max_symbol) do
    decode_cl_loop(reader, cl_tree, alphabet_size, max_symbol, 0, 8, [])
  end

  defp decode_cl_loop(reader, _cl_tree, alphabet_size, max_rem, sym_idx, _prev_len, acc)
       when sym_idx >= alphabet_size or max_rem == 0 do
    if sym_idx > alphabet_size do
      {:error, :invalid_huffman_code}
    else
      padded = List.duplicate(0, alphabet_size - sym_idx) ++ acc
      {:ok, Enum.reverse(padded), reader}
    end
  end

  defp decode_cl_loop(reader, cl_tree, alphabet_size, max_rem, sym_idx, prev_len, acc) do
    with {:ok, code_len, reader} <- decode_symbol(reader, cl_tree) do
      apply_code_length_token(
        reader,
        cl_tree,
        code_len,
        alphabet_size,
        max_rem - 1,
        sym_idx,
        prev_len,
        acc
      )
    end
  end

  defp apply_code_length_token(
         reader,
         cl_tree,
         code_len,
         alphabet_size,
         max_rem,
         sym_idx,
         prev_len,
         acc
       )
       when code_len < 16 do
    next_prev = if code_len != 0, do: code_len, else: prev_len

    decode_cl_loop(reader, cl_tree, alphabet_size, max_rem, sym_idx + 1, next_prev, [
      code_len | acc
    ])
  end

  defp apply_code_length_token(
         reader,
         cl_tree,
         16,
         alphabet_size,
         max_rem,
         sym_idx,
         prev_len,
         acc
       ) do
    with {:ok, extra, reader} <- read_bits(reader, 2) do
      repeat = extra + 3
      next_acc = List.duplicate(prev_len, repeat) ++ acc

      decode_cl_loop(
        reader,
        cl_tree,
        alphabet_size,
        max_rem,
        sym_idx + repeat,
        prev_len,
        next_acc
      )
    end
  end

  defp apply_code_length_token(
         reader,
         cl_tree,
         17,
         alphabet_size,
         max_rem,
         sym_idx,
         prev_len,
         acc
       ) do
    with {:ok, extra, reader} <- read_bits(reader, 3) do
      repeat = extra + 3
      next_acc = List.duplicate(0, repeat) ++ acc

      decode_cl_loop(
        reader,
        cl_tree,
        alphabet_size,
        max_rem,
        sym_idx + repeat,
        prev_len,
        next_acc
      )
    end
  end

  defp apply_code_length_token(
         reader,
         cl_tree,
         18,
         alphabet_size,
         max_rem,
         sym_idx,
         prev_len,
         acc
       ) do
    with {:ok, extra, reader} <- read_bits(reader, 7) do
      repeat = extra + 11
      next_acc = List.duplicate(0, repeat) ++ acc

      decode_cl_loop(
        reader,
        cl_tree,
        alphabet_size,
        max_rem,
        sym_idx + repeat,
        prev_len,
        next_acc
      )
    end
  end

  defp build_huffman_tree(code_lengths) do
    non_zero =
      code_lengths
      |> Enum.with_index()
      |> Enum.filter(fn {len, _sym} -> len > 0 end)
      |> Enum.sort()

    case non_zero do
      [] ->
        {:error, :invalid_huffman_code}

      [{_len, sym}] ->
        {:ok, {:leaf, sym}}

      entries ->
        assign_and_insert_codes(entries)
    end
  end

  defp assign_and_insert_codes(entries) do
    {codes, _code, _prev_len} =
      Enum.reduce(entries, {[], 0, 0}, fn {len, sym}, {acc, code, prev_len} ->
        next_code = if prev_len == 0, do: 0, else: bsl(code + 1, len - prev_len)
        {[{next_code, len, sym} | acc], next_code, len}
      end)

    Enum.reduce_while(Enum.reverse(codes), {:ok, :empty}, fn {code, len, sym}, {:ok, tree} ->
      case insert_huffman_code(tree, code, len, sym) do
        {:ok, updated} -> {:cont, {:ok, updated}}
        {:error, _} = err -> {:halt, err}
      end
    end)
  end

  defp insert_huffman_code(:empty, _code, 0, sym), do: {:ok, {:leaf, sym}}
  defp insert_huffman_code({:leaf, _}, _code, _len, _sym), do: {:error, :invalid_huffman_code}

  defp insert_huffman_code(node, code, len, sym) when len > 0 do
    {left, right} =
      case node do
        :empty -> {:empty, :empty}
        {:node, l, r} -> {l, r}
      end

    bit = band(bsr(code, len - 1), 1)

    if bit == 0 do
      with {:ok, updated_left} <- insert_huffman_code(left, code, len - 1, sym) do
        {:ok, {:node, updated_left, right}}
      end
    else
      with {:ok, updated_right} <- insert_huffman_code(right, code, len - 1, sym) do
        {:ok, {:node, left, updated_right}}
      end
    end
  end

  defp decode_symbol(reader, {:leaf, sym}), do: {:ok, sym, reader}
  defp decode_symbol(_reader, :empty), do: {:error, :invalid_huffman_code}

  defp decode_symbol(reader, {:node, left, right}) do
    with {:ok, bit, reader} <- read_bits(reader, 1) do
      if bit == 0 do
        decode_symbol(reader, left)
      else
        decode_symbol(reader, right)
      end
    end
  end

  # --- Inverse Transforms ---

  defp apply_inverse_transforms([], pixels, _height), do: {:ok, pixels}

  defp apply_inverse_transforms([transform | rest], pixels, height) do
    updated = apply_inverse_transform(transform, pixels, height)
    apply_inverse_transforms(rest, updated, height)
  end

  defp apply_inverse_transform({:subtract_green, width}, pixels, height) do
    count = width * height

    Enum.reduce(0..(count - 1), pixels, fn idx, arr ->
      argb = :array.get(idx, arr)
      {a, r, g, b} = unpack_argb(argb)
      :array.set(idx, pack_argb(a, band(r + g, 0xFF), g, band(b + g, 0xFF)), arr)
    end)
  end

  defp apply_inverse_transform({:color, size_bits, t_width, width, t_data}, pixels, height) do
    Enum.reduce(0..(height - 1), pixels, fn y, arr ->
      row_offset = y * width
      t_row_offset = bsr(y, size_bits) * t_width

      Enum.reduce(0..(width - 1), arr, fn x, inner_arr ->
        idx = row_offset + x
        t_pixel = :array.get(t_row_offset + bsr(x, size_bits), t_data)
        updated = apply_color_transform_pixel(:array.get(idx, inner_arr), t_pixel)
        :array.set(idx, updated, inner_arr)
      end)
    end)
  end

  defp apply_inverse_transform(
         {:color_indexing, width_bits, packed_width, width, palette},
         pixels,
         height
       ) do
    bits_per_pixel = bsr(8, width_bits)
    mask = bsl(1, bits_per_pixel) - 1
    palette_size = :array.size(palette)
    out = :array.new(width * height, default: 0)

    Enum.reduce(0..(height - 1), out, fn y, arr ->
      src_row = y * packed_width
      dst_row = y * width

      Enum.reduce(0..(width - 1), arr, fn x, inner_arr ->
        packed = :array.get(src_row + bsr(x, width_bits), pixels)
        green = band(bsr(packed, 8), 0xFF)
        shift = band(x, bsl(1, width_bits) - 1) * bits_per_pixel
        color_idx = band(bsr(green, shift), mask)
        argb = palette_lookup(palette, palette_size, color_idx)
        :array.set(dst_row + x, argb, inner_arr)
      end)
    end)
  end

  defp apply_inverse_transform({:predictor, size_bits, t_width, width, t_data}, pixels, height) do
    pixels = :array.set(0, add_pixels(:array.get(0, pixels), 0xFF000000), pixels)
    pixels = apply_predictor_top_row(pixels, width)
    apply_predictor_remaining_rows(pixels, width, height, size_bits, t_width, t_data)
  end

  defp palette_lookup(palette, palette_size, color_idx) when color_idx < palette_size do
    :array.get(color_idx, palette)
  end

  defp palette_lookup(_palette, _palette_size, _color_idx), do: 0

  defp apply_predictor_top_row(pixels, width) when width <= 1, do: pixels

  defp apply_predictor_top_row(pixels, width) do
    Enum.reduce(1..(width - 1), pixels, fn x, arr ->
      pred = :array.get(x - 1, arr)
      :array.set(x, add_pixels(:array.get(x, arr), pred), arr)
    end)
  end

  defp apply_predictor_remaining_rows(pixels, _width, height, _size_bits, _t_width, _t_data)
       when height <= 1,
       do: pixels

  defp apply_predictor_remaining_rows(pixels, width, height, size_bits, t_width, t_data) do
    Enum.reduce(1..(height - 1), pixels, fn y, arr ->
      apply_predictor_row(y, width, size_bits, t_width, t_data, arr)
    end)
  end

  defp apply_predictor_row(y, width, size_bits, t_width, t_data, arr) do
    row_offset = y * width
    # Leftmost pixel (x = 0) predicted with Top
    top0 = :array.get(row_offset - width, arr)
    arr = :array.set(row_offset, add_pixels(:array.get(row_offset, arr), top0), arr)

    if width > 1 do
      t_row_offset = bsr(y, size_bits) * t_width

      Enum.reduce(1..(width - 1), arr, fn x, inner_arr ->
        idx = row_offset + x
        mode = band(bsr(:array.get(t_row_offset + bsr(x, size_bits), t_data), 8), 0xFF)
        left = :array.get(idx - 1, inner_arr)
        top = :array.get(idx - width, inner_arr)
        top_left = :array.get(idx - width - 1, inner_arr)
        top_right = :array.get(idx - width + 1, inner_arr)
        pred = predict_mode(mode, left, top, top_left, top_right)
        :array.set(idx, add_pixels(:array.get(idx, inner_arr), pred), inner_arr)
      end)
    else
      arr
    end
  end

  defp predict_mode(0, _l, _t, _tl, _tr), do: 0xFF000000
  defp predict_mode(1, l, _t, _tl, _tr), do: l
  defp predict_mode(2, _l, t, _tl, _tr), do: t
  defp predict_mode(3, _l, _t, _tl, tr), do: tr
  defp predict_mode(4, _l, _t, tl, _tr), do: tl
  defp predict_mode(5, l, t, _tl, tr), do: average2(average2(l, tr), t)
  defp predict_mode(6, l, _t, tl, _tr), do: average2(l, tl)
  defp predict_mode(7, l, t, _tl, _tr), do: average2(l, t)
  defp predict_mode(8, _l, t, tl, _tr), do: average2(tl, t)
  defp predict_mode(9, _l, t, _tl, tr), do: average2(t, tr)
  defp predict_mode(10, l, t, tl, tr), do: average2(average2(l, tl), average2(t, tr))
  defp predict_mode(11, l, t, tl, _tr), do: select_predictor(l, t, tl)
  defp predict_mode(12, l, t, tl, _tr), do: clamp_add_subtract_full(l, t, tl)
  defp predict_mode(13, l, t, tl, _tr), do: clamp_add_subtract_half(average2(l, t), tl)
  defp predict_mode(_other, _l, _t, _tl, _tr), do: 0xFF000000

  defp apply_color_transform_pixel(argb, t_pixel) do
    {a, r, g, b} = unpack_argb(argb)
    green_to_red = signed8(band(t_pixel, 0xFF))
    green_to_blue = signed8(band(bsr(t_pixel, 8), 0xFF))
    red_to_blue = signed8(band(bsr(t_pixel, 16), 0xFF))

    sg = signed8(g)
    tmp_red = band(r + color_transform_delta(green_to_red, sg), 0xFF)
    tmp_blue = band(b + color_transform_delta(green_to_blue, sg), 0xFF)
    tmp_blue = band(tmp_blue + color_transform_delta(red_to_blue, signed8(tmp_red)), 0xFF)
    pack_argb(a, tmp_red, g, tmp_blue)
  end

  defp color_transform_delta(t, c), do: bsr(t * c, 5)
  defp signed8(v) when v >= 128, do: v - 256
  defp signed8(v), do: v

  defp add_pixels(p1, p2) do
    {a1, r1, g1, b1} = unpack_argb(p1)
    {a2, r2, g2, b2} = unpack_argb(p2)
    pack_argb(band(a1 + a2, 0xFF), band(r1 + r2, 0xFF), band(g1 + g2, 0xFF), band(b1 + b2, 0xFF))
  end

  defp average2(p1, p2) do
    {a1, r1, g1, b1} = unpack_argb(p1)
    {a2, r2, g2, b2} = unpack_argb(p2)
    pack_argb(bsr(a1 + a2, 1), bsr(r1 + r2, 1), bsr(g1 + g2, 1), bsr(b1 + b2, 1))
  end

  defp select_predictor(l, t, tl) do
    {al, rl, gl, bl} = unpack_argb(l)
    {at, rt, gt, bt} = unpack_argb(t)
    {atl, rtl, gtl, btl} = unpack_argb(tl)

    pa = al + at - atl
    pr = rl + rt - rtl
    pg = gl + gt - gtl
    pb = bl + bt - btl

    pl = abs(pa - al) + abs(pr - rl) + abs(pg - gl) + abs(pb - bl)
    pt = abs(pa - at) + abs(pr - rt) + abs(pg - gt) + abs(pb - bt)

    if pl < pt, do: l, else: t
  end

  defp clamp_add_subtract_full(l, t, tl) do
    {al, rl, gl, bl} = unpack_argb(l)
    {at, rt, gt, bt} = unpack_argb(t)
    {atl, rtl, gtl, btl} = unpack_argb(tl)

    pack_argb(
      clamp255(al + at - atl),
      clamp255(rl + rt - rtl),
      clamp255(gl + gt - gtl),
      clamp255(bl + bt - btl)
    )
  end

  defp clamp_add_subtract_half(a, b) do
    {aa, ra, ga, ba} = unpack_argb(a)
    {ab, rb, gb, bb} = unpack_argb(b)

    pack_argb(
      clamp255(aa + div(aa - ab, 2)),
      clamp255(ra + div(ra - rb, 2)),
      clamp255(ga + div(ga - gb, 2)),
      clamp255(ba + div(ba - bb, 2))
    )
  end

  defp clamp255(v) when v < 0, do: 0
  defp clamp255(v) when v > 255, do: 255
  defp clamp255(v), do: v

  # --- Pixel Plane Splitting ---

  defp split_argb_pixels(pixels, num_pixels, alpha_is_used) do
    {rgb_iodata, alpha_iodata, all_opaque} =
      Enum.reduce(0..(num_pixels - 1), {[], [], true}, fn idx, {rgb_acc, alpha_acc, opaque} ->
        {a, r, g, b} = unpack_argb(:array.get(idx, pixels))
        next_opaque = opaque and a == 0xFF
        {[<<r, g, b>> | rgb_acc], [<<a>> | alpha_acc], next_opaque}
      end)

    rgb_data = rgb_iodata |> Enum.reverse() |> IO.iodata_to_binary()

    if alpha_is_used and not all_opaque do
      alpha_data = alpha_iodata |> Enum.reverse() |> IO.iodata_to_binary()
      {rgb_data, alpha_data, true}
    else
      {rgb_data, nil, false}
    end
  end

  # --- Bit Reader (LSB-first) ---

  defp new_reader(binary), do: {binary, 0, 0}

  defp read_bits(reader, 0), do: {:ok, 0, reader}

  defp read_bits(reader, n) do
    with {:ok, {bin, acc, cnt}} <- ensure_bits(reader, n) do
      val = band(acc, bsl(1, n) - 1)
      {:ok, val, {bin, bsr(acc, n), cnt - n}}
    end
  end

  defp ensure_bits({_bin, _acc, cnt} = reader, n) when cnt >= n, do: {:ok, reader}

  defp ensure_bits({<<byte, rest::binary>>, acc, cnt}, n) do
    ensure_bits({rest, bor(acc, bsl(byte, cnt)), cnt + 8}, n)
  end

  defp ensure_bits({<<>>, _acc, _cnt}, _n), do: {:error, :unexpected_eof}

  # --- Utility Helpers ---

  defp subsample_size(size, bits), do: bsr(size + bsl(1, bits) - 1, bits)

  defp pack_argb(a, r, g, b), do: bor(bor(bsl(a, 24), bsl(r, 16)), bor(bsl(g, 8), b))

  defp unpack_argb(argb) do
    {
      band(bsr(argb, 24), 0xFF),
      band(bsr(argb, 16), 0xFF),
      band(bsr(argb, 8), 0xFF),
      band(argb, 0xFF)
    }
  end

  defp format_error(:invalid_webp), do: "binary does not start with a RIFF WEBP header"
  defp format_error(:truncated_riff), do: "RIFF container is truncated"
  defp format_error(:truncated_chunk), do: "RIFF chunk is truncated"
  defp format_error(:invalid_webp_lossy), do: "invalid lossy VP8 WebP bitstream"
  defp format_error(:unsupported_vp8_interframe), do: "VP8 interframe is not supported"
  defp format_error(:truncated_vp8_frame), do: "VP8 frame is truncated"
  defp format_error(:invalid_alpha_chunk), do: "invalid WebP ALPH chunk"
  defp format_error(:unsupported_alpha_compression), do: "unsupported WebP ALPH compression"
  defp format_error(:missing_vp8l_chunk), do: "missing WebP image chunk"
  defp format_error(:invalid_vp8l_signature), do: "invalid VP8L signature byte"
  defp format_error(:unexpected_eof), do: "unexpected end of VP8L bitstream"
  defp format_error(:invalid_color_cache_bits), do: "invalid VP8L color cache bits"
  defp format_error(:invalid_huffman_code), do: "invalid VP8L Huffman code"
  defp format_error(:invalid_lz77_reference), do: "invalid VP8L LZ77 backward reference"
  defp format_error(:duplicate_transform), do: "duplicate VP8L transform"

  defp format_error({:unsupported_vp8l_version, version}),
    do: "unsupported VP8L version #{version}"

  # --- Minimal Spec-Compliant VP8L Encoder Helper (for tests) ---

  defp bytes_to_argb_list(bytes, true) do
    for <<r, g, b, a <- bytes>>, do: {a, r, g, b}
  end

  defp bytes_to_argb_list(bytes, false) do
    for <<r, g, b <- bytes>>, do: {0xFF, r, g, b}
  end

  defp write_channel_huffman(writer, values, alphabet_size) do
    unique = values |> Enum.uniq() |> Enum.sort()

    case unique do
      [sym] ->
        {write_simple_one_symbol(writer, sym), %{sym => {0, 0}}}

      [sym0, sym1] ->
        {write_simple_two_symbols(writer, sym0, sym1), %{sym0 => {0, 1}, sym1 => {1, 1}}}

      _many ->
        write_fixed_8bit_normal_huffman(writer, alphabet_size)
    end
  end

  defp write_simple_one_symbol(writer, sym) do
    is_8bit = if sym > 1, do: 1, else: 0
    sym_bits = if is_8bit == 1, do: 8, else: 1

    writer
    |> write_bits(1, 1)
    |> write_bits(0, 1)
    |> write_bits(is_8bit, 1)
    |> write_bits(sym, sym_bits)
  end

  defp write_simple_two_symbols(writer, sym0, sym1) do
    is_8bit = if sym0 > 1, do: 1, else: 0
    sym0_bits = if is_8bit == 1, do: 8, else: 1

    writer
    |> write_bits(1, 1)
    |> write_bits(1, 1)
    |> write_bits(is_8bit, 1)
    |> write_bits(sym0, sym0_bits)
    |> write_bits(sym1, 8)
  end

  # Emits a normal canonical Huffman tree where symbols 0..255 all have code length 8.
  # Code-length tree has 2 symbols: len=8 (code 0, 1 bit) and repeat-16 (code 1, 1 bit)
  # Wait: simpler! Code-length tree with just symbol 8 (code len 1) and symbol 16 (code len 1)
  # -> code_length_order indices: 17, 18, 0, 1, 2, 3, 4, 5, 16, 6, 7, 8 (12 entries -> num_cl = 12 - 4 = 8)
  defp write_fixed_8bit_normal_huffman(writer, _alphabet_size) do
    # Code-length lengths for first 12 entries of @code_length_order:
    # [17:0, 18:0, 0:0, 1:0, 2:0, 3:0, 4:0, 5:0, 16:1, 6:0, 7:0, 8:1]
    # Canonical codes for cl_tree: sym 8 -> code 0 (1 bit), sym 16 -> code 1 (1 bit)
    cl_values = [0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 1]

    writer =
      writer
      |> write_bits(0, 1)
      |> write_bits(length(cl_values) - 4, 4)

    writer = Enum.reduce(cl_values, writer, fn len, acc -> write_bits(acc, len, 3) end)

    # use_max_symbol = 1, nbits_raw = 2 (length_nbits = 6), max_symbol = 44 (1 + 42*6 + 3 = 256)
    # 1 literal `8` (1 sym) + 42 * repeat-16(extra=3 => 6 syms = 252) + 1 * repeat-16(extra=0 => 3 syms) = 256!
    # Total tokens = 1 + 42 + 1 = 44 => max_raw = 44 - 2 = 42 (fits in 6 bits!)
    writer =
      writer
      |> write_bits(1, 1)
      |> write_bits(2, 3)
      |> write_bits(42, 6)
      # Token 1: literal 8 (cl code 0, 1 bit)
      |> write_bits(0, 1)

    writer =
      Enum.reduce(1..42, writer, fn _, acc ->
        acc
        |> write_bits(1, 1)
        |> write_bits(3, 2)
      end)

    writer =
      writer
      |> write_bits(1, 1)
      |> write_bits(0, 2)

    codes = Map.new(0..255, fn sym -> {sym, {sym, 8}} end)
    {writer, codes}
  end

  defp write_huffman_symbol(writer, codes, sym) do
    {code, len} = Map.fetch!(codes, sym)
    write_msb_bits(writer, code, len)
  end

  defp write_msb_bits(writer, _code, 0), do: writer

  defp write_msb_bits(writer, code, len) do
    bit = band(bsr(code, len - 1), 1)
    write_msb_bits(write_bits(writer, bit, 1), code, len - 1)
  end

  defp write_bits({bytes, acc, cnt}, value, n) do
    masked = band(value, bsl(1, n) - 1)
    flush_whole_bytes({bytes, bor(acc, bsl(masked, cnt)), cnt + n})
  end

  defp flush_whole_bytes({bytes, acc, cnt}) when cnt >= 8 do
    flush_whole_bytes({[band(acc, 0xFF) | bytes], bsr(acc, 8), cnt - 8})
  end

  defp flush_whole_bytes(state), do: state

  defp flush_bits({bytes, _acc, 0}), do: bytes |> Enum.reverse() |> IO.iodata_to_binary()

  defp flush_bits({bytes, acc, _cnt}) do
    [band(acc, 0xFF) | bytes] |> Enum.reverse() |> IO.iodata_to_binary()
  end

  defp wrap_riff_chunk(fourcc, payload) do
    pad = if rem(byte_size(payload), 2) == 1, do: <<0>>, else: <<>>

    chunk =
      <<fourcc::binary-size(4), byte_size(payload)::32-little, payload::binary, pad::binary>>

    riff_size = 4 + byte_size(chunk)
    <<"RIFF", riff_size::32-little, "WEBP", chunk::binary>>
  end
end
