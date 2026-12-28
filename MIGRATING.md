# Migrating PaperForge

## Upgrading from v1.7.0 to v1.8.0

### Elixir version requirement

- PaperForge v1.8.0 targets `elixir: "~> 1.15"` (100% pure Elixir & OTP).

### Optional external dependencies with pure-OTP fallbacks

- `sign_core`, `soft_signer`, and `qiroex` are now **optional** dependencies.
- Built-in pure-OTP fallbacks (`PaperForge.Signature.Providers.OTP` for PKCS#7 / CMS
  detached signatures and `PaperForge.QRCode.Native` for QR code generation) work
  out of the box with zero extra dependencies.
- If your application calls SignCore-specific APIs directly or relies on external
  `SignCore`/`SoftSigner`/`Qiroex` behavior, add `:sign_core`, `:soft_signer`, or
  `:qiroex` explicitly to your application's `deps/0`.

### Unified `PaperForge.open/2` and `PaperForge.audit/2`

- `PaperForge.open/2` (and `PaperForge.open!/2`) now accept a file path, a raw PDF
  binary (`<<"%PDF-", _::binary>>`), or `{:binary, pdf}` in addition to existing
  file-path behavior.
- `PaperForge.PDF.Inspection.extract_text/2`, `PaperForge.PDF.Inspection.extract_tables/2`,
  and `PaperForge.PDF.Inspection.extract_attachments/1` accept either an opened
  `%PaperForge.Document{}` or a raw PDF `binary()`.
- `PaperForge.audit/2` and `PaperForge.audit!/2` provide the unambiguous entry point for
  deep PDF auditing of a document or binary (replacing the older `analyze/1` and
  `analyze/2` arity split).

### Facade Return-Contract Convention (v2.0 Slimmed Root Facade)

- Every fallible `PaperForge` facade operation exposes a tagged tuple contract
  (`{:ok, result} | {:error, reason}` or `:ok | {:error, reason}`) paired with a
  bang `!` variant that unwraps the result or raises `ArgumentError`.
- In v2.0, the `PaperForge` root facade has been streamlined to ~54 core functions:
  - Removed deprecated legacy modules (`PaperForge.Legacy.*`) and `add_flow/4`,
    `layout_flow/4`, `add_table/4` (use `PaperForge.layout/3` with `PaperForge.Flow`).
  - Removed ambiguous duplicates (`analyze/1`, `analyze/2`, `analyze!/2`, `redact_safe/2`,
    `extract_text/2`) in favor of `PaperForge.audit/2`, `PaperForge.audit!/2`,
    `PaperForge.redact/2`, `PaperForge.fetch_text/2`, and `PaperForge.extract_text!/2`.
  - Specialized editing, transformation, inspection, analysis, streaming, and incremental
    writing functions are called directly on their canonical modules:
    - `PaperForge.PDF.Editor` (`crop_pages/4`, `resize_pages/4`, `stamp_pages/3`,
      `add_page_numbers/2`, `add_bates_numbers/3`, `fill_form/3`, `flatten_forms/2`,
      `add_annotation/4`, `remove_annotations/2`, `scrub_metadata/2`, `sanitize/2`,
      `insert_pages/4`, `replace_pages/4`, `set_outlines/3`, `optimize/2`,
      `optimize_with_report/2`, `n_up/3`)
    - `PaperForge.PDF.Transformation` (`delete_pages/2`, `reorder_pages/2`,
      `rotate_pages/3`, `update_metadata/2`, `normalize/1`, `add_watermark/3`)
    - `PaperForge.Interoperability.import_pages/2` (formerly `extract_pages/2`)
    - `PaperForge.PDF.Inspection` (`page_count/1`, `metadata/1`, `forms/1`,
      `annotations/1`, `attachments/1`, `outlines/1`, `signatures/1`,
      `extract_text/2`, `extract_tables/2`, `extract_attachments/1`, `analyze/1`)
    - `PaperForge.PDF.Analyzer` (`extract_images/2`, `extract_links/2`, `search_text/3`)
    - `PaperForge.PDF.StreamWriter` (`stream_to_file/3`, `stream_to_binary/2`)
    - `PaperForge.PDF.IncrementalWriter` (`write/3`, `write!/3`, `write_file/4`)

