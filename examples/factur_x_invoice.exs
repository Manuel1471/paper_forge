# Generates a hybrid Factur-X / ZUGFeRD (EN 16931) PDF/A-3b invoice using
# PaperForge.Flow, validates PDF/A-3b structural compliance, writes the PDF,
# reopens it, and asserts byte-for-byte XML attachment round-trip equality.
#
# Usage:
#   mix run examples/factur_x_invoice.exs [output_path]

alias PaperForge.Compliance
alias PaperForge.Flow

default_output = Path.expand("../output/pdf/factur_x_invoice.pdf", __DIR__)
output_path = List.first(System.argv()) || default_output

invoice_number = "INV-2026-0042"
issue_date = "20260415"

factur_x_xml = """
<?xml version="1.0" encoding="UTF-8"?>
<rsm:CrossIndustryInvoice
    xmlns:rsm="urn:un:unece:uncefact:data:standard:CrossIndustryInvoice:100"
    xmlns:ram="urn:un:unece:uncefact:data:standard:ReusableAggregateBusinessInformationEntity:100"
    xmlns:udt="urn:un:unece:uncefact:data:standard:UnqualifiedDataType:100">
  <rsm:ExchangedDocumentContext>
    <ram:GuidelineSpecifiedDocumentContextParameter>
      <ram:ID>urn:cen.eu:en16931:2017</ram:ID>
    </ram:GuidelineSpecifiedDocumentContextParameter>
  </rsm:ExchangedDocumentContext>
  <rsm:ExchangedDocument>
    <ram:ID>#{invoice_number}</ram:ID>
    <ram:TypeCode>380</ram:TypeCode>
    <ram:IssueDateTime>
      <udt:DateTimeString format="102">#{issue_date}</udt:DateTimeString>
    </ram:IssueDateTime>
  </rsm:ExchangedDocument>
  <rsm:SupplyChainTradeTransaction>
    <ram:ApplicableHeaderTradeAgreement>
      <ram:SellerTradeParty>
        <ram:Name>PaperForge Systems GmbH</ram:Name>
      </ram:SellerTradeParty>
      <ram:BuyerTradeParty>
        <ram:Name>Nordic Energy Logistics AB</ram:Name>
      </ram:BuyerTradeParty>
    </ram:ApplicableHeaderTradeAgreement>
    <ram:ApplicableHeaderTradeDelivery/>
    <ram:ApplicableHeaderTradeSettlement>
      <ram:InvoiceCurrencyCode>EUR</ram:InvoiceCurrencyCode>
      <ram:SpecifiedTradeSettlementHeaderMonetarySummation>
        <ram:LineTotalAmount>2400.00</ram:LineTotalAmount>
        <ram:TaxBasisTotalAmount>2400.00</ram:TaxBasisTotalAmount>
        <ram:TaxTotalAmount currencyID="EUR">456.00</ram:TaxTotalAmount>
        <ram:GrandTotalAmount>2856.00</ram:GrandTotalAmount>
        <ram:DuePayableAmount>2856.00</ram:DuePayableAmount>
      </ram:SpecifiedTradeSettlementHeaderMonetarySummation>
    </ram:ApplicableHeaderTradeSettlement>
  </rsm:SupplyChainTradeTransaction>
</rsm:CrossIndustryInvoice>
"""

columns = ["Item", "Qty", "Unit Price", "Total"]

rows = [
  ["PaperForge Enterprise Support (Q2)", "1", "EUR 1,600.00", "EUR 1,600.00"],
  ["PDF/A-3b & E-Invoicing Architecture Review", "4", "EUR 200.00", "EUR 800.00"]
]

document =
  PaperForge.new(compress: true)
  |> PaperForge.metadata(
    title: "Invoice #{invoice_number}",
    author: "PaperForge Systems GmbH",
    subject: "Factur-X EN 16931 Hybrid E-Invoice"
  )
  |> PaperForge.flow(fn flow ->
    flow
    |> Flow.heading("INVOICE #{invoice_number}", level: 1)
    |> Flow.paragraph("Issue Date: 2026-04-15  |  Profile: Factur-X 1.0 (EN 16931)")
    |> Flow.paragraph("Seller: PaperForge Systems GmbH")
    |> Flow.paragraph("Buyer: Nordic Energy Logistics AB")
    |> Flow.table(columns, rows, column_widths: [220, 55, 90, 90], padding: 6)
    |> Flow.paragraph("Subtotal: EUR 2,400.00")
    |> Flow.paragraph("VAT (19%): EUR 456.00")
    |> Flow.heading("Amount Due: EUR 2,856.00", level: 2)
    |> Flow.paragraph(
      "This PDF/A-3b document embeds the machine-readable Factur-X XML payload as factur-x.xml."
    )
  end)
  |> PaperForge.factur_x(factur_x_xml,
    filename: "factur-x.xml",
    conformance_level: :en16931,
    relationship: :alternative,
    icc_profile: :srgb,
    title: "Invoice #{invoice_number}",
    author: "PaperForge Systems GmbH",
    lang: "en-US"
  )

{:ok, report} = Compliance.validate(document, profile: :pdf_a_3b)

unless report.output_intent and :pdf_a_3b in report.profiles do
  raise "Unexpected PDF/A-3b compliance report: #{inspect(report)}"
end

File.mkdir_p!(Path.dirname(output_path))
:ok = PaperForge.write(document, output_path)

reopened = PaperForge.open!(output_path)

[attachment] = PaperForge.PDF.Inspection.extract_attachments(reopened)

unless attachment.filename == "factur-x.xml" and
         attachment.mime_type == "text/xml" and
         attachment.relationship == "Alternative" and
         attachment.data == factur_x_xml and
         attachment.size == byte_size(factur_x_xml) do
  raise "Factur-X XML round-trip mismatch: #{inspect(Map.delete(attachment, :data))}"
end

bytes = File.stat!(output_path).size

IO.puts(
  "Factur-X invoice generated and verified: #{invoice_number}, " <>
    "#{bytes} bytes, XML #{attachment.size} bytes -> #{output_path}"
)
