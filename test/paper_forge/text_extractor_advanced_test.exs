defmodule PaperForge.TextExtractorAdvancedTest do
  use ExUnit.Case, async: true

  alias PaperForge.{Flow, Page}
  alias PaperForge.PDF.{Parser, TextExtractor}

  describe "XY-Cut multi-column reading order" do
    test "orders 2-column academic page with full-width title and footer" do
      # Deliberately interleave left and right column lines in the PDF stream
      # so naive stream or row-major layout order would scramble columns.
      pdf =
        PaperForge.new(compress: false)
        |> PaperForge.add_page([size: :a4, origin: :top_left, margins: 48], fn page ->
          page
          |> Page.text("Full-Width Research Paper Title Spanning Across Both Columns",
            x: 48,
            y: 60,
            font: :helvetica_bold,
            size: 16
          )
          |> Page.text("Left col line 1", x: 48, y: 120, size: 11)
          |> Page.text("Right col line 1", x: 320, y: 120, size: 11)
          |> Page.text("Left col line 2", x: 48, y: 140, size: 11)
          |> Page.text("Right col line 2", x: 320, y: 140, size: 11)
          |> Page.text("Left col line 3", x: 48, y: 160, size: 11)
          |> Page.text("Right col line 3", x: 320, y: 160, size: 11)
          |> Page.text("Page 1 Footer Spanning Across Both Columns At Bottom",
            x: 48,
            y: 760,
            size: 9
          )
        end)
        |> PaperForge.to_binary()

      assert {:ok, doc} = Parser.parse(pdf)

      text = TextExtractor.extract(doc, format: :text, reading_order: :auto)

      title_pos = find_pos(text, "Full-Width Research Paper Title")
      l1 = find_pos(text, "Left col line 1")
      l2 = find_pos(text, "Left col line 2")
      l3 = find_pos(text, "Left col line 3")
      r1 = find_pos(text, "Right col line 1")
      r2 = find_pos(text, "Right col line 2")
      r3 = find_pos(text, "Right col line 3")
      footer_pos = find_pos(text, "Page 1 Footer")

      assert title_pos < l1
      assert l1 < l2 and l2 < l3
      assert l3 < r1
      assert r1 < r2 and r2 < r3
      assert r3 < footer_pos
    end

    test "orders 3-column newsletter layout left-to-right per column" do
      pdf =
        PaperForge.new(compress: false)
        |> PaperForge.add_page([size: :a4, origin: :top_left, margins: 36], fn page ->
          page
          |> Page.text("ColA-1", x: 36, y: 100, size: 10)
          |> Page.text("ColB-1", x: 220, y: 100, size: 10)
          |> Page.text("ColC-1", x: 404, y: 100, size: 10)
          |> Page.text("ColA-2", x: 36, y: 120, size: 10)
          |> Page.text("ColB-2", x: 220, y: 120, size: 10)
          |> Page.text("ColC-2", x: 404, y: 120, size: 10)
        end)
        |> PaperForge.to_binary()

      assert {:ok, doc} = Parser.parse(pdf)
      text = TextExtractor.extract(doc, format: :text, reading_order: :columns)

      positions =
        Enum.map(
          ["ColA-1", "ColA-2", "ColB-1", "ColB-2", "ColC-1", "ColC-2"],
          &find_pos(text, &1)
        )

      assert positions == Enum.sort(positions)
    end
  end

  describe "Type3 font decoding" do
    test "decodes Type3 /Encoding /Differences, AGL names, uniXXXX, and /FontMatrix widths" do
      # Minimal valid PDF with a /Subtype /Type3 font using /Encoding /Differences
      # mapping char codes 1..6 -> [A, fi, Euro, uni00E9, space, nine]
      content = "BT\n/F3 12 Tf\n1 0 0 1 72 720 Tm\n<010203040506> Tj\nET\n"

      pdf =
        build_raw_pdf([
          {1, "<< /Type /Catalog /Pages 2 0 R >>"},
          {2, "<< /Type /Pages /Kids [3 0 R] /Count 1 >>"},
          {3,
           "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Resources << /Font << /F3 5 0 R >> >> /Contents 4 0 R >>"},
          {4, "<< /Length #{byte_size(content)} >>\nstream\n#{content}endstream"},
          {5,
           "<< /Type /Font /Subtype /Type3 /FontBBox [0 0 1000 1000] /FontMatrix [0.001 0 0 0.001 0 0] /CharProcs 6 0 R /Encoding 7 0 R /FirstChar 1 /LastChar 6 /Widths [600 500 550 500 250 500] >>"},
          {6, "<< /A 8 0 R /fi 8 0 R /Euro 8 0 R /uni00E9 8 0 R /space 8 0 R /nine 8 0 R >>"},
          {7, "<< /Type /Encoding /Differences [1 /A /fi /Euro /uni00E9 /space /nine] >>"},
          {8, "<< /Length 9 >>\nstream\n500 0 d0\nendstream"}
        ])

      assert {:ok, doc} = Parser.parse(pdf)
      [page] = TextExtractor.extract(doc, layout: true)

      assert page.text == "Afi€é 9"
      assert [span] = page.spans
      assert span.text == "Afi€é 9"
      # Total width = (600 + 500 + 550 + 500 + 250 + 500) * 0.001 * 12 = 34.8pt
      assert_in_delta span.width, 34.8, 0.01
    end
  end

  describe "structured Markdown extraction" do
    test "extract_markdown/2 infers headings, paragraphs, and GFM tables" do
      pdf =
        PaperForge.new(compress: true)
        |> PaperForge.flow(fn flow ->
          flow
          |> Flow.heading("Quarterly Revenue Report", size: 20)
          |> Flow.paragraph("Executive summary of Q4 financial performance across regions.",
            size: 11
          )
          |> Flow.table(
            ["Region", "Revenue", "Growth"],
            [
              ["North", "$1.2M", "+14%"],
              ["South", "$0.9M", "+9%"]
            ],
            font_size: 10
          )
        end)
        |> PaperForge.to_binary()

      assert {:ok, md} = TextExtractor.extract_markdown(pdf)
      assert md =~ "# Quarterly Revenue Report"
      assert md =~ "Executive summary of Q4 financial performance"
      assert md =~ "| Region | Revenue | Growth |"
      assert md =~ "| North | $1.2M | +14% |"
    end
  end

  defp find_pos(text, needle) do
    case :binary.match(text, needle) do
      {pos, _len} -> pos
      :nomatch -> flunk("Expected #{inspect(needle)} in #{inspect(text)}")
    end
  end

  defp build_raw_pdf(objects) do
    header = "%PDF-1.7\n"

    {body_parts, offsets, _cursor} =
      Enum.reduce(objects, {[], [], byte_size(header)}, fn {id, body}, {parts, offs, pos} ->
        entry = "#{id} 0 obj\n#{body}\nendobj\n"
        {[entry | parts], [{id, pos} | offs], pos + byte_size(entry)}
      end)

    body = body_parts |> Enum.reverse() |> IO.iodata_to_binary()
    xref_pos = byte_size(header) + byte_size(body)
    count = length(objects) + 1

    xref_entries =
      offsets
      |> Enum.reverse()
      |> Enum.map_join("", fn {_id, off} ->
        :io_lib.format("~10..0B 00000 n \n", [off]) |> IO.iodata_to_binary()
      end)

    xref = "xref\n0 #{count}\n0000000000 65535 f \n" <> xref_entries
    trailer = "trailer\n<< /Size #{count} /Root 1 0 R >>\nstartxref\n#{xref_pos}\n%%EOF\n"
    header <> body <> xref <> trailer
  end
end
