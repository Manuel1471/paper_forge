# Exports compliance & signature artifacts for external validation (qpdf, poppler, pyHanko, veraPDF)
alias PaperForge.{Color, Compliance, Flow, Page, Signature, Theme}
alias PaperForge.Signature.Providers.OTP

out_dir =
  case System.argv() do
    [dir | _] -> dir
    _ -> "tmp/external_validation"
  end

File.mkdir_p!(out_dir)

fixture_dir = Path.expand("../fixtures", __DIR__)
key_path = Path.join(fixture_dir, "signing_key.pem")
cert_path = Path.join(fixture_dir, "signing_cert.pem")
font_path = Path.join([fixture_dir, "fonts", "SFNSMono.ttf"])
File.cp!(cert_path, Path.join(out_dir, "signing_cert.pem"))

embedded_theme =
  Theme.extend(:corporate, typography: %{body_font: :embedded, heading_font: :embedded})

# 1. PDF/A-3b with sRGB ICC profile, XMP metadata, embedded TTF font, and /AF attachment
pdf_a_doc =
  PaperForge.new(compress: true)
  |> PaperForge.register_font(:embedded, path: font_path)
  |> PaperForge.default_font(:embedded)
  |> PaperForge.metadata(
    title: "PaperForge PDF/A-3b External Validation",
    author: "PaperForge CI",
    subject: "PDF/A-3b"
  )
  |> PaperForge.add_page(fn page ->
    page
    |> Page.text("PaperForge PDF/A-3b Compliance Artifact", x: 54, y: 740, size: 16)
    |> Page.text("Generated in pure Elixir/OTP for external structural validation.",
      x: 54,
      y: 716,
      size: 11
    )
  end)
  |> PaperForge.attach("appendix.txt", "Supporting attachment payload.",
    mime_type: "text/plain",
    relationship: :supplement,
    description: "Supplemental data"
  )
  |> Compliance.prepare_pdf_a(
    profile: :pdf_a_3b,
    title: "PaperForge PDF/A-3b External Validation",
    lang: "en-US"
  )

{:ok, _} = Compliance.validate(pdf_a_doc, profile: :pdf_a_3b)
File.write!(Path.join(out_dir, "pdf_a_3b.pdf"), PaperForge.to_binary(pdf_a_doc))

# 2. PDF/UA-1 with automatic Flow tagging (auto_tag: true) and embedded TTF font
{pdf_ua_doc, _report} =
  PaperForge.new(compress: true, theme: embedded_theme)
  |> PaperForge.register_font(:embedded, path: font_path)
  |> PaperForge.default_font(:embedded)
  |> PaperForge.metadata(title: "PaperForge PDF/UA-1 External Validation")
  |> PaperForge.layout(
    fn flow ->
      flow
      |> Flow.heading("Accessible Report", level: 1, size: 18, font: :embedded)
      |> Flow.paragraph("Automatically tagged from PaperForge.Flow with auto_tag: true.",
        font: :embedded
      )
      |> Flow.list(["Semantic headings", "Tagged lists", "Accessible tables"], font: :embedded)
      |> Flow.table(
        ["Check", "Result"],
        [["Structure Tree", "Present"], ["Language", "en-US"]],
        font: :embedded,
        header_font: :embedded
      )
    end,
    auto_tag: true
  )

pdf_ua_doc =
  Compliance.prepare_pdf_ua(pdf_ua_doc,
    title: "PaperForge PDF/UA-1 External Validation",
    lang: "en-US"
  )

File.write!(Path.join(out_dir, "pdf_ua_1.pdf"), PaperForge.to_binary(pdf_ua_doc))

