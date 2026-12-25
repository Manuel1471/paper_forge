defmodule PaperForge.Compliance do
  @moduledoc """
  Structural PDF/A and PDF/UA preparation with deterministic validation reports.

  PaperForge validates the requirements it emits. Final archival certification
  should also be performed with VeraPDF because conformance includes rules that
  depend on the complete rendered document and the selected ICC profile.
  """

  alias PaperForge.Document
  alias PaperForge.Metadata
  alias PaperForge.PDF.Graph
  alias PaperForge.PDF.Inspection
  alias PaperForge.Reference
  alias PaperForge.Stream
  alias PaperForge.StringEncoding

  @profiles [:pdf_a_2b, :pdf_a_3b, :pdf_ua_1]
  @pdf_a_profiles [:pdf_a_2b, :pdf_a_3b]
  @factur_x_levels %{
    minimum: "MINIMUM",
    basic_wl: "BASIC WL",
    basic: "BASIC",
    en16931: "EN 16931",
    extended: "EXTENDED"
  }
  @factur_x_relationships [:alternative, :data, :source]
  @factur_x_option_keys [
    :filename,
    :conformance_level,
    :version,
    :description,
    :relationship,
    :icc_profile,
    :title,
    :author,
    :lang,
    :output_condition
  ]
  @pdf_a_option_keys [:profile, :icc_profile, :output_condition, :title, :author, :lang]
  @pdf_ua_option_keys [:lang, :language, :title, :author]

  @type issue :: %{code: atom(), message: binary(), path: binary()}

  @doc "Applies one or more conformance profiles to a document."
  @spec apply(Document.t(), keyword()) :: Document.t()
  def apply(%Document{} = document, options) when is_list(options) do
    profiles = extract_profiles(options)
    validate_profiles!(profiles)

    document = if :pdf_ua_1 in profiles, do: tag_document(document, options), else: document

    document =
      if Enum.any?(profiles, &(&1 in @pdf_a_profiles)),
        do: add_output_intent(document, options),
        else: document

    document = add_xmp(document, profiles, options)

    case validate(document, profiles: profiles, security: Keyword.get(options, :security)) do
      {:ok, _report} -> document
      {:error, issues} -> raise ArgumentError, format_issues(issues)
    end
  end

  @doc """
  Prepares a document for PDF/A-2b or PDF/A-3b archival conformance.

  ## Options

  - `:profile` - `:pdf_a_3b` (default) or `:pdf_a_2b`
  - `:icc_profile` - `:srgb` (default), ICC profile binary, or file path
  - `:output_condition` - custom output condition identifier
  - `:title` - optional document title metadata
  - `:author` - optional document author metadata
  - `:lang` - optional catalog language tag
  """
  @spec prepare_pdf_a(Document.t(), keyword()) :: Document.t()
  def prepare_pdf_a(%Document{} = document, options \\ []) when is_list(options) do
    validate_option_keys!(options, @pdf_a_option_keys, "PDF/A")
    profile = Keyword.get(options, :profile, :pdf_a_3b)

    unless profile in @pdf_a_profiles do
      raise ArgumentError,
            "invalid PDF/A profile: #{inspect(profile)}, expected one of #{inspect(@pdf_a_profiles)}"
    end

    icc_profile = Keyword.get(options, :icc_profile, :srgb)

    document
    |> ensure_metadata(options, "Untitled")
    |> maybe_put_lang(Keyword.get(options, :lang))
    |> add_output_intent(Keyword.put(options, :icc_profile, icc_profile))
    |> add_xmp([profile], options)
    |> assert_valid!(profiles: [profile])
  end

  @doc """
  Prepares a hybrid Factur-X / ZUGFeRD e-invoice built on PDF/A-3b.

  Embeds `xml_binary` with `/AFRelationship`, attaches an sRGB ICC output intent,
  and writes the standard Factur-X 1.0 XMP extension schema into `/Metadata`.

  ## Options

  - `:filename` - embedded XML filename (default `"factur-x.xml"`)
  - `:conformance_level` - one of `:minimum`, `:basic_wl`, `:basic`, `:en16931` (default), `:extended`
  - `:version` - Factur-X version string (default `"1.0"`)
  - `:description` - attachment description (default `"Factur-X / ZUGFeRD structured invoice XML"`)
  - `:relationship` - `:alternative` (default), `:data`, or `:source`
  - `:icc_profile` - `:srgb` (default), ICC binary, or file path
  - `:title`, `:author`, `:lang` - optional document metadata and catalog language
  """
  @spec factur_x(Document.t(), binary(), keyword()) :: Document.t()
  def factur_x(%Document{} = document, xml_binary, options \\ []) do
    unless is_binary(xml_binary) and String.trim(xml_binary) != "" do
      raise ArgumentError, "Factur-X XML payload must be a non-empty binary"
    end

    unless is_list(options) do
      raise ArgumentError, "Factur-X options must be a keyword list"
    end

    validate_option_keys!(options, @factur_x_option_keys, "Factur-X")

    filename =
      validate_non_empty_string!(Keyword.get(options, :filename, "factur-x.xml"), :filename)

    version = validate_non_empty_string!(Keyword.get(options, :version, "1.0"), :version)

    description =
      validate_string!(
        Keyword.get(options, :description, "Factur-X / ZUGFeRD structured invoice XML"),
        :description
      )

    conformance_level =
      validate_factur_x_level!(Keyword.get(options, :conformance_level, :en16931))

    relationship =
      validate_factur_x_relationship!(Keyword.get(options, :relationship, :alternative))

    icc_profile = Keyword.get(options, :icc_profile, :srgb)

    factur_x_meta = %{
      filename: filename,
      version: version,
      conformance_level: conformance_level
    }

    document
    |> ensure_metadata(options, "Factur-X Invoice")
    |> maybe_put_lang(Keyword.get(options, :lang))
    |> Document.attach(filename, xml_binary,
      mime_type: "text/xml",
      description: description,
      relationship: relationship
    )
    |> add_output_intent(Keyword.put(options, :icc_profile, icc_profile))
    |> add_xmp([:pdf_a_3b], Keyword.put(options, :factur_x, factur_x_meta))
    |> assert_valid!(profiles: [:pdf_a_3b])
  end

  @doc """
  Prepares a document for PDF/UA-1 accessibility conformance.

  Ensures `/Lang`, `/MarkInfo` (`/Marked true`), `/ViewerPreferences`
  (`/DisplayDocTitle true`), `/StructTreeRoot`, and `/Metadata` with
  `pdfuaid:part` = `1`. Preserves any existing `/StructTreeRoot` and `/Title`.

  ## Options

  - `:lang` - catalog language tag (default existing `/Lang` or `"en"`)
  - `:title` - optional document `/Title` metadata (preserves existing title when omitted)
  - `:author` - optional document `/Author` metadata
  """
  @spec prepare_pdf_ua(Document.t(), keyword()) :: Document.t()
  def prepare_pdf_ua(%Document{} = document, options \\ []) when is_list(options) do
    validate_option_keys!(options, @pdf_ua_option_keys, "PDF/UA")
    catalog = Document.fetch_object!(document, document.root_reference).value
    lang = resolve_pdf_ua_lang!(options, catalog)

    document = maybe_update_metadata(document, options)
    document = ensure_struct_tree(document, catalog)

    document =
      Document.update_object(document, document.root_reference, fn current_catalog ->
        mark_info =
          current_catalog |> resolve_map(document, "MarkInfo") |> Map.put("Marked", true)

        viewer_prefs =
          current_catalog
          |> resolve_map(document, "ViewerPreferences")
          |> Map.put("DisplayDocTitle", true)

        current_catalog
        |> Map.put("MarkInfo", mark_info)
        |> Map.put("Lang", lang)
        |> Map.put("ViewerPreferences", viewer_prefs)
      end)

    profiles = Enum.uniq(existing_pdf_a_profiles(document, catalog) ++ [:pdf_ua_1])
    add_xmp(document, profiles, options)
  end

  @doc "Returns a machine-readable conformance report."
  @spec validate(Document.t(), keyword()) :: {:ok, map()} | {:error, [issue()]}
  def validate(%Document{} = document, options) when is_list(options) do
    profiles = extract_profiles(options)
    validate_profiles!(profiles)
    catalog = Document.fetch_object!(document, document.root_reference).value

    issues =
      []
      |> require_metadata(document, profiles)
      |> require_xmp(catalog, profiles)
      |> require_pdf_ua(document, catalog, profiles)
      |> require_pdf_a(document, catalog, profiles, options)

    mark_info = resolve_map(catalog, document, "MarkInfo")

    report = %{
      profiles: profiles,
      pages: page_references(document) |> length(),
      tagged: mark_info["Marked"] == true,
      language: catalog["Lang"],
      output_intent: Map.has_key?(catalog, "OutputIntents")
    }

    if issues == [], do: {:ok, report}, else: {:error, Enum.reverse(issues)}
  end

  @doc "Associates alternate text with an image XObject for tagged-document tooling."
  @spec alternate_text(Document.t(), Reference.t(), binary()) :: Document.t()
  def alternate_text(%Document{} = document, %Reference{} = image_reference, text)
      when is_binary(text) and text != "" do
    Document.update_object(document, image_reference, fn
      %Stream{} = stream ->
        Stream.put(stream, "Alt", PaperForge.StringEncoding.auto(text))

      other ->
        raise ArgumentError,
              "alternate text target must be an image stream, got: #{inspect(other)}"
    end)
  end

  @doc "Returns the packaged sRGB ICC profile binary for PDF/A output intents."
  @spec default_srgb_icc() :: binary()
  def default_srgb_icc do
    srgb_icc_path() |> File.read!()
  end

  defp tag_document(document, options) do
    language = Keyword.get(options, :language, "en-US")
    title = Keyword.get(options, :title) || metadata_title(document)

    if not is_binary(language) or language == "",
      do: raise(ArgumentError, "PDF/UA requires a document language")

    if not is_binary(title) or title == "",
      do: raise(ArgumentError, "PDF/UA requires a document title")

    pages = page_references(document)
    {document, parent_tree_ref} = Document.add_object(document, %{"Nums" => []})

    {document, struct_root_ref} =
      Document.add_object(document, %{
        "Type" => {:name, "StructTreeRoot"},
        "K" => [],
        "ParentTree" => parent_tree_ref,
        "ParentTreeNextKey" => length(pages),
        "RoleMap" => %{"Document" => {:name, "Document"}, "P" => {:name, "P"}}
      })

    {document, document_element_ref} =
      Document.add_object(document, %{
        "Type" => {:name, "StructElem"},
        "S" => {:name, "Document"},
        "P" => struct_root_ref,
        "K" => []
      })

    {document, element_refs} =
      pages
      |> Enum.with_index()
      |> Enum.reduce({document, []}, fn {page_ref, index}, {current, refs} ->
        current = tag_page_contents(current, page_ref)

        {current, element_ref} =
          Document.add_object(current, %{
            "Type" => {:name, "StructElem"},
            "S" => {:name, "P"},
            "P" => document_element_ref,
            "Pg" => page_ref,
            "K" => 0
          })

        current = Document.update_object(current, page_ref, &Map.put(&1, "StructParents", index))
        {current, refs ++ [element_ref]}
      end)

    nums =
      element_refs |> Enum.with_index() |> Enum.flat_map(fn {ref, index} -> [index, [ref]] end)

    document = Document.update_object(document, parent_tree_ref, &Map.put(&1, "Nums", nums))

    document =
      Document.update_object(document, document_element_ref, &Map.put(&1, "K", element_refs))

    document =
      Document.update_object(document, struct_root_ref, &Map.put(&1, "K", [document_element_ref]))

    Document.update_object(document, document.root_reference, fn catalog ->
      catalog
      |> Map.put("StructTreeRoot", struct_root_ref)
      |> Map.put("MarkInfo", %{"Marked" => true})
      |> Map.put("Lang", language)
      |> Map.put("ViewerPreferences", %{"DisplayDocTitle" => true})
    end)
  end

  defp tag_page_contents(document, page_ref) do
    page = Document.fetch_object!(document, page_ref).value

    page["Contents"]
    |> List.wrap()
    |> Enum.reduce(document, fn
      %Reference{} = content_ref, current ->
        Document.update_object(current, content_ref, fn
          %Stream{} = stream -> %{stream | data: ["/P <</MCID 0>> BDC\n", stream.data, "\nEMC"]}
          other -> other
        end)

      _, current ->
        current
    end)
  end

  defp add_output_intent(document, options) do
    icc_option = Keyword.get(options, :icc_profile)
    data = load_icc!(icc_option)
    validate_icc!(data)
    components = icc_components(data)

    default_condition = if icc_option == :srgb, do: "sRGB IEC61966-2.1", else: "Custom RGB"
    condition = Keyword.get(options, :output_condition, default_condition)

    {document, profile_ref} =
      Document.add_object(
        document,
        Stream.new(data, dictionary: %{"N" => components}, filters: [:flate])
      )

    {document, intent_ref} =
      Document.add_object(document, %{
        "Type" => {:name, "OutputIntent"},
        "S" => {:name, "GTS_PDFA1"},
        "OutputConditionIdentifier" => condition,
        "Info" => condition,
        "DestOutputProfile" => profile_ref
      })

    Document.update_object(
      document,
      document.root_reference,
      &Map.put(&1, "OutputIntents", [intent_ref])
    )
  end

  defp add_xmp(document, [], _options), do: document

  defp add_xmp(document, profiles, options) do
    title = Keyword.get(options, :title) || metadata_title(document) || "Untitled"
    factur_x = Keyword.get(options, :factur_x)
    xmp = xmp_packet(title, profiles, factur_x)

    {document, metadata_ref} =
      Document.add_object(
        document,
        Stream.new(xmp,
          dictionary: %{"Type" => {:name, "Metadata"}, "Subtype" => {:name, "XML"}}
        )
      )

    Document.update_object(
      document,
      document.root_reference,
      &Map.put(&1, "Metadata", metadata_ref)
    )
  end

  defp xmp_packet(title, profiles, factur_x) do
    pdfa =
      cond do
        :pdf_a_3b in profiles ->
          "<pdfaid:part>3</pdfaid:part><pdfaid:conformance>B</pdfaid:conformance>"

        :pdf_a_2b in profiles ->
          "<pdfaid:part>2</pdfaid:part><pdfaid:conformance>B</pdfaid:conformance>"

        true ->
          ""
      end

    pdfua = if :pdf_ua_1 in profiles, do: "<pdfuaid:part>1</pdfuaid:part>", else: ""
    fx_fragment = factur_x_xmp_fragment(factur_x)

    """
    <?xpacket begin='' id='W5M0MpCehiHzreSzNTczkc9d'?>
    <x:xmpmeta xmlns:x='adobe:ns:meta/'><rdf:RDF xmlns:rdf='http://www.w3.org/1999/02/22-rdf-syntax-ns#'>
    <rdf:Description rdf:about='' xmlns:dc='http://purl.org/dc/elements/1.1/' xmlns:pdfaid='http://www.aiim.org/pdfa/ns/id/' xmlns:pdfuaid='http://www.aiim.org/pdfua/ns/id/'>
    <dc:title><rdf:Alt><rdf:li xml:lang='x-default'>#{xml_escape(title)}</rdf:li></rdf:Alt></dc:title>#{pdfa}#{pdfua}
    </rdf:Description>#{fx_fragment}</rdf:RDF></x:xmpmeta><?xpacket end='w'?>
    """
  end

  defp factur_x_xmp_fragment(nil), do: ""

  defp factur_x_xmp_fragment(%{
         filename: filename,
         version: version,
         conformance_level: conformance_level
       }) do
    "\n" <>
      "<rdf:Description rdf:about='' xmlns:fx='urn:factur-x:pdfa:CrossIndustryDocument:invoice:1p0#'>" <>
      "<fx:DocumentType>INVOICE</fx:DocumentType>" <>
      "<fx:DocumentFileName>#{xml_escape(filename)}</fx:DocumentFileName>" <>
      "<fx:Version>#{xml_escape(version)}</fx:Version>" <>
      "<fx:ConformanceLevel>#{xml_escape(conformance_level)}</fx:ConformanceLevel>" <>
      "</rdf:Description>\n" <>
      "<rdf:Description rdf:about='' xmlns:pdfaExtension='http://www.aiim.org/pdfa/ns/extension/' " <>
      "xmlns:pdfaSchema='http://www.aiim.org/pdfa/ns/schema#' " <>
      "xmlns:pdfaProperty='http://www.aiim.org/pdfa/ns/property#'>" <>
      "<pdfaExtension:schemas><rdf:Bag><rdf:li rdf:parseType='Resource'>" <>
      "<pdfaSchema:schema>Factur-X PDFA Extension Schema</pdfaSchema:schema>" <>
      "<pdfaSchema:namespaceURI>urn:factur-x:pdfa:CrossIndustryDocument:invoice:1p0#</pdfaSchema:namespaceURI>" <>
      "<pdfaSchema:prefix>fx</pdfaSchema:prefix>" <>
      "<pdfaSchema:property><rdf:Seq>" <>
      factur_x_property("DocumentFileName", "The name of the embedded XML document") <>
      factur_x_property(
        "DocumentType",
        "The type of the hybrid document in capital letters, e.g. INVOICE or ORDER"
      ) <>
      factur_x_property(
        "Version",
        "The actual version of the standard applying to the embedded XML document"
      ) <>
      factur_x_property(
        "ConformanceLevel",
        "The conformance level of the embedded XML document"
      ) <>
      "</rdf:Seq></pdfaSchema:property>" <>
      "</rdf:li></rdf:Bag></pdfaExtension:schemas>" <>
      "</rdf:Description>"
  end

  defp factur_x_property(name, description) do
    "<rdf:li rdf:parseType='Resource'>" <>
      "<pdfaProperty:name>#{name}</pdfaProperty:name>" <>
      "<pdfaProperty:valueType>Text</pdfaProperty:valueType>" <>
      "<pdfaProperty:category>external</pdfaProperty:category>" <>
      "<pdfaProperty:description>#{description}</pdfaProperty:description>" <>
      "</rdf:li>"
  end

  defp require_metadata(issues, document, profiles) do
    if profiles != [] and is_nil(document.info_reference),
      do: [
        issue(
          :metadata_missing,
          "conformance profiles require an information dictionary",
          "document.info"
        )
        | issues
      ],
      else: issues
  end

  defp require_xmp(issues, catalog, profiles) do
    if profiles != [] and not match?(%Reference{}, catalog["Metadata"]),
      do: [
        issue(:xmp_missing, "conformance profiles require XMP metadata", "catalog.Metadata")
        | issues
      ],
      else: issues
  end

  defp require_pdf_ua(issues, document, catalog, profiles) do
    if :pdf_ua_1 in profiles do
      mark_info = resolve_map(catalog, document, "MarkInfo")
      viewer_prefs = resolve_map(catalog, document, "ViewerPreferences")
      title = metadata_title(document)

      issues
      |> maybe_add(
        not is_binary(title) or String.trim(title) == "",
        :title_missing,
        "PDF/UA requires a document /Title",
        "document.info.Title"
      )
      |> maybe_add(
        mark_info["Marked"] != true,
        :tagging_missing,
        "PDF/UA requires MarkInfo/Marked",
        "catalog.MarkInfo"
      )
      |> maybe_add(
        not has_struct_tree_root?(catalog),
        :structure_tree_missing,
        "PDF/UA requires a structure tree",
        "catalog.StructTreeRoot"
      )
      |> maybe_add(
        not is_binary(catalog["Lang"]) or String.trim(catalog["Lang"]) == "",
        :language_missing,
        "PDF/UA requires a language",
        "catalog.Lang"
      )
      |> maybe_add(
        viewer_prefs["DisplayDocTitle"] != true,
        :display_doc_title_missing,
        "PDF/UA requires ViewerPreferences/DisplayDocTitle",
        "catalog.ViewerPreferences.DisplayDocTitle"
      )
      |> require_figure_alt_text(document, catalog)
    else
      issues
    end
  end

  defp require_figure_alt_text(issues, document, catalog) do
    case catalog["StructTreeRoot"] do
      nil ->
        issues

      struct_root ->
        {figure_issues, _seen} =
          collect_missing_figure_alt(document, struct_root, MapSet.new(), [])

        figure_issues ++ issues
    end
  end

  defp collect_missing_figure_alt(document, %Reference{} = ref, seen, acc) do
    if MapSet.member?(seen, ref) do
      {acc, seen}
    else
      seen = MapSet.put(seen, ref)

      case Graph.resolve(document, ref) do
        {:ok, value} -> collect_missing_figure_alt(document, value, seen, acc)
        {:error, _reason} -> {acc, seen}
      end
    end
  end

  defp collect_missing_figure_alt(document, %{} = node, seen, acc) do
    acc =
      if figure_element?(node) and not non_empty_pdf_string?(node["Alt"]) do
        [
          issue(
            :figure_alt_missing,
            "PDF/UA Figure structure element requires non-empty /Alt text",
            "catalog.StructTreeRoot.Figure"
          )
          | acc
        ]
      else
        acc
      end

    case Map.get(node, "K") do
      nil -> {acc, seen}
      kids -> collect_missing_figure_alt(document, kids, seen, acc)
    end
  end

  defp collect_missing_figure_alt(document, list, seen, acc) when is_list(list) do
    Enum.reduce(list, {acc, seen}, fn item, {current_acc, current_seen} ->
      collect_missing_figure_alt(document, item, current_seen, current_acc)
    end)
  end

  defp collect_missing_figure_alt(_document, _other, seen, acc), do: {acc, seen}

  defp figure_element?(%{"S" => {:name, "Figure"}}), do: true
  defp figure_element?(%{"S" => "Figure"}), do: true
  defp figure_element?(_node), do: false

  defp non_empty_pdf_string?(value) when is_binary(value) do
    value |> StringEncoding.decode() |> String.trim() != ""
  end

  defp non_empty_pdf_string?({:hex_string, bytes}) when is_binary(bytes) do
    {:hex_string, bytes} |> StringEncoding.decode() |> String.trim() != ""
  end

  defp non_empty_pdf_string?(_value), do: false

  defp has_struct_tree_root?(catalog) do
    match?(%Reference{}, catalog["StructTreeRoot"]) or is_map(catalog["StructTreeRoot"])
  end

  defp require_pdf_a(issues, document, catalog, profiles, options) do
    if Enum.any?(profiles, &(&1 in @pdf_a_profiles)) do
      issues
      |> maybe_add(
        not match?([%Reference{}], catalog["OutputIntents"]),
        :output_intent_missing,
        "PDF/A requires an ICC output intent",
        "catalog.OutputIntents"
      )
      |> maybe_add(
        not is_nil(Keyword.get(options, :security)),
        :encryption_forbidden,
        "PDF/A documents cannot be encrypted",
        "write.security"
      )
      |> maybe_add(
        missing_af_relationship?(document, catalog, profiles),
        :af_relationship_missing,
        "PDF/A-3b embedded files require /AFRelationship",
        "catalog.Names.EmbeddedFiles"
      )
    else
      issues
    end
  end

  defp missing_af_relationship?(document, catalog, profiles) do
    :pdf_a_3b in profiles and not is_nil(catalog["Names"]) and
      document
      |> Inspection.attachments()
      |> Enum.any?(&missing_af_relationship_entry?/1)
  end

  defp missing_af_relationship_entry?(%{dictionary: dict}) when is_map(dict),
    do: is_nil(dict["AFRelationship"])

  defp missing_af_relationship_entry?(_attachment), do: true

  defp ensure_struct_tree(document, catalog) do
    if has_struct_tree_root?(catalog) do
      document
    else
      build_struct_tree(document)
    end
  end

  defp build_struct_tree(document) do
    pages = page_references(document)
    {document, parent_tree_ref} = Document.add_object(document, %{"Nums" => []})

    {document, struct_root_ref} =
      Document.add_object(document, %{
        "Type" => {:name, "StructTreeRoot"},
        "K" => [],
        "ParentTree" => parent_tree_ref,
        "ParentTreeNextKey" => length(pages),
        "RoleMap" => %{"Document" => {:name, "Document"}, "P" => {:name, "P"}}
      })

    {document, document_element_ref} =
      Document.add_object(document, %{
        "Type" => {:name, "StructElem"},
        "S" => {:name, "Document"},
        "P" => struct_root_ref,
        "K" => []
      })

    {document, element_refs} =
      pages
      |> Enum.with_index()
      |> Enum.reduce({document, []}, fn {page_ref, index}, {current, refs} ->
        current = tag_page_contents(current, page_ref)

        {current, element_ref} =
          Document.add_object(current, %{
            "Type" => {:name, "StructElem"},
            "S" => {:name, "P"},
            "P" => document_element_ref,
            "Pg" => page_ref,
            "K" => 0
          })

        current = Document.update_object(current, page_ref, &Map.put(&1, "StructParents", index))
        {current, refs ++ [element_ref]}
      end)

    nums =
      element_refs |> Enum.with_index() |> Enum.flat_map(fn {ref, index} -> [index, [ref]] end)

    document
    |> Document.update_object(parent_tree_ref, &Map.put(&1, "Nums", nums))
    |> Document.update_object(document_element_ref, &Map.put(&1, "K", element_refs))
    |> Document.update_object(struct_root_ref, &Map.put(&1, "K", [document_element_ref]))
    |> Document.update_object(
      document.root_reference,
      &Map.put(&1, "StructTreeRoot", struct_root_ref)
    )
  end

  defp ensure_metadata(document, options, default_title) do
    title = validate_optional_non_empty_string!(Keyword.get(options, :title), :title)
    author = validate_optional_non_empty_string!(Keyword.get(options, :author), :author)

    case document.info_reference do
      nil ->
        meta_opts =
          [title: title || default_title]
          |> maybe_put_kw(:author, author)

        Document.put_metadata(document, Metadata.new(meta_opts))

      info_ref ->
        update_info_dictionary(document, info_ref, title, author)
    end
  end

  defp maybe_update_metadata(document, options) do
    title = validate_optional_non_empty_string!(Keyword.get(options, :title), :title)
    author = validate_optional_non_empty_string!(Keyword.get(options, :author), :author)

    cond do
      is_nil(title) and is_nil(author) ->
        document

      is_nil(document.info_reference) ->
        meta_opts =
          []
          |> maybe_put_kw(:title, title)
          |> maybe_put_kw(:author, author)

        Document.put_metadata(document, Metadata.new(meta_opts))

      true ->
        update_info_dictionary(document, document.info_reference, title, author)
    end
  end

  defp update_info_dictionary(document, _info_ref, nil, nil), do: document

  defp update_info_dictionary(document, info_ref, title, author) do
    Document.update_object(document, info_ref, fn info ->
      info
      |> maybe_put_encoded("Title", title)
      |> maybe_put_encoded("Author", author)
    end)
  end

  defp maybe_put_encoded(map, _key, nil), do: map
  defp maybe_put_encoded(map, key, value), do: Map.put(map, key, StringEncoding.auto(value))

  defp maybe_put_kw(keyword, _key, nil), do: keyword
  defp maybe_put_kw(keyword, key, value), do: Keyword.put(keyword, key, value)

  defp maybe_put_lang(document, nil), do: document

  defp maybe_put_lang(document, lang) do
    lang = validate_non_empty_string!(lang, :lang)
    Document.update_object(document, document.root_reference, &Map.put(&1, "Lang", lang))
  end

  defp resolve_pdf_ua_lang!(options, catalog) do
    lang =
      cond do
        Keyword.has_key?(options, :lang) -> Keyword.fetch!(options, :lang)
        Keyword.has_key?(options, :language) -> Keyword.fetch!(options, :language)
        is_binary(catalog["Lang"]) and String.trim(catalog["Lang"]) != "" -> catalog["Lang"]
        true -> "en"
      end

    validate_non_empty_string!(lang, :lang)
  end

  defp existing_pdf_a_profiles(document, catalog) do
    case Graph.resolve(document, catalog["Metadata"]) do
      {:ok, %Stream{data: data}} ->
        text = IO.iodata_to_binary(data)

        cond do
          String.contains?(text, "<pdfaid:part>3</pdfaid:part>") -> [:pdf_a_3b]
          String.contains?(text, "<pdfaid:part>2</pdfaid:part>") -> [:pdf_a_2b]
          true -> []
        end

      _ ->
        []
    end
  end

  defp resolve_map(catalog, document, key) do
    case Graph.resolve(document, catalog[key]) do
      {:ok, value} when is_map(value) and not is_struct(value) -> value
      _ -> %{}
    end
  end

  defp assert_valid!(document, options) do
    case validate(document, options) do
      {:ok, _report} -> document
      {:error, issues} -> raise ArgumentError, format_issues(issues)
    end
  end

  defp extract_profiles(options) do
    single = options |> Keyword.get(:profile) |> List.wrap()
    multiple = options |> Keyword.get(:profiles, []) |> List.wrap()
    Enum.uniq(single ++ multiple)
  end

  defp validate_option_keys!(options, allowed_keys, label) do
    case Keyword.keys(options) -- allowed_keys do
      [] ->
        :ok

      unknown ->
        raise ArgumentError, "unsupported #{label} options: #{inspect(unknown)}"
    end
  end

  defp validate_factur_x_level!(level) do
    case Map.fetch(@factur_x_levels, level) do
      {:ok, label} ->
        label

      :error ->
        raise ArgumentError,
              "invalid Factur-X conformance level: #{inspect(level)}, " <>
                "expected one of #{inspect(Map.keys(@factur_x_levels))}"
    end
  end

  defp validate_factur_x_relationship!(relationship) do
    if relationship in @factur_x_relationships do
      relationship
    else
      raise ArgumentError,
            "invalid Factur-X relationship: #{inspect(relationship)}, " <>
              "expected one of #{inspect(@factur_x_relationships)}"
    end
  end

  defp validate_non_empty_string!(value, key) when is_binary(value) do
    if String.trim(value) != "" do
      value
    else
      raise ArgumentError, "option #{inspect(key)} must be a non-empty string"
    end
  end

  defp validate_non_empty_string!(value, key) do
    raise ArgumentError,
          "option #{inspect(key)} must be a non-empty string, got: #{inspect(value)}"
  end

  defp validate_optional_non_empty_string!(nil, _key), do: nil
  defp validate_optional_non_empty_string!(value, key), do: validate_non_empty_string!(value, key)

  defp validate_string!(value, _key) when is_binary(value), do: value

  defp validate_string!(value, key) do
    raise ArgumentError, "option #{inspect(key)} must be a string, got: #{inspect(value)}"
  end

  defp metadata_title(%Document{info_reference: nil}), do: nil

  defp metadata_title(document) do
    case Document.fetch_object!(document, document.info_reference).value["Title"] do
      nil -> nil
      value -> StringEncoding.decode(value)
    end
  end

  defp load_icc!(nil), do: raise(ArgumentError, "PDF/A requires :icc_profile binary or path")
  defp load_icc!(:srgb), do: default_srgb_icc()

  defp load_icc!(data) when is_binary(data) do
    if File.regular?(data), do: File.read!(data), else: data
  end

  defp srgb_icc_path do
    candidate = Application.app_dir(:paper_forge, "priv/icc/srgb.icc")
    if File.regular?(candidate), do: candidate, else: fallback_srgb_icc_path()
  rescue
    ArgumentError -> fallback_srgb_icc_path()
  end

  defp fallback_srgb_icc_path do
    Path.expand("../../../priv/icc/srgb.icc", __DIR__)
  end

  defp validate_icc!(data) when byte_size(data) >= 128 do
    if binary_part(data, 36, 4) != "acsp",
      do: raise(ArgumentError, "invalid ICC profile signature")

    data
  end

  defp validate_icc!(_data),
    do: raise(ArgumentError, "ICC profile must contain a complete 128-byte header")

  defp icc_components(data) do
    case binary_part(data, 16, 4) do
      "GRAY" -> 1
      "RGB " -> 3
      "CMYK" -> 4
      color_space -> raise ArgumentError, "unsupported ICC color space: #{inspect(color_space)}"
    end
  end

  defp validate_profiles!(profiles) do
    case profiles -- @profiles do
      [] -> :ok
      unknown -> raise ArgumentError, "unsupported compliance profiles: #{inspect(unknown)}"
    end
  end

  defp page_references(document),
    do: Document.fetch_object!(document, document.pages_reference).value["Kids"]

  defp issue(code, message, path), do: %{code: code, message: message, path: path}
  defp maybe_add(issues, true, code, message, path), do: [issue(code, message, path) | issues]
  defp maybe_add(issues, false, _code, _message, _path), do: issues

  defp format_issues(issues),
    do: "PDF conformance failed: " <> Enum.map_join(issues, "; ", &"#{&1.path}: #{&1.message}")

  defp xml_escape(value),
    do:
      value
      |> String.replace("&", "&amp;")
      |> String.replace("<", "&lt;")
      |> String.replace(">", "&gt;")
end
