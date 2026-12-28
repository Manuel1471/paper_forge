---
name: paper-forge
description: Guide agents in building, styling, rendering, inspecting, analyzing, editing, extracting, composing, redacting, signing, verifying, and transforming PDF documents using PaperForge v1.8.0 APIs, HTML/CSS Paged Media, declarative JSON templates, pure-OTP PAdES signatures, and the built-in MCP server.
---

# PaperForge Agent Skill (`v1.8.0`)

Use this skill when helping users design, generate, style, validate, analyze, edit, extract, compose, redact, sign, verify, or transform PDF documents in Elixir and Phoenix applications using PaperForge `v1.8.0` (100% pure Elixir/OTP, zero browsers, zero NIFs).

## 1. HTML + CSS Paged Media (~99% PDF CSS)

Use `PaperForge.render_html/2` (`render_html!/2`) for direct binary output or `PaperForge.from_html/2` for a `%PaperForge.Document{}` you can further modify, sign, or write:

- **Selectors & Cascade**: full combinators (` `, `>`, `+`, `~`), attribute selectors, `:first-child`, `:nth-child`, `:first-of-type`, `:nth-of-type`, `:nth-last-child`, `:not`, `!important`, `@media print`, `::before` / `::after`, and custom CSS counters (`counter-reset`, `counter-increment`, `counter(name, style)`).
- **Paged Media & Fonts**: `@page`, `@page :first`, `:left`, `:right` margin boxes with `counter(page)` / `counter(pages)` and `content: none`; real `@font-face` TTF/OTF loading; opt-in `css_px_ratio: 0.75` for browser-parity sizing.
- **Layout**: Flexbox (mixed `:intrinsic` + `flex: 1`, `flex-wrap`, `align-self`), 2D CSS Grid (`grid-template-columns`, `grid-template-rows`, `grid-template-areas`, `grid-area`, `grid-column: span N`, `grid-row: span N`), `position: absolute`, `display: inline-block`, `margin: 0 auto`, auto-`breakable: true` containers, and `<col>`/`<th>` table column widths.
- **Visuals, Units & Text**: `calc()` / `min()` / `max()` / `clamp()`, `hsl()` / `hsla()`, `vw`/`vh`/`ch`/`mm`/`cm`/`in`/`rem`/`em`, per-corner `border-radius`, `box-shadow`, angled/multi-stop `linear-gradient` & `radial-gradient`, `background-image` & `<img src="data:image/...">` Data URIs (PNG/JPEG/WebP/SVG), `transform: rotate(...)`, `overflow: hidden` PDF clipping, `text-overflow: ellipsis`, `white-space: nowrap`, `text-indent`, and `word-spacing`.

```elixir
{:ok, pdf_binary} =
  PaperForge.render_html(html,
    css_px_ratio: 0.75,
    base_dir: "priv/static"
  )
```

## 2. Native Elixir Flow, Themes, Templates & CFDI 4.0

