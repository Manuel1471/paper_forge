defmodule PaperForge.Release17ComplianceTest do
  use ExUnit.Case, async: true

  alias PaperForge.PDF.Inspection

  alias PaperForge.Compliance
  alias PaperForge.Document
  alias PaperForge.Interoperability
  alias PaperForge.Page

  @sample_factur_x_xml """
  <?xml version="1.0" encoding="UTF-8"?>
  <rsm:CrossIndustryInvoice xmlns:rsm="urn:un:unece:uncefact:data:standard:CrossIndustryInvoice:100">
    <rsm:ExchangedDocument>
      <ram:ID xmlns:ram="urn:un:unece:uncefact:data:standard:ReusableAggregateBusinessInformationEntity:100">INV-2026-001</ram:ID>
    </rsm:ExchangedDocument>
  </rsm:CrossIndustryInvoice>
  """

  describe "Factur-X / ZUGFeRD (Compliance.factur_x/3)" do
    test "attaches factur-x.xml with /AFRelationship /Alternative, embeds Factur-X XMP, passes PDF/A-3b validation, and round-trips XML" do
      document =
        base_document()
        |> Compliance.factur_x(@sample_factur_x_xml,
          title: "Invoice INV-2026-001",
          author: "PaperForge Billing",
          lang: "en-US"
        )

      assert {:ok, report} = Compliance.validate(document, profile: :pdf_a_3b)
      assert report.profiles == [:pdf_a_3b]
      assert report.output_intent
      assert report.language == "en-US"

      pdf = PaperForge.to_binary(document)
      assert pdf =~ "/AFRelationship /Alternative"
      assert pdf =~ "urn:factur-x:pdfa:CrossIndustryDocument:invoice:1p0#"
      assert pdf =~ "<fx:DocumentType>INVOICE</fx:DocumentType>"
      assert pdf =~ "<fx:DocumentFileName>factur-x.xml</fx:DocumentFileName>"
      assert pdf =~ "<fx:Version>1.0</fx:Version>"
      assert pdf =~ "<fx:ConformanceLevel>EN 16931</fx:ConformanceLevel>"
      assert pdf =~ "<pdfaExtension:schemas>"
      assert pdf =~ "<pdfaid:part>3</pdfaid:part><pdfaid:conformance>B</pdfaid:conformance>"
      assert pdf =~ "sRGB IEC61966-2.1"

      assert {:ok, parsed} = Interoperability.parse_pdf(pdf)

      assert [
               %{
                 filename: "factur-x.xml",
                 mime_type: "text/xml",
                 relationship: "Alternative",
                 size: size,
                 data: @sample_factur_x_xml
               }
             ] = Inspection.extract_attachments(parsed)

      assert size == byte_size(@sample_factur_x_xml)
    end

    test "supports all Factur-X conformance levels and custom options" do
      levels = [
        {:minimum, "MINIMUM"},
        {:basic_wl, "BASIC WL"},
        {:basic, "BASIC"},
        {:en16931, "EN 16931"},
        {:extended, "EXTENDED"}
      ]

      for {level, expected_label} <- levels do
        doc =
          base_document()
          |> Compliance.factur_x(@sample_factur_x_xml,
            filename: "zugferd-invoice.xml",
            conformance_level: level,
            version: "1.0",
            relationship: :data,
            description: "ZUGFeRD 2.x invoice XML"
          )

        assert {:ok, _report} = Compliance.validate(doc, profile: :pdf_a_3b)
        pdf = PaperForge.to_binary(doc)
        assert pdf =~ "<fx:ConformanceLevel>#{expected_label}</fx:ConformanceLevel>"
        assert pdf =~ "<fx:DocumentFileName>zugferd-invoice.xml</fx:DocumentFileName>"
        assert pdf =~ "/AFRelationship /Data"
      end
    end

    test "raises ArgumentError on empty XML, invalid conformance_level, or invalid relationship" do
      doc = base_document()

      assert_raise ArgumentError, ~r/non-empty binary/, fn ->
        Compliance.factur_x(doc, "")
      end

      assert_raise ArgumentError, ~r/non-empty binary/, fn ->
        Compliance.factur_x(doc, "   \n  ")
      end

      invalid_xml = List.first([nil])

      assert_raise ArgumentError, ~r/non-empty binary/, fn ->
        Compliance.factur_x(doc, invalid_xml)
      end

      assert_raise ArgumentError, ~r/invalid Factur-X conformance level/, fn ->
        Compliance.factur_x(doc, @sample_factur_x_xml, conformance_level: :unknown_profile)
      end

      assert_raise ArgumentError, ~r/invalid Factur-X relationship/, fn ->
        Compliance.factur_x(doc, @sample_factur_x_xml, relationship: :supplement)
      end

      assert_raise ArgumentError, ~r/unsupported Factur-X options/, fn ->
        Compliance.factur_x(doc, @sample_factur_x_xml, unsupported_key: true)
      end
    end
  end

  describe "PDF/UA-1 accessibility (Compliance.prepare_pdf_ua/2 & validate/2)" do
    test "prepare_pdf_ua/2 produces a document passing validate(doc, profile: :pdf_ua_1)" do
      document =
        PaperForge.new(compress: false)
        |> PaperForge.add_page(fn page ->
          Page.text(page, "Accessible statement", x: 50, y: 700)
        end)
        |> Compliance.prepare_pdf_ua(title: "Accessible Statement", lang: "en-US")

      assert {:ok, report} = Compliance.validate(document, profile: :pdf_ua_1)
      assert report.profiles == [:pdf_ua_1]
      assert report.tagged
      assert report.language == "en-US"

      pdf = PaperForge.to_binary(document)
      assert pdf =~ "/Lang (en-US)"
      assert pdf =~ "/Marked true"
      assert pdf =~ "/DisplayDocTitle true"
      assert pdf =~ "/StructTreeRoot"
      assert pdf =~ "http://www.aiim.org/pdfua/ns/id/"
      assert pdf =~ "<pdfuaid:part>1</pdfuaid:part>"
    end

    test "prepare_pdf_ua/2 defaults /Lang to en and preserves existing /Title" do
      document =
        base_document()
        |> Compliance.prepare_pdf_ua()

      assert {:ok, report} = Compliance.validate(document, profile: :pdf_ua_1)
      assert report.language == "en"
      assert Inspection.metadata(document)["Title"] == "Invoice 2026-001"
    end

    test "validate(doc, profile: :pdf_ua_1) flags missing /Lang, missing /Title, and missing DisplayDocTitle" do
      prepared =
        base_document()
        |> Compliance.prepare_pdf_ua(lang: "en")

      missing_lang =
        Document.update_object(prepared, prepared.root_reference, &Map.delete(&1, "Lang"))

      assert {:error, lang_issues} = Compliance.validate(missing_lang, profile: :pdf_ua_1)
      assert Enum.any?(lang_issues, &(&1.code == :language_missing and &1.path == "catalog.Lang"))

      missing_title =
        Document.update_object(prepared, prepared.info_reference, &Map.delete(&1, "Title"))

      assert {:error, title_issues} = Compliance.validate(missing_title, profile: :pdf_ua_1)

      assert Enum.any?(
               title_issues,
               &(&1.code == :title_missing and &1.path == "document.info.Title")
             )

      missing_display_title =
        Document.update_object(
          prepared,
          prepared.root_reference,
          &Map.put(&1, "ViewerPreferences", %{"DisplayDocTitle" => false})
        )

      assert {:error, pref_issues} =
               Compliance.validate(missing_display_title, profile: :pdf_ua_1)

      assert Enum.any?(
               pref_issues,
               &(&1.code == :display_doc_title_missing and
                   &1.path == "catalog.ViewerPreferences.DisplayDocTitle")
             )
    end

    test "validate(doc, profile: :pdf_ua_1) flags Figure structure elements lacking /Alt and passes when /Alt is present" do
      base =
        base_document()
        |> Compliance.prepare_pdf_ua(lang: "en")

      doc_without_alt = add_figure_struct_elem(base, nil)

      assert {:error, issues} = Compliance.validate(doc_without_alt, profile: :pdf_ua_1)

      assert Enum.any?(
               issues,
               &(&1.code == :figure_alt_missing and &1.path == "catalog.StructTreeRoot.Figure")
             )

      doc_with_empty_alt = add_figure_struct_elem(base, "   ")

      assert {:error, empty_issues} = Compliance.validate(doc_with_empty_alt, profile: :pdf_ua_1)
      assert Enum.any?(empty_issues, &(&1.code == :figure_alt_missing))

      doc_with_alt = add_figure_struct_elem(base, "Company logo")
      assert {:ok, _report} = Compliance.validate(doc_with_alt, profile: :pdf_ua_1)

      # Re-running prepare_pdf_ua/2 preserves existing /StructTreeRoot (including Figure elements)
      reprepared = Compliance.prepare_pdf_ua(doc_without_alt, lang: "en")
      assert {:error, preserved_issues} = Compliance.validate(reprepared, profile: :pdf_ua_1)
      assert Enum.any?(preserved_issues, &(&1.code == :figure_alt_missing))
    end
  end

  describe "PDF/A preparation (Compliance.prepare_pdf_a/2)" do
    test "prepares PDF/A-3b with built-in sRGB ICC profile by default" do
      document =
        base_document()
        |> Compliance.prepare_pdf_a()

      assert {:ok, report} = Compliance.validate(document, profile: :pdf_a_3b)
      assert report.output_intent
    end
  end

  defp base_document do
    PaperForge.new(compress: false)
    |> PaperForge.metadata(title: "Invoice 2026-001", author: "PaperForge")
    |> PaperForge.add_page(fn page ->
      Page.text(page, "Invoice total: EUR 120.00", x: 50, y: 700)
    end)
  end

  defp add_figure_struct_elem(document, alt_text) do
    catalog = Document.fetch_object!(document, document.root_reference).value
    struct_root_ref = catalog["StructTreeRoot"]
    struct_root = Document.fetch_object!(document, struct_root_ref).value
    [doc_elem_ref | _] = struct_root["K"]

    figure_dict =
      %{
        "Type" => {:name, "StructElem"},
        "S" => {:name, "Figure"},
        "P" => doc_elem_ref
      }
      |> then(fn dict ->
        if is_nil(alt_text), do: dict, else: Map.put(dict, "Alt", alt_text)
      end)

    {document, figure_ref} = Document.add_object(document, figure_dict)

    Document.update_object(document, doc_elem_ref, fn elem ->
      Map.update(elem, "K", [figure_ref], fn kids -> List.wrap(kids) ++ [figure_ref] end)
    end)
  end
end
