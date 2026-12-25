defmodule PaperForge.PDF.Composer do
  @moduledoc """
  Pure-Elixir PDF composition engine for merging, splitting, extracting, and overlaying pages.

  `PaperForge.PDF.Composer` operates directly on `PaperForge.Document` object graphs
  (as well as raw PDF binaries and file paths) with zero external dependencies. All
  indirect object IDs and `PaperForge.Reference` pointers are deterministically remapped
  so merged, extracted, and overlaid documents contain zero object collisions and zero
  dangling references.

  ## Examples

      {:ok, merged} = PaperForge.PDF.Composer.merge([doc1, doc2])
      pdf_bytes = PaperForge.to_binary(merged)

      {:ok, subset} = PaperForge.PDF.Composer.extract_pages(merged, [1, 3])
      {:ok, chunks} = PaperForge.PDF.Composer.split(merged, [1..2, 3..4])
      {:ok, stamped} = PaperForge.PDF.Composer.overlay(merged, watermark_doc, position: :background)
  """

  alias PaperForge.{Document, Object, Reference, Stream, StringEncoding}
  alias PaperForge.PDF.{Filters, Graph, Inspection, Parser}

  @type source :: Document.t() | binary() | Path.t()
  @type page_selection :: Range.t() | [pos_integer()]
  @type overlay_pages :: :all | page_selection()
  @type overlay_position :: :foreground | :background

  @allowed_options [:compress, :pdf_version, :outlines, :metadata, :parse_options]
  @allowed_split_options [:chunk_size | @allowed_options]
  @allowed_overlay_options [:pages, :overlay_page, :position | @allowed_options]
  @preserved_page_keys [
    "MediaBox",
    "CropBox",
    "BleedBox",
    "TrimBox",
    "ArtBox",
    "Rotate",
    "Resources",
    "Contents",
    "Annots",
    "Group",
    "UserUnit",
    "Tabs"
  ]

  @doc """
  Merges a non-empty list of PDF sources (`Document`, PDF binary, or file path) into a
  single unified `PaperForge.Document`.

  ## Options

    * `:compress` - enable Flate compression for newly created streams (default `true`).
    * `:pdf_version` - override output PDF version (defaults to the highest version among sources).
    * `:outlines` - merge document bookmarks/outlines when present (default `true`).
    * `:metadata` - keyword list of metadata passed to `PaperForge.metadata/2`.
    * `:parse_options` - keyword list forwarded to the PDF parser for binary/path sources.
  """
  @spec merge([source()], keyword()) :: {:ok, Document.t()} | {:error, term()}
  def merge(sources, options \\ [])

  def merge([], _options), do: {:error, :empty_sources}

  def merge(sources, options) when is_list(sources) and is_list(options) do
    with :ok <- validate_options(options, @allowed_options),
         parse_opts = Keyword.get(options, :parse_options, []),
         {:ok, docs} <- load_sources(sources, parse_opts),
         {:ok, pairs} <- collect_all_pages(docs) do
      compose_documents(pairs, options)
    end
  end

  def merge(_sources, _options), do: {:error, :invalid_sources}

  @doc """
  Bang variant of `merge/2`. Raises `ArgumentError` on error.
  """
  @spec merge!([source()], keyword()) :: Document.t()
  def merge!(sources, options \\ []) do
    case merge(sources, options) do
      {:ok, document} -> document
      {:error, reason} -> raise ArgumentError, "PDF merge failed: #{inspect(reason)}"
    end
  end

  @doc """
  Extracts a subset of 1-based pages (list of indices or `Range`) from a PDF source
  into a new `PaperForge.Document` containing only those pages and their reachable objects.
  """
  @spec extract_pages(source(), page_selection(), keyword()) ::
          {:ok, Document.t()} | {:error, term()}
  def extract_pages(source, pages, options \\ [])

  def extract_pages(source, pages, options) when is_list(options) do
    with :ok <- validate_options(options, @allowed_options),
         parse_opts = Keyword.get(options, :parse_options, []),
         {:ok, doc} <- load_source(source, parse_opts),
         doc = Document.finalize_fonts(doc),
         {:ok, all_pages} <- Graph.pages(doc),
         {:ok, selected_pages} <- select_pages(all_pages, pages) do
      compose_documents([{doc, selected_pages}], options)
    end
  end

  def extract_pages(_source, _pages, _options), do: {:error, :invalid_options}

  @doc """
  Bang variant of `extract_pages/3`. Raises `ArgumentError` on error.
  """
  @spec extract_pages!(source(), page_selection(), keyword()) :: Document.t()
  def extract_pages!(source, pages, options \\ []) do
    case extract_pages(source, pages, options) do
      {:ok, document} -> document
      {:error, reason} -> raise ArgumentError, "PDF extract_pages failed: #{inspect(reason)}"
    end
  end

  @doc """
  Splits a PDF source into multiple `PaperForge.Document` chunks.

  Accepts either:
    * `[]` or a keyword list with `:chunk_size` (default `1`) to split sequentially
      into equal-sized chunks, or
    * a list of 1-based ranges / page index lists (e.g. `[1..2, 3..5]` or `[[1, 3], [2]]`).
  """
  @spec split(source(), [page_selection()] | keyword()) ::
          {:ok, [Document.t()]} | {:error, term()}
  def split(source, ranges_or_opts \\ [])

  def split(source, ranges_or_opts) when is_list(ranges_or_opts) do
    {mode, options} = classify_split_arg(ranges_or_opts)

    with :ok <- validate_split_mode(mode, options),
         parse_opts = Keyword.get(options, :parse_options, []),
         {:ok, doc} <- load_source(source, parse_opts),
         doc = Document.finalize_fonts(doc),
         {:ok, all_pages} <- Graph.pages(doc),
         {:ok, page_groups} <- resolve_split_groups(mode, length(all_pages)) do
      extract_opts = Keyword.drop(options, [:chunk_size])
      build_split_documents(doc, all_pages, page_groups, extract_opts)
    end
  end

  def split(_source, _ranges_or_opts), do: {:error, :invalid_split_spec}

  @doc """
  Bang variant of `split/2`. Raises `ArgumentError` on error.
  """
  @spec split!(source(), [page_selection()] | keyword()) :: [Document.t()]
  def split!(source, ranges_or_opts \\ []) do
    case split(source, ranges_or_opts) do
      {:ok, documents} -> documents
      {:error, reason} -> raise ArgumentError, "PDF split failed: #{inspect(reason)}"
    end
  end

  @doc """
  Stamps a page from `overlay_source` onto selected pages of `base_source` as a PDF Form XObject.

  Both `base_source` and `overlay_source` accept a `PaperForge.Document`, raw PDF binary, or
  file path.

  ## Options

    * `:pages` - `:all`, a `Range`, or a list of 1-based page numbers to stamp (default `:all`).
    * `:overlay_page` - 1-based page index from `overlay_source` to use as the stamp (default `1`).
    * `:position` - `:foreground` (drawn above base content, default) or `:background` (drawn below).
    * `:compress` - enable Flate compression for newly created streams (default `true`).
    * `:pdf_version` - override output PDF version (defaults to the highest version among sources).
    * `:outlines` - preserve base document bookmarks/outlines when present (default `true`).
    * `:metadata` - keyword list of metadata passed to `PaperForge.metadata/2`.
    * `:parse_options` - keyword list forwarded to the PDF parser for binary/path sources.
  """
  @spec overlay(source(), source(), keyword()) :: {:ok, Document.t()} | {:error, term()}
  def overlay(base_source, overlay_source, options \\ [])

  def overlay(base_source, overlay_source, options) when is_list(options) do
    with :ok <- validate_options(options, @allowed_overlay_options),
         {:ok, position} <-
           validate_overlay_position(Keyword.get(options, :position, :foreground)),
         {:ok, overlay_page_num} <-
           validate_overlay_page_num(Keyword.get(options, :overlay_page, 1)),
         parse_opts = Keyword.get(options, :parse_options, []),
         {:ok, base_doc} <- load_source(base_source, parse_opts),
         {:ok, overlay_doc} <- load_source(overlay_source, parse_opts),
         base_doc = Document.finalize_fonts(base_doc),
         overlay_doc = Document.finalize_fonts(overlay_doc),
         {:ok, base_pages} <- Graph.pages(base_doc),
         {:ok, overlay_pages} <- Graph.pages(overlay_doc),
         {:ok, target_indices} <-
           resolve_overlay_target_pages(base_pages, Keyword.get(options, :pages, :all)),
         {:ok, overlay_page} <- fetch_overlay_page(overlay_pages, overlay_page_num),
         compose_opts = build_overlay_compose_options(base_doc, overlay_doc, options),
         {:ok, target} <- compose_documents([{base_doc, base_pages}], compose_opts),
         compress = Keyword.get(options, :compress, true),
         {:ok, target, form_ref} <-
           import_overlay_form_xobject(target, overlay_doc, overlay_page, compress) do
      apply_overlay_to_pages(target, target_indices, form_ref, position, compress)
    end
  end

  def overlay(_base_source, _overlay_source, _options), do: {:error, :invalid_options}

  @doc """
  Bang variant of `overlay/3`. Raises `ArgumentError` on error.
  """
  @spec overlay!(source(), source(), keyword()) :: Document.t()
  def overlay!(base_source, overlay_source, options \\ []) do
    case overlay(base_source, overlay_source, options) do
      {:ok, document} -> document
      {:error, reason} -> raise ArgumentError, "PDF overlay failed: #{inspect(reason)}"
    end
  end

  # --- Source Loading & Option Validation ---

  defp validate_options(options, allowed) do
    if Keyword.keyword?(options) do
      unknown = Keyword.keys(options) -- allowed

      if unknown == [] do
        :ok
      else
        {:error, {:unknown_options, unknown}}
      end
    else
      {:error, :invalid_options}
    end
  end

  defp load_sources(sources, parse_opts) do
    Enum.reduce_while(sources, {:ok, []}, fn source, {:ok, acc} ->
      case load_source(source, parse_opts) do
        {:ok, doc} -> {:cont, {:ok, [Document.finalize_fonts(doc) | acc]}}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
    |> case do
      {:ok, docs} -> {:ok, Enum.reverse(docs)}
      error -> error
    end
  end

  defp load_source(%Document{} = doc, _parse_opts), do: {:ok, doc}

  defp load_source(source, parse_opts) when is_binary(source) do
    if pdf_binary?(source) do
      Parser.parse(source, parse_opts)
    else
      case File.read(source) do
        {:ok, bytes} -> Parser.parse(bytes, parse_opts)
        {:error, reason} -> {:error, {:file_read_error, source, reason}}
      end
    end
  end

  defp load_source(_source, _parse_opts), do: {:error, :invalid_source}

  defp pdf_binary?(bin) when byte_size(bin) >= 5 do
    prefix_len = min(byte_size(bin), 1024)
    prefix = binary_part(bin, 0, prefix_len)
    :binary.match(prefix, "%PDF-") != :nomatch
  end

  defp pdf_binary?(_bin), do: false

  defp collect_all_pages(docs) do
    Enum.reduce_while(docs, {:ok, []}, fn doc, {:ok, acc} ->
      case Graph.pages(doc) do
        {:ok, pages} -> {:cont, {:ok, [{doc, pages} | acc]}}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
    |> case do
      {:ok, pairs} -> {:ok, Enum.reverse(pairs)}
      error -> error
    end
  end

  defp select_pages(all_pages, %Range{} = range) do
    select_pages(all_pages, Enum.to_list(range))
  end

  defp select_pages(_all_pages, []), do: {:error, :empty_page_selection}

  defp select_pages(all_pages, indices) when is_list(indices) do
    total = length(all_pages)

    Enum.reduce_while(indices, {:ok, []}, fn index, {:ok, acc} ->
      cond do
        not is_integer(index) ->
          {:halt, {:error, {:invalid_page_index, index}}}

        index < 1 or index > total ->
          {:halt, {:error, {:page_out_of_range, index, total}}}

        true ->
          {:cont, {:ok, [Enum.at(all_pages, index - 1) | acc]}}
      end
    end)
    |> case do
      {:ok, selected} -> {:ok, Enum.reverse(selected)}
      error -> error
    end
  end

  defp select_pages(_all_pages, selection), do: {:error, {:invalid_page_selection, selection}}

  # --- Split Helpers ---

  defp classify_split_arg([]), do: {{:chunk, 1}, []}

  defp classify_split_arg(arg) do
    if Keyword.keyword?(arg) do
      {{:chunk, Keyword.get(arg, :chunk_size, 1)}, arg}
    else
      {{:ranges, arg}, []}
    end
  end

  defp validate_split_mode({:chunk, chunk_size}, options) do
    with :ok <- validate_options(options, @allowed_split_options) do
      if is_integer(chunk_size) and chunk_size > 0 do
        :ok
      else
        {:error, {:invalid_chunk_size, chunk_size}}
      end
    end
  end

  defp validate_split_mode({:ranges, ranges}, _options) do
    if Enum.all?(ranges, &valid_range_or_list?/1) do
      :ok
    else
      {:error, :invalid_split_spec}
    end
  end

  defp valid_range_or_list?(%Range{}), do: true
  defp valid_range_or_list?(list) when is_list(list), do: list != []
  defp valid_range_or_list?(_), do: false

  defp resolve_split_groups({:chunk, _chunk_size}, 0), do: {:error, :empty_document}

  defp resolve_split_groups({:chunk, chunk_size}, total) do
    {:ok, Enum.chunk_every(Enum.to_list(1..total//1), chunk_size)}
  end

  defp resolve_split_groups({:ranges, ranges}, _total), do: {:ok, ranges}

  defp build_split_documents(doc, all_pages, page_groups, extract_opts) do
    Enum.reduce_while(page_groups, {:ok, []}, fn group, {:ok, acc} ->
      with {:ok, selected} <- select_pages(all_pages, group),
           {:ok, sub_doc} <- compose_documents([{doc, selected}], extract_opts) do
        {:cont, {:ok, [sub_doc | acc]}}
      else
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
    |> case do
      {:ok, docs} -> {:ok, Enum.reverse(docs)}
      error -> error
    end
  end

  # --- Core Composition Engine ---

  defp compose_documents(doc_page_pairs, options) do
    pdf_version =
      Keyword.get_lazy(options, :pdf_version, fn ->
        doc_page_pairs
        |> Enum.map(fn {doc, _pages} -> doc.pdf_version end)
        |> Enum.max(fn -> "1.7" end)
      end)

    compress = Keyword.get(options, :compress, true)
    merge_outlines? = Keyword.get(options, :outlines, true)

    target = Document.new(compress: compress, pdf_version: pdf_version)

    {target, page_refs, merged_outlines} =
      Enum.reduce(doc_page_pairs, {target, [], []}, fn {src_doc, pages},
                                                       {acc_doc, acc_pages, acc_outlines} ->
        {acc_doc, imported_refs, ref_map} = import_pages(acc_doc, src_doc, pages)

        new_outlines =
          if merge_outlines? do
            extract_remapped_outlines(src_doc, ref_map)
          else
            []
          end

        {acc_doc, acc_pages ++ imported_refs, acc_outlines ++ new_outlines}
      end)

    target =
      Document.update_object(target, target.pages_reference, fn pages_dict ->
        pages_dict
        |> Map.put("Kids", page_refs)
        |> Map.put("Count", length(page_refs))
      end)

    target = attach_outlines(target, merged_outlines)
    target = maybe_apply_metadata(target, Keyword.get(options, :metadata))

    {:ok, target}
  end

  defp import_pages(target, _src_doc, []), do: {target, [], %{}}

  defp import_pages(target, src_doc, pages) do
    # 1. Pre-allocate new object IDs for each selected page slot
    {next_id, page_slots, page_ref_map} =
      Enum.reduce(pages, {target.next_object_id, [], %{}}, fn page, {id, slots, rmap} ->
        new_ref = Reference.new(id, 0)
        rmap = Map.put_new(rmap, page.reference, new_ref)
        {id + 1, [{new_ref, page} | slots], rmap}
      end)

    page_slots = Enum.reverse(page_slots)

    # 2. Collect cleaned page dictionaries (excluding Parent so old Pages tree is not pulled in)
    cleaned_slots =
      Enum.map(page_slots, fn {new_ref, page} ->
        cleaned_dict =
          page.dictionary
          |> Map.take(@preserved_page_keys)
          |> Map.put("Type", {:name, "Page"})
          |> Map.put("Parent", target.pages_reference)

        {new_ref, cleaned_dict}
      end)

    # 3. Deterministically discover & allocate IDs for all reachable indirect objects
    root_refs =
      Enum.flat_map(cleaned_slots, fn {_new_ref, dict} ->
        collect_references(Map.delete(dict, "Parent"))
      end)

    {next_id, full_ref_map, discovered_objects} =
      discover_objects(src_doc, root_refs, next_id, page_ref_map, [])

    # 4. Insert remapped page objects and discovered dependency objects into target
    target_objects =
      Enum.reduce(cleaned_slots, target.objects, fn {new_ref, dict}, objs ->
        remapped =
          dict
          |> Map.delete("Parent")
          |> remap_value(full_ref_map)
          |> Map.put("Parent", target.pages_reference)

        Map.put(objs, new_ref.object_id, Object.new(new_ref.object_id, remapped))
      end)

    target_objects =
      Enum.reduce(discovered_objects, target_objects, fn {new_ref, raw_value}, objs ->
        remapped = remap_value(raw_value, full_ref_map)
        Map.put(objs, new_ref.object_id, Object.new(new_ref.object_id, remapped))
      end)

    target = %{target | objects: target_objects, next_object_id: next_id}
    imported_refs = Enum.map(cleaned_slots, &elem(&1, 0))
    {target, imported_refs, full_ref_map}
  end

  defp discover_objects(_src_doc, [], next_id, ref_map, acc) do
    {next_id, ref_map, Enum.reverse(acc)}
  end

  defp discover_objects(src_doc, [%Reference{} = ref | rest], next_id, ref_map, acc) do
    case fetch_importable_object(src_doc, ref, ref_map) do
      {:ok, value} ->
        new_ref = Reference.new(next_id, 0)
        ref_map = Map.put(ref_map, ref, new_ref)
        children = collect_references(value)

        discover_objects(src_doc, children ++ rest, next_id + 1, ref_map, [
          {new_ref, value} | acc
        ])

      :skip ->
        discover_objects(src_doc, rest, next_id, ref_map, acc)
    end
  end

  defp fetch_importable_object(src_doc, ref, ref_map) do
    with false <- Map.has_key?(ref_map, ref),
         {:ok, value} <- lookup_object(src_doc, ref),
         false <- excluded_root_object?(value) do
      {:ok, value}
    else
      _ -> :skip
    end
  end

  defp lookup_object(src_doc, %Reference{object_id: id, generation: gen}) do
    case src_doc.objects[id] do
      %Object{generation: ^gen, value: value} -> {:ok, value}
      _ -> :error
    end
  end

  defp excluded_root_object?(%{"Type" => {:name, type}})
       when type in ["Catalog", "Pages", "Page"],
       do: true

  defp excluded_root_object?(_), do: false

  # Deterministic reference collection (sorted map keys)
  defp collect_references(%Reference{} = ref), do: [ref]
  defp collect_references(%Stream{dictionary: dict}), do: collect_references(dict)

  defp collect_references(map) when is_map(map) and not is_struct(map) do
    map
    |> Map.keys()
    |> Enum.sort()
    |> Enum.flat_map(&collect_references(Map.fetch!(map, &1)))
  end

  defp collect_references(list) when is_list(list), do: Enum.flat_map(list, &collect_references/1)
  defp collect_references(_), do: []

  defp remap_value(%Reference{} = ref, ref_map) do
    Map.get(ref_map, ref)
  end

  defp remap_value(%Stream{dictionary: dict} = stream, ref_map) do
    %{stream | dictionary: remap_value(dict, ref_map)}
  end

  defp remap_value(map, ref_map) when is_map(map) and not is_struct(map) do
    Enum.reduce(map, %{}, fn {key, value}, acc ->
      case remap_entry(value, ref_map) do
        :drop -> acc
        {:ok, remapped} -> Map.put(acc, key, remapped)
      end
    end)
  end

  defp remap_value(list, ref_map) when is_list(list) do
    Enum.flat_map(list, fn item ->
      case remap_entry(item, ref_map) do
        :drop -> []
        {:ok, remapped} -> [remapped]
      end
    end)
  end

  defp remap_value(other, _ref_map), do: other

  defp remap_entry(%Reference{} = ref, ref_map) do
    case Map.fetch(ref_map, ref) do
      {:ok, mapped} -> {:ok, mapped}
      :error -> :drop
    end
  end

  defp remap_entry(value, ref_map), do: {:ok, remap_value(value, ref_map)}

  # --- Outlines Merging ---

  defp extract_remapped_outlines(src_doc, ref_map) do
    src_doc
    |> Inspection.outlines()
    |> remap_outline_nodes(src_doc, ref_map)
  catch
    {:pdf_error, _} -> []
  end

  defp remap_outline_nodes(nodes, src_doc, ref_map) do
    Enum.flat_map(nodes, fn node ->
      children = remap_outline_nodes(node.children, src_doc, ref_map)
      dest = resolve_outline_dest(node.dictionary, src_doc, ref_map)

      cond do
        dest != nil ->
          [%{title: node.title || "", dest: dest, children: children}]

        children != [] ->
          children

        true ->
          []
      end
    end)
  end

  defp resolve_outline_dest(dict, src_doc, ref_map) do
    raw_dest =
      case Graph.resolve!(src_doc, dict["Dest"]) do
        nil ->
          case Graph.resolve!(src_doc, dict["A"]) do
            %{"S" => {:name, "GoTo"}, "D" => d} -> Graph.resolve!(src_doc, d)
            _ -> nil
          end

        dest ->
          dest
      end

    case raw_dest do
      [%Reference{} = page_ref | rest] ->
        case Map.fetch(ref_map, page_ref) do
          {:ok, new_page_ref} -> [new_page_ref | rest]
          :error -> nil
        end

      _ ->
        nil
    end
  end

  defp attach_outlines(target, []), do: target

  defp attach_outlines(target, outlines) do
    {target, root_ref} =
      Document.add_object(target, %{"Type" => {:name, "Outlines"}, "Count" => 0})

    {target, child_refs, total_count} = insert_outline_level(target, root_ref, outlines)

    target =
      Document.update_object(target, root_ref, fn dict ->
        dict
        |> Map.put("First", List.first(child_refs))
        |> Map.put("Last", List.last(child_refs))
        |> Map.put("Count", total_count)
      end)

    target =
      Document.update_object(target, target.root_reference, fn catalog ->
        Map.put(catalog, "Outlines", root_ref)
      end)

    %{
      target
      | outlines_reference: root_ref,
        last_outline_reference: List.last(child_refs),
        outline_count: total_count
    }
  end

  defp insert_outline_level(target, parent_ref, nodes) do
    # Allocate references for this level first so Prev/Next links are exact
    {target, allocated} =
      Enum.map_reduce(nodes, target, fn node, doc ->
        {doc, ref} = Document.add_object(doc, %{})
        {{ref, node}, doc}
      end)

    refs = Enum.map(allocated, &elem(&1, 0))

    {target, total_count} =
      allocated
      |> Enum.with_index()
      |> Enum.reduce({target, 0}, fn {{ref, node}, idx}, {doc, count} ->
        {doc, child_refs, child_count} = insert_outline_level(doc, ref, node.children)

        dict =
          %{
            "Title" => StringEncoding.auto(node.title),
            "Parent" => parent_ref,
            "Dest" => node.dest
          }
          |> maybe_put("Prev", if(idx > 0, do: Enum.at(refs, idx - 1)))
          |> maybe_put("Next", Enum.at(refs, idx + 1))
          |> maybe_put("First", List.first(child_refs))
          |> maybe_put("Last", List.last(child_refs))
          |> maybe_put("Count", if(child_count > 0, do: child_count))

        doc = Document.update_object(doc, ref, fn _ -> dict end)
        {doc, count + 1 + child_count}
      end)

    {target, refs, total_count}
  end

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)

  defp maybe_apply_metadata(target, nil), do: target

  defp maybe_apply_metadata(target, metadata) when is_list(metadata) do
    PaperForge.metadata(target, metadata)
  end

  # --- Overlay / Stamping Helpers ---

  defp validate_overlay_position(pos) when pos in [:foreground, :background], do: {:ok, pos}
  defp validate_overlay_position(pos), do: {:error, {:invalid_position, pos}}

  defp validate_overlay_page_num(num) when is_integer(num) and num > 0, do: {:ok, num}
  defp validate_overlay_page_num(num), do: {:error, {:invalid_overlay_page, num}}

  defp resolve_overlay_target_pages([], _selection), do: {:error, :empty_document}

  defp resolve_overlay_target_pages(base_pages, :all) do
    {:ok, MapSet.new(1..length(base_pages)//1)}
  end

  defp resolve_overlay_target_pages(base_pages, %Range{} = range) do
    resolve_overlay_target_pages(base_pages, Enum.to_list(range))
  end

  defp resolve_overlay_target_pages(_base_pages, []), do: {:error, :empty_page_selection}

  defp resolve_overlay_target_pages(base_pages, indices) when is_list(indices) do
    total = length(base_pages)

    Enum.reduce_while(indices, {:ok, MapSet.new()}, fn index, {:ok, acc} ->
      cond do
        not is_integer(index) ->
          {:halt, {:error, {:invalid_page_index, index}}}

        index < 1 or index > total ->
          {:halt, {:error, {:page_out_of_range, index, total}}}

        true ->
          {:cont, {:ok, MapSet.put(acc, index)}}
      end
    end)
  end

  defp resolve_overlay_target_pages(_base_pages, selection) do
    {:error, {:invalid_page_selection, selection}}
  end

  defp fetch_overlay_page([], _overlay_page_num), do: {:error, :empty_overlay_document}

  defp fetch_overlay_page(overlay_pages, overlay_page_num) do
    total = length(overlay_pages)

    if overlay_page_num <= total do
      {:ok, Enum.at(overlay_pages, overlay_page_num - 1)}
    else
      {:error, {:overlay_page_out_of_range, overlay_page_num, total}}
    end
  end

  defp build_overlay_compose_options(base_doc, overlay_doc, options) do
    base_opts = Keyword.drop(options, [:pages, :overlay_page, :position])

    Keyword.put_new_lazy(base_opts, :pdf_version, fn ->
      max(base_doc.pdf_version, overlay_doc.pdf_version)
    end)
  end

  defp import_overlay_form_xobject(target, overlay_doc, overlay_page, compress) do
    with {:ok, raw_content} <- extract_page_content_bytes(overlay_doc, overlay_page.dictionary),
         {:ok, bbox} <- resolve_overlay_bbox(overlay_doc, overlay_page.dictionary),
         {:ok, raw_resources} <- resolve_overlay_resources(overlay_doc, overlay_page.dictionary) do
      root_refs = collect_references(raw_resources)

      {next_id, ref_map, discovered_objects} =
        discover_objects(overlay_doc, root_refs, target.next_object_id, %{}, [])

      target_objects =
        Enum.reduce(discovered_objects, target.objects, fn {new_ref, raw_value}, objs ->
          remapped = remap_value(raw_value, ref_map)
          Map.put(objs, new_ref.object_id, Object.new(new_ref.object_id, remapped))
        end)

      target = %{target | objects: target_objects, next_object_id: next_id}
      remapped_resources = remap_value(raw_resources, ref_map)

      form_dict = %{
        "Type" => {:name, "XObject"},
        "Subtype" => {:name, "Form"},
        "FormType" => 1,
        "BBox" => bbox,
        "Resources" => remapped_resources
      }

      filters = if compress, do: [:flate], else: []
      form_stream = Stream.new(raw_content, dictionary: form_dict, filters: filters)
      {target, form_ref} = Document.add_object(target, form_stream)
      {:ok, target, form_ref}
    end
  end

  defp extract_page_content_bytes(doc, page_dict) do
    case Graph.resolve(doc, page_dict["Contents"]) do
      {:ok, nil} ->
        {:ok, ""}

      {:ok, %Stream{} = stream} ->
        Filters.decode(stream)

      {:ok, items} when is_list(items) ->
        decode_content_stream_list(doc, items)

      {:ok, _other} ->
        {:error, :invalid_overlay_contents}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp decode_content_stream_list(doc, items) do
    Enum.reduce_while(items, {:ok, []}, fn item, {:ok, acc} ->
      with {:ok, %Stream{} = stream} <- Graph.resolve(doc, item),
           {:ok, bytes} <- Filters.decode(stream) do
        {:cont, {:ok, [bytes | acc]}}
      else
        {:ok, _other} -> {:halt, {:error, :invalid_overlay_contents}}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
    |> case do
      {:ok, chunks} -> {:ok, chunks |> Enum.reverse() |> Enum.join("\n")}
      error -> error
    end
  end

  defp resolve_overlay_bbox(doc, page_dict) do
    raw_box = page_dict["CropBox"] || page_dict["MediaBox"]

    case Graph.resolve(doc, raw_box) do
      {:ok, [_, _, _, _] = box} -> {:ok, box}
      {:ok, _} -> {:ok, [0, 0, 612, 792]}
      {:error, reason} -> {:error, reason}
    end
  end

  defp resolve_overlay_resources(doc, page_dict) do
    case Graph.resolve(doc, page_dict["Resources"]) do
      {:ok, res} when is_map(res) and not is_struct(res) -> {:ok, res}
      {:ok, _} -> {:ok, %{}}
      {:error, reason} -> {:error, reason}
    end
  end

  defp apply_overlay_to_pages(target, target_indices, form_ref, position, compress) do
    with {:ok, pages} <- Graph.pages(target) do
      updated =
        pages
        |> Enum.with_index(1)
        |> Enum.reduce(target, fn {page, page_num}, acc_doc ->
          maybe_stamp_page(acc_doc, page, page_num, target_indices, form_ref, position, compress)
        end)

      {:ok, updated}
    end
  end

  defp maybe_stamp_page(doc, page, page_num, target_indices, form_ref, position, compress) do
    if MapSet.member?(target_indices, page_num) do
      stamp_page(doc, page, form_ref, position, compress)
    else
      doc
    end
  end

  defp stamp_page(doc, page, form_ref, position, compress) do
    {resources, xobj_name} = register_overlay_xobject(doc, page.dictionary["Resources"], form_ref)
    filters = if compress, do: [:flate], else: []
    stamp_stream = Stream.new("q /#{xobj_name} Do Q\n", filters: filters)
    {doc, stamp_ref} = Document.add_object(doc, stamp_stream)
    new_contents = splice_page_contents(doc, page.dictionary["Contents"], stamp_ref, position)

    Document.update_object(doc, page.reference, fn page_dict ->
      page_dict
      |> Map.put("Resources", resources)
      |> Map.put("Contents", new_contents)
    end)
  end

  defp register_overlay_xobject(doc, raw_resources, form_ref) do
    resources =
      case Graph.resolve!(doc, raw_resources) do
        map when is_map(map) and not is_struct(map) -> map
        _ -> %{}
      end

    xobjects =
      case Graph.resolve!(doc, resources["XObject"]) do
        map when is_map(map) and not is_struct(map) -> map
        _ -> %{}
      end

    xobj_name = next_overlay_name(xobjects, 1)
    updated_resources = Map.put(resources, "XObject", Map.put(xobjects, xobj_name, form_ref))
    {updated_resources, xobj_name}
  end

  defp next_overlay_name(xobjects, index) do
    candidate = "PFOverlay#{index}"

    if Map.has_key?(xobjects, candidate) do
      next_overlay_name(xobjects, index + 1)
    else
      candidate
    end
  end

  defp splice_page_contents(_doc, nil, stamp_ref, _position), do: stamp_ref

  defp splice_page_contents(doc, existing_contents, stamp_ref, position) do
    existing_refs =
      case existing_contents do
        %Reference{} = ref ->
          case Graph.resolve!(doc, ref) do
            items when is_list(items) -> items
            _ -> [ref]
          end

        items when is_list(items) ->
          items

        _ ->
          []
      end

    case position do
      :background -> [stamp_ref | existing_refs]
      :foreground -> existing_refs ++ [stamp_ref]
    end
  end
end
