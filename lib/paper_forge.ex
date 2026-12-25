defmodule PaperForge do
  @moduledoc """
  Document engineering for the BEAM.

  PaperForge provides the public API for building, securing, validating, and
  transforming native PDF documents entirely in Elixir. It includes functional
  document construction, measured layout, exact page drawing, metadata,
  serialization, and production output workflows.

  ## Example

      alias PaperForge.Page

      document =
        PaperForge.new(compress: true)
        |> PaperForge.metadata(
          title: "PaperForge example",
          author: "Manuel García"
        )
        |> PaperForge.add_page(
          [
            size: :a4,
            origin: :top_left,
            margins: 72
          ],
          fn page ->
            page
            |> Page.text(
              "Hello PaperForge",
              y: 72,
              width: Page.content_width(page),
              align: :center,
              font: :helvetica_bold,
              size: 24
            )
            |> Page.text_box(
              "PaperForge generates PDF documents directly in Elixir.",
              y: 130,
              width: Page.content_width(page),
              font: :helvetica,
              size: 12,
              line_height: 16
            )
          end
        )

      PaperForge.write!(document, "example.pdf")
  """

  alias PaperForge.Document
  alias PaperForge.Flow
  alias PaperForge.Layout.Engine
  alias PaperForge.Legacy.Flow, as: LegacyFlow
  alias PaperForge.Legacy.Table, as: LegacyTable
  alias PaperForge.Metadata
  alias PaperForge.Page
  alias PaperForge.PageTemplateError
  alias PaperForge.PDF.Parser
  alias PaperForge.Runtime.Guard
  alias PaperForge.Telemetry
  alias PaperForge.Validation
  alias PaperForge.Writer

  @doc """
  Creates a new empty PDF document.

  ## Options

  - `:compress` — enables Flate compression for page content streams.
    Defaults to `true`.
  - `:pdf_version` — PDF header version. Defaults to `"1.7"`.
  """
  @spec new(keyword()) :: Document.t()
  def new(options \\ []) when is_list(options) do
    Document.new(options)
  end

  @doc """
  Registers an embedded TrueType font.

  ## Options

  - `:path` — path to a `.ttf` file.
  - `:data` — TrueType font binary.
  """
  @spec register_font(Document.t(), atom(), keyword()) :: Document.t()
  def register_font(
        %Document{} = document,
        font_key,
        options
      )
      when is_atom(font_key) and is_list(options) do
    Document.register_font(
      document,
      font_key,
      options
    )
  end

  @doc """
  Registers a TrueType font family.

  Variants may include `:regular`, `:bold`, `:italic`, and `:bold_italic`.
  Each variant accepts the same options as `register_font/3`.
  """
  @spec register_font_family(Document.t(), atom(), keyword()) :: Document.t()
  def register_font_family(
        %Document{} = document,
        family_key,
        variants
      )
      when is_atom(family_key) and is_list(variants) do
    Document.register_font_family(
      document,
      family_key,
      variants
    )
  end

  @doc """
  Sets the default font key used by text operations that omit `:font`.
  """
  @spec default_font(Document.t(), atom()) :: Document.t()
  def default_font(
        %Document{} = document,
        font_key
      )
      when is_atom(font_key) do
    Document.default_font(
      document,
      font_key
    )
  end

  @doc "Registers fallback embedded fonts for a primary font."
  @spec font_fallback(Document.t(), atom(), [atom()]) :: Document.t()
  def font_fallback(%Document{} = document, primary_font, fallbacks)
      when is_atom(primary_font) and is_list(fallbacks) do
    Document.font_fallback(document, primary_font, fallbacks)
  end

  @doc """
  Registers a reusable page template.
  """
  @spec page_template(Document.t(), atom() | binary(), keyword()) :: Document.t()
  def page_template(%Document{} = document, template_name, options)
      when (is_atom(template_name) or is_binary(template_name)) and is_list(options) do
    Document.page_template(document, template_name, options)
  end

  @doc "Registers a named style for headings, paragraphs, tables, and other flow blocks."
  @spec style(Document.t(), atom() | binary(), keyword()) :: Document.t()
  def style(%Document{} = document, style_name, options)
      when (is_atom(style_name) or is_binary(style_name)) and is_list(options) do
    Document.style(document, style_name, options)
  end

  @doc "Registers a reusable `PaperForge.Flow` component."
  @spec component(Document.t(), atom(), (map() -> Flow.t())) :: Document.t()
  def component(%Document{} = document, component_name, renderer)
      when is_atom(component_name) and is_function(renderer, 1) do
    Document.component(document, component_name, renderer)
  end

  @doc """
  Renders a unified document flow.
  """
  @spec flow(Document.t(), (Flow.t() -> Flow.t()) | keyword()) :: Document.t()
  def flow(%Document{} = document, flow_function)
      when is_function(flow_function, 1) do
    {document, _report} =
      layout(
        document,
        flow_function,
        []
      )

    document
  end

  @doc """
  Renders a unified document flow and returns a layout report.
  """
  @spec layout(Document.t(), (Flow.t() -> Flow.t()), keyword()) :: {Document.t(), map()}
  def layout(%Document{} = document, flow_function, options \\ [])
      when is_function(flow_function, 1) and is_list(options) do
    flow =
      Flow.new()
      |> flow_function.()

    options =
      options
      |> resolve_template_options(document)

    Engine.render(
      document,
      flow,
      options
    )
  end

  @doc """
  Returns a structured debug report for a document.
  """
  @spec debug(Document.t(), keyword()) :: map()
  def debug(%Document{} = document, options \\ []) when is_list(options) do
    pages =
      document
      |> Document.fetch_object!(document.pages_reference)
      |> Map.fetch!(:value)

    %{
      pages: pages["Count"],
      objects: Document.object_count(document),
      fonts: map_size(document.font_registry.fonts),
      images: map_size(document.image_registry.images),
      show_margins: Keyword.get(options, :show_margins, false),
      show_blocks: Keyword.get(options, :show_blocks, false),
      show_baselines: Keyword.get(options, :show_baselines, false),
      show_page_breaks: Keyword.get(options, :show_page_breaks, false)
    }
  end

  @doc """
  Adds a page to a document.

  The second argument can be an existing `PaperForge.Page` or a function
  that receives and returns a page.
  """
  @spec add_page(
          Document.t(),
          Page.t() | (Page.t() -> Page.t())
        ) :: Document.t()
  def add_page(document, page_or_function)

  def add_page(
        %Document{} = document,
        %Page{} = page
      ) do
    Page.add_to_document(page, document)
  end

  def add_page(
        %Document{} = document,
        page_function
      )
      when is_function(page_function, 1) do
    add_page(document, [], page_function)
  end

  @doc """
  Creates a page with the provided options and adds it to the document.

  Supported page options include:

  - `:size`
  - `:orientation`
  - `:origin`
  - `:margins`
  """
  @spec add_page(
          Document.t(),
          keyword(),
          (Page.t() -> Page.t())
        ) :: Document.t()
  def add_page(
        %Document{} = document,
        page_options,
        page_function
      )
      when is_list(page_options) and
             is_function(page_function, 1) do
    page =
      page_options
      |> Page.new()
      |> page_function.()

    unless match?(%Page{}, page) do
      raise ArgumentError,
            "page callback must return a PaperForge.Page, received: " <>
              inspect(page)
    end

    add_page(document, page)
  end

  @deprecated "Use PaperForge.layout/3 with PaperForge.Flow instead."
  @doc """
  Adds vertically flowed text blocks across as many pages as needed.

  The flow uses top-left page coordinates so `:y` moves downward as
  content is added.
  """
  @spec add_flow(Document.t(), [iodata()], keyword(), keyword()) :: Document.t()
  def add_flow(
        %Document{} = document,
        blocks,
        page_options \\ [],
        options \\ []
      )
      when is_list(blocks) and is_list(page_options) and is_list(options) do
    {document, _report} =
      LegacyFlow.layout(
        document,
        blocks,
        page_options,
        options
      )

    document
  end

  @deprecated "Use PaperForge.layout/3 with PaperForge.Flow instead."
  @doc """
  Adds vertically flowed text blocks and returns a layout report.
  """
  @spec layout_flow(Document.t(), [iodata()], keyword(), keyword()) ::
          {Document.t(), map()}
  def layout_flow(
        %Document{} = document,
        blocks,
        page_options \\ [],
        options \\ []
      )
      when is_list(blocks) and is_list(page_options) and is_list(options) do
    LegacyFlow.layout(document, blocks, page_options, options)
  end

  @deprecated "Use PaperForge.layout/3 with PaperForge.Flow.table/4 instead."
  @doc """
  Adds a table across pages.

  When `:repeat_header` is true, the first `:header_rows` rows are
  repeated at the top of every generated page. Rows are currently kept
  together; pass `row_split: :keep`.
  """
  @spec add_table(Document.t(), [[term()]], keyword(), keyword()) :: Document.t()
  def add_table(
        %Document{} = document,
        rows,
        page_options \\ [],
        options \\ []
      )
      when is_list(rows) and is_list(page_options) and is_list(options) do
    LegacyTable.add(document, rows, page_options, options)
  end

  @doc """
  Opens an existing PDF file or raw PDF binary as an object graph.

  Accepts:
  - A file path (`binary()` not starting with `"%PDF-"`), bounded by `:max_file_size`
    (default `100_000_000` bytes).
  - A raw PDF binary (`<<"%PDF-", _::binary>>`).
  - A `{:binary, pdf}` tuple when `is_binary(pdf)`.

  Supports classic, stream and hybrid cross references, object streams and
  incremental revisions. Options include `:password` (Standard AES-256 R5/R6),
  `:max_file_size`, `:max_objects`, `:max_depth`, `:max_stream_size`, and `:timeout`.
  No password or derived key is retained in the returned document.
  """
  @spec open(Path.t() | binary() | {:binary, binary()}, keyword()) ::
          {:ok, Document.t()} | {:error, term()}
  def open(source, options \\ [])

  def open(<<"%PDF-", _::binary>> = pdf, options) when is_list(options) do
    Parser.parse(pdf, options)
  end

  def open({:binary, pdf}, options) when is_binary(pdf) and is_list(options) do
    Parser.parse(pdf, options)
  end

  def open(path, options) when is_binary(path) and is_list(options) do
    limit = Keyword.get(options, :max_file_size, 100_000_000)

    with true <- is_integer(limit) and limit > 0,
         {:ok, stat} <- File.stat(path),
         true <- stat.size <= limit,
         {:ok, bytes} <- File.read(path) do
      Parser.parse(bytes, options)
    else
      false ->
        {:error,
         if(is_integer(limit) and limit > 0,
           do: {:max_file_size_exceeded, limit},
           else: :invalid_parse_limits
         )}

      error ->
        error
    end
  end

  @doc """
  Opens a PDF file or raw PDF binary, raising `ArgumentError` when it cannot be read or parsed.
  """
  @spec open!(Path.t() | binary() | {:binary, binary()}, keyword()) :: Document.t()
  def open!(source, options \\ []) do
    case open(source, options) do
      {:ok, document} -> document
      {:error, reason} -> raise ArgumentError, "cannot open PDF: #{inspect(reason)}"
    end
  end

  @doc "Counts leaf pages, including nested page trees."
  def page_count(%Document{} = document), do: inspect_pdf(document, :page_count)

  @doc "Returns the existing PDF Info dictionary (PDF string keys and values)."
  def metadata(%Document{} = document), do: inspect_pdf(document, :metadata)

  @doc "Returns AcroForm fields with inherited properties and qualified names."
  def forms(%Document{} = document), do: inspect_pdf(document, :forms)

  @doc "Returns annotations with their one-based page numbers."
  def annotations(%Document{} = document), do: inspect_pdf(document, :annotations)

  @doc "Returns embedded-file name-tree entries and file specification dictionaries."
  def attachments(%Document{} = document), do: inspect_pdf(document, :attachments)

  @doc "Returns the outline hierarchy."
  def outlines(%Document{} = document), do: inspect_pdf(document, :outlines)

  @doc "Inventories signature dictionaries; does not verify cryptographic validity."
  def signatures(%Document{} = document), do: inspect_pdf(document, :signatures)

  @doc """
  Reports source structure, graph integrity, resources and normalization opportunities
  for an already-opened `%PaperForge.Document{}`.

  For deep PDF auditing of a document or raw PDF binary, prefer `audit/2` (or `audit!/2`).
  """
  defdelegate analyze(document), to: PaperForge.PDF.Inspection

  defp inspect_pdf(document, function) do
    apply(PaperForge.PDF.Inspection, function, [document])
  catch
    {:pdf_error, reason} -> raise ArgumentError, "cannot inspect PDF: #{inspect(reason)}"
  end

  @doc "Deletes selected one-based pages. This is not content redaction."
  defdelegate delete_pages(document, selection), to: PaperForge.PDF.Transformation

  @doc "Reorders pages using a permutation of all one-based page numbers."
  defdelegate reorder_pages(document, selection), to: PaperForge.PDF.Transformation

  @doc "Adds a multiple of 90 degrees to selected pages' inherited rotation."
  defdelegate rotate_pages(document, selection, angle), to: PaperForge.PDF.Transformation

  @doc "Updates selected Info entries, preserving unrelated metadata. Does not synchronize XMP."
  defdelegate update_metadata(document, options), to: PaperForge.PDF.Transformation

  @doc "Flattens inherited page attributes and removes objects unreachable from Root and Info."
  defdelegate normalize(document), to: PaperForge.PDF.Transformation

  @doc "Adds a Helvetica watermark (Latin-1 text) while preserving existing page resources."
  defdelegate add_watermark(document, text, options \\ []), to: PaperForge.PDF.Transformation

  @doc "Extracts selected pages into a new document. Returns `{:ok, document}` or an error."
  defdelegate extract_pages(document, selection),
    to: PaperForge.Interoperability,
    as: :import_pages

  @doc """
  Extracts readable text from a PDF document using `/ToUnicode` CMaps and standard encodings.

  Options include `:pages` (`:all`, `Range.t()`, or list of 1-based page numbers),
  `:format` (`:pages` returning `[%{page: pos_integer(), text: binary()}]`,
  or `:text` returning a single joined string), and `:layout` (`true` to include
  positioned `spans` with `%{text, x, y, font_size}`).
  """
  defdelegate extract_text(document, options \\ []), to: PaperForge.PDF.Inspection

  @doc """
  Extracts structured tables from a PDF document by clustering positioned text spans
  into visual rows and aligned columns (`[%{page: pos_integer(), rows: [[binary()]]}]`).
  """
  defdelegate extract_tables(document, options \\ []), to: PaperForge.PDF.Inspection

  @doc "Extracts and decodes all `/EmbeddedFiles` attachments from a document."
  defdelegate extract_attachments(document), to: PaperForge.PDF.Inspection

  @doc """
  Splits a PDF document, binary, or file path into multiple `%PaperForge.Document{}`
  chunks (by 1-page default, `[chunk_size: n]`, or explicit page ranges).
  """
  defdelegate split(source, ranges_or_options \\ []), to: PaperForge.PDF.Composer

  @doc "Splits a PDF document, binary, or file path and raises on error."
  defdelegate split!(source, ranges_or_options \\ []), to: PaperForge.PDF.Composer

  @doc """
  Stamps a page from `overlay_source` onto pages of `base_source` as a PDF Form XObject
  (`:foreground` or `:background`).
  """
  defdelegate overlay(base_source, overlay_source, options \\ []), to: PaperForge.PDF.Composer

  @doc "Stamps a page from `overlay_source` onto `base_source` and raises on error."
  defdelegate overlay!(base_source, overlay_source, options \\ []), to: PaperForge.PDF.Composer

  @doc """
  Physically redacts PII or custom regex/literal patterns from PDF page content
  streams (and optionally `/Info` metadata), returning `{:ok, document}` or `{:error, reason}`.
  """
  defdelegate redact(source, options \\ []), to: PaperForge.PDF.Redactor

  @doc "Physically redacts PII/patterns from a PDF and raises on error."
  defdelegate redact!(source, options \\ []), to: PaperForge.PDF.Redactor

  @doc """
  Compares two PDFs (documents, binaries, or file paths) across page counts,
  metadata, page-by-page text lines, attachments, and signatures.
  """
  defdelegate diff(left_source, right_source, options \\ []), to: PaperForge.PDF.Diff

  @doc "Compares two PDFs and raises on error."
  defdelegate diff!(left_source, right_source, options \\ []), to: PaperForge.PDF.Diff

  @doc """
  Streams a lazy `Enumerable` of `%PaperForge.Page{}` structs directly to `path`
  in constant O(1) page memory (designed for 10,000+ page documents).
  """
  defdelegate stream_to_file(pages_enumerable, path, options \\ []),
    to: PaperForge.PDF.StreamWriter

  @doc "Streams a lazy `Enumerable` of `%PaperForge.Page{}` structs to a PDF binary."
  defdelegate stream_to_binary(pages_enumerable, options \\ []), to: PaperForge.PDF.StreamWriter

  @doc """
  Cryptographically verifies PAdES / PKCS#7 digital signatures in a PDF binary or
  file path by recomputing `/ByteRange` digests and validating signatures via `:public_key`.
  """
  defdelegate verify_signatures(pdf_or_path, options \\ []),
    to: PaperForge.Signature,
    as: :verify

  @doc "Cryptographically verifies PDF digital signatures and raises on error."
  defdelegate verify_signatures!(pdf_or_path, options \\ []),
    to: PaperForge.Signature,
    as: :verify!

  @doc """
  Prepares a PDF/A-3b document with an embedded Factur-X / ZUGFeRD structured XML
  invoice, `/AFRelationship` metadata, sRGB ICC profile, and Factur-X 1.0 XMP schema.
  """
  defdelegate factur_x(document, xml_binary, options \\ []), to: PaperForge.Compliance

  @doc """
  Prepares a document for PDF/UA-1 accessibility compliance (`/Lang`, `/MarkInfo`,
  `/StructTreeRoot`, `DisplayDocTitle`, and `pdfuaid:part` XMP metadata).
  """
  defdelegate prepare_pdf_ua(document, options \\ []), to: PaperForge.Compliance

  @doc """
  Appends an incremental (`append-only` / `/Prev`) revision to `base_pdf` containing
  only modified or newly added objects from `document`, preserving the exact byte
  prefix of `base_pdf` (including existing digital signatures).
  """
  defdelegate write_incremental(base_pdf, document, options \\ []),
    to: PaperForge.PDF.IncrementalWriter,
    as: :write

  @doc "Appends an incremental revision to `base_pdf` and raises on failure."
  defdelegate write_incremental!(base_pdf, document, options \\ []),
    to: PaperForge.PDF.IncrementalWriter,
    as: :write!

  @doc "Writes an incremental revision atomically to `path`."
  defdelegate write_incremental_file(base_pdf, document, path, options \\ []),
    to: PaperForge.PDF.IncrementalWriter,
    as: :write_file

  @doc "Merges PDF binaries or documents into a new document in order."
  defdelegate merge(documents, options \\ []), to: PaperForge.Interoperability, as: :compose

  @doc "Fetches a built-in theme preset by atom or string name."
  defdelegate theme(name), to: PaperForge.Theme, as: :get

  @doc "Fetches a built-in theme preset by atom or string name, raising `ArgumentError` if unknown."
  defdelegate theme!(name), to: PaperForge.Theme, as: :get!

  @doc """
  Performs a comprehensive, deterministic audit of a PDF document or binary.

  Unlike `analyze/1` (which inspects an already-opened `%PaperForge.Document{}` via
  structural graph checks), `analyze/2` accepts a `%PaperForge.Document{}` or raw PDF
  binary with options (such as `:password`) and returns `{:ok, report} | {:error, reason}`.
  Prefer `audit/2` for new code.
  """
  defdelegate analyze(source, options), to: PaperForge.PDF.Analyzer

  @doc """
  Performs a comprehensive, deterministic audit of a PDF document or binary,
  raising on error. Prefer `audit!/2` for new code.
  """
  defdelegate analyze!(source, options \\ []), to: PaperForge.PDF.Analyzer

  @doc "Performs a comprehensive, deterministic audit of a PDF document or binary."
  defdelegate audit(source, options \\ []), to: PaperForge.PDF.Analyzer, as: :analyze

  @doc "Performs a comprehensive, deterministic audit of a PDF document or binary, raising on error."
  defdelegate audit!(source, options \\ []), to: PaperForge.PDF.Analyzer, as: :analyze!

  @doc "Extracts image XObjects from a PDF document or binary."
  defdelegate extract_images(source, options \\ []), to: PaperForge.PDF.Analyzer

  @doc "Extracts all `/Link` annotations across pages of a PDF document or binary."
  defdelegate extract_links(source, options \\ []), to: PaperForge.PDF.Analyzer

  @doc "Searches for a literal string or `Regex` across PDF pages with layout coordinates."
  defdelegate search_text(source, query, options \\ []), to: PaperForge.PDF.Analyzer

  @doc "Applies a `/CropBox` rectangle to selected pages of a PDF document, binary, or file path."
  defdelegate crop_pages(source, selection, rect, options \\ []), to: PaperForge.PDF.Editor

  @doc "Resizes selected pages to `target_size` with optional content scaling (`:fit`)."
  defdelegate resize_pages(source, selection, target_size, options \\ []),
    to: PaperForge.PDF.Editor

  @doc "Stamps a formatted header/footer/watermark template string onto selected pages."
  defdelegate stamp_pages(source, template, options \\ []), to: PaperForge.PDF.Editor

  @doc "Adds formatted page numbers onto selected pages."
  defdelegate add_page_numbers(source, options \\ []), to: PaperForge.PDF.Editor

  @doc "Adds sequential Bates numbering stamps with `prefix` onto selected pages."
  defdelegate add_bates_numbers(source, prefix, options \\ []), to: PaperForge.PDF.Editor

  @doc "Fills interactive AcroForm fields in a PDF document, binary, or file path."
  defdelegate fill_form(source, values, options \\ []), to: PaperForge.PDF.Editor

  @doc "Flattens interactive AcroForm fields into static page content streams."
  defdelegate flatten_forms(source, options \\ []), to: PaperForge.PDF.Editor

  @doc "Adds a `:text`, `:highlight`, `:link`, or `:free_text` annotation to a 1-based page."
  defdelegate add_annotation(source, page_number, kind, options \\ []), to: PaperForge.PDF.Editor

  @doc "Removes annotations from selected pages of a PDF document, binary, or file path."
  defdelegate remove_annotations(source, options \\ []), to: PaperForge.PDF.Editor

  @doc "Strips `/Info` metadata entries and XMP metadata streams from a PDF."
  defdelegate scrub_metadata(source, options \\ []), to: PaperForge.PDF.Editor

  @doc "Sanitizes a PDF by stripping metadata, JavaScript, launch actions, and/or annotations."
  defdelegate sanitize(source, options \\ []), to: PaperForge.PDF.Editor

  @doc "Inserts pages from `insert_source` into `target` at `at_page` (1-based or `:end`)."
  defdelegate insert_pages(target, insert_source, at_page, options \\ []),
    to: PaperForge.PDF.Editor

  @doc "Replaces selected pages in `target` with pages from `replacement_source`."
  defdelegate replace_pages(target, replacement_source, selection, options \\ []),
    to: PaperForge.PDF.Editor

  @doc "Replaces the document outline (bookmark tree) with structured outline entries."
  defdelegate set_outlines(source, entries, options \\ []), to: PaperForge.PDF.Editor

  @doc """
  Optimizes a PDF document or binary by normalizing the page tree, removing orphan
  objects, compressing uncompressed streams, and deduplicating identical streams.
  """
  defdelegate optimize(source, options \\ []), to: PaperForge.PDF.Editor

  @doc """
  Optimizes a PDF document or binary and returns `{:ok, document, report}` with
  object counts, deduplicated/compressed stream counts, and byte sizes.
  """
  defdelegate optimize_with_report(source, options \\ []), to: PaperForge.PDF.Editor

  @doc """
  Imposes multiple source pages onto each target sheet (`2`, `4`, `6`, `9`, or `{cols, rows}`)
  using reusable Form XObjects.
  """
  defdelegate n_up(source, layout \\ 2, options \\ []), to: PaperForge.PDF.Editor

  @doc """
  Adds metadata to the document.
  """
  @spec metadata(Document.t(), keyword()) :: Document.t()
  def metadata(
        %Document{} = document,
        options
      )
      when is_list(options) do
    metadata = Metadata.new(options)
    Document.put_metadata(document, metadata)
  end

  @doc "Embeds a document attachment."
  @spec attach(Document.t(), binary(), binary(), keyword()) :: Document.t()
  def attach(%Document{} = document, filename, data, options \\ []) do
    Document.attach(document, filename, data, options)
  end

  @doc "Applies watermarks, tamper-evident metadata, and resource policies."
  @spec protect(Document.t(), keyword()) :: Document.t()
  def protect(%Document{} = document, options \\ []) do
    PaperForge.Protection.apply(document, options)
  end

  @doc "Returns the stable SHA-256 fingerprint of a document."
  @spec fingerprint(Document.t()) :: binary()
  def fingerprint(%Document{} = document), do: PaperForge.Protection.fingerprint(document)

  @doc "Returns a structured inventory suitable for diagnostics and editor tooling."
  @spec inspect_document(Document.t()) :: map()
  def inspect_document(%Document{} = document) do
    inventory = PaperForge.Interoperability.resources(document)

    %{
      pages: document.objects[document.pages_reference.object_id].value["Count"],
      objects: map_size(document.objects),
      fonts: map_size(document.font_registry.fonts),
      images: map_size(document.image_registry.images),
      forms:
        if(document.objects[document.root_reference.object_id].value["AcroForm"], do: 1, else: 0),
      links: annotation_count(document, "Link"),
      bookmarks: document.outline_count,
      named_destinations: map_size(document.named_destinations),
      security: security_mode(document),
      resources: Map.new(inventory, fn {kind, references} -> {kind, length(references)} end)
    }
  end

  @doc "Renders a PDF and returns timing, memory, resource, and output diagnostics."
  @spec render(Document.t(), keyword()) ::
          {:ok, binary(), PaperForge.RenderStats.t()} | {:error, PaperForge.Error.t()}
  def render(%Document{} = document, options \\ []) when is_list(options) do
    with_timeout(:render, options, fn -> PaperForge.Diagnostics.render(document, options) end)
  end

  @doc "Applies structural PDF/A and PDF/UA conformance profiles."
  @spec comply(Document.t(), keyword()) :: Document.t()
  def comply(%Document{} = document, options) do
    PaperForge.Compliance.apply(document, options)
  end

  @doc """
  Serializes a document into a complete PDF binary.
  """
  @spec to_binary(Document.t(), keyword()) :: binary()
  def to_binary(%Document{} = document, options \\ []) do
    Telemetry.render(document, :binary, fn -> Writer.to_binary(document, options) end)
  end

  @doc "Validates document structure and returns a deterministic validation report."
  @spec validate(Document.t()) :: {:ok, PaperForge.ValidationResult.t()} | {:error, [map()]}
  def validate(%Document{} = document), do: Validation.validate(document)

  @doc "Validates document structure and raises `PaperForge.ValidationError` on failure."
  @spec validate!(Document.t()) :: map()
  def validate!(%Document{} = document), do: Validation.validate!(document)

  @doc """
  Writes a document to a file.
  """
  @spec write(Document.t(), Path.t(), keyword()) ::
          :ok | {:error, File.posix() | PaperForge.Error.t()}
  def write(
        %Document{} = document,
        path,
        options \\ []
      ) do
    path = validate_path!(path)
    temporary_path = Writer.temporary_path(path)

    with_timeout(
      :export,
      options,
      fn ->
        Telemetry.render(document, {:file, path}, fn ->
          Writer.write_to_file(document, path, options, temporary_path)
        end)
      end,
      fn -> Writer.cleanup_temporary_file(temporary_path) end
    )
  end

  @doc """
  Renders a Mexican SAT CFDI 4.0 XML invoice into a printable PDF document.

  Delegates to `PaperForge.Compliance.CFDI.render/2`.
  """
  defdelegate cfdi_invoice(xml_or_map, options \\ []),
    to: PaperForge.Compliance.CFDI,
    as: :render

  @doc """
  Renders a Mexican SAT CFDI 4.0 XML invoice into a printable PDF document,
  raising on error.
  """
  defdelegate cfdi_invoice!(xml_or_map, options \\ []),
    to: PaperForge.Compliance.CFDI,
    as: :render!

  @doc """
  Parses modern HTML + CSS (including `<style>`, CSS variables, `@page`,
  Flexbox, Grid, tables, and rich inline spans) into a `{:ok, flow, page_options}`
  tuple ready for `PaperForge.layout/3`.
  """
  defdelegate from_html(html, options \\ []),
    to: PaperForge.Import.HTML,
    as: :parse_document

  @doc """
  Parses modern HTML + CSS, automatically registers valid local `@font-face`
  TrueType/OpenType fonts, and lays out the document into `{:ok, %PaperForge.Document{}}`.
  """
  defdelegate render_html(html, options \\ []),
    to: PaperForge.Import.HTML,
    as: :to_document

  @doc """
  Writes a document to a file and raises when writing fails.
  """
  @spec write!(Document.t(), Path.t(), keyword()) :: :ok
  def write!(
        %Document{} = document,
        path,
        options \\ []
      ) do
    path = validate_path!(path)

    Telemetry.render(document, {:file, path}, fn ->
      case Writer.write_to_file(document, path, options) do
        :ok -> :ok
        {:error, reason} -> raise File.Error, reason: reason, action: "write file", path: path
      end
    end)
  end

  defp annotation_count(document, subtype) do
    Enum.count(document.objects, fn
      {_id,
       %PaperForge.Object{value: %{"Type" => {:name, "Annot"}, "Subtype" => {:name, ^subtype}}}} ->
        true

      _ ->
        false
    end)
  end

  defp security_mode(document) do
    case document.objects[document.root_reference.object_id] do
      %PaperForge.Object{value: %{"PaperForgeSecurity" => security}} ->
        Map.get(security, "Algorithm", "protected")

      _ ->
        :none
    end
  end

  defp with_timeout(operation, options, function, on_timeout \\ fn -> :ok end) do
    case Keyword.fetch(options, :timeout) do
      :error ->
        function.()

      {:ok, timeout} ->
        case Guard.run(operation, function, timeout: timeout, on_timeout: on_timeout) do
          {:ok, value} -> value
          {:error, error} -> {:error, error}
        end
    end
  end

  defp resolve_template_options(options, document) do
    case Keyword.get(options, :template) do
      nil ->
        options

      template_name ->
        case Document.resolve_page_template(document, template_name) do
          {:ok, template_options} ->
            page_options =
              template_options
              |> Keyword.take([:size, :orientation, :margins])
              |> Keyword.put_new(:origin, :top_left)

            options
            |> Keyword.put(
              :page_options,
              Keyword.merge(page_options, Keyword.get(options, :page_options, []))
            )
            |> Keyword.put_new(:header, Keyword.get(template_options, :header))
            |> Keyword.put_new(:footer, Keyword.get(template_options, :footer))

          :error ->
            raise PageTemplateError,
              reason: :unknown_template,
              template: template_name

          {:error, :cycle} ->
            raise PageTemplateError,
              reason: :template_cycle,
              template: template_name
        end
    end
  end

  defp validate_path!(path)
       when is_binary(path) and byte_size(path) > 0 do
    path
  end

  defp validate_path!(path) do
    raise ArgumentError,
          "PDF output path must be a non-empty string, received: " <>
            inspect(path)
  end
end