# 3. Factur-X / ZUGFeRD hybrid invoice (valid Factur-X 1.0 Minimum CII XML)
factur_x_xml = """
<?xml version="1.0" encoding="UTF-8"?>
<rsm:CrossIndustryInvoice
  xmlns:rsm="urn:un:unece:uncefact:data:standard:CrossIndustryInvoice:100"
  xmlns:ram="urn:un:unece:uncefact:data:standard:ReusableAggregateBusinessInformationEntity:100"
  xmlns:udt="urn:un:unece:uncefact:data:standard:UnqualifiedDataType:100">
  <rsm:ExchangedDocumentContext>
    <ram:GuidelineSpecifiedDocumentContextParameter>
      <ram:ID>urn:factur-x.eu:1p0:minimum</ram:ID>
    </ram:GuidelineSpecifiedDocumentContextParameter>
  </rsm:ExchangedDocumentContext>
  <rsm:ExchangedDocument>
    <ram:ID>FX-CI-2026-001</ram:ID>
    <ram:TypeCode>380</ram:TypeCode>
    <ram:IssueDateTime>
      <udt:DateTimeString format="102">20261225</udt:DateTimeString>
    </ram:IssueDateTime>
  </rsm:ExchangedDocument>
  <rsm:SupplyChainTradeTransaction>
    <ram:ApplicableHeaderTradeAgreement>
      <ram:SellerTradeParty>
        <ram:Name>PaperForge GmbH</ram:Name>
        <ram:PostalTradeAddress>
          <ram:CountryID>DE</ram:CountryID>
        </ram:PostalTradeAddress>
        <ram:SpecifiedTaxRegistration>
          <ram:ID schemeID="VA">DE123456789</ram:ID>
        </ram:SpecifiedTaxRegistration>
      </ram:SellerTradeParty>
      <ram:BuyerTradeParty>
        <ram:Name>Acme Europe SAS</ram:Name>
      </ram:BuyerTradeParty>
    </ram:ApplicableHeaderTradeAgreement>
    <ram:ApplicableHeaderTradeDelivery/>
    <ram:ApplicableHeaderTradeSettlement>
      <ram:InvoiceCurrencyCode>EUR</ram:InvoiceCurrencyCode>
      <ram:SpecifiedTradeSettlementHeaderMonetarySummation>
        <ram:TaxBasisTotalAmount>1200.00</ram:TaxBasisTotalAmount>
        <ram:TaxTotalAmount currencyID="EUR">228.00</ram:TaxTotalAmount>
        <ram:GrandTotalAmount>1428.00</ram:GrandTotalAmount>
        <ram:DuePayableAmount>1428.00</ram:DuePayableAmount>
      </ram:SpecifiedTradeSettlementHeaderMonetarySummation>
    </ram:ApplicableHeaderTradeSettlement>
  </rsm:SupplyChainTradeTransaction>
</rsm:CrossIndustryInvoice>
"""

factur_x_doc =
  PaperForge.Templates.invoice(
    %{
      invoice_number: "FX-CI-2026-001",
      date: "2026-12-25",
      due_date: "2027-01-24",
      currency: "EUR",
      seller: %{name: "PaperForge GmbH", address: "Berlin, DE"},
      buyer: %{name: "Acme Europe SAS", address: "Paris, FR"},
      items: [%{description: "Enterprise License", quantity: 1, unit_price: 1200.0}],
      tax_rate: 0.19
    },
    theme: embedded_theme,
    fonts: [embedded: [path: font_path]]
  )
  |> Compliance.factur_x(factur_x_xml,
    title: "Factur-X CI Invoice",
    author: "PaperForge CI",
    lang: "en-US"
  )

File.write!(Path.join(out_dir, "factur_x.pdf"), PaperForge.to_binary(factur_x_doc))

# 4. PAdES single visible signature (pure-OTP provider)
base_signed_pdf =
  PaperForge.new(compress: true)
  |> PaperForge.metadata(title: "PaperForge Pure-OTP PAdES Signed Document")
  |> PaperForge.add_page(fn page ->
    page
    |> Page.text("PaperForge Pure-OTP PAdES Signed Document",
      x: 54,
      y: 740,
      size: 16,
      color: Color.rgb255(15, 23, 42)
    )
    |> Page.text("Signed using PaperForge.Signature.Providers.OTP (zero openssl).",
      x: 54,
      y: 716,
      size: 11
    )
  end)
  |> PaperForge.to_binary()

{:ok, signed_pdf} =
  Signature.sign(base_signed_pdf,
    provider: OTP,
    certificate: {:pkcs8, key_path: key_path, cert_path: cert_path},
    alg: :RS256,
    reason: "CI External pyHanko Verification",
    location: "GitHub Actions",
    visible: true,
    rect: [54, 620, 280, 680]
  )

{:ok, [%{valid?: true}]} = Signature.verify(signed_pdf, trust_store: [cert_path])
File.write!(Path.join(out_dir, "pades_signed.pdf"), signed_pdf)

# 5. PAdES multiple incremental signatures
{:ok, multi_signed_pdf} =
  Signature.sign(signed_pdf,
    provider: OTP,
    certificate: {:pkcs8, key_path: key_path, cert_path: cert_path},
    alg: :RS256,
    reason: "Second Incremental Counter-Signature",
    location: "GitHub Actions",
    multiple: true
  )

{:ok, [%{valid?: true}, %{valid?: true}]} =
  Signature.verify(multi_signed_pdf, trust_store: [cert_path])

