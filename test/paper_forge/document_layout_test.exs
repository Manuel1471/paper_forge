defmodule PaperForge.DocumentLayoutTest do
  use ExUnit.Case, async: true

  alias PaperForge.PDF.Inspection

  alias PaperForge.Document
  alias PaperForge.FontRegistry
  alias PaperForge.Object
  alias PaperForge.Page

  @font_path "test/fixtures/fonts/SFNSMono.ttf"

  test "uses the document default font when text omits a font" do
    pdf =
      PaperForge.new()
      |> PaperForge.register_font(
        :sfmono,
        path: @font_path
      )
      |> PaperForge.default_font(:sfmono)
      |> PaperForge.add_page(fn page ->
        Page.text(
          page,
          "Informacion — Привет",
          x: 72,
          y: 720,
          size: 14
        )
      end)
      |> PaperForge.to_binary()

    assert pdf =~ "/Subtype /Type0"
    assert pdf =~ "/Encoding /Identity-H"
  end

  test "registers font families and resolves bold italic variants" do
    document =
      PaperForge.new()
      |> PaperForge.register_font_family(
        :sfmono,
        regular: [path: @font_path],
        bold_italic: [path: @font_path]
      )
      |> PaperForge.add_page(fn page ->
        Page.text(
          page,
          "Variant text",
          x: 72,
          y: 720,
          font: :sfmono,
          weight: :bold,
          style: :italic
        )
      end)

    assert {:ok, regular} =
             FontRegistry.fetch(
               document.font_registry,
               :sfmono_regular
             )

    assert {:ok, bold_italic} =
             FontRegistry.fetch(
               document.font_registry,
               :sfmono_bold_italic
             )

    assert regular.resource_name == "F1"
    assert bold_italic.resource_name == "F2"
  end

  test "adds link annotations to page dictionaries" do
    document =
      PaperForge.new()
      |> PaperForge.add_page(fn page ->
        page
        |> Page.text("PaperForge", x: 72, y: 720)
        |> Page.link(
          "https://github.com/Manuel1471/paper_forge",
          x: 72,
          y: 700,
          width: 180,
          height: 24
        )
      end)

    page_object =
      document.objects
      |> Map.values()
      |> Enum.find(fn
        %Object{value: %{"Type" => {:name, "Page"}}} -> true
        _object -> false
      end)

    assert [%PaperForge.Reference{} = annotation_reference] =
             page_object.value["Annots"]

    annotation =
      Document.fetch_object!(
        document,
        annotation_reference
      ).value

    assert annotation["Subtype"] == {:name, "Link"}
    assert annotation["A"]["S"] == {:name, "URI"}
  end

  test "adds named destinations, internal links, and outline bookmarks" do
    document =
      PaperForge.new()
      |> PaperForge.add_page(fn page ->
        page
        |> Page.destination(:intro, y: 720)
        |> Page.bookmark("Introduction", y: 720)
        |> Page.text("Intro", x: 72, y: 720)
      end)
      |> PaperForge.add_page(fn page ->
        page
        |> Page.text("Back to intro", x: 72, y: 720)
        |> Page.link_to(:intro, x: 72, y: 700, width: 120, height: 24)
      end)

    catalog =
      document
      |> Document.fetch_object!(document.root_reference)
      |> Map.fetch!(:value)

    assert catalog["Names"]["Dests"]["Names"] |> Enum.member?("intro")
    assert %PaperForge.Reference{} = catalog["Outlines"]

    annotation =
      document.objects
      |> Map.values()
      |> Enum.find_value(fn
        %Object{value: %{"Subtype" => {:name, "Link"}, "Dest" => "intro"} = annotation} ->
          annotation

        _object ->
          nil
      end)

    assert annotation["Dest"] == "intro"
  end

  @tag :tmp_dir
  test "outline titles use Unicode PDF strings and survive write/read", %{tmp_dir: dir} do
    titles = ["Una red más confiable", "Información y Metodología", "Niñez — México (€)", "東京 🚚"]

    document =
      Enum.reduce(titles, PaperForge.new(), fn title, doc ->
        PaperForge.add_page(doc, &Page.bookmark(&1, title, y: 720))
      end)

    for %{value: %{"Title" => encoded, "Dest" => _}} <- Map.values(document.objects) do
      assert {:hex_string, <<254, 255, _::binary>>} = encoded
    end

    assert Enum.map(Inspection.outlines(document), & &1.title) == titles
    path = Path.join(dir, "unicode-bookmarks.pdf")
    PaperForge.write!(document, path)
    reopened = PaperForge.open!(path)
    assert Enum.map(Inspection.outlines(reopened), & &1.title) == titles
  end

  test "table expands into drawable operations" do
    content =
      Page.new(origin: :top_left)
      |> Page.table(
        [
          ["Name", "Score"],
          ["Ana", 10]
        ],
        x: 72,
        y: 72,
        width: 240,
        header: true
      )
      |> Page.content()

    assert content =~ " re\n"
    assert content =~ "(Name) Tj"
    assert content =~ "(Ana) Tj"
  end

  test "table keeps text baselines inside rows with a top-left origin" do
    content =
      Page.new(origin: :top_left, size: {200, 200})
      |> Page.table(
        [["Column"], ["Row 1"], ["Row 2"]],
        x: 20,
        y: 20,
        width: 100,
        row_height: 24,
        padding: 6,
        size: 10,
        header: true
      )
      |> Page.content()

    assert content =~ "1 0 0 1 26 164 Tm"
    assert content =~ "1 0 0 1 26 140 Tm"
    assert content =~ "1 0 0 1 26 116 Tm"
  end

  test "table keeps text baselines inside rows with a bottom-left origin" do
    content =
      Page.new(origin: :bottom_left, size: {200, 200})
      |> Page.table(
        [["Column"], ["Row 1"]],
        x: 20,
        y: 20,
        width: 100,
        row_height: 24,
        padding: 6,
        size: 10,
        header: true
      )
      |> Page.content()

    assert content =~ "1 0 0 1 26 28 Tm"
    assert content =~ "1 0 0 1 26 52 Tm"
  end

  test "page lists expand into ordered and unordered text operations" do
    content =
      Page.new(origin: :top_left)
      |> Page.list(
        ["Alpha", "Beta"],
        x: 72,
        y: 72,
        type: :ordered
      )
      |> Page.list(
        ["Gamma"],
        x: 72,
        y: 120,
        type: :unordered
      )
      |> Page.content()

    assert content =~ "(1.) Tj"
    assert content =~ "(Alpha) Tj"
    assert content =~ <<"(", 149, ") Tj">>
  end

  test "layout creates automatic page breaks" do
    blocks =
      for index <- 1..80 do
        "Parrafo #{index}: Informacion con texto suficiente para ocupar espacio."
      end

    {document, _report} =
      PaperForge.new()
      |> PaperForge.layout(
        fn flow ->
          Enum.reduce(blocks, flow, fn text, acc ->
            PaperForge.Flow.paragraph(acc, text,
              font: :helvetica,
              size: 10,
              line_height: 12,
              space_after: 4
            )
          end)
        end,
        page_options: [size: {240, 260}, margins: 24]
      )

    pages =
      document
      |> Document.fetch_object!(document.pages_reference)
      |> Map.fetch!(:value)

    assert pages["Count"] > 1
  end

  test "layout returns report and repeats headers and footers" do
    blocks =
      for index <- 1..20 do
        "Block #{index}: enough content to force multiple pages."
      end

    {document, report} =
      PaperForge.layout(
        PaperForge.new(),
        fn flow ->
          Enum.reduce(blocks, flow, fn text, acc ->
            PaperForge.Flow.paragraph(acc, text,
              font: :helvetica,
              size: 10,
              line_height: 12,
              space_after: 4
            )
          end)
        end,
        page_options: [size: {240, 260}, margins: 24],
        header: "Header",
        footer: "Footer"
      )

    pages =
      document
      |> Document.fetch_object!(document.pages_reference)
      |> Map.fetch!(:value)

    assert report.pages == pages["Count"]
    assert report.pages > 1
    assert PaperForge.to_binary(document) =~ "/FlateDecode"
  end

  test "Flow.table repeats table headers across pages" do
    rows =
      for index <- 1..20 do
        ["User #{index}", index]
      end

    {document, _report} =
      PaperForge.new()
      |> PaperForge.layout(
        fn flow ->
          PaperForge.Flow.table(
            flow,
            ["Name", "Score"],
            rows,
            repeat_header: true,
            row_height: 24,
            font: :helvetica,
            size: 9
          )
        end,
        page_options: [size: {260, 240}, margins: 24]
      )

    pages =
      document
      |> Document.fetch_object!(document.pages_reference)
      |> Map.fetch!(:value)

    assert pages["Count"] > 1
  end

  test "multilingual PDFs keep basic structural compatibility markers" do
    {document, _report} =
      PaperForge.new()
      |> PaperForge.register_font(
        :sfmono,
        path: @font_path
      )
      |> PaperForge.default_font(:sfmono)
      |> PaperForge.layout(
        fn flow ->
          flow
          |> PaperForge.Flow.paragraph("Español con acentos: á é í ó ú ñ ü ¿ ¡",
            size: 12,
            line_height: 16
          )
          |> PaperForge.Flow.paragraph("Symbols: € © ™ — …", size: 12, line_height: 16)
          |> PaperForge.Flow.paragraph("Greek and Cyrillic: Ω Ж Привет",
            size: 12,
            line_height: 16
          )
        end,
        page_options: [size: :a4, margins: 72]
      )

    pdf = PaperForge.to_binary(document)

    assert pdf =~ "%PDF-1.7"
    assert pdf =~ "xref"
    assert pdf =~ "startxref"
    assert pdf =~ "%%EOF"
    assert pdf =~ "/ToUnicode"
  end
end
