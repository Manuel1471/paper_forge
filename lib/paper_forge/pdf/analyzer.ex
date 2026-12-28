defmodule PaperForge.PDF.Analyzer do
  @moduledoc """
  Deep PDF inspection, security and structural auditing, image extraction,
  link annotation extraction, and positioned text search.

  Accepts either a parsed `%PaperForge.Document{}` or a raw PDF `binary()`.
  """

  alias PaperForge.{Document, Reference, Stream, StringEncoding}
  alias PaperForge.PDF.{Filters, Graph, Inspection, Parser, Syntax, TextExtractor}

  @parser_option_keys [
    :password,
    :timeout,
    :max_file_size,
    :max_objects,
    :max_total_decoded_bytes,
    :max_depth,
    :max_recursion_depth,
    :max_stream_size,
    :max_uncompressed_stream_bytes
  ]

  @paper_sizes [
    {:a4, 595.28, 841.89},
    {:letter, 612.0, 792.0},
    {:legal, 612.0, 1008.0},
    {:a3, 841.89, 1190.55},
    {:a5, 419.53, 595.28},
    {:tabloid, 792.0, 1224.0}
  ]

  @paper_size_tolerance 2.0
  @large_raw_image_threshold 100_000
  @low_dpi_threshold 150.0
  @oversized_dpi_threshold 600.0
  @identity_ctm {1.0, 0.0, 0.0, 1.0, 0.0, 0.0}
  @pdf_white [0, 9, 10, 12, 13, 32]
  @pdf_delim [?(, ?), ?<, ?>, ?[, ?], ?{, ?}, ?/, ?%]

  @info_key_map [
    {"Title", :title},
    {"Author", :author},
    {"Subject", :subject},
    {"Keywords", :keywords},
    {"Creator", :creator},
    {"Producer", :producer},
    {"CreationDate", :creation_date},
    {"ModDate", :modification_date},
    {"Trapped", :trapped}
  ]

  @roman_numerals [
    {1000, "M"},
    {900, "CM"},
    {500, "D"},
    {400, "CD"},
    {100, "C"},
    {90, "XC"},
    {50, "L"},
    {40, "XL"},
    {10, "X"},
    {9, "IX"},
    {5, "V"},
    {4, "IV"},
    {1, "I"}
  ]

  @type source :: Document.t() | binary()

  @doc """
  Performs a comprehensive, deterministic audit of a PDF document or binary.

  ## Options

  - `:password` - password for encrypted PDFs when passing a raw binary.
  """
  @spec analyze(source(), keyword()) :: {:ok, map()} | {:error, term()}
  def analyze(source, options \\ []) when is_list(options) do
    with {:ok, document} <- parse_source(source, options) do
      run_safely(fn -> build_audit(document) end)
    end
  end

  @doc """
  Same as `analyze/2`, raising on error.
  """
  @spec analyze!(source(), keyword()) :: map()
  def analyze!(source, options \\ []) when is_list(options) do
    case analyze(source, options) do
      {:ok, report} -> report
      {:error, reason} -> raise ArgumentError, "PDF analysis failed: #{inspect(reason)}"
    end
  end

  @doc """
  Extracts image XObjects from the PDF.

  ## Options

  - `:pages` - `:all` (default), a `Range`, or a list of 1-based page numbers.
  - `:password` - password for encrypted PDFs when passing a raw binary.
  """
  @spec extract_images(source(), keyword()) :: {:ok, [map()]} | {:error, term()}
  def extract_images(source, options \\ []) when is_list(options) do
    with {:ok, document} <- parse_source(source, options) do
      run_safely(fn -> do_extract_images(document, options) end)
    end
  end

  @doc """
  Extracts all `/Link` annotations across pages.

  ## Options

  - `:pages` - `:all` (default), a `Range`, or a list of 1-based page numbers.
  - `:password` - password for encrypted PDFs when passing a raw binary.
  """
  @spec extract_links(source(), keyword()) :: {:ok, [map()]} | {:error, term()}
  def extract_links(source, options \\ []) when is_list(options) do
    with {:ok, document} <- parse_source(source, options) do
      run_safely(fn -> do_extract_links(document, options) end)
    end
  end

  @doc """
  Searches for a literal string or `%Regex{}` across all pages with layout coordinates.

  ## Options

  - `:case_sensitive` - boolean (default `false` for literal string queries).
  - `:pages` - `:all` (default), a `Range`, or a list of 1-based page numbers.
  - `:password` - password for encrypted PDFs when passing a raw binary.
  """
  @spec search_text(source(), binary() | Regex.t(), keyword()) ::
          {:ok, [map()]} | {:error, term()}
  def search_text(source, query, options \\ []) when is_list(options) do
    with :ok <- validate_query(query),
         {:ok, case_sensitive?} <- validate_boolean(options, :case_sensitive, false),
         {:ok, document} <- parse_source(source, options) do
      run_safely(fn -> do_search_text(document, query, case_sensitive?, options) end)
    end
  end

  @doc """
  Returns a detailed per-font inventory across selected pages, including
  `name`, `base_font`, `subtype`, `embedded?`, `subset?`, `encoding`, and `pages`.

  ## Options

  - `:pages` - `:all` (default), a `Range`, or a list of 1-based page numbers.
  - `:password` - password for encrypted PDFs when passing a raw binary.
  """
  @spec extract_fonts(source(), keyword()) :: {:ok, [map()]} | {:error, term()}
  def extract_fonts(source, options \\ []) when is_list(options) do
    with {:ok, document} <- parse_source(source, options) do
      run_safely(fn ->
        pages = Graph.pages!(document)
        selected = select_pages(pages, Keyword.get(options, :pages, :all))
        do_extract_fonts(document, selected)
      end)
    end
  end

  @doc "Same as `extract_fonts/2`, raising on error."
  @spec extract_fonts!(source(), keyword()) :: [map()]
  def extract_fonts!(source, options \\ []) when is_list(options) do
    unwrap!(extract_fonts(source, options), "Font extraction failed")
  end

  @doc """
  Reads `/Catalog /PageLabels` and returns a list of resolved logical page label
  strings for every page (e.g. `["i", "ii", "iii", "A-1", "A-2"]`).

  When `/PageLabels` is absent, returns 1-based decimal strings (`["1", "2", ...]`).
  """
  @spec extract_page_labels(source(), keyword()) :: {:ok, [binary()]} | {:error, term()}
  def extract_page_labels(source, options \\ []) when is_list(options) do
    with {:ok, document} <- parse_source(source, options) do
      run_safely(fn ->
        pages = Graph.pages!(document)
        do_extract_page_labels(document, length(pages))
      end)
    end
  end

  @doc "Same as `extract_page_labels/2`, raising on error."
  @spec extract_page_labels!(source(), keyword()) :: [binary()]
  def extract_page_labels!(source, options \\ []) when is_list(options) do
    unwrap!(extract_page_labels(source, options), "Page label extraction failed")
  end

  @doc """
  Extracts structured document metadata combining `/Info` and catalog XMP `/Metadata`,
  returning `%{info: %{...}, xmp: %{...}, page_count: n, pdf_version: version}`.
  """
  @spec extract_metadata(source(), keyword()) :: {:ok, map()} | {:error, term()}
  def extract_metadata(source, options \\ []) when is_list(options) do
    with {:ok, document} <- parse_source(source, options) do
      run_safely(fn ->
        pages = Graph.pages!(document)
        do_extract_metadata(document, length(pages))
      end)
    end
  end

  @doc "Same as `extract_metadata/2`, raising on error."
  @spec extract_metadata!(source(), keyword()) :: map()
  def extract_metadata!(source, options \\ []) when is_list(options) do
    unwrap!(extract_metadata(source, options), "Metadata extraction failed")
  end

  @doc """
  Single-pass document-intelligence extraction that parses the PDF binary once and
  returns `%{page_count, metadata, page_labels, fonts, links, images, tables, text, pages}`.

  Ideal for RAG pipelines, indexing, and comprehensive document auditing.
  """
  @spec extract_structured(source(), keyword()) :: {:ok, map()} | {:error, term()}
  def extract_structured(source, options \\ []) when is_list(options) do
    with {:ok, document} <- parse_source(source, options) do
      run_safely(fn -> do_extract_structured(document, options) end)
    end
  end

  @doc "Same as `extract_structured/2`, raising on error."
  @spec extract_structured!(source(), keyword()) :: map()
  def extract_structured!(source, options \\ []) when is_list(options) do
    unwrap!(extract_structured(source, options), "Structured extraction failed")
  end

  defp do_extract_images(document, options) do
    pages = Graph.pages!(document)
    selected = select_pages(pages, Keyword.get(options, :pages, :all))

    Enum.flat_map(selected, fn {page, page_num} ->
      extract_page_images(document, page, page_num)
    end)
  end

  defp do_extract_links(document, options) do
    pages = Graph.pages!(document)
    selected = select_pages(pages, Keyword.get(options, :pages, :all))

    Enum.flat_map(selected, fn {page, page_num} ->
      extract_page_links(document, page, page_num)
    end)
  end

  defp do_search_text(document, query, case_sensitive?, options) do
    pages =
      TextExtractor.extract(document,
        layout: true,
        pages: Keyword.get(options, :pages, :all)
      )

    Enum.flat_map(pages, fn %{page: page_num, spans: spans} ->
      search_page_spans(page_num, spans, query, case_sensitive?)
    end)
  end

  # --- Source & Error Helpers ---

  defp parse_source(%Document{} = document, _options), do: {:ok, document}

  defp parse_source(pdf, options) when is_binary(pdf) do
    Parser.parse(pdf, Keyword.take(options, @parser_option_keys))
  end

  defp parse_source(_other, _options), do: {:error, :invalid_source}

  defp run_safely(fun) do
    {:ok, fun.()}
  rescue
    e in ArgumentError -> {:error, e.message}
  catch
    {:pdf_error, reason} -> {:error, reason}
  end

  # --- Audit Builder ---

  defp build_audit(document) do
    pages = Graph.pages!(document)
    cat = catalog(document)
    page_audit = scan_pages(document, pages, Map.has_key?(cat, "AA"))
    object_audit = scan_objects(document, page_audit.content_ids)

    fonts = finalize_fonts(page_audit.fonts_acc)
    images = finalize_images(page_audit.images_acc)
    security = build_security_report(document, cat, page_audit, object_audit)
    structure = build_structure_report(document, cat, fonts, images, page_audit, object_audit)

    %{
      pdf_version: document.pdf_version,
      page_count: page_audit.page_count,
      pages: Enum.reverse(page_audit.page_infos),
      fonts: fonts,
      images: images,
      security: security,
      structure: structure
    }
  end

  defp scan_pages(document, pages, cat_has_aa) do
    initial = %{
      page_count: 0,
      page_infos: [],
      font_cache: %{},
      fonts_acc: %{},
      images_acc: %{},
      has_aa: cat_has_aa,
      external_links_count: 0,
      content_ids: MapSet.new()
    }

    Enum.reduce(pages, initial, fn page, acc ->
      page_num = acc.page_count + 1
      scan_single_page(document, page, page_num, acc)
    end)
  end

  defp scan_single_page(document, page, page_num, acc) do
    page_info = analyze_page(document, page, page_num)
    resources = resolve_dict(document, page.dictionary["Resources"])

    {fonts_acc, font_cache} =
      accumulate_page_fonts(document, resources, page_num, acc.fonts_acc, acc.font_cache)

    images_acc =
      accumulate_page_images(document, page, resources, page_num, acc.images_acc)

    {has_aa, external_links_count} =
      scan_page_annots(document, page, acc.has_aa, acc.external_links_count)

    content_ids = collect_page_content_ids(document, page, acc.content_ids)

    %{
      acc
      | page_count: page_num,
        page_infos: [page_info | acc.page_infos],
        font_cache: font_cache,
        fonts_acc: fonts_acc,
        images_acc: images_acc,
        has_aa: has_aa,
        external_links_count: external_links_count,
        content_ids: content_ids
    }
  end

  # --- Page Analysis ---

  defp analyze_page(document, page, number) do
    dict = page.dictionary
    media_box = resolve_box(document, dict["MediaBox"])
    crop_box = resolve_box(document, dict["CropBox"])
    rotation = normalize_rotation(Graph.resolve!(document, dict["Rotate"]))

    {raw_w, raw_h} = box_dimensions(media_box || crop_box)
    {width, height} = if rotation in [90, 270], do: {raw_h, raw_w}, else: {raw_w, raw_h}

    %{
      number: number,
      media_box: media_box,
      crop_box: crop_box,
      rotation: rotation,
      width: width,
      height: height,
      orientation: detect_orientation(width, height),
      paper_size: detect_paper_size(width, height)
    }
  end

  defp resolve_box(_document, nil), do: nil

  defp resolve_box(document, value) do
    case Graph.resolve!(document, value) do
      [x0, y0, x1, y1]
      when is_number(x0) and is_number(y0) and is_number(x1) and is_number(y1) ->
        [x0, y0, x1, y1]

      _ ->
        nil
    end
  end

  defp normalize_rotation(rot) when is_integer(rot) do
    case Integer.mod(rot, 360) do
      r when r in [0, 90, 180, 270] -> r
      _ -> 0
    end
  end

  defp normalize_rotation(_), do: 0

  defp box_dimensions([x0, y0, x1, y1]), do: {abs(x1 - x0), abs(y1 - y0)}
  defp box_dimensions(_), do: {0, 0}

  defp detect_orientation(w, h) when w > h, do: :landscape
  defp detect_orientation(w, h) when h > w, do: :portrait
  defp detect_orientation(_, _), do: :square

  defp detect_paper_size(width, height) when width > 0 and height > 0 do
    {short, long} = {min(width, height), max(width, height)}

    Enum.find_value(@paper_sizes, :custom, fn {name, sw, lh} ->
      if abs(short - sw) <= @paper_size_tolerance and abs(long - lh) <= @paper_size_tolerance do
        name
      end
    end)
  end

  defp detect_paper_size(_, _), do: :custom

  # --- Font Inventory ---

  defp accumulate_page_fonts(_document, nil, _page_num, fonts_acc, font_cache) do
    {fonts_acc, font_cache}
  end

  defp accumulate_page_fonts(document, resources, page_num, fonts_acc, font_cache) do
    accumulate_resources_fonts(
      document,
      resources,
      page_num,
      MapSet.new(),
      fonts_acc,
      font_cache
    )
  end

  defp accumulate_resources_fonts(document, resources, page_num, seen, fonts_acc, font_cache) do
    {fonts_acc, font_cache} =
      accumulate_font_dict(document, resources["Font"], page_num, fonts_acc, font_cache)

    accumulate_xobject_fonts(
      document,
      resources["XObject"],
      page_num,
      seen,
      fonts_acc,
      font_cache
    )
  end

  defp accumulate_font_dict(_document, nil, _page_num, fonts_acc, font_cache) do
    {fonts_acc, font_cache}
  end

  defp accumulate_font_dict(document, font_dict_ref, page_num, fonts_acc, font_cache) do
    case resolve_dict(document, font_dict_ref) do
      nil ->
        {fonts_acc, font_cache}

      font_dict ->
        Enum.reduce(font_dict, {fonts_acc, font_cache}, fn {res_name, ref_or_dict},
                                                           {f_acc, cache} ->
          record_font_entry(document, res_name, ref_or_dict, page_num, f_acc, cache)
        end)
    end
  end

  defp accumulate_xobject_fonts(_document, nil, _page_num, _seen, fonts_acc, font_cache) do
    {fonts_acc, font_cache}
  end

  defp accumulate_xobject_fonts(document, xobj_ref, page_num, seen, fonts_acc, font_cache) do
    case resolve_dict(document, xobj_ref) do
      nil ->
        {fonts_acc, font_cache}

      xobj_dict ->
        Enum.reduce(xobj_dict, {fonts_acc, font_cache}, fn {_name, ref}, {f_acc, cache} ->
          accumulate_nested_xobject_fonts(document, ref, page_num, seen, f_acc, cache)
        end)
    end
  end

  defp accumulate_nested_xobject_fonts(document, ref, page_num, seen, fonts_acc, font_cache) do
    if MapSet.member?(seen, ref) do
      {fonts_acc, font_cache}
    else
      do_accumulate_nested_xobject_fonts(document, ref, page_num, seen, fonts_acc, font_cache)
    end
  end

  defp do_accumulate_nested_xobject_fonts(document, ref, page_num, seen, fonts_acc, font_cache) do
    case Graph.resolve!(document, ref) do
      %Stream{dictionary: %{"Subtype" => {:name, "Form"}} = dict} ->
        case resolve_dict(document, dict["Resources"]) do
          nil ->
            {fonts_acc, font_cache}

          nested_res ->
            accumulate_resources_fonts(
              document,
              nested_res,
              page_num,
              MapSet.put(seen, ref),
              fonts_acc,
              font_cache
            )
        end

      _ ->
        {fonts_acc, font_cache}
    end
  end

  defp record_font_entry(document, res_name, ref_or_dict, page_num, fonts_acc, font_cache) do
    {resolved, font_cache} = resolve_font_meta(document, ref_or_dict, font_cache)

    case resolved do
      {:ok, meta} ->
        base_font = meta.base_font_raw || res_name
        subset = if meta.base_font_raw, do: meta.subset, else: subset_font_name?(base_font)

        dedup_key =
          font_dedup_key(ref_or_dict, base_font, meta.subtype, meta.embedded, meta.encoding)

        updated = put_font_acc(fonts_acc, dedup_key, res_name, base_font, subset, meta, page_num)
        {updated, font_cache}

      :not_a_font ->
        {fonts_acc, font_cache}
    end
  end

  defp resolve_font_meta(document, %Reference{object_id: id} = ref, font_cache) do
    case Map.fetch(font_cache, id) do
      {:ok, cached} ->
        {cached, font_cache}

      :error ->
        result = extract_font_meta(document, Graph.resolve!(document, ref))
        {result, Map.put(font_cache, id, result)}
    end
  end

  defp resolve_font_meta(document, ref_or_dict, font_cache) do
    {extract_font_meta(document, Graph.resolve!(document, ref_or_dict)), font_cache}
  end

  defp extract_font_meta(document, dict) when is_map(dict) and not is_struct(dict) do
    base_font_raw = name_string(dict["BaseFont"])

    {:ok,
     %{
       base_font_raw: base_font_raw,
       subtype: name_string(dict["Subtype"]) || "Unknown",
       encoding: font_encoding(document, dict["Encoding"]),
       embedded: font_embedded?(document, dict),
       subset: if(base_font_raw, do: subset_font_name?(base_font_raw), else: false)
     }}
  end

  defp extract_font_meta(_document, _other), do: :not_a_font

  defp put_font_acc(fonts_acc, dedup_key, res_name, base_font, subset, meta, page_num) do
    case Map.fetch(fonts_acc, dedup_key) do
      {:ok, existing} ->
        updated = %{
          existing
          | name: min(existing.name, res_name),
            pages: prepend_unique_page(existing.pages, page_num)
        }

        Map.put(fonts_acc, dedup_key, updated)

      :error ->
        Map.put(fonts_acc, dedup_key, %{
          name: res_name,
          base_font: base_font,
          subtype: meta.subtype,
          embedded: meta.embedded,
          subset: subset,
          encoding: meta.encoding,
          pages: [page_num]
        })
    end
  end

  defp subset_font_name?(<<a, b, c, d, e, f, ?+, _::binary>>)
       when a in ?A..?Z and b in ?A..?Z and c in ?A..?Z and
              d in ?A..?Z and e in ?A..?Z and f in ?A..?Z,
       do: true

  defp subset_font_name?(_), do: false

  defp prepend_unique_page([page_num | _] = pages, page_num), do: pages
  defp prepend_unique_page(pages, page_num), do: [page_num | pages]

  defp finalize_fonts(fonts_acc) do
    fonts_acc
    |> Map.values()
    |> Enum.map(fn font -> %{font | pages: Enum.reverse(font.pages)} end)
    |> Enum.sort_by(fn f -> {f.pages, f.base_font, f.name} end)
  end

  defp font_dedup_key(%Reference{object_id: id}, _bf, _st, _emb, _enc), do: {:ref, id}
  defp font_dedup_key(_, bf, st, emb, enc), do: {:inline, bf, st, emb, enc}

  defp font_encoding(_document, nil), do: nil
  defp font_encoding(_document, {:name, enc}), do: enc

  defp font_encoding(document, ref_or_dict) do
    case Graph.resolve!(document, ref_or_dict) do
      %{"BaseEncoding" => {:name, enc}} -> enc
      dict when is_map(dict) and not is_struct(dict) -> "Custom"
      _ -> nil
    end
  end

  defp font_embedded?(document, %{"Subtype" => {:name, "Type0"}} = dict) do
    case Graph.resolve!(document, dict["DescendantFonts"]) do
      [desc | _] ->
        case Graph.resolve!(document, desc) do
          desc_dict when is_map(desc_dict) ->
            has_font_file?(document, desc_dict["FontDescriptor"])

          _ ->
            false
        end

      _ ->
        false
    end
  end

  defp font_embedded?(document, dict), do: has_font_file?(document, dict["FontDescriptor"])

  defp has_font_file?(_document, nil), do: false

  defp has_font_file?(document, descriptor_ref) do
    case resolve_dict(document, descriptor_ref) do
      nil -> false
      desc -> Enum.any?(["FontFile", "FontFile2", "FontFile3"], &Map.has_key?(desc, &1))
    end
  end

  # --- Image Inventory & Extraction ---

  defp accumulate_page_images(_document, _page, nil, _page_num, images_acc), do: images_acc

  defp accumulate_page_images(document, page, resources, page_num, images_acc) do
    case resolve_dict(document, resources["XObject"]) do
      nil ->
        images_acc

      xobj_dict when map_size(xobj_dict) == 0 ->
        images_acc

      xobj_dict ->
        case collect_xobject_image_entries(document, xobj_dict, page_num, MapSet.new()) do
          [] ->
            images_acc

          entries ->
            placements = page_image_placements(document, page, resources, page_num)
            merge_page_image_entries(entries, placements, page_num, images_acc)
        end
    end
  end

  defp collect_xobject_image_entries(document, xobj_dict, page_num, seen) do
    Enum.flat_map(xobj_dict, fn {res_name, ref} ->
      inspect_xobject_image(document, res_name, ref, page_num, seen)
    end)
  end

  defp inspect_xobject_image(document, res_name, ref, page_num, seen) do
    if MapSet.member?(seen, ref) do
      []
    else
      do_inspect_xobject_image(document, res_name, ref, page_num, seen)
    end
  end

  defp do_inspect_xobject_image(document, res_name, ref, page_num, seen) do
    case Graph.resolve!(document, ref) do
      %Stream{dictionary: %{"Subtype" => {:name, "Image"}} = dict} = stream ->
        [build_image_inventory_entry(res_name, ref, dict, stream, page_num)]

      %Stream{dictionary: %{"Subtype" => {:name, "Form"}} = dict} ->
        case resolve_xobject_dict(document, dict["Resources"]) do
          nil ->
            []

          nested_xobj ->
            collect_xobject_image_entries(document, nested_xobj, page_num, MapSet.put(seen, ref))
        end

      _ ->
        []
    end
  end

  defp build_image_inventory_entry(res_name, ref, dict, stream, page_num) do
    object_id = if match?(%Reference{}, ref), do: ref.object_id, else: nil
    dedup_key = if object_id, do: {:ref, object_id}, else: {:inline, page_num, res_name}

    %{
      dedup_key: dedup_key,
      name: res_name,
      object_id: object_id,
      width: dict["Width"] || 0,
      height: dict["Height"] || 0,
      color_space: image_color_space(dict["ColorSpace"]),
      bits_per_component: image_bpc(dict),
      filter: image_filter(stream),
      compressed_bytes: IO.iodata_length(stream.data),
      has_alpha: Map.has_key?(dict, "SMask") or Map.has_key?(dict, "Mask")
    }
  end

  defp merge_page_image_entries(entries, placements, page_num, images_acc) do
    Enum.reduce(entries, images_acc, fn entry, acc ->
      key = entry.dedup_key
      entry_placements = Map.get(placements, key, [])

      case Map.fetch(acc, key) do
        {:ok, existing} ->
          updated = %{
            existing
            | pages: prepend_unique_page(existing.pages, page_num),
              placement_chunks: [entry_placements | existing.placement_chunks]
          }

          Map.put(acc, key, updated)

        :error ->
          record =
            entry
            |> Map.delete(:dedup_key)
            |> Map.put(:pages, [page_num])
            |> Map.put(:placement_chunks, [entry_placements])

          Map.put(acc, key, record)
      end
    end)
  end

  defp finalize_images(images_acc) do
    images_acc
    |> Map.values()
    |> Enum.map(&finalize_image_entry/1)
    |> Enum.sort_by(fn img -> {img.pages, img.object_id || 0, img.name} end)
  end

  defp finalize_image_entry(entry) do
    pages = Enum.reverse(entry.pages)
    all_placements = entry.placement_chunks |> Enum.reverse() |> List.flatten()

    {eff_dpi, eff_x, eff_y} =
      case all_placements do
        [] -> {nil, nil, nil}
        list -> Enum.min_by(list, &elem(&1, 0))
      end

    entry
    |> Map.delete(:placement_chunks)
    |> Map.put(:pages, pages)
    |> Map.put(:effective_dpi, eff_dpi)
    |> Map.put(:effective_dpi_x, eff_x)
    |> Map.put(:effective_dpi_y, eff_y)
  end

  # --- Image DPI Preflight ---

  defp page_image_placements(document, page, resources, page_num) do
    content = decode_page_content(document, page)

    collect_content_placements(
      document,
      resources,
      content,
      @identity_ctm,
      page_num,
      MapSet.new()
    )
  end

  defp decode_page_content(document, page) do
    case Graph.resolve!(document, page.dictionary["Contents"]) do
      %Stream{} = stream -> safe_decode_stream(stream)
      items when is_list(items) -> Enum.map_join(items, "\n", &safe_decode_ref(document, &1))
      _ -> ""
    end
  end

  defp safe_decode_ref(document, ref) do
    case Graph.resolve!(document, ref) do
      %Stream{} = stream -> safe_decode_stream(stream)
      _ -> ""
    end
  end

  defp safe_decode_stream(stream) do
    case Filters.decode(stream) do
      {:ok, bytes} -> bytes
      {:error, _} -> ""
    end
  end

  defp collect_content_placements(_doc, _res_ref, "", _ctm, _page_num, _seen), do: %{}

  defp collect_content_placements(document, resources_ref, content, initial_ctm, page_num, seen) do
    case resolve_xobject_dict(document, resources_ref) do
      xobj_dict when is_map(xobj_dict) and map_size(xobj_dict) > 0 ->
        content
        |> tokenize_content_ops([])
        |> walk_content_ops(initial_ctm, [], [], [])
        |> Enum.reduce(%{}, fn {res_name, ctm}, acc ->
          accumulate_xobject_placement(document, xobj_dict, res_name, ctm, page_num, seen, acc)
        end)

      _ ->
        %{}
    end
  end

  defp accumulate_xobject_placement(document, xobj_dict, res_name, ctm, page_num, seen, acc) do
    case Map.get(xobj_dict, res_name) do
      nil -> acc
      ref -> resolve_xobject_placement(document, res_name, ref, ctm, page_num, seen, acc)
    end
  end

  defp resolve_xobject_placement(document, res_name, ref, ctm, page_num, seen, acc) do
    if MapSet.member?(seen, ref) do
      acc
    else
      do_resolve_xobject_placement(document, res_name, ref, ctm, page_num, seen, acc)
    end
  end

  defp do_resolve_xobject_placement(document, res_name, ref, ctm, page_num, seen, acc) do
    case Graph.resolve!(document, ref) do
      %Stream{dictionary: %{"Subtype" => {:name, "Image"}} = dict} ->
        record_image_dpi(res_name, ref, dict, ctm, page_num, acc)

      %Stream{dictionary: %{"Subtype" => {:name, "Form"}} = dict} = stream ->
        resolve_form_xobject_placements(document, ref, dict, stream, ctm, page_num, seen, acc)

      _ ->
        acc
    end
  end

  defp resolve_form_xobject_placements(document, ref, dict, stream, ctm, page_num, seen, acc) do
    case resolve_dict(document, dict["Resources"]) do
      nil ->
        acc

      form_resources ->
        form_ctm = multiply_ctm(parse_matrix(dict["Matrix"]), ctm)
        form_bytes = safe_decode_stream(stream)

        nested =
          collect_content_placements(
            document,
            form_resources,
            form_bytes,
            form_ctm,
            page_num,
            MapSet.put(seen, ref)
          )

        Map.merge(acc, nested, fn _k, v1, v2 -> v1 ++ v2 end)
    end
  end

  defp record_image_dpi(res_name, ref, dict, {a, b, c, d, _e, _f}, page_num, acc) do
    width = dict["Width"] || 0
    height = dict["Height"] || 0
    rw = :math.sqrt(a * a + b * b)
    rh = :math.sqrt(c * c + d * d)

    if rw > 0 and rh > 0 and width > 0 and height > 0 do
      dpi_x = Float.round(width / (rw / 72.0), 1)
      dpi_y = Float.round(height / (rh / 72.0), 1)
      eff = min(dpi_x, dpi_y)
      object_id = if match?(%Reference{}, ref), do: ref.object_id, else: nil
      key = if object_id, do: {:ref, object_id}, else: {:inline, page_num, res_name}
      Map.update(acc, key, [{eff, dpi_x, dpi_y}], &[{eff, dpi_x, dpi_y} | &1])
    else
      acc
    end
  end

  defp parse_matrix([a, b, c, d, e, f])
       when is_number(a) and is_number(b) and is_number(c) and is_number(d) and is_number(e) and
              is_number(f) do
    {a * 1.0, b * 1.0, c * 1.0, d * 1.0, e * 1.0, f * 1.0}
  end

  defp parse_matrix(_), do: @identity_ctm

  defp multiply_ctm({a1, b1, c1, d1, e1, f1}, {a2, b2, c2, d2, e2, f2}) do
    {
      a1 * a2 + b1 * c2,
      a1 * b2 + b1 * d2,
      c1 * a2 + d1 * c2,
      c1 * b2 + d1 * d2,
      e1 * a2 + f1 * c2 + e2,
      e1 * b2 + f1 * d2 + f2
    }
  end

  defp walk_content_ops([], _ctm, _stack, _operands, placements), do: Enum.reverse(placements)

  defp walk_content_ops([:q | rest], ctm, stack, _operands, placements) do
    walk_content_ops(rest, ctm, [ctm | stack], [], placements)
  end

  defp walk_content_ops([:Q | rest], ctm, stack, _operands, placements) do
    {prev_ctm, rest_stack} = pop_ctm(stack, ctm)
    walk_content_ops(rest, prev_ctm, rest_stack, [], placements)
  end

  defp walk_content_ops([:cm | rest], ctm, stack, [f, e, d, c, b, a | _], placements)
       when is_number(a) and is_number(b) and is_number(c) and is_number(d) and is_number(e) and
              is_number(f) do
    new_ctm = multiply_ctm({a * 1.0, b * 1.0, c * 1.0, d * 1.0, e * 1.0, f * 1.0}, ctm)
    walk_content_ops(rest, new_ctm, stack, [], placements)
  end

  defp walk_content_ops([:cm | rest], ctm, stack, _operands, placements) do
    walk_content_ops(rest, ctm, stack, [], placements)
  end

  defp walk_content_ops([:do | rest], ctm, stack, [{:name, name} | _], placements) do
    walk_content_ops(rest, ctm, stack, [], [{name, ctm} | placements])
  end

  defp walk_content_ops([:do | rest], ctm, stack, _operands, placements) do
    walk_content_ops(rest, ctm, stack, [], placements)
  end

  defp walk_content_ops([:other | rest], ctm, stack, _operands, placements) do
    walk_content_ops(rest, ctm, stack, [], placements)
  end

  defp walk_content_ops([{:name, _} = tok | rest], ctm, stack, operands, placements) do
    walk_content_ops(rest, ctm, stack, [tok | operands], placements)
  end

  defp walk_content_ops([{:num, n} | rest], ctm, stack, operands, placements) do
    walk_content_ops(rest, ctm, stack, [n | operands], placements)
  end

  defp pop_ctm([prev | rest], _ctm), do: {prev, rest}
  defp pop_ctm([], ctm), do: {ctm, []}

  defp tokenize_content_ops(<<>>, acc), do: Enum.reverse(acc)

  defp tokenize_content_ops(<<c, rest::binary>>, acc) when c in @pdf_white do
    tokenize_content_ops(rest, acc)
  end

  defp tokenize_content_ops(<<"%", rest::binary>>, acc) do
    tokenize_content_ops(skip_pdf_comment(rest), acc)
  end

  defp tokenize_content_ops(<<"(", rest::binary>>, acc) do
    tokenize_content_ops(skip_pdf_string(rest, 1), [:other | acc])
  end

  defp tokenize_content_ops(<<"<<", rest::binary>>, acc) do
    tokenize_content_ops(rest, [:other | acc])
  end

  defp tokenize_content_ops(<<">>", rest::binary>>, acc) do
    tokenize_content_ops(rest, [:other | acc])
  end

  defp tokenize_content_ops(<<"<", rest::binary>>, acc) do
    tokenize_content_ops(skip_hex_string(rest), [:other | acc])
  end

  defp tokenize_content_ops(<<c, rest::binary>>, acc) when c in [?[, ?], ?{, ?}] do
    tokenize_content_ops(rest, [:other | acc])
  end

  defp tokenize_content_ops(<<"/", rest::binary>>, acc) do
    {name, tail} = read_pdf_word(rest)
    tokenize_content_ops(tail, [{:name, name} | acc])
  end

  defp tokenize_content_ops(bin, acc) do
    {word, tail} = read_pdf_word(bin)
    tokenize_content_ops(tail, [classify_pdf_word(word) | acc])
  end

  defp skip_pdf_comment(<<>>), do: <<>>
  defp skip_pdf_comment(<<c, rest::binary>>) when c in [?\n, ?\r], do: rest
  defp skip_pdf_comment(<<_, rest::binary>>), do: skip_pdf_comment(rest)

  defp skip_pdf_string(<<>>, _depth), do: <<>>
  defp skip_pdf_string(<<"\\", _, rest::binary>>, depth), do: skip_pdf_string(rest, depth)
  defp skip_pdf_string(<<"(", rest::binary>>, depth), do: skip_pdf_string(rest, depth + 1)
  defp skip_pdf_string(<<")", rest::binary>>, 1), do: rest
  defp skip_pdf_string(<<")", rest::binary>>, depth), do: skip_pdf_string(rest, depth - 1)
  defp skip_pdf_string(<<_, rest::binary>>, depth), do: skip_pdf_string(rest, depth)

  defp skip_hex_string(<<>>), do: <<>>
  defp skip_hex_string(<<">", rest::binary>>), do: rest
  defp skip_hex_string(<<_, rest::binary>>), do: skip_hex_string(rest)

  defp read_pdf_word(bin) do
    len = scan_pdf_word_len(bin, 0)
    <<word::binary-size(^len), tail::binary>> = bin
    {word, tail}
  end

  defp scan_pdf_word_len(<<>>, len), do: len

  defp scan_pdf_word_len(<<c, _::binary>>, len) when c in @pdf_white or c in @pdf_delim, do: len

  defp scan_pdf_word_len(<<_, rest::binary>>, len), do: scan_pdf_word_len(rest, len + 1)

  defp classify_pdf_word("q"), do: :q
  defp classify_pdf_word("Q"), do: :Q
  defp classify_pdf_word("cm"), do: :cm
  defp classify_pdf_word("Do"), do: :do

  defp classify_pdf_word(<<c, _::binary>> = word)
       when c in ?0..?9 or c in [?-, ?+, ?.] do
    parse_pdf_number(word)
  end

  defp classify_pdf_word(_word), do: :other

  defp parse_pdf_number(word) do
    case Float.parse(word) do
      {num, ""} -> {:num, num}
      _ -> parse_leading_dot_number(word)
    end
  end

  defp parse_leading_dot_number(<<"." <> _>> = word), do: parse_prefixed_float("0" <> word)
  defp parse_leading_dot_number(<<"-." <> rest>>), do: parse_prefixed_float("-0." <> rest)
  defp parse_leading_dot_number(<<"+." <> rest>>), do: parse_prefixed_float("0." <> rest)
  defp parse_leading_dot_number(_), do: :other

  defp parse_prefixed_float(str) do
    case Float.parse(str) do
      {num, ""} -> {:num, num}
      _ -> :other
    end
  end

  defp extract_page_images(document, page, page_num) do
    extract_xobject_images(document, page.dictionary["Resources"], page_num, MapSet.new())
  end

  defp extract_xobject_images(document, resources_ref, page_num, seen) do
    case resolve_xobject_dict(document, resources_ref) do
      nil ->
        []

      xobj_dict ->
        Enum.flat_map(xobj_dict, fn {res_name, ref} ->
          decode_xobject_image(document, res_name, ref, page_num, seen)
        end)
    end
  end

  defp resolve_xobject_dict(document, resources_ref) do
    with resources when is_map(resources) <- resolve_dict(document, resources_ref) do
      resolve_dict(document, resources["XObject"])
    end
  end

  defp decode_xobject_image(document, res_name, ref, page_num, seen) do
    if MapSet.member?(seen, ref) do
      []
    else
      case Graph.resolve!(document, ref) do
        %Stream{dictionary: %{"Subtype" => {:name, "Image"}} = dict} = stream ->
          [decode_image_stream(document, res_name, ref, dict, stream, page_num)]

        %Stream{dictionary: %{"Subtype" => {:name, "Form"}} = dict} ->
          extract_xobject_images(document, dict["Resources"], page_num, MapSet.put(seen, ref))

        _ ->
          []
      end
    end
  end

  defp decode_image_stream(document, res_name, ref, dict, stream, page_num) do
    object_id = if match?(%Reference{}, ref), do: ref.object_id, else: nil
    cs = image_color_space(dict["ColorSpace"])
    bpc = image_bpc(dict)
    {format, data} = decode_image_data(stream, cs)
    alpha = decode_smask(document, dict["SMask"])

    %{
      page: page_num,
      name: res_name,
      object_id: object_id,
      format: format,
      width: dict["Width"] || 0,
      height: dict["Height"] || 0,
      color_space: cs,
      bits_per_component: bpc,
      data: data,
      alpha: alpha
    }
  end

  defp decode_image_data(%Stream{} = stream, cs) do
    if dct_decode?(stream) do
      {:jpeg, IO.iodata_to_binary(stream.data)}
    else
      data =
        case Filters.decode(stream) do
          {:ok, decoded} -> decoded
          {:error, reason} -> Syntax.fail(reason)
        end

      {raw_format_for_cs(cs), data}
    end
  end

  defp dct_decode?(%Stream{dictionary: dict}) do
    case dict["Filter"] do
      {:name, "DCTDecode"} -> true
      list when is_list(list) -> Enum.any?(list, &(&1 == {:name, "DCTDecode"}))
      _ -> false
    end
  end

  defp raw_format_for_cs("DeviceRGB"), do: :raw_rgb
  defp raw_format_for_cs("DeviceGray"), do: :raw_gray
  defp raw_format_for_cs("DeviceCMYK"), do: :raw_cmyk
  defp raw_format_for_cs(_), do: :raw

  defp decode_smask(_document, nil), do: nil

  defp decode_smask(document, smask_ref) do
    case Graph.resolve!(document, smask_ref) do
      %Stream{} = smask_stream ->
        case Filters.decode(smask_stream) do
          {:ok, data} -> data
          {:error, _} -> nil
        end

      _ ->
        nil
    end
  end

  defp image_color_space({:name, cs}), do: cs
  defp image_color_space([{:name, cs} | _]), do: cs
  defp image_color_space(_), do: "Unknown"

  defp image_bpc(%{"BitsPerComponent" => bpc}) when is_integer(bpc), do: bpc
  defp image_bpc(%{"ImageMask" => true}), do: 1
  defp image_bpc(_), do: 8

  defp image_filter(%Stream{dictionary: %{"Filter" => {:name, name}}}), do: name

  defp image_filter(%Stream{dictionary: %{"Filter" => list}}) when is_list(list) do
    Enum.map(list, fn item -> name_string(item) || "Unknown" end)
  end

  defp image_filter(%Stream{filters: [:flate]}), do: "FlateDecode"
  defp image_filter(_), do: "None"

  # --- Security & Threat Audit ---

  defp build_security_report(document, cat, page_audit, object_audit) do
    enc_info = document.source_info[:encryption]
    trailer_enc = get_in(document.source_info, [:trailer, "Encrypt"])
    encrypted = enc_info != nil or trailer_enc != nil
    algorithm = encryption_algorithm(encrypted, enc_info)

    has_js = object_audit.has_js
    has_open_action = Map.has_key?(cat, "OpenAction")
    has_aa = page_audit.has_aa
    has_launch = object_audit.has_launch
    external_links_count = page_audit.external_links_count
    embedded_files_count = count_embedded_files(document)
    signatures_count = length(Inspection.signatures(document))

    flags =
      []
      |> maybe_flag(has_js, :javascript)
      |> maybe_flag(has_open_action, :open_action)
      |> maybe_flag(has_launch, :launch_action)
      |> maybe_flag(has_aa, :additional_actions)
      |> maybe_flag(external_links_count > 0, :external_links)
      |> maybe_flag(embedded_files_count > 0, :embedded_files)
      |> maybe_flag(not encrypted, :unencrypted)

    %{
      encrypted: encrypted,
      algorithm: algorithm,
      has_javascript: has_js,
      has_open_action: has_open_action,
      has_additional_actions: has_aa,
      has_launch_actions: has_launch,
      external_links_count: external_links_count,
      embedded_files_count: embedded_files_count,
      signatures_count: signatures_count,
      risk_flags: flags
    }
  end

  defp encryption_algorithm(false, _), do: :none
  defp encryption_algorithm(true, %{revision: 2}), do: :rc4_40
  defp encryption_algorithm(true, %{revision: 3}), do: :rc4_128
  defp encryption_algorithm(true, %{revision: 4}), do: :aes_128
  defp encryption_algorithm(true, %{revision: rev}) when rev in [5, 6], do: :aes_256
  defp encryption_algorithm(true, _), do: :unknown

  defp scan_page_annots(document, page, has_aa, external_links_count) do
    has_aa = has_aa or Map.has_key?(page.dictionary, "AA")

    case page.dictionary["Annots"] do
      nil ->
        {has_aa, external_links_count}

      annots_ref ->
        scan_annots_list(
          document,
          Graph.resolve!(document, annots_ref),
          has_aa,
          external_links_count
        )
    end
  end

  defp scan_annots_list(document, annots, has_aa, external_links_count) when is_list(annots) do
    Enum.reduce(annots, {has_aa, external_links_count}, fn ref, {aa_acc, links_acc} ->
      scan_single_annot(document, ref, aa_acc, links_acc)
    end)
  end

  defp scan_annots_list(_document, _other, has_aa, external_links_count) do
    {has_aa, external_links_count}
  end

  defp scan_single_annot(document, ref, aa_acc, links_acc) do
    case Graph.resolve!(document, ref) do
      annot when is_map(annot) ->
        next_aa = aa_acc or Map.has_key?(annot, "AA")
        next_links = links_acc + uri_link_increment(document, annot)
        {next_aa, next_links}

      _ ->
        {aa_acc, links_acc}
    end
  end

  defp uri_link_increment(document, %{"Subtype" => {:name, "Link"}, "A" => action_ref}) do
    case resolve_dict(document, action_ref) do
      %{"S" => {:name, "URI"}} -> 1
      _ -> 0
    end
  end

  defp uri_link_increment(_document, _annot), do: 0

  defp count_embedded_files(document) do
    length(Inspection.attachments(document))
  catch
    {:pdf_error, _} -> 0
  end

  defp maybe_flag(flags, true, flag), do: flags ++ [flag]
  defp maybe_flag(flags, false, _flag), do: flags

  # --- Single-Pass Object Scan & Structural Audit ---

  defp scan_objects(document, content_ids) do
    reachable = Graph.reachable(document, [document.root_reference, document.info_reference])

    initial = %{
      has_js: false,
      has_launch: false,
      orphan_objects: 0,
      font_stream_ids: MapSet.new(),
      embedded_ids: MapSet.new(),
      image_bytes: 0,
      other_bytes: 0,
      pending_streams: []
    }

    acc =
      Enum.reduce(document.objects, initial, fn {id, obj}, state ->
        scan_single_object(id, obj, reachable, state)
      end)

    size_breakdown =
      finalize_size_breakdown(
        acc.pending_streams,
        acc.image_bytes,
        acc.other_bytes,
        content_ids,
        acc.font_stream_ids,
        acc.embedded_ids
      )

    %{
      has_js: acc.has_js,
      has_launch: acc.has_launch,
      orphan_objects: acc.orphan_objects,
      size_breakdown: size_breakdown
    }
  end

  defp scan_single_object(id, obj, reachable, state) do
    value = obj.value
    {has_js, has_launch} = scan_value_threats(value, state.has_js, state.has_launch)

    orphan_objects =
      if MapSet.member?(reachable, Reference.new(id, obj.generation)) do
        state.orphan_objects
      else
        state.orphan_objects + 1
      end

    state = %{state | has_js: has_js, has_launch: has_launch, orphan_objects: orphan_objects}
    accumulate_object_metadata_and_size(id, value, state)
  end

  defp accumulate_object_metadata_and_size(id, %Stream{dictionary: dict} = stream, state) do
    bytes = IO.iodata_length(stream.data)

    if dict["Subtype"] == {:name, "Image"} do
      %{state | image_bytes: state.image_bytes + bytes}
    else
      %{state | pending_streams: [{id, bytes, dict} | state.pending_streams]}
    end
  end

  defp accumulate_object_metadata_and_size(_id, value, state) do
    font_stream_ids = maybe_collect_font_stream_ids(value, state.font_stream_ids)
    embedded_ids = maybe_collect_embedded_ids(value, state.embedded_ids)
    other_bytes = state.other_bytes + byte_size(:erlang.term_to_binary(value))

    %{
      state
      | font_stream_ids: font_stream_ids,
        embedded_ids: embedded_ids,
        other_bytes: other_bytes
    }
  end

  defp maybe_collect_font_stream_ids(%{"Type" => {:name, "FontDescriptor"}} = desc, acc) do
    collect_dict_ref_ids(desc, ["FontFile", "FontFile2", "FontFile3"], acc)
  end

  defp maybe_collect_font_stream_ids(_value, acc), do: acc

  defp maybe_collect_embedded_ids(%{"EF" => ef}, acc) when is_map(ef) do
    collect_dict_ref_ids(ef, ["UF", "F"], acc)
  end

  defp maybe_collect_embedded_ids(_value, acc), do: acc

  defp scan_value_threats(_value, true, true), do: {true, true}

  defp scan_value_threats(%Stream{dictionary: dict}, has_js, has_launch) do
    scan_value_threats(dict, has_js, has_launch)
  end

  defp scan_value_threats(map, has_js, has_launch) when is_map(map) and not is_struct(map) do
    s_val = Map.get(map, "S")

    has_js =
      has_js or
        Map.has_key?(map, "JS") or
        Map.has_key?(map, "JavaScript") or
        s_val == {:name, "JavaScript"}

    has_launch = has_launch or s_val == {:name, "Launch"}

    if has_js and has_launch do
      {true, true}
    else
      scan_map_threats(map, has_js, has_launch)
    end
  end

  defp scan_value_threats(list, has_js, has_launch) when is_list(list) do
    scan_list_threats(list, has_js, has_launch)
  end

  defp scan_value_threats(_value, has_js, has_launch), do: {has_js, has_launch}

  defp scan_map_threats(map, has_js, has_launch) do
    Enum.reduce_while(map, {has_js, has_launch}, fn {_k, v}, {js, launch} ->
      case scan_value_threats(v, js, launch) do
        {true, true} -> {:halt, {true, true}}
        next -> {:cont, next}
      end
    end)
  end

  defp scan_list_threats(list, has_js, has_launch) do
    Enum.reduce_while(list, {has_js, has_launch}, fn v, {js, launch} ->
      case scan_value_threats(v, js, launch) do
        {true, true} -> {:halt, {true, true}}
        next -> {:cont, next}
      end
    end)
  end

  defp build_structure_report(document, cat, fonts, images, page_audit, object_audit) do
    hints =
      optimization_hints(
        document,
        fonts,
        images,
        object_audit.orphan_objects,
        page_audit.content_ids
      )

    %{
      total_objects: map_size(document.objects),
      orphan_objects: object_audit.orphan_objects,
      tagged: Map.has_key?(cat, "StructTreeRoot"),
      lang: decode_text(Graph.resolve!(document, cat["Lang"])),
      has_xmp_metadata: Map.has_key?(cat, "Metadata"),
      has_outlines: Map.has_key?(cat, "Outlines"),
      has_acroform: Map.has_key?(cat, "AcroForm"),
      size_breakdown: object_audit.size_breakdown,
      optimization_hints: hints
    }
  end

  defp collect_page_content_ids(document, page, acc) do
    case page.dictionary["Contents"] do
      %Reference{object_id: id} ->
        MapSet.put(acc, id)

      refs when is_list(refs) ->
        put_ref_ids(refs, acc)

      contents ->
        resolve_content_ref_ids(document, contents, acc)
    end
  end

  defp resolve_content_ref_ids(document, contents, acc) do
    case Graph.resolve!(document, contents) do
      refs when is_list(refs) -> put_ref_ids(refs, acc)
      _ -> acc
    end
  end

  defp put_ref_ids(refs, acc) do
    Enum.reduce(refs, acc, fn
      %Reference{object_id: id}, inner -> MapSet.put(inner, id)
      _, inner -> inner
    end)
  end

  defp collect_dict_ref_ids(dict, keys, acc) do
    Enum.reduce(keys, acc, fn key, inner ->
      case dict[key] do
        %Reference{object_id: ref_id} -> MapSet.put(inner, ref_id)
        _ -> inner
      end
    end)
  end

  defp finalize_size_breakdown(
         pending_streams,
         image_bytes,
         other_bytes,
         content_ids,
         font_stream_ids,
         embedded_ids
       ) do
    initial = %{
      images: image_bytes,
      fonts: 0,
      content_streams: 0,
      metadata: 0,
      embedded_files: 0,
      other: other_bytes
    }

    Enum.reduce(pending_streams, initial, fn {id, bytes, dict}, acc ->
      bucket = classify_stream_bucket(id, dict, content_ids, font_stream_ids, embedded_ids)
      Map.update!(acc, bucket, &(&1 + bytes))
    end)
  end

  defp classify_stream_bucket(id, dict, content_ids, font_stream_ids, embedded_ids) do
    cond do
      MapSet.member?(font_stream_ids, id) ->
        :fonts

      MapSet.member?(content_ids, id) ->
        :content_streams

      dict["Type"] == {:name, "Metadata"} ->
        :metadata

      dict["Type"] == {:name, "EmbeddedFile"} or MapSet.member?(embedded_ids, id) ->
        :embedded_files

      true ->
        :other
    end
  end

  defp optimization_hints(document, fonts, images, orphan_objects, content_ids) do
    has_unembedded_fonts = Enum.any?(fonts, &(not &1.embedded))
    has_uncompressed_content = uncompressed_content?(document, content_ids)

    has_large_raw_images =
      Enum.any?(images, fn img ->
        img.filter == "None" and img.compressed_bytes > @large_raw_image_threshold
      end)

    has_low_resolution_images =
      Enum.any?(images, fn img ->
        is_number(img.effective_dpi) and img.effective_dpi < @low_dpi_threshold
      end)

    has_oversized_images =
      Enum.any?(images, fn img ->
        is_number(img.effective_dpi) and img.effective_dpi > @oversized_dpi_threshold
      end)

    []
    |> maybe_flag(has_unembedded_fonts, :unembedded_fonts)
    |> maybe_flag(orphan_objects > 0, :orphan_objects_present)
    |> maybe_flag(has_uncompressed_content, :uncompressed_content_streams)
    |> maybe_flag(has_large_raw_images, :large_raw_images)
    |> maybe_flag(has_low_resolution_images, :low_resolution_images)
    |> maybe_flag(has_oversized_images, :oversized_images)
  end

  defp uncompressed_content?(document, content_ids) do
    Enum.any?(content_ids, fn id ->
      case document.objects[id] do
        %{value: %Stream{dictionary: dict, filters: filters}} ->
          is_nil(dict["Filter"]) and filters == []

        _ ->
          false
      end
    end)
  end

  # --- Link Extraction ---

  defp extract_page_links(document, page, page_num) do
    case Graph.resolve!(document, page.dictionary["Annots"]) do
      annots when is_list(annots) ->
        Enum.flat_map(annots, fn ref ->
          build_link_entry(document, ref, page_num)
        end)

      _ ->
        []
    end
  end

  defp build_link_entry(document, ref, page_num) do
    case Graph.resolve!(document, ref) do
      %{"Subtype" => {:name, "Link"}} = annot ->
        rect = resolve_box(document, annot["Rect"])
        {type, uri, destination} = classify_link_target(document, annot)
        [%{page: page_num, type: type, uri: uri, destination: destination, rect: rect}]

      _ ->
        []
    end
  end

  defp classify_link_target(document, %{"A" => action_ref}) do
    case resolve_dict(document, action_ref) do
      %{"S" => {:name, "URI"}} = action ->
        {:uri, decode_text(Graph.resolve!(document, action["URI"])), nil}

      %{"S" => {:name, "GoTo"}} = action ->
        {:goto, nil, resolve_destination(document, action["D"])}

      %{"S" => {:name, "Named"}} = action ->
        {:named, nil, resolve_named_action(action["N"])}

      _ ->
        {:unknown, nil, nil}
    end
  end

  defp classify_link_target(document, %{"Dest" => dest}) do
    {:goto, nil, resolve_destination(document, dest)}
  end

  defp classify_link_target(_document, _annot), do: {:unknown, nil, nil}

  defp resolve_destination(document, dest) do
    case Graph.resolve!(document, dest) do
      value when is_binary(value) -> decode_text(value)
      {:hex_string, _} = value -> decode_text(value)
      {:name, name} -> name
      list when is_list(list) -> Enum.map(list, &simplify_dest_item/1)
      other -> other
    end
  end

  defp simplify_dest_item({:name, name}), do: name
  defp simplify_dest_item(%Reference{object_id: id}), do: {:page_ref, id}
  defp simplify_dest_item(other), do: other

  defp resolve_named_action({:name, name}), do: name
  defp resolve_named_action(other), do: decode_text(other)

  # --- Positioned Text Search ---

  defp validate_query(query) when is_binary(query) and query != "", do: :ok
  defp validate_query(%Regex{}), do: :ok
  defp validate_query(_), do: {:error, :invalid_query}

  defp validate_boolean(options, key, default) do
    val = Keyword.get(options, key, default)
    if is_boolean(val), do: {:ok, val}, else: {:error, {:invalid_option, key}}
  end

  defp search_page_spans(page_num, spans, %Regex{} = regex, _case_sensitive?) do
    Enum.flat_map(spans, fn span ->
      Regex.scan(regex, span.text)
      |> Enum.map(fn [matched | _] ->
        %{
          page: page_num,
          match: matched,
          context: span.text,
          x: span.x,
          y: span.y,
          font_size: span.font_size
        }
      end)
    end)
  end

  defp search_page_spans(page_num, spans, query, true) do
    Enum.flat_map(spans, fn span ->
      :binary.matches(span.text, query)
      |> Enum.map(fn {start, len} ->
        %{
          page: page_num,
          match: binary_part(span.text, start, len),
          context: span.text,
          x: span.x,
          y: span.y,
          font_size: span.font_size
        }
      end)
    end)
  end

  defp search_page_spans(page_num, spans, query, false) do
    down_query = String.downcase(query)

    Enum.flat_map(spans, fn span ->
      down_text = String.downcase(span.text)

      :binary.matches(down_text, down_query)
      |> Enum.map(fn {start, len} ->
        %{
          page: page_num,
          match: extract_original_slice(span.text, down_text, start, len),
          context: span.text,
          x: span.x,
          y: span.y,
          font_size: span.font_size
        }
      end)
    end)
  end

  defp extract_original_slice(original, downcased, start, len) do
    if byte_size(original) == byte_size(downcased) do
      binary_part(original, start, len)
    else
      binary_part(downcased, start, len)
    end
  end

  # --- Shared Resolution Helpers ---

  defp catalog(document) do
    case Graph.resolve!(document, document.root_reference) do
      cat when is_map(cat) -> cat
      _ -> %{}
    end
  end

  defp resolve_dict(_document, nil), do: nil

  defp resolve_dict(document, ref_or_dict) do
    case Graph.resolve!(document, ref_or_dict) do
      dict when is_map(dict) and not is_struct(dict) -> dict
      _ -> nil
    end
  end

  defp name_string({:name, str}) when is_binary(str), do: str
  defp name_string(_), do: nil

  defp decode_text(nil), do: nil

  defp decode_text(value) when is_binary(value) or elem(value, 0) == :hex_string do
    StringEncoding.decode(value)
  end

  defp decode_text(_), do: nil

  defp select_pages(pages, :all), do: Enum.with_index(pages, 1)
  defp select_pages(pages, %Range{} = range), do: select_pages(pages, Enum.to_list(range))

  defp select_pages(pages, selection) when is_list(selection) do
    count = length(pages)

    Enum.map(selection, fn index ->
      unless is_integer(index) and index > 0 and index <= count do
        raise ArgumentError, "page index out of range: #{inspect(index)}"
      end

      {Enum.at(pages, index - 1), index}
    end)
  end

  defp select_pages(_pages, selection) do
    raise ArgumentError, "invalid page selection: #{inspect(selection)}"
  end

  # --- New Extraction Implementations ---

  defp unwrap!({:ok, value}, _label), do: value

  defp unwrap!({:error, reason}, label) do
    raise ArgumentError, "#{label}: #{inspect(reason)}"
  end

  defp do_extract_fonts(document, selected_pages) do
    {fonts_acc, _cache} =
      Enum.reduce(selected_pages, {%{}, %{}}, fn {page, page_num}, {f_acc, cache} ->
        resources = resolve_dict(document, page.dictionary["Resources"])
        accumulate_page_fonts(document, resources, page_num, f_acc, cache)
      end)

    fonts_acc
    |> finalize_fonts()
    |> Enum.map(fn font ->
      %{
        name: font.name,
        base_font: font.base_font,
        subtype: font.subtype,
        embedded?: font.embedded,
        subset?: font.subset,
        encoding: font.encoding,
        pages: font.pages
      }
    end)
  end

  defp do_extract_page_labels(_document, 0), do: []

  defp do_extract_page_labels(document, page_count) do
    cat = catalog(document)

    case cat["PageLabels"] do
      nil ->
        Enum.map(1..page_count, &Integer.to_string/1)

      tree_ref ->
        {entries, _seen} = read_number_tree(document, tree_ref, MapSet.new(), 0)
        sorted = Enum.sort_by(entries, &elem(&1, 0))
        resolve_page_labels(document, sorted, page_count)
    end
  end

  defp read_number_tree(_document, nil, seen, _depth), do: {[], seen}

  defp read_number_tree(_document, _ref, _seen, depth) when depth > 100 do
    Syntax.fail(:number_tree_too_deep)
  end

  defp read_number_tree(document, ref, seen, depth) do
    if MapSet.member?(seen, ref), do: Syntax.fail(:cyclic_number_tree)
    seen = MapSet.put(seen, ref)

    case resolve_dict(document, ref) do
      nil ->
        {[], seen}

      node ->
        nums = parse_nums_array(document, node["Nums"])
        kids = Graph.resolve!(document, node["Kids"]) || []
        collect_number_tree_kids(document, kids, nums, seen, depth)
    end
  end

  defp collect_number_tree_kids(document, kids, nums, seen, depth) when is_list(kids) do
    Enum.reduce(kids, {nums, seen}, fn kid, {acc, acc_seen} ->
      {child_nums, next_seen} = read_number_tree(document, kid, acc_seen, depth + 1)
      {acc ++ child_nums, next_seen}
    end)
  end

  defp collect_number_tree_kids(_document, _kids, nums, seen, _depth), do: {nums, seen}

  defp parse_nums_array(_document, nil), do: []

  defp parse_nums_array(document, nums_ref) do
    case Graph.resolve!(document, nums_ref) do
      list when is_list(list) ->
        list
        |> Enum.chunk_every(2)
        |> Enum.flat_map(&parse_num_pair(document, &1))

      _ ->
        []
    end
  end

  defp parse_num_pair(document, [idx, dict_ref]) when is_integer(idx) and idx >= 0 do
    case resolve_dict(document, dict_ref) do
      dict when is_map(dict) -> [{idx, dict}]
      _ -> []
    end
  end

  defp parse_num_pair(_document, _other), do: []

  defp resolve_page_labels(document, sorted_ranges, page_count) do
    Enum.map(0..(page_count - 1), fn page_idx ->
      case active_label_range(sorted_ranges, page_idx, nil) do
        nil ->
          Integer.to_string(page_idx + 1)

        {start_idx, dict} ->
          format_page_label(document, dict, page_idx - start_idx)
      end
    end)
  end

  defp active_label_range([], _page_idx, current), do: current

  defp active_label_range([{idx, _dict} = entry | rest], page_idx, _current)
       when idx <= page_idx do
    active_label_range(rest, page_idx, entry)
  end

  defp active_label_range(_rest, _page_idx, current), do: current

  defp format_page_label(document, dict, offset) do
    prefix = decode_text(Graph.resolve!(document, dict["P"])) || ""

    start =
      case Graph.resolve!(document, dict["St"]) do
        n when is_integer(n) and n >= 1 -> n
        _ -> 1
      end

    number = start + offset
    suffix = format_label_number(dict["S"], number)
    prefix <> suffix
  end

  defp format_label_number({:name, "D"}, n), do: Integer.to_string(n)
  defp format_label_number({:name, "R"}, n), do: to_roman(n)
  defp format_label_number({:name, "r"}, n), do: String.downcase(to_roman(n))
  defp format_label_number({:name, "A"}, n), do: to_alpha_label(n, ?A)
  defp format_label_number({:name, "a"}, n), do: to_alpha_label(n, ?a)
  defp format_label_number(_none, _n), do: ""

  defp to_roman(n) when is_integer(n) and n > 0 do
    do_to_roman(n, @roman_numerals, [])
  end

  defp to_roman(n), do: Integer.to_string(n)

  defp do_to_roman(0, _table, acc), do: acc |> Enum.reverse() |> IO.iodata_to_binary()

  defp do_to_roman(n, [{val, sym} | _rest] = table, acc) when n >= val do
    do_to_roman(n - val, table, [sym | acc])
  end

  defp do_to_roman(n, [_ | rest], acc), do: do_to_roman(n, rest, acc)

  defp to_alpha_label(n, base) when is_integer(n) and n > 0 do
    letter = base + rem(n - 1, 26)
    repeat = div(n - 1, 26) + 1
    String.duplicate(<<letter>>, repeat)
  end

  defp to_alpha_label(n, _base), do: Integer.to_string(n)

  defp do_extract_metadata(document, page_count) do
    %{
      info: extract_info_metadata(document),
      xmp: extract_xmp_metadata(document),
      page_count: page_count,
      pdf_version: document.pdf_version
    }
  end

  defp extract_info_metadata(document) do
    case resolve_dict(document, document.info_reference) do
      nil -> %{}
      info -> collect_info_entries(document, info)
    end
  end

  defp collect_info_entries(document, info) do
    Enum.reduce(@info_key_map, %{}, fn {pdf_key, atom_key}, acc ->
      case decode_info_value(Graph.resolve!(document, info[pdf_key])) do
        nil -> acc
        val -> Map.put(acc, atom_key, val)
      end
    end)
  end

  defp decode_info_value({:name, name}) when is_binary(name), do: name
  defp decode_info_value(other), do: decode_text(other)

  defp extract_xmp_metadata(document) do
    cat = catalog(document)

    case Graph.resolve!(document, cat["Metadata"]) do
      %Stream{} = stream ->
        xml = decode_xmp_stream(stream)
        parse_xmp_fields(xml)

      _ ->
        %{}
    end
  end

  defp decode_xmp_stream(%Stream{} = stream) do
    case Filters.decode(stream) do
      {:ok, bytes} -> bytes
      {:error, _} -> IO.iodata_to_binary(stream.data)
    end
  end

  defp parse_xmp_fields(xml) when is_binary(xml) do
    %{}
    |> maybe_put_xmp(:title, extract_xmp_bag_or_text(xml, "dc:title"))
    |> maybe_put_xmp(:creator, extract_xmp_list_or_text(xml, "dc:creator"))
    |> maybe_put_xmp(:description, extract_xmp_bag_or_text(xml, "dc:description"))
    |> maybe_put_xmp(:subject, extract_xmp_list_or_text(xml, "dc:subject"))
    |> maybe_put_xmp(:producer, extract_xmp_tag_or_attr(xml, "pdf:Producer"))
    |> maybe_put_xmp(:keywords, extract_xmp_tag_or_attr(xml, "pdf:Keywords"))
    |> maybe_put_xmp(:creator_tool, extract_xmp_tag_or_attr(xml, "xmp:CreatorTool"))
    |> maybe_put_xmp(:create_date, extract_xmp_tag_or_attr(xml, "xmp:CreateDate"))
    |> maybe_put_xmp(:modify_date, extract_xmp_tag_or_attr(xml, "xmp:ModifyDate"))
    |> maybe_put_xmp(:pdfa_part, extract_xmp_tag_or_attr(xml, "pdfaid:part"))
    |> maybe_put_xmp(:pdfa_conformance, extract_xmp_tag_or_attr(xml, "pdfaid:conformance"))
    |> maybe_put_xmp(:pdfua_part, extract_xmp_tag_or_attr(xml, "pdfuaid:part"))
  end

  defp maybe_put_xmp(map, _key, nil), do: map
  defp maybe_put_xmp(map, _key, ""), do: map
  defp maybe_put_xmp(map, _key, []), do: map
  defp maybe_put_xmp(map, key, value), do: Map.put(map, key, value)

  defp extract_xmp_tag_or_attr(xml, tag) do
    escaped = Regex.escape(tag)

    case Regex.run(~r/<#{escaped}[^>]*>([^<]+)<\/#{escaped}>/s, xml) do
      [_, inner] ->
        unescape_xml(String.trim(inner))

      nil ->
        case Regex.run(~r/#{escaped}\s*=\s*["']([^"']+)["']/, xml) do
          [_, val] -> unescape_xml(String.trim(val))
          nil -> nil
        end
    end
  end

  defp extract_xmp_bag_or_text(xml, tag) do
    escaped = Regex.escape(tag)

    case Regex.run(~r/<#{escaped}[^>]*>(.*?)<\/#{escaped}>/s, xml) do
      [_, inner] ->
        case Regex.run(~r/<rdf:li[^>]*>(.*?)<\/rdf:li>/s, inner) do
          [_, item] -> unescape_xml(String.trim(item))
          nil -> unescape_xml(String.trim(strip_xml_tags(inner)))
        end

      nil ->
        nil
    end
  end

  defp extract_xmp_list_or_text(xml, tag) do
    escaped = Regex.escape(tag)

    case Regex.run(~r/<#{escaped}[^>]*>(.*?)<\/#{escaped}>/s, xml) do
      [_, inner] -> parse_xmp_list_inner(inner)
      nil -> nil
    end
  end

  defp parse_xmp_list_inner(inner) do
    items =
      ~r/<rdf:li[^>]*>(.*?)<\/rdf:li>/s
      |> Regex.scan(inner)
      |> Enum.map(fn [_, item] -> unescape_xml(String.trim(item)) end)
      |> Enum.reject(&(&1 == ""))

    case items do
      [] ->
        text = unescape_xml(String.trim(strip_xml_tags(inner)))
        if text == "", do: nil, else: text

      [single] ->
        single

      many ->
        many
    end
  end

  defp strip_xml_tags(str), do: Regex.replace(~r/<[^>]+>/, str, "")

  defp unescape_xml(str) do
    str
    |> String.replace("&lt;", "<")
    |> String.replace("&gt;", ">")
    |> String.replace("&quot;", "\"")
    |> String.replace("&apos;", "'")
    |> String.replace("&amp;", "&")
  end

  defp do_extract_structured(document, options) do
    doc_pages = Graph.pages!(document)
    page_count = length(doc_pages)
    selection = Keyword.get(options, :pages, :all)
    selected = select_pages(doc_pages, selection)

    metadata = do_extract_metadata(document, page_count)
    page_labels = do_extract_page_labels(document, page_count)
    fonts = do_extract_fonts(document, selected)
    links = Enum.flat_map(selected, fn {p, num} -> extract_page_links(document, p, num) end)
    images = Enum.flat_map(selected, fn {p, num} -> extract_page_images(document, p, num) end)
    tables = TextExtractor.extract_tables(document, pages: selection)
    extracted_pages = TextExtractor.extract(document, pages: selection, format: :pages)
    text_by_page = Map.new(extracted_pages, fn p -> {p.page, p.text} end)
    full_text = Enum.map_join(extracted_pages, "\n\n", & &1.text)

    pages =
      Enum.map(selected, fn {page, page_num} ->
        page_info = analyze_page(document, page, page_num)

        page_info
        |> Map.put(:label, Enum.at(page_labels, page_num - 1))
        |> Map.put(:text, Map.get(text_by_page, page_num, ""))
      end)

    %{
      page_count: page_count,
      metadata: metadata,
      page_labels: page_labels,
      fonts: fonts,
      links: links,
      images: images,
      tables: tables,
      text: full_text,
      pages: pages
    }
  end
end
