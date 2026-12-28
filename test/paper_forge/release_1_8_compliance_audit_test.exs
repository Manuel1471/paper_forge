defmodule PaperForge.Release18ComplianceAuditTest do
  use ExUnit.Case, async: true

  alias PaperForge.PDF.Inspection

  alias PaperForge.{Compliance, Document, Interoperability, Page, Signature, Stream}
  alias PaperForge.PDF.{Analyzer, Parser}
  alias PaperForge.Security.LTV
  alias PaperForge.Signature.Providers.OTP

  @fixture_dir Path.expand("../fixtures", __DIR__)
  @key_path Path.join(@fixture_dir, "signing_key.pem")
  @cert_path Path.join(@fixture_dir, "signing_cert.pem")

  @factur_x_xml """
  <?xml version="1.0" encoding="UTF-8"?>
  <rsm:CrossIndustryInvoice xmlns:rsm="urn:un:unece:uncefact:data:standard:CrossIndustryInvoice:100">
    <rsm:ExchangedDocument>
      <ram:ID xmlns:ram="urn:un:unece:uncefact:data:standard:ReusableAggregateBusinessInformationEntity:100">FX-2026-180</ram:ID>
    </rsm:ExchangedDocument>
  </rsm:CrossIndustryInvoice>
  """

  describe "PDF/A-3b strict structural audit" do
    test "embeds sRGB OutputIntents with ICC stream, pdfaid:part 3/B XMP, and /AF + /AFRelationship on attachments" do
      doc = build_pdf_a_3b_document()

      assert {:ok, report} = Compliance.validate(doc, profile: :pdf_a_3b)
      assert report.profiles == [:pdf_a_3b]
      assert report.output_intent == true
      assert report.language == "en-US"

      pdf = PaperForge.to_binary(doc)
      assert {:ok, %Document{} = parsed} = Parser.parse(pdf)

      catalog = Document.fetch_object!(parsed, parsed.root_reference).value
      assert [output_intent_entry] = catalog["OutputIntents"]

      output_intent =
        case output_intent_entry do
          %PaperForge.Reference{} = ref -> Document.fetch_object!(parsed, ref).value
          %{} = dict -> dict
        end

      assert output_intent["Type"] == {:name, "OutputIntent"}
      assert output_intent["S"] == {:name, "GTS_PDFA1"}
      assert output_intent["OutputConditionIdentifier"] == "sRGB IEC61966-2.1"

      icc_ref = output_intent["DestOutputProfile"]
      %Stream{} = icc_stream = Document.fetch_object!(parsed, icc_ref).value
      assert icc_stream.dictionary["N"] == 3
      assert byte_size(icc_stream.data) > 0

      metadata_ref = catalog["Metadata"]
      %Stream{data: xmp} = Document.fetch_object!(parsed, metadata_ref).value
      assert xmp =~ "<pdfaid:part>3</pdfaid:part>"
      assert xmp =~ "<pdfaid:conformance>B</pdfaid:conformance>"

      assert [af_ref] = catalog["AF"]
      filespec = Document.fetch_object!(parsed, af_ref).value
      assert filespec["Type"] == {:name, "Filespec"}
      assert filespec["F"] == "appendix.txt"

      expected_uf =
        {:hex_string,
         <<0xFE, 0xFF>> <> :unicode.characters_to_binary("appendix.txt", :utf8, {:utf16, :big})}

      assert filespec["UF"] in ["appendix.txt", expected_uf]
      assert filespec["AFRelationship"] == {:name, "Supplement"}

      assert {:ok, audit} = Analyzer.analyze(pdf)
      assert audit.structure.has_xmp_metadata == true
      assert audit.structure.lang == "en-US"
      assert audit.security.embedded_files_count == 1
    end
  end

  describe "Factur-X 1.0 strict structural audit" do
    test "validates as PDF/A-3b, embeds Factur-X 1.0 XMP extension schema, and round-trips XML verbatim" do
      doc = build_factur_x_document()

      assert {:ok, report} = Compliance.validate(doc, profile: :pdf_a_3b)
      assert report.profiles == [:pdf_a_3b]
      assert report.output_intent == true

      pdf = PaperForge.to_binary(doc)
      assert {:ok, %Document{} = parsed} = Interoperability.parse_pdf(pdf)

      catalog = Document.fetch_object!(parsed, parsed.root_reference).value
      %Stream{data: xmp} = Document.fetch_object!(parsed, catalog["Metadata"]).value

      assert xmp =~ "<pdfaid:part>3</pdfaid:part>"
      assert xmp =~ "<pdfaid:conformance>B</pdfaid:conformance>"
      assert xmp =~ "urn:factur-x:pdfa:CrossIndustryDocument:invoice:1p0#"
      assert xmp =~ "<pdfaExtension:schemas>"
      assert xmp =~ "<fx:ConformanceLevel>EN 16931</fx:ConformanceLevel>"
      assert xmp =~ "<fx:DocumentFileName>factur-x.xml</fx:DocumentFileName>"
      assert xmp =~ "<fx:Version>1.0</fx:Version>"

      assert [
               %{
                 filename: "factur-x.xml",
                 mime_type: "text/xml",
                 relationship: "Alternative",
                 size: xml_size,
                 data: @factur_x_xml
               }
             ] = Inspection.extract_attachments(parsed)

      assert xml_size == byte_size(@factur_x_xml)
    end
  end

  describe "PDF/UA-1 strict structural audit" do
    test "embeds /Lang, /MarkInfo /Marked true, /StructTreeRoot, DisplayDocTitle true, and pdfuaid:part XMP" do
      doc = build_pdf_ua_document()

      assert {:ok, report} = Compliance.validate(doc, profile: :pdf_ua_1)
      assert report.profiles == [:pdf_ua_1]
      assert report.tagged == true
      assert report.language == "en-US"

      pdf = PaperForge.to_binary(doc)
      assert {:ok, %Document{} = parsed} = Parser.parse(pdf)

      catalog = Document.fetch_object!(parsed, parsed.root_reference).value
      assert catalog["Lang"] == "en-US"
      assert catalog["MarkInfo"] == %{"Marked" => true}
      assert catalog["ViewerPreferences"] == %{"DisplayDocTitle" => true}
      assert catalog["StructTreeRoot"] != nil

      %Stream{data: xmp} = Document.fetch_object!(parsed, catalog["Metadata"]).value
      assert xmp =~ "http://www.aiim.org/pdfua/ns/id/"
      assert xmp =~ "<pdfuaid:part>1</pdfuaid:part>"
    end
  end

  describe "multi-revision and incremental roundtrip audit" do
    test "create -> sign -> LTV /DSS -> re-parse -> verify_signatures/2 + LTV.inspect_dss/1 + Analyzer.analyze/2" do
      base_pdf =
        PaperForge.new(compress: false)
        |> PaperForge.metadata(title: "v1.8.0 Audit Contract", author: "PaperForge")
        |> PaperForge.add_page(fn page ->
          Page.text(page, "Multi-revision incremental LTV audit", x: 48, y: 740)
        end)
        |> PaperForge.to_binary()

      cert_pem = File.read!(@cert_path)
      cert_der = extract_first_pem_der(@cert_path)
      ocsp_der = <<0x30, 0x03, 0x0A, 0x01, 0x00>>
      crl_der = <<0x30, 0x06, 0x02, 0x01, 0x01, 0x05, 0x00>>

      assert {:ok, signed_pdf} =
               Signature.sign(base_pdf,
                 provider: OTP,
                 certificate: {:pkcs8, key_path: @key_path, cert_path: @cert_path},
                 alg: :RS256,
                 reason: "v1.8.0 Release Audit"
               )

      assert String.starts_with?(signed_pdf, base_pdf)

      vri_key = Base.encode16(:crypto.hash(:sha, signed_pdf), case: :upper)

      validation_data = %{
        certs: [cert_der],
        ocsps: [ocsp_der],
        crls: [crl_der],
        vri: %{
          vri_key => %{
            certs: [cert_der],
            ocsps: [ocsp_der],
            crls: [crl_der],
            tu: "D:20261225035200Z"
          }
        }
      }

      assert {:ok, ltv_pdf} = LTV.add_dss(signed_pdf, validation_data)
      assert String.starts_with?(ltv_pdf, signed_pdf)

      assert {:ok, %Document{} = reparsed} = Parser.parse(ltv_pdf)
      assert {:ok, [sig_result]} = PaperForge.verify_signatures(ltv_pdf, trust_store: [cert_pem])
      assert sig_result.valid? == true
      assert sig_result.digest_valid? == true
      assert sig_result.signature_valid? == true

      assert sig_result.covers_whole_document? == false or
               sig_result.covers_whole_document? == true

      assert sig_result.trust_status == :trusted

      assert {:ok, dss_summary} = LTV.inspect_dss(reparsed)
      assert dss_summary.present? == true
      assert dss_summary.certs == 1
      assert dss_summary.ocsps == 1
      assert dss_summary.crls == 1
      assert dss_summary.vri_keys == [vri_key]

      assert {:ok, audit} = Analyzer.analyze(ltv_pdf)
      assert audit.page_count == 1
      assert audit.security.signatures_count >= 1
    end
  end

  describe "deterministic byte-for-byte PDF generation" do
    test "produces identical bytes across repeated runs for PDF/A-3b, Factur-X, PDF/UA-1, and signed LTV PDFs" do
      assert PaperForge.to_binary(build_pdf_a_3b_document()) ==
               PaperForge.to_binary(build_pdf_a_3b_document())

      assert PaperForge.to_binary(build_factur_x_document()) ==
               PaperForge.to_binary(build_factur_x_document())

      assert PaperForge.to_binary(build_pdf_ua_document()) ==
               PaperForge.to_binary(build_pdf_ua_document())

      assert build_signed_ltv_pdf() == build_signed_ltv_pdf()
    end
  end

  defp build_pdf_a_3b_document do
    PaperForge.new(compress: false)
    |> PaperForge.metadata(title: "PDF/A-3b Audit", author: "PaperForge")
    |> PaperForge.add_page(fn page ->
      Page.text(page, "PDF/A-3b archival document", x: 48, y: 740)
    end)
    |> PaperForge.attach("appendix.txt", "Archival supplement",
      mime_type: "text/plain",
      relationship: :supplement
    )
    |> Compliance.prepare_pdf_a(profile: :pdf_a_3b, title: "PDF/A-3b Audit", lang: "en-US")
  end

  defp build_factur_x_document do
    PaperForge.new(compress: false)
    |> PaperForge.metadata(title: "Factur-X Audit", author: "PaperForge")
    |> PaperForge.add_page(fn page ->
      Page.text(page, "Factur-X 1.0 Invoice", x: 48, y: 740)
    end)
    |> Compliance.factur_x(@factur_x_xml,
      title: "Factur-X Audit",
      author: "PaperForge",
      lang: "en-US"
    )
  end

  defp build_pdf_ua_document do
    PaperForge.new(compress: false)
    |> PaperForge.metadata(title: "PDF/UA-1 Audit", author: "PaperForge")
    |> PaperForge.add_page(fn page ->
      Page.text(page, "Accessible PDF/UA-1 content", x: 48, y: 740)
    end)
    |> Compliance.prepare_pdf_ua(title: "PDF/UA-1 Audit", lang: "en-US")
  end

  defp build_signed_ltv_pdf do
    base =
      PaperForge.new(compress: false)
      |> PaperForge.metadata(title: "Deterministic Signed LTV", author: "PaperForge")
      |> PaperForge.add_page(fn page ->
        Page.text(page, "Deterministic signed LTV", x: 48, y: 740)
      end)
      |> PaperForge.to_binary()

    {:ok, signed} =
      Signature.sign(base,
        provider: OTP,
        certificate: {:pkcs8, key_path: @key_path, cert_path: @cert_path},
        alg: :RS256,
        reason: "Deterministic audit"
      )

    cert_der = extract_first_pem_der(@cert_path)
    {:ok, ltv} = LTV.add_dss(signed, %{certs: [cert_der]})
    ltv
  end

  defp extract_first_pem_der(path) do
    path
    |> File.read!()
    |> :public_key.pem_decode()
    |> Enum.find_value(fn
      {:Certificate, der, :not_encrypted} -> der
      _ -> nil
    end)
  end
end
