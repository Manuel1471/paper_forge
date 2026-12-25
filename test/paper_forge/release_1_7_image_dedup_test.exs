defmodule PaperForge.Release17ImageDedupTest do
  use ExUnit.Case, async: true

  alias PaperForge.{Document, FontRegistry, ImageRegistry, Page, PerformanceCache, Stream, Writer}

  describe "image XObject deduplication across pages" do
    test "embedding the same RGBA PNG across 10 pages produces only 1 Image XObject and 1 SMask XObject" do
      png_data = patterned_rgba_png(64, 64)

      one_page_doc = build_image_doc(png_data, 1)
      ten_page_doc = build_image_doc(png_data, 10)

      assert ImageRegistry.count(ten_page_doc.image_registry) == 1
      assert ImageRegistry.smask_count(ten_page_doc.image_registry) == 1

      {color_images, smasks} = partition_image_xobjects(ten_page_doc)
      assert length(color_images) == 1
      assert length(smasks) == 1

      one_page_pdf = Writer.to_binary(one_page_doc)
      ten_page_pdf = Writer.to_binary(ten_page_doc)

      # Only lightweight page dicts/streams grow; the multi-KB image + SMask payload is embedded once.
      assert byte_size(ten_page_pdf) - byte_size(one_page_pdf) < byte_size(png_data)
      assert ten_page_pdf == Writer.to_binary(build_image_doc(png_data, 10))
    end

    test "embedding the same JPEG across 10 pages produces only 1 Image XObject and keeps PDF size nearly flat" do
      jpeg_data = synthetic_jpeg(64, 64, 3, :binary.copy(<<0xAA, 0x55>>, 2048))

      one_page_doc = build_image_doc(jpeg_data, 1)
      ten_page_doc = build_image_doc(jpeg_data, 10)

      assert ImageRegistry.count(ten_page_doc.image_registry) == 1
      assert ImageRegistry.smask_count(ten_page_doc.image_registry) == 0

      {color_images, smasks} = partition_image_xobjects(ten_page_doc)
      assert length(color_images) == 1
      assert smasks == []

      one_page_pdf = Writer.to_binary(one_page_doc)
      ten_page_pdf = Writer.to_binary(ten_page_doc)

      # Without deduplication, 10 copies of a ~4KB JPEG would add ~36KB+.
      # With deduplication, 9 extra lightweight pages add well under 4KB.
      assert byte_size(ten_page_pdf) - byte_size(one_page_pdf) < byte_size(jpeg_data)
      assert ten_page_pdf == Writer.to_binary(build_image_doc(jpeg_data, 10))
    end

    test "caches decoded PNG metadata in PerformanceCache across documents" do
      PerformanceCache.reset()
      png_data = rgba_png(8, 8, {10, 20, 30}, 200)

      {_doc1, img1} = Document.register_image(Document.new(), png_data)
      {_doc2, img2} = Document.register_image(Document.new(), png_data)

      assert img1.hash == img2.hash
      assert %{hits: 1, misses: 1} = PerformanceCache.stats().png_decode
    end
  end

  describe "alpha /SMask deduplication" do
    test "two distinct PNGs with identical alpha channels share a single /SMask XObject" do
      red_png = rgba_png(16, 16, {255, 0, 0}, 128)
      blue_png = rgba_png(16, 16, {0, 0, 255}, 128)

      refute red_png == blue_png

      {doc, img1} = Document.register_image(Document.new(), red_png)
      {doc, img2} = Document.register_image(doc, blue_png)

      refute img1.reference == img2.reference
      assert ImageRegistry.count(doc.image_registry) == 2
      assert ImageRegistry.smask_count(doc.image_registry) == 1

      {color_images, smasks} = partition_image_xobjects(doc)
      assert length(color_images) == 2
      assert length(smasks) == 1

      smask_ref_1 =
        doc |> Document.fetch_object!(img1.reference) |> then(& &1.value.dictionary["SMask"])

      smask_ref_2 =
        doc |> Document.fetch_object!(img2.reference) |> then(& &1.value.dictionary["SMask"])

      assert smask_ref_1 == smask_ref_2
    end

    test "two distinct PNGs with different alpha channels emit distinct /SMask XObjects" do
      png_a = rgba_png(8, 8, {255, 0, 0}, 64)
      png_b = rgba_png(8, 8, {0, 255, 0}, 192)

      {doc, img1} = Document.register_image(Document.new(), png_a)
      {doc, img2} = Document.register_image(doc, png_b)

      assert ImageRegistry.count(doc.image_registry) == 2
      assert ImageRegistry.smask_count(doc.image_registry) == 2

      smask_ref_1 =
        doc |> Document.fetch_object!(img1.reference) |> then(& &1.value.dictionary["SMask"])

      smask_ref_2 =
        doc |> Document.fetch_object!(img2.reference) |> then(& &1.value.dictionary["SMask"])

      refute smask_ref_1 == smask_ref_2
    end
  end

  describe "OpenType CFF (.otf) embedding in Document" do
    test "emits /CIDFontType0 and /FontFile3 with /Subtype /CIDFontType0C cleanly and deterministically" do
      cff_font = synthetic_cff_font()

      doc1 =
        Document.new()
        |> Document.register_parsed_font(:my_otf, cff_font, subset: true)
        |> then(fn doc ->
          {doc, _font} = Document.use_font_text(doc, :my_otf, "Hi")
          Document.finalize_fonts(doc)
        end)

      doc2 =
        Document.new()
        |> Document.register_parsed_font(:my_otf, cff_font, subset: true)
        |> then(fn doc ->
          {doc, _font} = Document.use_font_text(doc, :my_otf, "Hi")
          Document.finalize_fonts(doc)
        end)

      font = FontRegistry.fetch!(doc1.font_registry, :my_otf)
      assert font.subset == false
      assert font.cid_map_reference == nil

      cid_font = doc1 |> Document.fetch_object!(font.cid_font_reference) |> Map.fetch!(:value)
      assert cid_font["Subtype"] == {:name, "CIDFontType0"}
      refute Map.has_key?(cid_font, "CIDToGIDMap")
      assert cid_font["W"] != []

      descriptor =
        doc1
        |> Document.fetch_object!(cid_font["FontDescriptor"])
        |> Map.fetch!(:value)

      refute Map.has_key?(descriptor, "FontFile2")
      assert descriptor["FontFile3"] == font.font_file_reference

      font_stream =
        doc1
        |> Document.fetch_object!(font.font_file_reference)
        |> Map.fetch!(:value)

      assert %Stream{} = font_stream
      assert font_stream.dictionary["Subtype"] == {:name, "CIDFontType0C"}
      assert :zlib.uncompress(font_stream.data) == cff_font.cff_data

      pdf1 = Writer.to_binary(doc1)
      pdf2 = Writer.to_binary(doc2)

      assert pdf1 == pdf2
      assert pdf1 =~ "/Subtype /CIDFontType0"
      assert pdf1 =~ "/FontFile3"
      assert pdf1 =~ "/Subtype /CIDFontType0C"
    end

    test "embeds CFF font cleanly with non-default compression level" do
      cff_font = synthetic_cff_font()

      doc =
        Document.new(compression_level: 1)
        |> Document.register_parsed_font(:my_otf, cff_font)
        |> then(fn doc ->
          {doc, _font} = Document.use_font_text(doc, :my_otf, "H")
          Document.finalize_fonts(doc)
        end)

      font = FontRegistry.fetch!(doc.font_registry, :my_otf)
      font_stream = doc |> Document.fetch_object!(font.font_file_reference) |> Map.fetch!(:value)
      assert font_stream.dictionary["Subtype"] == {:name, "CIDFontType0C"}
      assert font_stream.data == cff_font.cff_data
      assert font_stream.filters == [:flate]

      pdf = Writer.to_binary(doc)
      assert pdf =~ "/Subtype /CIDFontType0"
      assert pdf =~ "/FontFile3"
      assert pdf =~ "/Subtype /CIDFontType0C"
    end
  end

  defp build_image_doc(image_data, page_count) do
    Enum.reduce(1..page_count, Document.new(), fn _page_idx, doc ->
      page =
        Page.new()
        |> Page.image(image_data, x: 72, y: 500, width: 100, height: 100)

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

  defp patterned_rgba_png(width, height) do
    raw =
      for y <- 0..(height - 1), into: <<>> do
        row =
          for x <- 0..(width - 1), into: <<>> do
            r = rem(x * 37 + y * 17, 256)
            g = rem(x * 13 + y * 53 + x * y, 256)
            b = rem(x * 71 + y * 29, 256)
            a = rem(x * 19 + y * 43 + 64, 256)
            <<r, g, b, a>>
          end

        <<0, row::binary>>
      end

    compressed = :zlib.compress(raw)
    ihdr = <<width::32-big, height::32-big, 8, 6, 0, 0, 0>>

    <<137, 80, 78, 71, 13, 10, 26, 10>> <>
      png_chunk("IHDR", ihdr) <>
      png_chunk("IDAT", compressed) <>
      png_chunk("IEND", <<>>)
  end

  defp rgba_png(width, height, {r, g, b}, alpha) do
    row = <<0>> <> :binary.copy(<<r, g, b, alpha>>, width)
    raw = :binary.copy(row, height)
    compressed = :zlib.compress(raw)

    ihdr = <<width::32-big, height::32-big, 8, 6, 0, 0, 0>>

    <<137, 80, 78, 71, 13, 10, 26, 10>> <>
      png_chunk("IHDR", ihdr) <>
      png_chunk("IDAT", compressed) <>
      png_chunk("IEND", <<>>)
  end

  defp png_chunk(type, data) do
    crc = :erlang.crc32([type, data])
    <<byte_size(data)::32-big, type::binary-size(4), data::binary, crc::32-big>>
  end

  defp synthetic_jpeg(width, height, components, payload) do
    component_data =
      for component <- 1..components, into: <<>> do
        <<component, 0x11, 0>>
      end

    segment_length = 8 + components * 3

    <<
      0xFF,
      0xD8,
      0xFF,
      0xC0,
      segment_length::16-big,
      8,
      height::16-big,
      width::16-big,
      components,
      component_data::binary,
      0xFF,
      0xDA,
      0x00,
      0x08,
      0x01,
      0x01,
      0x00,
      0x00,
      0x3F,
      0x00,
      payload::binary,
      0xFF,
      0xD9
    >>
  end

  defp synthetic_cff_font do
    cff_bytes = <<1, 0, 4, 4, "SyntheticCFFProgram">>
    otf_bytes = <<"OTTO", cff_bytes::binary>>

    %{
      format: :cff,
      cff_data: cff_bytes,
      data: otf_bytes,
      data_hash: :crypto.hash(:sha256, otf_bytes),
      units_per_em: 1000,
      number_of_glyphs: 3,
      unicode_to_gid: %{?H => 1, ?i => 2},
      unicode_to_cid: %{?H => 1, ?i => 2},
      gid_to_codepoints: %{1 => [{?H, 1}], 2 => [{?i, 2}]},
      widths: %{0 => 500, 1 => 722, 2 => 278},
      bbox: [0, -200, 1000, 800],
      ascent: 800,
      descent: -200,
      cap_height: 700,
      italic_angle: 0,
      postscript_name: "SyntheticOTF-Regular",
      flags: 32
    }
  end
end
