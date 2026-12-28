# Changelog

All notable changes to PaperForge will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project follows [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [1.8.0] - 2026-12-24

### Added

- **Modern HTML + CSS Paged Media Engine (~99% PDF CSS — `PaperForge.Import.HTML`, `PaperForge.Import.CSS`, `PaperForge.from_html/2`, `PaperForge.render_html/2`)**: pure-Elixir binary HTML5 parser + supervised ETS CSS cache (`PaperForge.Runtime.CSSCache`), full selector combinators (` `, `>`, `+`, `~`), attribute selectors, structural & type pseudo-classes (`:first-child`, `:nth-child`, `:first-of-type`, `:nth-of-type`, `:nth-last-child`, `:not`), `::before`/`::after` with custom CSS counters (`counter-reset`, `counter-increment`, `counter(name, style)`), `!important`, `@media print`, `@page` / `@page :first` / `:left` / `:right` margin boxes with `counter(page)`/`counter(pages)` and `content: none`, real `@font-face` TTF/OTF loading, opt-in `css_px_ratio: 0.75`, Flexbox (mixed `:intrinsic` + `flex: 1`, `flex-wrap`, `align-self`), 2D CSS Grid (`grid-template-columns`, `grid-template-rows`, `grid-column: span N`, `grid-row: span N`, `grid-template-areas`, `grid-area`), `calc()`/`min()`/`max()`/`clamp()`, `vw`/`vh`/`ch`/`mm`/`cm`/`in`/`rem`/`em`, `hsl()`/`hsla()`, per-corner `border-radius`, `box-shadow`, multi-stop/angled `linear-gradient` & `radial-gradient`, `background-image` & `<img src="data:image/...">` Data URIs (PNG/JPEG/WebP/SVG), `overflow: hidden` PDF clipping, `text-overflow: ellipsis`, `white-space: nowrap`, `text-indent`, `word-spacing`, `transform: rotate(...)`, `position: absolute`, `display: inline-block` centering + `margin: 0 auto`, auto-`breakable: true` containers, and `<col>`/`<th>` table column widths.
- **Built-in Pure-Elixir MCP Server (`PaperForge.MCP.Server`, `mix paper_forge.mcp`) & Upgraded AI Agent Skill (`skills/paper_forge/SKILL.md`)**: stdio Model Context Protocol server exposing 11 workspace-scoped tools (`list_capabilities`, `render_html`, `render_template`, `render_declarative`, `render_cfdi`, `audit_pdf`, `extract_pdf`, `edit_pdf`, `sign_pdf`, `verify_signatures`, `prepare_compliance`) for Claude Code, Cursor, Antigravity, and Gemini CLI, paired with an updated `v1.8.0` agent skill guide.
- **Automatic PDF/UA-1 Structure Tree from `Flow` (`auto_tag: true`)**: `PaperForge.layout(doc, fun, auto_tag: true)` and `PaperForge.Compliance.tag_from_layout/3` automatically build `/StructTreeRoot` (`Document`, `H1`..`H6`, `P`, `L`/`LI`, `Table`/`TR`/`TH`/`TD`, `Figure` with `/Alt`), `/ParentTree`, `/MarkInfo`, `/Lang`, and `pdfuaid:part` XMP.
- **Pure-OTP PKCS#12, ECDSA P-256/P-384/P-521, Visible & Multiple Signatures, and Optional TSA/Auto-LTV**: added `PaperForge.Security.PKCS12` (100% pure Erlang/OTP PBES2/AES-CBC PKCS#12 parser & builder — zero `openssl` binary), curve-matched ECDSA (`:ES256`, `:ES384`, `:ES512`) and RSA signing/verification, random IVs by default when signing encrypted PDFs, `visible: true` vector signature appearances, `multiple: true` incremental signatures, and `tsa_url:` / `tsa_fun:` + `auto_ltv: true` in `PaperForge.Signature.Providers.OTP` (externally verified in CI with `pyHanko`).
- **Unified Facade Contracts & External CI Validation**: added consistent `{:ok, _} | {:error, _}` + bang `!` pairs across the entire `PaperForge` facade (`fetch_text/2`, `extract_text!/2`, `fetch_inspection/2`, `redact_safe/2`, `audit/2`, `audit!/2`, `render_html/2`, `render_html!/2`, and all Editor `!` variants) with `%Document{}`-or-PDF-binary polymorphism and zero breaking changes; added 3 external CI jobs validating compliance & PAdES signatures (`qpdf`, Poppler, `pyHanko`), real-world third-party PDFs (Mozilla `pdf.js` corpus), and 150 DPI pixel-identical visual regression (`pdftoppm`).
- **CFDI 4.0 (México SAT) Printable Representation (`PaperForge.Compliance.CFDI`, `PaperForge.cfdi_invoice/2`)**: XXE-safe `:xmerl_sax_parser` XML parser, official SAT verification QR URL, Cadena Original TFD builder, and ready-to-deliver CFDI 4.0 PDF invoice renderer.
- **Ready-to-Use Templates, Oban/LiveView Integrations & Reproducible Benchmarks**: added `PaperForge.Templates` (`invoice/2`, `receipt/2`, `statement/2`, `report/2`), zero-dependency `PaperForge.Integrations.Oban` & `PaperForge.Integrations.LiveView`, `benchmarks/v1_8_suite.exs`, decoder fuzzing (`test/paper_forge/fuzz_decoders_test.exs`), unified `PaperForge.open/2` (path or binary), binary-or-Document `extract_text/2`/`extract_tables/2`/`extract_attachments/1`, `PaperForge.audit/2`, and `MIGRATING.md` v1.8.0 guide.
- **Elixir `~> 1.15` Compatibility, Pure-OTP PAdES Signer & Native QR Fallback**: lowered minimum Elixir requirement from `~> 1.19` to `~> 1.15` (matching Phoenix 1.8), marked `qiroex`, `sign_core`, and `soft_signer` as `optional: true`, added built-in pure-Elixir/OTP fallbacks `PaperForge.Signature.Providers.OTP` (incremental PAdES PKCS#8 signing via `:crypto` + `:public_key`) and `PaperForge.QRCode.Native` (ISO/IEC 18004 QR encoder) so all features work out of the box on Elixir `1.15+`, and moved `PaperForge.PDF.Redactor` preset regexes out of module attributes for OTP 28 compatibility.
- **Reusable Themes & Design Presets (`PaperForge.Theme`)**: built-in presets (`:minimal`, `:corporate`, `:editorial`, `:modern`, `:dark`) via `PaperForge.theme/1`, `PaperForge.theme!/1`, and automatic inheritance from `PaperForge.new(theme: :corporate)` / `Document.set_theme/2` into `Flow` page options, headings, paragraphs, tables, and charts.
- **Modern Layout Ergonomics**: Flexbox `flex_wrap: true` (multi-line wrapping rows with `row_gap:`, `justify:`, `valign:`), anchored overlays (`position: :absolute` / `anchor: :top_right | :top_left | :bottom_right | :bottom_left`), breakable multi-page containers (`breakable: true` on `:box`/`:column`), conditional headers/footers (`:first`, `:even`, `:odd`, `:last`, `:default` + `current_heading` running header context), and asymmetric full-height `sidebar:` page frames.
- **Composable Layout & Editorial Components (`PaperForge.Layout.Components` & `PaperForge.Flow`)**: first-class builders `box/3`, `row/3`, `column/3`, `callout/3`, `kpi_card/4`, `progress_bar/3`, `divider/2`, `timeline/3`, `badge/3`, and `sparkline/3`, also available as declarative `.paperforge` blocks.
- **Box Model, Rich Inline Text & Striped Tables**:
  - Per-side padding (`{t, r, b, l}`, `[t, r, b, l]`, `padding_x`, `padding_y`, `padding_top/right/bottom/left`), `margin_top`/`margin_bottom`, percentage (`"30%"`, `{:percent, 30}`) and `:fill` column widths, Flexbox-style `justify:` (`:start | :center | :end | :space_between | :space_around | :space_evenly`), per-side borders (`border_top/right/bottom/left`), `:solid | :dashed | :dotted` border styles, vector `shadow`, `opacity`, and `background_gradient`.
  - Rich text runs in `Flow.rich_text/3` now support inline `background:` highlights, `underline`, `strikethrough`, `superscript`, `subscript`, and `bold`/`italic`/`href` convenience aliases.
  - Opt-in alternating table row striping (`striped: true`, `stripe_color:`) with zero overhead on the default fast path.
- **Charts v2 (`PaperForge.Chart`)**: `:stacked_bar`, `:stacked_horizontal_bar`, compact inline `:sparkline` charts (optional `fill:`, `endpoint_dot:`, `smooth:`), reference/threshold `annotations:`, `value_formatter:` (`:currency | :percent | :compact` or custom function), and `theme:` palette inheritance.
- **Safe Declarative Formatters & Schema v1.8.0**: pure-Elixir pipe filters in `.paperforge` (`currency`, `number`, `percent`, `upper`, `lower`, `capitalize`, `default`) with zero dynamic atoms, top-level `"theme"` resolution, new component blocks, and updated `priv/paperforge.schema.json`.
- **Deep PDF Analysis, Multi-Column XY-Cut Extraction, Type3 Fonts & Structured Markdown (`PaperForge.PDF.Analyzer`, `PaperForge.PDF.TextExtractor`)**:
  - `PaperForge.PDF.Analyzer.analyze/2` / `analyze!/2` (and `PaperForge.audit/2`): comprehensive audit report covering page geometry & standard paper sizes, embedded/subsetted font inventory, image XObject inventory with **effective DPI preflight** checks, security & threat flags (encryption, JavaScript, `/OpenAction`, `/AA`, `/Launch`, external links, embedded files, signatures), structural/size bloat breakdown, orphan object count, and optimization hints.
  - `Analyzer.extract_structured/2` (single-pass document intelligence returning pages, metadata, page labels, fonts, links, images, tables, and text), `Analyzer.extract_fonts/2`, `Analyzer.extract_page_labels/2`, `Analyzer.extract_metadata/2` (`/Info` + XMP), `Analyzer.extract_images/2`, `Analyzer.extract_links/2`, and `Analyzer.search_text/3`.
  - `TextExtractor` upgrades: geometric **XY-Cut multi-column reading order** (`reading_order: :auto | :columns | :layout | :stream` with full-width header/footer band separation), full **Type3 font decoding** (`/Encoding` `/Differences`, Adobe Glyph List + `uniXXXX`, `/CharProcs`, `/FontMatrix`, `/Widths`), and **`TextExtractor.extract_markdown/2`** for RAG-ready GitHub-Flavored Markdown output.
- **Structural XRef Repair & Maximum PDF Editing (`PaperForge.PDF.Parser.Repair`, `PaperForge.PDF.Editor` & upgraded Watermarks)**:
  - `Parser.parse/2` (`repair: true | :auto`) and `Editor.repair/2` / `repair!/2`: pure-Elixir single-pass binary recovery for missing/corrupt `xref`/`startxref`, truncated trailers, garbage header prefixes, and incremental revisions.
  - `Editor.add_attachment/4`, `Editor.remove_attachments/2`, `Editor.set_page_labels/2` (Roman/Alpha/Decimal/Prefix number trees), `Editor.set_viewer_preferences/2`, and **SHA-256 stream deduplication** (`deduplicate_streams: true`) in `optimize/2` & `optimize_with_report/2`.
  - Full editing suite: `n_up/3`, `crop_pages/4`, `resize_pages/4`, `stamp_pages/3`, `add_page_numbers/2`, `add_bates_numbers/3`, `fill_form/3`, `flatten_forms/2`, `add_annotation/4`, `remove_annotations/2`, `scrub_metadata/2`, `sanitize/2`, `insert_pages/4`, `replace_pages/4`, `set_outlines/3`, and upgraded `Transformation.add_watermark/3`.
- **Zero-Failure External Compliance (veraPDF 1.30.4 & Mustang CLI 2.27.0) & Reproducible Benchee Suite**:
  - Deterministic `/ID` emission in `PaperForge.PDF.Writer`, `/TH /Scope /Column` table accessibility attributes, and clean `StructTreeRoot` achieve **0 failed rules (`isCompliant="true"`)** on both `verapdf -f 3b` (146/146) and `verapdf -f ua1` (106/106) plus `overall="valid"` on Mustang CLI 2.27.0 Factur-X validation in CI.
  - Standalone `benchmarks/benchee_suite.exs` (`elixir benchmarks/benchee_suite.exs`) with hardware banner and 6 fixed scenarios, full binary decoder fuzzing (`test/paper_forge/fuzz/decoders_fuzz_test.exs`), modularized `CSS` & `Layout.Engine` submodules, and zero `Process.put/get/delete` in `lib/`.
- **X.509 Trust-Store Signature Verification (`PaperForge.Signature`)**:
  - `PaperForge.verify_signatures/2` now accepts `trust_store:` (DER/PEM certificates or `:system`) to validate signer certificate chains alongside `/ByteRange` digests and PKCS#7/CMS signatures.

### Performance

- **Core Rendering, Layout & Serialization**: per-page font caching and direct canonical fast-paths in `PageCompiler`, flat-tuple option parsing in `Graphics.TextBox`, 4-byte unrolled ASCII/literal scanning in `Graphics.Text` and `Serializer`, 64-bit deterministic `Block` IDs, `TextWrapper.prepare/1`, and single-pass `Visual` option maps cut **Large 179p (5,000 rows)** to **`30.83 ms`** (`83.8 PDFs/s` / ~15,005 pages/s on 10 cores), **Medium 18p** to **`1.39 ms`** (`2,031 PDFs/s` on 10 cores), and **Small 1p** to **`31,521 PDFs/s`** single-process.
- **Streaming, Parsing, Analysis & Extraction**: 64 KB buffered raw I/O + `:zlib.deflateReset` reuse drops **Streaming 10,000p** to **`50.45 ms`** (`78.4 PDFs/s` / ~783,800 pages/s on 10 cores); binary scanning and single-pass folds cut 264-page **`Parser.parse`** to **`2.75 ms`** (96k pages/s), **`Analyzer.analyze`** to **`1.43 ms`** (184k pages/s, 86.6x faster), and **`TextExtractor.extract`** to **`6.32 ms`** with explicit `concurrency: :auto` (41.7k pages/s, keeping `concurrency: 1` safe default for Oban/Phoenix workers).
- **HTML + CSS Engine**: O(1) indexed selector buckets, pure-Elixir binary `HTMLParser`, and supervised ETS `CSSCache` push HTML+CSS rendering to **`8,082 PDFs/s`** (`0.12 ms`, `23,687–46,455 PDFs/s` on 10 cores) for single-page invoices and **`1.68 ms`** (`2,980 PDFs/s` on 10 cores) for complex 2-page FinOps dashboards.

## [1.7.0] - 2026-12-12

### Added

- **Live hot-reload preview CLI (`mix paper_forge.preview`)**: zero-dependency pure-OTP `:gen_tcp` preview server for `.paperforge` templates with automatic browser reload on save (`--port`, `--host`, `--data`, `--root`, `--theme`).
- **Positioned text & table extraction (AI/RAG)**: `PaperForge.PDF.Inspection.extract_text/2` (`layout: true`) returns positioned text spans (`%{text, x, y, font_size}`), and `PaperForge.PDF.Inspection.extract_tables/2` clusters positioned spans into structured rows and aligned columns (`[%{page: n, rows: [[cell]]}]`).
- **PDF Composer (`PaperForge.PDF.Composer`)**: pure-Elixir `merge/2`, `split/2`, `split!/2`, `extract_pages/3`, and `overlay/3` (`overlay!/3` for foreground/background Form XObject stamping) with deterministic indirect-object remapping and bookmark preservation, exposed via `PaperForge.split/2`, `PaperForge.split!/2`, `PaperForge.overlay/3`, and `PaperForge.overlay!/3`.
- **OpenType CFF (`.otf`), TrueType Collections (`.ttc`), `kern`/`GPOS` `TJ` kerning, & `GSUB` ligatures**: `PaperForge.Fonts.TrueType` parses OpenType CFF (`OTTO` / `CFF `) fonts (embedding as `/CIDFontType0` + `/FontFile3`), TrueType Collection containers (`"ttcf"` via `font_index:`), Format-0 `kern` + OpenType `GPOS` (LookupType 2 Format 1/2 + Extension Type 9) kerning tables, and OpenType `GSUB` ligature tables (`PaperForge.Fonts.OpenTypeTables`, LookupType 4 `liga`/`clig`). `PaperForge.Graphics.Text` emits direct `TJ` kerning adjustments (`kerning: true`) and applies `GSUB` ligature substitution (`ligatures: true`).
- **Editorial Typography — Knuth-Plass Line Breaking & TeX/Liang Hyphenation**: opt-in global optimal paragraph breaking (`line_breaking: :knuth_plass` in `PaperForge.TextWrapper` / `PaperForge.Layout.KnuthPlass`) paired with Frank Liang's TeX hyphenation (`PaperForge.Layout.Hyphenation`, built-in `:en`, `:es`, `:fr`, `:de` [1996 reform], and `:pt` pattern sets plus `compile_patterns/1` for custom TeX dictionaries, exposed in `.paperforge` and `priv/paperforge.schema.json`).
- **RTL / BiDi visual reordering & Arabic shaping (`PaperForge.Fonts.Bidi`)**: pure-Elixir BiDi reordering (`direction: :ltr | :rtl | :auto` in `PaperForge.Graphics.Text`) supporting Hebrew/Arabic mixed with LTR text & digits, paired bracket mirroring, and Arabic contextual presentation-form shaping (`Lam-Alef` ligatures included).
- **Factur-X / ZUGFeRD hybrid e-invoicing (`PaperForge.factur_x/3`) & Guide**: attaches structured invoice XML with `/AFRelationship`, embeds the Factur-X 1.0 XMP extension schema (`minimum`, `basic_wl`, `basic`, `en16931`, `extended`), applies the built-in sRGB ICC profile, passes PDF/A-3b validation, and ships [`INVOICING.md`](INVOICING.md) + `examples/factur_x_invoice.exs`.
- **PDF/UA-1 accessibility compliance (`PaperForge.prepare_pdf_ua/2`)**: ensures `/Lang`, `/MarkInfo`, `/StructTreeRoot`, `DisplayDocTitle`, and `pdfuaid:part` XMP metadata, with full `PaperForge.Compliance.validate(doc, profile: :pdf_ua_1)` checking including `Figure` `/Alt` text verification.
- **Declarative, Chart & AcroForm polish**: literal `$` values and `\$` escaping in `.paperforge` templates, auto-width Y-axis category labels on `:horizontal_bar` charts, and integrated `:label` text rendering for `PaperForge.AcroForm` checkboxes and radio buttons.
- **Pure-Elixir WebP Lossless (`VP8L`) & Lossy (`VP8`) image support (`PaperForge.Images.WebP`)**: native decoding of RIFF `VP8L` lossless, RFC 6386 `VP8` lossy keyframes (boolean arithmetic decoder, intra 16x16 & 4x4 `B_PRED`, integer IDCT/IWHT, loop filter, BT.601 YUV->RGB), and `VP8X` `"ALPH"` alpha chunks (uncompressed & VP8L-compressed with all 4 filters), with RGB + RGBA `/SMask` deduplication.
- **Cryptographic Signature Verification (`PaperForge.Signature.verify/2` / `PaperForge.verify_signatures/2`)**: recomputes `/ByteRange` digests and cryptographically verifies PKCS#7 / CMS `SignedData` signatures (RSA PKCS#1 v1.5, RSA-PSS, ECDSA) via `:public_key`, detecting single-byte tampering and supporting post-signature LTV `/DSS` incremental updates.
- **Legacy RC4-128 (`V=2, R=3`) & RC4-40 (`V=1, R=2`) Decryption**: `PaperForge.open/2` now decrypts legacy RC4-encrypted PDFs alongside AES-128 (`R=4`) and AES-256 (`R=5/6`).
- **PAdES-LTV (`PaperForge.Security.LTV`)**: pure-Elixir DER ASN.1 RFC 3161 `TimeStampReq` builder (`build_timestamp_request/2`), `/DSS` (Document Security Store: `/Certs`, `/OCSPs`, `/CRLs`, `/VRI`) incremental appender (`add_dss/3` preserving existing PAdES signatures), and `inspect_dss/1`.
- **Real PII Content Redaction (`PaperForge.redact/2`)**: physically removes/replaces matched emails, credit cards, SSN, CURP, RFC, phones, or custom regex/literal patterns directly inside PDF page content streams and Form XObjects (with optional `scrub_metadata: true`), ensuring zero sensitive text remains extractable.
- **PDF Structural & Text Diff (`PaperForge.diff/3`)**: deterministic comparison of page counts, metadata, page-by-page line diffs, attachments, and signature counts between two PDFs.
- **Constant-Memory Streaming Writer (`PaperForge.PDF.StreamWriter.stream_to_file/3`, `PaperForge.PDF.StreamWriter.stream_to_binary/2`)**: streams lazy `Enumerable` / `Stream` page sequences directly to disk one page at a time for 10,000+ page documents with O(1) page memory.
- **Phoenix LiveDashboard & Telemetry Observability (`PaperForge.Runtime.LiveDashboard`)**: zero-dependency `snapshot/0`, `metric_definitions/0` (ready for `Telemetry.Metrics` / LiveDashboard / Prometheus), and `format_report/0`.

### Performance

- **Image XObject & `/SMask` deduplication**: SHA-256 deduplication of PNG `/SMask` alpha channels in `PaperForge.ImageRegistry` alongside process-local PNG/JPEG decode caching, preventing redundant image and alpha stream embedding across multi-page documents.

## [1.6.0] - 2026-12-11

### Added

- **Incremental (`append-only` / `/Prev`) PDF writing**: `PaperForge.PDF.IncrementalWriter.write/3`, `PaperForge.PDF.IncrementalWriter.write!/3`, and `PaperForge.PDF.IncrementalWriter.write_file/4`, preserving the exact original PDF byte prefix and existing digital signatures.
- **Text and attachment extraction**: `PaperForge.PDF.Inspection.extract_text/2` (decoding `/ToUnicode` CMaps, `WinAnsi`, and standard PDF text operators) and `PaperForge.PDF.Inspection.extract_attachments/1` (extracting decoded `/EmbeddedFiles` payloads with metadata and `/AFRelationship`).
- **Standard AES-128 (`V=4, R=4`) decryption**: `PaperForge.open/2` now decrypts AES-128 encrypted PDFs (both user and owner passwords) alongside AES-256 (`R=5/6`).
- **PDF/A-3b readiness**: packaged MIT-licensed sRGB ICC v2.1 profile (`priv/icc/srgb.icc`, selectable via `icc_profile: :srgb` and `PaperForge.Compliance.default_srgb_icc/0`), `:relationship` option (`/AFRelationship` + catalog `/AF`) in `PaperForge.attach/4`, and PDF/A-3b `/AFRelationship` validation.
- **Declarative CLI & Schema**: new `mix paper_forge.render` CLI task (`--output`, `--data`, `--root`, `--theme`, `--cache`) and complete typed JSON Schema (`priv/paperforge.schema.json`) for text, chart, image, QR, barcode, visual container, and table blocks.
- **AI Developer Experience**: packaged `usage-rules.md`, `skills/paper_forge/SKILL.md`, and repo contributor guides (`AGENTS.md`, `CLAUDE.md`, `GEMINI.md`).

- **TrueType font subsetting (`subset: true` default) & configurable Flate `compression_level`**: pure-Elixir SFNT subsetter preserving GIDs, recursively expanding OpenType composite glyphs (accented characters), stripping non-PDF tables (such as `gvar`, `GSUB`, `GPOS`, `STAT`, `fvar`, `DSIG`), compacting `post` to format 3.0, and recalculating exact `head.checkSumAdjustment` checksums — shrinking embedded Unicode PDFs by **82%** (`71.8 KB` -> `12.9 KB`). Opt out with `subset: false` in `PaperForge.register_font/3`, and tune zlib effort with `compression_level: 0..9` (default `6`) in `PaperForge.new/1`.
- **Visual polish across forms, charts, SVG, math, and visual blocks**:
  - `PaperForge.AcroForm`: full grayscale (`Color.white/0`, `Color.black/0`, `Color.gray/1`) and CMYK color conversion for RGB appearance streams, plus a crisp vector dropdown chevron indicator on `:combo` fields.
  - `PaperForge.Chart`: executive-grade chart upgrades — horizontal bar charts (`chart_type: :horizontal_bar`), rounded bar corners (`bar_radius`), grouped multi-series `:bar` / `:horizontal_bar` and multi-series `:line` / `:area` / `:scatter` with automatic legends, Fritsch-Carlson smooth cubic Bezier splines (`smooth: true`), white-haloed data points, donut center KPI callouts (`center_value`, `center_label`), per-bar `:colors` cycling, rounded card borders (`border_color`, `border_width`, `border_radius`), bold chart titles (`:title_font`), and clean `%` donut legends.
  - Executive `v1.6.0` showcase example (`examples/paper_forge_1_6_showcase.paperforge` and `examples/paper_forge_1_6_showcase.exs`) plus `README.md` showcase preview (`docs/assets/paperforge-1-6-showcase.png`).
  - `PaperForge.SVG`: support rounded corners (`rx` / `ry`) on `<rect>` elements via cubic Bézier curves.
  - `PaperForge.Math`: align integral differential `dx` vertically on the mathematical axis of fractional/tall integrands.
  - Visual blocks (`PaperForge.Flow.visual/4`): auto-center `:badge` and `:button` text vertically (defaulting child `space_before: 0, space_after: 0`) and add `valign: :stretch` for equal-height `:row` / `:block_grid` cards.

### Performance

- **Pure-Elixir TrueType subsetting + bounded `:subset` cache in `PaperForge.Cache`**: path-keyed `{path, mtime, size}` font caching, bounded `:subset` caching of compressed subsets and `/ToUnicode` CMaps, and `O(|used|)` `/W` generation boost Unicode TrueType invoice throughput by **11.8x–13.6x** (`93.5` -> **`1,274 PDFs/s`** single-process; `544` -> **`6,408 PDFs/s`** on 10 processes) while shrinking output size by **82%** (`71.8 KB` -> `12.9 KB`).
- **Batched table border paths & BEAM hot-path rendering optimizations**: grouped/deduplicated `Page.path` table borders per page slice, compile-time 256-entry ASCII width tuples in `PaperForge.Fonts.Metrics`, single-pass float formatting (`:compact`) in `PaperForge.Serializer`, flat iodata accumulation & builtin font fast-path in `PaperForge.PageCompiler`, and direct line compilation push 25-row PDFs to **`15,559 PDFs/s`** (10 processes; **`2,425 PDFs/s`** single-process) and cut 5,000-row (179-page) reports from `768.7 ms` to **`135.2 ms`** (**5.7x faster**, **`30.3 PDFs/s` / ~5,429 pages/s** on 10 processes, and **-58.7% smaller PDF size**).

### Changed

- Updated core documentation, `BENCHMARKS.md`, and interoperability guides for `v1.6.0`.

## [1.5.1] - 2026-12-02

### Added

- Allow flow tables to set independent header font, size, and line height,
  separate horizontal and vertical padding, and per-cell border colors while
  retaining the existing defaults and native multipage row handling.
- Optional supervised `:ets` (`read_concurrency: true`) shared cache (`PaperForge.Cache`) for sharing compiled `.paperforge` templates and parsed TrueType fonts across ephemeral Phoenix/Oban workers, with singleflight / stampede coalescing for both TrueType fonts and declarative templates (`Declarative.compile_cached/3`).
- Public documentation for `PaperForge.Runtime.CircuitBreaker` (`CircuitBreaker.start_link/1` supervision support) and new `[:paperforge, :circuit_breaker, :open]` Telemetry event registered in `PaperForge.Telemetry.events/0`.
- Typed `tableOptions` and `tableCell` definitions in `priv/paperforge.schema.json` covering the `1.5.1` table styling options.
- Reproducible `benchmarks/ab_compare.exs` runner comparing against commit `8862c05`, alongside `StreamData` differential property tests and byte-for-byte SHA-256 deterministic PDF regression tests.
- Expanded `PHOENIX.md` guides covering `send_download/3`, chunked HTTP streaming, and LiveView async downloads.
- Expanded `INTEROPERABILITY.md` guides covering encrypted open, page rotation, watermarking, and re-encryption.

### Changed

- Relax minimum Elixir requirement to `~> 1.19` and run `mix credo --strict` (0 issues across the codebase) plus `mix docs --warnings-as-errors` in CI.
- Move `mix test.fuzz` from `lib/mix/tasks/` to an alias in `mix.exs` so downstream projects do not inherit an internal fuzz task.
- Remove 493 MB of raw campaign logs from `benchmarks/results/` while preserving lightweight benchmark summaries.

### Fixed

- Avoid unnecessary worker spawning and heap copying in the internal runtime timeout guard when `timeout: :infinity`, and flush late worker result messages on timeout.
- Validate `PaperForge.Runtime.CircuitBreaker` options in the caller before invoking the shared server, remove the unused `:name` option from `PaperForge.Cache`, and count uncaught exceptions toward `trip_on: :all` failure thresholds before re-raising.
- Include `form_appearance_options` in the `PaperForge.Document.t()` typespec.

### Deprecated

- Legacy `add_flow/4`, `layout_flow/4`, and `add_table/4` are deprecated in favor of `PaperForge.layout/3` and `PaperForge.Flow`.

### Performance

- Zero-copy serialization in `Serializer` (`5.77x` speedup, `-73.7%` GC words) via single-pass escaping and iodata folding.
- Linear-time `O(N)` line measurement in `TextWrapper` and zero-copy ASCII encoding in `WinAnsi` (`-33.5%` latency on wrapped-prose tables).
- Supervised shared `:ets` (`read_concurrency: true`) cache (`PaperForge.Cache`) boosting concurrent ephemeral worker throughput by `1.39x`.
- Lock-free `:ets` reads in `CircuitBreaker` and optimized in-process execution for `Guard` when `timeout: :infinity`.
- Complete controlled A/B comparison report in [`BENCHMARKS.md`](BENCHMARKS.md) covering 8 workloads with byte-for-byte identical PDF output.

## [1.5.0] - 2026-10-22

### Configurable primitives and concurrent rendering

- Replace experimental business-specific compositions with reusable visual blocks:
  containers, rows, columns, block grids, overlays, shapes, SVG icons, badges,
  linked buttons and clipped/captioned images.
- Measure nested layouts once, align unequal cells, preserve nested navigation,
  and reject overflowing atomic compositions.
- Resolve rich-text styles, design tokens and embedded-font metrics consistently;
  support underline and strikethrough.
- Store block children once and hash child identities to avoid repeated tree copies.
- Consolidate worker telemetry sampling and batch aggregation; expose optional
  initial worker heap sizing while retaining the conservative default.
- Add a four-page declarative visual gallery and regression/benchmark coverage.

### 1.0 / 1.1 layout and runtime review

- Check resource budgets when fast concurrent jobs finish and retain their final
  memory sample; prevent negative minor-GC deltas after counter resets.
- Preserve reentrant cache writes and avoid duplicate FIFO eviction entries.
- Render explicit endnotes, preserve their typography/spacing, and configure
  endnote and table-of-contents headings independently.
- Fit TOC leaders using actual glyph widths and honor indentation and entry gaps.
- Add a three-page native declarative editorial example and regression coverage.

### 1.2 / 1.3 compatibility and presentation review

- Preserve term types in compiled-template cache keys; avoid recursive map-to-list copies.
- Let explicit runtime themes override the template default, including `theme: nil`.
- Resolve chained design tokens with cycle, missing-reference and depth checks.
- Add theme-driven watermark size, color, opacity, angle, margins and offsets,
  rotation-aware centering, automatic fitting and isolated page resources.
- Preserve third-party PieceInfo during protection and include it in fingerprints.
- Make fingerprints stable across writing/reopening compressed PDFs and Unicode
  strings, with incremental hashing of canonical PDF objects.
- Add compact and comfortable variants of a native `.paperforge` example and
  regression coverage for configuration, placement and integrity checks.

### Added

- Shared form styles, inherited declarative styles and token-based x/y/width/height
  geometry, with explicit local overrides and JSON Schema support.
- Independent equation/bibliography heading options; configurable chart legend,
  subtitle and radial sizing; configurable footnote typography and separators.
- Compact/comfortable Lumen themes with smaller native controls, lighter table
  dividers and centralized presentation tokens.

- Eight-page Lumen visual notebook authored entirely in `.paperforge`, with
  independent checks for fields, appearances, Unicode and navigation.
- Form font, size, padding, color and horizontal alignment options; measured
  text fitting, centered button labels and circular radio controls.
- Center/right alignment for measured math blocks within the current column.

- Native vector chart engine with signed scales, readable ticks, bounded dense
  categories, fractional labels, smooth pie/donut sectors and validated legends.
- Declarative groups and sections with page options, expanded chart/navigation
  options, and a 27-page Atlas report authored in `.paperforge` with a chart gallery.

- PDF Interoperability & Transformation Engine: `open/2`, `open!/2`, `page_count/1`,
  `metadata/1`, `forms/1`, `annotations/1`, `attachments/1`, `outlines/1`,
  `signatures/1`, and structured `analyze/1`.
- Byte-oriented syntax reader and xref-driven object loading: xref streams,
  compressed object streams, hybrid references, incremental trailer chains,
  active generations, sparse object IDs, and inherited page resources.
- Bounded Flate, ASCIIHex, ASCII85 and RunLength decoding, filter chains and PNG
  predictors. Standard AES-256 R5/R6 password authentication and decryption.
- `mix paper_forge.inspect` with human-readable/JSON reports and password-env input.
- Page deletion, rotation, reordering, extraction, merging, resource-preserving
  watermarks, selective metadata updates and graph normalization.
- Independent libqpdf/pypdf fixtures, targeted regression tests, expanded fuzz
  seeds and arbitrary-byte mutations. New interoperability and migration guide.

### Fixed

- Math styles now affect measured expressions before layout. Footnote line height
  scales with font size and rendering uses the selected font. Table-wide border
  and vertical-alignment settings reach cells that do not override them.
- Zero-width form borders no longer render as hairlines.

- PDFDocEncoding/Unicode metadata, attachment names and MIME types, annotation
  strings, form values and XMP titles; distinct Unicode CIDs for shared font glyphs.
- Form edits now regenerate appearances; flattening preserves selected appearance
  streams, Unicode fonts, empty fields and non-widget annotations.
- Bounded HTML/SVG parsing without input-driven atoms; UTF-8 and inline SVG are
  preserved. SVG anchors now use actual font metrics.
- Consistent declarative style/template identifiers and custom equation references.
- Nested matrix row heights and integral bounds; centered radial chart legends,
  inset form borders and proportional selection marks.

- Outline titles now use UTF-16BE PDF strings, preserving accented and Unicode
  bookmark labels in readers such as macOS Preview. Independent Atlas readback
  now compares bookmark titles against the original headings.

- SVG UTF-8 parsing and text baseline positioning; zero-height bars and
  overflowing dense chart geometry; radial legend visibility.

- Writer xref generations now match object headers; sparse IDs no longer cause
  allocation proportional to the largest object number.
- Object boundaries no longer depend on regex matches inside strings or streams.
  Root and Info come from trailers; older/free objects do not override active ones.
- Nested page imports retain inherited resources without importing sibling pages
  through Parent backlinks. Reachable stale/broken references fail explicitly.
- Literal-string octal escapes and line continuation, integer precision, old/new
  PDF headers, cyclic stream lengths and decompression resource bounds.

- Automatic layout now reserves wrapped heading heights, scales default leading
  with text/run sizes, and positions text baselines inside allocated boxes.
- Padded paragraphs recalculate capacity after page changes; spacers, separators
  and custom blocks honor bottom margins. Keep-together groups use actual
  pagination and no longer introduce unrelated page breaks.
- Column rendering honors `:size` and `width: :content`; empty columns and
  oversized rich-text glyphs terminate safely. Split table rows and footnotes
  reject impossible minimum heights instead of overflowing.
- Legacy flow/table pagination no longer forces content into insufficient space;
  header-only tables retain their content. Margin structs are validated.
- Placement bounds exclude preceding spacing and footnote separators; redundant
  empty page breaks no longer desynchronize page references. String headers and
  footers are positioned inside their margins.

- Standard Helvetica/Times/Courier content now encodes Latin accents and Windows-1252
  punctuation as WinAnsi bytes, matching the font dictionary instead of emitting UTF-8.
  Unsupported characters raise `FontError` and require an appropriate embedded font.

### Changed

- Math defaults to 11-point Times Roman, with proportional spacing and thin
  rules. Scientific equation labels default to 9.5 points and bibliography
  headings to 12; explicit sizes and heading options remain available.
- Mathematical rows align on their axis, superscripts remain inside measured
  bounds, and matrices use individual row heights instead of inflating every
  row to match the tallest fraction. Added a dedicated declarative visual specimen.

- Import now requires valid xref/trailer structure; incomplete files formerly
  accepted by the classic regex parser return errors. Obsolete incomplete-input
  limit tests were replaced with valid PDFs exercising actual limits.
- The new reader accepts PDF 1.0–1.7 and 2.0 headers; this is not a claim that every
  version-specific feature is interpreted. Existing authoring APIs remain intact.
- Output remains a complete rewrite. Append-only editing, signature verification,
  automatic malformed-file repair, XFA, RC4/AES-128 import, LZW/TIFF predictors and
  document-level catalog merging remain outside this release's supported scope.

## [1.4.5] - 2026-08-26

### Added

- Added document, writer, and classic-PDF parser resource-limit controls for
  maximum objects, raw source stream bytes, and nested PDF value depth.
  `PaperForge.LimitError` stops writer work before final binary assembly, and
  parser aliases preserve `:max_depth` and `:max_stream_size` compatibility.
- Added writer-to-binary-to-parser round-trip coverage, validation contract
  tests, StreamData round-trip properties, mutated-PDF parser fuzz properties,
  and `mix test.fuzz` for the opt-in bounded fuzz profile.
- Added differential Credo and strict compiler checks to GitHub Actions and a
  CI badge plus hardening/fuzzing instructions in the README.
- Added bounded execution for PDF import, diagnostic render, and file export.
  `:timeout` returns a stable `PaperForge.Error` instead of leaving an
  unbounded production operation running.
- Added the stable `PF8xxx` runtime error taxonomy for timeouts, circuit-open
  resources, job resource limits, cancellation, and isolated worker exits.
- Added a pure-Elixir circuit breaker for repeatedly failing PDF resources.
  Parser callers can configure its failure threshold and reset window.
- Added focused timeout, hostile-input, circuit-breaker, temporary-file,
  concurrent determinism, isolation, and declarative atom-safety coverage,
  plus an opt-in repeated-batch soak profile.
- Added hardening guidance to the consolidated README and production guide,
  covering runtime limits, stable failures, circuit behavior, soak testing,
  compatibility checks, and deployment guidance.
- Added OTP 28 alongside OTP 29 to the supported Elixir 1.20.2 CI matrix.

### Changed

- Refactored the classic-PDF parser into explicit matching, limit enforcement,
  object decoding, catalog resolution, stream extraction, and document
  construction steps. The supported PDF subset and structured error contract
  remain unchanged.
- Simplified PDF writer finalization by separating cross-reference and trailer
  emission from object serialization, making the write sequence easier to
  audit without altering generated PDF bytes.
- Refactored the CSS importer into focused rule, selector, and declaration
  parsing helpers. Strict-property validation remains identical while the
  implementation avoids nested control flow.
- Simplified declarative block expansion, conditional evaluation, JSON location
  array traversal, and inherited-theme resolution into smaller helpers with
  the same validation and expansion limits.
- Simplified TrueType cmap format-4 parsing, EXIF orientation discovery, and
  dangling-reference validation into independently testable steps.
- Bounded circuit-breaker state, expired idle failure entries, and made healthy
  outcomes clear prior failures before later retry decisions.
- Scoped timeout cleanup to the exact temporary export owned by the timed-out
  operation, preventing interference with concurrent exports to the same
  destination.
- Restored xref, EOF, corrupted-image, pdfinfo, qpdf, and VeraPDF compatibility
  coverage alongside the new production-hardening tests.
- Made differential strict Credo findings fail CI instead of reporting with a
  muted exit status, and removed the duplicate strict compilation step.
- Replaced nested image-format module references with local aliases and
  clarified the affected authoring test dependency.
- Reduced strict Credo findings from 58 to 31 through source refactoring only;
  no checks were disabled or suppressed. Remaining findings are isolated to
  the largest layout, renderer, form, concurrency, image-decoder, and
  declarative-validation functions for follow-up extraction work.
- Consolidated the documentation set around the README and five focused guides:
  declarative authoring, Phoenix integration, production operations,
  benchmarks, and migration. Removed duplicate standalone API, architecture,
  hardening, interoperability, scientific, and plain-language template files.
- Made parser circuit breaking count runtime failures such as bounded timeouts,
  rather than expected validation errors from malformed documents.
- Export timeout cleanup now removes PaperForge temporary artifacts before a
  timeout result is returned.
- Bumped the package version to `1.4.5` for the Production Hardening release.

### Fixed

- Corrected table-cell baseline placement for both top-left and bottom-left
  page origins. Text now respects cell padding and vertical alignment instead
  of leaking across the upper row border.
- Made the parser fuzz mutator safe after repeated truncation. Byte-flip
  mutations now always select an existing byte, preventing the test harness
  itself from raising before a shortened PDF reaches the parser.

## [1.4.4] - 2026-08-18

### Added

- Added `PaperForge.RenderStats`, the typed measurement result returned by
  `PaperForge.render/2`, with pages, objects, resource counts, serialization
  duration, process memory before and after rendering, reductions, garbage
  collections, cache statistics, output bytes, and a SHA-256 fingerprint.
- Added regression coverage for short repeated text, bounded FIFO cache
  eviction, oversized compression inputs, and TrueType subset reuse when no
  new glyphs are introduced.
- Added `BENCHMARKS.md`, defining the official small, medium, large, and
  concurrent benchmark workloads and comparison methodology.
- Hardened the render-profile runner so zero warmups run zero warmup samples
  and invalid sample counts fail explicitly.

### Changed

- Reused repeated text measurements regardless of short string length, using a
  bounded process-local cache keyed by font identity, size, and text.
- Cached parsed TrueType programs and physical font subsets per source hash and
  glyph signature, while skipping subset reconstruction for text that adds no
  glyphs.
- Removed quadratic list accumulation while materializing footnotes and
  endnotes, and reuse a single flattened placement list for the layout report.
- Accumulate page placements in constant time during pagination and normalize
  their public render order once per completed page.
- Cached calculated default table column widths per block and available width,
  avoiding repeated allocation during large row sets.
- Replaced full cache resets at capacity with FIFO eviction so useful entries
  remain available during large table and report renders.
- Bypassed the compression cache for streams larger than 256 KiB to avoid
  retaining large source binaries in long-running render processes.
- Kept serialized PDF objects as iodata while calculating offsets, avoiding an
  intermediate binary allocation per object before final assembly.
- Updated performance and diagnostics documentation to define process-memory
  measurements precisely and describe the current resource-efficiency model.
- Bumped the package version to `1.4.4`.

## [1.4.3] - 2026-08-16

### Added

- Added `PaperForge.ValidationResult`, which distinguishes blocking structural
  errors from non-blocking authoring warnings with stable PaperForge codes and
  document paths.
- Added warnings for empty documents and unregistered default fonts without
  changing successful validation for otherwise serializable documents.
- Added `PaperForge.inspect_document/1` for a structured inventory of pages,
  PDF objects, fonts, images, forms, links, bookmarks, destinations, security,
  and reusable resources.
- Added `PaperForge.render/2`, returning the generated PDF together with
  serialization time, process-memory, reductions, garbage collections,
  resource counts, output bytes, and an output SHA-256 fingerprint.
- Added configurable `max_file_size`, `max_objects`, `max_depth`, and
  `max_stream_size` limits to
  `PaperForge.Interoperability.parse_pdf/2` for defensive classic-PDF input
  handling.
- Added regression coverage for validation warnings, inspection, render
  diagnostics, output fingerprints, and parser resource limits.
- Added StreamData property coverage that fuzzes declarative identifiers and
  verifies untrusted templates cannot create new BEAM atoms.
- Documented the diagnostics contract and defensive import limits in `API.md`
  and `INTEROPERABILITY.md`.

### Changed

- Bumped the package version to `1.4.3` for the Hardening & Diagnostics
  release line.

## [1.4.2] - 2026-08-12

### Changed

- Reorganized the internal source tree into explicit authoring, document,
  resources, layout, rendering, PDF, security, runtime, and legacy layers
  while preserving all public module names and the stable `PaperForge.Document`
  API.
- Isolated maintained legacy `add_flow/4` and `add_table/4` implementations
  under `PaperForge.Legacy.*`; new documents continue to use the unified Flow
  layout engine.
- Reduced temporary allocation during legacy flow rendering and removed a
  duplicate base-page construction from paginated legacy tables.

### Added

- Added `ARCHITECTURE.md`, documenting the authoring, layout, page-operation,
  document-core, serialization, and output layers along with dependency rules.
- Added regression coverage for declarative identifier safety, embedded-font
  rendering, and invalid PDF page selections.

### Fixed

- Prevented untrusted `.paperforge` templates from creating arbitrary BEAM
  atoms. Declarative fonts use a bounded internal key pool, while new style and
  page-template identifiers remain binary keys without changing the atom-based
  public Elixir API.
- Made `PaperForge.Interoperability.import_pages/3` reject zero, negative,
  out-of-range, and malformed page selections deterministically rather than
  allowing list indexing semantics to select an unintended page.

## [1.4.1] - 2026-08-02

### Added

- Added declarative `fonts` and `font_fallbacks` registries with trusted binary
  sources and root-confined local TrueType paths.
- Added JSON Schema and validation coverage for declarative fonts.

### Fixed

- Fixed Flow measurement of registered TrueType fonts in paragraphs, columns,
  tables, and footnotes.
- Fixed tables falling back to Helvetica during rendering when the document
  default was an embedded font, which corrupted extracted UTF-8 text.
- Fixed declarative embedded fonts being registered too late for a custom
  document default font.

## [1.4.0] - 2026-08-01

### Added

- Added `PaperForge.Import.html/2` for document-oriented HTML to Layout IR,
  including headings, paragraphs, lists, quotes, code, tables, images, inline
  SVG, explicit page breaks, and safe local content handling.
- Added a strict CSS subset with element, class, and ID selectors; colors,
  typography, alignment, dimensions, vertical spacing, and page-break
  properties.
- Added CommonMark import through `PaperForge.Import.markdown/2` using the
  pure-Elixir `earmark_parser` dependency.
- Added declarative `html`, `markdown`, `math`, automatically numbered
  `equation`, `equation_reference`, `bibliography`, `footnote`, `endnotes`, and
  `annotation` blocks to `.paperforge` and its bundled JSON Schema.
- Added root-level declarative AcroForms with text, checkbox, button, radio,
  list, combo, and signature fields, including choices, defaults, tooltips, and
  restricted calculations applied after pagination.
- Added `PaperForge.Interoperability` and a pure-Elixir classic PDF parser for
  selected-page import, ordered document composition, resource inventories,
  graph remapping, and duplicate font/XObject reduction.
- Added `PaperForge.Math`, a measured native Math AST for symbols, rows,
  fractions, roots, matrices, superscripts, subscripts, and bounded integrals.
- Added `PaperForge.Scientific` for numbered equations, named equation
  destinations, page-aware equation references, citations, and bibliographies.
- Added standard `PaperForge.AcroForm` text, checkbox, push-button, radio,
  list, combo, and signature fields with defaults, generated appearances,
  restricted calculations, data import/export, current-document editing, and
  flattening.
- Added underline, strikeout, stamp, free-text, square, circle, ink, and file
  attachment annotations with authors, subjects, colors, reply relationships,
  real EmbeddedFile objects, and review-conversation metadata.
- Added SVG text rendering and inherited font size, weight, style, and anchor
  handling to the existing paths, Bézier curves, groups, transforms, viewBox,
  clipping, and presentation-style pipeline.
- Added focused unit and integration tests for imported markup, PDF page
  composition, Math AST, scientific references, AcroForms, expanded
  annotations, SVG text, and declarative 1.4 blocks.
- Added `INTEROPERABILITY.md` and `SCIENTIFIC.md` with complete examples,
  operational boundaries, and migration guidance.
- Added `investigacion.paperforge`, a six-page fictional photonics study that
  demonstrates declarative scientific layout, Math AST, tables, charts,
  references, AES-256 policy, review fields, and signature metadata, plus a
  minimal runner for protected and digitally signed delivery editions.
- Added native configurable bar, line, area, scatter, pie, and donut charts to
  both `PaperForge.Flow` and `.paperforge`, including palettes, value labels,
  themed backgrounds, label colors, point sizing, line width, and donut
  inner-radius controls. Charts reserve configurable interior padding so marks
  and labels do not touch panel boundaries.
- Added optional declarative `user_password` and `owner_password` values so a
  controlled `.paperforge` template can produce AES-256 output without Elixir
  write options.
- Added per-side declarative page margins for reliable clearance between page
  headers, flowing content, and footers.
- Added declarative `weight` support and real bold/italic built-in font variant
  resolution, with matching text metrics for inline rich-text runs.
- Added declarative text-note and highlight annotations alongside the expanded
  review annotation set.

### Changed

- Improved Math AST baseline conversion, symmetric fraction spacing, radical
  clearance, and symbol advances using the built-in font metrics.
- Added configurable compact AcroForm appearances with rounded corners,
  background and border styling, and checkbox mark styling in both Elixir and
  `.paperforge` templates.
- Preserved tooltip and appearance options when declarative radio groups are
  compiled, matching the other AcroForm field types.
- Corrected paragraph font-weight defaults and weight-aware text measurement,
  and made declarative columns honor `column_gap`, font, weight, color, style,
  and alignment consistently.
- Added `top_left` AcroForm rectangle coordinates for direct alignment with
  flowing layout content while retaining PDF-native `bottom_left` defaults.
- Fixed hexadecimal AcroForm appearance colors so Preview and other PDF
  readers render configured backgrounds, borders, and checks instead of black
  fallback rectangles.
- Improved imported HTML table defaults with vertically centered cells,
  stronger headers, alternating row fills, increased padding, and lighter
  configurable dividers. Expanded the safe CSS subset with table padding,
  line height, border styling, vertical alignment, body/header colors, and
  deterministic `tr:nth-child(even)` striping.
- Expanded practical HTML styling with compound selectors, built-in PDF font
  families, text transformation, block backgrounds and borders, padding,
  hidden content, list styles, hyphenation, widow/orphan controls, paged-media
  breaks, and image fit and position.
- Updated the package metadata, HexDocs extras, README, public API policy,
  migration guide, release examples, and documentation tests for 1.4.0.
- Introduced the project identity "Document engineering for the BEAM" across
  the README, Hex package description, and primary API documentation. The
  README now opens with a generated showcase and a concise document-lifecycle
  diagram before the detailed reference material.
- Reorganized the README around project status, verified compatibility,
  design principles, representative use cases, a reproducible performance
  snapshot, ecosystem boundaries, an HTML-to-PDF comparison, architecture,
  and a concise roadmap so the project can be evaluated quickly.
- Renamed the two maintained release showcases to
  `paper_forge_1_4_showcase.exs` and `paper_forge_1_4_showcase.paperforge`.
- Kept runtime generation free from native compilation, browser processes,
  command-line renderers, and external services.

### Fixed

- Fixed numeric radio-group values so they are normalized to valid PDF names
  and can always be serialized and exported consistently.
- Fixed multiline rich text so inline font, weight, style, color, and URI-link
  options survive word wrapping and pagination.
- Fixed paragraph and rich-text `background_color` rendering, and made grid
  blocks honor their configured font, weight, style, color, and alignment.
- Fixed top-left AcroForm coordinates for pages with offset or inherited
  `MediaBox` geometry.
- Fixed declarative rich-text run objects that omit `options`, treating them as
  regular runs instead of rejecting them during compilation.
- Fixed Math AST spacing for integral limits and differentials, added radical
  clearance for superscripted radicands, centered matrix cells within symmetric
  brackets, and corrected integral height measurement for tight layouts.

### Not Supported

- XFA forms are intentionally outside the standard AcroForm implementation.
- Binary PDF import currently rejects encryption and compressed object streams
  and does not merge source outlines, named destinations, or catalog-level
  AcroForms.
- HTML/CSS import is a document subset rather than a browser engine; it does
  not execute JavaScript or implement flexbox, grid, or a complete CSS cascade.

## [1.3.0] - 2026-08-01

### Added

- Added `PaperForge.Signature` and a stable provider contract for incremental
  PAdES signing, verification, capability discovery, and application-selected
  HSM, KMS, or service integrations.
- Added a default PKCS#8/X.509 signature provider implemented with Elixir/OTP
  only, requiring no executable, NIF, native compilation, or system package.
- Added signing reason, location, contact information, integrity verification,
  and optional TSA timestamp support through the default provider.
- Added explicit PKCS#12/PFX compatibility loading through optional runtime
  OpenSSL use, without making OpenSSL a default or installation requirement.
- Added declarative signature policies while keeping certificates, private
  keys, and passwords exclusively in final write-time options.
- Added real PKCS#8 signing tests and provider-contract tests, including clear
  unsupported-capability errors for visible and multiple signatures in the
  built-in provider.

- Added AES-256 PDF encryption using the Standard Security Handler revision 6,
  including separate user and owner passwords and permissions for printing,
  copying, modification, and content extraction.
- Added write-time security options to `PaperForge.to_binary/2`, `write/3`, and
  `write!/3`; passwords and derived keys are never retained by a document.
- Added `PaperForge.Protection` for per-page watermarks, stable SHA-256 content
  fingerprints, deterministic identifiers, modification detection, and
  pre-output resource-policy audits.
- Added allow policies for URI schemes and hosts plus attachment enablement,
  count, byte-size, and MIME restrictions.
- Added `PaperForge.Compliance` with structural PDF/UA-1 preparation, tagged
  document trees, logical page reading order, document language, alternate
  image text metadata, and machine-readable validation reports.
- Added PDF/A-2b and PDF/A-3b preparation with application-supplied ICC output
  profiles, XMP profile metadata, output intents, and explicit rejection of
  encryption under archival profiles.
- Added declarative `security`, `protection`, and `compliance` policies and
  `PaperForge.Declarative.write/4`; passwords remain write-time values rather
  than template or compiled-IR state.
- Added JSON Schema definitions and integration coverage for declarative
  security permissions, protection policies, watermarks, and conformance
  profiles.
- Added direct AES interoperability checks through Poppler when available,
  protection/fingerprint tests, tagged-PDF tests, ICC validation tests, and
  combined declarative rendering tests.

- Added `PHOENIX.md`, a start-to-production guide for controller downloads,
  LiveView integration, declarative templates, bounded background rendering,
  optional Oban jobs, security, Telemetry, tests, and deployment limits.

### Changed

- Updated the package, HexDocs, public API policy, README, and maintained
  examples for PaperForge 1.3.0.
- Added Phoenix to the README start paths and documented the planned optional
  visual `.paperforge` editor without changing the open library workflow.
- Reduced the examples directory to two maintained release showcases: one
  full-control Elixir report and one no-code declarative report.
- Updated both release showcases for PaperForge 1.3 security, signatures,
  protection, tagged PDF structure, and polished declarative output.
- Exposed table row height, cell line height, and block spacing options to the
  declarative format for polished content-aware tables.

## [1.2.0] - 2026-08-01

### Added

- Added the versioned `.paperforge` JSON format for reusable document
  templates that contain data only and never evaluate arbitrary Elixir code.
- Added `PaperForge.Declarative.parse/1`, `load/1`, `validate/2`, `compile/3`,
  and `render/3` for the complete declarative document lifecycle.
- Added typed variables with required fields, defaults, nested interpolation,
  and structured validation errors containing stable codes and JSON paths.
- Added deep schemas with string and numeric constraints, list item schemas,
  nested map requirements, URL/color/file formats, and optional rejection of
  undeclared input fields.
- Added declarative conditions, list loops, reusable components with props and
  defaults, and bounded recursive expansion.
- Added comparison, boolean, containment, and emptiness expressions.
- Added component prop schemas, required props, named slots, variants, trusted
  application component registration, and direct cycle detection.
- Added standalone `kind: "component"` `.paperforge` files, declarative
  component imports, nested component composition, required slot validation,
  cross-file cycle detection, and CLI validation without application code.
- Added rooted imports, includes, external design libraries, safe local resource
  resolution, import-cycle detection, and configurable complexity limits.
- Added source-aware errors, strict unknown-property checks, format migrations,
  a bundled Draft 2020-12 JSON Schema, deterministic template identifiers and
  hashes, and a bounded compiled-template cache.
- Added exact source file, line, column, and JSON path reporting for semantic
  template and input-data validation errors.
- Added `mix paper_forge.validate` for CI validation without PDF generation.
- Added compilation to `PaperForge.Flow` Layout IR so declarative templates use
  the existing pagination, navigation, table, typography, image, and PDF engine.
- Added `PaperForge.DesignSystem` with immutable tokens, reusable styles,
  visual components, shared layouts, mergeable design libraries, and themes
  with inheritance and cycle detection.
- Added nested token references, hexadecimal color tokens, dynamic metadata,
  reusable page templates, and application-supplied design systems.
- Added a complete annual-report `.paperforge` template and a data-only Elixir
  runner demonstrating validation, loops, conditions, components, themes,
  tables, navigation, and QR output.
- Added unit and integration coverage for malformed JSON, deep variable
  schemas, expressions, trusted and declarative components, imports, resources,
  limits, migrations, deterministic caching, CLI validation, and PDF rendering.
- Added `DECLARATIVE.md` as the format, security, Design System, and integration
  guide.
- Added `PAPERFORGE_TEMPLATES.md`, a non-technical guide for creating documents,
  reusable component libraries, loops, conditions, slots, variants, styles,
  validation, and PDFs without writing Elixir.

### Changed

- Updated the package, HexDocs, public API policy, README, and examples for
  PaperForge 1.2.0.
- Expanded the README with practical guidance on when and how to use
  `.paperforge` templates and linked the plain-language authoring guide.
- Added the pure-Elixir `jason` dependency for standards-compliant JSON parsing.

## [1.1.0] - 2026-07-30

### Added

- Added `PaperForge.Concurrent` for bounded, backpressured rendering through
  caller-owned or temporary `Task.Supervisor` processes.
- Added per-job timeout, cancellation, exception isolation, stable job IDs,
  completion callbacks, and duration/reductions/garbage-collection metrics.
- Added concurrent load coverage for hundreds of real PDF renders and a
  configurable 1,000-render production benchmark.
- Added per-job memory and reductions limits, configurable retry policies,
  attempt counts, and peak-memory metrics for concurrent rendering.
- Added atomic incremental file output that serializes PDF objects directly to
  a temporary file before renaming the completed artifact.
- Added a production scaling guide covering staged rendering, optional Oban
  integration, distributed nodes, failure recovery, large documents, resource
  budgets, deployment sizing, and load benchmarks.
- Added Telemetry events for render start, stop, and exception plus per-attempt
  batch jobs and completed collected batches.
- Added render and batch measurements for duration, bytes, memory, reductions,
  garbage collections, attempts, status, pages, and concurrency metadata.
- Added the lightweight official `telemetry` dependency for integration with
  Prometheus, OpenTelemetry, Grafana, and application-specific handlers.
- Added bounded process-local caches for repeated text measurements and
  Flate-compressed PDF streams.
- Added stable metric identities for built-in and embedded TrueType fonts.
- Added cache behavior, isolation, determinism, and performance regression
  tests.
- Added reproducible small, medium, and large render profiles reporting layout,
  cold/warm serialization, memory, output size, pages, and cache reuse.

### Changed

- Changed object serialization to use linear reverse accumulation instead of
  repeatedly nesting the growing object section.
- Changed documents without page-aware tables of contents or references to use
  one pagination pass while retaining bounded convergence for navigation-aware
  documents.
- Changed pagination state to prepend pages internally and update the current
  page in constant time, removing repeated full-list traversal as documents
  grow.
- Changed table row, row-group, and cell accumulation to use reverse
  accumulation instead of repeated list concatenation.
- Reduced repeated glyph-width traversal for identical text, font, and size
  combinations and removed intermediate character-list allocation from UTF-8
  measurement.
- Bypassed cache bookkeeping for short text whose direct measurement is cheaper
  than a process-cache lookup.
- Reused compressed stream binaries when immutable documents are serialized
  repeatedly in the same render process.
- Isolated bounded cache namespaces so metric churn cannot evict reusable
  compressed streams; concurrent renders still share no mutable cache state.
- Expanded render profiles with configurable warmups and sample counts plus
  median, p95, range, peak process memory, reductions, and garbage-collection
  measurements under the selected Mix environment.

## [1.0.0] - 2026-07-29

PaperForge 1.0 is the first stable release of the pure-Elixir PDF authoring
engine. It consolidates the document, layout, typography, graphics, navigation,
and production-hardening work delivered throughout the 0.x series and
establishes the public API and Semantic Versioning contract for 1.x.

### Stable authoring platform

- Unified flow layout with automatic pagination, keep controls, widow/orphan
  handling, overflow strategies, reusable components, themes, inherited
  templates, grids, columns, and structured layout diagnostics.
- Rich text, embedded Unicode TrueType fonts, physical font subsetting, font
  families, deterministic font deduplication, and searchable `/ToUnicode`
  mappings.
- Content-aware multipage tables with wrapped cells, repeated headers, row
  splitting policies, `colspan`, `rowspan`, vertical alignment, per-cell
  styling, and nested measured content.
- Automatic tables of contents, named destinations, outlines, bookmarks,
  internal and external links, page-aware references, and figure/table
  numbering.
- First, last, odd, and even page templates, section-aware page counters,
  headers, footers, footnotes, endnotes, attachments, and annotations.

### Images and native graphics

- JPEG and PNG images with deduplication, alpha soft masks, EXIF orientation,
  contain/cover fitting, clipping, alignment, and focal positioning.
- Native vector paths, shapes, charts, QR codes, barcodes, and XML-parsed SVG
  content with groups, transforms, `viewBox`, clipping, and inherited styles.

### Production readiness

- Structured document validation, deterministic serialization, corrupted-input
  coverage, conformance checks, compatibility hooks, and a documented
  large-document performance benchmark.
- Public API policy, migration guide, expanded HexDocs, release examples, and
  165 automated tests with warning-free compilation.
- Pure Elixir installation with no browser, rendering service, or manual native
  build process.

### Compatibility contract

- Public modules documented in `API.md` follow Semantic Versioning for the 1.x
  series. Breaking public API changes are reserved for a future major release.
- Complex-script shaping, bidirectional layout, and glyph-level fallback are
  outside the 1.0 contract while PaperForge waits for `harfbuzz_ex` to expose
  numeric glyph IDs without requiring a private native integration.
- Language-dictionary hyphenation and PDF/A output profiles remain outside the
  1.0 feature set and are not advertised as supported.

## [0.6.0] - 2026-07-29

### Added

#### Authoring and layout

- Added rich-text runs, named styles, reusable components, inherited templates,
  grids, multi-column sections, and measured custom blocks.
- Added linked tables of contents and page-aware cross-references using bounded
  multi-pass pagination.
- Added widow/orphan controls, optional long-word hyphenation, and placement
  diagnostics.
- Added bottom-of-page footnotes with automatic numbering and continuation,
  plus automatic endnote sections.
- Added automatic footnote call markers for preceding paragraphs, headings,
  rich-text blocks, and final table cells.
- Added first, last, odd, and even header/footer variants plus independent
  section page counters.
- Added justified text and explicit `:clip`, `:ellipsis`, `:continue`, and
  `:error` overflow strategies.
- Added configurable multilevel TOC formatting and numbered figure/table
  destinations with page-aware references.

#### Advanced tables

- Added content-aware row heights and text wrapping inside cells.
- Added repeated headers and `row_split: :keep | :split | :error`.
- Added cell and row continuation across pages without dropping content.
- Added explicit column widths, header colors, alignment, and striped rows.
- Added composable cells with `colspan`, `rowspan`, vertical alignment,
  per-side borders, colors, and nested block content.

#### Fonts, graphics, and PDF features

- Added physical TrueType subsetting with composite glyph retention and
  reconstruction of `glyf`, `loca`, `hmtx`, and `maxp`.
- Added font-program deduplication and primary-font fallback selection.
- Added vector QR codes, Interleaved 2 of 5 barcodes, native bar charts, and an
  XML-based SVG renderer supporting paths, Bézier curves, polygons, ellipses,
  groups, transforms, `viewBox`, clipping, and inherited styles.
- Added image `:contain`/`:cover` fitting, focal positioning, PDF clipping, and
  automatic JPEG EXIF orientation.
- Added embedded file attachments, text-note annotations, and highlights.

#### Production hardening

- Added `PaperForge.validate/1` and `PaperForge.validate!/1`.
- Added `PaperForge.ValidationError` with machine-readable issue maps.
- Added pre-serialization checks for catalog/page-tree integrity, object
  identity, dangling references, page counts, and PDF versions.
- Added byte-for-byte determinism tests.
- Added corrupted-image fuzz coverage and internal xref/EOF conformance checks.
- Added optional `pdfinfo` compatibility validation.
- Added optional `qpdf --check` and VeraPDF CI checks.
- Added a 5,000-row memory and runtime benchmark.
- Added `API.md` with the developing `1.x` compatibility and deprecation policy.
- Added `MIGRATING.md` for the developing 1.0 compatibility contract.

### Changed

- Changed the package version to `0.6.0`.
- Changed navigation materialization to iterate until page labels stabilize.
- Changed linked flow paragraphs, table-of-contents entries, and cross-references
  to emit real PDF `/Link` annotations targeting their named destinations.
- Changed bar-chart geometry to reserve consistent space above the plot for
  value labels, including the tallest bar.
- Increased the default footnote separator clearance so the rule cannot touch
  the first line of note text.
- Rebuilt the invoice and investor-report examples with production-oriented
  visual layouts.

### Examples and tests

- Added `examples/paper_forge_0_6_complete.exs`, a complete release showcase.
- Added polished invoice and investor-report examples.
- Added integration coverage for authoring, navigation, advanced tables,
  footnotes, graphics, attachments, annotations, and physical font subsets.

### Known limitations

- Complex-script shaping, advanced bidirectional layout, and glyph-level font
  fallback are waiting for `harfbuzz_ex` to expose numeric glyph IDs. PaperForge
  will consume that API without introducing a private NIF or manual native
  installation steps; the behavior is intentionally not simulated.
- Language-aware dictionary hyphenation is not included. `hyphenate: true`
  deterministically splits only words that cannot fit on a line.
- PDF/A output profiles are not yet emitted. Optional VeraPDF checks are skipped
  when the validator is unavailable and never affect package installation.

## [0.5.0] - 2026-07-27

### Added

#### Unified document layout

- Added `PaperForge.Layout.Block` as the common block representation.
- Added stable block identifiers for layout debugging and reports.
- Added `PaperForge.Flow` as the builder for unified layout documents.
- Added `PaperForge.flow/2` for rendering unified document flows.
- Added `PaperForge.layout/3` for rendering flows with layout reports.
- Added an internal layout engine with deterministic pagination and rendering.
- Added block measurement before rendering.
- Added block splitting for paragraphs, lists, and tables.
- Added page-break blocks.
- Added `page_break_before` and `page_break_after` block options.
- Added `keep_with_next` support for headings and related content.
- Added minimum remaining-height checks before heading placement.
- Added keep-together containers.
- Added oversized-block detection to prevent infinite pagination loops.
- Added custom blocks that receive `Page` and `PageContext`.
- Added layout reports with page count, block count, placements, warnings, and
  rendered pages.
- Added placement reports containing block ID, block type, page number,
  coordinates, dimensions, and section metadata.
- Added structured layout debug reports through `PaperForge.debug/2`.

#### Flow API

- Added `PaperForge.Flow.heading/3`.
- Added `PaperForge.Flow.paragraph/3`.
- Added `PaperForge.Flow.image/3`.
- Added `PaperForge.Flow.table/4`.
- Added `PaperForge.Flow.list/3`.
- Added `PaperForge.Flow.spacer/2`.
- Added `PaperForge.Flow.separator/2`.
- Added `PaperForge.Flow.page_break/1`.
- Added `PaperForge.Flow.keep_together/2`.
- Added `PaperForge.Flow.custom/3`.
- Added `PaperForge.Flow.section/4`.

#### Two-pass rendering

- Added `PaperForge.PageContext`.
- Added page number and total page count in layout context.
- Added content bounds and section metadata in layout context.
- Added late header/footer rendering after total pages are known.
- Added `Page {page} of {total}` footer placeholders for string footers.
- Added automatic named destinations for rendered headings.
- Added outline bookmark generation from rendered headings.
- Added duplicate destination validation before rendering.
- Added unresolved internal link-target validation for flow block link metadata.

#### Sections and templates

- Added flow sections with IDs, titles, template selection, page-break behavior,
  destinations, bookmarks, and section metadata.
- Added `PaperForge.page_template/3`.
- Added named page template registration on documents.
- Added named page templates with page size, orientation, margins, headers, and
  footers.
- Added template resolution in `PaperForge.layout/3` and section template
  switching inside flow documents.
- Added reserved header and footer regions through page margins and content
  bounds.
- Added dynamic header and footer callbacks receiving `PaperForge.PageContext`.
- Added `PaperForge.PageTemplateError` for missing templates.

#### Layout blocks

- Added heading blocks with levels.
- Added paragraph blocks with wrapping and page splitting.
- Added image blocks with `width: :content`, fixed width/height, alignment, and
  captions.
- Added multipage table blocks with repeated headers.
- Added deterministic table continuation across pages.
- Added list blocks with ordered and unordered markers.
- Added spacer and separator blocks.

#### Structured errors

- Added `PaperForge.LayoutError`.
- Added `PaperForge.TableError`.
- Added `PaperForge.NavigationError`.
- Added `PaperForge.PageTemplateError`.
- Added structured metadata fields for layout, table, navigation, and template
  failures.

#### Tests

- Added tests for stable block IDs.
- Added tests for flow builder APIs.
- Added tests for unified flow rendering, headings, paragraphs, lists, sections,
  page breaks, tables, images, templates, debug reports, and bookmarks.
- Added tests for pagination controls, section template switching, placement
  reports, duplicate destinations, unresolved link targets, and oversized-block
  diagnostics.

### Changed

- Changed the package version to `0.5.0`.
- Updated README for the unified layout API.

### Compatibility

- Existing `Page`, `add_flow/4`, and `add_table/4` APIs remain supported.
- New applications should prefer `PaperForge.Flow` and `PaperForge.layout/3`.
- Legacy APIs are not removed or formally deprecated in this release.

### Limitations

- The 0.5.0 layout engine is the new unified rendering path. Existing page-level
  APIs remain available for compatibility, but new applications should prefer
  `PaperForge.Flow` and `PaperForge.layout/3`.
- Rich text and inline mixed-style runs are not yet supported.
- Advanced widow and orphan control is not yet supported.
- Table rows can continue across pages as grouped units, but content inside an
  individual row or cell cannot yet be split across pages.
- Automatic table-of-contents generation is not yet supported.
- Advanced image cropping, fitting modes, and object positioning remain future
  work.
- Page-template inheritance and advanced first, odd, even, or final-page
  variants are not yet supported.
- Physical TrueType `/FontFile2` reconstruction is not enabled yet. PaperForge
  continues to use the subsetting planner foundation introduced in 0.4.0 while
  embedding the original TrueType font program.

## [0.4.0] - 2026-07-27

### Added

#### TrueType subsetting foundation

- Added TrueType font-program deduplication by SHA-256 binary hash.
- Added parsing of `loca` offsets and `head.indexToLocFormat`.
- Added preservation of raw TrueType table data for physical subsetting work.
- Added `PaperForge.Fonts.TrueType.glyph_dependencies/2`.
- Added recursive composite glyph dependency expansion.
- Added `PaperForge.Fonts.TrueType.Subsetter`.
- Added physical subsetting plans that include:
    - Requested glyphs
    - `.notdef`
    - Composite glyph dependencies
    - Tables that must be rebuilt: `glyf`, `loca`, `hmtx`, and `maxp`
    - TrueType table checksums
    - Font binary hashes
- Added TrueType checksum calculation with four-byte padding.

#### Advanced layout

- Added `layout_flow/4` for flow layout with a report.
- Added flow reports with `:pages_added`, `:blocks`, and `:overflow?`.
- Added `:keep_together` support for flowed blocks.
- Added `:header` and `:footer` support for flowed pages.
- Added `add_table/4` for paginated tables.
- Added repeating table headers across generated pages.
- Added `row_split: :keep` validation for table row splitting policy.
- Added `PaperForge.Page.list/3` for ordered and unordered lists.

#### PDF navigation

- Added named destinations.
- Added internal document links through `PaperForge.Page.link_to/3`.
- Added page destinations through `PaperForge.Page.destination/3`.
- Added outlines and bookmarks through `PaperForge.Page.bookmark/3`.
- Added catalog `/Names` trees for named destinations.
- Added catalog `/Outlines` trees and linked outline items.
- Added internal link annotations using `/Dest`.

#### Tests

- Added tests for TrueType font-program deduplication by binary hash.
- Added tests for TrueType subsetting plans and checksum calculation.
- Added tests for named destinations, internal links, and outline bookmarks.
- Added tests for ordered and unordered lists.
- Added tests for flow reports, headers, footers, and keep-together behavior.
- Added tests for paginated tables with repeated headers.

### Changed

- Changed the package version to `0.4.0`.
- Updated the README for the 0.4.0 subsetting, layout, and navigation work.

### Limitations

- Final physical `/FontFile2` reconstruction is still in progress. The new
  subsetting planner resolves dependencies and checksum data, but PaperForge
  still embeds the original font program when generating PDFs.
- Table row splitting currently supports keeping rows together with
  `row_split: :keep`; splitting a single row across pages is not implemented
  yet.
- Additional annotation types beyond URI links and internal links are still
  planned.

## [0.3.0] - 2026-07-26

### Added

#### Embedded TrueType fonts

- Added `PaperForge.register_font/3` for registering embedded TrueType fonts.
- Added support for loading TrueType fonts from file paths.
- Added support for loading TrueType fonts from in-memory binaries.
- Added `PaperForge.Fonts.TrueType` for parsing compatible `.ttf` files.
- Added validation for unsupported OpenType CFF fonts.
- Added validation for invalid or truncated TrueType files.
- Added parsing for required TrueType tables:
    - `head`
    - `hhea`
    - `maxp`
    - `hmtx`
    - `cmap`
    - `name`
    - `OS/2`
    - `post`
    - `loca`
    - `glyf`
- Added extraction of:
    - Units per em
    - Glyph count
    - Unicode-to-glyph mappings
    - Glyph widths
    - Font bounding box
    - Ascent
    - Descent
    - Cap height
    - Italic angle
    - PostScript font name
- Added support for Unicode `cmap` format 4 and format 12 subtables.
- Added embedded PDF Type 0 fonts with CIDFontType2 descendants.
- Added `/Identity-H` encoding for embedded TrueType fonts.
- Added `/FontFile2` streams for embedded TrueType font programs.
- Added `/FontDescriptor` dictionaries for embedded TrueType fonts.
- Added CID width arrays from real TrueType metrics.
- Added prefixed embedded font names such as `PF0001+FontName`.
- Added subsetting of generated CID width arrays to glyphs used by the
  document.
- Added subsetting of generated `/ToUnicode` CMaps to glyphs used by the
  document.
- Added `PaperForge.register_font_family/3` for TrueType font families.
- Added support for `:regular`, `:bold`, `:italic`, and `:bold_italic`
  TrueType family variants.
- Added document-level default font selection through `PaperForge.default_font/2`.
- Added `:default_font` support to `PaperForge.new/1`.

#### Unicode visible text

- Added visible Unicode text rendering through registered TrueType fonts.
- Added glyph-id text encoding for embedded Type 0 fonts.
- Added `/ToUnicode` CMaps for registered TrueType fonts.
- Added Unicode extraction/search support for generated embedded-font text.
- Added `PaperForge.FontError` for font registration, parsing, and glyph
  errors.
- Added clear errors for unregistered font keys.
- Added clear errors when a registered TrueType font does not contain a
  required glyph.
- Added support for Spanish accents, `ñ`, `ü`, inverted punctuation,
  typographic symbols, Greek, and Cyrillic when the registered font contains
  those glyphs.

#### Text metrics

- Added TrueType-backed width measurement in `PaperForge.TextMetrics`.
- Updated text alignment to use real TrueType glyph widths when a registered
  font is used.
- Updated text wrapping and text boxes to use registered TrueType metrics.
- Updated page compilation to pass registered font instances into text
  measurement and rendering.

#### Tests

- Added unit tests for TrueType parsing and metrics.
- Added unit tests for Unicode `cmap` glyph resolution.
- Added unit tests for Spanish, symbol, Greek, and Cyrillic glyph coverage.
- Added unit tests for truncated and unsupported font files.
- Added integration tests for TrueType registration from paths and binaries.
- Added integration tests for TrueType font deduplication by registered key.
- Added structural PDF tests for `/Type0`, `/CIDFontType2`, `/FontFile2`,
  `/Identity-H`, and `/ToUnicode`.
- Added tests for TrueType-backed text measurement.
- Added tests for unregistered fonts and missing glyph errors.
- Added `benchmarks/truetype.exs` for TrueType registration, text measurement,
  multiline rendering, and multilingual PDF generation.
- Added tests for TrueType width and `/ToUnicode` subsetting.
- Added tests for default fonts and font-family variant resolution.
- Added PDF compatibility smoke tests for multilingual documents, xref markers,
  `startxref`, EOF markers, and `/ToUnicode`.

#### Document layout

- Added `add_flow/4` for vertical content flow.
- Added automatic page breaks for flowed text blocks.
- Added `PaperForge.Page.paragraph/3` as a paragraph-oriented text-box alias.
- Added `PaperForge.Page.table/3` for basic table rendering.
- Added `PaperForge.Page.link/3` for URI link annotations.
- Added PDF `/Annot` link dictionaries with URI actions.
- Added page `/Annots` arrays when a page contains link annotations.
- Added tests for tables, links, vertical flow, and automatic page breaks.

### Changed

- Changed unknown non-standard font keys to raise `PaperForge.FontError`
  instead of a generic `ArgumentError`.
- Changed the package version to `0.3.0`.
- Updated the README to document embedded TrueType fonts, visible Unicode text,
  font families, default fonts, vertical flow, tables, links, and current font
  limitations.

### Limitations

- Physical TrueType table reconstruction is not implemented yet; generated PDF
  width arrays and `/ToUnicode` maps are subset to used glyphs, but the full
  `.ttf` program is still embedded in `/FontFile2`.
- OpenType CFF (`OTTO`) and TrueType Collection (`.ttc`) fonts are not
  supported yet.
- Complex shaping for scripts such as Arabic and Devanagari is not performed
  yet.

## [0.2.0] - 2026-07-26

### Added

#### Document configuration

- Added document-level configuration through `PaperForge.new/1`.
- Added the `:compress` document option.
- Enabled Flate stream compression by default.
- Added support for disabling compression with `PaperForge.new(compress: false)`.
- Added the `:pdf_version` document option with `"1.7"` as the default.
- Added validation for unsupported document options.
- Added validation for invalid compression and PDF version values.

#### Stream compression

- Added `PaperForge.Compression`.
- Added stream compression using the PDF `/FlateDecode` filter.
- Added support for streams with zero, one, or multiple filters.
- Added automatic insertion of the `/Filter` entry in stream dictionaries.
- Added compression support for page content streams.
- Preserved JPEG image data without recompressing it.
- Added tests that decompress Flate streams and verify their actual commands.

#### Fonts

- Added a built-in font registry.
- Added automatic reuse of fonts already registered in a document.
- Added on-demand font registration when pages are compiled.
- Added sequential font resource names such as `/F1`, `/F2`, and `/F3`.
- Added support for the 14 standard PDF Type 1 fonts:
    - Helvetica
    - Helvetica Bold
    - Helvetica Oblique
    - Helvetica Bold Oblique
    - Times Roman
    - Times Bold
    - Times Italic
    - Times Bold Italic
    - Courier
    - Courier Bold
    - Courier Oblique
    - Courier Bold Oblique
    - Symbol
    - Zapf Dingbats
- Added font family and style metadata.
- Added support for WinAnsi and built-in font encodings.
- Added `PaperForge.Font.definition_to_dictionary/1`.
- Added built-in font metrics.
- Added text-width measurement through `PaperForge.TextMetrics`.
- Added tests for font registration, font reuse, unsupported fonts, and
  consecutive font resource names without relying on fixed object IDs.

#### Text layout

- Added text alignment:
    - Left
    - Center
    - Right
- Added optional text width for alignment calculations.
- Added automatic text measurement using built-in font metrics.
- Added `PaperForge.TextWrapper`.
- Added automatic word wrapping.
- Added support for explicit newline characters.
- Added configurable line height.
- Added long-word splitting when a word exceeds the available width.
- Added `PaperForge.Graphics.TextBox`.
- Added multiline text boxes.
- Added optional text-box height limits.
- Added line-count and overflow information from text-box layout.
- Added support for text-box alignment.
- Added support for text-box fill color.
- Added support for selecting built-in fonts by atom.

#### Page coordinates and margins

- Added `PaperForge.Coordinates`.
- Added support for bottom-left page coordinates.
- Added support for top-left page coordinates.
- Added per-operation origin overrides.
- Added coordinate conversion for:
    - Text
    - Text boxes
    - Lines
    - Rectangles
    - Circles
    - Images
- Added `PaperForge.Margins`.
- Added uniform page margins.
- Added independent top, right, bottom, and left margins.
- Added margin validation against page dimensions.
- Added page content helpers:
    - `PaperForge.Page.content_width/1`
    - `PaperForge.Page.content_height/1`
    - `PaperForge.Page.content_left/1`
    - `PaperForge.Page.content_top/1`
    - `PaperForge.Page.content_bottom/1`
- Added automatic text positioning based on page margins when `:x` or `:y`
  are omitted.

#### Images

- Added JPEG image support.
- Added support for non-interlaced 8-bit grayscale, RGB, grayscale-alpha,
  and RGBA PNG images.
- Added JPEG signature validation.
- Added PNG signature validation.
- Added JPEG marker parsing without decoding image pixels.
- Added PNG IHDR and IDAT parsing without decoding image pixels.
- Added extraction of:
    - Width
    - Height
    - Bits per component
    - Number of color components
    - Color space
- Added support for:
    - Grayscale JPEG images
    - RGB JPEG images
    - CMYK JPEG images
    - Grayscale PNG images
    - RGB PNG images
    - Grayscale PNG images with alpha
    - RGBA PNG images
- Added PDF image XObjects using `/DCTDecode`.
- Added PNG image XObjects using `/FlateDecode` and PNG predictor decode
  parameters.
- Added PNG transparency support using PDF soft masks (`/SMask`).
- Optimized PNG parsing to avoid unnecessary per-pixel reconstruction when
  the PNG can be inserted directly into the PDF.
- Added CMYK decode arrays for compatible JPEG images.
- Added `PaperForge.Image`.
- Added `PaperForge.ImageRegistry`.
- Added SHA-256-based image deduplication.
- Added sequential image resource names such as `/Im1` and `/Im2`.
- Added image loading from:
    - File paths
    - JPEG binaries
    - PNG binaries
- Added automatic aspect-ratio preservation.
- Added image sizing using:
    - Original dimensions
    - Width only
    - Height only
    - Explicit width and height
- Added `PaperForge.Graphics.Image`.
- Added PDF image drawing using the `cm` and `Do` operators.
- Added page-level image operations through `PaperForge.Page.image/3`.
- Added tests for RGB, grayscale, CMYK, invalid, truncated, duplicated, and
  distinct JPEG image handling.
- Added tests for RGB, grayscale, grayscale-alpha, RGBA, invalid, truncated,
  deduplicated, and unsupported PNG image handling.
- Added PNG parsing benchmarks and large-image tests.

#### Page resources

- Added `PaperForge.PageResources`.
- Added centralized page resource management.
- Added automatic font resource dictionaries.
- Added automatic image XObject dictionaries.
- Added resource deduplication within pages.
- Added support for pages containing multiple fonts and images.

#### Metadata and string encoding

- Added `PaperForge.StringEncoding`.
- Added automatic PDF string encoding selection.
- Added literal PDF strings for compatible text.
- Added UTF-16BE encoding for Unicode metadata.
- Added Unicode support for:
    - Title
    - Author
    - Subject
    - Keywords
    - Creator
    - Producer
- Added creation-date metadata.
- Added modification-date metadata.
- Added PDF date serialization for:
    - `DateTime`
    - `NaiveDateTime`
- Added timezone-offset serialization for `DateTime` metadata.
- Added metadata option validation.
- Added omission of empty metadata values.
- Added tests for Latin-1 and UTF-16BE metadata serialization.

#### Public API

- Added `PaperForge.new/1`.
- Added page creation with options through `PaperForge.add_page/3`.
- Added support for passing an existing page to `PaperForge.add_page/2`.
- Added support for passing a page callback to `PaperForge.add_page/2`.
- Added callback return-value validation.
- Added metadata creation through `PaperForge.metadata/2`.
- Added output-path validation for `PaperForge.write/2` and
  `PaperForge.write!/2`.

#### Testing

- Expanded document graph tests.
- Added tests for document compression and PDF version configuration.
- Added tests for unsupported document options.
- Added tests for invalid compression values.
- Added tests for compressed PDF output.
- Added tests for uncompressed PDF output.
- Added tests for font reuse and additional font registration.
- Added tests for JPEG and PNG parsing, image registration, image
  deduplication, and image scaling.
- Added tests for top-left and bottom-left coordinate compilation.
- Added tests for margins and text-box layout behavior.
- Added tests that verify every xref offset points to the beginning of its
  object.
- Added a structural round-trip style writer test covering multiple pages,
  fonts, repeated images, metadata, compression, resources, and xref offsets.
- Updated writer tests so they no longer assume compressed stream contents are
  visible as plain text.
- Updated document tests to use explicit PDF reference fields.
- Restored compilation with `--warnings-as-errors`.

### Changed

- Changed the default page content stream behavior to use Flate compression.
- Changed document creation to accept configuration options.
- Changed document creation so only the page tree and catalog are created
  initially.
- Changed font creation to register standard Type 1 fonts only when used.
- Changed the next automatically allocated object identifier to start after the
  initial page tree and catalog objects.
- Changed page compilation to register fonts and images dynamically.
- Changed page image compilation to detect supported image formats before
  registering image XObjects.
- Changed page compilation to flow through `PaperForge.PageCompiler`.
- Changed page resource generation to use `PaperForge.PageResources`.
- Changed text rendering to use registered font resource names instead of a
  hardcoded font resource.
- Changed text positioning to support page margins and configurable origins.
- Changed metadata values to use automatic PDF string encoding.
- Changed JPEG files to be embedded directly as PDF image streams.
- Changed the document structure to use explicit reference field names:
    - `root_reference`
    - `pages_reference`
    - `info_reference`
- Changed tests to validate behavior and structure rather than relying on
  compressed stream contents or fixed internal assumptions.
- Changed page streams to select filters from the document configuration.
- Changed multiline text rendering to use text wrapping and layout metrics.

### Fixed

- Fixed duplicate `@doc` warnings for multi-clause `PaperForge.add_page/2`.
- Fixed the missing `PaperForge.Font.definition_to_dictionary/1` function.
- Fixed JPEG bitstring matching by pinning `payload_length`.
- Fixed compilation under `mix compile --warnings-as-errors`.
- Fixed font resource reuse across pages.
- Fixed repeated image embedding by deduplicating JPEG binaries.
- Fixed repeated image embedding by deduplicating PNG binaries.
- Fixed image aspect-ratio calculations when only one dimension is provided.
- Fixed top-left coordinate conversion for box-shaped operations.
- Fixed page resource dictionaries for multiple fonts and image XObjects.
- Fixed metadata encoding for characters outside simple PDF literal-string
  ranges.
- Fixed stream filter serialization for compressed page content.
- Fixed tests that referenced removed or renamed document fields.
- Fixed tests that expected uncompressed text while compression was enabled.

### Internal

- Added `PaperForge.PageCompiler` as the central page operation compiler.
- Added separate registries for fonts and images.
- Added normalized built-in font definitions.
- Added font metric tables.
- Added dedicated modules for:
    - Compression
    - Coordinates
    - Margins
    - Font registration
    - Image registration
    - JPEG parsing
    - PNG parsing
    - Page compilation
    - Page resources
    - String encoding
    - Text measurement
    - Text wrapping
    - Text boxes
    - Image drawing
- Continued using `iodata` for PDF command and document construction.
- Kept PDF object references separate from indirect object values.

## [0.1.0] - 2026-07-26

### Added

- Initial PaperForge project structure
- Pure Elixir PDF generation without external rendering tools
- PDF primitive serialization for:
    - Null values
    - Booleans
    - Integers
    - Floating-point numbers
    - Names
    - Literal strings
    - Arrays
    - Dictionaries
    - Indirect references
    - Streams
- Indirect PDF object representation
- PDF object references with generation numbers
- PDF stream support with automatic byte-length calculation
- Internal document object graph
- Automatic PDF object ID allocation
- Document catalog generation
- PDF page tree generation
- Multi-page document support
- Cross-reference table generation
- PDF trailer and `startxref` generation
- Binary PDF output
- File-writing API
- Built-in Helvetica font support using WinAnsiEncoding
- A3, A4, A5, Letter, Legal, and custom page sizes
- Portrait and landscape page orientations
- Text drawing with:
    - Position
    - Font size
    - Fill color
- Line drawing with:
    - Start and end coordinates
    - Stroke color
    - Configurable line width
- Rectangle drawing with:
    - Stroke
    - Fill
    - Stroke color
    - Fill color
    - Configurable line width
- Circle drawing using cubic Bézier curves
- RGB color support
- 8-bit RGB color helpers
- Grayscale color support
- Basic PDF metadata:
    - Title
    - Author
    - Subject
    - Keywords
    - Creator
    - Producer
- Example documents for text, multiple pages, and graphics
- Unit tests for the PDF serializer, document graph, pages, and writer

### Technical details

- Uses `iodata` internally to reduce unnecessary binary concatenation
- Produces traditional PDF cross-reference tables
- Uses generation `0` for newly generated indirect objects
- Uses native PDF coordinates with the origin at the bottom-left corner
- Isolates graphic operations using the PDF `q` and `Q` operators

[1.4.0]: https://github.com/Manuel1471/paper_forge/compare/v1.3.0...v1.4.0
[1.3.0]: https://github.com/Manuel1471/paper_forge/compare/v1.2.0...v1.3.0
[1.2.0]: https://github.com/Manuel1471/paper_forge/compare/v1.1.0...v1.2.0
[1.1.0]: https://github.com/Manuel1471/paper_forge/compare/v1.0.0...v1.1.0
[1.0.0]: https://github.com/Manuel1471/paper_forge/compare/v0.6.0...v1.0.0
[0.6.0]: https://github.com/Manuel1471/paper_forge/compare/v0.5.0...v0.6.0
[0.5.0]: https://github.com/Manuel1471/paper_forge/compare/v0.4.0...v0.5.0
[0.4.0]: https://github.com/Manuel1471/paper_forge/compare/v0.3.0...v0.4.0
[0.3.0]: https://github.com/Manuel1471/paper_forge/compare/v0.2.0...v0.3.0
[0.2.0]: https://github.com/Manuel1471/paper_forge/releases/tag/v0.2.0
[0.1.0]: https://github.com/Manuel1471/paper_forge/releases/tag/v0.1.0

### QR invitation rendering follow-up

- Added native `Page.qr_code/3` and configurable square size, alignment, quiet
  zone, correction level and colors for flow and `.paperforge` QR blocks.
- Batch QR dark runs into a single vector path with rectangle subpaths, avoiding
  hundreds of separate graphics-state operations. Added a white background by
  default to preserve the quiet zone on colored pages.
- Added a data-driven invitation example, module-equivalence regressions and an
  independent macOS Vision scan fixture for UUIDs, URLs and Unicode text.
