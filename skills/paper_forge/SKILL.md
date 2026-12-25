---
name: paper-forge
description: Guide agents in building, rendering, inspecting, extracting, composing, redacting, and transforming PDF documents using PaperForge v1.7.0 APIs, declarative JSON templates, and Elixir/Phoenix best practices.
---

# PaperForge Agent Skill (`v1.7.0`)

Use this skill when helping users design, generate, validate, extract, compose, redact, or transform PDF documents in Elixir and Phoenix applications using PaperForge `v1.7.0`.

## Key Capabilities & Workflows

1. **API Selection**:
   - Use `PaperForge.Flow` for programmatic layouts (supports `line_breaking: :knuth_plass`, `hyphenate: :en | :es | :fr | :de | :pt`, `direction: :rtl | :auto`, direct `TJ` `kerning: true`, `GSUB` `ligatures: true`, OpenType `.otf`/`.ttc`, and WebP Lossless `VP8L` + Lossy `VP8` + `VP8X` `"ALPH"` with SHA-256 image & `/SMask` deduplication).
   - Use `PaperForge.Declarative` or `.paperforge` JSON templates for declarative components and pages.
   - Use `PaperForge.Page` for exact vector coordinates.
   - Use `PaperForge.open/2` for opening, inspecting, extracting, and incremental updates.

2. **Extraction, Composition, Redaction & Diff**:
   - **AI/RAG Extraction**: `PaperForge.extract_text(pdf, layout: true)`, `PaperForge.extract_tables/2`, and `PaperForge.extract_attachments/1`.
   - **PDF Composer**: `PaperForge.merge/2`, `PaperForge.split/2`, `PaperForge.extract_pages/2`, and `PaperForge.overlay/3`.
   - **PII Redaction & Diff**: `PaperForge.redact/2` (presets `:emails`, `:credit_cards`, `:ssn`, `:curp`, `:rfc`, `:phones`, `scrub_metadata: true`) and `PaperForge.diff/3`.

3. **Enterprise Compliance & LTV**:
   - **Factur-X / PDF/A-3b**: `PaperForge.factur_x/3` (Factur-X 1.0 XMP + PDF/A-3b; see `INVOICING.md`).
   - **PDF/UA**: `PaperForge.prepare_pdf_ua/2` (`profile: :pdf_ua_1`).
   - **PAdES Verification, LTV & Legacy Decryption**: Cryptographically verify `/ByteRange` + PKCS#7/CMS signatures via `PaperForge.verify_signatures/2`, manage RFC 3161 + `/DSS` via `PaperForge.Security.LTV`, and open AES-256 / AES-128 / legacy RC4-128 (`V=2, R=3`) & RC4-40 (`V=1, R=2`) PDFs via `PaperForge.open/2`.

4. **CLI, Validation & Live Preview**:
   - Ensure declarative templates conform to `priv/paperforge.schema.json`.
   - Validate with `mix paper_forge.validate`, render with `mix paper_forge.render`, and live-preview with `mix paper_forge.preview template.paperforge [--port 4040]`.

5. **Production Phoenix, Streaming & Observability**:
   - Send binaries via `send_download(conn, {:binary, pdf})`.
   - Stream 10,000+ page reports in constant memory via `PaperForge.stream_to_file/3` or `PaperForge.stream_to_binary/2` with `compression_level: 0..9` (and `File.stream!` + cleanup for chunked HTTP responses).
   - Configure supervision with `{PaperForge.Cache, max_templates: 128, max_fonts: 64, max_subsets: 256}`, `PaperForge.Runtime.CircuitBreaker`, and task supervisors.
   - Monitor runtime health and Telemetry via `PaperForge.Runtime.LiveDashboard` (`snapshot/0`, `metric_definitions/0`, `format_report/0`).

6. **Prohibitions**:
   - Never recommend deprecated functions (`add_flow/4`, `layout_flow/4`, `add_table/4`).
   - Never embed passwords or encryption keys inside `.paperforge` declarative JSON templates.
