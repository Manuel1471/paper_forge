defmodule PaperForge.Release160Test do
  use ExUnit.Case, async: false

  alias PaperForge.PDF.IncrementalWriter
  alias PaperForge.PDF.Inspection
  alias PaperForge.PDF.Transformation
  use ExUnitProperties

  alias Mix.Tasks.PaperForge.Render
  alias PaperForge.Cache
  alias PaperForge.Compliance
  alias PaperForge.Document
  alias PaperForge.Flow
  alias PaperForge.Interoperability
  alias PaperForge.Page
  alias PaperForge.Signature

  @font_path "test/fixtures/fonts/SFNSMono.ttf"
  @key_path "test/fixtures/signing_key.pem"
  @cert_path "test/fixtures/signing_cert.pem"

  setup do
    stop_cache()

    on_exit(fn ->
      stop_cache()
    end)

    :ok
  end

  defp stop_cache do
    if Cache.active?(), do: Cache.stop()
  catch
    _, _ -> :ok
  end

  test "version, AI DX files, and JSON schema definitions are packaged for v1.6.0" do
    project = PaperForge.MixProject.project()
    package_files = project[:package][:files]

    assert Version.compare(project[:version], "1.6.0") in [:eq, :gt]
    assert "usage-rules.md" in package_files
    assert "skills" in package_files

    for path <- [
          "usage-rules.md",
          "AGENTS.md",
          "CLAUDE.md",
          "GEMINI.md",
          "skills/paper_forge/SKILL.md"
        ] do
      assert File.exists?(path), "expected #{path} to exist"
    end

    schema = "priv/paperforge.schema.json" |> File.read!() |> Jason.decode!()
    defs = schema["$defs"]
    assert is_map(defs)

    for def_name <- ~w(
          tableOptions
          tableCell
          textOptions
          chartOptions
          imageOptions
          qrCodeOptions
          barcodeOptions
          visualContainerOptions
        ) do
      assert Map.has_key?(defs, def_name), "expected $defs to contain #{def_name}"
    end
  end

  test "extract_text/2 extracts WinAnsi text across pages and formats" do
    pdf =
      Document.new()
      |> PaperForge.add_page(fn page ->
        Page.text(page, "Invoice #42 — €120.00", x: 48, y: 740, font: :helvetica, size: 12)
      end)
      |> PaperForge.add_page(fn page ->
        Page.text(page, "Second page summary", x: 48, y: 740, font: :helvetica, size: 12)
      end)
      |> PaperForge.to_binary()

    assert {:ok, parsed} = Interoperability.parse_pdf(pdf)

    assert [
             %{page: 1, text: page1_text},
             %{page: 2, text: page2_text}
           ] = Inspection.extract_text(parsed)

    assert page1_text =~ "Invoice #42 — €120.00"
    assert page2_text =~ "Second page summary"

    assert [%{page: 2, text: single_page_text}] =
             Inspection.extract_text(parsed, pages: [2])

    assert single_page_text =~ "Second page summary"

    assert [%{page: 2, text: reordered_first}, %{page: 1, text: reordered_second}] =
             Inspection.extract_text(parsed, pages: [2, 1])

    assert reordered_first =~ "Second page summary"
    assert reordered_second =~ "Invoice #42 — €120.00"

    joined = Inspection.extract_text(parsed, format: :text)
    assert joined =~ "Invoice #42 — €120.00"
    assert joined =~ "Second page summary"
  end

  test "extract_text/2 round-trips multilingual Unicode from embedded TrueType fonts" do
    sample = "Latin Привет Ω €"

    pdf =
      PaperForge.new(compress: true)
      |> PaperForge.register_font(:sfmono, path: @font_path)
      |> PaperForge.add_page(fn page ->
        Page.text(page, sample, x: 48, y: 740, font: :sfmono, size: 12)
      end)
      |> PaperForge.to_binary()

    assert {:ok, parsed} = Interoperability.parse_pdf(pdf)
    assert [%{page: 1, text: extracted}] = Inspection.extract_text(parsed)
    assert extracted =~ sample
  end

  test "extract_attachments/1 and attach/4 round-trip payload and AFRelationship" do
    payload = "<Invoice><Total>100</Total></Invoice>"

    doc =
      PaperForge.new()
      |> PaperForge.add_page(fn page -> Page.text(page, "Invoice", x: 48, y: 740) end)
      |> PaperForge.attach("invoice.xml", payload,
        mime_type: "application/xml",
        relationship: :data
      )

    pdf = PaperForge.to_binary(doc)
    assert {:ok, parsed} = Interoperability.parse_pdf(pdf)

    assert [
             %{
               filename: "invoice.xml",
               mime_type: "application/xml",
               relationship: "Data",
               size: size,
               data: ^payload
             }
           ] = Inspection.extract_attachments(parsed)

    assert size == byte_size(payload)

    assert_raise ArgumentError, ~r/invalid attachment relationship/, fn ->
      PaperForge.attach(PaperForge.new(), "bad.xml", payload, relationship: :invalid)
    end
  end

  property "attach/4 and extract_attachments/1 preserve arbitrary binary payloads" do
    relationships = [
      {:data, "Data"},
      {:source, "Source"},
      {:alternative, "Alternative"},
      {:supplement, "Supplement"},
      {:unspecified, "Unspecified"}
    ]

    check all(
            stem <- StreamData.string(:alphanumeric, min_length: 1, max_length: 16),
            payload <- StreamData.binary(min_length: 0, max_length: 256),
            {rel_opt, rel_name} <- StreamData.member_of(relationships),
            max_runs: 15
          ) do
      filename = stem <> ".bin"

      pdf =
        PaperForge.new()
        |> PaperForge.add_page(fn page -> Page.text(page, "Attachment test", x: 48, y: 740) end)
        |> PaperForge.attach(filename, payload,
          mime_type: "application/octet-stream",
          relationship: rel_opt
        )
        |> PaperForge.to_binary()

      assert {:ok, parsed} = Interoperability.parse_pdf(pdf)

      assert [
               %{
                 filename: ^filename,
                 mime_type: "application/octet-stream",
                 relationship: ^rel_name,
                 size: size,
                 data: ^payload
               }
             ] = Inspection.extract_attachments(parsed)

      assert size == byte_size(payload)
    end
  end

  test "built-in sRGB ICC profile and PDF/A-3b AFRelationship validation" do
    icc = Compliance.default_srgb_icc()
    assert is_binary(icc)
    assert byte_size(icc) >= 128
    assert binary_part(icc, 16, 4) == "RGB "
    assert binary_part(icc, 36, 4) == "acsp"

    compliant_doc =
      PaperForge.new(compress: false)
      |> PaperForge.metadata(title: "PDF/A-3b Archive", author: "PaperForge")
      |> PaperForge.add_page(fn page -> Page.text(page, "Archival invoice", x: 48, y: 740) end)
      |> PaperForge.attach("invoice.xml", "<Invoice/>",
        mime_type: "application/xml",
        relationship: :data
      )
      |> PaperForge.comply(profiles: [:pdf_a_3b], icc_profile: :srgb)

    assert {:ok, report} = Compliance.validate(compliant_doc, profiles: [:pdf_a_3b])
    assert report.output_intent
    assert %Document{} = compliant_doc
    assert Document.fetch_object!(compliant_doc, compliant_doc.root_reference)
    assert PaperForge.to_binary(compliant_doc) =~ "sRGB IEC61966-2.1"

    missing_rel_doc =
      PaperForge.new()
      |> PaperForge.metadata(title: "Missing Relationship")
      |> PaperForge.add_page(fn page -> Page.text(page, "Invoice", x: 48, y: 740) end)
      |> PaperForge.attach("notes.txt", "plain", mime_type: "text/plain")

    assert {:error, issues} = Compliance.validate(missing_rel_doc, profiles: [:pdf_a_3b])
    assert Enum.any?(issues, &(&1.code == :af_relationship_missing))
  end

  @tag :tmp_dir
  test "write_incremental/3 and write_incremental_file/4 preserve base and signed prefixes", %{
    tmp_dir: tmp_dir
  } do
    base_pdf =
      PaperForge.new()
      |> PaperForge.metadata(title: "Initial version", author: "PaperForge")
      |> PaperForge.add_page(fn page -> Page.text(page, "Base revision", x: 48, y: 740) end)
      |> PaperForge.to_binary()

    assert {:ok, opened} = Interoperability.parse_pdf(base_pdf)

    updated =
      Transformation.update_metadata(opened, title: "Updated incrementally")

    assert {:ok, incremental_from_write} =
             IncrementalWriter.write(base_pdf, updated)

    incremental_pdf = IncrementalWriter.write!(base_pdf, updated)
    assert incremental_pdf == incremental_from_write
    assert String.starts_with?(incremental_pdf, base_pdf)

    assert {:ok, reopened} = Interoperability.parse_pdf(incremental_pdf)
    assert Inspection.metadata(reopened)["Title"] == "Updated incrementally"
    assert {:ok, analysis} = Inspection.analyze(reopened)
    assert analysis.incremental_revisions == 1

    assert {:ok, signed_pdf} =
             Signature.sign(base_pdf,
               certificate: {:pkcs8, key_path: @key_path, cert_path: @cert_path},
               alg: :PS256,
               reason: "Release 1.6.0 approval"
             )

    assert {:ok, signed_doc} = Interoperability.parse_pdf(signed_pdf)

    signed_updated =
      Transformation.update_metadata(signed_doc, title: "Post-signature note")

    signed_inc_pdf = IncrementalWriter.write!(signed_pdf, signed_updated)

    assert String.starts_with?(signed_inc_pdf, signed_pdf)
    assert {:ok, signed_reopened} = Interoperability.parse_pdf(signed_inc_pdf)
    assert Inspection.metadata(signed_reopened)["Title"] == "Post-signature note"

    out_path = Path.join(tmp_dir, "incremental.pdf")
    assert :ok = IncrementalWriter.write_file(base_pdf, updated, out_path)
    assert File.read!(out_path) == incremental_pdf
  end

  test "PaperForge.Cache caches pre-compressed Flate font data with deterministic output" do
    start_supervised!({Cache, max_templates: 10, max_fonts: 10})

    build_pdf = fn ->
      PaperForge.new(compress: true)
      |> PaperForge.register_font(:sfmono, path: @font_path)
      |> PaperForge.flow(fn flow ->
        flow
        |> Flow.heading("Cached Font Heading", font: :sfmono, size: 16)
        |> Flow.paragraph("Cached TrueType body € Ω Привет", font: :sfmono, size: 11)
      end)
      |> PaperForge.to_binary()
    end

    pdf1 = Task.async(build_pdf) |> Task.await()
    pdf2 = Task.async(build_pdf) |> Task.await()

    assert Cache.stats().font == %{hits: 1, misses: 1, size: 1}
    assert pdf1 == pdf2
  end

  @tag :tmp_dir
  test "mix paper_forge.render renders a declarative template to a valid PDF", %{tmp_dir: tmp_dir} do
    Mix.shell(Mix.Shell.Process)
    on_exit(fn -> Mix.shell(Mix.Shell.IO) end)
    Mix.Task.reenable("paper_forge.render")

    out_path = Path.join(tmp_dir, "editorial.pdf")
    Render.run(["examples/editorial_1_0_1_1.paperforge", "--output", out_path])

    assert_received {:mix_shell, :info, [message]}
    assert message =~ "Rendered #{out_path}"
    assert File.exists?(out_path)
    assert String.starts_with?(File.read!(out_path), "%PDF-")

    opened = PaperForge.open!(out_path)
    assert Inspection.page_count(opened) > 0
  end

  test "v1.6.0 visual polish: AcroForm grayscale/CMYK & combo chevron, Chart borders/donut %, SVG rx, Math integral axis, Visual stretch" do
    alias PaperForge.{AcroForm, Color, Math, Page, PageCompiler}

    # 1. AcroForm grayscale & CMYK colors + combo chevron
    doc =
      PaperForge.new(compress: false)
      |> PaperForge.add_page(Page.new(size: :a4, origin: :top_left))
      |> AcroForm.add_field(1, :button, "ok_btn",
        rect: [40, 40, 140, 68],
        origin: :top_left,
        value: "OK",
        background_color: %Color{space: :cmyk, components: [0.8, 0.2, 0.2, 0.1]},
        border_color: Color.black(),
        text_color: Color.white()
      )
      |> AcroForm.add_field(1, :combo, "tier_combo",
        rect: [40, 90, 200, 118],
        origin: :top_left,
        options: ["Stable", "RC"],
        value: "Stable",
        border_color: Color.gray(0.5)
      )

    pdf = PaperForge.to_binary(doc)
    assert pdf =~ "1 1 1 rg"

    combo_ap =
      Enum.find_value(doc.objects, fn {_id, obj} ->
        if is_struct(obj.value, PaperForge.Stream) and is_binary(obj.value.data) and
             String.contains?(obj.value.data, "1.2 w 1 J 1 j"),
           do: obj.value.data
      end)

    assert is_binary(combo_ap)

    # 2. Chart border_color + border_radius + donut legend without duplicate "%"
    {chart_doc, _} =
      PaperForge.new(compress: false)
      |> PaperForge.layout(fn flow ->
        flow
        |> Flow.chart(
          [{"Layout", 62}, {"Other", 38}],
          chart_type: :donut,
          title: "Breakdown",
          width: 400,
          height: 160,
          show_legend: true,
          show_values: true,
          value_suffix: "%",
          background_color: Color.rgb(0.95, 0.97, 0.99),
          border_color: Color.rgb(0.8, 0.8, 0.8),
          border_radius: 6
        )
      end)

    chart_pdf = PaperForge.to_binary(chart_doc)
    assert chart_pdf =~ "Layout 62%"
    refute chart_pdf =~ "62% (62.0%)"
    assert chart_pdf =~ "0.8 0.8 0.8 RG"

    # 3. SVG rounded rect (<rect rx="10">) emits cubic Bezier curves
    svg_page =
      Page.new(size: :a4, origin: :top_left)
      |> PaperForge.SVG.render(
        ~s(<svg width="100" height="60" viewBox="0 0 100 60"><rect x="4" y="4" width="92" height="52" rx="10" fill="#173057"/></svg>),
        x: 20,
        y: 20,
        width: 100,
        height: 60
      )

    {_doc, svg_content, _res} = PageCompiler.compile(svg_page, PaperForge.new())
    assert svg_content =~ " c\n"

    # 4. Math integral aligns dx on the mathematical axis of a fractional body
    ast =
      Math.integral(
        Math.symbol("0"),
        Math.symbol("1"),
        Math.fraction(Math.symbol("1"), Math.symbol("x")),
        "x"
      )

    math_page = Page.new(size: :a4, origin: :top_left) |> Math.render(ast, x: 50, y: 50, size: 12)
    {_doc, math_content, _res} = PageCompiler.compile(math_page, PaperForge.new())
    assert math_content =~ "( dx) Tj"

    # 5. Visual :row valign: :stretch and :badge zero default vertical margin
    {vis_doc, _} =
      PaperForge.new(compress: false)
      |> PaperForge.layout(fn flow ->
        cards =
          Flow.new()
          |> Flow.visual(
            :box,
            Flow.new()
            |> Flow.visual(:badge, Flow.new() |> Flow.paragraph("OK", size: 9), padding: 5)
            |> Flow.paragraph("Short.", size: 9),
            padding: 10,
            border_color: Color.gray(0.8)
          )
          |> Flow.visual(
            :box,
            Flow.new()
            |> Flow.paragraph(
              "Much longer card body that wraps across multiple lines inside the box.",
              size: 9
            ),
            padding: 10,
            border_color: Color.gray(0.8)
          )

        Flow.visual(flow, :row, cards, gap: 10, valign: :stretch)
      end)

    assert String.starts_with?(PaperForge.to_binary(vis_doc), "%PDF-")
  end
end