## Migrating from 1.4 to 1.5

Existing authoring APIs remain available. `PaperForge.metadata/2` still writes
metadata; the new `metadata/1` reads the existing Info dictionary.

- Use `open/2` for a path, or `Interoperability.parse_pdf/2` for bytes.
- Valid xref tables/streams and trailers are now required. The former regex
  importer sometimes accepted incomplete files; 1.5 deliberately rejects them.
- Parsing preserves the active object generation and follows incremental revisions.
- Stream limits now cover supported decompressed content as well as encoded bytes.
  `max_total_decoded_bytes` defaults to 200 MB. Review custom workload limits.
- Open supported encrypted PDFs with `password:` before transforming or composing.
  Rewriting produces unencrypted output unless new writer `security:` options are set.
- Writing is a full rewrite; existing signatures and linearization are not preserved.
- Review [`INTEROPERABILITY.md`](INTEROPERABILITY.md) for feature and compatibility
  boundaries, including page-level composition and unsupported encryption handlers.

No new runtime dependency is required.

### Math and Scientific presentation

Math's default size changes from 14 to 11 points and its built-in typeface from
Helvetica to Times Roman. Ornament dimensions now scale with size, so even
expressions with an explicit size can occupy less space. Superscript and matrix
bounds are corrected. Equation-label and bibliography-heading defaults are
smaller; use `heading_options` to override them. Regenerate and visually review
scientific documents whose page counts or absolute overlays depend on old metrics.

### Unicode strings, forms and declarative names

PDF metadata, attachment names/descriptions, field strings and annotation text
now distinguish PDFDocEncoding from UTF-16BE. `metadata/1` still returns the raw
Info dictionary; use `PaperForge.StringEncoding.decode/1` for its text values.
Embedded TrueType fonts now assign distinct CIDs to Unicode characters even when
they share a glyph (for example Ω and Ω). Serialized font bytes will change.

Form edits refresh appearances, and flattening reuses their selected appearance
streams, including empty fields and radio/checkbox states. Missing appearances
for nonempty fields fail explicitly. Appearance styling is retained while editing
the authored in-memory document; arbitrary imported form typography is not fully
reconstructed. Flattening intentionally removes interactive widgets.

Compiled declarative styles and page-template names now consistently use string
keys. Code inspecting the compiled struct should use `compiled.styles["body"]`
instead of `compiled.styles[:body]`. Elixir authoring APIs still accept atom names.
HTML/SVG import uses bounded XML parsing without creating atoms from input names;
external DTD loading is skipped and entity declarations are rejected. Limits are
10 MB, 128 nesting levels,
and 100,000 elements. This remains a supported markup subset, not a browser.

### Standard-font text encoding

Helvetica, Times and Courier now encode supported Unicode text to WinAnsi before
writing content streams. Accents, the euro sign, bullets and smart punctuation
render correctly. Raw UTF-8 bytes are no longer written under a WinAnsi font.
Characters outside that encoding raise `FontError`; register an embedded font
with the required glyphs. Symbol and ZapfDingbats retain their native encoding.

### Automatic layout corrections

Review generated PDFs when upgrading: corrected wrapping and line heights can
change page counts. Default line height now follows `:size`; rich text uses the
largest run size. An explicit `:line_height` still overrides that default.
Automatic text positions describe the top of their allocated area; baselines
are offset into it. Low-level `Page.text/3` and `Page.text_box/3` keep their
existing baseline coordinate semantics.

