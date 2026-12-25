defmodule PaperForge.Release17FontsBidiTest do
  use ExUnit.Case, async: true

  alias PaperForge.Font
  alias PaperForge.Fonts.Bidi
  alias PaperForge.Fonts.TrueType
  alias PaperForge.Graphics.Text
  alias PaperForge.Reference
  alias PaperForge.TextMetrics

  describe "PaperForge.Fonts.Bidi detection and Arabic shaping" do
    test "detects Hebrew and Arabic RTL codepoints and scans binaries" do
      assert Bidi.rtl_codepoint?(0x05D0)
      assert Bidi.rtl_codepoint?(0x0627)
      assert Bidi.rtl_codepoint?(0x0750)
      assert Bidi.rtl_codepoint?(0x08A0)
      assert Bidi.rtl_codepoint?(0xFB50)
      assert Bidi.rtl_codepoint?(0xFE80)

      refute Bidi.rtl_codepoint?(?A)
      refute Bidi.rtl_codepoint?(?0)
      refute Bidi.rtl_codepoint?(?\s)

      assert Bidi.has_rtl?("Hello שלום")
      assert Bidi.has_rtl?("مرحبا")
      refute Bidi.has_rtl?("Hello PaperForge 2026!")
      refute Bidi.has_rtl?("")
    end

    test "shapes Arabic isolated, initial, medial, and final contextual forms" do
      # Single isolated letter: BEH (0x0628) -> 0xFE8F
      assert Bidi.shape_arabic(<<0x0628::utf8>>) == <<0xFE8F::utf8>>

      # "مرحبا" (MEEM, REH, HAH, BEH, ALEF)
      # MEEM (dual, initial) -> 0xFEE3
      # REH (right, final)   -> 0xFEAE
      # HAH (dual, initial)  -> 0xFEA3
      # BEH (dual, medial)   -> 0xFE92
      # ALEF (right, final)  -> 0xFE8E
      marhaba = <<0x0645::utf8, 0x0631::utf8, 0x062D::utf8, 0x0628::utf8, 0x0627::utf8>>
      expected = <<0xFEE3::utf8, 0xFEAE::utf8, 0xFEA3::utf8, 0xFE92::utf8, 0xFE8E::utf8>>
      assert Bidi.shape_arabic(marhaba) == expected
    end

    test "applies mandatory Lam + Alef ligatures in isolated and final positions" do
      # Isolated "لا" (LAM + ALEF) -> 0xFEFB
      assert Bidi.shape_arabic(<<0x0644::utf8, 0x0627::utf8>>) == <<0xFEFB::utf8>>

      # Isolated "لأ" (LAM + ALEF HAMZA ABOVE) -> 0xFEF7
      assert Bidi.shape_arabic(<<0x0644::utf8, 0x0623::utf8>>) == <<0xFEF7::utf8>>

      # "سلام" (SEEN, LAM, ALEF, MEEM)
      # SEEN (initial) -> 0xFEB3, LAM+ALEF (final) -> 0xFEFC, MEEM (isolated) -> 0xFEE1
      salam = <<0x0633::utf8, 0x0644::utf8, 0x0627::utf8, 0x0645::utf8>>
      expected = <<0xFEB3::utf8, 0xFEFC::utf8, 0xFEE1::utf8>>
      assert Bidi.shape_arabic(salam) == expected
    end

    test "returns non-Arabic strings unchanged" do
      assert Bidi.shape_arabic("Hello 2026") == "Hello 2026"
    end
  end

  describe "PaperForge.Fonts.Bidi.reorder/2" do
    test "fast-paths :ltr and pure-LTR :auto without modifying text" do
      assert Bidi.reorder("Hello World 2026", :ltr) == "Hello World 2026"
      assert Bidi.reorder("שלום", :ltr) == "שלום"
      assert Bidi.reorder("Hello World 2026", :auto) == "Hello World 2026"
    end

    test "visually reorders Hebrew and Arabic words" do
      assert Bidi.reorder("שלום", :rtl) == "םולש"
      assert Bidi.reorder("שלום", :auto) == "םולש"

      # "سلام" shaped is <<0xFEB3, 0xFEFC, 0xFEE1>>, visually reversed is <<0xFEE1, 0xFEFC, 0xFEB3>>
      salam = <<0x0633::utf8, 0x0644::utf8, 0x0627::utf8, 0x0645::utf8>>
      expected_visual = <<0xFEE1::utf8, 0xFEFC::utf8, 0xFEB3::utf8>>
      assert Bidi.reorder(salam, :rtl) == expected_visual
    end

    test "keeps embedded numbers and Latin words readable left-to-right in RTL paragraphs" do
      marhaba = <<0x0645::utf8, 0x0631::utf8, 0x062D::utf8, 0x0628::utf8, 0x0627::utf8>>
      reordered = Bidi.reorder("#{marhaba} 2026 PDF", :rtl)

      assert String.contains?(reordered, "2026")
      assert String.contains?(reordered, "PDF")

      expected_rtl_word =
        <<0xFE8E::utf8, 0xFE92::utf8, 0xFEA3::utf8, 0xFEAE::utf8, 0xFEE3::utf8>>

      assert reordered == "PDF 2026 #{expected_rtl_word}"
    end

    test "mirrors paired brackets inside RTL runs" do
      assert Bidi.reorder("שלום (עולם)", :rtl) == "(םלוע) םולש"
      assert Bidi.reorder("שלום [2026]", :rtl) == "[2026] םולש"
      assert Bidi.reorder("שלום {א} <ב>", :rtl) == "<ב> {א} םולש"
    end

    test "reorders embedded RTL run inside LTR paragraph in :auto mode" do
      assert Bidi.reorder("Hello שלום", :auto) == "Hello םולש"
    end

    test "raises ArgumentError on invalid direction" do
      assert_raise ArgumentError, ~r/unsupported text direction/, fn ->
        Bidi.reorder("Hello", :invalid)
      end
    end
  end

  describe "OpenType CFF (.otf) and kern table parsing" do
    test "parses a synthetic OTTO OpenType CFF font and extracts CFF data" do
      cff_payload = <<1, 0, 4, 1, 0, 1, 1, 0, 1, 8, "Synthetic">>
      otf_binary = build_synthetic_sfnt(:cff, cff_data: cff_payload)

      assert {:ok, parsed} = TrueType.parse(otf_binary)
      assert parsed.format == :cff
      assert parsed.cff_data == cff_payload
      assert parsed.units_per_em == 1000
      assert parsed.postscript_name == "SyntheticOTF"
      assert parsed.kerning_pairs == %{}
      assert {:ok, 1} = TrueType.glyph_id(parsed, ?A)
      assert {:ok, 2} = TrueType.glyph_id(parsed, ?V)
      assert TrueType.pdf_width(parsed, 1) == 600
      assert TrueType.pdf_width(parsed, 2) == 600
    end

    test "parses Format-0 kern table and applies pairwise kerning in TextMetrics" do
      # Pair: gid 1 (?A) + gid 2 (?V) => -100 FUnits (units_per_em = 1000 => -100 em units)
      kern_pairs = [{1, 2, -100}, {2, 1, -80}]
      ttf_binary = build_synthetic_sfnt(:truetype, kern_pairs: kern_pairs)

      assert {:ok, parsed} = TrueType.parse(ttf_binary)
      assert parsed.format == :truetype
      assert parsed.cff_data == nil
      assert parsed.kerning_pairs == %{{1, 2} => -100, {2, 1} => -80}
      assert TrueType.kerning_adjustment(parsed, ?A, ?V) == -100
      assert TrueType.kerning_adjustment(parsed, ?V, ?A) == -80
      assert TrueType.kerning_adjustment(parsed, ?A, ?A) == 0

      font = Font.true_type(:synthetic, parsed, "F1", Reference.new(10))
      assert font.format == :truetype
      assert font.kerning_pairs == %{{1, 2} => -100, {2, 1} => -80}

      # At size 10: A (600) + V (600) = 1200 * 10 / 1000 = 12.0 without kerning
      # With kerning: (600 + 600 - 100) * 10 / 1000 = 11.0
      assert_in_delta TextMetrics.width("AV", font: font, size: 10), 12.0, 0.0001
      assert_in_delta TextMetrics.width("AV", font: font, size: 10, kerning: false), 12.0, 0.0001
      assert_in_delta TextMetrics.width("AV", font: font, size: 10, kerning: true), 11.0, 0.0001
      assert_in_delta TextMetrics.width("AVA", font: font, size: 10, kerning: true), 16.2, 0.0001
    end

    test "parses Format-0 kern table in OpenType CFF font and propagates format on Font" do
      otf_binary = build_synthetic_sfnt(:cff, kern_pairs: [{1, 2, -120}])
      assert {:ok, parsed} = TrueType.parse(otf_binary)
      assert parsed.format == :cff
      assert parsed.kerning_pairs == %{{1, 2} => -120}

      font = Font.true_type(:synthetic_otf, parsed, "F2", Reference.new(11))
      assert font.format == :cff
      assert_in_delta TextMetrics.width("AV", font: font, size: 10, kerning: true), 10.8, 0.0001
    end

    test "validates kerning option in TextMetrics" do
      assert_raise ArgumentError, ~r/kerning must be a boolean/, fn ->
        TextMetrics.width("Hello", font: :helvetica, size: 12, kerning: :yes)
      end
    end
  end

  describe "PaperForge.Graphics.Text direction option" do
    test "reorders RTL text when direction: :rtl is given" do
      ttf_binary =
        build_synthetic_sfnt(:truetype,
          codepoints: [?A, ?B, 0x05D0, 0x05D1, 0x05D2]
        )

      parsed = TrueType.parse!(ttf_binary)
      font = Font.true_type(:hebrew_test, parsed, "F1", Reference.new(20))

      # Logical order: א ב ג (0x05D0, 0x05D1, 0x05D2)
      logical = <<0x05D0::utf8, 0x05D1::utf8, 0x05D2::utf8>>

      ltr_cmd =
        Text.command(logical,
          x: 72,
          y: 700,
          font: :hebrew_test,
          font_instance: font,
          resource_name: "F1",
          direction: :ltr
        )
        |> IO.iodata_to_binary()

      rtl_cmd =
        Text.command(logical,
          x: 72,
          y: 700,
          font: :hebrew_test,
          font_instance: font,
          resource_name: "F1",
          direction: :rtl
        )
        |> IO.iodata_to_binary()

      cid0 = Map.fetch!(font.unicode_to_cid, 0x05D0)
      cid1 = Map.fetch!(font.unicode_to_cid, 0x05D1)
      cid2 = Map.fetch!(font.unicode_to_cid, 0x05D2)

      expected_ltr_hex =
        <<cid0::16-big, cid1::16-big, cid2::16-big>> |> Base.encode16(case: :upper)

      expected_rtl_hex =
        <<cid2::16-big, cid1::16-big, cid0::16-big>> |> Base.encode16(case: :upper)

      assert String.contains?(ltr_cmd, "<#{expected_ltr_hex}> Tj")
      assert String.contains?(rtl_cmd, "<#{expected_rtl_hex}> Tj")
    end

    test "raises ArgumentError on invalid direction option" do
      assert_raise ArgumentError, ~r/unsupported text direction/, fn ->
        Text.command("Hello",
          x: 72,
          y: 700,
          font: :helvetica,
          resource_name: "F1",
          direction: :invalid
        )
      end
    end
  end

  # --- Synthetic SFNT / OTF builder for tests ---

  defp build_synthetic_sfnt(format, opts) do
    codepoints = Keyword.get(opts, :codepoints, [?A, ?V])
    kern_pairs = Keyword.get(opts, :kern_pairs, [])
    cff_data = Keyword.get(opts, :cff_data, <<1, 0, 4, 1, 0, 0>>)
    num_glyphs = length(codepoints) + 1

    ps_name = if format == :cff, do: "SyntheticOTF", else: "SyntheticTTF"

    head =
      <<
        0x00010000::32,
        0x00010000::32,
        0::32,
        0x5F0F3CF5::32,
        0::16,
        1000::16,
        0::64,
        0::64,
        0::signed-16,
        -200::signed-16,
        1000::signed-16,
        800::signed-16,
        0::16,
        8::16,
        2::signed-16,
        0::signed-16,
        0::signed-16
      >>

    hhea =
      <<
        0x00010000::32,
        800::signed-16,
        -200::signed-16,
        0::signed-16,
        600::16,
        0::signed-16,
        0::signed-16,
        600::signed-16,
        1::signed-16,
        0::signed-16,
        0::signed-16,
        0::64,
        0::signed-16,
        num_glyphs::16
      >>

    maxp =
      if format == :cff do
        <<0x00005000::32, num_glyphs::16>>
      else
        <<0x00010000::32, num_glyphs::16, 0::size(208)>>
      end

    hmtx =
      for _gid <- 0..(num_glyphs - 1), into: <<>> do
        <<600::16, 0::signed-16>>
      end

    cmap = build_cmap_format12(codepoints)
    name = build_name_table(ps_name)
    os2 = <<0::size(704), 700::signed-16>>
    post = <<0x00030000::32, 0::signed-32, 0::size(192)>>

    base_tables = [
      {"OS/2", os2},
      {"cmap", cmap},
      {"head", head},
      {"hhea", hhea},
      {"hmtx", hmtx},
      {"maxp", maxp},
      {"name", name},
      {"post", post}
    ]

    format_tables =
      if format == :cff do
        [{"CFF ", cff_data}]
      else
        loca = for _ <- 0..num_glyphs, into: <<>>, do: <<0::16>>
        [{"glyf", <<0::32>>}, {"loca", loca}]
      end

    kern_tables =
      if kern_pairs == [] do
        []
      else
        [{"kern", build_kern_table(kern_pairs)}]
      end

    tables =
      (base_tables ++ format_tables ++ kern_tables)
      |> Enum.sort_by(&elem(&1, 0))

    signature = if format == :cff, do: "OTTO", else: <<0x00010000::32>>
    assemble_sfnt(signature, tables)
  end

  defp build_cmap_format12(codepoints) do
    groups =
      codepoints
      |> Enum.with_index(1)
      |> Enum.map(fn {cp, gid} -> <<cp::32, cp::32, gid::32>> end)
      |> IO.iodata_to_binary()

    num_groups = length(codepoints)
    subtable_len = 16 + byte_size(groups)

    subtable =
      <<12::16, 0::16, subtable_len::32, 0::32, num_groups::32, groups::binary>>

    # cmap header (4 bytes) + 1 encoding record (8 bytes) = offset 12
    <<0::16, 1::16, 3::16, 10::16, 12::32, subtable::binary>>
  end

  defp build_name_table(ps_name) do
    # 1 record (12 bytes), string_offset = 6 + 12 = 18, platform 1 (Mac Roman)
    <<
      0::16,
      1::16,
      18::16,
      1::16,
      0::16,
      0::16,
      6::16,
      byte_size(ps_name)::16,
      0::16,
      ps_name::binary
    >>
  end

  defp build_kern_table(pairs) do
    n_pairs = length(pairs)

    pairs_bin =
      for {left, right, value} <- pairs, into: <<>> do
        <<left::16, right::16, value::signed-16>>
      end

    subtable_len = 6 + 8 + byte_size(pairs_bin)

    <<
      0::16,
      1::16,
      0::16,
      subtable_len::16,
      0x0001::16,
      n_pairs::16,
      0::16,
      0::16,
      0::16,
      pairs_bin::binary
    >>
  end

  defp assemble_sfnt(signature, tables) do
    num_tables = length(tables)
    header = <<signature::binary-size(4), num_tables::16, 0::16, 0::16, 0::16>>
    dir_size = 12 + num_tables * 16

    {records, bodies, _offset} =
      Enum.reduce(tables, {[], [], dir_size}, fn {tag, body}, {recs, data_acc, offset} ->
        padded_len = rem(4 - rem(byte_size(body), 4), 4)
        padded_body = body <> :binary.copy(<<0>>, padded_len)
        rec = <<tag::binary-size(4), 0::32, offset::32, byte_size(body)::32>>
        {[rec | recs], [padded_body | data_acc], offset + byte_size(padded_body)}
      end)

    IO.iodata_to_binary([header, Enum.reverse(records), Enum.reverse(bodies)])
  end
end
