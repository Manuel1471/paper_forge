# PaperForge

[![CI](https://github.com/Manuel1471/paper_forge/actions/workflows/ci.yml/badge.svg)](https://github.com/Manuel1471/paper_forge/actions/workflows/ci.yml)

> **Pure-Elixir document engineering for the BEAM.**
>
> Build, typeset, secure, extract, redact, diff, optimize, stream, and transform PDFs entirely in Elixir — with zero browsers, zero NIFs, and zero native dependencies.

[![A three-page executive financial and grid report generated entirely with PaperForge](docs/assets/paperforge-1-6-showcase.png)](https://github.com/Manuel1471/paper_forge/blob/main/examples/paper_forge_1_6_showcase.exs)

*The 3-page report above (**14.9 KB** native PDF) is rendered directly from [`examples/paper_forge_1_6_showcase.paperforge`](examples/paper_forge_1_6_showcase.paperforge) via [`examples/paper_forge_1_6_showcase.exs`](examples/paper_forge_1_6_showcase.exs).*

---

## Project Status

| Signal | Status |
| --- | --- |
| Current Release | **`v1.8.0`** (stable `1.x` SemVer contract) |
| Runtime | **100% Pure Elixir / OTP** (`elixir ~> 1.15`) — no Chrome, no `wkhtmltopdf`, no Ghostscript, no NIFs |
| Verification | **877** tests + StreamData fuzz properties + SHA-256 golden digests · **0** compiler/ExDoc warnings · **0** `mix credo --strict` issues · **10/10 CI** (`Elixir 1.15–1.20`, `qpdf`, `Poppler`, `pyHanko`, Mozilla `pdf.js` corpus, `pdftoppm` 150 DPI visual regression) |
| Package & Docs | [Hex.pm](https://hex.pm/packages/paper_forge) · [HexDocs](https://hexdocs.pm/paper_forge) · [Changelog](CHANGELOG.md) |

---

## Performance Snapshot (`v1.8.0`)

Measured on Apple Silicon (`Elixir 1.20.2`, `OTP 29`, `10` schedulers, `mix run benchmarks/v1_8_suite.exs`):

| Workload | Output Size | 1 Process | 10 Processes (Total) | Notes |
| :--- | ---: | ---: | ---: | :--- |
| **Small** (1 page native) | **1.2 KB** | **31,521 PDFs/s** *(0.02 ms)* | **32,733 PDFs/s** *(up to 64,103/s Flow)* | Direct PageCompiler fast-paths |
| **HTML + CSS Invoice** (1 page, ~99% CSS Paged Media) | **1.7 KB** | **8,082 PDFs/s** *(0.12 ms)* | **23,687 PDFs/s** *(46,455/s simple)* | Pure-Elixir binary `HTMLParser` + supervised ETS CSS cache |
| **Medium** (18 pages · 500-row table) | **22.5 KB** | **681 PDFs/s** *(1.39 ms)* | **2,031 PDFs/s** | **~36,556 pages/s** concurrent |
| **Large** (179 pages · 5,000-row table) | **225.3 KB** | **32.2 PDFs/s** *(30.83 ms)* | **83.8 PDFs/s** | **~15,005 pages/s** concurrent |
| **Streaming 10,000 Pages** (`PaperForge.PDF.StreamWriter.stream_to_file/3`) | **3.38 MB** | **50.45 ms** *(19.8 PDFs/s)* | **78.4 PDFs/s** | **~783,800 pages/s** in constant O(1) page memory |
| **Parse / Audit / Extract** (264 pages · 5,000 rows) | **291 KB** | **2.75 ms** parse · **1.43 ms** audit | **6.32 ms** extract *(parallel opt-in)* | **96k–184k pages/s** pure Elixir |

See [`BENCHMARKS.md`](BENCHMARKS.md) and [`benchmarks/v1_8_suite.exs`](benchmarks/v1_8_suite.exs) for methodology, p95 values, and reproduction commands.

---

## Choose Your Entry Point

| Goal | Entry Point | Guide |
| --- | --- | --- |
| **Build PDFs in Elixir** | `PaperForge.Flow`, `PaperForge.Theme`, `PaperForge.Templates`, `PaperForge.Chart` | [`VISUAL_BLOCKS.md`](VISUAL_BLOCKS.md) |
| **Compile HTML + CSS to PDF** | `PaperForge.render_html/2`, `PaperForge.from_html/2` (~99% CSS Paged Media) | [`VISUAL_BLOCKS.md`](VISUAL_BLOCKS.md) |
| **Design with `.paperforge`** | `PaperForge.Declarative` + `mix paper_forge.preview` + JSON Schema | [`DECLARATIVE.md`](DECLARATIVE.md) |
| **Analyze & Extract (AI/RAG)** | `PaperForge.audit/2`, `PaperForge.fetch_text/2`, `PaperForge.PDF.Inspection`, `PaperForge.PDF.Analyzer` | [`INTEROPERABILITY.md`](INTEROPERABILITY.md) |
| **Edit, Optimize & Secure Existing PDFs** | `PaperForge.PDF.Editor`, `PaperForge.redact/2`, `PaperForge.Signature`, `PaperForge.Security.LTV` | [`INTEROPERABILITY.md`](INTEROPERABILITY.md) |
| **Stream 10,000+ Pages & Workers** | `PaperForge.PDF.StreamWriter`, `Integrations.Oban`, `Integrations.LiveView` | [`PRODUCTION.md`](PRODUCTION.md) |

---

## Installation

Add `paper_forge` to `mix.exs` (requires Elixir `~> 1.15`; zero external binaries or native compilers):

```elixir
def deps do
  [
    {:paper_forge, "~> 1.8"}
  ]
end
```

*Full ISO/IEC 18004 QR codes (`PaperForge.QRCode.Native`, versions 1–40) and PAdES signing/verification (`PaperForge.Signature.Providers.OTP`, PKCS#8, PKCS#12, encrypted PDFs, X.509 `trust_store:`) work out of the box on Elixir `1.15+`. Optionally add `{:qiroex, "~> 1.0"}` (Elixir `1.18+`) or `{:sign_core, "~> 0.1.4"}` + `{:soft_signer, "~> 0.1.0"}` (Elixir `1.19+`) for external SignCore/HSM workflows.*

---

## Quick Start

### 1. Build a Styled PDF with `PaperForge.Flow` + `PaperForge.Theme`

```elixir
alias PaperForge.{Flow, Theme}

theme = PaperForge.theme!(:corporate)

{doc, _report} =
  PaperForge.new(compress: true, compression_level: 6)
  |> PaperForge.metadata(title: "Quarterly Report", author: "PaperForge")
  |> PaperForge.page_template(
    :report,
    Theme.page_options(theme,
      size: :a4,
      header: "ACME CORP  ·  QUARTERLY REPORT",
      footer: "Page {page} of {total}"
    )
  )
  |> PaperForge.layout(
    fn flow ->
      flow
      |> Flow.heading("Q4 Financial Summary", Theme.heading_options(theme, level: 1))
      |> Flow.row(
        [
          Flow.kpi_card("Revenue", "$4.2M", delta: "+18.4%", trend: :up),
          Flow.kpi_card("Gross Margin", "68.2%", delta: "+2.1%", trend: :up)
        ],
        gap: 12
      )
      |> Flow.callout("Generated natively on the BEAM with zero browser dependencies.", variant: :info)
      |> Flow.table(
        ["Region", "Revenue", "Growth", "Status"],
        [
          ["North America", "$4.2M", "+18.4%", "Ahead"],
          ["Europe", "$3.1M", "+14.2%", "On Track"]
        ],
        Theme.table_options(theme, striped: true, repeat_header: true)
      )
    end,
    template: :report
  )

:ok = PaperForge.write(doc, "quarterly_report.pdf")
```

## Phoenix Quick Start

Use [Phoenix Quick Start](#phoenix-quick-start) with [`PHOENIX.md`](PHOENIX.md) for `send_download/3`, chunked HTTP streaming, and LiveView async downloads:

```elixir
# In application.ex (shares compiled templates, fonts & TTF subsets via ETS):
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

### 3. Open, Repair, Analyze, Extract & Edit an Existing PDF

```elixir
alias PaperForge.PDF.{Analyzer, Editor, Inspection, TextExtractor}

# Open (auto-repairs damaged/corrupt XRef tables with repair: true)
{:ok, pdf} = PaperForge.open("statement.pdf", password: "secret", repair: true)

# Single-pass document intelligence (pages, fonts, labels, metadata, links, images, tables)
{:ok, report} = PaperForge.audit(pdf)
{:ok, structured} = Analyzer.extract_structured(pdf)

# Multi-column XY-Cut reading order, Type3 font decoding & RAG-ready Markdown
{:ok, markdown} = TextExtractor.extract_markdown(pdf, reading_order: :auto)
tables = Inspection.extract_tables(pdf)

# Repair, attach files, set logical page labels, stamp, impose 2-up & deduplicate streams
{:ok, repaired} = Editor.repair("damaged.pdf")
{:ok, with_xml} = Editor.add_attachment(pdf, "invoice.xml", xml_bytes, mime_type: "application/xml")
{:ok, labeled} = Editor.set_page_labels(with_xml, [{1, style: :roman_lower}, {3, style: :decimal, prefix: "A-"}])
{:ok, stamped} = Editor.stamp_pages(labeled, "CONFIDENTIAL", angle: 45, opacity: 0.2)
{:ok, handout} = Editor.n_up(stamped, 2, size: :a4, border: true)
{:ok, compact, opt_report} = Editor.optimize_with_report(handout, deduplicate_streams: true)

# Cryptographically verify PAdES /ByteRange + PKCS#7 signatures with X.509 trust store
{:ok, [%{valid?: true, trusted?: true}]} =
  PaperForge.verify_signatures(pdf, trust_store: [issuer_cert_der])
```

For declarative `.paperforge` templates, hot-reload preview (`mix paper_forge.preview`), Factur-X e-invoicing, PAdES-LTV, PDF/UA-1, Knuth-Plass typography, and WebP/SVG/Math rendering, see the guides below.

---

## AI Agents, Skills & MCP Server

PaperForge ships a built-in, zero-dependency pure-Elixir **Model Context Protocol (MCP)** server (`mix paper_forge.mcp`) alongside a complete AI agent skill (`skills/paper_forge/SKILL.md`) and Elixir usage guide (`usage-rules.md`).

Connect PaperForge directly to **Claude Code**, **Cursor**, **Antigravity**, or **Gemini CLI**:

```json
{
  "mcpServers": {
    "paper_forge": {
      "command": "mix",
      "args": ["paper_forge.mcp", "--root", "."]
    }
  }
}
```

The MCP server (`PaperForge.MCP.Server`) exposes 11 workspace-scoped tools: `list_capabilities`, `render_html`, `render_template`, `render_declarative`, `render_cfdi`, `audit_pdf`, `extract_pdf`, `edit_pdf`, `sign_pdf`, `verify_signatures`, and `prepare_compliance`. Point your agent at `skills/paper_forge/SKILL.md` and `usage-rules.md` for full `v1.8.0` API idioms and invariants.

---

## Guides & Documentation Map

| Guide | Topic |
| --- | --- |
| [`PHOENIX.md`](PHOENIX.md) | `send_download/3`, chunked streaming, LiveView, and `PaperForge.Cache` |
| [`DECLARATIVE.md`](DECLARATIVE.md) | `.paperforge` JSON format, themes, safe formatters, schema, and CLI |
| [`VISUAL_BLOCKS.md`](VISUAL_BLOCKS.md) | Composable box model (`box`, `row`, `column`, `block_grid`, `kpi_card`, `badge`) |
| [`INTEROPERABILITY.md`](INTEROPERABILITY.md) | Opening, decrypting, analyzing, extracting, editing, `n_up/3`, `optimize/2`, `redact/2`, `diff/3` |
| [`INVOICING.md`](INVOICING.md) | Hybrid e-invoicing (Factur-X / ZUGFeRD / CFDI) with PDF/A-3b & PAdES |
| [`PRODUCTION.md`](PRODUCTION.md) | Supervision, 10k-page streaming, `CircuitBreaker`, `LiveDashboard`, and memory limits |
| [`BENCHMARKS.md`](BENCHMARKS.md) | Reproducible latency, concurrency, streaming, and A/B benchmarks |
| [`MIGRATING.md`](MIGRATING.md) | Upgrading across `1.x` releases |
| [`CHANGELOG.md`](CHANGELOG.md) | Full release history |

---

## Module Stability

| Tier | Scope | Modules |
| --- | --- | --- |
| **Core Stable** | Production-ready `1.x` SemVer contract | `PaperForge`, `PaperForge.Flow`, `PaperForge.Page`, `PaperForge.Theme`, `PaperForge.Declarative`, `PaperForge.Cache`, `PaperForge.PDF.Analyzer`, `PaperForge.PDF.Composer`, `PaperForge.PDF.Editor`, `PaperForge.PDF.StreamWriter`, `PaperForge.Signature` (standard PAdES signing & verification), `PaperForge.Compliance` |
| **Experimental / Evolving** | Functional pure-Elixir implementations whose heuristics or edge-case behavior may evolve | `PaperForge.Images.WebP` (`VP8 ` lossy decoding), `PaperForge.Fonts.Bidi`, `PaperForge.Layout.KnuthPlass`, `PaperForge.Signature.Providers.OTP` (signing already-encrypted PDFs) |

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

Contributions are welcome — see [`CONTRIBUTING.md`](CONTRIBUTING.md) and [`CODE_OF_CONDUCT.md`](CODE_OF_CONDUCT.md).
Released under the MIT License — see [`LICENSE`](LICENSE).
