defmodule PaperForge.Release18AutoPdfUaTest do
  use ExUnit.Case, async: true

  alias PaperForge.Compliance
  alias PaperForge.Document
  alias PaperForge.Flow
  alias PaperForge.PDF.Parser

  describe "automatic PDF/UA-1 tagging from Flow (auto_tag: true)" do
    test "tags multi-block Flow document with H1, H2, P, L/LI, Table/TR/TH/TD, Figure/Alt, and visual children" do
      {doc, _report} =
        PaperForge.new(compress: false)
        |> PaperForge.layout(
          fn flow ->
            box_children =
              Flow.new()
              |> Flow.heading("Box Summary", level: 3)
              |> Flow.paragraph("Nested box content inside a visual container.")

            flow
            |> Flow.heading("Annual Accessibility Report", level: 1)
            |> Flow.heading("Key Highlights", level: 2)
            |> Flow.paragraph("This report demonstrates automatic PDF/UA-1 tagging.")
            |> Flow.rich_text([
              {"Important: ", [weight: :bold]},
              {"rich text runs are tagged as paragraphs.", []}
            ])
            |> Flow.list(["First accessible item", "Second accessible item"])
            |> Flow.table(
              ["Metric", "Value"],
              [["Coverage", "100%"], ["Status", "Compliant"]]
            )
            |> Flow.chart(
              [{"Q1", 12}, {"Q2", 18}, {"Q3", 24}],
              title: "Quarterly Accessibility Score",
              height: 120
            )
            |> Flow.visual(:box, box_children, padding: 10)
          end,
          auto_tag: true,
          lang: "en-US",
          title: "Accessible Report"
        )

      assert {:ok, validation_report} = Compliance.validate(doc, profile: :pdf_ua_1)
      assert validation_report.valid? == true
      assert validation_report.profiles == [:pdf_ua_1]
      assert validation_report.tagged == true
      assert validation_report.language == "en-US"

      pdf = PaperForge.to_binary(doc)

      assert pdf =~ "/StructTreeRoot"
      assert pdf =~ "/MarkInfo <<"
      assert pdf =~ "/Marked true"
      assert pdf =~ "/Lang (en-US)"
      assert pdf =~ "/DisplayDocTitle true"
      assert pdf =~ "<pdfuaid:part>1</pdfuaid:part>"

      assert pdf =~ "/S /Document"
      assert pdf =~ "/S /H1"
      assert pdf =~ "/S /H2"
      assert pdf =~ "/S /H3"
      assert pdf =~ "/S /P"
      assert pdf =~ "/S /L"
      assert pdf =~ "/S /LI"
      assert pdf =~ "/S /Table"
      assert pdf =~ "/S /TR"
      assert pdf =~ "/S /TH"
      assert pdf =~ "/Scope /Column"
      assert pdf =~ "/S /TD"
      assert pdf =~ "/S /Figure"
      assert pdf =~ "/Alt (Quarterly Accessibility Score)"
      refute pdf =~ "/RoleMap"

      assert {:ok, %Document{} = parsed} = Parser.parse(pdf)
      catalog = Document.fetch_object!(parsed, parsed.root_reference).value
      assert catalog["Lang"] == "en-US"
      assert catalog["MarkInfo"] == %{"Marked" => true}
      assert catalog["ViewerPreferences"] == %{"DisplayDocTitle" => true}
      assert catalog["StructTreeRoot"] != nil
    end

    test "links /Pg references accurately across multi-page Flow documents" do
      {doc, layout_report} =
        PaperForge.new(compress: false)
        |> PaperForge.layout(
          fn flow ->
            flow
            |> Flow.heading("Page One Heading", level: 1)
            |> Flow.paragraph("Content on page one.")
            |> Flow.page_break()
            |> Flow.heading("Page Two Heading", level: 2)
            |> Flow.paragraph("Content on page two.")
          end,
          auto_tag: true,
          lang: "en-US",
          title: "Multi-Page Accessible Doc"
        )

      assert layout_report.pages == 2
      assert {:ok, report} = Compliance.validate(doc, profile: :pdf_ua_1)
      assert report.valid? == true
      assert report.pages == 2

      [page1_ref, page2_ref] =
        Document.fetch_object!(doc, doc.pages_reference).value["Kids"]

      struct_elems =
        doc.objects
        |> Map.values()
        |> Enum.map(& &1.value)
        |> Enum.filter(
          &(is_map(&1) and not is_struct(&1) and &1["Type"] == {:name, "StructElem"})
        )

      assert Enum.any?(struct_elems, &(&1["S"] == {:name, "H1"} and &1["Pg"] == page1_ref))
      assert Enum.any?(struct_elems, &(&1["S"] == {:name, "H2"} and &1["Pg"] == page2_ref))
    end

    test "does nothing when auto_tag is false or omitted and preserves deterministic output" do
      flow_fun = fn flow ->
        flow
        |> Flow.heading("Standard Document", level: 1)
        |> Flow.paragraph("Untagged fast path.")
        |> Flow.list(["Item A", "Item B"])
      end

      {doc_omitted, _} = PaperForge.new(compress: false) |> PaperForge.layout(flow_fun)

      {doc_false, _} =
        PaperForge.new(compress: false) |> PaperForge.layout(flow_fun, auto_tag: false)

      pdf_omitted = PaperForge.to_binary(doc_omitted)
      pdf_false = PaperForge.to_binary(doc_false)

      assert pdf_omitted == pdf_false
      refute pdf_omitted =~ "/StructTreeRoot"
      refute pdf_omitted =~ "/MarkInfo"
    end

    test "produces byte-for-byte deterministic output when auto_tag: true" do
      build = fn ->
        {doc, _} =
          PaperForge.new(compress: false)
          |> PaperForge.layout(
            fn flow ->
              flow
              |> Flow.heading("Deterministic Tagged Report", level: 1)
              |> Flow.paragraph("Repeatable bytes.")
              |> Flow.chart([{"A", 5}, {"B", 10}], alt: "Comparison chart", height: 100)
            end,
            auto_tag: true,
            lang: "en-US",
            title: "Deterministic Tagged Report"
          )

        PaperForge.to_binary(doc)
      end

      assert build.() == build.()
    end

    test "Compliance.tag_from_layout/3 defaults /Lang to en-US and provides figure /Alt fallbacks" do
      {doc, layout_report} =
        PaperForge.new(compress: false)
        |> PaperForge.layout(fn flow ->
          flow
          |> Flow.heading("H4 Heading", level: 4)
          |> Flow.qr_code("https://paperforge.dev", size: 80)
          |> Flow.barcode("1234567890", height: 50)
        end)

      tagged = Compliance.tag_from_layout(doc, layout_report.placements, title: "Fallback Test")

      assert {:ok, report} = Compliance.validate(tagged, profile: :pdf_ua_1)
      assert report.valid? == true
      assert report.language == "en-US"

      pdf = PaperForge.to_binary(tagged)
      assert pdf =~ "/S /H4"
      assert pdf =~ "/Alt (QR code)"
      assert pdf =~ "/Alt (Barcode)"
    end
  end
end
