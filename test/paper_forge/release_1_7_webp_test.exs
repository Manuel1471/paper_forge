defmodule PaperForge.Release17WebPTest do
  use ExUnit.Case, async: true

  alias PaperForge.{Document, ImageRegistry, Page, PerformanceCache, Stream, Writer}
  alias PaperForge.Images.WebP

  describe "WebP.webp?/1" do
    test "detects valid RIFF WEBP containers and rejects PNG, JPEG, and garbage" do
      valid_webp =
        WebP.encode_vp8l_uncompressed(2, 2, <<10, 20, 30, 40, 50, 60, 10, 20, 30, 40, 50, 60>>)

      png_header = <<137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 0>>
      jpeg_header = <<0xFF, 0xD8, 0xFF, 0xE0, 0, 16, "JFIF", 0>>

      assert WebP.webp?(valid_webp)
      refute WebP.webp?(png_header)
      refute WebP.webp?(jpeg_header)
      refute WebP.webp?(<<"RIFF", 4::32-little, "WAVE">>)
      refute WebP.webp?(<<>>)
      refute WebP.webp?("not an image")
    end
  end

  describe "WebP.parse/1" do
    test "decodes RGB VP8L with simple Huffman codes accurately" do
      rgb = <<
        255,
        0,
        128,
        0,
        255,
        128,
        0,
        255,
        128,
        255,
        0,
        128
      >>

      webp = WebP.encode_vp8l_uncompressed(2, 2, rgb, has_alpha: false)

      assert {:ok, parsed} = WebP.parse(webp)
      assert parsed.width == 2
      assert parsed.height == 2
      assert parsed.rgb_data == rgb
      assert parsed.alpha_data == nil
      assert parsed.has_alpha == false
      assert parsed.color_space == :device_rgb
      assert parsed.bits_per_component == 8
    end

    test "decodes RGBA VP8L with SubtractGreen transform and simple Huffman codes" do
      rgba = <<
        200,
        100,
        50,
        255,
        200,
        100,
        50,
        128,
        200,
        100,
        50,
        128,
        200,
        100,
        50,
        255
      >>

      webp = WebP.encode_vp8l_uncompressed(2, 2, rgba, has_alpha: true, subtract_green: true)

      assert {:ok, parsed} = WebP.parse(webp)
      assert parsed.width == 2
      assert parsed.height == 2

      assert parsed.rgb_data == <<
               200,
               100,
               50,
               200,
               100,
               50,
               200,
               100,
               50,
               200,
               100,
               50
             >>

      assert parsed.alpha_data == <<255, 128, 128, 255>>
      assert parsed.has_alpha == true
      assert parsed.color_space == :device_rgb
      assert parsed.bits_per_component == 8
    end

    test "decodes multi-color RGBA VP8L using normal canonical Huffman trees and SubtractGreen" do
      pixels =
        for y <- 0..3, x <- 0..3, into: <<>> do
          r = rem(x * 53 + y * 29 + 10, 256)
          g = rem(x * 17 + y * 61 + 40, 256)
          b = rem(x * 89 + y * 13 + 70, 256)
          a = rem(x * 41 + y * 37 + 64, 256)
          <<r, g, b, a>>
        end

      webp = WebP.encode_vp8l_uncompressed(4, 4, pixels, has_alpha: true, subtract_green: true)

      assert {:ok, parsed} = WebP.parse(webp)
      assert parsed.width == 4
      assert parsed.height == 4
      assert parsed.has_alpha == true

      expected_rgb = for <<r, g, b, _a <- pixels>>, into: <<>>, do: <<r, g, b>>
      expected_alpha = for <<_r, _g, _b, a <- pixels>>, into: <<>>, do: <<a>>

      assert parsed.rgb_data == expected_rgb
      assert parsed.alpha_data == expected_alpha
    end

    test "omits alpha_data when alpha_is_used is true but all pixels are fully opaque" do
      rgba = <<
        10,
        20,
        30,
        255,
        40,
        50,
        60,
        255
      >>

      webp = WebP.encode_vp8l_uncompressed(2, 1, rgba, has_alpha: true)

      assert {:ok, parsed} = WebP.parse(webp)
      assert parsed.rgb_data == <<10, 20, 30, 40, 50, 60>>
      assert parsed.alpha_data == nil
      assert parsed.has_alpha == false
    end

    test "decodes VP8L wrapped inside an extended VP8X RIFF container" do
      rgb = <<12, 34, 56, 78, 90, 12>>

      <<"RIFF", _size::32-little, "WEBP", vp8l_chunk::binary>> =
        WebP.encode_vp8l_uncompressed(2, 1, rgb, has_alpha: false)

      vp8x_payload = <<0, 0, 0, 0, 1::24-little, 0::24-little>>
      vp8x_chunk = <<"VP8X", byte_size(vp8x_payload)::32-little, vp8x_payload::binary>>
      body = vp8x_chunk <> vp8l_chunk
      extended_webp = <<"RIFF", 4 + byte_size(body)::32-little, "WEBP", body::binary>>

      assert {:ok, parsed} = WebP.parse(extended_webp)
      assert parsed.width == 2
      assert parsed.height == 1
      assert parsed.rgb_data == rgb
    end

    test "rejects malformed lossy VP8 RIFF containers with a clean error" do
      vp8_payload = <<0x9D, 0x01, 0x2A, 0x02, 0x00, 0x02, 0x00, 0x00>>
      vp8_chunk = <<"VP8 ", byte_size(vp8_payload)::32-little, vp8_payload::binary>>
      lossy_webp = <<"RIFF", 4 + byte_size(vp8_chunk)::32-little, "WEBP", vp8_chunk::binary>>

      assert WebP.webp?(lossy_webp)
      assert {:error, :unsupported_vp8_interframe} = WebP.parse(lossy_webp)

      assert_raise ArgumentError, ~r/invalid WebP image:/, fn ->
        WebP.parse!(lossy_webp)
      end
    end

    test "rejects malformed lossy VP8 inside a VP8X container with a clean error" do
      vp8x_payload = <<0::80>>
      vp8x_chunk = <<"VP8X", 10::32-little, vp8x_payload::binary>>
      vp8_chunk = <<"VP8 ", 4::32-little, 0, 0, 0, 0>>
      body = vp8x_chunk <> vp8_chunk
      lossy_vp8x = <<"RIFF", 4 + byte_size(body)::32-little, "WEBP", body::binary>>

      assert {:error, :invalid_webp_lossy} = WebP.parse(lossy_vp8x)
    end

    test "returns clean errors for invalid or truncated binaries" do
      assert {:error, :invalid_webp} = WebP.parse("garbage")
      assert {:error, :truncated_riff} = WebP.parse(<<"RIFF", 100::32-little, "WEBP", 1, 2>>)

      bad_sig = <<"VP8L", 4::32-little, 0x00, 0x00, 0x00, 0x00>>
      bad_webp = <<"RIFF", 4 + byte_size(bad_sig)::32-little, "WEBP", bad_sig::binary>>
      assert {:error, :invalid_vp8l_signature} = WebP.parse(bad_webp)
    end
  end

  describe "native PDF embedding and deduplication" do
    test "embedding an RGB VP8L WebP across 5 pages produces 1 deduplicated Image XObject" do
      rgb =
        for y <- 0..7, x <- 0..7, into: <<>> do
          <<rem(x * 31, 256), rem(y * 29, 256), rem((x + y) * 19, 256)>>
        end

      webp = WebP.encode_vp8l_uncompressed(8, 8, rgb, has_alpha: false, subtract_green: true)

      PerformanceCache.reset()
      doc = build_webp_doc(webp, 5)

      assert ImageRegistry.count(doc.image_registry) == 1
      assert ImageRegistry.smask_count(doc.image_registry) == 0

      {color_images, smasks} = partition_image_xobjects(doc)
      assert length(color_images) == 1
      assert smasks == []

      [img_obj] = color_images
      assert img_obj.value.dictionary["Width"] == 8
      assert img_obj.value.dictionary["Height"] == 8
      assert img_obj.value.dictionary["ColorSpace"] == {:name, "DeviceRGB"}
      assert :zlib.uncompress(img_obj.value.data) == rgb

      pdf1 = Writer.to_binary(doc)
      pdf2 = Writer.to_binary(build_webp_doc(webp, 5))

      assert String.starts_with?(pdf1, "%PDF-")
      assert pdf1 == pdf2
      assert %{hits: 1, misses: 1} = PerformanceCache.stats().webp_decode
    end

    test "embedding an RGBA VP8L WebP across 5 pages produces 1 Image XObject and 1 SMask XObject" do
      rgba =
        for y <- 0..7, x <- 0..7, into: <<>> do
          <<rem(x * 37, 256), rem(y * 23, 256), rem((x + y) * 17, 256), rem(x * 25 + 64, 256)>>
        end

      webp = WebP.encode_vp8l_uncompressed(8, 8, rgba, has_alpha: true, subtract_green: true)
      doc = build_webp_doc(webp, 5)

      assert ImageRegistry.count(doc.image_registry) == 1
      assert ImageRegistry.smask_count(doc.image_registry) == 1

      {color_images, smasks} = partition_image_xobjects(doc)
      assert length(color_images) == 1
      assert length(smasks) == 1

      [img_obj] = color_images
      [smask_obj] = smasks

      assert img_obj.value.dictionary["SMask"].object_id == smask_obj.id
      assert smask_obj.value.dictionary["ColorSpace"] == {:name, "DeviceGray"}
      assert smask_obj.value.dictionary["Width"] == 8
      assert smask_obj.value.dictionary["Height"] == 8

      expected_rgb = for <<r, g, b, _a <- rgba>>, into: <<>>, do: <<r, g, b>>
      assert :zlib.uncompress(img_obj.value.data) == expected_rgb

      pdf = Writer.to_binary(doc)
      assert String.starts_with?(pdf, "%PDF-")
      assert pdf == Writer.to_binary(build_webp_doc(webp, 5))
    end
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
