# Exports compliance & signature artifacts for external validation (qpdf, poppler, pyHanko, veraPDF)
alias PaperForge.{Color, Compliance, Flow, Page, Signature}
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
File.cp!(cert_path, Path.join(out_dir, "signing_cert.pem"))

# 1. PDF/A-3b with sRGB ICC profile, XMP metadata, and /AF attachment
pdf_a_doc =
  PaperForge.new(compress: true)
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

# 2. PDF/UA-1 with automatic Flow tagging (auto_tag: true)
{pdf_ua_doc, _report} =
  PaperForge.new(compress: true)
  |> PaperForge.metadata(title: "PaperForge PDF/UA-1 External Validation")
  |> PaperForge.layout(
    fn flow ->
      flow
      |> Flow.heading("Accessible Report", level: 1, size: 18)
      |> Flow.paragraph("Automatically tagged from PaperForge.Flow with auto_tag: true.")
      |> Flow.list(["Semantic headings", "Tagged lists", "Accessible tables"])
      |> Flow.table(["Check", "Result"], [["Structure Tree", "Present"], ["Language", "en-US"]])
    end,
    auto_tag: true
  )

pdf_ua_doc =
  Compliance.prepare_pdf_ua(pdf_ua_doc,
    title: "PaperForge PDF/UA-1 External Validation",
    lang: "en-US"
  )

File.write!(Path.join(out_dir, "pdf_ua_1.pdf"), PaperForge.to_binary(pdf_ua_doc))

# 3. Factur-X / ZUGFeRD hybrid invoice
factur_x_xml = """
<?xml version="1.0" encoding="UTF-8"?>
<rsm:CrossIndustryInvoice xmlns:rsm="urn:un:unece:uncefact:data:standard:CrossIndustryInvoice:100"
  xmlns:ram="urn:un:unece:uncefact:data:standard:ReusableAggregateBusinessInformationEntity:100">
  <rsm:ExchangedDocument>
    <ram:ID>FX-CI-2026-001</ram:ID>
    <ram:TypeCode>380</ram:TypeCode>
  </rsm:ExchangedDocument>
</rsm:CrossIndustryInvoice>
"""

factur_x_doc =
  PaperForge.Templates.invoice(%{
    invoice_number: "FX-CI-2026-001",
    date: "2026-12-25",
    due_date: "2027-01-24",
    currency: "EUR",
    seller: %{name: "PaperForge GmbH", address: "Berlin, DE"},
    buyer: %{name: "Acme Europe SAS", address: "Paris, FR"},
    items: [%{description: "Enterprise License", quantity: 1, unit_price: 1200.0}],
    tax_rate: 0.19
  })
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

IO.puts("Exported 5 external compliance & signature PDFs to #{out_dir}")
