defmodule PaperForge.Release17DiffStreamTest do
  use ExUnit.Case, async: true

  alias PaperForge.PDF.Inspection

  alias PaperForge.{Object, Page}
  alias PaperForge.PDF.{Diff, StreamWriter}

  describe "PaperForge.PDF.Diff" do
    test "reports identical? true for identical PDFs across Document, binary, and file path sources" do
      doc =
        PaperForge.new()
        |> PaperForge.metadata(title: "Quarterly Report", author: "PaperForge")
        |> PaperForge.add_page([size: :a4, origin: :top_left], fn page ->
          page
          |> Page.text("Line One", x: 72, y: 72, size: 12)
          |> Page.text("Line Two", x: 72, y: 96, size: 12)
        end)

      pdf_bin = PaperForge.to_binary(doc)
      path = tmp_pdf_path("diff_identical")
      File.write!(path, pdf_bin)
      on_exit(fn -> File.rm(path) end)

      assert {:ok, report_doc_bin} = Diff.diff(doc, pdf_bin)
      assert report_doc_bin.identical? == true
      assert report_doc_bin.page_count == %{left: 1, right: 1, changed?: false}
      assert report_doc_bin.metadata == %{added: %{}, removed: %{}, changed: %{}}

      assert report_doc_bin.pages == [
               %{page: 1, status: :unchanged, added_lines: [], removed_lines: []}
             ]

      assert report_doc_bin.attachments == %{added: [], removed: [], changed: []}
      assert report_doc_bin.signatures == %{left_count: 0, right_count: 0, changed?: false}

      report_bin_path = Diff.diff!(pdf_bin, path)
      assert report_bin_path.identical? == true
    end

    test "detects modified page text and metadata changes accurately" do
      left =
        PaperForge.new()
        |> PaperForge.metadata(title: "Invoice v1", author: "Alice", subject: "Old Subject")
        |> PaperForge.add_page([size: :a4, origin: :top_left], fn page ->
          page
          |> Page.text("Invoice Header", x: 72, y: 72, size: 14)
          |> Page.text("Total: $100.00", x: 72, y: 100, size: 12)
        end)

      right =
        PaperForge.new()
        |> PaperForge.metadata(title: "Invoice v2", author: "Alice", keywords: ["finance"])
        |> PaperForge.add_page([size: :a4, origin: :top_left], fn page ->
          page
          |> Page.text("Invoice Header", x: 72, y: 72, size: 14)
          |> Page.text("Total: $250.00", x: 72, y: 100, size: 12)
        end)

      assert {:ok, report} = Diff.diff(left, right)
      assert report.identical? == false
      assert report.page_count == %{left: 1, right: 1, changed?: false}

      assert report.metadata.changed == %{
               "Title" => %{left: "Invoice v1", right: "Invoice v2"}
             }

      assert report.metadata.removed == %{"Subject" => "Old Subject"}
      assert report.metadata.added == %{"Keywords" => "finance"}

      assert [page_diff] = report.pages
      assert page_diff.page == 1
      assert page_diff.status == :modified
      assert page_diff.removed_lines == ["Total: $100.00"]
      assert page_diff.added_lines == ["Total: $250.00"]
    end

    test "detects added and removed pages" do
      one_page =
        PaperForge.new()
        |> PaperForge.add_page([size: :a4, origin: :top_left], fn page ->
          Page.text(page, "Cover Page", x: 72, y: 72, size: 12)
        end)

      two_pages =
        one_page
        |> PaperForge.add_page([size: :a4, origin: :top_left], fn page ->
          Page.text(page, "Appendix Page", x: 72, y: 72, size: 12)
        end)

      assert {:ok, added_report} = Diff.diff(one_page, two_pages)
      assert added_report.identical? == false
      assert added_report.page_count == %{left: 1, right: 2, changed?: true}

      assert [
               %{page: 1, status: :unchanged, added_lines: [], removed_lines: []},
               %{page: 2, status: :added, added_lines: ["Appendix Page"], removed_lines: []}
             ] = added_report.pages

      assert {:ok, removed_report} = Diff.diff(two_pages, one_page)
      assert removed_report.identical? == false
      assert removed_report.page_count == %{left: 2, right: 1, changed?: true}

      assert [
               %{page: 1, status: :unchanged, added_lines: [], removed_lines: []},
               %{page: 2, status: :removed, added_lines: [], removed_lines: ["Appendix Page"]}
             ] = removed_report.pages
    end

    test "detects added, removed, and changed attachments" do
      base =
        PaperForge.new()
        |> PaperForge.add_page([size: :a4, origin: :top_left], fn page ->
          Page.text(page, "Package", x: 72, y: 72, size: 12)
        end)

      left =
        base
        |> PaperForge.attach("data.csv", "a,b\n1,2\n", mime_type: "text/csv")
        |> PaperForge.attach("old.txt", "obsolete", mime_type: "text/plain")

      right =
        base
        |> PaperForge.attach("data.csv", "a,b\n1,999\n", mime_type: "text/csv")
        |> PaperForge.attach("new.json", ~s({"ok":true}), mime_type: "application/json")

      assert {:ok, report} = Diff.diff(left, right)
      assert report.identical? == false

      assert report.attachments == %{
               added: ["new.json"],
               removed: ["old.txt"],
               changed: ["data.csv"]
             }
    end

    test "detects signature count changes" do
      base =
        PaperForge.new()
        |> PaperForge.add_page([size: :a4, origin: :top_left], fn page ->
          Page.text(page, "Signed Contract", x: 72, y: 72, size: 12)
        end)

      sig_id = base.next_object_id

      sig_obj =
        Object.new(sig_id, %{
          "Type" => {:name, "Sig"},
          "Filter" => {:name, "Adobe.PPKLite"},
          "ByteRange" => [0, 10, 20, 30],
          "Contents" => {:hex_string, <<0, 1, 2, 3>>}
        })

      signed = %{
        base
        | objects: Map.put(base.objects, sig_id, sig_obj),
          next_object_id: sig_id + 1
      }

      assert {:ok, report} = Diff.diff(base, signed)
      assert report.identical? == false
      assert report.signatures == %{left_count: 0, right_count: 1, changed?: true}
    end

    test "validates options and raises on diff!/3 errors" do
      doc = PaperForge.new()
      assert {:error, {:unknown_options, [:bogus]}} = Diff.diff(doc, doc, bogus: true)
      assert {:error, :invalid_source} = Diff.diff(123, doc)

      assert_raise ArgumentError, ~r/cannot diff PDFs/, fn ->
        Diff.diff!(:not_a_pdf, doc)
      end
    end
  end

  describe "PaperForge.PDF.StreamWriter" do
    test "streams 500 lazy pages to file and reopens cleanly with exact text" do
      path = tmp_pdf_path("stream_500_pages")
      on_exit(fn -> File.rm(path) end)

      pages =
        Stream.map(1..500, fn i ->
          Page.new(size: :a4, origin: :top_left)
          |> Page.text("Ledger Statement Page #{i}",
            x: 72,
            y: 72,
            font: :helvetica_bold,
            size: 14
          )
          |> Page.text("Account Entry ##{i * 10}", x: 72, y: 100, font: :helvetica, size: 11)
        end)

      assert {:ok, %{pages: 500, bytes: bytes}} =
               StreamWriter.stream_to_file(pages, path,
                 compress: true,
                 compression_level: 6,
                 metadata: [title: "500-Page Ledger", author: "PaperForge StreamWriter"]
               )

      assert File.exists?(path)
      assert File.stat!(path).size == bytes
      assert bytes > 0

      doc = PaperForge.open!(path)
      assert Inspection.page_count(doc) == 500

      meta = Inspection.metadata(doc)
      assert meta["Title"] == "500-Page Ledger"
      assert meta["Author"] == "PaperForge StreamWriter"

      extracted = Inspection.extract_text(doc, pages: [1, 250, 500])

      assert extracted == [
               %{page: 1, text: "Ledger Statement Page 1\nAccount Entry #10"},
               %{page: 250, text: "Ledger Statement Page 250\nAccount Entry #2500"},
               %{page: 500, text: "Ledger Statement Page 500\nAccount Entry #5000"}
             ]
    end

    test "stream_to_binary/2 is byte-for-byte deterministic and matches stream_to_file/3" do
      path = tmp_pdf_path("stream_deterministic")
      on_exit(fn -> File.rm(path) end)

      build_pages = fn ->
        Stream.map(1..5, fn i ->
          Page.new(size: :letter, origin: :top_left)
          |> Page.text("Page #{i} Courier", x: 50, y: 50, font: :courier, size: 10)
        end)
      end

      assert {:ok, bin1} = StreamWriter.stream_to_binary(build_pages.(), compress: false)
      assert {:ok, bin2} = StreamWriter.stream_to_binary(build_pages.(), compress: false)
      assert bin1 == bin2

      assert {:ok, %{pages: 5, bytes: bytes}} =
               StreamWriter.stream_to_file(build_pages.(), path, compress: false)

      assert File.read!(path) == bin1
      assert byte_size(bin1) == bytes

      assert {:ok, diff_report} = Diff.diff(bin1, path)
      assert diff_report.identical? == true
    end

    test "validates inputs, options, and page compilation errors cleanly" do
      assert {:error, :invalid_pages_enumerable} = StreamWriter.stream_to_binary(123)

      assert {:error, {:unknown_options, [:invalid]}} =
               StreamWriter.stream_to_binary([], invalid: true)

      assert {:error, {:invalid_option, :compression_level, 99}} =
               StreamWriter.stream_to_binary([], compression_level: 99)

      assert {:error, {:invalid_page, :not_a_page}} =
               StreamWriter.stream_to_binary([:not_a_page])

      assert {:error, {:invalid_path, ""}} = StreamWriter.stream_to_file([], "")

      bad_font_page =
        Page.new()
        |> Page.text("Oops", x: 72, y: 72, font: :nonexistent_font)

      assert {:error, {:unsupported_font, :nonexistent_font}} =
               StreamWriter.stream_to_binary([bad_font_page])
    end
  end

  defp tmp_pdf_path(prefix) do
    Path.join(
      System.tmp_dir!(),
      "paper_forge_#{prefix}_#{System.unique_integer([:positive])}.pdf"
    )
  end
end
