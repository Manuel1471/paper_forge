# PaperForge v1.8.0 Usage Rules

Welcome to PaperForge v1.8.0. This guide provides practical rules and patterns for Elixir (`~> 1.15`, OTP 26–29) and Phoenix applications. PaperForge is **100% pure Elixir & OTP** with zero required external dependencies (pure-OTP PKCS#12 + PAdES signing, AES-128/256 encryption, native QR v1–40, HTML + CSS engine, and full PDF parser/editor).

## 1. Choosing the Right API

- **`PaperForge.from_html/2`**: Modern HTML + CSS to PDF engine (~95% PDF CSS: Flexbox, CSS Grid, combinators ` ` / `>` / `+` / `~`, pseudo-classes `:first-child` / `:last-child` / `:only-child` / `:nth-child()` / `:empty` / `:not()`, `::before`/`::after`, `@media print`, `@page` margin boxes with `counter(page)`/`counter(pages)`, `var()`, `calc()`, `hsl()`/`hsla()`, `inline-block`, and `position: absolute`).
- **`PaperForge.Flow` & `PaperForge.Layout.Components`**: Programmatic document layout and composable UI primitives (`box/3`, `row/3`, `column/3`, `callout/3`, `kpi_card/4`, `progress_bar/3`, `divider/2`, `timeline/3`, `badge/3`, `sparkline/3`).
- **`PaperForge.Templates`**: Turnkey business templates (`invoice/2`, `receipt/2`, `statement/2`, `report/2`) built on `PaperForge.Theme` (`:minimal`, `:corporate`, `:editorial`, `:modern`, `:dark` via `PaperForge.theme/1` / `PaperForge.Theme.extend/2`).
- **`PaperForge.Declarative`**: JSON/declarative template authoring (`.paperforge` files) with safe pipe filters (`currency`, `number`, `percent`, `upper`, `lower`, `capitalize`, `default`).
- **`PaperForge.Page`**: Precise low-level vector drawing, coordinates, and custom positioning.
- **`PaperForge.open/2` & `PaperForge.PDF.Editor`**: Unified interoperability to inspect, audit, extract, optimize, and modify existing PDFs.

### Facade Return-Contract Convention

- Every fallible `PaperForge` facade operation exposes `{:ok, result} | {:error, reason}` (or `:ok | {:error, reason}`) paired with a bang `!` variant that raises `ArgumentError`.
- Use `PaperForge.audit/2` / `audit!/2` for deep PDF analysis, `PaperForge.inspect_document/1` / `fetch_inspection/2` for structural inventory, `PaperForge.fetch_text/2` / `extract_text!/2` for text extraction, and `PaperForge.redact/2` / `redact!/2` for content redaction.
- Call specialized operations directly on their canonical modules: `PaperForge.PDF.Editor`, `PaperForge.PDF.Transformation`, `PaperForge.PDF.Inspection`, `PaperForge.PDF.Analyzer`, `PaperForge.PDF.StreamWriter`, `PaperForge.PDF.IncrementalWriter`, and `PaperForge.Interoperability`.

## 2. Removed Legacy Functions

> [!CAUTION]
> Legacy `add_flow/4`, `layout_flow/4`, and `add_table/4` (and `PaperForge.Legacy.*`) have been removed in v2.0. Always use `PaperForge.layout/3` with `PaperForge.Flow`.

## 3. Phoenix, LiveView & Oban Production Patterns

### Phoenix Controller PDF Download
```elixir
def download_invoice(conn, %{"id" => id}) do
  pdf = Invoices.generate_pdf(id)

  conn
  |> put_resp_content_type("application/pdf")
  |> put_resp_header("content-disposition", "attachment; filename=\"invoice-#{id}.pdf\"")
  |> send_download({:binary, pdf})
end
```

### Phoenix LiveView & Oban Integrations (`v1.8.0`)
- **`PaperForge.Integrations.LiveView`**: Stream progress updates and push rendered PDF downloads directly from LiveView processes without blocking the socket.
- **`PaperForge.Integrations.Oban`**: Background PDF generation workers with structured telemetry, retry-safe deterministic rendering, and bounded memory usage.

### Constant-Memory Streaming for Large PDFs (10,000+ Pages)
For large reports, use `PaperForge.PDF.StreamWriter.stream_to_file/3` (or `PaperForge.PDF.StreamWriter.stream_to_binary/2` for in-memory streaming) with tunable `compression_level: 0..9` to keep memory flat:
```elixir
path = Path.join(System.tmp_dir!(), "report-#{Ecto.UUID.generate()}.pdf")

try do
  PaperForge.PDF.StreamWriter.stream_to_file(pages, path, compression_level: 6)

  conn
  |> put_resp_content_type("application/pdf")
  |> put_resp_header("content-disposition", "attachment; filename=\"report.pdf\"")
  |> send_chunked(200)
  |> then(fn conn ->
    File.stream!(path, 65_536)
    |> Enum.reduce_while(conn, fn chunk, c ->
      case chunk(c, chunk) do
        {:ok, updated_conn} -> {:cont, updated_conn}
        {:error, :closed} -> {:halt, c}
      end
    end)
  end)
after
  File.rm(path)
end
```

### Supervision Tree & Observability Setup
Configure caching (including font subset caching via `max_subsets: 256`), circuit breakers, and task supervisors in your application supervisor:
```elixir
children = [
  {PaperForge.Cache, max_templates: 128, max_fonts: 64, max_subsets: 256},
  {PaperForge.Runtime.CircuitBreaker, []},
  {Task.Supervisor, name: MyApp.TaskSupervisor}
]
```
Expose runtime health and Telemetry metrics with `PaperForge.Runtime.LiveDashboard` (`snapshot/0`, `metric_definitions/0`, `format_report/0`).

## 4. v1.8.0 Capabilities

- **Modern HTML + CSS Engine**: `PaperForge.from_html/2` compiles HTML + modern CSS (Flexbox, CSS Grid, combinators, pseudo-classes, `::before`/`::after`, `@media print`, `@page` margin boxes with `counter(page)`/`counter(pages)`, `var()`, `calc()`, `hsl()`, `inline-block`, `position: absolute`, gradients, shadows) directly into PaperForge's native Box Model Layout IR.
- **Themes, Components & Templates**: `PaperForge.Theme` (`:minimal`, `:corporate`, `:editorial`, `:modern`, `:dark` via `PaperForge.theme/1` / `PaperForge.Theme.extend/2`), `PaperForge.Layout.Components`, and `PaperForge.Templates` (`invoice/2`, `receipt/2`, `statement/2`, `report/2`); Box Model upgrades (per-side padding/borders, percentage/`:fill` widths, `justify:`, `shadow`, `opacity`, `background_gradient`), rich inline spans (`background`, `underline`, `strikethrough`, `superscript`, `subscript`), and `striped: true` tables.
- **Charts v2 & Native QR**: `:stacked_bar`, `:stacked_horizontal_bar`, `:sparkline`, threshold `annotations:`, `value_formatter:` (`:currency | :percent | :compact`), and native pure-Elixir QR code generation (versions 1–40).
- **Unified Inspection, Audit & Editing**:
  - Open any PDF with `PaperForge.open/2` and run comprehensive preflight/security/compliance checks with `PaperForge.audit/2` (page geometry, fonts, images with effective DPI preflight, security threat flags, size bloat breakdown).
  - Binary-or-Document extraction: `PaperForge.fetch_text/2` (`layout: true`), `PaperForge.PDF.Inspection.extract_tables/2`, `PaperForge.PDF.Inspection.extract_attachments/1`, `PaperForge.PDF.Analyzer.extract_images/2`, `PaperForge.PDF.Analyzer.extract_links/2`, and `PaperForge.PDF.Analyzer.search_text/3` accept either a PDF binary or an opened `%PaperForge.Document{}`.
  - `PaperForge.PDF.Editor`, `PaperForge.PDF.Transformation`, and `PaperForge.PDF.IncrementalWriter`: `Editor.optimize/2` / `optimize_with_report/2`, `Editor.n_up/3`, `PaperForge.merge/2`, `PaperForge.split/2`, `PaperForge.Interoperability.import_pages/2`, `PaperForge.overlay/3`, `Editor.crop_pages/4`, `Editor.resize_pages/4`, `Editor.stamp_pages/3`, `Editor.add_page_numbers/2`, `Editor.add_bates_numbers/3`, `Editor.fill_form/3`, `Editor.flatten_forms/2`, `Editor.add_annotation/4`, `Editor.remove_annotations/2`, `Editor.scrub_metadata/2`, `Editor.sanitize/2`, `Editor.insert_pages/4`, `Editor.replace_pages/4`, `Editor.set_outlines/3`, diagonal/tiled `Transformation.add_watermark/3`, and incremental updates via `PaperForge.PDF.IncrementalWriter.write/3`.
- **Real PII Redaction & PDF Diff**: Permanently remove sensitive content with `PaperForge.redact/2` (presets `:emails`, `:credit_cards`, `:ssn`, `:curp`, `:rfc`, `:phones`, plus `scrub_metadata: true`) and compare documents with `PaperForge.diff/3`.
- **Enterprise Compliance & Accessibility**:
  - **CFDI 4.0 (SAT Mexico)**: Generate compliant CFDI invoices with native QR verification codes via `PaperForge.Compliance.CFDI` (`PaperForge.cfdi_invoice/2`).
  - **Factur-X / ZUGFeRD**: Generate PDF/A-3b + Factur-X 1.0 XMP invoices with `PaperForge.factur_x/3` (see `INVOICING.md`), or set `icc_profile: :srgb` and attach files via `Document.attach/4`.
  - **Automatic PDF/UA-1 Accessibility**: Enable `auto_tag: true` during flow layout or call `PaperForge.prepare_pdf_ua/2` (`profile: :pdf_ua_1`) for tagged accessible PDFs.
- **Pure-OTP PAdES Signing, LTV & Encryption**:
  - Sign PDFs with zero external binaries using `PaperForge.Signature.Providers.OTP` (pure-OTP PKCS#12 parsing, cryptographically random IVs, `visible: true` signature appearances, `multiple: true` incremental multi-signature chains, RFC 3161 timestamps via `tsa_fun:`/`tsa_url:` + `auto_ltv: true` `/DSS` embedding).
  - Verify `/ByteRange` digests, PKCS#7/CMS signatures, and X.509 trust chains with `PaperForge.verify_signatures/2` (`trust_store:` option; `PaperForge.Signature.verify/2`), and manage LTV stores via `PaperForge.Security.LTV` (`build_timestamp_request/2`, `add_dss/3`, `inspect_dss/1`).
  - AES-128 and AES-256 encryption, plus decryption of AES-256 (R=5/6), AES-128 (R=4), and legacy RC4-128 (V=2, R=3) / RC4-40 (V=1, R=2) PDFs via `PaperForge.open/2`.
- **Typography, Media & Live Preview**:
  - OpenType `.otf` (CFF) and `.ttc` font collections, direct `TJ` `GPOS`/`kern` kerning (`kerning: true`), and `GSUB` ligature emission (`ligatures: true`).
  - Optimal paragraph breaking with Knuth-Plass (`line_breaking: :knuth_plass`), TeX/Liang hyphenation (`hyphenate: :en | :es | :fr | :de | :pt`), and RTL/BiDi layout with Arabic contextual shaping (`direction: :rtl | :auto`).
  - WebP Lossless (`VP8L`), WebP Lossy (`VP8`), and `VP8X` `"ALPH"` images plus automatic SHA-256 Image & `/SMask` deduplication.
  - Preview `.paperforge` templates with hot reload via `mix paper_forge.preview template.paperforge [--port 4040]`, validate with `mix paper_forge.validate`, and render with `mix paper_forge.render`.

## 5. Security & Limits

- Keep passwords, signing keys, PKCS#12 bundles, and secrets at write-time only in Elixir code; **never** store credentials inside `.paperforge` templates.
- Always validate declarative templates prior to runtime using `mix paper_forge.validate` and `priv/paperforge.schema.json`.
