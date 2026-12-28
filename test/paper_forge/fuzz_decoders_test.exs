defmodule PaperForge.FuzzDecodersTest do
  use ExUnit.Case, async: false
  use ExUnitProperties

  alias PaperForge.Fonts.TrueType
  alias PaperForge.Images.WebP
  alias PaperForge.PDF.{Analyzer, Parser}
  alias PaperForge.Signature

  @parser_opts [
    timeout: 500,
    max_file_size: 100_000,
    max_objects: 200,
    max_recursion_depth: 16,
    max_uncompressed_stream_bytes: 32_000
  ]

  setup_all do
    # Warm up modules so code loading does not skew atom_count assertions.
    _ = WebP.parse(<<>>)
    _ = TrueType.parse(<<>>)
    _ = Parser.parse(<<>>, @parser_opts)
    _ = Analyzer.analyze(<<>>, @parser_opts)
    _ = Signature.verify("%PDF-1.7\n%%EOF", @parser_opts)
    :ok
  end

  property "WebP.parse/1 handles random and corrupted RIFF/WEBP payloads safely without allocating atoms" do
    webp_gen = one_of([binary(min_length: 0, max_length: 256), corrupted_webp_gen()])

    check all(payload <- webp_gen, max_runs: 40) do
      assert_safe_and_no_atoms(fn -> WebP.parse(payload) end)
    end
  end

  property "TrueType.parse/1 handles random and corrupted sfnt/OTTO/ttcf payloads safely without allocating atoms" do
    font_gen = one_of([binary(min_length: 0, max_length: 256), corrupted_font_gen()])

    check all(payload <- font_gen, max_runs: 40) do
      assert_safe_and_no_atoms(fn -> TrueType.parse(payload) end)
    end
  end

  property "Signature.verify/2 handles malformed ByteRange and DER/CMS Contents safely without allocating atoms" do
    check all(payload <- corrupted_signed_pdf_gen(), max_runs: 40) do
      assert_safe_and_no_atoms(fn -> Signature.verify(payload, @parser_opts) end)
    end
  end

  property "PDF.Parser.parse/2 handles corrupted headers, xref tables, streams, and cycles safely without allocating atoms" do
    check all(payload <- corrupted_pdf_gen(), max_runs: 40) do
      assert_safe_and_no_atoms(fn -> Parser.parse(payload, @parser_opts) end)
    end
  end

  property "PDF.Analyzer.analyze/2 handles adversarial and corrupted binaries safely without allocating atoms" do
    adversarial_gen = one_of([binary(min_length: 0, max_length: 256), corrupted_pdf_gen()])

    check all(payload <- adversarial_gen, max_runs: 40) do
      assert_safe_and_no_atoms(fn -> Analyzer.analyze(payload, @parser_opts) end)
    end
  end

  defp assert_safe_and_no_atoms(fun) do
    atoms_before = :erlang.system_info(:atom_count)
    result = fun.()
    atoms_after = :erlang.system_info(:atom_count)

    assert match?({:ok, _}, result) or match?({:error, _}, result)
    assert atoms_after == atoms_before
  end

  defp corrupted_webp_gen do
    chunk_id_gen = member_of(["VP8 ", "VP8L", "VP8X"])

    gen all(
          chunk_id <- chunk_id_gen,
          declared_size <- integer(0..1024),
          body <- binary(min_length: 0, max_length: 128),
          extra_alph? <- boolean(),
          alph_body <- binary(min_length: 0, max_length: 48)
        ) do
      chunks =
        if extra_alph? and chunk_id == "VP8X" do
          vp8x = <<"VP8X", 10::32-little, binary_part_pad(body, 10)::binary>>
          alph = <<"ALPH", byte_size(alph_body)::32-little, alph_body::binary>>
          vp8x <> alph <> <<chunk_id::binary, declared_size::32-little, body::binary>>
        else
          <<chunk_id::binary, declared_size::32-little, body::binary>>
        end

      riff_size = byte_size("WEBP") + byte_size(chunks)
      <<"RIFF", riff_size::32-little, "WEBP", chunks::binary>>
    end
  end

  defp corrupted_font_gen do
    header_gen = member_of([<<0x00, 0x01, 0x00, 0x00>>, "OTTO", "ttcf"])

    gen all(
          header <- header_gen,
          num_tables <- integer(0..32),
          rest <- binary(min_length: 0, max_length: 256)
        ) do
      if header == "ttcf" do
        <<"ttcf", 0x00010000::32-big, num_tables::32-big, rest::binary>>
      else
        <<header::binary, num_tables::16-big, 0::16, 0::16, 0::16, rest::binary>>
      end
    end
  end

  defp corrupted_signed_pdf_gen do
    gen all(
          br1 <- integer(-10..500),
          br2 <- integer(-10..500),
          br3 <- integer(-10..500),
          br4 <- integer(-10..500),
          cms_bytes <- binary(min_length: 0, max_length: 96),
          truncate_at <- integer(20..220)
        ) do
      hex = Base.encode16(cms_bytes)

      pdf = """
      %PDF-1.7
      1 0 obj
      << /Type /Catalog /Pages 2 0 R /AcroForm << /Fields [4 0 R] /SigFlags 3 >> >>
      endobj
      2 0 obj
      << /Type /Pages /Kids [3 0 R] /Count 1 >>
      endobj
      3 0 obj
      << /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Annots [4 0 R] >>
      endobj
      4 0 obj
      << /Type /Annot /Subtype /Widget /FT /Sig /V 5 0 R >>
      endobj
      5 0 obj
      << /Type /Sig /Filter /Adobe.PPKLite /SubFilter /ETSI.CAdES.detached /ByteRange [#{br1} #{br2} #{br3} #{br4}] /Contents <#{hex}> >>
      endobj
      trailer
      << /Size 6 /Root 1 0 R >>
      %%EOF
      """

      if rem(truncate_at, 5) == 0 and truncate_at < byte_size(pdf) do
        binary_part(pdf, 0, truncate_at)
      else
        pdf
      end
    end
  end

  defp corrupted_pdf_gen do
    one_of([
      truncated_xref_pdf_gen(),
      garbage_stream_pdf_gen(),
      cyclic_ref_pdf_gen()
    ])
  end

  defp truncated_xref_pdf_gen do
    gen all(
          header <- member_of(["%PDF-1.7", "%PDF-2.0", "%PDF-0.9", "%GARBAGE"]),
          xref_offset <- integer(0..5000),
          tail <- binary(min_length: 0, max_length: 64)
        ) do
      "#{header}\n1 0 obj\n<< /Type /Catalog >>\nendobj\nxref\n0 10\n0000000000 65535 f \n" <>
        tail <> "\ntrailer\n<< /Root 1 0 R >>\nstartxref\n#{xref_offset}\n%%EOF"
    end
  end

  defp garbage_stream_pdf_gen do
    gen all(
          declared_len <- integer(-5..512),
          stream_data <- binary(min_length: 0, max_length: 128),
          filter <- member_of(["/FlateDecode", "/ASCII85Decode", "/LZWDecode", "/Unknown"])
        ) do
      """
      %PDF-1.7
      1 0 obj
      << /Type /Catalog /Pages 2 0 R >>
      endobj
      2 0 obj
      << /Type /Pages /Kids [3 0 R] /Count 1 >>
      endobj
      3 0 obj
      << /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents 4 0 R >>
      endobj
      4 0 obj
      << /Length #{declared_len} /Filter #{filter} >>
      stream
      #{stream_data}
      endstream
      endobj
      trailer
      << /Size 5 /Root 1 0 R >>
      %%EOF
      """
    end
  end

  defp cyclic_ref_pdf_gen do
    gen all(depth <- integer(2..6)) do
      cycle_objs =
        Enum.map_join(1..depth, "\n", fn idx ->
          next_idx = if idx == depth, do: 1, else: idx + 1

          "#{idx} 0 obj\n<< /Type /Pages /Kids [#{next_idx} 0 R] /Parent #{next_idx} 0 R /Count 1 >>\nendobj"
        end)

      "%PDF-1.7\n#{cycle_objs}\ntrailer\n<< /Size #{depth + 1} /Root 1 0 R >>\n%%EOF\n"
    end
  end

  defp binary_part_pad(bin, target) when byte_size(bin) >= target do
    binary_part(bin, 0, target)
  end

  defp binary_part_pad(bin, target) do
    bin <> :binary.copy(<<0>>, target - byte_size(bin))
  end
end
