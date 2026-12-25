defmodule PaperForge.Release17GposGsubTest do
  use ExUnit.Case, async: true

  alias PaperForge.Fonts.OpenTypeTables
  alias PaperForge.Fonts.TrueType

  describe "OpenTypeTables.parse_gpos/1 — PairPos Format 1" do
    test "parses individual glyph pairs with ValueFormat1=0x0004 and skips zero adjustments" do
      # Left GIDs: 10 ('A'), 20 ('T')
      # PairSet 0 (GID 10): {30 ('V') => -80}, {40 ('W') => -50}, {50 => 0}
      # PairSet 1 (GID 20): {10 ('A') => -65}, {60 ('o') => -40}
      coverage = <<1::16, 2::16, 10::16, 20::16>>

      pair_set0 =
        <<3::16, 30::16, -80::signed-16, 40::16, -50::signed-16, 50::16, 0::signed-16>>

      pair_set1 = <<2::16, 10::16, -65::signed-16, 60::16, -40::signed-16>>

      # Subtable header: posFormat(2) + covOff(2) + vf1(2) + vf2(2) + pairSetCount(2) + 2*offset(4) = 14
      cov_offset = 14
      ps0_offset = cov_offset + byte_size(coverage)
      ps1_offset = ps0_offset + byte_size(pair_set0)

      subtable =
        <<1::16, cov_offset::16, 0x0004::16, 0x0000::16, 2::16, ps0_offset::16, ps1_offset::16,
          coverage::binary, pair_set0::binary, pair_set1::binary>>

      gpos = build_layout_table("kern", 2, [subtable])

      assert OpenTypeTables.parse_gpos(gpos) == %{
               {10, 30} => -80,
               {10, 40} => -50,
               {20, 10} => -65,
               {20, 60} => -40
             }
    end

    test "extracts XAdvance when ValueFormat1 includes XPlacement (0x0005) and skips ValueRecord2" do
      # Coverage Format 2: range 10..11 -> cov 0..1
      coverage = <<2::16, 1::16, 10::16, 11::16, 0::16>>
      # ValueFormat1 = 0x0005 (xPlacement + xAdvance = 4 bytes)
      # ValueFormat2 = 0x0004 (xAdvance = 2 bytes, skipped)
      pair_set0 = <<1::16, 30::16, 5::signed-16, -75::signed-16, 12::signed-16>>
      pair_set1 = <<1::16, 31::16, 0::signed-16, 25::signed-16, -3::signed-16>>

      cov_offset = 14
      ps0_offset = cov_offset + byte_size(coverage)
      ps1_offset = ps0_offset + byte_size(pair_set0)

      subtable =
        <<1::16, cov_offset::16, 0x0005::16, 0x0004::16, 2::16, ps0_offset::16, ps1_offset::16,
          coverage::binary, pair_set0::binary, pair_set1::binary>>

      gpos = build_layout_table("kern", 2, [subtable])

      assert OpenTypeTables.parse_gpos(gpos) == %{
               {10, 30} => -75,
               {11, 31} => 25
             }
    end

    test "supports LookupType 9 Extension Positioning wrapping LookupType 2" do
      coverage = <<1::16, 1::16, 12::16>>
      pair_set0 = <<1::16, 34::16, -90::signed-16>>
      cov_offset = 12
      ps0_offset = cov_offset + byte_size(coverage)

      pair_subtable =
        <<1::16, cov_offset::16, 0x0004::16, 0x0000::16, 1::16, ps0_offset::16, coverage::binary,
          pair_set0::binary>>

      # Extension subtable: format(1) + extLookupType(2) + extOffset(8) + pair_subtable
      ext_subtable = <<1::16, 2::16, 8::32, pair_subtable::binary>>
      gpos = build_layout_table("kern", 9, [ext_subtable])

      assert OpenTypeTables.parse_gpos(gpos) == %{{12, 34} => -90}
    end
  end

  describe "OpenTypeTables.parse_gpos/1 — PairPos Format 2 (class-based)" do
    test "expands non-zero class kerning matrix using Coverage, ClassDef1 Format 1, and ClassDef2 Format 2" do
      # Covered left glyphs: 100, 101, 102 (Coverage Format 2)
      coverage = <<2::16, 1::16, 100::16, 102::16, 0::16>>

      # ClassDef1 Format 1: startGlyph=100, count=3 -> [1, 1, 2]
      # Class 1: [100, 101], Class 2: [102]
      class_def1 = <<1::16, 100::16, 3::16, 1::16, 1::16, 2::16>>

      # ClassDef2 Format 2:
      # range 200..201 -> class 1
      # range 210..210 -> class 2
      class_def2 = <<2::16, 2::16, 200::16, 201::16, 1::16, 210::16, 210::16, 2::16>>

      # class1Count = 3 (0, 1, 2), class2Count = 3 (0, 1, 2), vf1 = 0x0004, vf2 = 0
      # Row 0 (c1=0): [0, 0, 0]
      # Row 1 (c1=1): [0, -60, 0]
      # Row 2 (c1=2): [0, 0, -45]
      matrix =
        <<0::signed-16, 0::signed-16, 0::signed-16, 0::signed-16, -60::signed-16, 0::signed-16,
          0::signed-16, 0::signed-16, -45::signed-16>>

      # Format 2 header is 16 bytes + matrix (18 bytes) = 34
      cov_offset = 16 + byte_size(matrix)
      cd1_offset = cov_offset + byte_size(coverage)
      cd2_offset = cd1_offset + byte_size(class_def1)

      subtable =
        <<2::16, cov_offset::16, 0x0004::16, 0x0000::16, cd1_offset::16, cd2_offset::16, 3::16,
          3::16, matrix::binary, coverage::binary, class_def1::binary, class_def2::binary>>

      gpos = build_layout_table("kern", 2, [subtable], minor: 1)

      assert OpenTypeTables.parse_gpos(gpos) == %{
               {100, 200} => -60,
               {100, 201} => -60,
               {101, 200} => -60,
               {101, 201} => -60,
               {102, 210} => -45
             }
    end
  end

  describe "OpenTypeTables.parse_gsub/1 and apply_ligatures/2" do
    test "parses GSUB LookupType 4 ligatures and applies greedy longest-match" do
      # GIDs: f=10, i=11, l=12; ligatures: fi=201, fl=202, ff=203, ffi=204
      coverage = <<1::16, 1::16, 10::16>>

      # Ligature entries for first_gid = 10 ('f')
      lig_ffi = <<204::16, 3::16, 10::16, 11::16>>
      lig_fi = <<201::16, 2::16, 11::16>>
      lig_fl = <<202::16, 2::16, 12::16>>
      lig_ff = <<203::16, 2::16, 10::16>>

      # LigatureSet header: ligatureCount(2) + 4 * offset(8) = 10
      off0 = 10
      off1 = off0 + byte_size(lig_ffi)
      off2 = off1 + byte_size(lig_fi)
      off3 = off2 + byte_size(lig_fl)

      lig_set =
        <<4::16, off0::16, off1::16, off2::16, off3::16, lig_ffi::binary, lig_fi::binary,
          lig_fl::binary, lig_ff::binary>>

      # LigatureSubst Format 1 header: format(2) + covOff(2) + ligSetCount(2) + ligSetOffset(2) = 8
      cov_offset = 8
      lig_set_offset = cov_offset + byte_size(coverage)

      subtable =
        <<1::16, cov_offset::16, 1::16, lig_set_offset::16, coverage::binary, lig_set::binary>>

      gsub = build_layout_table("liga", 4, [subtable])
      ligatures = OpenTypeTables.parse_gsub(gsub)

      assert ligatures == %{
               [10, 10, 11] => 204,
               [10, 11] => 201,
               [10, 12] => 202,
               [10, 10] => 203
             }

      # Longest match: [f, f, i] -> [ffi] (not [ff, i])
      assert OpenTypeTables.apply_ligatures([10, 10, 11], ligatures) == [204]

      # Mixed sequence: [a, f, i, b, f, f, i, c, f, l, d, f, f, e]
      assert OpenTypeTables.apply_ligatures(
               [1, 10, 11, 2, 10, 10, 11, 3, 10, 12, 4, 10, 10, 5],
               ligatures
             ) == [1, 201, 2, 204, 3, 202, 4, 203, 5]

      # Fast path on empty ligature map and empty GID list
      assert OpenTypeTables.apply_ligatures([1, 10, 11], %{}) == [1, 10, 11]
      assert OpenTypeTables.apply_ligatures([], ligatures) == []
    end

    test "supports GSUB Extension LookupType 7 and LookupType 9 and clig feature" do
      coverage = <<1::16, 1::16, 10::16>>
      lig_fi = <<201::16, 2::16, 11::16>>
      lig_set = <<1::16, 4::16, lig_fi::binary>>
      lig_subtable = <<1::16, 8::16, 1::16, 14::16, coverage::binary, lig_set::binary>>
      ext_subtable = <<1::16, 4::16, 8::32, lig_subtable::binary>>

      gsub_ext7 = build_layout_table("liga", 7, [ext_subtable])
      gsub_ext9 = build_layout_table("clig", 9, [ext_subtable])

      assert OpenTypeTables.parse_gsub(gsub_ext7) == %{[10, 11] => 201}
      assert OpenTypeTables.parse_gsub(gsub_ext9) == %{[10, 11] => 201}
    end
  end

  describe "TrueType integration and malformed table resilience" do
    test "TrueType.parse/1 parses SFNSMono.ttf with ligatures and kerning_pairs maps" do
      data = File.read!("test/fixtures/fonts/SFNSMono.ttf")
      assert {:ok, font} = TrueType.parse(data)
      assert is_map(font.kerning_pairs)
      assert is_map(font.ligatures)
      assert Map.has_key?(font.raw_tables, "GSUB")

      # TrueType.apply_ligatures/2 delegates cleanly
      assert is_list(TrueType.apply_ligatures(font, [1, 2, 3]))

      assert TrueType.apply_ligatures(%{ligatures: %{[10, 11] => 99}}, [1, 10, 11, 2]) == [
               1,
               99,
               2
             ]

      assert TrueType.apply_ligatures(%{}, [1, 2, 3]) == [1, 2, 3]
    end

    test "malformed, truncated, or nil GPOS and GSUB binaries degrade gracefully to %{}" do
      bad_inputs = [
        nil,
        <<>>,
        <<0, 1, 0, 0>>,
        <<2::16, 0::16, 10::16, 10::16, 10::16>>,
        <<1::16, 0::16, 0xFFFF::16, 0xFFFF::16, 0xFFFF::16>>,
        :crypto.strong_rand_bytes(32)
      ]

      for input <- bad_inputs do
        assert OpenTypeTables.parse_gpos(input) == %{}
        assert OpenTypeTables.parse_gsub(input) == %{}
      end
    end
  end

  # Helper to wrap a single feature tag + single lookup with subtables into a valid
  # OpenType GPOS/GSUB binary table.
  defp build_layout_table(feature_tag, lookup_type, subtables, opts \\ []) do
    minor = Keyword.get(opts, :minor, 0)
    header_size = if minor == 1, do: 14, else: 10

    # Minimal ScriptList (0 scripts)
    script_list = <<0::16>>
    script_list_offset = header_size

    # FeatureList: 1 feature record -> Feature table with 1 lookup index (0)
    # featureCount(2) + tag(4) + offset(2) = 8 bytes before Feature table
    feature_table = <<0::16, 1::16, 0::16>>
    feature_list = <<1::16, feature_tag::binary-size(4), 8::16, feature_table::binary>>
    feature_list_offset = script_list_offset + byte_size(script_list)

    # Lookup table: lookupType(2) + lookupFlag(2) + subtableCount(2) + offsets(2*N) + subtables
    subtable_count = length(subtables)
    lookup_header_size = 6 + subtable_count * 2

    {rel_offsets, _end} =
      Enum.map_reduce(subtables, lookup_header_size, fn sub, offset ->
        {offset, offset + byte_size(sub)}
      end)

    offsets_bin = for off <- rel_offsets, into: <<>>, do: <<off::16>>
    subtables_bin = IO.iodata_to_binary(subtables)

    lookup_table =
      <<lookup_type::16, 0::16, subtable_count::16, offsets_bin::binary, subtables_bin::binary>>

    # LookupList: lookupCount(2) + offset(2) + lookup_table
    lookup_list = <<1::16, 4::16, lookup_table::binary>>
    lookup_list_offset = feature_list_offset + byte_size(feature_list)

    header =
      if minor == 1 do
        <<1::16, 1::16, script_list_offset::16, feature_list_offset::16, lookup_list_offset::16,
          0::32>>
      else
        <<1::16, 0::16, script_list_offset::16, feature_list_offset::16, lookup_list_offset::16>>
      end

    <<header::binary, script_list::binary, feature_list::binary, lookup_list::binary>>
  end
end
