defmodule PaperForge.PDFRepairTest do
  use ExUnit.Case, async: true

  alias PaperForge.{Page, Reference, Stream}
  alias PaperForge.PDF.{Analyzer, Editor, IncrementalWriter, Inspection, Parser, TextExtractor}
  alias PaperForge.PDF.Parser.Repair
  alias PaperForge.PDF.Transformation
  alias PaperForge.Test.PDFFixture, as: Fixture

  defp sample_pdf do
    PaperForge.new(compress: false)
    |> PaperForge.add_page(fn page ->
      page
      |> Page.text("Recovered Invoice Header", x: 72, y: 740, size: 16)
      |> Page.text("Line item alpha 42.00", x: 72, y: 700, size: 12)
    end)
    |> PaperForge.add_page(fn page ->
      Page.text(page, "Second page summary total", x: 72, y: 720, size: 12)
    end)
    |> PaperForge.to_binary()
  end

  describe "Parser.parse/2 repair mode" do
    test "recovers PDF with missing startxref and %%EOF" do
      pdf = sample_pdf()
      {xref_pos, _} = :binary.match(pdf, "xref")
      truncated = binary_part(pdf, 0, xref_pos)

      assert {:error, :missing_startxref} = Parser.parse(truncated)
      assert {:ok, doc} = Parser.parse(truncated, repair: true)
      assert doc.source_info.repaired? == true
      assert doc.source_info.cross_reference_type == :repaired
      assert doc.source_info.repair_info.reason == :missing_startxref
      assert doc.source_info.repair_info.recovered_objects == map_size(doc.objects)
      assert doc.source_info.trailer["Size"] == doc.next_object_id

      assert Inspection.page_count(doc) == 2
      extracted = TextExtractor.extract(doc)
      assert length(extracted) == 2
      assert Enum.at(extracted, 0).text =~ "Recovered Invoice Header"
      assert Enum.at(extracted, 0).text =~ "Line item alpha 42.00"
      assert Enum.at(extracted, 1).text =~ "Second page summary total"
    end

    test "recovers PDF with corrupted xref table byte offsets" do
      pdf = sample_pdf()

      corrupted =
        Regex.replace(~r/(\d{10}) 00000 n/, pdf, fn _match, offset_str ->
          shifted = String.to_integer(offset_str) + 37
          String.pad_leading(Integer.to_string(shifted), 10, "0") <> " 00000 n"
        end)

      assert {:error, _} = Parser.parse(corrupted)
      assert {:ok, doc} = Parser.parse(corrupted, repair: :auto)
      assert doc.source_info.repaired? == true
      assert doc.source_info.repair_info.recovered_objects == map_size(doc.objects)
      assert Inspection.page_count(doc) == 2
      assert Inspection.extract_text(doc, format: :text) =~ "Recovered Invoice Header"
      assert Inspection.extract_text(doc, format: :text) =~ "Second page summary total"
    end

    test "handles garbage prefix bytes before %PDF- header within 1024 bytes" do
      pdf = sample_pdf()
      garbage = "HTTP/1.1 200 OK\r\nX-Noise: 123\r\n" <> <<0, 1, 2, 255, 254>>
      prefixed = garbage <> pdf

      assert {:error, :invalid_pdf_header} = Parser.parse(prefixed)
      assert {:ok, doc} = Parser.parse(prefixed, repair: true)
      assert doc.source_info.repaired? == true
      assert doc.source_info.repair_info.header_offset == byte_size(garbage)
      assert Inspection.page_count(doc) == 2
      assert Inspection.extract_text(doc, format: :text) =~ "Recovered Invoice Header"

      # Also handles garbage prefix combined with missing startxref
      {xref_pos, _} = :binary.match(pdf, "xref")
      prefixed_damaged = garbage <> binary_part(pdf, 0, xref_pos)
      assert {:ok, doc2} = Parser.parse(prefixed_damaged, repair: :auto)
      assert doc2.source_info.repaired? == true
      assert doc2.source_info.repair_info.header_offset == byte_size(garbage)
      assert Inspection.page_count(doc2) == 2
    end

    test "rejects garbage prefix exceeding 1024 bytes" do
      pdf = sample_pdf()
      too_much_garbage = String.duplicate("X", 1025) <> pdf
      assert {:error, :invalid_pdf_header} = Parser.parse(too_much_garbage, repair: true)
    end

    test "recovers /Root directly from /Type /Catalog when trailer is truncated" do
      pdf = sample_pdf()
      {trailer_pos, _} = :binary.match(pdf, "trailer")
      truncated = binary_part(pdf, 0, trailer_pos) <> "trailer\n<< /Size 99"

      assert {:error, :missing_startxref} = Parser.parse(truncated)
      assert {:ok, doc} = Parser.parse(truncated, repair: true)
      assert doc.source_info.repaired? == true
      assert %Reference{} = doc.root_reference
      assert doc.objects[doc.root_reference.object_id].value["Type"] == {:name, "Catalog"}
      assert Inspection.page_count(doc) == 2
      assert Inspection.extract_text(doc, format: :text) =~ "Second page summary total"
    end

    test "keeps latest object version for incremental updates with duplicate object IDs" do
      base_pdf =
        PaperForge.new(compress: false)
        |> PaperForge.add_page(fn page ->
          Page.text(page, "Original revision body", x: 72, y: 720, size: 12)
        end)
        |> PaperForge.to_binary()

      assert {:ok, base_doc} = Parser.parse(base_pdf)
      updated_doc = Transformation.update_metadata(base_doc, title: "Revision Two Title")

      assert {:ok, inc_pdf} =
               IncrementalWriter.write(base_pdf, updated_doc, base_document: base_doc)

      # Corrupt all startxref markers so normal parsing fails and repair must scan all revisions
      damaged_inc = String.replace(inc_pdf, ~r/startxref\s+\d+\s+%%EOF/, "")

      assert {:error, _} = Parser.parse(damaged_inc)
      assert {:ok, repaired} = Parser.parse(damaged_inc, repair: true)
      assert repaired.source_info.repaired? == true
      assert Inspection.metadata(repaired)["Title"] == "Revision Two Title"
      assert Inspection.extract_text(repaired, format: :text) =~ "Original revision body"

      # Also test explicit duplicate object definitions with different generations
      first = Fixture.classic(Fixture.objects() ++ [{4, 0, "(old value)"}])

      second =
        Fixture.classic([{4, 2, "(latest value)"}], %{"Prev" => Fixture.offset(first)}, first)

      broken = String.replace(second, ~r/startxref\s+\d+\s+%%EOF/, "")

      assert {:ok, doc} = Parser.parse(broken, repair: true)
      assert %{generation: 2, value: "latest value"} = doc.objects[4]
    end

    test "recovers compressed /ObjStm objects when /XRef stream is damaged" do
      compressed_pdf = Fixture.compressed(false)
      broken = String.replace(compressed_pdf, ~r/startxref\s+\d+/, "startxref\n9999999")

      assert {:error, :invalid_pdf_offset} = Parser.parse(broken)
      assert {:ok, doc} = Parser.parse(broken, repair: true)
      assert doc.source_info.repaired? == true
      assert doc.objects[1].value["Type"] == {:name, "Pages"}
      assert doc.objects[2].value["Type"] == {:name, "Catalog"}
      assert doc.objects[3].value["Type"] == {:name, "Page"}
      assert Inspection.page_count(doc) == 1
    end

    test "does not misparse fake obj markers embedded inside stream data" do
      data = "endobj\n99 0 obj\n<< /Type /Catalog /Fake true >>\nendstream\nendobj\n"

      pdf =
        Fixture.classic(
          Fixture.objects() ++
            [
              {4, 0, "<< /Length 5 0 R >>\nstream\n#{data}\nendstream"},
              {5, 0, to_string(byte_size(data))}
            ]
        )

      {xref_pos, _} = :binary.match(pdf, "xref")
      damaged = binary_part(pdf, 0, xref_pos)

      assert {:ok, doc} = Parser.parse(damaged, repair: true)
      assert %Stream{data: ^data} = doc.objects[4].value
      refute Map.has_key?(doc.objects, 99)
    end

    test "keeps fast path untouched for valid PDFs" do
      pdf = sample_pdf()

      assert {:ok, normal_doc} = Parser.parse(pdf)
      assert {:ok, auto_doc} = Parser.parse(pdf, repair: :auto)
      assert {:ok, true_doc} = Parser.parse(pdf, repair: true)

      refute Map.get(normal_doc.source_info, :repaired?, false)
      refute Map.get(auto_doc.source_info, :repaired?, false)
      refute Map.get(true_doc.source_info, :repaired?, false)
      assert normal_doc.objects == auto_doc.objects
      assert normal_doc.source_info == auto_doc.source_info
    end

    test "works seamlessly with Inspection, Analyzer, TextExtractor, and Editor" do
      pdf = sample_pdf()
      {xref_pos, _} = :binary.match(pdf, "xref")
      damaged = binary_part(pdf, 0, xref_pos)

      assert {:ok, doc} = Parser.parse(damaged, repair: true)
      assert {:ok, inspection_report} = Inspection.analyze(doc)
      assert inspection_report.page_count == 2

      assert {:ok, analysis} = Analyzer.analyze(doc)
      assert analysis.page_count == 2

      pages = TextExtractor.extract(doc, layout: true)
      assert length(pages) == 2
      assert hd(pages).text =~ "Recovered Invoice Header"

      edited_bytes =
        doc
        |> Transformation.update_metadata(title: "Repaired & Edited")
        |> PaperForge.to_binary()

      # Re-saved PDF is completely valid without repair mode
      assert {:ok, clean_doc} = Parser.parse(edited_bytes)
      assert Inspection.page_count(clean_doc) == 2
      assert Inspection.metadata(clean_doc)["Title"] == "Repaired & Edited"
      assert Inspection.extract_text(clean_doc, format: :text) =~ "Recovered Invoice Header"

      # Also verify Editor.repair/2 directly on the damaged binary
      assert {:ok, repaired_bytes} = Editor.repair(damaged)
      assert {:ok, repaired_doc} = Parser.parse(repaired_bytes)
      assert Inspection.page_count(repaired_doc) == 2
    end

    test "validates repair option and never allocates dynamic atoms" do
      pdf = sample_pdf()
      assert {:error, :invalid_repair_option} = Parser.parse(pdf, repair: :invalid_mode)

      marker = "repair_no_atom_#{System.unique_integer([:positive])}"
      {xref_pos, _} = :binary.match(pdf, "xref")

      damaged =
        binary_part(pdf, 0, xref_pos) <> "\n99 0 obj\n<< /#{marker} (#{marker}) >>\nendobj\n"

      assert {:ok, _doc} = Parser.parse(damaged, repair: true)
      assert_raise ArgumentError, fn -> String.to_existing_atom(marker) end
    end
  end

  describe "Repair.recover/2 direct API" do
    test "returns objects, trailer, and structure metadata directly" do
      pdf = sample_pdf()
      {xref_pos, _} = :binary.match(pdf, "xref")
      damaged = binary_part(pdf, 0, xref_pos)

      assert {:ok, {objects, trailer, structure}} = Repair.recover(damaged)
      assert map_size(objects) > 0
      assert %Reference{} = trailer["Root"]
      assert is_integer(trailer["Size"])
      assert structure.repaired? == true
      assert structure.cross_reference_type == :repaired
      assert is_map(structure.repair_info.xref_offsets)
    end
  end
end
