defmodule PaperForge.Release18OptimizeNupTest do
  use ExUnit.Case, async: true

  alias PaperForge.{Document, Page, Reference, Stream}
  alias PaperForge.PDF.{Editor, Graph, Inspection, Parser}

  defp build_four_page_doc do
    Enum.reduce(1..4, PaperForge.new(compress: true), fn idx, doc ->
      PaperForge.add_page(doc, [size: :a4, origin: :top_left, margins: 48], fn page ->
        page
        |> Page.text("Original Page #{idx}",
          y: 72,
          width: Page.content_width(page),
          font: :helvetica_bold,
          size: 18
        )
        |> Page.text("Body marker #{idx * 111}",
          y: 110,
          width: Page.content_width(page),
          font: :helvetica,
          size: 12
        )
      end)
    end)
  end

  defp build_bloated_doc do
    # Uncompressed document with duplicate image XObjects, duplicate content-like streams,
    # and orphan objects.
    doc = PaperForge.new(compress: false)
    raw_pixels = :binary.copy(<<128, 64, 200, 255>>, 256)

    image_dict = %{
      "Type" => {:name, "XObject"},
      "Subtype" => {:name, "Image"},
      "Width" => 16,
      "Height" => 16,
      "ColorSpace" => {:name, "DeviceRGB"},
      "BitsPerComponent" => 8
    }

    {doc, img1} = Document.add_object(doc, Stream.new(raw_pixels, dictionary: image_dict))
    {doc, img2} = Document.add_object(doc, Stream.new(raw_pixels, dictionary: image_dict))
    {doc, img3} = Document.add_object(doc, Stream.new(raw_pixels, dictionary: image_dict))

    # Add orphan objects not referenced from Root or Info
    {doc, _orphan1} = Document.add_object(doc, %{"Orphan" => "unused-1"})
    {doc, _orphan2} = Document.add_object(doc, Stream.new(:binary.copy("ORPHAN", 40)))

    # Add 3 pages referencing the 3 identical image streams and having uncompressed text streams
    doc =
      Enum.reduce(Enum.with_index([img1, img2, img3], 1), doc, fn {img_ref, idx}, acc ->
        acc =
          PaperForge.add_page(acc, [size: :a4, origin: :top_left, margins: 48], fn page ->
            page
            |> Page.text(
              "Bloated Page #{idx} " <> String.duplicate("Padding ", 12),
              y: 72,
              width: Page.content_width(page),
              font: :helvetica,
              size: 12
            )
          end)

        # Attach the duplicate XObject reference onto the page's Resources
        {:ok, pages} = Graph.pages(acc)
        page_entry = List.last(pages)

        Document.update_object(acc, page_entry.reference, fn dict ->
          res = Graph.resolve!(acc, dict["Resources"]) || %{}
          xobjs = Graph.resolve!(acc, res["XObject"]) || %{}
          Map.put(dict, "Resources", Map.put(res, "XObject", Map.put(xobjs, "ImDup", img_ref)))
        end)
      end)

    doc
  end

  describe "optimize_with_report/2 and optimize/2" do
    test "compresses streams, deduplicates identical streams, and removes orphan objects" do
      doc = build_bloated_doc()

      assert {:ok, optimized, report} = Editor.optimize_with_report(doc)
      assert report.bytes_after < report.bytes_before
      assert report.deduplicated_streams >= 2
      assert report.compressed_streams > 0
      assert report.optimized_objects < report.original_objects

      pdf_bytes = PaperForge.to_binary(optimized)
      assert {:ok, parsed} = Parser.parse(pdf_bytes)
      assert Inspection.page_count(parsed) == 3

      pages_text = Inspection.extract_text(parsed, format: :pages)
      assert Enum.at(pages_text, 0).text =~ "Bloated Page 1"
      assert Enum.at(pages_text, 1).text =~ "Bloated Page 2"
      assert Enum.at(pages_text, 2).text =~ "Bloated Page 3"
    end

    test "optimize/2 accepts raw PDF binary and returns {:ok, document}" do
      raw_pdf = build_bloated_doc() |> PaperForge.to_binary()

      assert {:ok, optimized} = Editor.optimize(raw_pdf, compression_level: 9)
      assert %Document{} = optimized

      optimized_pdf = PaperForge.to_binary(optimized)
      assert byte_size(optimized_pdf) < byte_size(raw_pdf)
      assert {:ok, parsed} = Parser.parse(optimized_pdf)
      assert Inspection.page_count(parsed) == 3
    end

    test "respects feature toggle options" do
      doc = build_bloated_doc()

      assert {:ok, _doc, report} =
               Editor.optimize_with_report(doc,
                 deduplicate_streams: false,
                 compress_streams: false,
                 remove_orphans: false
               )

      assert report.deduplicated_streams == 0
      assert report.compressed_streams == 0
      assert report.optimized_objects == report.original_objects
    end

    test "rewrites all references to canonical stream ID and drops duplicates" do
      doc = build_bloated_doc()
      assert {:ok, optimized, report} = Editor.optimize_with_report(doc)
      assert report.deduplicated_streams >= 2

      {:ok, pages} = Graph.pages(optimized)

      im_refs =
        Enum.map(pages, fn p ->
          res = Graph.resolve!(optimized, p.dictionary["Resources"])
          res["XObject"]["ImDup"]
        end)

      assert [%Reference{} = r1, %Reference{} = r2, %Reference{} = r3] = im_refs
      assert r1 == r2
      assert r2 == r3
      assert Map.has_key?(optimized.objects, r1.object_id)
    end

    test "validates invalid options" do
      doc = build_four_page_doc()

      assert {:error, {:invalid_compression_level, 10}} =
               Editor.optimize(doc, compression_level: 10)

      assert {:error, {:unknown_options, [:bogus]}} = Editor.optimize(doc, bogus: true)
    end
  end

  describe "n_up/3" do
    test "2-up reduces 4 pages to 2 landscape pages and preserves all text" do
      doc = build_four_page_doc()
      assert {:ok, imposed} = Editor.n_up(doc, 2, border: true)

      pdf_bytes = PaperForge.to_binary(imposed)
      assert {:ok, parsed} = Parser.parse(pdf_bytes)
      assert Inspection.page_count(parsed) == 2

      pages = Graph.pages!(parsed)
      [bx0, by0, bx1, by1] = pages |> hd() |> Map.fetch!(:dictionary) |> Map.fetch!("MediaBox")
      assert bx1 - bx0 > by1 - by0

      text = Inspection.extract_text(parsed, format: :text)

      for idx <- 1..4 do
        assert text =~ "Original Page #{idx}"
        assert text =~ "Body marker #{idx * 111}"
      end
    end

    test "4-up reduces 4 pages to 1 portrait page and preserves all text" do
      raw_pdf = build_four_page_doc() |> PaperForge.to_binary()

      assert {:ok, imposed} =
               Editor.n_up(raw_pdf, 4, page_size: :letter, border: true)

      pdf_bytes = PaperForge.to_binary(imposed)
      assert {:ok, parsed} = Parser.parse(pdf_bytes)
      assert Inspection.page_count(parsed) == 1

      pages = Graph.pages!(parsed)
      [bx0, by0, bx1, by1] = pages |> hd() |> Map.fetch!(:dictionary) |> Map.fetch!("MediaBox")
      assert by1 - by0 > bx1 - bx0

      text = Inspection.extract_text(parsed, format: :text)

      for idx <- 1..4 do
        assert text =~ "Original Page #{idx}"
        assert text =~ "Body marker #{idx * 111}"
      end
    end

    test "explicit {2, 1} layout reduces 4 pages to 2 pages" do
      doc = build_four_page_doc()

      assert {:ok, imposed} =
               Editor.n_up(doc, {2, 1},
                 orientation: :landscape,
                 margin: 16,
                 gap: 8
               )

      pdf_bytes = PaperForge.to_binary(imposed)
      assert {:ok, parsed} = Parser.parse(pdf_bytes)
      assert Inspection.page_count(parsed) == 2

      text = Inspection.extract_text(parsed, format: :text)

      for idx <- 1..4 do
        assert text =~ "Original Page #{idx}"
      end
    end

    test "validates invalid layout and geometry options" do
      doc = build_four_page_doc()
      assert {:error, {:invalid_layout, 3}} = Editor.n_up(doc, 3)
      assert {:error, {:invalid_layout, {0, 2}}} = Editor.n_up(doc, {0, 2})
      assert {:error, :invalid_nup_geometry} = Editor.n_up(doc, 4, margin: 500)
      assert {:error, {:unknown_options, [:bad_opt]}} = Editor.n_up(doc, 2, bad_opt: 1)
    end
  end
end
