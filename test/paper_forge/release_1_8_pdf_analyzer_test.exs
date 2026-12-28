defmodule PaperForge.Release18PDFAnalyzerTest do
  use ExUnit.Case, async: true

  alias PaperForge.{Document, Object, Reference, Stream, Writer}
  alias PaperForge.PDF.Analyzer

  defp build_base_doc do
    doc = Document.new()
    # Add a default page 1 (Letter: 612 x 792) with Helvetica font and content
    font_ref = Reference.new(100)
    content_ref = Reference.new(101)
    page_ref = Reference.new(102)

    doc =
      doc
      |> put_obj(100, %{
        "Type" => {:name, "Font"},
        "Subtype" => {:name, "Type1"},
        "BaseFont" => {:name, "Helvetica"},
        "Encoding" => {:name, "WinAnsiEncoding"}
      })
      |> put_obj(
        101,
        Stream.new("BT /F1 12 Tf 72 720 Td (Hello PaperForge World) Tj ET")
      )
      |> put_obj(102, %{
        "Type" => {:name, "Page"},
        "Parent" => doc.pages_reference,
        "MediaBox" => [0, 0, 612, 792],
        "Resources" => %{"Font" => %{"F1" => font_ref}},
        "Contents" => content_ref
      })
      |> attach_pages([page_ref])

    doc
  end

  defp put_obj(doc, id, value) do
    objects = Map.put(doc.objects, id, Object.new(id, value))
    next_id = max(doc.next_object_id, id + 1)
    %{doc | objects: objects, next_object_id: next_id}
  end

  defp attach_pages(doc, page_refs) do
    Document.update_object(doc, doc.pages_reference, fn pages_dict ->
      pages_dict
      |> Map.put("Kids", page_refs)
      |> Map.put("Count", length(page_refs))
    end)
  end

  describe "analyze/2 and analyze!/2" do
    test "audits pages, paper sizes, rotations, and orientations" do
      doc = Document.new()
      p1_ref = Reference.new(10)
      p2_ref = Reference.new(11)
      p3_ref = Reference.new(12)
      p4_ref = Reference.new(13)

      doc =
        doc
        |> put_obj(10, %{
          "Type" => {:name, "Page"},
          "Parent" => doc.pages_reference,
          "MediaBox" => [0, 0, 595.28, 841.89],
          "CropBox" => [10, 10, 585, 831],
          "Rotate" => 90
        })
        |> put_obj(11, %{
          "Type" => {:name, "Page"},
          "Parent" => doc.pages_reference,
          "MediaBox" => [0, 0, 612, 792]
        })
        |> put_obj(12, %{
          "Type" => {:name, "Page"},
          "Parent" => doc.pages_reference,
          "MediaBox" => [0, 0, 400, 400]
        })
        |> put_obj(13, %{
          "Type" => {:name, "Page"},
          "Parent" => doc.pages_reference,
          "MediaBox" => [0, 0, 792, 1224]
        })
        |> attach_pages([p1_ref, p2_ref, p3_ref, p4_ref])

      assert {:ok, report} = Analyzer.analyze(doc)
      assert report.pdf_version == doc.pdf_version
      assert report.page_count == 4

      [p1, p2, p3, p4] = report.pages

      assert p1.number == 1
      assert p1.rotation == 90
      assert_in_delta p1.width, 841.89, 0.01
      assert_in_delta p1.height, 595.28, 0.01
      assert p1.orientation == :landscape
      assert p1.paper_size == :a4
      assert p1.crop_box == [10, 10, 585, 831]

      assert p2.paper_size == :letter
      assert p2.orientation == :portrait

      assert p3.paper_size == :custom
      assert p3.orientation == :square

      assert p4.paper_size == :tabloid
      assert p4.orientation == :portrait

      # Deterministic output
      assert report == Analyzer.analyze!(doc)
    end

    test "deduplicates fonts and detects embedded and subset fonts" do
      doc = Document.new()
      font1_ref = Reference.new(20)
      font2_ref = Reference.new(21)
      desc_ref = Reference.new(22)
      font_stream_ref = Reference.new(23)
      cid_ref = Reference.new(24)
      p1_ref = Reference.new(25)
      p2_ref = Reference.new(26)

      doc =
        doc
        |> put_obj(20, %{
          "Type" => {:name, "Font"},
          "Subtype" => {:name, "Type1"},
          "BaseFont" => {:name, "Helvetica"},
          "Encoding" => {:name, "WinAnsiEncoding"}
        })
        |> put_obj(23, Stream.new("dummy-ttf-bytes", filters: [:flate]))
        |> put_obj(22, %{
          "Type" => {:name, "FontDescriptor"},
          "FontName" => {:name, "ABCDEF+Roboto-Regular"},
          "FontFile2" => font_stream_ref
        })
        |> put_obj(24, %{
          "Type" => {:name, "Font"},
          "Subtype" => {:name, "CIDFontType2"},
          "BaseFont" => {:name, "ABCDEF+Roboto-Regular"},
          "FontDescriptor" => desc_ref
        })
        |> put_obj(21, %{
          "Type" => {:name, "Font"},
          "Subtype" => {:name, "Type0"},
          "BaseFont" => {:name, "ABCDEF+Roboto-Regular"},
          "Encoding" => {:name, "Identity-H"},
          "DescendantFonts" => [cid_ref]
        })
        |> put_obj(25, %{
          "Type" => {:name, "Page"},
          "Parent" => doc.pages_reference,
          "MediaBox" => [0, 0, 612, 792],
          "Resources" => %{"Font" => %{"F1" => font1_ref, "F2" => font2_ref}}
        })
        |> put_obj(26, %{
          "Type" => {:name, "Page"},
          "Parent" => doc.pages_reference,
          "MediaBox" => [0, 0, 612, 792],
          "Resources" => %{"Font" => %{"F1" => font1_ref}}
        })
        |> attach_pages([p1_ref, p2_ref])

      assert {:ok, report} = Analyzer.analyze(doc)
      assert length(report.fonts) == 2

      roboto = Enum.find(report.fonts, &(&1.base_font == "ABCDEF+Roboto-Regular"))
      assert roboto.subtype == "Type0"
      assert roboto.embedded == true
      assert roboto.subset == true
      assert roboto.encoding == "Identity-H"
      assert roboto.pages == [1]

      helv = Enum.find(report.fonts, &(&1.base_font == "Helvetica"))
      assert helv.subtype == "Type1"
      assert helv.embedded == false
      assert helv.subset == false
      assert helv.pages == [1, 2]
    end

    test "audits security risks, orphan objects, structure, and size breakdown" do
      doc = build_base_doc()

      js_action_ref = Reference.new(200)
      launch_ref = Reference.new(201)
      link_ref = Reference.new(202)
      orphan_ref_id = 203
      struct_ref = Reference.new(204)
      meta_ref = Reference.new(205)

      doc =
        doc
        |> put_obj(200, %{"S" => {:name, "JavaScript"}, "JS" => "app.alert('hi')"})
        |> put_obj(201, %{"S" => {:name, "Launch"}, "F" => "calc.exe"})
        |> put_obj(202, %{
          "Type" => {:name, "Annot"},
          "Subtype" => {:name, "Link"},
          "Rect" => [10, 10, 100, 30],
          "A" => %{"S" => {:name, "URI"}, "URI" => "https://example.com"},
          "AA" => %{"E" => launch_ref}
        })
        |> put_obj(orphan_ref_id, %{"Unused" => true})
        |> put_obj(204, %{"Type" => {:name, "StructTreeRoot"}})
        |> put_obj(205, Stream.new("<xmp/>", dictionary: %{"Type" => {:name, "Metadata"}}))
        |> Document.update_object(doc.root_reference, fn cat ->
          cat
          |> Map.put("OpenAction", js_action_ref)
          |> Map.put("StructTreeRoot", struct_ref)
          |> Map.put("Metadata", meta_ref)
          |> Map.put("Lang", "en-US")
        end)
        |> Document.update_object(Reference.new(102), fn page ->
          Map.put(page, "Annots", [link_ref])
        end)

      assert {:ok, report} = Analyzer.analyze(doc)

      sec = report.security
      assert sec.encrypted == false
      assert sec.algorithm == :none
      assert sec.has_javascript == true
      assert sec.has_open_action == true
      assert sec.has_additional_actions == true
      assert sec.has_launch_actions == true
      assert sec.external_links_count == 1
      assert :javascript in sec.risk_flags
      assert :open_action in sec.risk_flags
      assert :launch_action in sec.risk_flags
      assert :additional_actions in sec.risk_flags
      assert :external_links in sec.risk_flags
      assert :unencrypted in sec.risk_flags

      st = report.structure
      assert st.total_objects == map_size(doc.objects)
      assert st.orphan_objects >= 1
      assert st.tagged == true
      assert st.lang == "en-US"
      assert st.has_xmp_metadata == true
      assert st.size_breakdown.content_streams > 0
      assert st.size_breakdown.metadata > 0
      assert :unembedded_fonts in st.optimization_hints
      assert :orphan_objects_present in st.optimization_hints
      assert :uncompressed_content_streams in st.optimization_hints
    end

    test "parses raw PDF binary including encrypted PDFs with password option" do
      doc = build_base_doc()
      pdf_binary = Writer.to_binary(doc)

      assert {:ok, report} = Analyzer.analyze(pdf_binary)
      assert report.page_count == 1
      assert report.security.encrypted == false

      # Encrypted PDF
      enc_binary =
        Writer.to_binary(doc,
          security: [user_password: "secret", owner_password: "owner", algorithm: :aes_256]
        )

      assert {:error, :password_required} = Analyzer.analyze(enc_binary)
      assert {:ok, enc_report} = Analyzer.analyze(enc_binary, password: "secret")
      assert enc_report.security.encrypted == true
      assert enc_report.security.algorithm == :aes_256
      refute :unencrypted in enc_report.security.risk_flags
    end
  end

  describe "extract_images/2" do
    test "extracts JPEG and FlateDecode images with SMask alpha and supports pages filter" do
      doc = Document.new()
      jpeg_bytes = <<0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, "JFIF", 0xFF, 0xD9>>
      raw_rgb = <<255, 0, 0, 0, 255, 0>>
      compressed_rgb = :zlib.compress(raw_rgb)
      raw_alpha = <<128, 255>>
      compressed_alpha = :zlib.compress(raw_alpha)

      jpeg_ref = Reference.new(30)
      smask_ref = Reference.new(31)
      rgb_ref = Reference.new(32)
      p1_ref = Reference.new(33)
      p2_ref = Reference.new(34)

      doc =
        doc
        |> put_obj(
          30,
          Stream.new(jpeg_bytes,
            dictionary: %{
              "Type" => {:name, "XObject"},
              "Subtype" => {:name, "Image"},
              "Width" => 10,
              "Height" => 10,
              "ColorSpace" => {:name, "DeviceRGB"},
              "BitsPerComponent" => 8,
              "Filter" => {:name, "DCTDecode"}
            }
          )
        )
        |> put_obj(
          31,
          Stream.new(compressed_alpha,
            dictionary: %{
              "Type" => {:name, "XObject"},
              "Subtype" => {:name, "Image"},
              "Width" => 2,
              "Height" => 1,
              "ColorSpace" => {:name, "DeviceGray"},
              "BitsPerComponent" => 8,
              "Filter" => {:name, "FlateDecode"}
            }
          )
        )
        |> put_obj(
          32,
          Stream.new(compressed_rgb,
            dictionary: %{
              "Type" => {:name, "XObject"},
              "Subtype" => {:name, "Image"},
              "Width" => 2,
              "Height" => 1,
              "ColorSpace" => {:name, "DeviceRGB"},
              "BitsPerComponent" => 8,
              "Filter" => {:name, "FlateDecode"},
              "SMask" => smask_ref
            }
          )
        )
        |> put_obj(33, %{
          "Type" => {:name, "Page"},
          "Parent" => doc.pages_reference,
          "MediaBox" => [0, 0, 612, 792],
          "Resources" => %{"XObject" => %{"Im1" => jpeg_ref}}
        })
        |> put_obj(34, %{
          "Type" => {:name, "Page"},
          "Parent" => doc.pages_reference,
          "MediaBox" => [0, 0, 612, 792],
          "Resources" => %{"XObject" => %{"Im2" => rgb_ref, "Im1" => jpeg_ref}}
        })
        |> attach_pages([p1_ref, p2_ref])

      assert {:ok, all_images} = Analyzer.extract_images(doc)
      assert length(all_images) == 3

      [img1 | _] = all_images
      assert img1.page == 1
      assert img1.name == "Im1"
      assert img1.format == :jpeg
      assert img1.data == jpeg_bytes
      assert img1.alpha == nil

      rgb_img = Enum.find(all_images, &(&1.name == "Im2"))
      assert rgb_img.page == 2
      assert rgb_img.format == :raw_rgb
      assert rgb_img.data == raw_rgb
      assert rgb_img.alpha == raw_alpha

      assert {:ok, page2_images} = Analyzer.extract_images(doc, pages: [2])
      assert length(page2_images) == 2
      assert Enum.all?(page2_images, &(&1.page == 2))

      # Also verify image inventory in analyze/2 deduplicates Im1 across pages 1 and 2
      assert {:ok, report} = Analyzer.analyze(doc)
      im1_inv = Enum.find(report.images, &(&1.object_id == 30))
      assert im1_inv.pages == [1, 2]
      assert im1_inv.has_alpha == false
      im2_inv = Enum.find(report.images, &(&1.object_id == 32))
      assert im2_inv.has_alpha == true
    end
  end

  describe "extract_links/2" do
    test "extracts URI, GoTo, Named, and unknown link annotations" do
      doc = build_base_doc()

      uri_ref = Reference.new(110)
      goto_ref = Reference.new(111)
      named_ref = Reference.new(112)
      direct_dest_ref = Reference.new(113)
      unknown_ref = Reference.new(114)

      doc =
        doc
        |> put_obj(110, %{
          "Type" => {:name, "Annot"},
          "Subtype" => {:name, "Link"},
          "Rect" => [10, 20, 100, 40],
          "A" => %{"S" => {:name, "URI"}, "URI" => "https://paperforge.dev"}
        })
        |> put_obj(111, %{
          "Type" => {:name, "Annot"},
          "Subtype" => {:name, "Link"},
          "Rect" => [10, 50, 100, 70],
          "A" => %{"S" => {:name, "GoTo"}, "D" => "section-2"}
        })
        |> put_obj(112, %{
          "Type" => {:name, "Annot"},
          "Subtype" => {:name, "Link"},
          "Rect" => [10, 80, 100, 100],
          "A" => %{"S" => {:name, "Named"}, "N" => {:name, "NextPage"}}
        })
        |> put_obj(113, %{
          "Type" => {:name, "Annot"},
          "Subtype" => {:name, "Link"},
          "Rect" => [10, 110, 100, 130],
          "Dest" => [Reference.new(102), {:name, "Fit"}]
        })
        |> put_obj(114, %{
          "Type" => {:name, "Annot"},
          "Subtype" => {:name, "Link"},
          "Rect" => [10, 140, 100, 160]
        })
        |> Document.update_object(Reference.new(102), fn page ->
          Map.put(page, "Annots", [uri_ref, goto_ref, named_ref, direct_dest_ref, unknown_ref])
        end)

      assert {:ok, links} = Analyzer.extract_links(doc)
      assert length(links) == 5

      assert Enum.at(links, 0) == %{
               page: 1,
               type: :uri,
               uri: "https://paperforge.dev",
               destination: nil,
               rect: [10, 20, 100, 40]
             }

      assert Enum.at(links, 1) == %{
               page: 1,
               type: :goto,
               uri: nil,
               destination: "section-2",
               rect: [10, 50, 100, 70]
             }

      assert Enum.at(links, 2) == %{
               page: 1,
               type: :named,
               uri: nil,
               destination: "NextPage",
               rect: [10, 80, 100, 100]
             }

      assert Enum.at(links, 3) == %{
               page: 1,
               type: :goto,
               uri: nil,
               destination: [{:page_ref, 102}, "Fit"],
               rect: [10, 110, 100, 130]
             }

      assert Enum.at(links, 4) == %{
               page: 1,
               type: :unknown,
               uri: nil,
               destination: nil,
               rect: [10, 140, 100, 160]
             }
    end
  end

  describe "search_text/3" do
    test "searches literal strings (case-insensitive default and case-sensitive) and regexes with coordinates" do
      doc = build_base_doc()

      assert {:ok, matches} = Analyzer.search_text(doc, "paperforge")
      assert [match] = matches
      assert match.page == 1
      assert match.match == "PaperForge"
      assert match.context == "Hello PaperForge World"
      assert match.x == 72.0
      assert match.y == 720.0
      assert match.font_size == 12.0

      assert {:ok, []} = Analyzer.search_text(doc, "paperforge", case_sensitive: true)
      assert {:ok, [_]} = Analyzer.search_text(doc, "PaperForge", case_sensitive: true)

      assert {:ok, [regex_match]} = Analyzer.search_text(doc, ~r/Paper\w+/)
      assert regex_match.match == "PaperForge"
    end

    test "returns error on invalid query or invalid source" do
      doc = build_base_doc()
      assert {:error, :invalid_query} = Analyzer.search_text(doc, "")
      assert {:error, :invalid_query} = Analyzer.search_text(doc, 123)
      assert {:error, :invalid_source} = Analyzer.analyze(:not_a_pdf)
    end
  end
end