- **`PaperForge.Flow` & `PaperForge.Theme`**: built-in presets `:minimal | :corporate | :editorial | :modern | :dark` via `PaperForge.new(theme: :corporate)` or `PaperForge.theme!/1`. Composable blocks: `box`, `row`, `column`, `callout`, `kpi_card`, `progress_bar`, `divider`, `timeline`, `badge`, `sparkline`, per-side Box Model padding/borders/justify/shadow/gradients, `flex_wrap: true`, `breakable: true`, rich inline spans, `striped: true` tables, `:stacked_bar`/`:sparkline`/threshold `annotations` charts, `line_breaking: :knuth_plass`, `hyphenate: :en | :es | :fr | :de | :pt`, `direction: :rtl | :auto`, `TJ` `kerning: true`, `GSUB` `ligatures: true`, `.otf`/`.ttc` fonts, and pure-Elixir WebP (`VP8L`/`VP8`/`VP8X` `"ALPH"`).
- **Ready-to-Use Templates (`PaperForge.Templates`)**: `invoice/2`, `receipt/2`, `statement/2`, and `report/2` for instant production layouts.
- **CFDI 4.0 (México SAT)**: `PaperForge.cfdi_invoice/2` (`PaperForge.Compliance.CFDI`) — XXE-safe `:xmerl_sax_parser` XML parsing, official SAT verification QR URL, Cadena Original TFD builder, and printable PDF generation.
- **Automatic PDF/UA-1 Accessibility (`auto_tag: true`)**: pass `auto_tag: true` to `PaperForge.layout(doc, fun, auto_tag: true)` to automatically build `/StructTreeRoot`, `/ParentTree`, `/MarkInfo`, `/Lang`, and `pdfuaid:part` XMP (also `PaperForge.prepare_pdf_ua/2` and `PaperForge.factur_x/3` for Factur-X / PDF/A-3b).
- **Declarative `.paperforge` & Low-Level `Page`**: use `PaperForge.Declarative` (validated against `priv/paperforge.schema.json`, supporting top-level `"theme"` and safe pipe formatters `currency`, `number`, `percent`, `upper`, `lower`, `capitalize`, `default`; CLI: `mix paper_forge.validate`, `mix paper_forge.render`, `mix paper_forge.preview`), or `PaperForge.Page` for exact vector coordinates.

## 3. Pure-OTP Security & Signatures

Zero external binaries (`openssl` is never required):

- **PAdES Signing (`PaperForge.Signature.Providers.OTP`)**:
  - Key formats: PKCS#8 PEM/DER and pure-OTP PKCS#12 (`PaperForge.Security.PKCS12`, PBES2/AES-CBC).
  - Algorithms: RSA and curve-matched ECDSA P-256 / P-384 / P-521 (`:ES256`, `:ES384`, `:ES512`).
  - Workflows: `visible: true` vector signature appearances, `multiple: true` incremental multi-signature chains, and `tsa_url:` / `tsa_fun:` + `auto_ltv: true` for RFC 3161 timestamps and `/DSS` LTV (`PaperForge.Security.LTV`).
- **Verification & Decryption**:
  - `PaperForge.verify_signatures/2` verifies `/ByteRange` digests, PKCS#7/CMS signatures, and X.509 certificate chains via `trust_store:` (DER/PEM certs or `:system`).
  - `PaperForge.open/2` decrypts AES-256 (`R=5/6`), AES-128 (`R=4`), and legacy RC4-128 (`R=3`) / RC4-40 (`R=2`) PDFs.

## 4. Unified Facade Contracts (`{:ok, _} | {:error, _}` & `!`)

`PaperForge` exposes consistent tagged-tuple and bang `!` pairs accepting either a `%PaperForge.Document{}` or a raw PDF binary/path:

- **Open, Audit & Extract**: `PaperForge.open/2` (`repair: true | :auto` for damaged XRefs), `PaperForge.audit/2` (`audit!/2`), `PaperForge.inspect_document/1` (`fetch_inspection/2`), `PaperForge.fetch_text/2` (`extract_text!/2`, `layout: true`, `reading_order: :auto | :columns | :layout | :stream` with XY-Cut multi-column ordering & Type3 font decoding), `PaperForge.PDF.TextExtractor.extract_markdown/2` (RAG-ready GFM Markdown), `PaperForge.diff/3`; and on specialized modules: `PaperForge.PDF.Inspection.extract_tables/2`, `extract_attachments/1`, `PaperForge.PDF.Analyzer.extract_structured/2` (single-pass intelligence), `extract_fonts/2`, `extract_page_labels/2`, `extract_metadata/2`, `extract_images/2`, `extract_links/2`, and `search_text/3`.
- **Safe Redaction**: `PaperForge.redact/2` (`redact!/2`) physically removes matched PII (`:emails`, `:credit_cards`, `:ssn`, `:curp`, `:rfc`, `:phones`, custom regex, `scrub_metadata: true`) from content streams and Form XObjects.
- **Editing, Repair, Imposition & Optimization**: `PaperForge.merge/2`, `PaperForge.split/2`, `PaperForge.overlay/3` (plus `!` variants), `PaperForge.Interoperability.import_pages/2`, `PaperForge.PDF.Transformation` (`delete_pages/2`, `reorder_pages/2`, `rotate_pages/3`, `update_metadata/2`, `normalize/1`, `add_watermark/3`), and `PaperForge.PDF.Editor` (`repair/2`, `add_attachment/4`, `remove_attachments/2`, `set_page_labels/2`, `set_viewer_preferences/2`, `optimize/2`, `optimize_with_report/2` with SHA-256 stream deduplication, `n_up/3`, `crop_pages/4`, `resize_pages/4`, `stamp_pages/3`, `add_page_numbers/2`, `add_bates_numbers/3`, `fill_form/3`, `flatten_forms/2`, `add_annotation/4`, `remove_annotations/2`, `scrub_metadata/2`, `sanitize/2`, `insert_pages/4`, `replace_pages/4`, `set_outlines/3`).

