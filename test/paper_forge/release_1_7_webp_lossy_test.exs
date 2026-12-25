defmodule PaperForge.Release17WebPLossyTest do
  use ExUnit.Case, async: true

  import Bitwise

  alias PaperForge.{Document, ImageRegistry, Page, Stream, Writer}
  alias PaperForge.Images.{VP8, WebP}

  describe "VP8 lossy keyframe decoding" do
    test "decodes solid-color VP8 keyframes with exact dimensions and accurate RGB values" do
      for target = {tr, tg, tb} <- [{220, 60, 40}, {40, 180, 90}, {30, 80, 210}, {240, 240, 240}] do
        webp = VP8.encode_vp8_solid(16, 16, target)

        assert WebP.webp?(webp)
        assert {:ok, parsed} = WebP.parse(webp)
        assert parsed.width == 16
        assert parsed.height == 16
        assert parsed.has_alpha == false
        assert parsed.alpha_data == nil
        assert parsed.color_space == :device_rgb
        assert parsed.bits_per_component == 8
        assert byte_size(parsed.rgb_data) == 16 * 16 * 3

        <<r, g, b, _rest::binary>> = parsed.rgb_data
        assert abs(r - tr) <= 4
        assert abs(g - tg) <= 4
        assert abs(b - tb) <= 4

        # Every pixel in the solid 16x16 frame should be uniform
        assert parsed.rgb_data == :binary.copy(<<r, g, b>>, 16 * 16)
      end
    end

    test "decodes multi-macroblock 32x32 VP8 patterns accurately per quadrant" do
      quadrants = %{
        {0, 0} => {180, 100, 160},
        {1, 0} => {80, 170, 90},
        {0, 1} => {140, 80, 200},
        {1, 1} => {210, 128, 128}
      }

      webp =
        VP8.encode_vp8_blocks(32, 32, fn mb_x, mb_y -> Map.fetch!(quadrants, {mb_x, mb_y}) end)

      assert {:ok, parsed} = WebP.parse(webp)
      assert parsed.width == 32
      assert parsed.height == 32
      assert byte_size(parsed.rgb_data) == 32 * 32 * 3

      for {{mb_x, mb_y}, {ty, tu, tv}} <- quadrants do
        {er, eg, eb} = yuv_to_rgb(ty, tu, tv)
        px = mb_x * 16 + 8
        py = mb_y * 16 + 8
        {r, g, b} = pixel_at(parsed.rgb_data, 32, px, py)

        assert abs(r - er) <= 2
        assert abs(g - eg) <= 2
        assert abs(b - eb) <= 2
      end
    end

    test "decodes non-multiple-of-16 dimensions (20x18) cropped to exact frame size" do
      webp =
        VP8.encode_vp8_blocks(20, 18, fn
          0, 0 -> {200, 100, 150}
          1, 0 -> {100, 160, 100}
          0, 1 -> {150, 128, 190}
          1, 1 -> {70, 128, 128}
        end)

      assert {:ok, parsed} = WebP.parse(webp)
      assert parsed.width == 20
      assert parsed.height == 18
      assert byte_size(parsed.rgb_data) == 20 * 18 * 3

      {r_tl, g_tl, b_tl} = pixel_at(parsed.rgb_data, 20, 4, 4)
      {er_tl, eg_tl, eb_tl} = yuv_to_rgb(200, 100, 150)
      assert abs(r_tl - er_tl) <= 2
      assert abs(g_tl - eg_tl) <= 2
      assert abs(b_tl - eb_tl) <= 2

      {r_br, g_br, b_br} = pixel_at(parsed.rgb_data, 20, 19, 17)
      {er_br, eg_br, eb_br} = yuv_to_rgb(70, 128, 128)
      assert abs(r_br - er_br) <= 2
      assert abs(g_br - eg_br) <= 2
      assert abs(b_br - eb_br) <= 2
    end
  end

  describe "VP8X + ALPH chunk decoding" do
    test "decodes uncompressed ALPH with none, horizontal, vertical, and gradient filters" do
      width = 20
      height = 18

      alpha =
        for y <- 0..(height - 1), x <- 0..(width - 1), into: <<>> do
          <<rem(x * 11 + y * 7 + 32, 256)>>
        end

      vp8_chunk = extract_vp8_chunk(VP8.encode_vp8_solid(width, height, {180, 90, 40}))

      for filter <- 0..3 do
        filtered_payload = encode_alpha_filter(filter, alpha, width, height)
        alph_header = bsl(filter, 2)
        alph_payload = <<alph_header, filtered_payload::binary>>
        webp = build_vp8x_with_alph(width, height, alph_payload, vp8_chunk)

        assert {:ok, parsed} = WebP.parse(webp)
        assert parsed.width == width
        assert parsed.height == height
        assert parsed.has_alpha == true
        assert parsed.alpha_data == alpha
      end
    end

    test "decodes VP8L-compressed ALPH chunk accurately" do
      width = 16
      height = 16

      alpha =
        for y <- 0..(height - 1), x <- 0..(width - 1), into: <<>> do
          <<rem(x * 15 + y * 9 + 40, 256)>>
        end

      # Encode alpha values in the green channel of a VP8L image, then strip the 5-byte VP8L header
      rgb_with_alpha_in_green = for <<a <- alpha>>, into: <<>>, do: <<0, a, 0>>

      vp8l_webp =
        WebP.encode_vp8l_uncompressed(width, height, rgb_with_alpha_in_green, has_alpha: false)

      <<"RIFF", _::32-little, "WEBP", "VP8L", vp8l_size::32-little,
        vp8l_payload::binary-size(vp8l_size), _::binary>> = vp8l_webp

      <<_vp8l_header::binary-size(5), headerless_vp8l::binary>> = vp8l_payload

      # compression = 1 (VP8L), filter = 0 (none)
      alph_payload = <<1, headerless_vp8l::binary>>
      vp8_chunk = extract_vp8_chunk(VP8.encode_vp8_solid(width, height, {60, 140, 200}))
      webp = build_vp8x_with_alph(width, height, alph_payload, vp8_chunk)

      assert {:ok, parsed} = WebP.parse(webp)
      assert parsed.width == width
      assert parsed.height == height
      assert parsed.has_alpha == true
      assert parsed.alpha_data == alpha
    end

    test "omits alpha_data when ALPH chunk is completely opaque" do
      width = 16
      height = 16
      opaque_alpha = :binary.copy(<<255>>, width * height)
      vp8_chunk = extract_vp8_chunk(VP8.encode_vp8_solid(width, height, {100, 100, 100}))
      webp = build_vp8x_with_alph(width, height, <<0, opaque_alpha::binary>>, vp8_chunk)

      assert {:ok, parsed} = WebP.parse(webp)
      assert parsed.has_alpha == false
      assert parsed.alpha_data == nil
    end
  end

  describe "malformed and truncated VP8 / ALPH safety" do
    test "returns clean error tuples on malformed or truncated VP8 payloads" do
      assert {:error, :invalid_webp_lossy} = VP8.decode(<<>>)
      assert {:error, :invalid_webp_lossy} = VP8.decode(<<0, 0, 0, 1, 2, 3>>)

      assert {:error, :unsupported_vp8_interframe} =
               VP8.decode(<<1, 0, 0, 0x9D, 0x01, 0x2A, 16, 0, 16, 0>>)

      assert {:error, :invalid_webp_lossy} =
               VP8.decode(<<0x20, 0, 0, 0x9D, 0x01, 0x2A, 0, 0, 16, 0, 0>>)

      assert {:error, :truncated_vp8_frame} =
               VP8.decode(<<0xE0, 0x01, 0, 0x9D, 0x01, 0x2A, 16, 0, 16, 0, 0, 0>>)

      # Truncated valid bitstream at multiple cut points never crashes
      valid = VP8.encode_vp8_solid(16, 16, {120, 80, 40})

      <<"RIFF", _::32-little, "WEBP", "VP8 ", sz::32-little, payload::binary-size(sz), _::binary>> =
        valid

      for cut <- [0, 3, 9, 10, 12] do
        assert {:error, _reason} = VP8.decode(binary_part(payload, 0, cut))
      end
    end

    test "returns clean error tuples on malformed ALPH chunks" do
      vp8_chunk = extract_vp8_chunk(VP8.encode_vp8_solid(16, 16, {100, 150, 200}))

      empty_alph = build_vp8x_with_alph(16, 16, <<>>, vp8_chunk)
      assert {:error, :invalid_alpha_chunk} = WebP.parse(empty_alph)

      short_alph = build_vp8x_with_alph(16, 16, <<0, 1, 2, 3>>, vp8_chunk)
      assert {:error, :invalid_alpha_chunk} = WebP.parse(short_alph)

      bad_comp_alph = build_vp8x_with_alph(16, 16, <<2, 0, 0, 0>>, vp8_chunk)
      assert {:error, :unsupported_alpha_compression} = WebP.parse(bad_comp_alph)
    end
  end

  describe "native PDF embedding and deduplication" do
    test "embedding a lossy VP8 WebP across 3 pages produces 1 deduplicated Image XObject" do
      webp = VP8.encode_vp8_solid(16, 16, {210, 80, 50})
      {:ok, parsed} = WebP.parse(webp)

      doc = build_webp_doc(webp, 3)

      assert ImageRegistry.count(doc.image_registry) == 1
      assert ImageRegistry.smask_count(doc.image_registry) == 0

      {color_images, smasks} = partition_image_xobjects(doc)
      assert length(color_images) == 1
      assert smasks == []

      [img_obj] = color_images
      assert img_obj.value.dictionary["Width"] == 16
      assert img_obj.value.dictionary["Height"] == 16
      assert img_obj.value.dictionary["ColorSpace"] == {:name, "DeviceRGB"}
      assert :zlib.uncompress(img_obj.value.data) == parsed.rgb_data

      pdf1 = Writer.to_binary(doc)
      pdf2 = Writer.to_binary(build_webp_doc(webp, 3))
      assert String.starts_with?(pdf1, "%PDF-")
      assert pdf1 == pdf2
    end

    test "embedding a lossy VP8X + ALPH WebP across 3 pages produces 1 Image XObject and 1 SMask XObject" do
      width = 16
      height = 16

      alpha =
        for y <- 0..(height - 1), x <- 0..(width - 1), into: <<>> do
          <<rem(x * 13 + y * 11 + 48, 256)>>
        end

      vp8_chunk = extract_vp8_chunk(VP8.encode_vp8_solid(width, height, {50, 170, 220}))
      webp = build_vp8x_with_alph(width, height, <<0, alpha::binary>>, vp8_chunk)

      doc = build_webp_doc(webp, 3)

      assert ImageRegistry.count(doc.image_registry) == 1
      assert ImageRegistry.smask_count(doc.image_registry) == 1

      {color_images, smasks} = partition_image_xobjects(doc)
      assert length(color_images) == 1
      assert length(smasks) == 1

      [img_obj] = color_images
      [smask_obj] = smasks

      assert img_obj.value.dictionary["SMask"].object_id == smask_obj.id
      assert smask_obj.value.dictionary["ColorSpace"] == {:name, "DeviceGray"}
      assert smask_obj.value.dictionary["Width"] == width
      assert smask_obj.value.dictionary["Height"] == height

      expected_smask_rows =
        for <<row::binary-size(^width) <- alpha>>, into: <<>>, do: <<0, row::binary>>

      assert :zlib.uncompress(smask_obj.value.data) == expected_smask_rows

      pdf = Writer.to_binary(doc)
      assert String.starts_with?(pdf, "%PDF-")
      assert pdf == Writer.to_binary(build_webp_doc(webp, 3))
    end
  end

  # --- Test Helpers ---

  defp extract_vp8_chunk(<<"RIFF", _::32-little, "WEBP", vp8_chunk::binary>>), do: vp8_chunk

  defp build_vp8x_with_alph(width, height, alph_payload, vp8_chunk) do
    # VP8X flags: bit 4 (0x10) = has alpha
    vp8x_payload = <<0x10, 0, 0, 0, width - 1::24-little, height - 1::24-little>>
    vp8x_chunk = wrap_chunk("VP8X", vp8x_payload)
    alph_chunk = wrap_chunk("ALPH", alph_payload)
    body = vp8x_chunk <> alph_chunk <> vp8_chunk
    <<"RIFF", 4 + byte_size(body)::32-little, "WEBP", body::binary>>
  end

  defp wrap_chunk(fourcc, payload) do
    pad = if rem(byte_size(payload), 2) == 1, do: <<0>>, else: <<>>
    <<fourcc::binary-size(4), byte_size(payload)::32-little, payload::binary, pad::binary>>
  end

  defp encode_alpha_filter(0, alpha, _w, _h), do: alpha

  defp encode_alpha_filter(filter, alpha, w, h) do
    for y <- 0..(h - 1), x <- 0..(w - 1), into: <<>> do
      idx = y * w + x
      val = :binary.at(alpha, idx)
      pred = alpha_pred(filter, alpha, w, x, y, idx)
      <<band(val - pred, 0xFF)>>
    end
  end

  defp alpha_pred(_filter, _alpha, _w, 0, 0, _idx), do: 0
  defp alpha_pred(1, alpha, w, 0, _y, idx), do: :binary.at(alpha, idx - w)
  defp alpha_pred(1, alpha, _w, _x, _y, idx), do: :binary.at(alpha, idx - 1)
  defp alpha_pred(2, alpha, _w, _x, 0, idx), do: :binary.at(alpha, idx - 1)
  defp alpha_pred(2, alpha, w, _x, _y, idx), do: :binary.at(alpha, idx - w)
  defp alpha_pred(3, alpha, _w, _x, 0, idx), do: :binary.at(alpha, idx - 1)
  defp alpha_pred(3, alpha, w, 0, _y, idx), do: :binary.at(alpha, idx - w)

  defp alpha_pred(3, alpha, w, _x, _y, idx) do
    l = :binary.at(alpha, idx - 1)
    t = :binary.at(alpha, idx - w)
    tl = :binary.at(alpha, idx - w - 1)
    min(max(l + t - tl, 0), 255)
  end

  defp pixel_at(rgb_data, width, x, y) do
    off = (y * width + x) * 3
    <<r, g, b>> = binary_part(rgb_data, off, 3)
    {r, g, b}
  end

  defp yuv_to_rgb(y, u, v) do
    c = y - 16
    d = u - 128
    e = v - 128

    {
      min(max(bsr(298 * c + 409 * e + 128, 8), 0), 255),
      min(max(bsr(298 * c - 100 * d - 208 * e + 128, 8), 0), 255),
      min(max(bsr(298 * c + 516 * d + 128, 8), 0), 255)
    }
  end

  defp build_webp_doc(webp_data, page_count) do
    Enum.reduce(1..page_count, Document.new(), fn _idx, doc ->
      page =
        Page.new()
        |> Page.image(webp_data, x: 72, y: 500, width: 100, height: 100)

      PaperForge.add_page(doc, page)
    end)
  end

  defp partition_image_xobjects(document) do
    image_streams =
      document
      |> Document.objects()
      |> Enum.filter(fn object ->
        match?(
          %Stream{
            dictionary: %{
              "Type" => {:name, "XObject"},
              "Subtype" => {:name, "Image"}
            }
          },
          object.value
        )
      end)

    smask_ids =
      image_streams
      |> Enum.flat_map(fn obj ->
        case obj.value.dictionary["SMask"] do
          %{object_id: id} -> [id]
          _ -> []
        end
      end)
      |> MapSet.new()

    Enum.split_with(image_streams, fn obj -> not MapSet.member?(smask_ids, obj.id) end)
  end
end
