defmodule PaperForge.Release18ApiConsistencyTest do
  use ExUnit.Case, async: true

  alias PaperForge.Document
  alias PaperForge.Interoperability
  alias PaperForge.PDF.{Analyzer, Editor, Inspection, StreamWriter}

  defp sample_pdf_binary(options \\ []) do
    doc =
      PaperForge.new()
      |> PaperForge.add_page(fn page ->
        page
        |> PaperForge.Page.text("Hello Consistency", x: 72, y: 720, size: 12)
        |> PaperForge.Page.text("ColA", x: 72, y: 660, size: 10)
        |> PaperForge.Page.text("ColB", x: 200, y: 660, size: 10)
        |> PaperForge.Page.text("Val1", x: 72, y: 640, size: 10)
        |> PaperForge.Page.text("Val2", x: 200, y: 640, size: 10)
      end)
      |> PaperForge.attach("note.txt", "attachment-payload",
        mime_type: "text/plain",
        relationship: :supplement
      )

    PaperForge.to_binary(doc, options)
  end

  describe "PaperForge.open/2 and PaperForge.open!/2" do
    test "opens a file path, raw %PDF- binary, and {:binary, pdf} tuple" do
      pdf = sample_pdf_binary()

      tmp_path =
        Path.join(
          System.tmp_dir!(),
          "paper_forge_open_#{System.unique_integer([:positive])}.pdf"
        )

      File.write!(tmp_path, pdf)

      on_exit(fn -> File.rm(tmp_path) end)

      assert {:ok, %Document{} = from_path} = PaperForge.open(tmp_path)
      assert {:ok, %Document{} = from_raw} = PaperForge.open(pdf)
      assert {:ok, %Document{} = from_tuple} = PaperForge.open({:binary, pdf})

      assert Inspection.page_count(from_path) == 1
      assert Inspection.page_count(from_raw) == 1
      assert Inspection.page_count(from_tuple) == 1

      assert %Document{} = PaperForge.open!(tmp_path)
      assert %Document{} = PaperForge.open!(pdf)
      assert %Document{} = PaperForge.open!({:binary, pdf})
    end

    test "opens encrypted PDFs with :password across all input forms" do
      encrypted_pdf =
        sample_pdf_binary(
          security: [user_password: "secret", owner_password: "owner", algorithm: :aes_256]
        )

      tmp_path =
        Path.join(
          System.tmp_dir!(),
          "paper_forge_enc_#{System.unique_integer([:positive])}.pdf"
        )

      File.write!(tmp_path, encrypted_pdf)

      on_exit(fn -> File.rm(tmp_path) end)

      assert {:error, _} = PaperForge.open(encrypted_pdf)
      assert {:error, _} = PaperForge.open({:binary, encrypted_pdf})
      assert {:error, _} = PaperForge.open(tmp_path)

      assert {:ok, %Document{} = doc_path} = PaperForge.open(tmp_path, password: "secret")
      assert {:ok, %Document{} = doc_raw} = PaperForge.open(encrypted_pdf, password: "secret")

      assert {:ok, %Document{} = doc_tuple} =
               PaperForge.open({:binary, encrypted_pdf}, password: "secret")

      assert Inspection.page_count(doc_path) == 1
      assert Inspection.page_count(doc_raw) == 1
      assert Inspection.page_count(doc_tuple) == 1

      assert %Document{} = PaperForge.open!(encrypted_pdf, password: "secret")
      assert %Document{} = PaperForge.open!({:binary, encrypted_pdf}, password: "secret")
    end

    test "returns {:error, ...} on open/2 and raises ArgumentError on open!/2 for invalid inputs" do
      assert {:error, :invalid_pdf_header} = PaperForge.open({:binary, "not a pdf"})
      assert {:error, :enoent} = PaperForge.open("/nonexistent/path/to/missing.pdf")

      assert_raise ArgumentError, ~r/cannot open PDF/, fn ->
        PaperForge.open!({:binary, "not a pdf"})
      end
    end
  end

  describe "Inspection extract_text/2, extract_tables/2, extract_attachments/1 binary-or-Document" do
    test "extract_text/2 returns identical shape for %Document{} and raw PDF binary" do
      pdf = sample_pdf_binary()
      {:ok, doc} = PaperForge.open(pdf)

      from_doc = Inspection.extract_text(doc)
      from_bin = Inspection.extract_text(pdf)

      assert from_doc == from_bin
      assert [%{page: 1, text: text}] = from_bin
      assert text =~ "Hello Consistency"

      assert Inspection.extract_text(doc, format: :text) ==
               Inspection.extract_text(pdf, format: :text)
    end

    test "extract_text/2 forwards :password for encrypted PDF binaries" do
      encrypted_pdf =
        sample_pdf_binary(
          security: [user_password: "secret", owner_password: "owner", algorithm: :aes_256]
        )

      assert [%{page: 1, text: text}] = Inspection.extract_text(encrypted_pdf, password: "secret")
      assert text =~ "Hello Consistency"

      assert_raise ArgumentError, ~r/cannot parse PDF/, fn ->
        Inspection.extract_text(encrypted_pdf)
      end
    end

    test "extract_tables/2 returns identical shape for %Document{} and raw PDF binary" do
      pdf = sample_pdf_binary()
      {:ok, doc} = PaperForge.open(pdf)

      from_doc = Inspection.extract_tables(doc)
      from_bin = Inspection.extract_tables(pdf)

      assert from_doc == from_bin
      assert [%{page: 1, rows: rows}] = from_bin
      assert rows == [["ColA", "ColB"], ["Val1", "Val2"]]
    end

    test "extract_attachments/1 returns identical shape for %Document{} and raw PDF binary" do
      pdf = sample_pdf_binary()
      {:ok, doc} = PaperForge.open(pdf)

      from_doc = Inspection.extract_attachments(doc)
      from_bin = Inspection.extract_attachments(pdf)

      assert from_doc == from_bin

      assert [%{name: "note.txt", data: "attachment-payload", relationship: "Supplement"}] =
               from_bin
    end
  end

  describe "PaperForge.audit/2 and PaperForge.audit!/2" do
    test "audits a %Document{} and raw PDF binary" do
      pdf = sample_pdf_binary()
      {:ok, doc} = PaperForge.open(pdf)

      assert {:ok, report_doc} = PaperForge.audit(doc)
      assert {:ok, report_bin} = PaperForge.audit(pdf)

      assert report_doc == report_bin
      assert report_bin == PaperForge.audit!(pdf)
      assert report_bin == PaperForge.audit!(doc)
    end

    test "raises ArgumentError on audit!/2 for invalid PDF and supports Inspection/Analyzer analyze" do
      pdf = sample_pdf_binary()
      {:ok, doc} = PaperForge.open(pdf)

      assert {:error, _} = PaperForge.audit("not a pdf")

      assert_raise ArgumentError, ~r/PDF analysis failed/, fn ->
        PaperForge.audit!("not a pdf")
      end

      assert {:ok, %{object_count: _}} = Inspection.analyze(doc)
      assert {:ok, report} = Analyzer.analyze(pdf, [])
      assert report == PaperForge.audit!(pdf)
    end
  end

  defp multi_page_pdf_binary do
    {:ok, base} =
      PaperForge.new()
      |> PaperForge.metadata(title: "Consistency Sample", author: "PaperForge")
      |> PaperForge.add_page(fn page ->
        page
        |> PaperForge.Page.text("Page One Contact alice@example.com", x: 72, y: 720, size: 12)
      end)
      |> PaperForge.add_page(fn page ->
        page
        |> PaperForge.Page.text("Page Two Summary", x: 72, y: 720, size: 12)
      end)
      |> Editor.add_annotation(1, :link,
        rect: [72, 700, 220, 735],
        uri: "https://paperforge.dev"
      )

    PaperForge.to_binary(base)
  end

  describe "PaperForge.fetch_text/2 and PaperForge.extract_text!/2" do
    test "returns {:ok, pages} for %Document{} and PDF binary and {:error, _} on invalid binary" do
      pdf = sample_pdf_binary()
      {:ok, doc} = PaperForge.open(pdf)

      assert {:ok, from_doc} = PaperForge.fetch_text(doc)
      assert {:ok, from_bin} = PaperForge.fetch_text(pdf)
      assert from_doc == from_bin
      assert [%{page: 1, text: text}] = from_bin
      assert text =~ "Hello Consistency"

      assert {:error, _} = PaperForge.fetch_text("not a pdf")
      assert {:error, :invalid_options} = PaperForge.fetch_text(pdf, :invalid)
    end

    test "extract_text!/2 returns pages and raises ArgumentError on invalid binary" do
      pdf = sample_pdf_binary()
      {:ok, doc} = PaperForge.open(pdf)

      assert PaperForge.extract_text!(doc) == PaperForge.extract_text!(pdf)
      assert [%{page: 1, text: text}] = PaperForge.extract_text!(pdf)
      assert text =~ "Hello Consistency"

      assert_raise ArgumentError, ~r/PaperForge\.extract_text! failed/, fn ->
        PaperForge.extract_text!("not a pdf")
      end
    end
  end

  describe "PaperForge.inspect_document/1 and PaperForge.fetch_inspection/2" do
    test "inspects both %Document{} and PDF binary with identical output" do
      pdf = sample_pdf_binary()
      {:ok, doc} = PaperForge.open(pdf)

      from_doc = PaperForge.inspect_document(doc)
      from_bin = PaperForge.inspect_document(pdf)

      assert from_doc == from_bin
      assert from_bin.pages == 1
      assert is_integer(from_bin.objects) and from_bin.objects > 0

      assert {:ok, fetched_doc} = PaperForge.fetch_inspection(doc)
      assert {:ok, fetched_bin} = PaperForge.fetch_inspection(pdf)
      assert fetched_doc == from_doc
      assert fetched_bin == from_bin
    end

    test "returns {:error, _} on fetch_inspection/2 and raises ArgumentError on inspect_document/1 for invalid binary" do
      assert {:error, _} = PaperForge.fetch_inspection("not a pdf")
      assert {:error, :invalid_options} = PaperForge.fetch_inspection(sample_pdf_binary(), :bad)

      assert_raise ArgumentError, ~r/PaperForge\.inspect_document! failed/, fn ->
        PaperForge.inspect_document("not a pdf")
      end
    end
  end

  describe "Analyzer extraction and search for %Document{} and PDF binary" do
    test "Analyzer.extract_links/2 works on %Document{} and binary and fails on invalid binary" do
      pdf = multi_page_pdf_binary()
      {:ok, doc} = PaperForge.open(pdf)

      assert {:ok, links_doc} = Analyzer.extract_links(doc)
      assert {:ok, links_bin} = Analyzer.extract_links(pdf)
      assert links_doc == links_bin
      assert Enum.any?(links_bin, &(&1.uri == "https://paperforge.dev"))

      assert {:error, _} = Analyzer.extract_links("not a pdf")
    end

    test "Analyzer.extract_images/2 works on %Document{} and binary and fails on invalid binary" do
      pdf = sample_pdf_binary()
      {:ok, doc} = PaperForge.open(pdf)

      assert {:ok, images_doc} = Analyzer.extract_images(doc)
      assert {:ok, images_bin} = Analyzer.extract_images(pdf)
      assert images_doc == images_bin

      assert {:error, _} = Analyzer.extract_images("not a pdf")
    end

    test "Analyzer.search_text/3 works on %Document{} and binary and fails on invalid binary" do
      pdf = sample_pdf_binary()
      {:ok, doc} = PaperForge.open(pdf)

      assert {:ok, matches_doc} = Analyzer.search_text(doc, "Consistency")
      assert {:ok, matches_bin} = Analyzer.search_text(pdf, "Consistency")
      assert matches_doc == matches_bin
      assert matches_bin != []

      assert {:error, _} = Analyzer.search_text("not a pdf", "Consistency")
    end
  end

  describe "PaperForge.redact/2 and PaperForge.redact!/2" do
    test "redacts both %Document{} and PDF binary and fails cleanly on invalid binary" do
      pdf = multi_page_pdf_binary()
      {:ok, doc} = PaperForge.open(pdf)

      assert {:ok, %Document{} = redacted_doc} =
               PaperForge.redact(doc, patterns: [:emails])

      assert {:ok, %Document{} = redacted_bin} =
               PaperForge.redact(pdf, patterns: [:emails])

      refute PaperForge.extract_text!(redacted_doc, format: :text) =~ "alice@example.com"
      refute PaperForge.extract_text!(redacted_bin, format: :text) =~ "alice@example.com"

      assert %Document{} = bang_doc = PaperForge.redact!(doc, patterns: [:emails])
      assert %Document{} = bang_bin = PaperForge.redact!(pdf, patterns: [:emails])
      refute PaperForge.extract_text!(bang_doc, format: :text) =~ "alice@example.com"
      refute PaperForge.extract_text!(bang_bin, format: :text) =~ "alice@example.com"

      assert {:error, _} = PaperForge.redact("not a pdf", patterns: [:emails])

      assert_raise ArgumentError, ~r/could not redact PDF/, fn ->
        PaperForge.redact!("not a pdf", patterns: [:emails])
      end
    end
  end

  describe "HTML, render, composition, and streaming APIs" do
    test "from_html!/2 and render_html!/2 return results on valid HTML and raise on invalid CSS" do
      html = "<style>p { color: #222; }</style><p>Hello HTML</p>"
      invalid_html = "<style>p { unknown-css-prop: 123; }</style><p>Bad</p>"

      assert {%PaperForge.Flow{}, page_opts} = PaperForge.from_html!(html)
      assert is_list(page_opts)

      assert %Document{} = rendered = PaperForge.render_html!(html)
      assert Inspection.page_count(rendered) == 1

      assert_raise ArgumentError, ~r/PaperForge\.from_html! failed/, fn ->
        PaperForge.from_html!(invalid_html)
      end

      assert_raise ArgumentError, ~r/PaperForge\.render_html! failed/, fn ->
        PaperForge.render_html!(invalid_html)
      end
    end

    test "render!/2 returns {binary, stats} and raises ArgumentError on error" do
      doc =
        PaperForge.new()
        |> PaperForge.add_page(fn page ->
          PaperForge.Page.text(page, "Render Bang", x: 72, y: 720, size: 12)
        end)

      assert {pdf, %PaperForge.RenderStats{pages: 1}} = PaperForge.render!(doc)
      assert <<"%PDF-", _::binary>> = pdf

      broken_doc = %{PaperForge.new() | objects: %{}}
      assert {:error, %PaperForge.Error{}} = PaperForge.render(broken_doc, timeout: :infinity)

      assert_raise ArgumentError, ~r/PaperForge\.render! failed/, fn ->
        PaperForge.render!(broken_doc, timeout: :infinity)
      end
    end

    test "merge!/2, split!/2, and Interoperability.import_pages/2 work across inputs" do
      pdf = multi_page_pdf_binary()
      {:ok, doc} = PaperForge.open(pdf)

      assert %Document{} = merged = PaperForge.merge!([pdf, doc])
      assert Inspection.page_count(merged) == 4

      assert [%Document{} = p1, %Document{} = p2] = PaperForge.split!(pdf)
      assert Inspection.page_count(p1) == 1
      assert Inspection.page_count(p2) == 1
      assert length(PaperForge.split!(doc)) == 2

      assert {:ok, %Document{} = extracted_bin} = Interoperability.import_pages(pdf, [2])
      assert {:ok, %Document{} = extracted_doc} = Interoperability.import_pages(doc, [2])
      assert Inspection.page_count(extracted_bin) == 1
      assert Inspection.page_count(extracted_doc) == 1

      assert_raise ArgumentError, ~r/PaperForge\.merge! failed/, fn ->
        PaperForge.merge!(["not a pdf"])
      end

      assert_raise ArgumentError, ~r/PDF split failed/, fn ->
        PaperForge.split!("not a pdf")
      end

      assert {:error, _} = Interoperability.import_pages("not a pdf", [1])
    end

    test "StreamWriter.stream_to_binary/2 and stream_to_file/3 succeed and fail cleanly" do
      pages = [
        PaperForge.Page.new(size: :a4, origin: :top_left)
        |> PaperForge.Page.text("Streamed Page", x: 72, y: 72, size: 12)
      ]

      assert {:ok, <<"%PDF-", _::binary>>} = StreamWriter.stream_to_binary(pages)

      tmp_path =
        Path.join(
          System.tmp_dir!(),
          "paper_forge_stream_bang_#{System.unique_integer([:positive])}.pdf"
        )

      on_exit(fn -> File.rm(tmp_path) end)

      assert {:ok, %{pages: 1, bytes: bytes}} = StreamWriter.stream_to_file(pages, tmp_path)
      assert bytes > 0
      assert File.exists?(tmp_path)

      assert {:error, _} = StreamWriter.stream_to_binary(pages, compression_level: 99)
      assert {:error, _} = StreamWriter.stream_to_file(pages, "")
    end
  end

  describe "PaperForge.PDF.Editor operations" do
    test "scrub_metadata/2, optimize/2, add_page_numbers/2, and n_up/3 succeed and fail cleanly" do
      pdf = multi_page_pdf_binary()
      {:ok, doc} = PaperForge.open(pdf)

      assert {:ok, %Document{} = scrubbed} = Editor.scrub_metadata(pdf)
      assert Inspection.metadata(scrubbed) == %{}
      assert {:ok, %Document{}} = Editor.scrub_metadata(doc)

      assert {:ok, %Document{} = optimized} = Editor.optimize(pdf)
      assert Inspection.page_count(optimized) == 2
      assert {:ok, %Document{}} = Editor.optimize(doc)

      assert {:ok, %Document{} = numbered} = Editor.add_page_numbers(pdf)
      assert Inspection.page_count(numbered) == 2
      assert {:ok, %Document{}} = Editor.add_page_numbers(doc)

      assert {:ok, %Document{} = imposed} = Editor.n_up(pdf, 2)
      assert Inspection.page_count(imposed) == 1
      assert {:ok, %Document{}} = Editor.n_up(doc, 2)

      assert {:error, _} = Editor.scrub_metadata("not a pdf")
      assert {:error, _} = Editor.optimize("not a pdf")
      assert {:error, _} = Editor.add_page_numbers("not a pdf")
      assert {:error, _} = Editor.n_up("not a pdf", 2)
    end
  end
end
