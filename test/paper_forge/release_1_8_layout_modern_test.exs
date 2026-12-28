defmodule PaperForge.Release18LayoutModernTest do
  use ExUnit.Case, async: true

  alias PaperForge.PDF.Inspection

  alias PaperForge.Color
  alias PaperForge.Document
  alias PaperForge.Flow
  alias PaperForge.Interoperability
  alias PaperForge.Page
  alias PaperForge.Theme

  describe "automatic PaperForge.Theme inheritance on Document" do
    test "Document.new(theme: ...) and Document.set_theme/2 resolve and validate themes" do
      corporate = Theme.get!(:corporate)

      doc1 = Document.new(theme: :corporate)
      assert doc1.theme == corporate

      doc2 = Document.new(theme: "editorial")
      assert doc2.theme == Theme.get!(:editorial)

      doc3 = Document.new() |> Document.set_theme(corporate)
      assert doc3.theme == corporate

      doc4 = Document.set_theme(doc3, nil)
      assert doc4.theme == nil

      assert_raise ArgumentError, fn ->
        Document.new(theme: :nonexistent_theme)
      end

      assert_raise ArgumentError, fn ->
        Document.new(theme: 123)
      end
    end

    test "applies theme defaults to heading, paragraph, table, chart, and page options" do
      theme = Theme.get!(:corporate)
      expected_heading = Theme.heading_options(theme, 1)
      expected_paragraph = Theme.paragraph_options(theme)
      expected_table = Theme.table_options(theme)
      expected_chart = Theme.chart_options(theme)

      doc = Document.new(theme: :corporate)

      {rendered_doc, report} =
        PaperForge.layout(doc, fn flow ->
          flow
          |> Flow.heading("Executive Summary", level: 1)
          |> Flow.paragraph("Themed body text.")
          |> Flow.table(["Item", "Value"], [["Alpha", "100"], ["Beta", "200"]])
          |> Flow.chart([{"Q1", 10}, {"Q2", 20}], width: 300, height: 120)
        end)

      [heading_p, para_p, table_p, chart_p] = report.placements

      assert Keyword.get(heading_p.block.options, :font) == Keyword.get(expected_heading, :font)
      assert Keyword.get(heading_p.block.options, :size) == Keyword.get(expected_heading, :size)
      assert Keyword.get(heading_p.block.options, :color) == Keyword.get(expected_heading, :color)

      assert Keyword.get(para_p.block.options, :font) == Keyword.get(expected_paragraph, :font)
      assert Keyword.get(para_p.block.options, :size) == Keyword.get(expected_paragraph, :size)

      assert Keyword.get(table_p.block.options, :header_fill_color) ==
               Keyword.get(expected_table, :header_fill_color)

      assert Keyword.get(chart_p.block.options, :colors) == Keyword.get(expected_chart, :colors)

      pdf = PaperForge.to_binary(rendered_doc)
      assert {:ok, parsed} = Interoperability.parse_pdf(pdf)
      assert [%{text: text}] = Inspection.extract_text(parsed)
      assert text =~ "Executive Summary"
      assert text =~ "Themed body text."
    end

    test "caller options override theme defaults" do
      doc = Document.new(theme: :corporate)

      {_doc, report} =
        PaperForge.layout(
          doc,
          fn flow ->
            flow
            |> Flow.heading("Custom Heading", level: 1, size: 28, color: Color.black())
            |> Flow.paragraph("Custom Para", size: 14)
          end,
          page_options: [size: :letter, margins: 36]
        )

      [heading_p, para_p] = report.placements
      assert Keyword.get(heading_p.block.options, :size) == 28
      assert Keyword.get(heading_p.block.options, :color) == Color.black()
      assert Keyword.get(para_p.block.options, :size) == 14

      [page] = report.rendered_pages
      assert page.margins.left == 36
    end
  end

  describe "breakable multi-page containers (breakable: true)" do
    test "splits a tall breakable :box across multiple pages cleanly" do
      doc = Document.new()

      {rendered_doc, report} =
        PaperForge.layout(
          doc,
          fn flow ->
            Flow.box(
              flow,
              [
                background_color: Color.rgb(0.95, 0.97, 0.99),
                border_color: Color.rgb(0.4, 0.5, 0.6),
                border_width: 1,
                padding: 14,
                gap: 8,
                breakable: true
              ],
              fn inner ->
                Enum.reduce(1..30, inner, fn i, acc ->
                  Flow.paragraph(acc, "Breakable box item #{i}: line of content for pagination.")
                end)
              end
            )
          end,
          page_options: [size: :a4, margins: 72]
        )

      assert report.pages >= 2
      visual_placements = Enum.filter(report.placements, &(&1.type == :visual))
      assert length(visual_placements) == report.pages

      pdf = PaperForge.to_binary(rendered_doc)
      assert {:ok, parsed} = Interoperability.parse_pdf(pdf)
      pages_text = Inspection.extract_text(parsed)
      assert length(pages_text) >= 2

      all_text = Enum.map_join(pages_text, "\n", & &1.text)
      assert all_text =~ "Breakable box item 1:"
      assert all_text =~ "Breakable box item 30:"
      assert hd(pages_text).text =~ "Breakable box item 1:"
      assert List.last(pages_text).text =~ "Breakable box item 30:"
    end

    test "places a small breakable :column on a single page without splitting" do
      doc = Document.new()

      {_doc, report} =
        PaperForge.layout(doc, fn flow ->
          Flow.column(flow, [padding: 10, gap: 6, breakable: true], fn inner ->
            inner
            |> Flow.paragraph("Short item A")
            |> Flow.paragraph("Short item B")
          end)
        end)

      assert report.pages == 1
      assert Enum.count(report.placements, &(&1.type == :visual)) == 1
    end
  end

  describe "conditional headers & footers and running heading" do
    test "supports %{first: nil, even: ..., odd: ..., last: ...} and running current_heading" do
      doc = Document.new()

      header_map = %{
        first: nil,
        even: fn page, ctx ->
          Page.text(page, "EVEN HDR p#{ctx.page_number} - #{ctx.current_heading}",
            x: ctx.content_left,
            y: 28,
            size: 9
          )
        end,
        odd: fn page, ctx ->
          Page.text(page, "ODD HDR p#{ctx.page_number} - #{ctx.current_heading}",
            x: ctx.content_left,
            y: 28,
            size: 9
          )
        end,
        last: fn page, ctx ->
          Page.text(page, "LAST HDR p#{ctx.page_number} - #{ctx.current_heading}",
            x: ctx.content_left,
            y: 28,
            size: 9
          )
        end
      }

      footer_kw = [
        default: fn page, ctx ->
          Page.text(page, "Footer #{ctx.page_number}/#{ctx.total_pages}",
            x: ctx.content_left,
            y: ctx.page_height - 28,
            size: 9
          )
        end,
        last: nil
      ]

      {rendered_doc, report} =
        PaperForge.layout(
          doc,
          fn flow ->
            flow
            |> Flow.heading("Chapter One", level: 1)
            |> Flow.paragraph("Page 1 body content.")
            |> Flow.page_break()
            |> Flow.paragraph("Page 2 body content without a new heading.")
            |> Flow.page_break()
            |> Flow.heading("Chapter Two", level: 1)
            |> Flow.paragraph("Page 3 body content.")
          end,
          header: header_map,
          footer: footer_kw
        )

      assert report.pages == 3

      pdf = PaperForge.to_binary(rendered_doc)
      assert {:ok, parsed} = Interoperability.parse_pdf(pdf)
      [p1, p2, p3] = Inspection.extract_text(parsed)

      refute p1.text =~ "HDR"
      assert p1.text =~ "Footer 1/3"

      assert p2.text =~ "EVEN HDR p2 - Chapter One"
      assert p2.text =~ "Footer 2/3"

      assert p3.text =~ "LAST HDR p3 - Chapter Two"
      refute p3.text =~ "Footer 3/3"
    end
  end

  describe "asymmetric full-height sidebar frame" do
    test "left sidebar on :all pages insets main flow and renders sidebar Flow content" do
      doc = Document.new()

      {rendered_doc, report} =
        PaperForge.layout(
          doc,
          fn flow ->
            Enum.reduce(1..55, flow, fn i, acc ->
              Flow.paragraph(acc, "Main body paragraph #{i} flowing beside the left sidebar.")
            end)
          end,
          page_options: [size: :a4, margins: 54],
          sidebar: [
            width: 170,
            side: :left,
            background: Color.rgb(0.92, 0.94, 0.97),
            padding: 18,
            gap: 18,
            pages: :all,
            content: fn sb ->
              sb
              |> Flow.heading("Sidebar Nav", level: 2, size: 13)
              |> Flow.paragraph("Item Alpha", size: 9)
              |> Flow.paragraph("Item Beta", size: 9)
            end
          ]
        )

      assert report.pages >= 2

      for placement <- report.placements do
        assert placement.x >= 188 - 0.001
      end

      pdf = PaperForge.to_binary(rendered_doc)
      assert {:ok, parsed} = Interoperability.parse_pdf(pdf)
      pages_text = Inspection.extract_text(parsed)
      assert Enum.all?(pages_text, &(&1.text =~ "Sidebar Nav"))
    end

    test "right sidebar with pages: :first only insets page 1 and leaves page 2 full-width" do
      doc = Document.new()

      {rendered_doc, report} =
        PaperForge.layout(
          doc,
          fn flow ->
            flow
            |> Flow.paragraph("Page 1 content next to right sidebar.")
            |> Flow.page_break()
            |> Flow.paragraph("Page 2 content at full width.")
          end,
          page_options: [size: :a4, margins: 54],
          sidebar: %{
            width: 160,
            side: :right,
            padding: 16,
            gap: 16,
            pages: :first,
            content: fn page, rect, _ctx ->
              Page.text(page, "Custom Sidebar",
                x: rect.x + rect.padding,
                y: rect.padding + 12,
                size: 10
              )
            end
          }
        )

      assert report.pages == 2
      [p1_placement, p2_placement] = report.placements
      assert p1_placement.width < p2_placement.width

      pdf = PaperForge.to_binary(rendered_doc)
      assert {:ok, parsed} = Interoperability.parse_pdf(pdf)
      [p1, p2] = Inspection.extract_text(parsed)
      assert p1.text =~ "Custom Sidebar"
      refute p2.text =~ "Custom Sidebar"
    end
  end
end
