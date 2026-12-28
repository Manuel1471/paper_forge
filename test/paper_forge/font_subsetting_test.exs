defmodule PaperForge.FontSubsettingTest do
  use ExUnit.Case, async: false

  alias PaperForge.PDF.Inspection

  alias PaperForge.Cache
  alias PaperForge.Compression
  alias PaperForge.Fonts.Subsetter
  alias PaperForge.Fonts.TrueType
  alias PaperForge.Interoperability
  alias PaperForge.Page

  @font_path "test/fixtures/fonts/SFNSMono.ttf"
  @multilingual_text "España & México — Привет — Ω — €"

  test "reduces SFNSMono.ttf PDF size from ~73 KB to under 20 KB" do
    full_pdf = build_sample_pdf(subset: false)
    subset_pdf = build_sample_pdf(subset: true)

    assert byte_size(full_pdf) > 70_000
    assert byte_size(subset_pdf) < 20_000
    assert byte_size(subset_pdf) * 3 < byte_size(full_pdf)
  end

  test "preserves composite, accented, and multilingual glyphs and extracts text accurately" do
    pdf = build_sample_pdf(subset: true)
    assert {:ok, parsed} = Interoperability.parse_pdf(pdf)
    assert [%{page: 1, text: extracted}] = Inspection.extract_text(parsed)

    assert extracted =~ "España & México"
    assert extracted =~ "Привет"
    assert extracted =~ "Ω"
    assert extracted =~ "€"
  end

  test "expands composite glyph dependencies in glyf/loca" do
    raw = File.read!(@font_path)
    font = TrueType.parse!(raw)

    accented_gids =
      for cp <- ~c"áéíóúñüÁÉÍÓÚÑÜ",
          {:ok, gid} <- [TrueType.glyph_id(font, cp)] do
        gid
      end

    assert accented_gids != []

    expanded = TrueType.expand_glyph_dependencies(font, [0 | accented_gids])
    subset_bin = Subsetter.subset(raw, accented_gids)
    reparsed = TrueType.parse!(subset_bin)

    assert reparsed.number_of_glyphs == font.number_of_glyphs
    assert reparsed.index_to_loc_format == 1

    # Every composite glyph and its referenced components must have non-empty glyf bytes
    # when they had non-empty glyf bytes in the original font.
    for gid <- expanded do
      orig_len =
        Enum.at(font.glyph_offsets, gid + 1) - Enum.at(font.glyph_offsets, gid)

      sub_len =
        Enum.at(reparsed.glyph_offsets, gid + 1) - Enum.at(reparsed.glyph_offsets, gid)

      if orig_len > 0 do
        assert sub_len >= orig_len
      end
    end
  end

  test "produces valid SFNT header, sorted tables, dropped non-PDF tables, long loca, and exact checkSumAdjustment" do
    raw = File.read!(@font_path)
    font = TrueType.parse!(raw)
    {:ok, gid_a} = TrueType.glyph_id(font, ?A)

    subset_bin = Subsetter.subset(raw, [gid_a])

    # Matches fast parsed path byte-for-byte
    assert subset_bin == Subsetter.subset_parsed(font, [gid_a])

    # Valid SFNT offset table
    <<0x00010000::32, num_tables::16, search_range::16, entry_selector::16, range_shift::16,
      rest::binary>> = subset_bin

    assert num_tables > 0
    assert search_range + range_shift == num_tables * 16
    assert entry_selector >= 0

    records_bin = binary_part(rest, 0, num_tables * 16)

    tags =
      for <<tag::binary-size(4), _cs::32, _off::32, _len::32 <- records_bin>> do
        tag
      end

    assert tags == Enum.sort(tags)

    # Non-PDF tables dropped
    for dropped <- ["gvar", "GSUB", "GPOS", "GDEF", "STAT", "fvar", "HVAR", "MVAR", "meta"] do
      refute dropped in tags
    end

    # Essential tables kept
    for required <- [
          "head",
          "hhea",
          "maxp",
          "OS/2",
          "hmtx",
          "loca",
          "glyf",
          "name",
          "post",
          "cmap"
        ] do
      assert required in tags
    end

    # Exact OpenType whole-font checksum magic number
    assert Subsetter.checksum(subset_bin) == 0xB1B0AFBA

    # Long loca (32-bit offsets) and reparses cleanly
    reparsed = TrueType.parse!(subset_bin)
    assert reparsed.index_to_loc_format == 1
    assert reparsed.number_of_glyphs == font.number_of_glyphs
    assert byte_size(reparsed.raw_tables["loca"]) == (font.number_of_glyphs + 1) * 4
    assert {:ok, ^gid_a} = TrueType.glyph_id(reparsed, ?A)
  end

  test "falls back gracefully to original binary for CFF or malformed fonts" do
    cff = <<"OTTO", 0::size(128)>>
    assert Subsetter.subset(cff, [0, 1]) == cff

    truncated = <<0, 1, 0, 0, 0, 5>>
    assert Subsetter.subset(truncated, [0, 1]) == truncated

    garbage = <<"not a font at all">>
    assert Subsetter.subset(garbage, [0, 1]) == garbage
  end

  test "subset: false embeds the full font binary and rejects non-boolean subset option" do
    raw = File.read!(@font_path)

    doc_full =
      PaperForge.new()
      |> PaperForge.register_font(:sfmono, path: @font_path, subset: false)
      |> PaperForge.add_page(fn page ->
        Page.text(page, "Hello", x: 72, y: 720, font: :sfmono, size: 12)
      end)

    font = PaperForge.FontRegistry.fetch!(doc_full.font_registry, :sfmono)
    assert font.subset == false

    stream = PaperForge.Document.fetch_object!(doc_full, font.font_file_reference).value
    assert stream.dictionary["Length1"] == byte_size(raw)
    assert :zlib.uncompress(stream.data) == raw

    assert_raise ArgumentError, ~r/subset must be true or false/, fn ->
      PaperForge.new()
      |> PaperForge.register_font(:sfmono, path: @font_path, subset: :invalid)
    end
  end

  test "is byte-for-byte deterministic across repeated runs" do
    pdf_a = build_sample_pdf(subset: true)
    pdf_b = build_sample_pdf(subset: true)

    assert pdf_a == pdf_b

    start_supervised!({Cache, max_templates: 10, max_fonts: 10})
    pdf_c = Task.async(fn -> build_sample_pdf(subset: true) end) |> Task.await()
    pdf_d = Task.async(fn -> build_sample_pdf(subset: true) end) |> Task.await()

    assert pdf_c == pdf_a
    assert pdf_d == pdf_a
  end

  test "caches compressed TrueType subsets and ToUnicode streams in PaperForge.Cache" do
    uncached_pdf = build_sample_pdf(subset: true)

    start_supervised!({Cache, max_templates: 10, max_fonts: 10, max_subsets: 16})

    pdf_1 = Task.async(fn -> build_sample_pdf(subset: true) end) |> Task.await()
    pdf_2 = Task.async(fn -> build_sample_pdf(subset: true) end) |> Task.await()

    assert pdf_1 == uncached_pdf
    assert pdf_2 == uncached_pdf

    stats = Cache.stats()
    assert stats.font == %{hits: 1, misses: 1, size: 1}
    assert stats.subset == %{hits: 1, misses: 1, size: 1}

    stop_supervised!(Cache)
    start_supervised!({Cache, max_templates: 10, max_fonts: 10, max_subsets: 1})

    _ = build_text_pdf("Alpha €")
    _ = build_text_pdf("Beta Ω")

    assert Cache.stats().subset.size == 1
  end

  test "supports configurable Flate compression_level 0..9 and validates invalid values" do
    repeated_lines =
      Enum.map_join(1..40, " ", fn i ->
        "Factura Unicode España México Привет Ω € línea #{i}"
      end)

    pdf_default = build_compressible_pdf(repeated_lines, compress: true)
    pdf_level_6 = build_compressible_pdf(repeated_lines, compress: true, compression_level: 6)
    pdf_level_1 = build_compressible_pdf(repeated_lines, compress: true, compression_level: 1)
    pdf_level_9 = build_compressible_pdf(repeated_lines, compress: true, compression_level: 9)

    assert pdf_level_6 == pdf_default
    assert byte_size(pdf_level_9) <= byte_size(pdf_level_1)

    for pdf <- [pdf_level_1, pdf_level_9] do
      assert {:ok, parsed} = Interoperability.parse_pdf(pdf)
      assert [%{page: 1, text: extracted}] = Inspection.extract_text(parsed)
      assert extracted =~ "Factura Unicode"
      assert extracted =~ "España"
      assert extracted =~ "€"
    end

    for invalid <- [-1, 10, :fast, "6", 1.5] do
      assert_raise ArgumentError, ~r/compression_level must be an integer between 0 and 9/, fn ->
        PaperForge.new(compress: true, compression_level: invalid)
      end

      assert_raise ArgumentError, ~r/compression_level must be an integer between 0 and 9/, fn ->
        Compression.flate("hello", invalid)
      end
    end
  end

  defp build_sample_pdf(options) do
    PaperForge.new(compress: true)
    |> PaperForge.register_font(:sfmono, Keyword.merge([path: @font_path], options))
    |> PaperForge.add_page(fn page ->
      Page.text(page, @multilingual_text, x: 72, y: 720, font: :sfmono, size: 14)
    end)
    |> PaperForge.to_binary()
  end

  defp build_text_pdf(text) do
    PaperForge.new(compress: true)
    |> PaperForge.register_font(:sfmono, path: @font_path)
    |> PaperForge.add_page(fn page ->
      Page.text(page, text, x: 72, y: 720, font: :sfmono, size: 14)
    end)
    |> PaperForge.to_binary()
  end

  defp build_compressible_pdf(text, doc_options) do
    PaperForge.new(doc_options)
    |> PaperForge.register_font(:sfmono, path: @font_path)
    |> PaperForge.add_page(fn page ->
      Enum.reduce(0..15, page, fn row, acc ->
        Page.text(acc, text, x: 40, y: 760 - row * 20, font: :sfmono, size: 9)
      end)
    end)
    |> PaperForge.to_binary()
  end
end
