defmodule PaperForge.Release18FacadeTest do
  use ExUnit.Case, async: true

  alias PaperForge.{AcroForm, Flow, Page, Theme}
  alias PaperForge.PDF.Graph

  test "Flow component delegations and sparkline/3 build valid themed PDFs" do
    {:ok, theme} = PaperForge.theme(:editorial)
    assert theme == PaperForge.theme!("editorial")
    assert {:error, :unknown_theme} = PaperForge.theme(:nonexistent_theme)
    assert_raise ArgumentError, fn -> PaperForge.theme!(:nonexistent_theme) end

    flow =
      Flow.new()
      |> Flow.heading("v1.8.0 Executive Summary", Theme.heading_options(theme, 1))
      |> Flow.row([gap: 12], fn row ->
        row
        |> Flow.column([width: 220], fn col ->
          col
          |> Flow.kpi_card("Revenue", "$124K",
            trend: :up,
            delta: "+14%",
            subtitle: "Quarter over quarter",
            theme: theme
          )
        end)
        |> Flow.column([width: 220], fn col ->
          col
          |> Flow.box([padding: 8], fn inner ->
            inner
            |> Flow.badge("ON TRACK", variant: :success, theme: theme)
            |> Flow.paragraph("All milestones on schedule.", Theme.paragraph_options(theme))
          end)
        end)
      end)
      |> Flow.progress_bar(78, label: "Milestone Progress", theme: theme)
      |> Flow.divider(label: "Timeline", style: :dashed, theme: theme)
      |> Flow.callout("All deliverables verified through the PaperForge facade.",
        title: "Status",
        variant: :info,
        theme: theme
      )
      |> Flow.timeline(
        [
          %{date: "2026-01", title: "Alpha", description: "Initial release"},
          %{date: "2026-06", title: "GA", description: "Production rollout"}
        ],
        theme: theme
      )

    {doc, _report} =
      PaperForge.new(compress: false)
      |> PaperForge.layout(
        fn f -> %{f | blocks: flow.blocks} end,
        page_options: Theme.page_options(theme)
      )

    pdf = PaperForge.to_binary(doc)

    assert String.starts_with?(pdf, "%PDF-1.7")
    assert {:ok, matches} = PaperForge.search_text(pdf, "Executive Summary")
    assert matches != []

    sparkline_flow =
      Flow.new()
      |> Flow.sparkline([{"Jan", 10}, {"Feb", 18}, {"Mar", 14}], height: 24)

    [sparkline_block] = sparkline_flow.blocks
    assert sparkline_block.type == :chart
    assert sparkline_block.options[:chart_type] == :sparkline
  end

  test "Analyzer facade functions analyze/2, analyze!/2, extract_images/2, extract_links/2, search_text/3" do
    doc =
      PaperForge.new(compress: false)
      |> PaperForge.metadata(title: "Analyzer Facade Doc", author: "PaperForge")
      |> PaperForge.add_page([size: :letter, origin: :top_left], fn page ->
        page
        |> Page.text("Release 1.8.0 Audit Target", x: 72, y: 72, size: 14)
        |> Page.link("https://example.com/docs", x: 72, y: 100, width: 120, height: 14)
      end)

    pdf = PaperForge.to_binary(doc)

    assert {:ok, audit} = PaperForge.analyze(pdf, [])
    assert audit == PaperForge.analyze!(pdf, [])
    assert audit.page_count == 1
    assert hd(audit.pages).paper_size == :letter
    assert audit.security.external_links_count == 1

    assert {:ok, images} = PaperForge.extract_images(pdf)
    assert is_list(images)

    assert {:ok, links} = PaperForge.extract_links(pdf)
    assert Enum.any?(links, &(&1.uri == "https://example.com/docs"))

    assert {:ok, hits} = PaperForge.search_text(pdf, "Audit Target")
    assert length(hits) == 1
    assert hd(hits).page == 1
  end

  test "Editor facade functions operate end-to-end across geometry, stamps, forms, annotations, security, composition, and outlines" do
    base =
      PaperForge.new(compress: false)
      |> PaperForge.metadata(title: "Editable", author: "QA")
      |> PaperForge.add_page(&Page.text(&1, "Page One", x: 72, y: 700, size: 12))
      |> PaperForge.add_page(&Page.text(&1, "Page Two", x: 72, y: 700, size: 12))

    assert {:ok, cropped} = PaperForge.crop_pages(base, [1], [10, 10, 500, 750])
    {:ok, [p1, _p2]} = Graph.pages(cropped)
    assert p1.dictionary["CropBox"] == [10, 10, 500, 750]

    assert {:ok, resized} = PaperForge.resize_pages(cropped, :all, :a4, fit: :contain)
    assert {:ok, stamped} = PaperForge.stamp_pages(resized, "CONFIDENTIAL", pages: :all)
    assert {:ok, numbered} = PaperForge.add_page_numbers(stamped)

    assert {:ok, bates} =
             PaperForge.add_bates_numbers(numbered, "PF-", bates_start: 100, bates_digits: 4)

    assert {:ok, hits} = PaperForge.search_text(PaperForge.to_binary(bates), "PF-0100")
    assert length(hits) == 1

    assert {:ok, annotated} =
             PaperForge.add_annotation(bates, 1, :text,
               rect: [72, 650, 92, 670],
               contents: "Review note"
             )

    assert {:ok, cleaned_annots} = PaperForge.remove_annotations(annotated, pages: :all)
    assert {:ok, scrubbed} = PaperForge.scrub_metadata(cleaned_annots)
    assert {:ok, sanitized} = PaperForge.sanitize(scrubbed)

    extra =
      PaperForge.new(compress: false)
      |> PaperForge.add_page(&Page.text(&1, "Inserted Page", x: 72, y: 700, size: 12))

    assert {:ok, inserted} = PaperForge.insert_pages(sanitized, extra, 2)
    assert {:ok, [_, _, _]} = Graph.pages(inserted)

    assert {:ok, replaced} = PaperForge.replace_pages(inserted, extra, [2])
    assert {:ok, [_, _, _]} = Graph.pages(replaced)

    assert {:ok, outlined} =
             PaperForge.set_outlines(replaced, [
               %{title: "Cover", page: 1},
               %{title: "Appendix", page: 3}
             ])

    assert [%{title: "Cover"}, %{title: "Appendix"}] =
             PaperForge.outlines(outlined)

    form_doc =
      PaperForge.new(compress: false)
      |> PaperForge.add_page(&Page.text(&1, "Form", x: 50, y: 750, size: 12))
      |> AcroForm.add_field(1, :text, "signer", rect: [50, 680, 220, 705])

    assert {:ok, filled} = PaperForge.fill_form(form_doc, %{"signer" => "Ada Lovelace"})
    assert {:ok, flattened} = PaperForge.flatten_forms(filled)
    catalog = Graph.resolve!(flattened, flattened.root_reference)
    assert is_nil(catalog["AcroForm"])
  end
end
