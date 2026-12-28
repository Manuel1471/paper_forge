# Hybrid E-Invoicing (Factur-X, ZUGFeRD & CFDI)

PaperForge generates hybrid electronic invoices—a human-readable PDF/A-3b
representation bundled with a machine-readable XML invoice payload—entirely in
pure Elixir/OTP, with zero external binaries or native dependencies.

## 1. Factur-X / ZUGFeRD (EN 16931) in Pure Elixir

Factur-X (France) and ZUGFeRD 2.x (Germany) share the same technical standard:
a **PDF/A-3b** container carrying a UN/CEFACT `CrossIndustryInvoice` XML file
associated via `/AFRelationship` and declared in the document's XMP `/Metadata`
using the Factur-X 1.0 extension schema.

`PaperForge.factur_x/3` handles all of these PDF/A-3b and Factur-X structures in
a single pipeline step:

- Embeds the XML binary in `/Names /EmbeddedFiles` with MIME subtype `text/xml`.
- Sets `/AFRelationship` on the file specification dictionary and registers it
  in the catalog `/AF` array.
- Embeds the built-in sRGB ICC profile (`icc_profile: :srgb`, `"sRGB IEC61966-2.1"`)
  as a PDF/A `/OutputIntents` entry.
- Writes both `pdfaid:part` (`3`) / `pdfaid:conformance` (`B`) and the
  Factur-X 1.0 XMP extension schema (`urn:factur-x:pdfa:CrossIndustryDocument:invoice:1p0#`)
  into `/Metadata`.
- Validates the resulting document against `:pdf_a_3b` before returning.

```elixir
alias PaperForge.Compliance
alias PaperForge.Flow

factur_x_xml = """
<?xml version="1.0" encoding="UTF-8"?>
<rsm:CrossIndustryInvoice
    xmlns:rsm="urn:un:unece:uncefact:data:standard:CrossIndustryInvoice:100"
    xmlns:ram="urn:un:unece:uncefact:data:standard:ReusableAggregateBusinessInformationEntity:100">
  <rsm:ExchangedDocument>
    <ram:ID>INV-2026-0042</ram:ID>
    <ram:TypeCode>380</ram:TypeCode>
  </rsm:ExchangedDocument>
</rsm:CrossIndustryInvoice>
"""

document =
  PaperForge.new(compress: true)
  |> PaperForge.flow(fn flow ->
    flow
    |> Flow.heading("Invoice INV-2026-0042", level: 1)
    |> Flow.paragraph("Seller: PaperForge Systems GmbH")
    |> Flow.paragraph("Buyer: Nordic Energy Logistics AB")
    |> Flow.paragraph("Total Due: EUR 2,856.00")
  end)
  |> PaperForge.factur_x(factur_x_xml,
    filename: "factur-x.xml",
    conformance_level: :en16931,
    relationship: :alternative,
    icc_profile: :srgb,
    title: "Invoice INV-2026-0042",
    author: "PaperForge Systems GmbH",
    lang: "en-US"
  )

:ok = PaperForge.write(document, "invoice_2026_0042.pdf")
```

### Supported `PaperForge.factur_x/3` Options

| Option | Default | Allowed Values |
| --- | --- | --- |
| `:filename` | `"factur-x.xml"` | Non-empty string (e.g., `"zugferd-invoice.xml"` for ZUGFeRD 2.x profiles) |
| `:conformance_level` | `:en16931` | `:minimum`, `:basic_wl`, `:basic`, `:en16931`, `:extended` |
| `:version` | `"1.0"` | Non-empty version string written to `fx:Version` |
| `:relationship` | `:alternative` | `:alternative`, `:data`, `:source` (emitted as `/AFRelationship`) |
| `:description` | `"Factur-X / ZUGFeRD structured invoice XML"` | String written to `/Desc` |
| `:icc_profile` | `:srgb` | `:srgb`, raw ICC binary, or path to an `.icc` file |
| `:output_condition` | `"sRGB IEC61966-2.1"` | Custom `/OutputConditionIdentifier` string |
| `:title`, `:author`, `:lang` | — | Optional document metadata and catalog `/Lang` tag |

> **Font embedding note for full VeraPDF archival certification:** PDF/A-3b
> requires all fonts used on pages to be embedded. For production archival
> pipelines, register and embed TrueType fonts with `PaperForge.register_font/3`
> or `PaperForge.register_font_family/3`, and run final certification against
> VeraPDF in CI.

See the runnable script at `examples/factur_x_invoice.exs`:

```bash
mix run examples/factur_x_invoice.exs
```

## 2. CFDI (Mexico) & Regional Hybrid E-Invoicing Standards

The same PDF/A-3b + associated XML attachment architecture applies directly to
regional standards such as **CFDI 4.0 (Mexico)**, **UBL 2.1**, **Peppol BIS**,
or **FatturaPA**—any workflow where a signed or stamped XML document must travel
inside its visual PDF representation.

Use `PaperForge.attach/4` with `relationship: :alternative` (or `:source` /
`:data`) together with `PaperForge.Compliance.prepare_pdf_a/2`:

```elixir
alias PaperForge.Compliance
alias PaperForge.Flow

cfdi_xml = File.read!("cfdi_40_timbrado.xml")

document =
  PaperForge.new(compress: true)
  |> PaperForge.flow(fn flow ->
    flow
    |> Flow.heading("Factura CFDI 4.0 — Folio A-1042", level: 1)
    |> Flow.paragraph("UUID: 550E8400-E29B-41D4-A716-446655440000")
    |> Flow.paragraph("Total: $11,600.00 MXN")
    |> Flow.qr_code(
      "https://verificacfdi.facturaelectronica.sat.gob.mx/default.aspx?id=550E8400-E29B-41D4-A716-446655440000",
      size: 96
    )
  end)
  |> PaperForge.attach("cfdi_A-1042.xml", cfdi_xml,
    mime_type: "text/xml",
    description: "CFDI 4.0 XML timbrado",
    relationship: :alternative
  )
  |> Compliance.prepare_pdf_a(
    profile: :pdf_a_3b,
    icc_profile: :srgb,
    title: "CFDI A-1042",
    author: "Emisor SA de CV",
    lang: "es-MX"
  )

{:ok, _report} = Compliance.validate(document, profile: :pdf_a_3b)
:ok = PaperForge.write(document, "cfdi_A-1042.pdf")
```

Because `PaperForge.attach/4` sets `/AFRelationship` and registers the file
specification in the catalog `/AF` array, `Compliance.prepare_pdf_a/2` and
`Compliance.validate/2` automatically verify that every embedded attachment
satisfies the PDF/A-3b associated-files requirement.

## 3. Combining Factur-X with PAdES Digital Signatures & Incremental Updates

PDF/A-3b explicitly forbids encryption, but it fully supports **PAdES digital
signatures** and **append-only incremental updates** (`/Prev`).

### Signing a Hybrid Invoice with `PaperForge.Signature.sign/2`

Serialize the Factur-X document to binary and sign it incrementally with PAdES
and PKCS#8 PEM credentials. The original PDF/A-3b bytes—including the embedded
`factur-x.xml` stream and XMP metadata—remain byte-for-byte untouched:

```elixir
base_pdf = PaperForge.to_binary(document)

{:ok, signed_pdf} =
  PaperForge.Signature.sign(base_pdf,
    certificate: {:pkcs8, key_path: "priv/certs/signing_key.pem", cert_path: "priv/certs/signing_cert.pem"},
    reason: "Invoice issuance",
    location: "Berlin, Germany"
  )

File.write!("invoice_2026_0042_signed.pdf", signed_pdf)
```

### Appending Post-Issuance Metadata or Stamps Without Breaking Signatures

When an ERP or approval workflow needs to append an object or update metadata on
an already-signed PDF without invalidating its signature `/ByteRange`, use
`PaperForge.PDF.IncrementalWriter.write/3`. It preserves the exact byte prefix of
`base_pdf` and appends only the modified or newly added indirect objects with a
chained `/Prev` cross-reference trailer:

```elixir
{:ok, base_doc} = PaperForge.open("invoice_2026_0042_signed.pdf")
signed_bytes = File.read!("invoice_2026_0042_signed.pdf")

updated_doc =
  PaperForge.PDF.Transformation.update_metadata(base_doc,
    subject: "Approved by Accounts Payable"
  )

{:ok, incremental_pdf} =
  PaperForge.PDF.IncrementalWriter.write(signed_bytes, updated_doc, base_document: base_doc)

# Exact byte prefix of signed_bytes is preserved
true = :binary.part(incremental_pdf, 0, byte_size(signed_bytes)) == signed_bytes

File.write!("invoice_2026_0042_approved.pdf", incremental_pdf)
```

For atomic on-disk writes, you can also call
`PaperForge.PDF.IncrementalWriter.write_file/4`.

## 4. Verification & Round-Trip Testing

Always verify both structural PDF/A-3b conformance and exact XML round-trip
integrity in your test suite and ingestion pipelines.

### Structural PDF/A-3b Validation

```elixir
{:ok, report} = PaperForge.Compliance.validate(document, profile: :pdf_a_3b)

# report =>
# %{
#   profiles: [:pdf_a_3b],
#   pages: 1,
#   tagged: false,
#   language: "en-US",
#   output_intent: true
# }
```

`PaperForge.Compliance.validate/2` checks for:

- Document metadata and XMP `/Metadata` stream with `pdfaid:part` = `3` and
  `pdfaid:conformance` = `B`
- Embedded ICC `/OutputIntents`
- Absence of PDF encryption (disallowed by PDF/A)
- Presence of `/AFRelationship` on every embedded file in `/Names /EmbeddedFiles`

### Embedded XML Round-Trip Extraction

Reopen the generated PDF with `PaperForge.open!/1` and extract all embedded
attachments using `PaperForge.PDF.Inspection.extract_attachments/1`:

```elixir
reopened = PaperForge.open!("invoice_2026_0042.pdf")

[
  %{
    filename: "factur-x.xml",
    mime_type: "text/xml",
    relationship: "Alternative",
    size: xml_size,
    data: extracted_xml
  }
] = PaperForge.PDF.Inspection.extract_attachments(reopened)

true = extracted_xml == factur_x_xml
true = xml_size == byte_size(factur_x_xml)
```

Each attachment map returned by `PaperForge.PDF.Inspection.extract_attachments/1` contains:

- `:name` — name-tree key from `/EmbeddedFiles`
- `:filename` — decoded filename from `/UF` or `/F`
- `:mime_type` — embedded stream `/Subtype` (e.g., `"text/xml"`)
- `:relationship` — `/AFRelationship` name (e.g., `"Alternative"`, `"Data"`, `"Source"`)
- `:size` — byte size of the decoded attachment payload
- `:data` — exact decoded binary payload
