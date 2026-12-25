defmodule PaperForge.Release18ApiConsistencyTest do
  use ExUnit.Case, async: true

  alias PaperForge.Document
  alias PaperForge.PDF.Inspection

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

      assert PaperForge.page_count(from_path) == 1
      assert PaperForge.page_count(from_raw) == 1
      assert PaperForge.page_count(from_tuple) == 1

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

      assert PaperForge.page_count(doc_path) == 1
      assert PaperForge.page_count(doc_raw) == 1
      assert PaperForge.page_count(doc_tuple) == 1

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

  describe "extract_text/2, extract_tables/2, extract_attachments/1 binary-or-Document" do
    test "extract_text/2 returns identical shape for %Document{} and raw PDF binary" do
      pdf = sample_pdf_binary()
      {:ok, doc} = PaperForge.open(pdf)

      from_doc = PaperForge.extract_text(doc)
      from_bin = PaperForge.extract_text(pdf)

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

      assert [%{page: 1, text: text}] = PaperForge.extract_text(encrypted_pdf, password: "secret")
      assert text =~ "Hello Consistency"

      assert_raise ArgumentError, ~r/cannot parse PDF/, fn ->
        PaperForge.extract_text(encrypted_pdf)
      end
    end

    test "extract_tables/2 returns identical shape for %Document{} and raw PDF binary" do
      pdf = sample_pdf_binary()
      {:ok, doc} = PaperForge.open(pdf)

      from_doc = PaperForge.extract_tables(doc)
      from_bin = PaperForge.extract_tables(pdf)

      assert from_doc == from_bin
      assert [%{page: 1, rows: rows}] = from_bin
      assert rows == [["ColA", "ColB"], ["Val1", "Val2"]]
      assert Inspection.extract_tables(doc) == Inspection.extract_tables(pdf)
    end

    test "extract_attachments/1 returns identical shape for %Document{} and raw PDF binary" do
      pdf = sample_pdf_binary()
      {:ok, doc} = PaperForge.open(pdf)

      from_doc = PaperForge.extract_attachments(doc)
      from_bin = PaperForge.extract_attachments(pdf)

      assert from_doc == from_bin

      assert [%{name: "note.txt", data: "attachment-payload", relationship: "Supplement"}] =
               from_bin

      assert Inspection.extract_attachments(doc) == Inspection.extract_attachments(pdf)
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

    test "raises ArgumentError on audit!/2 for invalid PDF and preserves analyze/1 and analyze/2" do
      pdf = sample_pdf_binary()
      {:ok, doc} = PaperForge.open(pdf)

      assert {:error, _} = PaperForge.audit("not a pdf")

      assert_raise ArgumentError, ~r/PDF analysis failed/, fn ->
        PaperForge.audit!("not a pdf")
      end

      assert {:ok, %{object_count: _}} = PaperForge.analyze(doc)
      assert {:ok, report} = PaperForge.analyze(pdf, [])
      assert report == PaperForge.audit!(pdf)
    end
  end
end
