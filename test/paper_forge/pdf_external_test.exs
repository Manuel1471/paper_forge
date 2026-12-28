defmodule PaperForge.PDF.ExternalTest do
  use ExUnit.Case, async: true

  alias PaperForge.PDF.{Filters, Graph, Inspection, Transformation}

  @fixtures Path.expand("../fixtures/interoperability", __DIR__)

  for {filename, type, revisions} <- [
        {"classic.pdf", :table, 0},
        {"object-streams.pdf", :stream, 0},
        {"incremental.pdf", :mixed, 1},
        {"linearized.pdf", :table, 0},
        {"aes256.pdf", :stream, 0}
      ] do
    @tag :tmp_dir
    test "opens and rewrites independent #{filename}", %{tmp_dir: dir} do
      document = PaperForge.open!(Path.join(@fixtures, unquote(filename)), password: "reader")
      assert Inspection.page_count(document) == 2
      assert {:ok, report} = Inspection.analyze(document)
      assert report.cross_reference_type == unquote(type)
      assert report.incremental_revisions == unquote(revisions)
      assert report.broken_references == []
      assert {:ok, [page | _]} = Graph.pages(document)
      assert {:ok, stream} = Graph.resolve(document, page.dictionary["Contents"])
      assert {:ok, contents} = Filters.decode(stream)
      assert contents =~ "Independent page 1"
      output = Path.join(dir, "output.pdf")

      document
      |> Transformation.rotate_pages([1], 90)
      |> Transformation.add_watermark("REVIEWED")
      |> PaperForge.write!(output)

      assert Inspection.page_count(PaperForge.open!(output)) == 2
    end
  end

  test "opens AES-128 R=4 fixture with user and owner passwords and extracts text" do
    path = Path.join(@fixtures, "unsupported-aes128.pdf")

    for password <- ["reader", "owner"] do
      assert {:ok, doc} = PaperForge.open(path, password: password)
      assert Inspection.page_count(doc) == 2

      assert [
               %{page: 1, text: page1},
               %{page: 2, text: page2}
             ] = Inspection.extract_text(doc)

      assert page1 =~ "Independent page 1"
      assert page2 =~ "Independent page 2"
    end
  end

  test "incorrect password is rejected for AES-128 and AES-256 fixtures" do
    assert {:error, :invalid_password} =
             PaperForge.open(Path.join(@fixtures, "unsupported-aes128.pdf"), password: "wrong")

    assert {:error, :invalid_password} =
             PaperForge.open(Path.join(@fixtures, "aes256.pdf"), password: "wrong")
  end
end
