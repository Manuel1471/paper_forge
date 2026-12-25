# PaperForge

[![CI](https://github.com/Manuel1471/paper_forge/actions/workflows/ci.yml/badge.svg)](https://github.com/Manuel1471/paper_forge/actions/workflows/ci.yml)

> **Pure-Elixir document engineering for the BEAM.**
>
> Build, typeset, secure, extract, redact, diff, stream, and transform PDFs entirely in Elixir — with zero browsers, zero NIFs, and zero native dependencies.

[![A three-page executive financial and grid report generated entirely with PaperForge](docs/assets/paperforge-1-6-showcase.png)](https://github.com/Manuel1471/paper_forge/blob/main/examples/paper_forge_1_6_showcase.exs)

*The 3-page report above (**14.9 KB** native PDF) is rendered directly from [`examples/paper_forge_1_6_showcase.paperforge`](examples/paper_forge_1_6_showcase.paperforge) via [`examples/paper_forge_1_6_showcase.exs`](examples/paper_forge_1_6_showcase.exs).*

---

## Project Status

| Signal | Status |
| --- | --- |
| Current Release | **`1.7.0`** (stable `1.x` SemVer contract) |
| Runtime | **100% Pure Elixir / OTP** (`elixir ~> 1.19`) — no Chrome, no `wkhtmltopdf`, no Ghostscript, no NIFs |
| Verification | **651/651** tests passing (unit + StreamData properties + SHA-256 deterministic golden digests), **0** compiler/ExDoc warnings, **0** `mix credo --strict` issues |
| Package & Docs | [Hex.pm](https://hex.pm/packages/paper_forge) · [HexDocs](https://hexdocs.pm/paper_forge) · [Changelog](CHANGELOG.md) |

---

## Performance Snapshot (`v1.7.0`)

Measured on Apple Silicon (`Elixir 1.20.2`, `OTP 29`, `10` schedulers, `PaperForge.Cache` enabled with `max_subsets: 256`):

| Workload | Output Size | 1 Process | 10 Processes (Total) | Throughput / Notes |
| :--- | ---: | ---: | ---: | :--- |
| **Small** (1 page · 25-row table) | **1.8 KB** | **3,103 – 3,271 PDFs/s** *(0.31 ms)* | **16,627 – 18,147 PDFs/s** | Batched table borders + compile-time width tuples |
| **Unicode Invoice + TrueType** (1 page · `SFNSMono.ttf` subset) | **12.9 KB** *(-82%)* | **1,429 PDFs/s** *(0.70 ms)* | **7,183 – 7,413 PDFs/s** | Pure-Elixir TTF subsetting + ETS `:subset` cache |
| **Medium** (18 pages · 500-row table) | **21.3 KB** *(-57%)* | **122 PDFs/s** *(8.2 ms)* | **576 PDFs/s** | **~10,368 pages/s** concurrent |
| **Large** (179 pages · 5,000-row table) | **203.0 KB** *(-59%)* | **8.1 PDFs/s** *(124.2 ms)* | **28.6 PDFs/s** | **~5,119 pages/s** concurrent |
| **Streaming 10,000 Pages** (`PaperForge.stream_to_file/3`) | **3.39 MB** | **231.5 ms** | — | **43,193 pages/s** in constant O(1) page memory |

See [`BENCHMARKS.md`](BENCHMARKS.md) and `benchmarks/ab_compare.exs` for full methodology, p95 values, GC metrics, and reproduction commands.

---

## Platform Capabilities at a Glance

```mermaid
flowchart LR
    A["Elixir Flow / Page API"] --> IR["Measured Layout & Typesetting IR"]
    B[".paperforge Templates + Live Preview"] --> IR
    C["HTML & Markdown Import"] --> IR
    D["Existing PDFs (Open / Decrypt)"] --> T["Extract / Redact / Diff / Compose"]
    IR --> P["Native Deterministic PDF / StreamWriter"]
    P --> S["AES-128/256 · PAdES · PAdES-LTV (/DSS)"]
    P --> V["Factur-X · PDF/A-3b (sRGB) · PDF/UA-1"]
```

| Pillar | Capabilities |
| --- | --- |
| **Authoring & Layout** | `PaperForge.Flow` paginated layout, role-aware styled tables with batched vector borders, multi-column sections, footnotes, TOC, bookmarks, reusable visual blocks (`container`, `row`, `column`, `block_grid`, `badge`, `button`, `valign: :stretch`), low-level `PaperForge.Page` coordinates, and HTML/Markdown import. |
| **Declarative & DX** | Versioned `.paperforge` JSON templates with Design Systems (`tokens`, `styles`, `themes`, literal `$` / `\$`), complete JSON Schema (`priv/paperforge.schema.json`), `mix paper_forge.render`, and zero-dep hot-reload **`mix paper_forge.preview`**. |
| **Editorial Typography** | TrueType (`.ttf`) with **automatic pure-Elixir font subsetting** (`-82%` size), OpenType CFF (`.otf`), TrueType Collections (`.ttc`), `kern` + **`GPOS` `TJ` kerning** (`kerning: true`), **`GSUB` ligatures** (`ligatures: true`), **Knuth-Plass optimal line breaking** (`line_breaking: :knuth_plass`), **TeX/Liang hyphenation** (`:en`, `:es`, `:fr`, `:de`, `:pt`, custom patterns), and **RTL/BiDi + Arabic contextual shaping** (`direction: :rtl \| :auto`). |
| **Charts, Forms & Media** | 7 executive vector chart types (`:bar`, `:horizontal_bar`, `:line`, `:area`, `:scatter`, `:pie`, `:donut`) with grouped multi-series, Fritsch-Carlson smooth Bézier curves, haloed markers, rounded bars, and donut center KPIs; SVG (with `<rect rx/ry>`), QR codes, barcodes, native `PaperForge.Math`, styled `PaperForge.AcroForm` (with `:combo` chevrons and checkbox/radio `:label`), and **WebP (Lossless `VP8L` + Lossy `VP8` + `VP8X`/`ALPH`) / PNG / JPEG** with SHA-256 Image & `/SMask` deduplication. |
| **Interoperability & AI/RAG** | Open & inspect external PDFs (`mix paper_forge.inspect`), decrypt **RC4-40/128, AES-128 & AES-256**, extract text with coordinates (`layout: true`) & structured **tables** (`extract_tables/2`), extract attachments, `merge/2`, `split/2`, `extract_pages/2`, `overlay/3` (Form XObject stamping), `diff/3`, **physical PII redaction** (`redact/2`), and **append-only incremental updates** (`write_incremental/3`) preserving signatures. |
| **Security & Compliance** | AES-128 / AES-256 encryption, PAdES digital signatures, **cryptographic signature verification** (`PaperForge.verify_signatures/2`), **PAdES-LTV** (`PaperForge.Security.LTV` RFC 3161 TSA + `/DSS`), **Factur-X / ZUGFeRD** (`PaperForge.factur_x/3`), built-in MIT sRGB ICC v2.1 profile (`icc_profile: :srgb`), PDF/A-3b, and **PDF/UA-1** accessibility (`PaperForge.prepare_pdf_ua/2`). |
| **Production Runtime** | Constant-memory 10,000+ page `PaperForge.stream_to_file/3`, supervised lock-free ETS `PaperForge.Cache` (`max_templates`, `max_fonts`, `max_subsets`, singleflight anti-stampede), configurable `compression_level: 0..9`, `PaperForge.Runtime.CircuitBreaker`, `PaperForge.Telemetry`, and `PaperForge.Runtime.LiveDashboard`. |

---

## Installation

Add `paper_forge` to `mix.exs` (requires Elixir `~> 1.19`; zero external binaries or native compilers):

```elixir
def deps do
  [
    {:paper_forge, "~> 1.7"}
  ]
end
```

---

## Quick Start

### 1. Build a Paginated PDF in Elixir (`PaperForge.Flow`)

```elixir
alias PaperForge.{Color, Flow}

navy = Color.rgb(0.06, 0.15, 0.22)
teal = Color.rgb(0.05, 0.58, 0.53)

{doc, _report} =
  PaperForge.new(compress: true, compression_level: 6)
  |> PaperForge.metadata(title: "Quarterly Report", author: "PaperForge")
  |> PaperForge.page_template(
    :report,
    size: :a4,
    margins: [top: 52, right: 44, bottom: 52, left: 44],
    header: "ACME CORP  ·  QUARTERLY REPORT",
    footer: "Page {page} of {total}"
  )
  |> PaperForge.layout(
    fn flow ->
      flow
      |> Flow.heading("Q4 Financial Summary", level: 1, color: navy)
      |> Flow.paragraph("Generated natively on the BEAM with zero browser dependencies.")
      |> Flow.table(
        ["Region", "Revenue", "Growth", "Status"],
        [
          ["North America", "$4.2M", "+18.4%", Flow.cell("Ahead", align: :center, color: teal, border_color: teal)],
          ["Europe", "$3.1M", "+14.2%", Flow.cell("On Track", align: :center, color: navy, border_color: navy)]
        ],
        header_fill_color: navy,
        header_color: Color.white(),
        header_font: :helvetica_bold,
        repeat_header: true
      )
    end,
    template: :report
  )

:ok = PaperForge.write(doc, "quarterly_report.pdf")
```

## Phoenix Quick Start

Use [Phoenix Quick Start](#phoenix-quick-start) with [`PHOENIX.md`](PHOENIX.md) for `send_download/3`, chunked HTTP streaming, and LiveView async downloads:

```elixir
# In your application.ex supervision tree (shares compiled templates, fonts & subsets via ETS):
children = [
  {PaperForge.Cache, max_templates: 128, max_fonts: 32, max_subsets: 256}
]

# In a Phoenix Controller (compression_level: 1 for lowest-latency live downloads):
pdf_binary =
  PaperForge.new(compress: true, compression_level: 1)
  |> PaperForge.flow(fn flow -> Flow.heading(flow, "Invoice ##{invoice.number}") end)
  |> PaperForge.to_binary()

send_download(conn, {:binary, pdf_binary},
  filename: "invoice-#{invoice.number}.pdf",
  content_type: "application/pdf",
  disposition: :inline
)
```

See [`PHOENIX.md`](PHOENIX.md) for chunked streaming and LiveView async download patterns.

---

## Declarative `.paperforge` Templates & Live Preview CLI

Author reusable, versioned JSON templates with design tokens, reusable styles, and full editor validation (`priv/paperforge.schema.json`):

```bash
# Live hot-reload browser preview while editing (pure OTP :gen_tcp, zero extra deps):
mix paper_forge.preview examples/paper_forge_1_6_showcase.paperforge --port 4040

# Render a template from the CLI with optional JSON data & theme:
mix paper_forge.render invoice.paperforge --data data.json --output invoice.pdf --cache
```

```elixir
{:ok, source} = PaperForge.Declarative.load("examples/paper_forge_1_6_showcase.paperforge")
{:ok, doc, _layout} = PaperForge.Declarative.render(source, %{"customer" => "Acme"})
:ok = PaperForge.write(doc, "showcase.pdf")
```

In `.paperforge` blocks, literal currency strings like `"$"` and `"$842M"` pass through cleanly, `"\\$colors.navy"` escapes a literal dollar prefix, and text blocks support `"line_breaking": "knuth_plass"`, `"hyphenate": "en" | "es"`, `"direction": "rtl" | "auto"`, and `"kerning": true`. See [`DECLARATIVE.md`](DECLARATIVE.md) and [`VISUAL_BLOCKS.md`](VISUAL_BLOCKS.md).

---

## Executive Vector Charts, Forms & Media

### Upgraded Vector Charts (`PaperForge.Chart`)

Supports `:bar`, `:horizontal_bar`, `:line`, `:area`, `:scatter`, `:pie`, and `:donut` — with single-series or multi-series data, rounded bar caps (`bar_radius`), Fritsch-Carlson monotone cubic Bézier splines (`smooth: true`), white-haloed markers, auto-width horizontal labels, rounded card borders (`border_color`, `border_radius`), and `:donut` center KPI callouts:

```elixir
flow
|> Flow.chart(
  [
    %{name: "FY 2025", color: Color.rgb(0.58, 0.64, 0.72), data: [{"Q1", 158}, {"Q2", 174}, {"Q3", 186}, {"Q4", 193}]},
    %{name: "FY 2026", color: Color.rgb(0.05, 0.58, 0.53), data: [{"Q1", 188}, {"Q2", 204}, {"Q3", 218}, {"Q4", 232}]}
  ],
  chart_type: :bar,
  title: "Quarterly Revenue ($M)",
  width: 500,
  height: 220,
  bar_radius: 4,
  border_color: Color.rgb(0.85, 0.89, 0.93),
  border_radius: 8,
  show_legend: true
)
|> Flow.chart(
  [{"Storage", 42}, {"Solar", 29}, {"HVDC", 19}, {"Dispatch", 10}],
  chart_type: :donut,
  title: "CapEx Allocation (%)",
  width: 500,
  height: 185,
  value_suffix: "%",
  center_value: "$310M",
  center_label: "Total CapEx"
)
```

### Images (WebP Lossless & Lossy, PNG, JPEG) & Deduplication

- Native pure-Elixir support for **JPEG**, **PNG** (with alpha `/SMask`), and **WebP** — both **Lossless (`VP8L`)** and **Lossy (`VP8` keyframes + `VP8X` `ALPH` alpha)** via `PaperForge.Images.WebP`.
- Automatic **SHA-256 deduplication** of both Image XObjects and shared `/SMask` alpha streams across pages.

### Interactive Forms, SVG, QR, Barcodes & Math

- `PaperForge.AcroForm`: text, checkbox (with integrated `label:`), radio groups (with per-option `label:`), combo boxes (with vector dropdown chevron), buttons, grayscale/CMYK/RGB styling, and data export.
- `PaperForge.SVG` (including rounded `<rect rx ry>`), `Flow.qr_code/3`, `Flow.barcode/3`, and native `PaperForge.Math` (fractions, roots, matrices, integrals with math-axis alignment).

---

## Editorial Typography, Fonts & Internationalization

```elixir
# TrueType (.ttf) with automatic pure-Elixir subsetting (default subset: true; -82% PDF size)
# Also supports OpenType CFF (.otf) and TrueType Collections (.ttc via font_index: 0)
doc =
  PaperForge.new()
  |> PaperForge.register_font(:body, path: "fonts/Inter.ttf", subset: true)
  |> PaperForge.register_font(:display, path: "fonts/SourceSans.otf")

# Knuth-Plass optimal paragraph breaking + TeX/Liang hyphenation (:en, :es, or custom patterns)
lines =
  PaperForge.TextWrapper.wrap(long_paragraph,
    width: 320,
    font: :helvetica,
    size: 10.5,
    line_breaking: :knuth_plass,
    hyphenate: :es
  )

# Pairwise kerning (kern Format-0 + OpenType GPOS LookupType 2) & GSUB ligatures
width = PaperForge.TextMetrics.width("AVATAR", font: :body, size: 12, kerning: true)

# RTL / BiDi visual reordering & Arabic contextual shaping (:ltr | :rtl | :auto)
visual_rtl = PaperForge.Fonts.Bidi.reorder("مرحبا 2026 PDF", :rtl)
```

---

## Interoperability, AI/RAG Extraction, Redaction & Diff

PaperForge reads, decrypts, inspects, extracts, edits, redacts, and diffs existing PDFs in pure Elixir:

```elixir
# Open & decrypt AES-128 (R=4) or AES-256 (R=5/6) PDFs
{:ok, pdf} = PaperForge.open("statement.pdf", password: "secret")

# Extract text (plain or with exact {x, y, font_size} coordinates) & structured tables for AI/RAG
pages_with_coords = PaperForge.extract_text(pdf, layout: true)
tables = PaperForge.extract_tables(pdf)
attachments = PaperForge.extract_attachments(pdf)

# Merge, split, extract pages, or stamp an overlay PDF (e.g. corporate letterhead)
{:ok, merged} = PaperForge.merge(["cover.pdf", "body.pdf"])
{:ok, chunks} = PaperForge.split("binder.pdf", [1..2, 3..5])
{:ok, stamped} = PaperForge.overlay("report.pdf", "letterhead.pdf", position: :background)

# Compare two PDF revisions (pages, metadata, line-by-line text, attachments, signatures)
{:ok, report} = PaperForge.diff("contract_v1.pdf", "contract_v2.pdf")

# Physically strip PII from PDF content streams & metadata (zero bytes left extractable)
{:ok, clean} =
  PaperForge.redact(pdf,
    patterns: [:emails, :credit_cards, :ssn, :curp, :rfc, ~r/SECRET-\d+/],
    replacement: "[REDACTED]",
    scrub_metadata: true
  )

# Append-only incremental update preserving existing digital signatures
:ok = PaperForge.write_incremental_file(signed_pdf_binary, updated_doc, "signed_updated.pdf")
```

Inspect any PDF from the terminal with `mix paper_forge.inspect document.pdf`. See [`INTEROPERABILITY.md`](INTEROPERABILITY.md).

---

## Security, PAdES-LTV, Factur-X & PDF/UA-1 Compliance

### Hybrid E-Invoicing (Factur-X / ZUGFeRD / CFDI + PDF/A-3b)

```elixir
# Attaches structured XML with /AFRelationship, built-in sRGB ICC profile, and Factur-X 1.0 XMP
invoice_doc =
  doc
  |> PaperForge.factur_x(factur_x_xml,
    filename: "factur-x.xml",
    conformance_level: :en16931,
    title: "Invoice INV-2026-0042"
  )

:ok = PaperForge.Compliance.validate(invoice_doc, profile: :pdf_a_3b)
```

See [`INVOICING.md`](INVOICING.md) and [`examples/factur_x_invoice.exs`](examples/factur_x_invoice.exs) for the complete Factur-X / ZUGFeRD / CFDI + PAdES workflow.

### PAdES Digital Signatures & Long-Term Validation (`PaperForge.Security.LTV`)

```elixir
# 1. Sign with PAdES
{:ok, signed_pdf} = PaperForge.Signature.sign(pdf_binary, certificate: {:pkcs8, key_path: key, cert_path: cert})

# 2. Build RFC 3161 TSA request & embed /DSS (/Certs, /OCSPs, /CRLs, /VRI) via incremental append
tsa_req_der = PaperForge.Security.LTV.build_timestamp_request(signed_pdf, hash_alg: :sha256)
{:ok, ltv_pdf} = PaperForge.Security.LTV.add_dss(signed_pdf, %{certs: [issuer_der], ocsps: [ocsp_der]})
# 3. Cryptographically verify /ByteRange digests & PKCS#7 signatures (RSA, RSA-PSS, ECDSA)
{:ok, [%{valid?: true, digest_valid?: true, signature_valid?: true}]} =
  PaperForge.verify_signatures(ltv_pdf)
```

### PDF/UA-1 Accessibility & Encryption

```elixir
accessible = PaperForge.prepare_pdf_ua(doc, lang: "en", title: "Accessible Report")
:ok = PaperForge.Compliance.validate(accessible, profile: :pdf_ua_1)

encrypted = PaperForge.encrypt(doc, user_password: "reader", owner_password: "owner", algorithm: :aes_256)
```

---

## High-Scale Streaming & Production Observability

### Constant-Memory 10,000+ Page Streaming (`43,193 pages/s`)

```elixir
alias PaperForge.Page

{:ok, %{pages: 10_000, bytes: bytes}} =
  1..10_000
  |> Stream.map(fn i ->
    Page.new(size: :a4, origin: :top_left)
    |> Page.text("Statement Page #{i} — Account #ACCT-#{i}", x: 48, y: 60, size: 11)
  end)
  |> PaperForge.stream_to_file("statements_10k.pdf", compress: true, compression_level: 1)
```

### LiveDashboard, Telemetry & CircuitBreaker

```elixir
# Real-time operational snapshot (cache hit rates, BEAM memory, registered Telemetry events)
snapshot = PaperForge.Runtime.LiveDashboard.snapshot()
metrics = PaperForge.Runtime.LiveDashboard.metric_definitions()
IO.puts(PaperForge.Runtime.LiveDashboard.format_report())
```

See [`PRODUCTION.md`](PRODUCTION.md) for bounded concurrency, `PaperForge.Cache`, `PaperForge.Runtime.CircuitBreaker`, and memory guardrails.

---

## Low-Level `PaperForge.Page` API

For pixel-exact coordinate drawing (`origin: :top_left` or `:bottom_left`):

```elixir
alias PaperForge.{Color, Page}

page =
  Page.new(size: :a4, origin: :top_left)
  |> Page.rectangle(x: 40, y: 40, width: 515, height: 64, fill: true, stroke: false, fill_color: Color.rgb(0.06, 0.15, 0.22))
  |> Page.text("Exact Coordinate Header", x: 56, y: 78, size: 18, font: :helvetica_bold, color: Color.white())
  |> Page.line(x1: 40, y1: 120, x2: 555, y2: 120, color: Color.gray(0.8), width: 0.75)

doc = PaperForge.new() |> PaperForge.add_page(page)
```

---

## Documentation & Guides

| Guide | Topic |
| --- | --- |
| [`BENCHMARKS.md`](BENCHMARKS.md) | Reproducible latency, concurrency, streaming, and A/B benchmarks |
| [`INVOICING.md`](INVOICING.md) | Hybrid e-invoicing (Factur-X / ZUGFeRD / CFDI) with PDF/A-3b & PAdES |
| [`PHOENIX.md`](PHOENIX.md) | `send_download/3`, chunked streaming, LiveView, and `PaperForge.Cache` |
| [`PRODUCTION.md`](PRODUCTION.md) | Supervision, memory limits, `CircuitBreaker`, `compression_level`, and subsetting |
| [`INTEROPERABILITY.md`](INTEROPERABILITY.md) | Opening, decrypting, extracting, redacting, diffing, composing, and incremental writes |
| [`DECLARATIVE.md`](DECLARATIVE.md) | `.paperforge` JSON format, tokens, styles, themes, and CLI |
| [`VISUAL_BLOCKS.md`](VISUAL_BLOCKS.md) | Composable visual blocks (`container`, `row`, `block_grid`, `badge`, `button`) |
| [`MIGRATING.md`](MIGRATING.md) | Upgrading across `1.x` releases |
| [`CHANGELOG.md`](CHANGELOG.md) | Full release history |

---

## Scope Boundaries

PaperForge is intentionally a pure-Elixir PDF engine — not a headless web browser:
- **Not a full browser engine**: arbitrary JavaScript execution or full browser CSS layout is out of scope (use `.paperforge`, `Flow`, or the built-in HTML/Markdown importer).
- **WebP**: both lossless (`VP8L`) and lossy (`VP8` keyframes + `VP8X`/`ALPH`) are decoded natively in pure Elixir; animated multi-frame WebP (`ANIM`) is out of scope.
- **Signatures**: PAdES signing, cryptographic `/ByteRange` + `:public_key` verification (`PaperForge.verify_signatures/2`), RFC 3161 TSA request generation, and `/DSS` LTV embedding are included; external CA trust-store / online OCSP fetching is left to your HTTP client.

---

## Development & Verification

```bash
mix format --check-formatted
mix compile --warnings-as-errors
mix test
mix test.fuzz
mix credo --strict
mix docs --warnings-as-errors
```

## Contributing & License

Contributions are welcome — see [`CONTRIBUTING.md`](CONTRIBUTING.md), `AGENTS.md`, and [`CODE_OF_CONDUCT.md`](CODE_OF_CONDUCT.md).
Released under the MIT License — see [`LICENSE`](LICENSE).
