defmodule PaperForge.Release17ExtractMergeTest do
  use ExUnit.Case, async: true

  alias Mix.Tasks.PaperForge.Preview
  alias PaperForge.{Document, Flow, Interoperability, Page}
  alias PaperForge.Fonts.TrueType
  alias PaperForge.PDF.{Composer, Inspection, TextExtractor}

  describe "positioned text extraction (layout: true)" do
    test "returns accurate x, y, font_size spans sorted top-to-bottom, left-to-right" do
      pdf =
        PaperForge.new(compress: true)
        |> PaperForge.add_page(fn page ->
          page
          |> Page.text("Bottom Row", x: 60, y: 500, font: :helvetica, size: 10)
          |> Page.text("Top Right", x: 300, y: 740, font: :helvetica_bold, size: 14)
          |> Page.text("Top Left", x: 50, y: 740, font: :helvetica_bold, size: 18)
          |> Page.text("Middle Line", x: 50, y: 650, font: :helvetica, size: 12)
        end)
        |> PaperForge.to_binary()

      assert {:ok, parsed} = Interoperability.parse_pdf(pdf)

      # Default layout: false preserves backward-compatible map shape
      assert [%{page: 1, text: plain_text} = default_page] = Inspection.extract_text(parsed)
      refute Map.has_key?(default_page, :spans)
      assert plain_text =~ "Top Left"

      # layout: true includes positioned spans sorted descending y, ascending x
      assert [%{page: 1, text: layout_text, spans: spans}] =
               PaperForge.extract_text(parsed, layout: true)

      assert layout_text == plain_text
      assert length(spans) == 4

      assert Enum.map(spans, & &1.text) == [
               "Top Left",
               "Top Right",
               "Middle Line",
               "Bottom Row"
             ]

      [top_left, top_right, middle, bottom] = spans
      assert is_float(top_left.x) and is_float(top_left.y)
      assert top_left.font_size == 18
      assert top_right.font_size == 14
      assert middle.font_size == 12
      assert bottom.font_size == 10

      assert top_left.y == top_right.y
      assert top_left.x < top_right.x
      assert top_left.y > middle.y
      assert middle.y > bottom.y
    end
  end

  describe "table extraction (extract_tables/2)" do
    test "reconstructs a multi-row, multi-column Flow.table accurately" do
      headers = ["SKU", "Product", "Qty", "Total"]

      body_rows = [
        ["A-100", "Widget", "2", "$40.00"],
        ["B-200", "Gadget", "5", "$125.00"],
        ["C-300", "Sprocket", "1", "$19.50"]
      ]

      {document, _report} =
        PaperForge.new(compress: true)
        |> PaperForge.layout(fn flow ->
          flow
          |> Flow.heading("Quarterly Sales Summary", level: 1)
          |> Flow.paragraph("This narrative paragraph precedes the tabular dataset.")
          |> Flow.table(headers, body_rows)
          |> Flow.paragraph("Concluding remarks after the table.")
        end)

      pdf = PaperForge.to_binary(document)
      assert {:ok, parsed} = Interoperability.parse_pdf(pdf)

      expected = [headers | body_rows]
      assert [%{page: 1, rows: extracted_rows}] = Inspection.extract_tables(parsed)
      assert extracted_rows == expected
      assert TextExtractor.extract_tables(parsed) == [%{page: 1, rows: extracted_rows}]
    end
  end

  describe "PDF Composer (merge, extract_pages, split)" do
    test "merge/2 combines multiple PDFs (Document, binary, and file path) cleanly" do
      doc1 =
        PaperForge.new(compress: true)
        |> PaperForge.add_page(fn page ->
          Page.text(page, "Document One - Page 1", x: 50, y: 740, font: :helvetica, size: 12)
        end)
        |> PaperForge.add_page(fn page ->
          Page.text(page, "Document One - Page 2", x: 50, y: 740, font: :helvetica, size: 12)
        end)

      doc2_bin =
        PaperForge.new(compress: true)
        |> PaperForge.add_page(fn page ->
          Page.text(page, "Document Two - Page 1", x: 50, y: 740, font: :helvetica, size: 12)
        end)
        |> PaperForge.to_binary()

      tmp_path =
        Path.join(
          System.tmp_dir!(),
          "paper_forge_composer_#{System.unique_integer([:positive])}.pdf"
        )

      on_exit(fn -> File.rm(tmp_path) end)

      doc3_bin =
        PaperForge.new(compress: true)
        |> PaperForge.add_page(fn page ->
          Page.text(page, "Document Three - Page 1", x: 50, y: 740, font: :helvetica, size: 12)
        end)
        |> PaperForge.to_binary()

      File.write!(tmp_path, doc3_bin)

      assert {:ok, %Document{} = merged} = Composer.merge([doc1, doc2_bin, tmp_path])
      merged_bin = PaperForge.to_binary(merged)
      assert String.starts_with?(merged_bin, "%PDF-")

      # Deterministic output check
      assert {:ok, merged_again} = Composer.merge([doc1, doc2_bin, tmp_path])
      assert PaperForge.to_binary(merged_again) == merged_bin

      assert {:ok, parsed} = Interoperability.parse_pdf(merged_bin)
      assert Inspection.page_count(parsed) == 4

      pages = Inspection.extract_text(parsed)
      assert Enum.at(pages, 0).text =~ "Document One - Page 1"
      assert Enum.at(pages, 1).text =~ "Document One - Page 2"
      assert Enum.at(pages, 2).text =~ "Document Two - Page 1"
      assert Enum.at(pages, 3).text =~ "Document Three - Page 1"
    end

    test "extract_pages/3 extracts selected pages and rejects invalid indices" do
      source_doc =
        PaperForge.new(compress: true)
        |> PaperForge.add_page(fn page ->
          Page.text(page, "Alpha Page 1", x: 50, y: 740, font: :helvetica, size: 12)
        end)
        |> PaperForge.add_page(fn page ->
          Page.text(page, "Beta Page 2", x: 50, y: 740, font: :helvetica, size: 12)
        end)
        |> PaperForge.add_page(fn page ->
          Page.text(page, "Gamma Page 3", x: 50, y: 740, font: :helvetica, size: 12)
        end)

      assert {:ok, subset} = Composer.extract_pages(source_doc, [1, 3])
      subset_bin = PaperForge.to_binary(subset)
      assert {:ok, parsed} = Interoperability.parse_pdf(subset_bin)
      assert Inspection.page_count(parsed) == 2

      extracted = Inspection.extract_text(parsed)
      assert Enum.at(extracted, 0).text =~ "Alpha Page 1"
      assert Enum.at(extracted, 1).text =~ "Gamma Page 3"

      # Range selection
      assert {:ok, range_subset} = Composer.extract_pages(source_doc, 2..3)
      assert Inspection.page_count(range_subset) == 2

      # Out-of-bounds and empty selection errors
      assert {:error, {:page_out_of_range, 4, 3}} = Composer.extract_pages(source_doc, [4])
      assert {:error, {:page_out_of_range, 0, 3}} = Composer.extract_pages(source_doc, [0])
      assert {:error, :empty_page_selection} = Composer.extract_pages(source_doc, [])
      assert {:error, :empty_sources} = Composer.merge([])
    end

    test "split/2 supports single-page split, chunk_size split, and range split" do
      source_bin =
        PaperForge.new(compress: true)
        |> PaperForge.add_page(fn page ->
          Page.text(page, "Page One", x: 50, y: 740, font: :helvetica, size: 12)
        end)
        |> PaperForge.add_page(fn page ->
          Page.text(page, "Page Two", x: 50, y: 740, font: :helvetica, size: 12)
        end)
        |> PaperForge.add_page(fn page ->
          Page.text(page, "Page Three", x: 50, y: 740, font: :helvetica, size: 12)
        end)
        |> PaperForge.to_binary()

      # Default 1-page split
      assert {:ok, [d1, d2, d3]} = Composer.split(source_bin)
      assert Inspection.page_count(d1) == 1
      assert Inspection.page_count(d2) == 1
      assert Inspection.page_count(d3) == 1
      assert hd(Inspection.extract_text(d2)).text =~ "Page Two"

      # Range split
      assert {:ok, [first_two, last_one]} = Composer.split(source_bin, [1..2, 3..3])
      assert Inspection.page_count(first_two) == 2
      assert Inspection.page_count(last_one) == 1
      assert hd(Inspection.extract_text(last_one)).text =~ "Page Three"

      # Chunk size split
      assert {:ok, [c1, c2]} = Composer.split(source_bin, chunk_size: 2)
      assert Inspection.page_count(c1) == 2
      assert Inspection.page_count(c2) == 1

      # Invalid split errors
      assert {:error, {:page_out_of_range, 4, 3}} = Composer.split(source_bin, [1..5])
      assert {:error, {:invalid_chunk_size, 0}} = Composer.split(source_bin, chunk_size: 0)
    end
  end

  describe "Live Preview CLI (Mix.Tasks.PaperForge.Preview)" do
    @showcase_template "examples/paper_forge_1_6_showcase.paperforge"

    test "render_preview/2 renders the showcase template to valid PDF bytes" do
      assert {:ok, pdf_bytes, report} = Preview.render_preview(@showcase_template)
      assert String.starts_with?(pdf_bytes, "%PDF-")
      assert report.pages >= 1
    end

    test "http_response/2 serves /, /status, /preview.pdf, 404, and 422 on invalid templates" do
      config = %{template_path: @showcase_template, options: []}

      root_resp = Preview.http_response("/", config)
      assert String.starts_with?(root_resp, "HTTP/1.1 200 OK\r\n")
      assert root_resp =~ "text/html; charset=utf-8"
      assert root_resp =~ ~s(<iframe id="preview" src="/preview.pdf"></iframe>)
      assert root_resp =~ "/status"

      status_resp = Preview.http_response("/status", config)
      assert String.starts_with?(status_resp, "HTTP/1.1 200 OK\r\n")
      assert status_resp =~ "application/json"
      [_headers, json_body] = String.split(status_resp, "\r\n\r\n", parts: 2)
      decoded = Jason.decode!(json_body)
      assert decoded["ok"] == true
      assert is_binary(decoded["version"]) and byte_size(decoded["version"]) == 16

      pdf_resp = Preview.http_response("/preview.pdf?v=test", config)
      assert String.starts_with?(pdf_resp, "HTTP/1.1 200 OK\r\n")
      assert pdf_resp =~ "Content-Type: application/pdf"
      assert pdf_resp =~ "Cache-Control: no-store"
      [_pdf_headers, pdf_body] = String.split(pdf_resp, "\r\n\r\n", parts: 2)
      assert String.starts_with?(pdf_body, "%PDF-")

      not_found_resp = Preview.http_response("/missing", config)
      assert String.starts_with?(not_found_resp, "HTTP/1.1 404 Not Found\r\n")

      # Invalid template returns 422 HTML error page
      bad_config = %{template_path: "nonexistent_template.paperforge", options: []}
      err_resp = Preview.http_response("/preview.pdf", bad_config)
      assert String.starts_with?(err_resp, "HTTP/1.1 422 Unprocessable Entity\r\n")
      assert err_resp =~ "text/html"
    end

    test "start_server/2 binds an ephemeral port and stops cleanly" do
      assert {:ok, pid, port} = Preview.start_server(@showcase_template, port: 0)
      on_exit(fn -> Preview.stop_server(pid) end)

      assert is_pid(pid)
      assert Process.alive?(pid)
      assert port > 0

      case :gen_tcp.connect({127, 0, 0, 1}, port, [:binary, active: false], 2000) do
        {:ok, socket} ->
          :ok = :gen_tcp.send(socket, "GET /status HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n")
          {:ok, raw} = recv_all(socket, [])
          :gen_tcp.close(socket)

          assert String.starts_with?(raw, "HTTP/1.1 200 OK\r\n")
          [_headers, body] = String.split(raw, "\r\n\r\n", parts: 2)
          assert %{"ok" => true, "version" => version} = Jason.decode!(body)
          assert is_binary(version)

        {:error, :eperm} ->
          # Sandbox blocks loopback connect; server lifecycle still verified
          :ok
      end

      assert :ok = Preview.stop_server(pid)
      refute Process.alive?(pid)
    end
  end

  describe "PDF Overlay / Stamping (Composer.overlay/3 & overlay!/3)" do
    test "stamps foreground and background overlays with :pages and :overlay_page selection" do
      base_doc =
        PaperForge.new(compress: true)
        |> PaperForge.add_page(fn page ->
          Page.text(page, "Base Page One Body", x: 50, y: 700, font: :helvetica, size: 12)
        end)
        |> PaperForge.add_page(fn page ->
          Page.text(page, "Base Page Two Body", x: 50, y: 700, font: :helvetica, size: 12)
        end)
        |> PaperForge.add_page(fn page ->
          Page.text(page, "Base Page Three Body", x: 50, y: 700, font: :helvetica, size: 12)
        end)

      overlay_bin =
        PaperForge.new(compress: true)
        |> PaperForge.add_page(fn page ->
          Page.text(page, "CONFIDENTIAL WATERMARK",
            x: 180,
            y: 400,
            font: :helvetica_bold,
            size: 18
          )
        end)
        |> PaperForge.add_page(fn page ->
          Page.text(page, "ACME CORP LETTERHEAD", x: 50, y: 760, font: :helvetica_bold, size: 14)
        end)
        |> PaperForge.to_binary()

      # Default foreground overlay across all pages
      assert {:ok, %Document{} = fg_doc} = Composer.overlay(base_doc, overlay_bin)
      fg_bin = PaperForge.to_binary(fg_doc)
      assert String.starts_with?(fg_bin, "%PDF-")

      # Deterministic output check
      assert {:ok, fg_doc_again} = Composer.overlay(base_doc, overlay_bin)
      assert PaperForge.to_binary(fg_doc_again) == fg_bin

      assert {:ok, fg_parsed} = Interoperability.parse_pdf(fg_bin)
      assert Inspection.page_count(fg_parsed) == 3

      fg_pages = PaperForge.extract_text(fg_parsed)

      for {page_text, label} <-
            Enum.zip(fg_pages, [
              "Base Page One Body",
              "Base Page Two Body",
              "Base Page Three Body"
            ]) do
        assert page_text.text =~ label
        assert page_text.text =~ "CONFIDENTIAL WATERMARK"
      end

      # Background overlay on selected pages using overlay_page: 2
      bg_doc =
        Composer.overlay!(base_doc, overlay_bin,
          pages: [1, 3],
          overlay_page: 2,
          position: :background
        )

      bg_bin = PaperForge.to_binary(bg_doc)
      assert {:ok, bg_parsed} = Interoperability.parse_pdf(bg_bin)
      [p1, p2, p3] = PaperForge.extract_text(bg_parsed)

      assert p1.text =~ "ACME CORP LETTERHEAD"
      assert p1.text =~ "Base Page One Body"
      assert p2.text =~ "Base Page Two Body"
      refute p2.text =~ "ACME CORP LETTERHEAD"
      assert p3.text =~ "ACME CORP LETTERHEAD"
      assert p3.text =~ "Base Page Three Body"

      # Validation errors
      assert {:error, {:invalid_position, :middle}} =
               Composer.overlay(base_doc, overlay_bin, position: :middle)

      assert {:error, {:overlay_page_out_of_range, 5, 2}} =
               Composer.overlay(base_doc, overlay_bin, overlay_page: 5)

      assert {:error, {:page_out_of_range, 4, 3}} =
               Composer.overlay(base_doc, overlay_bin, pages: [4])
    end
  end

  describe "TrueType Collection (.ttc / ttcf) support" do
    test "parses synthetic ttcf binary wrapping SFNSMono.ttf and validates font_index" do
      ttf_binary = File.read!("test/fixtures/fonts/SFNSMono.ttf")
      assert {:ok, ttf_font} = TrueType.parse(ttf_binary)

      ttc_binary = wrap_ttf_as_ttc(ttf_binary, 2)

      assert {:ok, ttc_font_0} = TrueType.parse(ttc_binary)
      assert {:ok, ttc_font_0_explicit} = TrueType.parse(ttc_binary, font_index: 0)
      assert {:ok, ttc_font_1} = TrueType.parse(ttc_binary, font_index: 1)

      assert ttc_font_0.postscript_name == ttf_font.postscript_name
      assert ttc_font_0.units_per_em == ttf_font.units_per_em
      assert ttc_font_0.number_of_glyphs == ttf_font.number_of_glyphs
      assert ttc_font_0.unicode_to_gid == ttf_font.unicode_to_gid
      assert ttc_font_0.widths == ttf_font.widths
      assert ttc_font_0.raw_tables == ttf_font.raw_tables

      assert ttc_font_0_explicit.postscript_name == ttf_font.postscript_name
      assert ttc_font_1.postscript_name == ttf_font.postscript_name
      assert ttc_font_1.raw_tables == ttf_font.raw_tables

      assert {:error, :invalid_font_index} = TrueType.parse(ttc_binary, font_index: 5)
      assert {:error, :invalid_font_index} = TrueType.parse(ttc_binary, font_index: -1)
    end
  end

  defp wrap_ttf_as_ttc(ttf_binary, num_fonts) do
    <<sfnt_header::binary-size(12), rest::binary>> = ttf_binary
    <<_sfnt_version::32, num_tables::16-big, _::binary>> = sfnt_header
    records_size = num_tables * 16
    <<raw_records::binary-size(^records_size), table_payload::binary>> = rest

    # TTC header (12 bytes) + offsetTable (num_fonts * 4 bytes)
    sfnt_offset = 12 + num_fonts * 4

    shifted_records =
      for <<tag::binary-size(4), checksum::32-big, offset::32-big,
            length::32-big <- raw_records>>,
          into: <<>> do
        <<tag::binary-size(4), checksum::32-big, offset + sfnt_offset::32-big, length::32-big>>
      end

    offset_table =
      for _ <- 1..num_fonts, into: <<>> do
        <<sfnt_offset::32-big>>
      end

    <<"ttcf", 1::16-big, 0::16-big, num_fonts::32-big, offset_table::binary, sfnt_header::binary,
      shifted_records::binary, table_payload::binary>>
  end

  defp recv_all(socket, acc) do
    case :gen_tcp.recv(socket, 0, 2000) do
      {:ok, chunk} -> recv_all(socket, [chunk | acc])
      {:error, :closed} -> {:ok, acc |> Enum.reverse() |> IO.iodata_to_binary()}
      {:error, reason} -> {:error, reason}
    end
  end
end
