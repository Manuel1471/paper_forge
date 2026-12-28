defmodule PaperForge.ParsersComprehensiveTest do
  use ExUnit.Case, async: true

  alias PaperForge.PDF.Editor
  alias PaperForge.PDF.IncrementalWriter
  alias PaperForge.PDF.Inspection
  alias PaperForge.PDF.Transformation
  use ExUnitProperties

  alias PaperForge.Import.HTMLParser
  alias PaperForge.Page
  alias PaperForge.PDF.{Analyzer, Filters, Parser, TextExtractor}
  alias PaperForge.Stream

  describe "PDF.Filters decoding and round-trip properties" do
    test "decodes Flate, ASCIIHex, ASCII85, RunLength, filter chains, and PNG predictors" do
      raw = "PaperForge stream payload 12345"

      # FlateDecode
      flate_stream =
        Stream.new(:zlib.compress(raw), dictionary: %{"Filter" => {:name, "FlateDecode"}})

      assert {:ok, ^raw} = Filters.decode(flate_stream)

      # ASCIIHexDecode with whitespace and odd-length trailing nibble
      hex_stream =
        Stream.new(" 48 65 6C 6C 6F >", dictionary: %{"Filter" => {:name, "ASCIIHexDecode"}})

      assert {:ok, "Hello"} = Filters.decode(hex_stream)

      odd_hex = Stream.new("4>", dictionary: %{"Filter" => {:name, "AHx"}})
      assert {:ok, "@"} = Filters.decode(odd_hex)

      # ASCII85Decode with whitespace and z shorthand
      a85_stream =
        Stream.new("z 87cURD_*#TDfTZ)+T ~>", dictionary: %{"Filter" => {:name, "ASCII85Decode"}})

      assert {:ok, <<0, 0, 0, 0, "Hello, world!">>} = Filters.decode(a85_stream)

      # RunLengthDecode literal + repeat + EOD
      rl_stream =
        Stream.new(<<3, "Test", 253, ?!, 128>>,
          dictionary: %{"Filter" => {:name, "RunLengthDecode"}}
        )

      assert {:ok, "Test!!!!"} = Filters.decode(rl_stream)

      # Filter chain: ASCIIHex -> Flate
      chained =
        Stream.new(Base.encode16(:zlib.compress(raw)) <> ">",
          dictionary: %{"Filter" => [{:name, "ASCIIHexDecode"}, {:name, "FlateDecode"}]}
        )

      assert {:ok, ^raw} = Filters.decode(chained)

      # PNG predictor (filter 0 None, filter 1 Sub, filter 2 Up, filter 3 Average, filter 4 Paeth)
      # Row 0 (None): [10, 20, 30] -> [10, 20, 30]
      # Row 1 (Sub):  [5, 5, 5]    -> [5, 10, 15]
      # Row 2 (Up):   [1, 2, 3]    -> [6, 12, 18]
      # Row 3 (Avg):  [0, 0, 0]    -> [3, 7, 12]
      # Row 4 (Paeth):[0, 0, 0]    -> [3, 7, 12]
      pred_data =
        <<0, 10, 20, 30, 1, 5, 5, 5, 2, 1, 2, 3, 3, 0, 0, 0, 4, 0, 0, 0>>

      pred_stream =
        Stream.new(:zlib.compress(pred_data),
          dictionary: %{
            "Filter" => {:name, "FlateDecode"},
            "DecodeParms" => %{"Predictor" => 15, "Columns" => 3}
          }
        )

      assert {:ok, <<10, 20, 30, 5, 10, 15, 6, 12, 18, 3, 7, 12, 3, 7, 12>>} =
               Filters.decode(pred_stream)

      # Unsupported LZWDecode fails cleanly without raising
      lzw_stream = Stream.new(<<0x80, 0x01>>, dictionary: %{"Filter" => {:name, "LZWDecode"}})

      assert {:error, {:unsupported_stream_filter, {:name, "LZWDecode"}}} =
               Filters.decode(lzw_stream)
    end

    property "FlateDecode, ASCIIHexDecode, and RunLengthDecode round-trip arbitrary binaries" do
      check all(data <- binary(min_length: 0, max_length: 256), max_runs: 50) do
        flate =
          Stream.new(:zlib.compress(data), dictionary: %{"Filter" => {:name, "FlateDecode"}})

        assert {:ok, ^data} = Filters.decode(flate)

        hex =
          Stream.new(Base.encode16(data) <> ">",
            dictionary: %{"Filter" => {:name, "ASCIIHexDecode"}}
          )

        assert {:ok, ^data} = Filters.decode(hex)

        rl_encoded = encode_run_length(data)
        rl = Stream.new(rl_encoded, dictionary: %{"Filter" => {:name, "RunLengthDecode"}})
        assert {:ok, ^data} = Filters.decode(rl)
      end
    end
  end

  describe "PDF.Parser syntax, object streams, xref streams, and incremental updates" do
    test "parses comments, nested dicts/arrays, escaped strings, hex strings, and #XX names" do
      objects = [
        {1,
         "<< /Type /Catalog /Pages 2 0 R /Custom#20Key " <>
           "<< /Nested [1 -2 3.5 true false null (a\\(b\\)c\\n\\101) <48656C6C6F>] >> >>"},
        {2, "<< /Type /Pages /Kids [3 0 R] /Count 1 >>"},
        {3, "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] >> % trailing comment"}
      ]

      pdf = assemble_simple_pdf(objects, "% Binary comment header\n")

      assert {:ok, doc} = Parser.parse(pdf)
      catalog = doc.objects[1].value
      assert catalog["Type"] == {:name, "Catalog"}
      nested = catalog["Custom Key"]["Nested"]
      assert Enum.at(nested, 0) == 1
      assert Enum.at(nested, 1) == -2
      assert Enum.at(nested, 2) == 3.5
      assert Enum.at(nested, 3) == true
      assert Enum.at(nested, 4) == false
      assert Enum.at(nested, 5) == nil
      assert Enum.at(nested, 6) == "a(b)c\nA"
      assert Enum.at(nested, 7) == {:hex_string, "Hello"}
    end

    test "parses compressed object streams (/ObjStm) and cross-reference streams (/XRef)" do
      pdf = build_xref_and_objstm_pdf()
      assert {:ok, doc} = Parser.parse(pdf)
      assert doc.objects[1].value["Type"] == {:name, "Catalog"}
      assert doc.objects[2].value["Count"] == 1
      assert doc.objects[3].value["Type"] == {:name, "Page"}
      assert Inspection.page_count(doc) == 1
    end

    test "parses incremental updates and preserves latest revision objects" do
      base_pdf =
        PaperForge.new(compress: false)
        |> PaperForge.add_page(fn page ->
          Page.text(page, "Revision 1", x: 72, y: 720, size: 12)
        end)
        |> PaperForge.to_binary()

      assert {:ok, base_doc} = PaperForge.open(base_pdf)

      updated_doc =
        Transformation.update_metadata(base_doc, title: "Updated Title Rev 2")

      assert {:ok, inc_pdf} =
               IncrementalWriter.write(base_pdf, updated_doc, base_document: base_doc)

      assert String.starts_with?(inc_pdf, base_pdf)
      assert {:ok, parsed} = PaperForge.open(inc_pdf)
      assert Inspection.metadata(parsed)["Title"] == "Updated Title Rev 2"
      assert Inspection.extract_text(parsed, format: :text) =~ "Revision 1"
    end
  end

  describe "PDF.TextExtractor layout, tables, concurrency, and CMap/ToUnicode" do
    test "extracts positioned spans with coordinates and bboxes, plus multi-page subsets" do
      pdf =
        PaperForge.new(compress: false)
        |> PaperForge.add_page(fn page ->
          page
          |> Page.text("Alpha Heading", x: 72, y: 740, size: 16)
          |> Page.text("Beta Body", x: 72, y: 700, size: 12)
        end)
        |> PaperForge.add_page(fn page ->
          Page.text(page, "Second Page Content", x: 100, y: 680, size: 12)
        end)
        |> PaperForge.to_binary()

      assert {:ok, doc} = PaperForge.open(pdf)
      pages = TextExtractor.extract(doc, layout: true)
      assert length(pages) == 2

      [p1, p2] = pages
      assert p1.page == 1
      assert p1.text =~ "Alpha Heading"
      assert p1.text =~ "Beta Body"
      assert is_list(p1.spans) and p1.spans != []

      alpha_span = Enum.find(p1.spans, &(&1.text =~ "Alpha"))
      assert alpha_span != nil
      assert_in_delta alpha_span.x, 72.0, 2.0
      assert_in_delta alpha_span.y, 740.0, 2.0
      assert alpha_span.font_size == 16

      assert p2.page == 2
      assert p2.text =~ "Second Page Content"

      # Subset selection
      subset = TextExtractor.extract(doc, pages: [2])
      assert length(subset) == 1
      assert hd(subset).page == 2
      assert hd(subset).text =~ "Second Page Content"
    end

    test "reconstructs multi-row multi-column tables from positioned text" do
      pdf =
        PaperForge.new(compress: false)
        |> PaperForge.add_page(fn page ->
          page
          |> Page.text("Item", x: 72, y: 720, size: 11)
          |> Page.text("Qty", x: 220, y: 720, size: 11)
          |> Page.text("Price", x: 340, y: 720, size: 11)
          |> Page.text("Widget A", x: 72, y: 700, size: 11)
          |> Page.text("2", x: 220, y: 700, size: 11)
          |> Page.text("$10.00", x: 340, y: 700, size: 11)
          |> Page.text("Widget B", x: 72, y: 680, size: 11)
          |> Page.text("5", x: 220, y: 680, size: 11)
          |> Page.text("$25.00", x: 340, y: 680, size: 11)
        end)
        |> PaperForge.to_binary()

      assert {:ok, doc} = PaperForge.open(pdf)
      tables = TextExtractor.extract_tables(doc, row_tolerance: 4.0, column_gap: 10.0)
      assert length(tables) == 1
      [table] = tables
      assert table.page == 1
      assert length(table.rows) == 3
      assert Enum.at(table.rows, 0) == ["Item", "Qty", "Price"]
      assert Enum.at(table.rows, 1) == ["Widget A", "2", "$10.00"]
      assert Enum.at(table.rows, 2) == ["Widget B", "5", "$25.00"]
    end

    test "produces identical output for concurrency: 1 vs :auto on 18-page document" do
      doc_builder =
        Enum.reduce(1..18, PaperForge.new(compress: false), fn i, acc ->
          PaperForge.add_page(acc, fn page ->
            Page.text(page, "Page #{i} marker text", x: 72, y: 720, size: 12)
          end)
        end)

      assert {:ok, doc} = PaperForge.open(PaperForge.to_binary(doc_builder))

      seq = TextExtractor.extract(doc, layout: true, concurrency: 1)
      auto = TextExtractor.extract(doc, layout: true, concurrency: :auto)
      par4 = TextExtractor.extract(doc, layout: true, concurrency: 4)

      assert length(seq) == 18
      assert seq == auto
      assert seq == par4
    end

    test "decodes CMap /ToUnicode beginbfchar and beginbfrange mappings" do
      pdf = build_tounicode_cmap_pdf()
      assert {:ok, doc} = PaperForge.open(pdf)
      text = TextExtractor.extract(doc, format: :text)
      assert text =~ "Café €12"
    end
  end

  describe "Analyzer, PaperForge.audit/2, and PaperForge.open/2" do
    @tag :tmp_dir
    test "opens from binary, tagged binary, and file path, and runs full audit/search/links", %{
      tmp_dir: tmp_dir
    } do
      pdf =
        PaperForge.new(compress: false)
        |> PaperForge.add_page(fn page ->
          page
          |> Page.text("Quarterly Report 2026", x: 72, y: 740, size: 16)
          |> Page.text("Visit our portal for details.", x: 72, y: 700, size: 12)
        end)
        |> PaperForge.to_binary()

      assert {:ok, with_link_doc} =
               Editor.add_annotation(pdf, 1, :link,
                 rect: [72, 695, 220, 715],
                 uri: "https://paperforge.example.com"
               )

      with_link = PaperForge.to_binary(with_link_doc)

      path = Path.join(tmp_dir, "report.pdf")
      File.write!(path, with_link)

      assert {:ok, doc_bin} = PaperForge.open(with_link)
      assert {:ok, doc_tagged} = PaperForge.open({:binary, with_link})
      assert {:ok, doc_file} = PaperForge.open(path)
      assert Inspection.page_count(doc_bin) == 1
      assert Inspection.page_count(doc_tagged) == 1
      assert Inspection.page_count(doc_file) == 1
      assert %PaperForge.Document{} = PaperForge.open!(path)
      assert {:error, :enoent} = PaperForge.open("not a pdf")
      assert {:error, :invalid_pdf_header} = PaperForge.open({:binary, "not a pdf"})

      assert {:ok, report} = PaperForge.audit(with_link)
      assert report.page_count == 1
      assert is_binary(report.pdf_version)
      assert is_list(report.pages) and length(report.pages) == 1
      assert is_map(report.security)
      assert is_map(report.structure)
      assert report == Analyzer.analyze!(doc_bin)

      # Search text (case-insensitive, case-sensitive, and regex)
      assert {:ok, ci_hits} = Analyzer.search_text(with_link, "quarterly report")
      assert length(ci_hits) == 1

      assert {:ok, cs_miss} =
               Analyzer.search_text(with_link, "quarterly report", case_sensitive: true)

      assert cs_miss == []

      assert {:ok, regex_hits} = Analyzer.search_text(with_link, ~r/Report \d{4}/)
      assert length(regex_hits) == 1

      # Extract links
      assert {:ok, links} = Analyzer.extract_links(with_link)
      assert Enum.any?(links, &(&1.uri == "https://paperforge.example.com"))
    end
  end

  describe "Import.HTMLParser entities, comments, CDATA, nesting, and malformed input" do
    test "parses void elements, attributes, entities, comments, CDATA, DOCTYPE, and PIs" do
      html = """
      <!DOCTYPE html>
      <?xml version="1.0"?>
      <!-- leading comment -->
      <div id="main" class="card primary" data-flag single='ok' bare=123>
        <p>5 &lt; 10 &amp; &euro;99 &#65; &#x42; &mdash; &unknown;</p>
        <br><hr/><img src="a.png" alt="pic">
        <![CDATA[<not-a-tag> & raw]]>
      </div>
      """

      assert {:ok, nodes} = HTMLParser.parse(html)
      div_node = Enum.find(nodes, &(&1.tag == "div"))
      assert div_node != nil
      assert div_node.attrs["id"] == "main"
      assert div_node.attrs["class"] == "card primary"
      assert div_node.attrs["single"] == "ok"
      assert div_node.attrs["bare"] == "123"
      assert Map.has_key?(div_node.attrs, "data-flag")

      p_node = Enum.find(div_node.children, &(&1.tag == "p"))
      p_text = Enum.map_join(p_node.children, "", &(&1.text || ""))
      assert p_text =~ "5 < 10 & €99 A B —"

      assert Enum.any?(div_node.children, &(&1.tag == "br"))
      assert Enum.any?(div_node.children, &(&1.tag == "hr"))
      assert Enum.any?(div_node.children, &(&1.tag == "img"))
      assert Enum.any?(div_node.children, &(&1.text == "<not-a-tag> & raw"))
    end

    test "rejects malformed tags, unclosed elements, mismatched closers, and unclosed comments" do
      malformed_samples = [
        "<div>unclosed",
        "<div><span>mismatched</div></span>",
        "<!-- unclosed comment",
        "<![CDATA[ unclosed cdata",
        "<!DOCTYPE unclosed",
        "<?xml unclosed",
        "</stray>",
        "<123>invalid tag</123>"
      ]

      for sample <- malformed_samples do
        assert {:error, :invalid_html} = HTMLParser.parse(sample)
      end
    end

    test "handles deeply nested trees accurately" do
      depth = 60
      html = String.duplicate("<div>", depth) <> "leaf" <> String.duplicate("</div>", depth)
      assert {:ok, [root]} = HTMLParser.parse(html)

      leaf =
        Enum.reduce(1..depth, root, fn _, node ->
          assert node.tag == "div"
          hd(node.children)
        end)

      assert leaf.tag == "#text"
      assert leaf.text == "leaf"
    end

    property "round-trips arbitrary alphanumeric text inside balanced HTML elements" do
      check all(
              tag <- member_of(["div", "p", "span", "section", "article"]),
              text <- string(:alphanumeric, min_length: 1, max_length: 64),
              max_runs: 50
            ) do
        assert {:ok, [node]} = HTMLParser.parse("<#{tag}>#{text}</#{tag}>")
        assert node.tag == tag
        assert [%{tag: "#text", text: ^text}] = node.children
      end
    end
  end

  # --- Helpers ---

  defp assemble_simple_pdf(objects, comment) do
    header = "%PDF-1.7\n" <> comment

    {chunks, offsets, pos} =
      Enum.reduce(objects, {[], [], byte_size(header)}, fn {id, body}, {c, offs, p} ->
        chunk = "#{id} 0 obj\n#{body}\nendobj\n"
        {[chunk | c], [p | offs], p + byte_size(chunk)}
      end)

    xref =
      offsets
      |> Enum.reverse()
      |> Enum.map_join("", fn off ->
        :io_lib.format(~c"~10..0B 00000 n \n", [off]) |> IO.iodata_to_binary()
      end)

    header <>
      (chunks |> Enum.reverse() |> IO.iodata_to_binary()) <>
      "xref\n0 #{length(objects) + 1}\n0000000000 65535 f \n" <>
      xref <>
      "trailer\n<< /Size #{length(objects) + 1} /Root 1 0 R >>\nstartxref\n#{pos}\n%%EOF\n"
  end

  defp encode_run_length(<<>>), do: <<128>>

  defp encode_run_length(bin) do
    chunks =
      for <<chunk::binary-size(128) <- bin>>, do: <<127, chunk::binary>>

    rem_len = rem(byte_size(bin), 128)

    tail =
      if rem_len > 0 do
        part = binary_part(bin, byte_size(bin) - rem_len, rem_len)
        <<rem_len - 1, part::binary>>
      else
        <<>>
      end

    IO.iodata_to_binary([chunks, tail, <<128>>])
  end

  defp build_xref_and_objstm_pdf do
    # Object 1 (Catalog) and Object 2 (Pages) live inside ObjStm (object 4).
    # Object 3 (Page) is a regular indirect object.
    obj1_str = "<< /Type /Catalog /Pages 2 0 R >>"
    obj2_str = "<< /Type /Pages /Kids [3 0 R] /Count 1 >>"
    header_part = "1 0 2 #{byte_size(obj1_str) + 1} "
    first = byte_size(header_part)
    objstm_plain = header_part <> obj1_str <> " " <> obj2_str
    objstm_comp = :zlib.compress(objstm_plain)

    pdf_header = "%PDF-1.5\n"
    off3 = byte_size(pdf_header)
    obj3 = "3 0 obj\n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] >>\nendobj\n"
    off4 = off3 + byte_size(obj3)

    obj4 =
      "4 0 obj\n<< /Type /ObjStm /N 2 /First #{first} /Filter /FlateDecode " <>
        "/Length #{byte_size(objstm_comp)} >>\nstream\n" <> objstm_comp <> "\nendstream\nendobj\n"

    off5 = off4 + byte_size(obj4)

    # XRef stream (object 5) with /W [1 2 1] for objects 0..5
    xref_entries =
      <<
        0,
        0::16-big,
        255,
        2,
        4::16-big,
        0,
        2,
        4::16-big,
        1,
        1,
        off3::16-big,
        0,
        1,
        off4::16-big,
        0,
        1,
        off5::16-big,
        0
      >>

    xref_comp = :zlib.compress(xref_entries)

    obj5 =
      "5 0 obj\n<< /Type /XRef /Size 6 /Root 1 0 R /W [1 2 1] /Filter /FlateDecode " <>
        "/Length #{byte_size(xref_comp)} >>\nstream\n" <> xref_comp <> "\nendstream\nendobj\n"

    pdf_header <> obj3 <> obj4 <> obj5 <> "startxref\n#{off5}\n%%EOF\n"
  end

  defp build_tounicode_cmap_pdf do
    # Map 0001..0004 via beginbfrange to "Café" (0043, 0061, 0066, 00E9)
    # and 0005..0008 via beginbfchar to " €12" (0020, 20AC, 0031, 0032)
    cmap = """
    /CIDInit /ProcSet findresource begin
    12 dict begin
    begincmap
    1 begincodespacerange
    <0000> <FFFF>
    endcodespacerange
    1 beginbfrange
    <0001> <0004> [<0043> <0061> <0066> <00E9>]
    endbfrange
    4 beginbfchar
    <0005> <0020>
    <0006> <20AC>
    <0007> <0031>
    <0008> <0032>
    endbfchar
    endcmap
    end
    end
    """

    content = "BT /F1 12 Tf 72 720 Td <00010002000300040005000600070008> Tj ET\n"

    objects = [
      {1, "<< /Type /Catalog /Pages 2 0 R >>"},
      {2, "<< /Type /Pages /Kids [3 0 R] /Count 1 >>"},
      {3,
       "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] " <>
         "/Resources << /Font << /F1 5 0 R >> >> /Contents 4 0 R >>"},
      {4, "<< /Length #{byte_size(content)} >>\nstream\n#{content}\nendstream"},
      {5, "<< /Type /Font /Subtype /Type0 /BaseFont /CustomUnicode /ToUnicode 6 0 R >>"},
      {6, "<< /Length #{byte_size(cmap)} >>\nstream\n#{cmap}\nendstream"}
    ]

    header = "%PDF-1.7\n"

    {chunks, offsets, pos} =
      Enum.reduce(objects, {[], [], byte_size(header)}, fn {id, body}, {c, offs, p} ->
        chunk = "#{id} 0 obj\n#{body}\nendobj\n"
        {[chunk | c], [p | offs], p + byte_size(chunk)}
      end)

    xref =
      offsets
      |> Enum.reverse()
      |> Enum.map_join("", fn off ->
        :io_lib.format(~c"~10..0B 00000 n \n", [off]) |> IO.iodata_to_binary()
      end)

    header <>
      (chunks |> Enum.reverse() |> IO.iodata_to_binary()) <>
      "xref\n0 #{length(objects) + 1}\n0000000000 65535 f \n" <>
      xref <>
      "trailer\n<< /Size #{length(objects) + 1} /Root 1 0 R >>\nstartxref\n#{pos}\n%%EOF\n"
  end
end