## 5. Production Integrations, Streaming & Observability

- **Background Jobs & LiveView**: use zero-dependency `PaperForge.Integrations.Oban` for async job rendering and `PaperForge.Integrations.LiveView` for non-blocking LiveView PDF downloads; use `send_download(conn, {:binary, pdf})` in Phoenix controllers.
- **Constant-Memory Streaming**: stream 10,000+ page documents in O(1) page memory with `PaperForge.PDF.StreamWriter.stream_to_file/3` or `PaperForge.PDF.StreamWriter.stream_to_binary/2` (`compression_level: 0..9`).
- **Supervision & Telemetry**: supervise `{PaperForge.Cache, max_templates: 128, max_fonts: 64, max_subsets: 256}` and `PaperForge.Runtime.CircuitBreaker`; observe metrics with `PaperForge.Runtime.LiveDashboard` (`snapshot/0`, `metric_definitions/0`, `format_report/0`).

## 6. Built-in MCP Server (`mix paper_forge.mcp`)

PaperForge ships a pure-Elixir stdio MCP server (`PaperForge.MCP.Server`) so AI agents can directly render, inspect, extract, edit, sign, verify, and validate PDFs inside a workspace root.

Add to Claude Code, Cursor, Antigravity, or Gemini CLI MCP config:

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

### Exposed MCP Tools (11)

1. `list_capabilities` — Discover supported PaperForge features, templates, themes, and compliance profiles.
2. `render_html` — Render HTML + CSS Paged Media to PDF.
3. `render_template` — Render built-in `PaperForge.Templates` (`invoice`, `receipt`, `statement`, `report`).
4. `render_declarative` — Compile and render `.paperforge` declarative JSON templates with data bindings.
5. `render_cfdi` — Parse CFDI 4.0 XML and render its official SAT printable PDF representation.
6. `audit_pdf` — Run deep structural, DPI preflight, security threat, and bloat audits on a PDF.
7. `extract_pdf` — Extract text (plain or XY-Cut layout), GFM Markdown, single-pass structured intelligence, tables, fonts, page labels, metadata, links, attachments, or search matches.
8. `edit_pdf` — Repair damaged PDFs, attach/remove files, set page labels, stamp, watermark, impose (`n_up`), merge, split, redact, sanitize, diff, or optimize PDFs with stream deduplication.
9. `sign_pdf` — Apply pure-OTP PAdES digital signatures (PKCS#8/PKCS#12, RSA/ECDSA, visible, multiple, TSA/LTV).
10. `verify_signatures` — Cryptographically verify `/ByteRange` digests, PKCS#7 signatures, and X.509 trust chains.
11. `prepare_compliance` — Prepare and validate PDF/A-3b, Factur-X, and PDF/UA-1 compliance.

## 7. Prohibitions & Invariants

- Never recommend removed legacy functions (`add_flow/4`, `layout_flow/4`, `add_table/4`).
- Never embed passwords, private keys, or secrets inside `.paperforge` declarative JSON templates.
- Never dynamically create atoms from untrusted input; validate keys and enum values against explicit allowlists.
- Preserve pure-Elixir/OTP design (zero external binaries or native dependencies) and deterministic PDF output.
