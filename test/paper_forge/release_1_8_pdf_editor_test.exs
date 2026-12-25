defmodule PaperForge.Release18PdfEditorTest do
  use ExUnit.Case, async: true

  alias PaperForge.{AcroForm, Color, Document, Interoperability, Page, Reference, Stream}
  alias PaperForge.PDF.{Editor, Graph, Inspection, Transformation}

  defp extract_all_text(doc) do
    doc |> Inspection.extract_text() |> Enum.map_join("\n", & &1.text)
  end

  defp sample_doc(page_count) do
    Enum.reduce(1..page_count, PaperForge.new(compress: false), fn n, doc ->
      PaperForge.add_page(doc, fn page ->
        page
        |> Page.text("Page #{n} Body", x: 72, y: 700, size: 12)
      end)
    end)
    |> PaperForge.metadata(title: "Sample Doc", author: "Tester", subject: "v1.8.0")
  end

  defp form_doc do
    PaperForge.new(compress: false)
    |> PaperForge.add_page(&Page.text(&1, "Form Header", x: 50, y: 750, size: 14))
    |> AcroForm.add_field(1, :text, "full_name", rect: [50, 680, 250, 705])
    |> AcroForm.add_field(1, :checkbox, "agree", rect: [50, 640, 66, 656])
    |> AcroForm.add_radio_group("plan", [
      [page: 1, value: "basic", rect: [50, 600, 64, 614]],
      [page: 1, value: "pro", rect: [100, 600, 114, 614]]
    ])
  end

  test "crop_pages sets CropBox, TrimBox, and BleedBox and validates rects" do
    doc = sample_doc(2)

    {:ok, cropped} =
      Editor.crop_pages(doc, [2], [10, 20, 500, 700],
        trim_box: true,
        bleed_box: [5, 15, 505, 705]
      )

    {:ok, [p1, p2]} = Graph.pages(cropped)
    assert is_nil(p1.dictionary["CropBox"])
    assert p2.dictionary["CropBox"] == [10, 20, 500, 700]
    assert p2.dictionary["TrimBox"] == [10, 20, 500, 700]
    assert p2.dictionary["BleedBox"] == [5, 15, 505, 705]

    assert {:error, {:invalid_rect, _}} = Editor.crop_pages(doc, :all, [100, 100, 50, 200])
    assert {:ok, _} = cropped |> PaperForge.to_binary() |> Interoperability.parse_pdf()
  end

  test "resize_pages updates MediaBox/CropBox and wraps content with cm transform" do
    doc = sample_doc(2)
    {:ok, cropped} = Editor.crop_pages(doc, :all, [0, 0, 612, 792])

    {:ok, resized} = Editor.resize_pages(cropped, [1], :letter, fit: :contain)
    {:ok, [p1, p2]} = Graph.pages(resized)
    assert p1.dictionary["MediaBox"] == [0, 0, 612, 792]
    assert p1.dictionary["CropBox"] == [0, 0, 612, 792]
    assert p2.dictionary["MediaBox"] == [0, 0, 595.28, 841.89]

    {:ok, stretched} = Editor.resize_pages(doc, :all, {400, 400}, fit: :stretch)
    {:ok, [sp1, _]} = Graph.pages(stretched)
    assert sp1.dictionary["MediaBox"] == [0, 0, 400, 400]

    {:ok, centered} = Editor.resize_pages(doc, :all, :legal, fit: :center)
    {:ok, [cp1, _]} = Graph.pages(centered)
    assert cp1.dictionary["MediaBox"] == [0, 0, 612, 1008]
    assert {:ok, _} = resized |> PaperForge.to_binary() |> Interoperability.parse_pdf()
  end

  test "stamp_pages, add_page_numbers, and add_bates_numbers stamp templates onto pages" do
    pdf_bin = sample_doc(3) |> PaperForge.to_binary()

    {:ok, numbered} = Editor.add_page_numbers(pdf_bin, size: 10, color: Color.rgb(0.1, 0.1, 0.1))
    text = extract_all_text(numbered)
    assert text =~ "1 / 3"
    assert text =~ "2 / 3"
    assert text =~ "3 / 3"

    {:ok, bates} =
      Editor.add_bates_numbers(numbered, "EXH-", bates_start: 10, bates_digits: 4, pages: [2, 3])

    bates_text = extract_all_text(bates)
    assert bates_text =~ "EXH-0010"
    assert bates_text =~ "EXH-0011"

    {:ok, angled} =
      Editor.stamp_pages(bates, "DRAFT",
        position: :center,
        angle: 30,
        opacity: 0.4,
        layer: :background
      )

    assert extract_all_text(angled) =~ "DRAFT"
    assert {:ok, _} = angled |> PaperForge.to_binary() |> Interoperability.parse_pdf()
  end

  test "fill_form populates values, sets NeedAppearances false, and regenerates AP streams" do
    doc = form_doc()

    {:ok, filled} =
      Editor.fill_form(doc, %{"full_name" => "Ada Lovelace", "agree" => true, "plan" => "pro"})

    assert AcroForm.export_data(filled) == %{
             "full_name" => "Ada Lovelace",
             "agree" => "Yes",
             "plan" => "pro"
           }

    catalog = Graph.resolve!(filled, filled.root_reference)
    acro_form = Graph.resolve!(filled, catalog["AcroForm"])
    assert acro_form["NeedAppearances"] == false

    fields = Inspection.forms(filled)
    name_field = Enum.find(fields, &(&1.name == "full_name"))
    assert %Reference{} = get_in(name_field.dictionary, ["AP", "N"])

    assert {:ok, reparsed} = filled |> PaperForge.to_binary() |> Interoperability.parse_pdf()
    assert AcroForm.export_data(reparsed)["full_name"] == "Ada Lovelace"
  end

  test "flatten_forms renders fields into page content and removes widgets and AcroForm" do
    {:ok, filled} =
      form_doc()
      |> Editor.fill_form(%{"full_name" => "Grace Hopper", "agree" => true, "plan" => "basic"})

    {:ok, with_note} =
      Editor.add_annotation(filled, 1, :text, rect: [300, 700, 320, 720], contents: "Keep me")

    {:ok, flattened} = Editor.flatten_forms(with_note)
    catalog = Graph.resolve!(flattened, flattened.root_reference)
    assert is_nil(catalog["AcroForm"])

    annots = Inspection.annotations(flattened)
    assert length(annots) == 1
    assert hd(annots).dictionary["Subtype"] == {:name, "Text"}

    # Fallback rendering when a field has /V without /AP
    raw_doc =
      PaperForge.new(compress: false)
      |> PaperForge.add_page(&Page.text(&1, "Plain", x: 50, y: 750))

    {raw_doc, field_ref} =
      Document.add_object(raw_doc, %{
        "Type" => {:name, "Annot"},
        "Subtype" => {:name, "Widget"},
        "FT" => {:name, "Tx"},
        "T" => "raw_field",
        "V" => "Fallback Value",
        "Rect" => [50, 600, 200, 620]
      })

    {raw_doc, form_ref} = Document.add_object(raw_doc, %{"Fields" => [field_ref]})
    {:ok, [page]} = Graph.pages(raw_doc)

    raw_doc =
      raw_doc
      |> Document.update_object(raw_doc.root_reference, &Map.put(&1, "AcroForm", form_ref))
      |> Document.update_object(page.reference, &Map.put(&1, "Annots", [field_ref]))

    {:ok, flat_raw} = Editor.flatten_forms(raw_doc)
    assert extract_all_text(flat_raw) =~ "Fallback Value"
    assert Inspection.annotations(flat_raw) == []
  end

  test "add_annotation and remove_annotations manage text, highlight, link, and free_text" do
    doc = sample_doc(2)

    {:ok, doc} =
      Editor.add_annotation(doc, 1, :text,
        rect: [50, 650, 70, 670],
        contents: "Sticky note",
        author: "Alice"
      )

    {:ok, doc} =
      Editor.add_annotation(doc, 1, :highlight,
        rect: [72, 695, 200, 712],
        color: Color.rgb(1, 1, 0),
        contents: "Highlighted"
      )

    {:ok, doc} =
      Editor.add_annotation(doc, 1, :link, rect: [72, 600, 200, 620], uri: "https://example.com")

    {:ok, doc} =
      Editor.add_annotation(doc, 2, :link, rect: [72, 600, 200, 620], destination: 1)

    {:ok, doc} =
      Editor.add_annotation(doc, 2, :free_text,
        rect: [72, 500, 250, 530],
        contents: "Free text callout",
        size: 11
      )

    assert length(Inspection.annotations(doc)) == 5

    {:ok, filtered} = Editor.remove_annotations(doc, pages: [1], subtypes: ["Highlight", "Link"])
    remaining_p1 = Enum.filter(Inspection.annotations(filtered), &(&1.page == 1))
    assert length(remaining_p1) == 1
    assert hd(remaining_p1).dictionary["Subtype"] == {:name, "Text"}

    {:ok, cleared} = Editor.remove_annotations(filtered, pages: :all, subtypes: :all)
    assert Inspection.annotations(cleared) == []
  end

  test "scrub_metadata and sanitize strip metadata, JavaScript, OpenAction, and AA" do
    doc = sample_doc(1)
    {doc, xmp_ref} = Document.add_object(doc, Stream.new("<x:xmpmeta/>"))

    {doc, js_ref} =
      Document.add_object(doc, %{"S" => {:name, "JavaScript"}, "JS" => "app.alert(1)"})

    {:ok, [page]} = Graph.pages(doc)

    doc =
      doc
      |> Document.update_object(doc.root_reference, fn cat ->
        cat
        |> Map.put("Metadata", xmp_ref)
        |> Map.put("OpenAction", js_ref)
        |> Map.put("AA", %{"WC" => js_ref})
      end)
      |> Document.update_object(page.reference, &Map.put(&1, "AA", %{"O" => js_ref}))

    {:ok, scrubbed} = Editor.scrub_metadata(doc)
    assert is_nil(scrubbed.info_reference)
    assert is_nil(Graph.resolve!(scrubbed, scrubbed.root_reference)["Metadata"])

    {:ok, sanitized} = Editor.sanitize(doc, remove_annotations: true, remove_attachments: true)
    cat = Graph.resolve!(sanitized, sanitized.root_reference)
    assert is_nil(sanitized.info_reference)
    assert is_nil(cat["Metadata"])
    assert is_nil(cat["OpenAction"])
    assert is_nil(cat["AA"])
    {:ok, [san_page]} = Graph.pages(sanitized)
    assert is_nil(san_page.dictionary["AA"])

    {:ok, report} = PaperForge.analyze(sanitized)
    assert report.broken_references == []
    assert report.orphaned_objects == []
  end

  test "insert_pages and replace_pages preserve resources and object integrity" do
    target = sample_doc(2)

    insert_src =
      PaperForge.new(compress: false)
      |> PaperForge.add_page(&Page.text(&1, "Inserted Alpha", x: 72, y: 700))
      |> PaperForge.add_page(&Page.text(&1, "Inserted Beta", x: 72, y: 700))

    {:ok, inserted} = Editor.insert_pages(target, insert_src, 2, source_pages: [1])
    assert Inspection.page_count(inserted) == 3
    text = extract_all_text(inserted)
    assert text =~ "Page 1 Body"
    assert text =~ "Inserted Alpha"
    assert text =~ "Page 2 Body"

    {:ok, appended} = Editor.insert_pages(target, insert_src, :end)
    assert Inspection.page_count(appended) == 4

    {:ok, replaced} = Editor.replace_pages(target, insert_src, [2], source_pages: [2])
    assert Inspection.page_count(replaced) == 2
    rep_text = extract_all_text(replaced)
    assert rep_text =~ "Page 1 Body"
    assert rep_text =~ "Inserted Beta"
    refute rep_text =~ "Page 2 Body"

    assert {:ok, _} = replaced |> PaperForge.to_binary() |> Interoperability.parse_pdf()
  end

  test "set_outlines creates nested bookmark tree pointing to actual page refs" do
    doc = sample_doc(3)

    entries = [
      %{title: "Chapter 1", page: 1, children: [%{title: "Section 1.1", page: 2}]},
      %{title: "Chapter 2", page: 3}
    ]

    {:ok, outlined} = Editor.set_outlines(doc, entries)
    outlines = Inspection.outlines(outlined)
    assert length(outlines) == 2
    assert Enum.at(outlines, 0).title == "Chapter 1"
    assert hd(Enum.at(outlines, 0).children).title == "Section 1.1"
    assert Enum.at(outlines, 1).title == "Chapter 2"

    {:ok, cleared} = Editor.set_outlines(outlined, [])
    assert Inspection.outlines(cleared) == []
  end

  test "Transformation.add_watermark supports backward-compatible and new options deterministically" do
    doc = sample_doc(2)

    # Backward compatibility
    wm1 = Transformation.add_watermark(doc, "CONFIDENTIAL", size: 36, opacity: 0.2)
    wm2 = Transformation.add_watermark(doc, "CONFIDENTIAL", size: 36, opacity: 0.2)
    assert PaperForge.to_binary(wm1) == PaperForge.to_binary(wm2)

    # New options: angle, color, pages, position, layer
    wm_adv =
      Transformation.add_watermark(doc, "INTERNAL",
        size: 24,
        opacity: 0.35,
        angle: 45,
        color: Color.rgb(0.8, 0.1, 0.1),
        pages: [1],
        position: :tiled,
        layer: :background
      )

    {:ok, [p1, p2]} = Graph.pages(wm_adv)
    assert is_list(p1.dictionary["Contents"])
    assert length(p1.dictionary["Contents"]) == 2
    assert %Reference{} = p2.dictionary["Contents"]
    assert extract_all_text(wm_adv) =~ "INTERNAL"
    assert {:ok, _} = wm_adv |> PaperForge.to_binary() |> Interoperability.parse_pdf()
  end
end
