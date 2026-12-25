# PaperForge v1.8.0 Usage Rules

Welcome to PaperForge v1.8.0. This guide provides practical rules and patterns for Elixir and Phoenix applications.

## 1. Choosing the Right API

- **`PaperForge.Flow`**: Programmatic document layout and composition for fluid, paginated documents.
- **`PaperForge.Declarative`**: JSON/declarative template authoring (`.paperforge` files) for dynamic document generation.
- **`PaperForge.Page`**: Precise low-level vector drawing, coordinates, and custom positioning.
- **`PaperForge.open/2`**: Universal interoperability to inspect, extract, and modify existing PDFs.

## 2. Deprecation Warnings

> [!CAUTION]
> **Never** use deprecated functions in v1.7.0:
> - `PaperForge.add_flow/4` (use `PaperForge.flow/2` and document flows instead)
> - `PaperForge.layout_flow/4`
> - `PaperForge.add_table/4` (use block definitions or declarative tables)

## 3. Phoenix & Oban Production Patterns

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

### Constant-Memory Streaming for Large PDFs (10,000+ Pages)
For large reports, use `PaperForge.stream_to_file/3` (or `PaperForge.stream_to_binary/2` for in-memory streaming) with tunable `compression_level: 0..9` to keep memory flat:
```elixir
path = Path.join(System.tmp_dir!(), "report-#{Ecto.UUID.generate()}.pdf")

try do
  PaperForge.stream_to_file(document, path, compression_level: 6)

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

## 4. v1.7.0 & v1.8.0 Capabilities

- **Themes & Composable Layout (`v1.8.0`)**: Built-in presets (`:minimal`, `:corporate`, `:editorial`, `:modern`, `:dark`) via `PaperForge.theme/1` / `PaperForge.Theme.extend/2`; `PaperForge.Flow` builders `box/3`, `row/3`, `column/3`, `callout/3`, `kpi_card/4`, `progress_bar/3`, `divider/2`, `timeline/3`, `badge/3`, and `sparkline/3`; Box Model upgrades (per-side padding/borders, percentage/`:fill` widths, `justify:`, `shadow`, `opacity`, `background_gradient`), rich inline spans (`background`, `underline`, `strikethrough`, `superscript`, `subscript`), and `striped: true` tables.
- **Charts v2 & Declarative Formatters (`v1.8.0`)**: `:stacked_bar`, `:stacked_horizontal_bar`, `:sparkline`, threshold `annotations:`, `value_formatter:` (`:currency | :percent | :compact`), and safe `.paperforge` pipe filters (`currency`, `number`, `percent`, `upper`, `lower`, `capitalize`, `default`).
- **Deep PDF Analysis, Optimization & Editing (`v1.8.0`)**: `PaperForge.analyze/2` (page geometry, fonts, images with effective DPI preflight, security threat flags, size bloat breakdown), `PaperForge.optimize/2` / `optimize_with_report/2`, `PaperForge.n_up/3`, `PaperForge.extract_images/2`, `PaperForge.extract_links/2`, `PaperForge.search_text/3`, plus `crop_pages/4`, `resize_pages/4`, `stamp_pages/3`, `add_page_numbers/2`, `add_bates_numbers/3`, `fill_form/3`, `flatten_forms/2`, `add_annotation/4`, `remove_annotations/2`, `scrub_metadata/2`, `sanitize/2`, `insert_pages/4`, `replace_pages/4`, `set_outlines/3`, and diagonal/tiled `add_watermark/3`.

- **Live Preview & Mix Tasks**: Preview `.paperforge` templates with hot reload via `mix paper_forge.preview template.paperforge [--port 4040]`, validate with `mix paper_forge.validate`, and render with `mix paper_forge.render`.
- **AI/RAG Extraction**: Extract positioned layout text with `PaperForge.extract_text(pdf, layout: true)`, structured tables with `PaperForge.extract_tables/2`, and embedded files with `PaperForge.extract_attachments/1`.
- **PDF Composer**: Combine and reshape PDFs using `PaperForge.merge/2`, `PaperForge.split/2`, `PaperForge.extract_pages/2`, `PaperForge.overlay/3`, and incremental updates via `PaperForge.write_incremental/3`.
- **Real PII Redaction & PDF Diff**: Permanently remove sensitive content with `PaperForge.redact/2` (presets `:emails`, `:credit_cards`, `:ssn`, `:curp`, `:rfc`, `:phones`, plus `scrub_metadata: true`) and compare documents with `PaperForge.diff/3`.
- **Enterprise Compliance & LTV**:
  - **Factur-X / ZUGFeRD**: Generate PDF/A-3b + Factur-X 1.0 XMP invoices with `PaperForge.factur_x/3` (see `INVOICING.md`), or set `icc_profile: :srgb` and attach files via `Document.attach/4`.
  - **PDF/UA Accessibility**: Prepare tagged accessible PDFs with `PaperForge.prepare_pdf_ua/2` (`profile: :pdf_ua_1`).
  - **PAdES Signing, Verification & LTV**: Sign with PAdES, verify `/ByteRange` digests, PKCS#7/CMS signatures, and X.509 trust chains via `PaperForge.verify_signatures/2` (`trust_store:` option; `PaperForge.Signature.verify/2`), and build RFC 3161 TSA requests / embed `/DSS` validation stores via `PaperForge.Security.LTV` (`build_timestamp_request/2`, `add_dss/3`, `inspect_dss/1`).
  - **Encryption & Decryption**: AES-128 and AES-256 encryption, plus decryption of AES-256 (R=5/6), AES-128 (R=4), and legacy RC4-128 (V=2, R=3) / RC4-40 (V=1, R=2) PDFs via `PaperForge.open/2`.
- **Typography & Media**:
  - OpenType `.otf` (CFF) and `.ttc` font collections, direct `TJ` `GPOS`/`kern` kerning (`kerning: true`), and `GSUB` ligature emission (`ligatures: true`).
  - Optimal paragraph breaking with Knuth-Plass (`line_breaking: :knuth_plass`) and TeX/Liang hyphenation (`hyphenate: :en | :es | :fr | :de | :pt`).
  - RTL/BiDi layout and Arabic contextual shaping (`direction: :rtl | :auto`).
  - WebP Lossless (`VP8L`), WebP Lossy (`VP8`), and `VP8X` `"ALPH"` images plus automatic SHA-256 Image & `/SMask` deduplication.

## 5. Security & Limits

- Keep passwords, signing keys, and secrets at write-time only in Elixir code; **never** store credentials inside `.paperforge` templates.
- Always validate declarative templates prior to runtime using `mix paper_forge.validate` and `priv/paperforge.schema.json`.
