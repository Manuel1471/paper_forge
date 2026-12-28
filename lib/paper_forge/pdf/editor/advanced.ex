defmodule PaperForge.PDF.Editor.Advanced do
  @moduledoc false

  alias PaperForge.{
    Document,
    FontRegistry,
    ImageRegistry,
    Object,
    Reference,
    Stream,
    StringEncoding,
    Writer
  }

  alias PaperForge.PDF.{Graph, Inspection, Parser, Syntax, Transformation}

  @type source :: Document.t() | binary() | Path.t()
  @type page_label_style ::
          :decimal | :roman_upper | :roman_lower | :alpha_upper | :alpha_lower | :none

  @repair_options [:parse_options, :password, :timeout, :max_file_size, :max_objects]
  @add_attachment_options [:mime_type, :description, :relationship, :parse_options]
  @remove_attachments_options [:names, :parse_options]
  @page_label_options [:parse_options]
  @page_label_entry_keys [:style, :prefix, :start]
  @viewer_pref_options [:parse_options]

  @relationship_map %{
    data: {:name, "Data"},
    source: {:name, "Source"},
    alternative: {:name, "Alternative"},
    supplement: {:name, "Supplement"},
    unspecified: {:name, "Unspecified"}
  }

  @label_style_map %{
    decimal: {:name, "D"},
    roman_upper: {:name, "R"},
    roman_lower: {:name, "r"},
    alpha_upper: {:name, "A"},
    alpha_lower: {:name, "a"},
    none: nil
  }

  @viewer_bool_keys %{
    display_doc_title: "DisplayDocTitle",
    fit_window: "FitWindow",
    center_window: "CenterWindow",
    hide_toolbar: "HideToolbar",
    hide_menubar: "HideMenubar",
    hide_window_ui: "HideWindowUI"
  }

  @non_full_screen_modes %{
    use_none: {:name, "UseNone"},
    use_outlines: {:name, "UseOutlines"},
    use_thumbs: {:name, "UseThumbs"},
    use_oc: {:name, "UseOC"}
  }

  @direction_modes %{
    l2r: {:name, "L2R"},
    r2l: {:name, "R2L"}
  }

  @page_layout_modes %{
    single_page: {:name, "SinglePage"},
    one_column: {:name, "OneColumn"},
    two_column_left: {:name, "TwoColumnLeft"},
    two_column_right: {:name, "TwoColumnRight"},
    two_page_left: {:name, "TwoPageLeft"},
    two_page_right: {:name, "TwoPageRight"}
  }

  @page_mode_values %{
    use_none: {:name, "UseNone"},
    use_outlines: {:name, "UseOutlines"},
    use_thumbs: {:name, "UseThumbs"},
    full_screen: {:name, "FullScreen"},
    use_oc: {:name, "UseOC"},
    use_attachments: {:name, "UseAttachments"}
  }

  # ---------------------------------------------------------------------------
  # 1. PDF Repair
  # ---------------------------------------------------------------------------

  @doc """
  Repairs a damaged or valid PDF by parsing with `repair: true` (falling back to
  pure-Elixir object recovery if the xref table or trailer is corrupted) and
  writing a fresh spec-compliant PDF with a rebuilt xref table and deterministic `/ID`.
  """
  @spec repair(source(), keyword()) :: {:ok, binary()} | {:error, term()}
  def repair(source, options \\ []) when is_list(options) do
    with :ok <- validate_options(options, @repair_options),
         {:ok, doc} <- load_or_recover(source, options) do
      rebuilt = safe_normalize(doc)
      {:ok, Writer.to_binary(rebuilt)}
    end
  rescue
    e in ArgumentError -> {:error, e.message}
  catch
    {:pdf_error, reason} -> {:error, reason}
  end

  @doc "Same as `repair/2`, raising `ArgumentError` on failure."
  @spec repair!(source(), keyword()) :: binary()
  def repair!(source, options \\ []) when is_list(options) do
    unwrap!(repair(source, options), "PDF repair failed")
  end

  defp load_or_recover(%Document{} = doc, _options), do: {:ok, Document.finalize_fonts(doc)}

  defp load_or_recover(source, options) when is_binary(source) do
    with {:ok, bytes} <- read_source_bytes(source) do
      parse_opts = build_repair_parse_opts(options)

      case Parser.parse(bytes, parse_opts) do
        {:ok, doc} -> {:ok, Document.finalize_fonts(doc)}
        {:error, _reason} -> recover_damaged_pdf(bytes)
      end
    end
  end

  defp load_or_recover(_source, _options), do: {:error, :invalid_source}

  defp read_source_bytes(source) do
    if pdf_like_binary?(source) do
      {:ok, source}
    else
      case File.read(source) do
        {:ok, bytes} -> {:ok, bytes}
        {:error, reason} -> {:error, {:file_read_error, source, reason}}
      end
    end
  end

  defp pdf_like_binary?(bin) when byte_size(bin) >= 5 do
    prefix = binary_part(bin, 0, min(byte_size(bin), 1024))
    :binary.match(prefix, "%PDF-") != :nomatch or :binary.match(bin, " obj") != :nomatch
  end

  defp pdf_like_binary?(_), do: false

  defp build_repair_parse_opts(options) do
    base = Keyword.get(options, :parse_options, [])
    direct = Keyword.take(options, [:password, :timeout, :max_file_size, :max_objects])
    base |> Keyword.merge(direct) |> Keyword.put(:repair, true)
  end

  defp recover_damaged_pdf(bytes) do
    objects = scan_indirect_objects(bytes)

    if map_size(objects) == 0 do
      {:error, :unrecoverable_pdf}
    else
      build_recovered_document(bytes, objects)
    end
  end

  defp scan_indirect_objects(bytes) do
    ~r/(?:^|[\r\n\s])(\d+)\s+(\d+)\s+obj(?=[\s\r\n\/<\[\(])/
    |> Regex.scan(bytes, return: :index)
    |> Enum.reduce(%{}, fn [{match_start, match_len}, {id_pos, id_len}, {gen_pos, gen_len}],
                           acc ->
      id = bytes |> binary_part(id_pos, id_len) |> String.to_integer()
      gen = bytes |> binary_part(gen_pos, gen_len) |> String.to_integer()
      body_start = match_start + match_len
      rest = binary_part(bytes, body_start, byte_size(bytes) - body_start)

      case parse_recovered_object(rest) do
        {:ok, value} -> Map.put(acc, id, %Object{id: id, generation: gen, value: value})
        :error -> acc
      end
    end)
  end

  defp parse_recovered_object(rest) do
    {value, after_val} = Syntax.value(rest, 100)

    case Syntax.skip(after_val) do
      <<"stream", stream_rest::binary>> when is_map(value) and not is_struct(value) ->
        case extract_recovered_stream(stream_rest, value) do
          {:ok, data} ->
            dict = Map.put(value, "Length", byte_size(data))
            {:ok, %Stream{dictionary: dict, data: data, filters: []}}

          :error ->
            :error
        end

      _ ->
        {:ok, value}
    end
  catch
    {:pdf_error, _} -> :error
  end

  defp extract_recovered_stream(<<"\r\n", rest::binary>>, dict),
    do: slice_stream_data(rest, dict)

  defp extract_recovered_stream(<<"\n", rest::binary>>, dict),
    do: slice_stream_data(rest, dict)

  defp extract_recovered_stream(<<"\r", rest::binary>>, dict),
    do: slice_stream_data(rest, dict)

  defp extract_recovered_stream(_other, _dict), do: :error

  defp slice_stream_data(rest, dict) do
    case dict["Length"] do
      len when is_integer(len) and len >= 0 and len <= byte_size(rest) ->
        candidate = binary_part(rest, 0, len)
        after_len = binary_part(rest, len, byte_size(rest) - len)

        if valid_endstream?(after_len) do
          {:ok, candidate}
        else
          slice_until_endstream(rest)
        end

      _ ->
        slice_until_endstream(rest)
    end
  end

  defp valid_endstream?(bin) do
    case Syntax.skip(bin) do
      <<"endstream", _::binary>> -> true
      _ -> false
    end
  end

  defp slice_until_endstream(rest) do
    case :binary.match(rest, "endstream") do
      {pos, _} ->
        raw = binary_part(rest, 0, pos)
        {:ok, trim_trailing_eol(raw)}

      :nomatch ->
        :error
    end
  end

  defp trim_trailing_eol(bin) do
    cond do
      String.ends_with?(bin, "\r\n") -> binary_part(bin, 0, byte_size(bin) - 2)
      String.ends_with?(bin, "\n") -> binary_part(bin, 0, byte_size(bin) - 1)
      String.ends_with?(bin, "\r") -> binary_part(bin, 0, byte_size(bin) - 1)
      true -> bin
    end
  end

  defp build_recovered_document(bytes, objects) do
    version = detect_pdf_version(bytes)
    max_id = objects |> Map.keys() |> Enum.max()
    root_ref = find_catalog_ref(objects)
    {objects, max_id, pages_ref} = resolve_or_rebuild_pages(objects, max_id, root_ref)

    case pages_ref do
      %Reference{} ->
        {objects, max_id, root_ref} = ensure_catalog_ref(objects, max_id, root_ref, pages_ref)
        info_ref = find_info_ref(objects)

        doc = %Document{
          objects: objects,
          next_object_id: max_id + 1,
          root_reference: root_ref,
          pages_reference: pages_ref,
          info_reference: info_ref,
          pdf_version: version,
          font_registry: FontRegistry.new(),
          image_registry: ImageRegistry.new(),
          source_info: %{repaired: true, file_size: byte_size(bytes)}
        }

        {:ok, doc}

      _ ->
        {:error, :unrecoverable_pdf}
    end
  end

  defp detect_pdf_version(bytes) do
    prefix = binary_part(bytes, 0, min(byte_size(bytes), 1024))

    case Regex.run(~r/%PDF-(1\.[0-7]|2\.0)/, prefix) do
      [_, version] -> version
      _ -> "1.7"
    end
  end

  defp find_catalog_ref(objects) do
    objects
    |> Enum.sort_by(&elem(&1, 0))
    |> Enum.find_value(fn {id, %Object{generation: gen, value: val}} ->
      if is_map(val) and not is_struct(val) and val["Type"] == {:name, "Catalog"} do
        Reference.new(id, gen)
      end
    end)
  end

  defp resolve_or_rebuild_pages(objects, max_id, %Reference{object_id: cat_id}) do
    case objects[cat_id] do
      %Object{value: %{"Pages" => %Reference{object_id: pid} = pref}} ->
        case objects[pid] do
          %Object{value: %{"Type" => {:name, "Pages"}}} ->
            {objects, max_id, pref}

          _ ->
            find_or_synthesize_pages(objects, max_id)
        end

      _ ->
        find_or_synthesize_pages(objects, max_id)
    end
  end

  defp resolve_or_rebuild_pages(objects, max_id, nil) do
    find_or_synthesize_pages(objects, max_id)
  end

  defp find_or_synthesize_pages(objects, max_id) do
    existing =
      objects
      |> Enum.sort_by(&elem(&1, 0))
      |> Enum.find_value(fn {id, %Object{generation: gen, value: val}} ->
        if is_map(val) and not is_struct(val) and val["Type"] == {:name, "Pages"} do
          Reference.new(id, gen)
        end
      end)

    case existing do
      %Reference{} = ref ->
        {objects, max_id, ref}

      nil ->
        synthesize_pages_node(objects, max_id)
    end
  end

  defp synthesize_pages_node(objects, max_id) do
    page_refs =
      objects
      |> Enum.sort_by(&elem(&1, 0))
      |> Enum.flat_map(fn {id, %Object{generation: gen, value: val}} ->
        if is_map(val) and not is_struct(val) and val["Type"] == {:name, "Page"} do
          [Reference.new(id, gen)]
        else
          []
        end
      end)

    if page_refs == [] do
      {objects, max_id, nil}
    else
      pages_id = max_id + 1
      pages_ref = Reference.new(pages_id, 0)

      pages_dict = %{
        "Type" => {:name, "Pages"},
        "Kids" => page_refs,
        "Count" => length(page_refs)
      }

      updated_objects =
        attach_parent_to_pages(
          Map.put(objects, pages_id, Object.new(pages_id, pages_dict)),
          page_refs,
          pages_ref
        )

      {updated_objects, pages_id, pages_ref}
    end
  end

  defp attach_parent_to_pages(objects, page_refs, pages_ref) do
    Enum.reduce(page_refs, objects, fn %Reference{object_id: pid}, acc ->
      Map.update!(acc, pid, fn %Object{value: v} = o ->
        %{o | value: Map.put(v, "Parent", pages_ref)}
      end)
    end)
  end

  defp ensure_catalog_ref(objects, max_id, %Reference{object_id: cat_id} = root_ref, pages_ref) do
    updated =
      Map.update!(objects, cat_id, fn %Object{value: v} = obj ->
        %{obj | value: Map.put(v, "Pages", pages_ref)}
      end)

    {updated, max_id, root_ref}
  end

  defp ensure_catalog_ref(objects, max_id, nil, pages_ref) do
    cat_id = max_id + 1
    cat_ref = Reference.new(cat_id, 0)
    cat_dict = %{"Type" => {:name, "Catalog"}, "Pages" => pages_ref}
    {Map.put(objects, cat_id, Object.new(cat_id, cat_dict)), cat_id, cat_ref}
  end

  defp find_info_ref(objects) do
    info_keys = ["Title", "Author", "Subject", "Creator", "Producer", "CreationDate", "ModDate"]

    objects
    |> Enum.sort_by(&elem(&1, 0))
    |> Enum.find_value(fn {id, %Object{generation: gen, value: val}} ->
      if is_map(val) and not is_struct(val) and not Map.has_key?(val, "Type") and
           Enum.any?(info_keys, &Map.has_key?(val, &1)) do
        Reference.new(id, gen)
      end
    end)
  end

  defp safe_normalize(doc) do
    Transformation.normalize(doc)
  rescue
    _ -> doc
  catch
    {:pdf_error, _} -> doc
  end

  # ---------------------------------------------------------------------------
  # 2. Attachments
  # ---------------------------------------------------------------------------

  @doc """
  Embeds a file into an existing PDF's `/Catalog /Names /EmbeddedFiles` name tree,
  preserving existing attachments.

  ## Options

    * `:mime_type` - MIME type string (default `"application/octet-stream"`).
    * `:description` - optional description string (default `filename`).
    * `:relationship` - optional PDF/A-3 AF relationship (`:data`, `:source`,
      `:alternative`, `:supplement`, `:unspecified`).
    * `:parse_options` - options forwarded to `PaperForge.PDF.Parser.parse/2`.
  """
  @spec add_attachment(source(), binary(), binary(), keyword()) ::
          {:ok, binary()} | {:error, term()}
  def add_attachment(source, filename, data, options \\ [])
      when is_binary(filename) and is_binary(data) and is_list(options) do
    with :ok <- validate_options(options, @add_attachment_options),
         :ok <- validate_non_empty_string(filename, :invalid_filename),
         {:ok, cfg} <- parse_attachment_options(filename, options),
         {:ok, doc} <- load_source(source, Keyword.get(options, :parse_options, [])) do
      updated = embed_attachment(doc, filename, data, cfg)
      {:ok, Writer.to_binary(modified(updated))}
    end
  end

  @doc "Same as `add_attachment/4`, raising `ArgumentError` on failure."
  @spec add_attachment!(source(), binary(), binary(), keyword()) :: binary()
  def add_attachment!(source, filename, data, options \\ [])
      when is_binary(filename) and is_binary(data) and is_list(options) do
    unwrap!(add_attachment(source, filename, data, options), "add_attachment failed")
  end

  defp parse_attachment_options(filename, options) do
    mime_type = Keyword.get(options, :mime_type, "application/octet-stream")
    description = Keyword.get(options, :description, filename)
    relationship = Keyword.get(options, :relationship)

    with :ok <- validate_non_empty_string(mime_type, :invalid_mime_type),
         :ok <- validate_optional_string(description, :invalid_description),
         {:ok, rel_name} <- resolve_relationship(relationship) do
      {:ok, %{mime_type: mime_type, description: description, relationship: rel_name}}
    end
  end

  defp resolve_relationship(nil), do: {:ok, nil}

  defp resolve_relationship(rel) when is_atom(rel) do
    case Map.fetch(@relationship_map, rel) do
      {:ok, pdf_name} -> {:ok, pdf_name}
      :error -> {:error, {:invalid_relationship, rel}}
    end
  end

  defp resolve_relationship(other), do: {:error, {:invalid_relationship, other}}

  defp embed_attachment(doc, filename, data, cfg) do
    filters = if doc.compress, do: [:flate], else: []

    stream =
      Stream.new(data,
        dictionary: %{
          "Type" => {:name, "EmbeddedFile"},
          "Subtype" => {:name, cfg.mime_type},
          "Params" => %{"Size" => byte_size(data)}
        },
        filters: filters
      )

    {doc, stream_ref} = Document.add_object(doc, stream)

    file_spec =
      %{
        "Type" => {:name, "Filespec"},
        "F" => StringEncoding.auto(filename),
        "UF" => StringEncoding.utf16be_hex(filename),
        "EF" => %{"F" => stream_ref, "UF" => stream_ref}
      }
      |> maybe_put_encoded("Desc", cfg.description)
      |> maybe_put("AFRelationship", cfg.relationship)

    {doc, file_ref} = Document.add_object(doc, file_spec)

    existing =
      doc
      |> safe_attachments()
      |> Enum.reject(&(&1.name == filename))
      |> Enum.map(fn att -> [StringEncoding.auto(att.name), att.reference] end)

    sorted_pairs =
      (existing ++ [[StringEncoding.auto(filename), file_ref]])
      |> Enum.sort_by(&embedded_file_sort_key/1)
      |> List.flatten()

    Document.update_object(doc, doc.root_reference, fn catalog ->
      names = Graph.resolve!(doc, catalog["Names"]) || %{}

      catalog
      |> Map.put("Names", Map.put(names, "EmbeddedFiles", %{"Names" => sorted_pairs}))
      |> maybe_append_af(doc, file_ref, cfg.relationship)
    end)
  end

  defp safe_attachments(doc) do
    Inspection.attachments(doc)
  catch
    {:pdf_error, _} -> []
  end

  defp maybe_append_af(catalog, _doc, _file_ref, nil), do: catalog

  defp maybe_append_af(catalog, doc, file_ref, _relationship) do
    existing = Graph.resolve!(doc, catalog["AF"]) || []
    Map.put(catalog, "AF", existing ++ [file_ref])
  end

  defp embedded_file_sort_key([{:hex_string, bytes}, _]), do: bytes
  defp embedded_file_sort_key([bytes, _]), do: bytes

  @doc """
  Removes embedded file attachments from a PDF.

  ## Options

    * `:names` - optional list of attachment name binaries to remove. When omitted
      or `nil`, all attachments are removed.
    * `:parse_options` - options forwarded to `PaperForge.PDF.Parser.parse/2`.
  """
  @spec remove_attachments(source(), keyword()) :: {:ok, binary()} | {:error, term()}
  def remove_attachments(source, options \\ []) when is_list(options) do
    with :ok <- validate_options(options, @remove_attachments_options),
         {:ok, target_names} <- validate_attachment_names(Keyword.get(options, :names)),
         {:ok, doc} <- load_source(source, Keyword.get(options, :parse_options, [])) do
      updated =
        doc
        |> do_remove_attachments(target_names)
        |> Transformation.normalize()

      {:ok, Writer.to_binary(modified(updated))}
    end
  end

  @doc "Same as `remove_attachments/2`, raising `ArgumentError` on failure."
  @spec remove_attachments!(source(), keyword()) :: binary()
  def remove_attachments!(source, options \\ []) when is_list(options) do
    unwrap!(remove_attachments(source, options), "remove_attachments failed")
  end

  defp validate_attachment_names(nil), do: {:ok, :all}

  defp validate_attachment_names(names) when is_list(names) do
    if Enum.all?(names, &is_binary/1) do
      {:ok, MapSet.new(names)}
    else
      {:error, :invalid_attachment_names}
    end
  end

  defp validate_attachment_names(_), do: {:error, :invalid_attachment_names}

  defp do_remove_attachments(doc, :all) do
    doc
    |> Document.update_object(doc.root_reference, fn catalog ->
      catalog
      |> drop_embedded_files_from_names(doc)
      |> Map.delete("AF")
    end)
    |> remove_page_af_arrays()
  end

  defp do_remove_attachments(doc, names_set) do
    existing = safe_attachments(doc)
    {removed, kept} = Enum.split_with(existing, &MapSet.member?(names_set, &1.name))
    removed_refs = MapSet.new(removed, & &1.reference)

    Document.update_object(doc, doc.root_reference, fn catalog ->
      catalog =
        if kept == [] do
          drop_embedded_files_from_names(catalog, doc)
        else
          sorted_pairs =
            kept
            |> Enum.map(fn att -> [StringEncoding.auto(att.name), att.reference] end)
            |> Enum.sort_by(&embedded_file_sort_key/1)
            |> List.flatten()

          names = Graph.resolve!(doc, catalog["Names"]) || %{}
          Map.put(catalog, "Names", Map.put(names, "EmbeddedFiles", %{"Names" => sorted_pairs}))
        end

      filter_catalog_af(catalog, doc, removed_refs)
    end)
  end

  defp drop_embedded_files_from_names(catalog, doc) do
    case Graph.resolve!(doc, catalog["Names"]) do
      names when is_map(names) ->
        cleaned = Map.delete(names, "EmbeddedFiles")

        if map_size(cleaned) == 0,
          do: Map.delete(catalog, "Names"),
          else: Map.put(catalog, "Names", cleaned)

      _ ->
        catalog
    end
  end

  defp filter_catalog_af(catalog, doc, removed_refs) do
    case Graph.resolve!(doc, catalog["AF"]) do
      list when is_list(list) ->
        kept = Enum.reject(list, &MapSet.member?(removed_refs, &1))
        if kept == [], do: Map.delete(catalog, "AF"), else: Map.put(catalog, "AF", kept)

      _ ->
        catalog
    end
  end

  defp remove_page_af_arrays(doc) do
    Enum.reduce(Graph.pages!(doc), doc, fn page, acc ->
      if Map.has_key?(page.dictionary, "AF") do
        Document.update_object(acc, page.reference, &Map.delete(&1, "AF"))
      else
        acc
      end
    end)
  end

  # ---------------------------------------------------------------------------
  # 3. Page Labels
  # ---------------------------------------------------------------------------

  @doc """
  Writes the PDF `/Catalog /PageLabels` number tree.

  `specs` is a list of `{page_number, label_opts}` tuples where `page_number` is
  a 1-based page index and `label_opts` is a keyword list or map supporting:

    * `:style` - `:decimal` (`/D`), `:roman_upper` (`/R`), `:roman_lower` (`/r`),
      `:alpha_upper` (`/A`), `:alpha_lower` (`/a`), or `:none`.
    * `:prefix` - optional prefix binary (e.g. `"A-"`).
    * `:start` - optional starting integer >= 1 (default `1`).

  ## Example

      Editor.set_page_labels(pdf, [
        {1, style: :roman_lower},
        {4, style: :decimal, prefix: "A-", start: 1}
      ])
  """
  @spec set_page_labels(source(), [{pos_integer(), keyword() | map()}], keyword()) ::
          {:ok, binary()} | {:error, term()}
  def set_page_labels(source, specs, options \\ []) when is_list(specs) and is_list(options) do
    with :ok <- validate_options(options, @page_label_options),
         {:ok, doc} <- load_source(source, Keyword.get(options, :parse_options, [])),
         {:ok, pages} <- Graph.pages(doc),
         {:ok, normalized} <- validate_page_label_specs(specs, length(pages)) do
      updated = apply_page_labels(doc, normalized)
      {:ok, Writer.to_binary(modified(updated))}
    end
  end

  @doc "Same as `set_page_labels/3`, raising `ArgumentError` on failure."
  @spec set_page_labels!(source(), [{pos_integer(), keyword() | map()}], keyword()) :: binary()
  def set_page_labels!(source, specs, options \\ []) when is_list(specs) and is_list(options) do
    unwrap!(set_page_labels(source, specs, options), "set_page_labels failed")
  end

  defp validate_page_label_specs(specs, page_count) do
    specs
    |> Enum.reduce_while({:ok, [], MapSet.new()}, fn entry, {:ok, acc, seen} ->
      case validate_single_label_spec(entry, page_count, seen) do
        {:ok, normalized, next_seen} -> {:cont, {:ok, [normalized | acc], next_seen}}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
    |> case do
      {:ok, list, _seen} -> {:ok, Enum.sort_by(list, &elem(&1, 0))}
      error -> error
    end
  end

  defp validate_single_label_spec({page_num, opts}, page_count, seen)
       when is_integer(page_num) and page_num >= 1 and page_num <= page_count do
    if MapSet.member?(seen, page_num) do
      {:error, {:duplicate_page_label_index, page_num}}
    else
      with {:ok, kw} <- normalize_label_opts(opts),
           :ok <- validate_options(kw, @page_label_entry_keys),
           {:ok, dict} <- build_label_dict(kw) do
        {:ok, {page_num - 1, dict}, MapSet.put(seen, page_num)}
      end
    end
  end

  defp validate_single_label_spec({page_num, _opts}, page_count, _seen)
       when is_integer(page_num) do
    {:error, {:page_out_of_range, page_num, page_count}}
  end

  defp validate_single_label_spec(other, _page_count, _seen) do
    {:error, {:invalid_page_label_spec, other}}
  end

  defp normalize_label_opts(opts) when is_list(opts) do
    if Keyword.keyword?(opts), do: {:ok, opts}, else: {:error, {:invalid_page_label_opts, opts}}
  end

  defp normalize_label_opts(opts) when is_map(opts) do
    Enum.reduce_while(opts, {:ok, []}, fn {k, v}, {:ok, acc} ->
      if is_atom(k) and k in @page_label_entry_keys do
        {:cont, {:ok, [{k, v} | acc]}}
      else
        {:halt, {:error, {:unknown_page_label_option, k}}}
      end
    end)
  end

  defp normalize_label_opts(other), do: {:error, {:invalid_page_label_opts, other}}

  defp build_label_dict(kw) do
    style = Keyword.get(kw, :style, :decimal)
    prefix = Keyword.get(kw, :prefix)
    start = Keyword.get(kw, :start)

    with {:ok, style_pdf} <- resolve_label_style(style),
         :ok <- validate_optional_string(prefix, :invalid_label_prefix),
         :ok <- validate_optional_start(start) do
      dict =
        %{"Type" => {:name, "PageLabel"}}
        |> maybe_put("S", style_pdf)
        |> maybe_put_encoded("P", prefix)
        |> maybe_put("St", start)

      {:ok, dict}
    end
  end

  defp resolve_label_style(style) when is_atom(style) do
    case Map.fetch(@label_style_map, style) do
      {:ok, value} -> {:ok, value}
      :error -> {:error, {:invalid_page_label_style, style}}
    end
  end

  defp resolve_label_style(other), do: {:error, {:invalid_page_label_style, other}}

  defp validate_optional_start(nil), do: :ok
  defp validate_optional_start(n) when is_integer(n) and n >= 1, do: :ok
  defp validate_optional_start(other), do: {:error, {:invalid_page_label_start, other}}

  defp apply_page_labels(doc, []) do
    Document.update_object(doc, doc.root_reference, &Map.delete(&1, "PageLabels"))
  end

  defp apply_page_labels(doc, entries) do
    nums = Enum.flat_map(entries, fn {zero_idx, dict} -> [zero_idx, dict] end)
    {doc, labels_ref} = Document.add_object(doc, %{"Nums" => nums})
    Document.update_object(doc, doc.root_reference, &Map.put(&1, "PageLabels", labels_ref))
  end

  # ---------------------------------------------------------------------------
  # 4. Viewer Preferences
  # ---------------------------------------------------------------------------

  @doc """
  Sets `/Catalog /ViewerPreferences` and optional `/PageLayout` / `/PageMode` on
  the PDF catalog.

  Supported `prefs` keys (keyword list or map):
    * `:display_doc_title` (boolean)
    * `:fit_window` (boolean)
    * `:center_window` (boolean)
    * `:hide_toolbar` (boolean)
    * `:hide_menubar` (boolean)
    * `:hide_window_ui` (boolean)
    * `:non_full_screen_page_mode` (`:use_none`, `:use_outlines`, `:use_thumbs`, `:use_oc`)
    * `:direction` (`:l2r`, `:r2l`)
    * `:page_layout` (`:single_page`, `:one_column`, `:two_column_left`, `:two_column_right`,
      `:two_page_left`, `:two_page_right`)
    * `:page_mode` (`:use_none`, `:use_outlines`, `:use_thumbs`, `:full_screen`,
      `:use_oc`, `:use_attachments`)
  """
  @spec set_viewer_preferences(source(), keyword() | map(), keyword()) ::
          {:ok, binary()} | {:error, term()}
  def set_viewer_preferences(source, prefs, options \\ []) when is_list(options) do
    with :ok <- validate_options(options, @viewer_pref_options),
         {:ok, {vp_updates, catalog_updates}} <- parse_viewer_preferences(prefs),
         {:ok, doc} <- load_source(source, Keyword.get(options, :parse_options, [])) do
      updated = apply_viewer_preferences(doc, vp_updates, catalog_updates)
      {:ok, Writer.to_binary(modified(updated))}
    end
  end

  @doc "Same as `set_viewer_preferences/3`, raising `ArgumentError` on failure."
  @spec set_viewer_preferences!(source(), keyword() | map(), keyword()) :: binary()
  def set_viewer_preferences!(source, prefs, options \\ []) when is_list(options) do
    unwrap!(set_viewer_preferences(source, prefs, options), "set_viewer_preferences failed")
  end

  defp parse_viewer_preferences(prefs) when is_list(prefs) do
    if Keyword.keyword?(prefs) do
      reduce_viewer_prefs(prefs)
    else
      {:error, :invalid_viewer_preferences}
    end
  end

  defp parse_viewer_preferences(prefs) when is_map(prefs) do
    prefs |> Map.to_list() |> reduce_viewer_prefs()
  end

  defp parse_viewer_preferences(_), do: {:error, :invalid_viewer_preferences}

  defp reduce_viewer_prefs(entries) do
    Enum.reduce_while(entries, {:ok, {%{}, %{}}}, fn {key, value}, {:ok, {vp, cat}} ->
      case encode_viewer_pref(key, value) do
        {:vp, pdf_key, pdf_val} -> {:cont, {:ok, {Map.put(vp, pdf_key, pdf_val), cat}}}
        {:cat, pdf_key, pdf_val} -> {:cont, {:ok, {vp, Map.put(cat, pdf_key, pdf_val)}}}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
  end

  defp encode_viewer_pref(key, value) when is_map_key(@viewer_bool_keys, key) do
    if is_boolean(value) do
      {:vp, Map.fetch!(@viewer_bool_keys, key), value}
    else
      {:error, {:invalid_viewer_preference_value, key, value}}
    end
  end

  defp encode_viewer_pref(:non_full_screen_page_mode, value) do
    lookup_pref_enum(
      :vp,
      "NonFullScreenPageMode",
      @non_full_screen_modes,
      :non_full_screen_page_mode,
      value
    )
  end

  defp encode_viewer_pref(:direction, value) do
    lookup_pref_enum(:vp, "Direction", @direction_modes, :direction, value)
  end

  defp encode_viewer_pref(:page_layout, value) do
    lookup_pref_enum(:cat, "PageLayout", @page_layout_modes, :page_layout, value)
  end

  defp encode_viewer_pref(:page_mode, value) do
    lookup_pref_enum(:cat, "PageMode", @page_mode_values, :page_mode, value)
  end

  defp encode_viewer_pref(key, _value), do: {:error, {:unknown_viewer_preference, key}}

  defp lookup_pref_enum(target, pdf_key, allowed_map, key, value) when is_atom(value) do
    case Map.fetch(allowed_map, value) do
      {:ok, pdf_val} -> {target, pdf_key, pdf_val}
      :error -> {:error, {:invalid_viewer_preference_value, key, value}}
    end
  end

  defp lookup_pref_enum(_target, _pdf_key, _allowed_map, key, value) do
    {:error, {:invalid_viewer_preference_value, key, value}}
  end

  defp apply_viewer_preferences(doc, vp_updates, catalog_updates) do
    Document.update_object(doc, doc.root_reference, fn catalog ->
      catalog
      |> Map.merge(catalog_updates)
      |> merge_viewer_preferences(doc, vp_updates)
    end)
  end

  defp merge_viewer_preferences(catalog, _doc, vp_updates) when map_size(vp_updates) == 0,
    do: catalog

  defp merge_viewer_preferences(catalog, doc, vp_updates) do
    existing_vp =
      case Graph.resolve!(doc, catalog["ViewerPreferences"]) do
        map when is_map(map) and not is_struct(map) -> map
        _ -> %{}
      end

    Map.put(catalog, "ViewerPreferences", Map.merge(existing_vp, vp_updates))
  end

  # ---------------------------------------------------------------------------
  # Shared Helpers
  # ---------------------------------------------------------------------------

  defp load_source(%Document{} = doc, _parse_opts), do: {:ok, Document.finalize_fonts(doc)}

  defp load_source(source, parse_opts) when is_binary(source) do
    result =
      if pdf_binary?(source) do
        Parser.parse(source, parse_opts)
      else
        case File.read(source) do
          {:ok, bytes} -> Parser.parse(bytes, parse_opts)
          {:error, reason} -> {:error, {:file_read_error, source, reason}}
        end
      end

    case result do
      {:ok, doc} -> {:ok, Document.finalize_fonts(doc)}
      error -> error
    end
  end

  defp load_source(_source, _parse_opts), do: {:error, :invalid_source}

  defp pdf_binary?(bin) when byte_size(bin) >= 5 do
    prefix = binary_part(bin, 0, min(byte_size(bin), 1024))
    :binary.match(prefix, "%PDF-") != :nomatch
  end

  defp pdf_binary?(_), do: false

  defp validate_options(options, allowed) do
    if Keyword.keyword?(options) do
      case Keyword.keys(options) -- allowed do
        [] -> :ok
        unknown -> {:error, {:unknown_options, unknown}}
      end
    else
      {:error, :invalid_options}
    end
  end

  defp validate_non_empty_string(str, _tag) when is_binary(str) and byte_size(str) > 0, do: :ok
  defp validate_non_empty_string(_other, tag), do: {:error, tag}

  defp validate_optional_string(nil, _tag), do: :ok
  defp validate_optional_string(str, _tag) when is_binary(str), do: :ok
  defp validate_optional_string(_other, tag), do: {:error, tag}

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)

  defp maybe_put_encoded(map, _key, nil), do: map
  defp maybe_put_encoded(map, key, value), do: Map.put(map, key, StringEncoding.auto(value))

  defp modified(doc), do: %{doc | source_info: Map.put(doc.source_info, :modified, true)}

  defp unwrap!({:ok, value}, _label), do: value

  defp unwrap!({:error, reason}, label) do
    raise ArgumentError, "#{label}: #{inspect(reason)}"
  end
end
