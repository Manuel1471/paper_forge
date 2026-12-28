defmodule PaperForge.EditorAnalyzerMaxTest do
  use ExUnit.Case, async: true

  alias PaperForge.{Document, Page, Stream}
  alias PaperForge.PDF.{Analyzer, Composer, Editor, Graph, Inspection, Parser}

  defp build_sample_doc(page_count, opts \\ []) do
    compress = Keyword.get(opts, :compress, true)

    doc =
      Enum.reduce(1..page_count, PaperForge.new(compress: compress), fn idx, acc ->
        PaperForge.add_page(acc, [size: :a4, origin: :top_left, margins: 48], fn page ->
          page
          |> Page.text("Chapter #{idx} Heading", y: 72, font: :helvetica_bold, size: 16)
          |> Page.text("Sample body paragraph on page #{idx}.",
            y: 110,
            font: :helvetica,
            size: 12
          )
        end)
      end)

    PaperForge.metadata(doc,
      title: "PaperForge Max Spec",
      author: "Ada Lovelace",
      subject: "PDF Engineering",
      keywords: ["elixir", "pdf", "pure"],
      creator: "PaperForge Suite"
    )
  end

  defp attach_xmp(doc) do
    xmp = """
    <?xpacket begin="" id="W5M0MpCehiHzreSzNTczkc9d"?>
    <x:xmpmeta xmlns:x="adobe:ns:meta/">
      <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
        <rdf:Description rdf:about=""
          xmlns:dc="http://purl.org/dc/elements/1.1/"
          xmlns:pdf="http://ns.adobe.com/pdf/1.3/"
          xmlns:xmp="http://ns.adobe.com/xap/1.0/"
          xmlns:pdfaid="http://www.aiim.org/pdfa/ns/id/">
          <dc:title><rdf:Alt><rdf:li xml:lang="x-default">XMP Title &amp; More</rdf:li></rdf:Alt></dc:title>
          <dc:creator><rdf:Seq><rdf:li>Grace Hopper</rdf:li></rdf:Seq></dc:creator>
          <pdf:Producer>PaperForge XMP</pdf:Producer>
          <xmp:CreatorTool>PaperForge Builder</xmp:CreatorTool>
          <pdfaid:part>3</pdfaid:part>
          <pdfaid:conformance>B</pdfaid:conformance>
        </rdf:Description>
      </rdf:RDF>
    </x:xmpmeta>
    <?xpacket end="w"?>
    """

    stream =
      Stream.new(xmp,
        dictionary: %{
          "Type" => {:name, "Metadata"},
          "Subtype" => {:name, "XML"}
        }
      )

    {doc, xmp_ref} = Document.add_object(doc, stream)
    Document.update_object(doc, doc.root_reference, &Map.put(&1, "Metadata", xmp_ref))
  end

  describe "Editor attachments" do
    test "add_attachment embeds files, preserves existing ones, and remove_attachments cleans up" do
      pdf = build_sample_doc(1) |> PaperForge.to_binary()

      assert {:ok, with_one} =
               Editor.add_attachment(pdf, "invoice.json", ~s({"total":42}),
                 mime_type: "application/json",
                 description: "Invoice payload"
               )

      assert is_binary(with_one)

      with_two =
        Editor.add_attachment!(with_one, "notes.txt", "hello world",
          mime_type: "text/plain",
          description: "Notes"
        )

      attachments = Inspection.extract_attachments(with_two)
      assert length(attachments) == 2

      by_name = Map.new(attachments, &{&1.name, &1})
      assert by_name["invoice.json"].data == ~s({"total":42})
      assert by_name["invoice.json"].mime_type == "application/json"
      assert by_name["notes.txt"].data == "hello world"
      assert by_name["notes.txt"].mime_type == "text/plain"

      assert {:ok, only_notes} = Editor.remove_attachments(with_two, names: ["invoice.json"])
      remaining = Inspection.extract_attachments(only_notes)
      assert Enum.map(remaining, & &1.name) == ["notes.txt"]

      cleaned = Editor.remove_attachments!(with_two)
      assert Inspection.extract_attachments(cleaned) == []
    end

    test "validates attachment filename and option keys" do
      pdf = build_sample_doc(1) |> PaperForge.to_binary()

      assert {:error, :invalid_filename} = Editor.add_attachment(pdf, "", "data")

      assert {:error, {:unknown_options, [:bogus]}} =
               Editor.add_attachment(pdf, "a.txt", "x", bogus: 1)

      assert {:error, :invalid_attachment_names} = Editor.remove_attachments(pdf, names: [123])
    end
  end

  describe "Page labels round-trip" do
    test "set_page_labels and extract_page_labels support all styles, prefixes, and starts" do
      pdf = build_sample_doc(7) |> PaperForge.to_binary()

      # Default without PageLabels
      assert {:ok, ["1", "2", "3", "4", "5", "6", "7"]} = Analyzer.extract_page_labels(pdf)

      specs = [
        {1, style: :roman_lower},
        {3, style: :roman_upper, start: 4},
        {4, style: :decimal, prefix: "A-", start: 1},
        {6, style: :alpha_upper},
        {7, style: :none, prefix: "Cover"}
      ]

      assert {:ok, labeled_pdf} = Editor.set_page_labels(pdf, specs)
      assert is_binary(labeled_pdf)

      assert {:ok, ["i", "ii", "IV", "A-1", "A-2", "A", "Cover"]} =
               Analyzer.extract_page_labels(labeled_pdf)

      assert ["i", "ii", "IV", "A-1", "A-2", "A", "Cover"] ==
               Analyzer.extract_page_labels!(labeled_pdf)

      # Alpha lower + bang variant
      lower_pdf = Editor.set_page_labels!(pdf, [{1, style: :alpha_lower, start: 2}])
      assert ["b", "c", "d", "e", "f", "g", "h"] == Analyzer.extract_page_labels!(lower_pdf)
    end

    test "rejects invalid page label styles, out-of-range pages, and duplicates" do
      pdf = build_sample_doc(2) |> PaperForge.to_binary()

      assert {:error, {:invalid_page_label_style, :bogus}} =
               Editor.set_page_labels(pdf, [{1, style: :bogus}])

      assert {:error, {:page_out_of_range, 5, 2}} =
               Editor.set_page_labels(pdf, [{5, style: :decimal}])

      assert {:error, {:duplicate_page_label_index, 1}} =
               Editor.set_page_labels(pdf, [{1, style: :decimal}, {1, style: :roman_lower}])
    end
  end

  describe "Viewer preferences" do
    test "set_viewer_preferences writes ViewerPreferences, PageLayout, and PageMode" do
      pdf = build_sample_doc(2) |> PaperForge.to_binary()

      assert {:ok, updated_pdf} =
               Editor.set_viewer_preferences(pdf,
                 display_doc_title: true,
                 fit_window: true,
                 center_window: true,
                 hide_toolbar: false,
                 hide_menubar: true,
                 hide_window_ui: false,
                 non_full_screen_page_mode: :use_outlines,
                 direction: :r2l,
                 page_layout: :two_page_right,
                 page_mode: :use_outlines
               )

      assert {:ok, parsed} = Parser.parse(updated_pdf)
      catalog = Graph.resolve!(parsed, parsed.root_reference)
      vp = Graph.resolve!(parsed, catalog["ViewerPreferences"])

      assert vp["DisplayDocTitle"] == true
      assert vp["FitWindow"] == true
      assert vp["CenterWindow"] == true
      assert vp["HideToolbar"] == false
      assert vp["HideMenubar"] == true
      assert vp["HideWindowUI"] == false
      assert vp["NonFullScreenPageMode"] == {:name, "UseOutlines"}
      assert vp["Direction"] == {:name, "R2L"}
      assert catalog["PageLayout"] == {:name, "TwoPageRight"}
      assert catalog["PageMode"] == {:name, "UseOutlines"}

      # Bang variant preserves existing ViewerPreferences keys while updating
      updated2 = Editor.set_viewer_preferences!(updated_pdf, %{direction: :l2r})
      {:ok, parsed2} = Parser.parse(updated2)

      vp2 =
        Graph.resolve!(
          parsed2,
          Graph.resolve!(parsed2, parsed2.root_reference)["ViewerPreferences"]
        )

      assert vp2["Direction"] == {:name, "L2R"}
      assert vp2["DisplayDocTitle"] == true
    end

    test "rejects unknown preference keys and invalid enum values" do
      pdf = build_sample_doc(1) |> PaperForge.to_binary()

      assert {:error, {:unknown_viewer_preference, :evil_key}} =
               Editor.set_viewer_preferences(pdf, evil_key: true)

      assert {:error, {:invalid_viewer_preference_value, :direction, :sideways}} =
               Editor.set_viewer_preferences(pdf, direction: :sideways)

      assert {:error, {:invalid_viewer_preference_value, :fit_window, "yes"}} =
               Editor.set_viewer_preferences(pdf, fit_window: "yes")
    end
  end

  describe "Stream deduplication in optimize_with_report/2" do
    test "deduplicates identical streams in merged duplicate PDFs and shrinks output" do
      raw_pixels = :binary.copy(<<10, 20, 30, 40, 50, 60>>, 512)

      doc = PaperForge.new(compress: false)

      {doc, img_ref} =
        Document.add_object(
          doc,
          Stream.new(raw_pixels,
            dictionary: %{
              "Type" => {:name, "XObject"},
              "Subtype" => {:name, "Image"},
              "Width" => 32,
              "Height" => 32,
              "ColorSpace" => {:name, "DeviceRGB"},
              "BitsPerComponent" => 8
            }
          )
        )

      doc =
        PaperForge.add_page(doc, fn page ->
          Page.text(page, "Repeated Sheet", x: 72, y: 700, size: 14)
        end)

      {:ok, [p1]} = Graph.pages(doc)

      doc =
        Document.update_object(doc, p1.reference, fn dict ->
          res = Graph.resolve!(doc, dict["Resources"]) || %{}
          Map.put(dict, "Resources", Map.put(res, "XObject", %{"Im0" => img_ref}))
        end)

      single_pdf = PaperForge.to_binary(doc)
      {:ok, merged_doc} = Composer.merge([single_pdf, single_pdf, single_pdf])
      merged_pdf = PaperForge.to_binary(merged_doc)

      assert {:ok, optimized_doc, report} = Editor.optimize_with_report(merged_pdf)
      assert report.deduplicated_streams > 0
      assert report.bytes_after < report.bytes_before
      assert Inspection.page_count(optimized_doc) == 3
    end
  end

  describe "PDF repair" do
    test "repairs a valid PDF and a damaged PDF with corrupted xref and trailing garbage" do
      valid_pdf = build_sample_doc(2) |> PaperForge.to_binary()

      # Valid PDF repair produces deterministic, spec-compliant output
      assert {:ok, repaired_valid_a} = Editor.repair(valid_pdf)
      assert {:ok, repaired_valid_b} = Editor.repair(valid_pdf)
      assert repaired_valid_a == repaired_valid_b
      assert {:ok, parsed_valid} = Parser.parse(repaired_valid_a)
      assert Inspection.page_count(parsed_valid) == 2

      # Damaged PDF: truncate xref/trailer and append garbage bytes
      {xref_pos, _} = :binary.match(valid_pdf, "\nxref\n")
      damaged_pdf = binary_part(valid_pdf, 0, xref_pos) <> "\n%%CORRUPT_TAIL_GARBAGE%%"

      assert {:error, _} = Parser.parse(damaged_pdf)
      assert {:ok, repaired_pdf} = Editor.repair(damaged_pdf)
      assert {:ok, parsed} = Parser.parse(repaired_pdf)
      assert Inspection.page_count(parsed) == 2
      assert repaired_pdf =~ "/ID ["

      text = Inspection.extract_text(parsed, format: :text)
      assert text =~ "Chapter 1 Heading"
      assert text =~ "Chapter 2 Heading"

      # Bang variant
      assert is_binary(Editor.repair!(damaged_pdf))
    end

    test "returns error for completely unrecoverable binary" do
      assert {:error, :unrecoverable_pdf} = Editor.repair("not a pdf at all obj ???")
    end
  end

  describe "Analyzer extract_fonts, extract_metadata, and extract_structured" do
    test "extract_fonts returns per-font inventory with embedded? and subset? flags" do
      pdf = build_sample_doc(2) |> PaperForge.to_binary()

      assert {:ok, fonts} = Analyzer.extract_fonts(pdf)
      assert fonts == Analyzer.extract_fonts!(pdf)
      assert length(fonts) >= 2

      base_fonts = Enum.map(fonts, & &1.base_font)
      assert "Helvetica" in base_fonts
      assert "Helvetica-Bold" in base_fonts

      for font <- fonts do
        assert is_binary(font.name)
        assert is_binary(font.subtype)
        assert is_boolean(font.embedded?)
        assert is_boolean(font.subset?)
        assert font.pages == [1, 2]
      end
    end

    test "extract_metadata combines Info dictionary and XMP metadata" do
      pdf = build_sample_doc(2) |> attach_xmp() |> PaperForge.to_binary()

      assert {:ok, meta} = Analyzer.extract_metadata(pdf)
      assert meta == Analyzer.extract_metadata!(pdf)

      assert meta.page_count == 2
      assert is_binary(meta.pdf_version)
      assert meta.info.title == "PaperForge Max Spec"
      assert meta.info.author == "Ada Lovelace"
      assert meta.info.subject == "PDF Engineering"
      assert meta.info.keywords == "elixir, pdf, pure"
      assert meta.info.creator == "PaperForge Suite"

      assert meta.xmp.title == "XMP Title & More"
      assert meta.xmp.creator == "Grace Hopper"
      assert meta.xmp.producer == "PaperForge XMP"
      assert meta.xmp.creator_tool == "PaperForge Builder"
      assert meta.xmp.pdfa_part == "3"
      assert meta.xmp.pdfa_conformance == "B"
    end

    test "extract_structured returns single-pass full document intelligence" do
      doc =
        build_sample_doc(2)
        |> attach_xmp()

      {:ok, doc_with_link} =
        Editor.add_annotation(doc, 1, :link,
          rect: [50, 700, 200, 720],
          uri: "https://paperforge.dev"
        )

      pdf =
        doc_with_link
        |> PaperForge.to_binary()
        |> Editor.set_page_labels!([{1, style: :roman_lower}, {2, style: :decimal, prefix: "P-"}])

      assert {:ok, result} = Analyzer.extract_structured(pdf)
      assert result == Analyzer.extract_structured!(pdf)

      assert result.page_count == 2
      assert result.metadata.info.title == "PaperForge Max Spec"
      assert result.metadata.xmp.producer == "PaperForge XMP"
      assert result.page_labels == ["i", "P-1"]
      assert length(result.fonts) >= 2
      assert [%{page: 1, type: :uri, uri: "https://paperforge.dev"}] = result.links
      assert is_list(result.images)
      assert is_list(result.tables)
      assert result.text =~ "Chapter 1 Heading"
      assert result.text =~ "Chapter 2 Heading"
      assert length(result.pages) == 2

      [p1, p2] = result.pages
      assert p1.number == 1
      assert p1.label == "i"
      assert p1.text =~ "Chapter 1 Heading"
      assert p2.number == 2
      assert p2.label == "P-1"
      assert p2.text =~ "Chapter 2 Heading"
    end
  end
end
