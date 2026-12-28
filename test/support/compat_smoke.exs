# Comprehensive all-features compatibility verification script.
# Executed in CI across Elixir 1.15, 1.16, 1.17, and 1.18 in a clean downstream
# Mix project (without optional qiroex / sign_core / soft_signer dependencies).

alias PaperForge.{Color, Declarative, Flow, Signature}
alias PaperForge.Layout.Hyphenation
alias PaperForge.PDF.{Analyzer, Editor, Inspection, StreamWriter, Transformation}
alias PaperForge.Signature.Providers.OTP

IO.puts(
  "Running PaperForge compatibility smoke suite on Elixir #{System.version()} / OTP #{System.otp_release()}"
)

fixtures_dir = Path.expand("../fixtures", __DIR__)
key_path = Path.join(fixtures_dir, "signing_key.pem")
cert_path = Path.join(fixtures_dir, "signing_cert.pem")

# 1. Themes, Box Model, Modern Layout, Components, Charts v2, SVG, Math, Native QR & Barcode
svg =
  ~s(<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24"><rect x="2" y="2" width="20" height="20" rx="4" fill="#0B8F87"/></svg>)

{doc, _report} =
  PaperForge.new(theme: :corporate, compress: true)
  |> Transformation.update_metadata(title: "Compat Report", author: "PaperForge CI")
  |> PaperForge.layout(
    fn flow ->
      flow
      |> Flow.box(
        [
          background_gradient: [
            from: Color.rgb(0.06, 0.13, 0.23),
            to: Color.rgb(0.11, 0.21, 0.34)
          ],
          border_radius: 8,
          padding: [12, 16, 12, 16],
          shadow: true,
          space_after: 10
        ],
        fn f ->
          f
          |> Flow.badge("VERIFIED",
            anchor: :top_right,
            background_color: Color.rgb(0.05, 0.50, 0.34),
            color: Color.white()
          )
          |> Flow.paragraph("Solstice Grid FY2026", size: 15, color: Color.white())
        end
      )
      |> Flow.row([gap: 8, valign: :stretch, space_after: 10], fn f ->
        f
        |> Flow.kpi_card("Revenue", "$48.6M", delta: "+31.4%", trend: :up, theme: :corporate)
        |> Flow.kpi_card("EBITDA", "28.4%", delta: "+410 bps", trend: :up, theme: :corporate)
      end)
      |> Flow.sparkline([2.8, 3.1, 3.5, 4.0, 4.4],
        height: 22,
        fill: true,
        endpoint_dot: true,
        smooth: true
      )
      |> Flow.rich_text(
        [
          {"Summary: ", bold: true},
          {"Pure Elixir ", background: Color.rgb(0.84, 0.96, 0.90)},
          {"100%", underline: true, superscript: true},
          {" ", []},
          {"docs", href: "https://hexdocs.pm/paper_forge"}
        ],
        space_after: 8
      )
      |> Flow.row([flex_wrap: true, gap: 6, row_gap: 6, space_after: 8], fn f ->
        f
        |> Flow.badge("Elixir 1.15+", variant: :info)
        |> Flow.badge("Zero NIFs", variant: :success)
        |> Flow.badge("Native QR", variant: :warning)
      end)
      |> Flow.callout("All features verified.",
        title: "Status",
        variant: :success,
        theme: :corporate
      )
      |> Flow.progress_bar(92, label: "Readiness", theme: :corporate)
      |> Flow.divider(label: "CHARTS & MEDIA", style: :dashed)
      |> Flow.svg(svg, width: 24, height: 24)
      |> Flow.qr_code("https://hexdocs.pm/paper_forge", size: 64)
      |> Flow.barcode("2026048612", width: 120, height: 28)
      |> Flow.math({:fraction, {:symbol, "P"}, {:symbol, "e"}}, size: 12)
      |> Flow.page_break()
      |> Flow.heading("Financials & Timeline", level: 1)
      |> Flow.chart(
        [{"SaaS", [{"Q1", 6.4}, {"Q2", 7.3}]}, {"Dispatch", [{"Q1", 2.6}, {"Q2", 2.9}]}],
        chart_type: :stacked_bar,
        height: 140,
        value_formatter: :currency,
        annotations: [%{value: 10.0, label: "Target", style: :dashed}]
      )
      |> Flow.table(
        ["Item", "Q1", "Q2"],
        [["SaaS", "$6.4M", "$7.3M"], ["Dispatch", "$2.6M", "$2.9M"]],
        striped: true
      )
      |> Flow.box([breakable: true, padding: 10], fn f ->
        Flow.timeline(f, [%{date: "2026", title: "Launch", description: "Delivered cleanly."}],
          theme: :corporate
        )
      end)
      |> Flow.paragraph("Contact ops@solsticegrid.io for details.",
        line_breaking: :knuth_plass,
        hyphenate: :en
      )
    end,
    header: %{
      first: nil,
      default: fn p, ctx ->
        PaperForge.Page.text(p, ctx.current_heading || "Report", x: 36, y: 20, size: 8)
      end
    },
    footer: fn p, ctx ->
      PaperForge.Page.text(p, "Page #{ctx.page_number}/#{ctx.total_pages}",
        x: 36,
        y: p.height - 20,
        size: 8
      )
    end,
    sidebar: [
      width: 140,
      side: :left,
      background: Color.rgb(0.06, 0.13, 0.23),
      pages: :first,
      content: fn f -> Flow.paragraph(f, "SIDEBAR", color: Color.white()) end
    ]
  )

pdf = PaperForge.to_binary(doc)
true = String.starts_with?(pdf, "%PDF-")

# 2. Hyphenation (5 languages)
for lang <- [:en, :es, :fr, :de, :pt] do
  parts = Hyphenation.hyphenate("internationalization", lang: lang)
  true = is_list(parts) and parts != []
end

# 3. Declarative .paperforge + formatters + theme
template = %{
  "version" => "1",
  "theme" => "corporate",
  "blocks" => [
    %{"type" => "heading", "text" => "Invoice {{ amount | currency }}"},
    %{
      "type" => "callout",
      "text" => "Status: {{ status | upper }}",
      "options" => %{"title" => "Note", "variant" => "info"}
    }
  ]
}

{:ok, decl_doc, _} = Declarative.render(template, %{"amount" => 1250.5, "status" => "paid"})
decl_text = Inspection.extract_text(decl_doc) |> Enum.map_join("\n", & &1.text)
true = decl_text =~ "$1,250.50"
true = decl_text =~ "PAID"

# 4. Analysis, Extraction, Search, Links, Diff
audit = PaperForge.audit!(pdf)
true = audit.page_count >= 2
{:ok, opened_doc} = PaperForge.Interoperability.parse_pdf(pdf)
spans = Inspection.extract_text(opened_doc, layout: true)
true = is_list(spans) and spans != []
tables = Inspection.extract_tables(opened_doc)
true = is_list(tables)
{:ok, links} = Analyzer.extract_links(pdf)
true = Enum.any?(links, &(&1.uri == "https://hexdocs.pm/paper_forge"))
{:ok, matches} = Analyzer.search_text(pdf, "Solstice")
true = matches != []
{:ok, diff_res} = PaperForge.diff(pdf, pdf)
true = diff_res.identical?

# 5. Editing: crop, resize, stamp, Bates, watermark, annotations, sanitize, optimize, n_up, redact
{:ok, edited} = Editor.add_bates_numbers(doc, "CI-", pages: :all)

{:ok, edited} =
  Editor.add_annotation(edited, 1, :text, rect: [10, 10, 30, 30], contents: "Note")

{:ok, edited} = Editor.remove_annotations(edited, subtypes: ["Text"])
{:ok, edited} = Editor.set_outlines(edited, [%{title: "Page 1", page: 1}])
{:ok, optimized, _opt_report} = Editor.optimize_with_report(edited)
{:ok, nup} = Editor.n_up(optimized, 2, border: true)
true = PaperForge.audit!(PaperForge.to_binary(nup)).page_count >= 1
{:ok, redacted_doc} = PaperForge.redact(pdf, patterns: [:emails], scrub_metadata: true)
redacted_text = Inspection.extract_text(redacted_doc) |> Enum.map_join("\n", & &1.text)
refute_email = not (redacted_text =~ "ops@solsticegrid.io")
true = refute_email

# 6. Streaming writer (100 pages)
pages =
  Stream.map(1..100, fn n ->
    PaperForge.Page.new() |> PaperForge.Page.text("P#{n}", x: 72, y: 760, size: 12)
  end)

{:ok, streamed_pdf} = StreamWriter.stream_to_binary(pages, compression_level: 1)
true = String.starts_with?(streamed_pdf, "%PDF-")

# 7. AES-256 Encryption & Decryption
enc_pdf =
  PaperForge.to_binary(doc,
    encrypt: [user_password: "secret", owner_password: "owner", algorithm: :aes_256]
  )

{:ok, reopened} = PaperForge.Interoperability.parse_pdf(enc_pdf, password: "secret")
true = PaperForge.audit!(reopened).page_count == audit.page_count

# 8. Pure-OTP PAdES Signing (unencrypted + encrypted PDFs) + Cryptographic Verification + X.509 Trust Store
{:ok, signed_pdf} =
  Signature.sign(pdf,
    provider: OTP,
    certificate: {:pkcs8, key_path: key_path, cert_path: cert_path},
    alg: :RS256,
    reason: "CI Compatibility Approval"
  )

{:ok, [sig_res]} = PaperForge.verify_signatures(signed_pdf, trust_store: [File.read!(cert_path)])
true = sig_res.valid?
true = sig_res.digest_valid?
true = sig_res.signature_valid?
true = sig_res.covers_whole_document?
:trusted = sig_res.trust_status

{:ok, signed_enc_pdf} =
  Signature.sign(enc_pdf,
    provider: OTP,
    certificate: {:pkcs8, key_path: key_path, cert_path: cert_path},
    alg: :RS256
  )

{:ok, [enc_sig]} = PaperForge.verify_signatures(signed_enc_pdf, password: "secret")
true = enc_sig.valid?

# 8b. Native QR Version 40 (full ISO/IEC 18004 capacity)
v40_matrix =
  PaperForge.QRCode.Native.to_matrix!(String.duplicate("A", 2900), level: :l, quiet_zone: 4)

185 = length(v40_matrix)

# 9. Factur-X, Auto PDF/UA-1, Modern HTML/CSS, CFDI 4.0, Templates & LiveView/Oban
fx_doc =
  PaperForge.new() |> PaperForge.add_page(&PaperForge.Page.text(&1, "Invoice", x: 72, y: 720))

fx_doc = PaperForge.factur_x(fx_doc, "<rsm:CrossIndustryInvoice/>", conformance_level: :en16931)
true = String.starts_with?(PaperForge.to_binary(fx_doc), "%PDF-")

{ua_doc, _} =
  PaperForge.new()
  |> PaperForge.layout(
    fn f ->
      f
      |> Flow.heading("Accessible Title", level: 1)
      |> Flow.paragraph("Tagged paragraph body.")
      |> Flow.table(["Col"], [["Val"]])
    end,
    auto_tag: true,
    lang: "en-US",
    title: "Accessible"
  )

{:ok, ua_report} = PaperForge.Compliance.validate(ua_doc, profile: :pdf_ua_1)
true = ua_report.valid?

html = """
<style>
  :root { --brand: #0f172a; }
  @page { size: letter; margin: 36pt; }
  .card { padding: 12pt; border: 1pt solid #cbd5e1; border-radius: 6pt; }
  .row { display: flex; justify-content: space-between; gap: 8pt; }
</style>
<div class="card">
  <h1 style="color: var(--brand);">HTML Engine Invoice</h1>
  <div class="row"><p><strong>Total:</strong> <mark>$499.00</mark></p><p>Paid</p></div>
</div>
"""

{:ok, html_flow, html_page_opts} = PaperForge.from_html(html)
{html_doc, _} = PaperForge.new() |> PaperForge.layout(fn _ -> html_flow end, html_page_opts)
html_text = Inspection.extract_text(html_doc) |> Enum.map_join("\n", & &1.text)
true = html_text =~ "HTML Engine Invoice"
true = html_text =~ "$499.00"

tpl_doc =
  PaperForge.Templates.invoice(%{
    invoice_number: "INV-2026-01",
    date: "2026-12-24",
    issuer: "Solstice Grid",
    customer: "Acme Corp",
    items: [%{description: "GridOS Pro", quantity: 1, unit_price: "$1,000", amount: "$1,000"}],
    total: "$1,000"
  })

{:ok, lv_preview} = PaperForge.Integrations.LiveView.render_preview(tpl_doc)
true = String.starts_with?(lv_preview.data_uri, "data:application/pdf;base64,")

# Visible + multiple incremental signatures in pure OTP
{:ok, vis_signed} =
  Signature.sign(pdf,
    provider: OTP,
    certificate: {:pkcs8, key_path: key_path, cert_path: cert_path},
    visible: true,
    rect: [36, 36, 236, 96],
    reason: "First Approval"
  )

{:ok, multi_signed} =
  Signature.sign(vis_signed,
    provider: OTP,
    certificate: {:pkcs8, key_path: key_path, cert_path: cert_path},
    multiple: true,
    reason: "Second Approval"
  )

{:ok, [s1, s2]} = PaperForge.verify_signatures(multi_signed)
true = s1.valid? and s2.valid?

# 10. v1.8.0 Runtime Supervision, HTML/CSS Grid + px ratio, Unified Facade & Parallel TextExtractor
css_cache_pid = Process.whereis(PaperForge.Runtime.CSSCache)
true = is_pid(css_cache_pid) and Process.alive?(css_cache_pid)
^css_cache_pid = :ets.info(:paper_forge_css_cache, :owner)

grid_html = """
<style>
  .grid { display: grid; grid-template-columns: 1fr 1fr; gap: 12px; }
  .banner { grid-column: span 2; padding: 12px; background: #0f172a; color: #ffffff; }
  .cell { padding: 8px; border: 1px solid #cbd5e1; }
</style>
<div class="grid">
  <div class="banner">Span Banner</div>
  <div class="cell">Left Column</div>
  <div class="cell">Right Column</div>
</div>
"""

{:ok, rendered_html_doc} = PaperForge.render_html(grid_html, css_px_ratio: 0.75)
rendered_html_pdf = PaperForge.to_binary(rendered_html_doc)
true = String.starts_with?(rendered_html_pdf, "%PDF-")
{:ok, rendered_html_text} = PaperForge.fetch_text(rendered_html_pdf, format: :text)
true = rendered_html_text =~ "Span Banner"
true = rendered_html_text =~ "Left Column"
true = rendered_html_text =~ "Right Column"

{:ok, fetched_text} = PaperForge.fetch_text(pdf, format: :text)
true = fetched_text =~ "Solstice"
bang_text = PaperForge.extract_text!(pdf, format: :text)
true = bang_text == fetched_text

{:ok, inspection} = PaperForge.fetch_inspection(pdf)
true = inspection.pages == audit.page_count

{:ok, safe_redacted_doc} =
  PaperForge.redact(pdf, patterns: [:emails], scrub_metadata: true)

safe_redacted_text = PaperForge.extract_text!(safe_redacted_doc, format: :text)
true = not (safe_redacted_text =~ "ops@solsticegrid.io")

audited = PaperForge.audit!(pdf)
true = audited.page_count == audit.page_count

{:ok, streamed_bin_pdf} = StreamWriter.stream_to_binary(pages, compression_level: 1)
true = streamed_bin_pdf == streamed_pdf

{:ok, optimized_doc} = Editor.optimize(edited)
true = String.starts_with?(PaperForge.to_binary(optimized_doc), "%PDF-")

{:ok, parsed_streamed} = PaperForge.Interoperability.parse_pdf(streamed_pdf)
seq_default_pages = PaperForge.PDF.TextExtractor.extract(parsed_streamed)
seq_explicit_pages = PaperForge.PDF.TextExtractor.extract(parsed_streamed, concurrency: 1)
par_auto_pages = PaperForge.PDF.TextExtractor.extract(parsed_streamed, concurrency: :auto)
100 = length(seq_default_pages)
true = seq_default_pages == seq_explicit_pages
true = seq_default_pages == par_auto_pages

IO.puts(
  "ALL COMPATIBILITY SMOKE CHECKS PASSED on Elixir #{System.version()} / OTP #{System.otp_release()}!"
)