File.write!(Path.join(out_dir, "pades_multi_signed.pdf"), multi_signed_pdf)

# 6. CFDI 4.0 (México SAT) printable invoice with embedded SAT QR verification code
cfdi_xml = """
<?xml version="1.0" encoding="UTF-8"?>
<cfdi:Comprobante
    xmlns:cfdi="http://www.sat.gob.mx/cfd/4"
    xmlns:tfd="http://www.sat.gob.mx/TimbreFiscalDigital"
    xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance"
    Version="4.0"
    Serie="A"
    Folio="1042"
    Fecha="2026-06-15T14:32:10"
    FormaPago="03"
    MetodoPago="PUE"
    TipoDeComprobante="I"
    Moneda="MXN"
    SubTotal="12500.00"
    Descuento="500.00"
    Total="13920.00"
    LugarExpedicion="06600"
    NoCertificado="00001000000504465028"
    Sello="MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEA7V2x9K1pL4mN8qR0tY3uW6zB5cD8eF1gH2iJ3kL4mN5oP6qR7sT8uV9wX0yZ1aB2cD3eF4gH5iJ6kL7mN8oP9qR0sT1uV2wX3yZ4aB5cD6eF7gH8iJ9kL0mN1oP2qR3sT4uV5wX6yZ7aB8cD9eF0gH1iJ2kL3mN4oP5qR6sT7uV8wX9yZ0ABCD1234">
  <cfdi:Emisor
      Rfc="EKU9003173C9"
      Nombre="ESCUELA KEMPER URGATE S.A. DE C.V."
      RegimenFiscal="601"/>
  <cfdi:Receptor
      Rfc="XAXX010101000"
      Nombre="COMERCIALIZADORA DEL CENTRO S.A. DE C.V."
      DomicilioFiscalReceptor="44100"
      RegimenFiscalReceptor="601"
      UsoCFDI="G03"/>
  <cfdi:Conceptos>
    <cfdi:Concepto
        ClaveProdServ="43232408"
        Cantidad="2"
        ClaveUnidad="E48"
        Unidad="Servicio"
        Descripcion="Licencia anual de plataforma de facturación electrónica"
        ValorUnitario="5000.00"
        Importe="10000.00">
      <cfdi:Impuestos>
        <cfdi:Traslados>
          <cfdi:Traslado Base="10000.00" Impuesto="002" TipoFactor="Tasa" TasaOCuota="0.160000" Importe="1600.00"/>
        </cfdi:Traslados>
      </cfdi:Impuestos>
    </cfdi:Concepto>
    <cfdi:Concepto
        ClaveProdServ="81112200"
        Cantidad="1"
        ClaveUnidad="E48"
        Unidad="Servicio"
        Descripcion="Soporte técnico y timbrado CFDI 4.0"
        ValorUnitario="2500.00"
        Importe="2500.00"/>
  </cfdi:Conceptos>
  <cfdi:Impuestos TotalImpuestosTrasladados="1920.00"/>
  <cfdi:Complemento>
    <tfd:TimbreFiscalDigital
        Version="1.1"
        UUID="550E8400-E29B-41D4-A716-446655440000"
        FechaTimbrado="2026-06-15T14:32:15"
        RfcProvCertif="SAT970701NN3"
        SelloCFD="MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEA7V2x9K1pL4mN8qR0tY3uW6zB5cD8eF1gH2iJ3kL4mN5oP6qR7sT8uV9wX0yZ1aB2cD3eF4gH5iJ6kL7mN8oP9qR0sT1uV2wX3yZ4aB5cD6eF7gH8iJ9kL0mN1oP2qR3sT4uV5wX6yZ7aB8cD9eF0gH1iJ2kL3mN4oP5qR6sT7uV8wX9yZ0ABCD1234"
        NoCertificadoSAT="00001000000509846663"
        SelloSAT="QWER9876TYUI5432OPAS1098DFGH7654JKLZ3210XCVB6543NMAS2109QWER8765TYUI4321OPAS0987DFGH6543JKLZ2109XCVB5432NMAS1098QWER7654TYUI3210OPAS9876DFGH5432JKLZ1098XCVB4321NMAS0987SAT98765"/>
  </cfdi:Complemento>
</cfdi:Comprobante>
"""

cfdi_doc = PaperForge.cfdi_invoice!(cfdi_xml)
File.write!(Path.join(out_dir, "cfdi_4_0.pdf"), PaperForge.to_binary(cfdi_doc))

IO.puts("Exported 6 external compliance & signature PDFs to #{out_dir}")