Automatic layout, `layout_flow`, and paginated tables require `origin: :top_left`
(the default). Passing `:bottom_left` now raises rather than producing invalid
pagination; use `Page` primitives for manual bottom-left layouts. String headers
and footers require enough margin for their font size (10.8 points for the
unified engine's 9-point templates). Custom template callbacks and explicit
block `:x`/`:y` remain caller-positioned and can draw outside flow bounds.

`keep_together` groups that cannot fit on one empty page raise `LayoutError`.
Legacy tables reject a header/body combination that cannot fit. Placement
`:height` excludes `:space_before` and, for footnotes, the separator area.
A single glyph wider than its text box is retained, like plain text wrapping;
choose a wider box or smaller font when strict horizontal containment is needed.

Run `mix run examples/layout_boundaries.exs` to generate a visual regression
sample with red content bounds, wrapped headings, padded text, columns and tables.


## Migrating from 1.3 to 1.4

PaperForge 1.4 is backward compatible with the documented 1.3 public API.
Existing Elixir and `.paperforge` documents require no changes.

Applications can adopt the new features independently:

1. Convert CommonMark or the supported HTML/CSS subset with
   `PaperForge.Import` and pass the resulting `Flow` through the normal layout
   engine.
2. Import or compose classic, unencrypted PDF documents with
   `PaperForge.Interoperability`; keep encrypted and object-stream PDFs on an
   application-specific conversion path for now.
3. Build formulas with `PaperForge.Math` and use `PaperForge.Scientific` when
   equation numbering, citations, bibliographies, or page references are
   needed.
4. Add interactive standard fields through `PaperForge.AcroForm`; XFA remains
   intentionally unsupported.
5. Replace custom annotation dictionaries with the expanded stable
   `PaperForge.Page.annotation/3` helpers where possible.

The runtime remains pure Elixir/OTP. `earmark_parser` is the only new runtime
dependency and requires no native compilation or external executable.

## Migrating from 1.2 to 1.3

PaperForge 1.3 is backward compatible with the documented 1.2 public API.
Existing Elixir and `.paperforge` documents continue to render without adding
security, signature, protection, or compliance policies.

Applications may adopt the new output features independently:

1. Pass AES passwords only in final `to_binary/2`, `write/3`, or `write!/3`
   options; do not store credentials in a document or template.
2. Use the default PKCS#8 signature provider for an Elixir/OTP-only runtime, or
   configure `PaperForge.Signature.Provider` for an HSM or signing service.
3. Add declarative `security`, `signature`, `protection`, and `compliance`
   policies while keeping credentials in `PaperForge.Declarative.write/4`.
4. Supply and validate an ICC profile before enabling PDF/A preparation.
5. Follow `PHOENIX.md` when rendering inside HTTP requests or bounded
   background jobs.

The default runtime still requires no native compilation or external
executable. OpenSSL is invoked only when an application explicitly selects the
optional PKCS#12/PFX certificate source.

## Migrating from 1.1 to 1.2

PaperForge 1.2 is backward compatible with the documented 1.1 public API. No
existing Elixir-authored document must be converted to `.paperforge`.

Applications can adopt declarative templates incrementally:

1. Move one document's static structure into a version `"1"` JSON template.
2. Declare the runtime input under `variables` and call
   `PaperForge.Declarative.validate/2` at the application boundary.
3. Move repeated style values into design tokens and named styles.
4. Extract repeated block groups into declarative components.
5. Supply an application-owned `PaperForge.DesignSystem` when several
   templates share the same visual language.
6. Register existing `Flow.custom/2` designs through
   `PaperForge.Declarative.Registry` when a template must orchestrate trusted
   Elixir components.

Legacy declarative version `"0"` maps using `schema` and `content` can be
upgraded with `PaperForge.Declarative.migrate/1`. Version `"1"` rejects unknown
template properties, so remove misspelled or application-private keys before
validation. Run `mix paper_forge.validate TEMPLATE DATA.json` in CI during the
migration.

`jason ~> 1.4` is now a runtime dependency and remains pure Elixir. PaperForge
does not evaluate template content as Elixir code. Templates can reference
files and links, so template files should still be controlled by the
application even when their input data comes from users.

## Migrating from 0.6 to 1.0

PaperForge 1.0 establishes the public compatibility contract described in
`API.md`. Applications upgrading from `0.6.x` should follow these rules:

- Prefer `PaperForge.Flow` and `PaperForge.layout/3` for new documents.
- Treat `PaperForge.Page` as the stable low-level drawing API.
- Run `PaperForge.validate!/1` before storing or sending generated documents.
- Use explicit metadata dates when byte-for-byte reproducibility matters.
- Use `row_split: :split` only when a row may legitimately continue.
- SVG content now renders through an XML-based vector pipeline. Test documents
  that previously relied on unsupported elements being silently ignored.
- Do not depend on internal object identifiers or resource names.

## Images

`width` and `height` continue to stretch images by default for compatibility.
Use `fit: :contain` or `fit: :cover` for aspect-aware layout. `:cover` clips to
the requested box and accepts `focal_point: {horizontal, vertical}` with values
between `0.0` and `1.0`. JPEG EXIF orientation is applied automatically.

## Page templates

Templates may now define `first_header`, `last_header`, `odd_header`,
`even_header`, and matching footer options. Template strings accept
`{section_page}` and `{section_total}` in addition to `{page}` and `{total}`.

## Tables

Scalar table cells remain supported. New documents can use `Flow.cell/2` for
`colspan`, `rowspan`, vertical alignment, per-cell colors, and per-side borders.
Nested flow blocks are converted into measured cell content.

## Text overflow

Height-limited text boxes default to the historical clipping behavior.
Applications can select `overflow: :clip | :ellipsis | :continue | :error`.
The `:continue` result exposes `remaining_lines`.

## International typography

Complex-script shaping is intentionally not advertised yet. The selected
`harfbuzz_ex` integration is waiting for its public API to expose numeric glyph
IDs; glyph names are insufficient for reliable PDF CID mapping. No native
dependency is included until that contract is available.

## Footnotes

Footnotes now append their call marker to the preceding paragraph, heading,
rich-text block, or final table cell:

```elixir
flow
|> Flow.paragraph("Unaudited results")
|> Flow.footnote("Management estimate")
```

Pass `marker: false` when the source already contains its own marker.

## Validation

Serialization now rejects structurally invalid documents:

```elixir
case PaperForge.validate(document) do
  {:ok, report} -> report
  {:error, issues} -> issues
end
```

`PaperForge.to_binary/1` and `PaperForge.write!/2` raise
`PaperForge.ValidationError` for missing required objects, dangling references,
object identity mismatches, invalid page trees, and page-count mismatches.

## Deterministic Output

The same immutable document produces the same PDF bytes. Dynamic metadata such
as `DateTime.utc_now/0` is caller-controlled and must be fixed explicitly when
reproducible artifacts are required.

### Charts and SVG text

Cartesian charts now include axes and grid lines by default; use `show_axes: false`
and `show_grid: false` for the previous minimal appearance. Negative values use a
shared zero baseline. Pie/donut negative values and legends too large for their
panel now raise errors instead of silently producing misleading or clipped marks.
Category labels may be sampled; all data marks remain present. `tick_count` is an
approximate target for readable intervals. SVG text now uses its specified baseline
and accepts UTF-8 source correctly; remove manual vertical offsets used to compensate
for the previous one-font-size shift.

### Declarative cache identity and protection watermarks

Compiled template hashes now preserve map/list type distinctions. Clear any
application-persisted template identifiers generated by older releases when
upgrading; the built-in process-local cache starts empty in a new process.

Protection watermarks now fit within page margins by default and use actual
font metrics for rotation-aware centering. Set `fit: false` to retain intentional
oversizing. Review pagination-independent overlays when comparing old output;
`margin`, `offset_x` and `offset_y` provide explicit placement controls.

### Theme precedence and integrity fingerprints

An explicitly supplied `theme:` now overrides the template's default theme.
Pass `theme: nil` for the base design system. Missing/cyclic token references
now fail compilation instead of leaking unresolved strings or nil into layout.

Protection fingerprints now use canonical PDF serialization and include
third-party PieceInfo, document references and object generations. The checksum
value itself is the only excluded catalog field. Older stored fingerprints use
a different calculation; regenerate them from a trusted original when upgrading.
Fingerprints are checksums, not authenticated digital signatures. The corrected
calculation is tested across compression, Unicode metadata and write/reopen.

### 1.0 / 1.1 navigation, notes and concurrent budgets

Explicit endnote lists now render their own entries; previously the layout
silently substituted collected footnotes. Empty lists retain automatic collection.
Endnote default typography is now compact and options are preserved; review
pagination if relying on the previous heading/entry defaults. Index leaders use
font measurements instead of character counts, and entry spacing is respected.

Concurrent jobs report their final memory snapshot before exiting, including
jobs too fast for the polling sampler. Completed jobs exceeding memory or
reductions budgets return `:resource_limit` instead of an apparent success.
Budgets remain sampled/cooperative resource controls, not hard OS allocation
limits. Peak memory can still miss brief transient allocations. The legacy
per-job minor-GC delta is clamped at zero when the runtime resets its counter;
it is not a VM-wide GC total.
