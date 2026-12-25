defmodule PaperForge.Document do
  @moduledoc """
  Represents a PDF document and manages its indirect objects.

  The document maintains the page tree, catalog, fonts, images,
  metadata, compression configuration, and indirect-object numbering.
  """

  alias PaperForge.Cache
  alias PaperForge.Compression
  alias PaperForge.Document.Objects, as: DocumentObjects
  alias PaperForge.Font
  alias PaperForge.FontError
  alias PaperForge.FontRegistry
  alias PaperForge.Fonts.Builtin
  alias PaperForge.Fonts.Subsetter
  alias PaperForge.Fonts.TrueType
  alias PaperForge.Image
  alias PaperForge.ImageRegistry
  alias PaperForge.Images.JPEG
  alias PaperForge.Images.PNG
  alias PaperForge.Images.WebP
  alias PaperForge.Metadata
  alias PaperForge.Object
  alias PaperForge.PDF.{Graph, Inspection}
  alias PaperForge.PerformanceCache
  alias PaperForge.Reference
  alias PaperForge.Runtime.Limits
  alias PaperForge.Stream
  alias PaperForge.Theme

  @pages_object_id 1
  @catalog_object_id 2
  @first_dynamic_object_id 3
  @default_compression true
  @default_compression_level 6
  @default_pdf_version "1.7"
  @font_option_unset :__paper_forge_font_option_unset__
  @supported_options MapSet.new([
                       :compress,
                       :compression_level,
                       :pdf_version,
                       :default_font,
                       :limits,
                       :theme
                     ])
  @supported_pdf_versions MapSet.new([
                            "1.0",
                            "1.1",
                            "1.2",
                            "1.3",
                            "1.4",
                            "1.5",
                            "1.6",
                            "1.7",
                            "2.0"
                          ])

  defstruct source_info: %{},
            objects: %{},
            form_appearance_options: %{},
            next_object_id: @first_dynamic_object_id,
            root_reference: nil,
            pages_reference: nil,
            info_reference: nil,
            pdf_version: @default_pdf_version,
            font_registry: nil,
            font_families: %{},
            font_fallbacks: %{},
            font_program_registry: %{},
            font_source_data: %{},
            font_parsed_data: %{},
            font_compressed_cid_maps: %{},
            default_font: :helvetica,
            page_templates: %{},
            styles: %{},
            components: %{},
            theme: nil,
            image_registry: nil,
            compress: @default_compression,
            compression_level: @default_compression_level,
            limits: %{
              max_objects: 500_000,
              max_uncompressed_stream_bytes: 50_000_000,
              max_recursion_depth: 100
            },
            named_destinations: %{},
            outlines_reference: nil,
            last_outline_reference: nil,
            outline_count: 0

  @type t :: %__MODULE__{
          source_info: map(),
          objects: %{optional(pos_integer()) => Object.t()},
          form_appearance_options: %{optional(pos_integer()) => keyword()},
          next_object_id: pos_integer(),
          root_reference: Reference.t(),
          pages_reference: Reference.t(),
          info_reference: Reference.t() | nil,
          pdf_version: binary(),
          font_registry: FontRegistry.t(),
          font_families: %{optional(atom()) => %{optional(atom()) => atom()}},
          font_fallbacks: %{optional(atom()) => [atom()]},
          font_program_registry: %{optional(binary()) => Reference.t()},
          font_source_data: %{optional(atom()) => binary()},
          font_parsed_data: %{optional(atom()) => TrueType.t()},
          font_compressed_cid_maps: %{optional(atom()) => binary()},
          default_font: atom(),
          page_templates: %{optional(atom() | binary()) => keyword()},
          styles: %{optional(atom() | binary()) => keyword()},
          components: %{optional(atom()) => function()},
          theme: Theme.t() | nil,
          image_registry: ImageRegistry.t(),
          compress: boolean(),
          compression_level: 0..9,
          limits: %{
            max_objects: pos_integer(),
            max_uncompressed_stream_bytes: pos_integer(),
            max_recursion_depth: pos_integer()
          },
          named_destinations: %{optional(binary()) => list()},
          outlines_reference: Reference.t() | nil,
          last_outline_reference: Reference.t() | nil,
          outline_count: non_neg_integer()
        }

  @doc """
  Creates a new PDF document.

  The initial objects are the page tree and catalog. Fonts are
  registered on demand when pages are compiled.

  ## Options

  - `:compress` — enables Flate compression. Defaults to `true`.
  - `:compression_level` — Flate compression level (`0..9`). Defaults to `6`.
  - `:pdf_version` — PDF header version. Defaults to `"1.7"`.
  - `:default_font` — default font key for text operations. Defaults to
    `:helvetica`.
  - `:limits` — writer limits for object count, source stream bytes, and nested
    PDF values. Defaults are 500,000 objects, 50 MB of source stream data, and
    100 nested values.
  - `:theme` — optional `PaperForge.Theme` struct or built-in preset name
    (`:corporate`, `:minimal`, `:editorial`, `:technical`, `:invoice`). Defaults
    to `nil`.
  """
  @spec new(keyword()) :: t()
  def new(options \\ []) when is_list(options) do
    validate_options!(options)

    compress =
      options
      |> Keyword.get(:compress, @default_compression)
      |> validate_compression!()

    compression_level =
      options
      |> Keyword.get(:compression_level, @default_compression_level)
      |> validate_compression_level!()

    pdf_version =
      options
      |> Keyword.get(:pdf_version, @default_pdf_version)
      |> validate_pdf_version!()

    default_font =
      options
      |> Keyword.get(:default_font, :helvetica)
      |> validate_font_key!(:default_font)

    limits = options |> Keyword.get(:limits, %{}) |> Limits.normalize()
    theme = options |> Keyword.get(:theme) |> resolve_theme!()

    pages_reference = Reference.new(@pages_object_id)
    catalog_reference = Reference.new(@catalog_object_id)

    pages_object =
      Object.new(
        @pages_object_id,
        %{
          "Type" => {:name, "Pages"},
          "Kids" => [],
          "Count" => 0
        }
      )

    catalog_object =
      Object.new(
        @catalog_object_id,
        %{
          "Type" => {:name, "Catalog"},
          "Pages" => pages_reference
        }
      )

    %__MODULE__{
      objects: %{
        @pages_object_id => pages_object,
        @catalog_object_id => catalog_object
      },
      next_object_id: @first_dynamic_object_id,
      root_reference: catalog_reference,
      pages_reference: pages_reference,
      info_reference: nil,
      pdf_version: pdf_version,
      font_registry: FontRegistry.new(),
      font_families: %{},
      font_fallbacks: %{},
      font_program_registry: %{},
      font_source_data: %{},
      font_parsed_data: %{},
      font_compressed_cid_maps: %{},
      default_font: default_font,
      page_templates: %{},
      styles: %{},
      components: %{},
      theme: theme,
      image_registry: ImageRegistry.new(),
      compress: compress,
      compression_level: compression_level,
      limits: limits,
      named_destinations: %{},
      outlines_reference: nil,
      last_outline_reference: nil,
      outline_count: 0
    }
  end

  @doc """
  Sets the document default font key.
  """
  @spec default_font(t(), atom()) :: t()
  def default_font(%__MODULE__{} = document, font_key)
      when is_atom(font_key) do
    %{document | default_font: font_key}
  end

  @doc "Registers fallback font keys for text that a primary TrueType font cannot render."
  @spec font_fallback(t(), atom(), [atom()]) :: t()
  def font_fallback(%__MODULE__{} = document, primary_font, fallbacks)
      when is_atom(primary_font) and is_list(fallbacks) do
    unless Enum.all?(fallbacks, &is_atom/1) do
      raise ArgumentError, "font fallbacks must be font keys"
    end

    %{document | font_fallbacks: Map.put(document.font_fallbacks, primary_font, fallbacks)}
  end

  @doc """
  Registers a reusable page template.
  """
  @spec page_template(t(), atom() | binary(), keyword()) :: t()
  def page_template(%__MODULE__{} = document, template_name, options)
      when (is_atom(template_name) or is_binary(template_name)) and is_list(options) do
    %{document | page_templates: Map.put(document.page_templates, template_name, options)}
  end

  @doc "Registers a named document style used by `PaperForge.Flow` blocks."
  @spec style(t(), atom() | binary(), keyword()) :: t()
  def style(%__MODULE__{} = document, style_name, options)
      when (is_atom(style_name) or is_binary(style_name)) and is_list(options) do
    %{document | styles: Map.put(document.styles, style_name, options)}
  end

  @doc "Registers a reusable flow component receiving an assigns map."
  @spec component(t(), atom(), (map() -> PaperForge.Flow.t())) :: t()
  def component(%__MODULE__{} = document, component_name, renderer)
      when is_atom(component_name) and is_function(renderer, 1) do
    %{document | components: Map.put(document.components, component_name, renderer)}
  end

  @doc """
  Sets the document theme from a `PaperForge.Theme` struct, built-in preset name, or `nil`.
  """
  @spec set_theme(t(), Theme.t() | atom() | binary() | nil) :: t()
  def set_theme(%__MODULE__{} = document, theme) do
    %{document | theme: resolve_theme!(theme)}
  end

  @doc "Embeds a file in the PDF and associates it with the document catalog."
  @spec attach(t(), binary(), binary(), keyword()) :: t()
  def attach(%__MODULE__{} = document, filename, data, options \\ [])
      when is_binary(filename) and byte_size(filename) > 0 and is_binary(data) do
    relationship = attachment_relationship(Keyword.get(options, :relationship))

    stream =
      Stream.new(data,
        dictionary: %{
          "Type" => {:name, "EmbeddedFile"},
          "Subtype" =>
            {:name,
             Keyword.get(
               options,
               :mime_type,
               Keyword.get(options, :mime, "application/octet-stream")
             )}
        },
        filters: [:flate]
      )

    {document, stream_reference} = add_object(document, stream)

    file_spec =
      %{
        "Type" => {:name, "Filespec"},
        "F" => PaperForge.StringEncoding.auto(filename),
        "UF" => PaperForge.StringEncoding.utf16be_hex(filename),
        "Desc" => PaperForge.StringEncoding.auto(Keyword.get(options, :description, filename)),
        "EF" => %{"F" => stream_reference, "UF" => stream_reference}
      }
      |> maybe_put_relationship(relationship)

    {document, file_reference} = add_object(document, file_spec)

    existing =
      Enum.flat_map(Inspection.attachments(document), fn attachment ->
        [PaperForge.StringEncoding.auto(attachment.name), attachment.reference]
      end)

    update_object(document, document.root_reference, fn catalog ->
      names = Graph.resolve!(document, catalog["Names"]) || %{}

      catalog
      |> Map.put(
        "Names",
        Map.put(names, "EmbeddedFiles", %{
          "Names" =>
            (existing ++ [PaperForge.StringEncoding.auto(filename), file_reference])
            |> Enum.chunk_every(2)
            |> Enum.sort_by(&embedded_file_sort_key/1)
            |> List.flatten()
        })
      )
      |> maybe_put_af_array(document, file_reference, relationship)
    end)
  end

  defp attachment_relationship(nil), do: nil
  defp attachment_relationship(:data), do: {:name, "Data"}
  defp attachment_relationship(:source), do: {:name, "Source"}
  defp attachment_relationship(:alternative), do: {:name, "Alternative"}
  defp attachment_relationship(:supplement), do: {:name, "Supplement"}
  defp attachment_relationship(:unspecified), do: {:name, "Unspecified"}

  defp attachment_relationship(other) do
    raise ArgumentError, "invalid attachment relationship: #{inspect(other)}"
  end

  defp maybe_put_relationship(file_spec, nil), do: file_spec

  defp maybe_put_relationship(file_spec, relationship) do
    Map.put(file_spec, "AFRelationship", relationship)
  end

  defp maybe_put_af_array(catalog, _document, _file_reference, nil), do: catalog

  defp maybe_put_af_array(catalog, document, file_reference, _relationship) do
    Map.update(
      catalog,
      "AF",
      [file_reference],
      &((Graph.resolve!(document, &1) || []) ++ [file_reference])
    )
  end

  defp embedded_file_sort_key([{:hex_string, bytes}, _]), do: bytes
  defp embedded_file_sort_key([bytes, _]), do: bytes

  @doc """
  Fetches a page template.
  """
  @spec fetch_page_template(t(), atom() | binary()) :: {:ok, keyword()} | :error
  def fetch_page_template(%__MODULE__{} = document, template_name)
      when is_atom(template_name) or is_binary(template_name) do
    Map.fetch(document.page_templates, template_name)
  end

  @doc "Resolves a page template and all of its `:extends` ancestors."
  @spec resolve_page_template(t(), atom() | binary()) ::
          {:ok, keyword()} | :error | {:error, :cycle}
  def resolve_page_template(%__MODULE__{} = document, template_name)
      when is_atom(template_name) or is_binary(template_name) do
    resolve_page_template(document.page_templates, template_name, MapSet.new())
  end

  defp resolve_page_template(templates, name, seen) do
    cond do
      MapSet.member?(seen, name) ->
        {:error, :cycle}

      not Map.has_key?(templates, name) ->
        :error

      true ->
        options = Map.fetch!(templates, name)
        merge_parent_template(templates, options, name, seen)
    end
  end

  defp merge_parent_template(templates, options, name, seen) do
    case Keyword.get(options, :extends) do
      nil ->
        {:ok, Keyword.delete(options, :extends)}

      parent ->
        with {:ok, inherited} <- resolve_page_template(templates, parent, MapSet.put(seen, name)) do
          {:ok, Keyword.merge(inherited, Keyword.delete(options, :extends))}
        end
    end
  end

  @doc """
  Registers a TrueType font family.

  Supported variants are `:regular`, `:bold`, `:italic`, and
  `:bold_italic`. Each variant accepts the same options as
  `register_font/3`, usually `path: "Font.ttf"` or `data: binary`.
  """
  @spec register_font_family(t(), atom(), keyword()) :: t()
  def register_font_family(%__MODULE__{} = document, family_key, variants)
      when is_atom(family_key) and is_list(variants) do
    if variants == [] do
      raise FontError, :invalid_font
    end

    Enum.reduce(
      variants,
      document,
      fn {variant, font_options}, current_document ->
        validate_font_variant!(variant)

        font_key =
          family_font_key(family_key, variant)

        current_document
        |> register_font(font_key, List.wrap(font_options))
        |> put_font_family_variant(family_key, variant, font_key)
      end
    )
  end

  @doc """
  Resolves the font key for text options, including default fonts and
  registered font-family variants.
  """
  @spec resolve_font_key(t(), keyword()) :: atom()
  def resolve_font_key(%__MODULE__{font_families: families, default_font: default_font}, [])
      when map_size(families) == 0 do
    default_font
  end

  def resolve_font_key(%__MODULE__{font_families: families, default_font: default_font}, options)
      when map_size(families) == 0 and is_list(options) do
    resolve_builtin_font_options(
      options,
      @font_option_unset,
      @font_option_unset,
      @font_option_unset,
      default_font
    )
  end

  def resolve_font_key(%__MODULE__{} = document, options)
      when is_list(options) do
    {font_key, weight, style} =
      extract_font_options(
        options,
        @font_option_unset,
        @font_option_unset,
        @font_option_unset,
        document.default_font
      )

    case Map.fetch(document.font_families, font_key) do
      {:ok, variants} ->
        variant = font_variant(weight, style)

        Map.get(
          variants,
          variant,
          Map.fetch!(variants, :regular)
        )

      :error ->
        builtin_font_variant(font_key, weight, style)
    end
  end

  @doc "Resolves a font for an entire text run, applying registered fallbacks when needed."
  @spec resolve_text_font_key(t(), keyword(), binary()) :: atom()
  def resolve_text_font_key(
        %__MODULE__{
          font_families: families,
          font_fallbacks: fallbacks,
          default_font: default_font
        },
        [],
        text
      )
      when map_size(families) == 0 and map_size(fallbacks) == 0 and is_binary(text) do
    default_font
  end

  def resolve_text_font_key(
        %__MODULE__{
          font_families: families,
          font_fallbacks: fallbacks,
          default_font: default_font
        },
        options,
        text
      )
      when map_size(families) == 0 and map_size(fallbacks) == 0 and is_list(options) and
             is_binary(text) do
    resolve_builtin_font_options(
      options,
      @font_option_unset,
      @font_option_unset,
      @font_option_unset,
      default_font
    )
  end

  def resolve_text_font_key(%__MODULE__{font_fallbacks: fallbacks} = document, options, text)
      when map_size(fallbacks) == 0 and is_list(options) and is_binary(text) do
    resolve_font_key(document, options)
  end

  def resolve_text_font_key(%__MODULE__{} = document, options, text)
      when is_list(options) and is_binary(text) do
    primary = resolve_font_key(document, options)

    case document.font_fallbacks do
      %{^primary => [_ | _] = fallbacks} ->
        [primary | fallbacks]
        |> Enum.find(primary, &font_supports_text?(document, &1, text))

      _ ->
        primary
    end
  end

  defp resolve_builtin_font_options(
         [],
         @font_option_unset,
         @font_option_unset,
         @font_option_unset,
         default_font
       ),
       do: default_font

  defp resolve_builtin_font_options(
         [],
         font,
         @font_option_unset,
         @font_option_unset,
         _default_font
       ),
       do: font

  defp resolve_builtin_font_options([], font, weight, style, default_font) do
    builtin_font_variant(
      unset_default(font, default_font),
      unset_default(weight, :regular),
      unset_default(style, :regular)
    )
  end

  defp resolve_builtin_font_options(_rest, font, weight, style, _default_font)
       when font != @font_option_unset and weight != @font_option_unset and
              style != @font_option_unset do
    builtin_font_variant(font, weight, style)
  end

  defp resolve_builtin_font_options(
         [{:font, value} | rest],
         @font_option_unset,
         weight,
         style,
         default_font
       ) do
    resolve_builtin_font_options(rest, value, weight, style, default_font)
  end

  defp resolve_builtin_font_options(
         [{:weight, value} | rest],
         font,
         @font_option_unset,
         style,
         default_font
       ) do
    resolve_builtin_font_options(rest, font, value, style, default_font)
  end

  defp resolve_builtin_font_options(
         [{:style, value} | rest],
         font,
         weight,
         @font_option_unset,
         default_font
       ) do
    resolve_builtin_font_options(rest, font, weight, value, default_font)
  end

  defp resolve_builtin_font_options([_other | rest], font, weight, style, default_font) do
    resolve_builtin_font_options(rest, font, weight, style, default_font)
  end

  defp extract_font_options([], font, weight, style, default_font) do
    {
      unset_default(font, default_font),
      unset_default(weight, :regular),
      unset_default(style, :regular)
    }
  end

  defp extract_font_options(_rest, font, weight, style, _default_font)
       when font != @font_option_unset and weight != @font_option_unset and
              style != @font_option_unset do
    {font, weight, style}
  end

  defp extract_font_options(
         [{:font, value} | rest],
         @font_option_unset,
         weight,
         style,
         default_font
       ) do
    extract_font_options(rest, value, weight, style, default_font)
  end

  defp extract_font_options(
         [{:weight, value} | rest],
         font,
         @font_option_unset,
         style,
         default_font
       ) do
    extract_font_options(rest, font, value, style, default_font)
  end

  defp extract_font_options(
         [{:style, value} | rest],
         font,
         weight,
         @font_option_unset,
         default_font
       ) do
    extract_font_options(rest, font, weight, value, default_font)
  end

  defp extract_font_options([_other | rest], font, weight, style, default_font) do
    extract_font_options(rest, font, weight, style, default_font)
  end

  defp unset_default(@font_option_unset, default), do: default
  defp unset_default(value, _default), do: value

  defp font_supports_text?(
         %__MODULE__{font_registry: %FontRegistry{fonts: fonts}},
         font_key,
         text
       ) do
    case fonts do
      %{^font_key => %Font{kind: :truetype} = font} ->
        true_type_supports_text?(text, font)

      %{^font_key => %Font{kind: :builtin}} ->
        true

      _ ->
        false
    end
  end

  defp true_type_supports_text?(<<>>, _font), do: true

  defp true_type_supports_text?(<<codepoint::utf8, rest::binary>>, font) do
    if codepoint in [?\n, ?\r] or match?({:ok, _}, TrueType.glyph_id(font, codepoint)) do
      true_type_supports_text?(rest, font)
    else
      false
    end
  end

  @doc """
  Adds a new indirect object.
  """
  @spec add_object(t(), term()) :: {t(), Reference.t()}
  def add_object(
        %__MODULE__{} = document,
        value
      ),
      do: DocumentObjects.add(document, value)

  @doc """
  Updates an existing indirect object.
  """
  @spec update_object(
          t(),
          Reference.t(),
          (term() -> term())
        ) :: t()
  def update_object(
        %__MODULE__{} = document,
        %Reference{} = reference,
        update_function
      )
      when is_function(update_function, 1),
      do: DocumentObjects.update(document, reference, update_function)

  @doc """
  Adds a page reference to the page tree.
  """
  @spec append_page(t(), Reference.t()) :: t()
  def append_page(
        %__MODULE__{} = document,
        %Reference{} = page_reference
      ),
      do: DocumentObjects.append_page(document, page_reference)

  @doc """
  Adds or replaces a named destination in the PDF catalog.
  """
  @spec add_named_destination(t(), binary() | atom(), Reference.t(), keyword()) :: t()
  def add_named_destination(
        %__MODULE__{} = document,
        name,
        %Reference{} = page_reference,
        options \\ []
      ) do
    name =
      normalize_destination_name(name)

    destination =
      [
        page_reference,
        {:name, "XYZ"},
        Keyword.get(options, :x),
        Keyword.get(options, :y),
        Keyword.get(options, :zoom)
      ]

    document = %{
      document
      | named_destinations:
          Map.put(
            document.named_destinations,
            name,
            destination
          )
    }

    update_catalog_names(document)
  end

  defp encode_outline_title(title) do
    if String.match?(title, ~r/\A[\x00-\x7F]*\z/),
      do: title,
      else: PaperForge.StringEncoding.utf16be_hex(title)
  end

  @doc """
  Adds a PDF outline/bookmark item that points to a page.
  """
  @spec add_outline(t(), binary(), Reference.t(), keyword()) :: t()
  def add_outline(%__MODULE__{} = document, title, %Reference{} = page_reference, options \\ [])
      when is_binary(title) do
    {document, outlines_reference} =
      ensure_outlines(document)

    destination = [
      page_reference,
      {:name, "XYZ"},
      Keyword.get(options, :x),
      Keyword.get(options, :y),
      Keyword.get(options, :zoom)
    ]

    item_dictionary =
      %{
        "Title" => encode_outline_title(title),
        "Parent" => outlines_reference,
        "Dest" => destination
      }
      |> maybe_put_previous_outline(document.last_outline_reference)

    {document, item_reference} =
      add_object(
        document,
        item_dictionary
      )

    document =
      case document.last_outline_reference do
        nil ->
          document

        previous_reference ->
          update_object(
            document,
            previous_reference,
            &Map.put(&1, "Next", item_reference)
          )
      end

    document =
      update_object(
        document,
        outlines_reference,
        fn outlines ->
          outlines
          |> Map.put_new("First", item_reference)
          |> Map.put("Last", item_reference)
          |> Map.put("Count", document.outline_count + 1)
        end
      )

    %{
      document
      | outlines_reference: outlines_reference,
        last_outline_reference: item_reference,
        outline_count: document.outline_count + 1
    }
  end

  @doc """
  Registers and reuses a standard PDF font.
  """
  @spec register_font(t(), atom()) :: {t(), Font.t()}
  def register_font(
        %__MODULE__{font_registry: %FontRegistry{fonts: fonts}} = document,
        font_key
      )
      when is_atom(font_key) do
    case fonts do
      %{^font_key => font} ->
        {document, font}

      _ ->
        if Builtin.valid?(font_key) do
          create_and_register_font(document, font_key)
        else
          raise FontError, {:font_not_registered, font_key}
        end
    end
  end

  @doc """
  Records Unicode text used by an embedded TrueType font.

  PaperForge keeps the embedded font file intact, but subsets the PDF
  width array and `/ToUnicode` map to the glyphs that have actually
  been used so far.
  """
  @spec use_font_text(t(), atom(), binary()) :: {t(), Font.t()}
  def use_font_text(
        %__MODULE__{font_registry: %FontRegistry{fonts: fonts}} = document,
        font_key,
        text
      )
      when is_atom(font_key) and is_binary(text) do
    case fonts do
      %{^font_key => %Font{kind: :builtin} = font} ->
        {document, font}

      %{^font_key => %Font{kind: :truetype} = font} ->
        use_true_type_font_text(document, font_key, font, text)

      _ ->
        raise ArgumentError, "font #{inspect(font_key)} has not been registered"
    end
  end

  defp use_true_type_font_text(document, font_key, font, text) do
    case collect_used_glyphs(text, font, font_key, font.used_glyphs, false) do
      {_used_glyphs, false} ->
        # Repeated text is common in tables and page templates. The subset,
        # widths, and ToUnicode map are already current in this case.
        {document, font}

      {used_glyphs, true} ->
        font = %{font | used_glyphs: used_glyphs}

        document =
          document
          |> put_font(font)
          |> maybe_update_true_type_subset(font)

        {document, font}
    end
  end

  defp collect_used_glyphs(<<>>, _font, _font_key, used_glyphs, changed?) do
    {used_glyphs, changed?}
  end

  defp collect_used_glyphs(<<codepoint, rest::binary>>, font, font_key, used_glyphs, changed?)
       when codepoint in [?\n, ?\r] do
    collect_used_glyphs(rest, font, font_key, used_glyphs, changed?)
  end

  defp collect_used_glyphs(
         <<codepoint::utf8, rest::binary>>,
         font,
         font_key,
         used_glyphs,
         changed?
       ) do
    case TrueType.glyph_id(font, codepoint) do
      {:ok, glyph_id} ->
        {next_used, next_changed?} = record_glyph(used_glyphs, glyph_id, changed?)
        collect_used_glyphs(rest, font, font_key, next_used, next_changed?)

      :error ->
        raise FontError, {:missing_glyph, font_key, codepoint}
    end
  end

  defp record_glyph(used_glyphs, glyph_id, changed?) do
    if MapSet.member?(used_glyphs, glyph_id) do
      {used_glyphs, changed?}
    else
      {MapSet.put(used_glyphs, glyph_id), true}
    end
  end

  @doc """
  Registers and reuses an embedded TrueType or OpenType CFF font.
  """
  @spec register_font(t(), atom(), keyword()) :: t()
  def register_font(
        %__MODULE__{font_registry: %FontRegistry{fonts: fonts}} = document,
        font_key,
        options
      )
      when is_atom(font_key) and is_list(options) do
    case fonts do
      %{^font_key => _font} ->
        document

      _ ->
        create_and_register_true_type_font(
          document,
          font_key,
          options
        )
    end
  end

  @doc false
  @spec register_parsed_font(t(), atom(), map(), keyword()) :: t()
  def register_parsed_font(
        %__MODULE__{font_registry: %FontRegistry{fonts: fonts}} = document,
        font_key,
        parsed_font,
        options \\ []
      )
      when is_atom(font_key) and is_map(parsed_font) and is_list(options) do
    case fonts do
      %{^font_key => _font} ->
        document

      _ ->
        subset = validate_subset_option!(options)
        data = Map.get(parsed_font, :data) || Map.get(parsed_font, :cff_data) || <<>>
        font_hash = Map.get(parsed_font, :data_hash) || :crypto.hash(:sha256, data)
        entry = build_cached_font_entry_from_parsed(data, font_hash, parsed_font)
        embed_parsed_font(document, font_key, subset, entry)
    end
  end

  @doc """
  Registers and deduplicates a JPEG image.
  """
  @spec register_jpeg(t(), binary()) :: {t(), Image.t()}
  def register_jpeg(
        %__MODULE__{} = document,
        jpeg_data
      )
      when is_binary(jpeg_data) do
    validate_jpeg_data!(jpeg_data)

    hash = Image.hash(jpeg_data)

    case ImageRegistry.fetch(document.image_registry, hash) do
      {:ok, image} ->
        {document, image}

      :error ->
        create_and_register_jpeg(
          document,
          hash,
          jpeg_data
        )
    end
  end

  @doc """
  Registers and deduplicates a supported image.

  JPEG, PNG, and lossless WebP (`VP8L`) binaries are supported.
  """
  @spec register_image(t(), binary()) :: {t(), Image.t()}
  def register_image(
        %__MODULE__{} = document,
        image_data
      )
      when is_binary(image_data) do
    cond do
      JPEG.jpeg?(image_data) ->
        register_jpeg(
          document,
          image_data
        )

      PNG.png?(image_data) ->
        register_png(
          document,
          image_data
        )

      WebP.webp?(image_data) ->
        register_webp(
          document,
          image_data
        )

      true ->
        raise ArgumentError,
              "image data is not a valid JPEG or PNG (or WebP) binary"
    end
  end

  @doc """
  Adds a metadata information dictionary.
  """
  @spec put_metadata(t(), Metadata.t()) :: t()
  def put_metadata(
        %__MODULE__{} = document,
        %Metadata{} = metadata
      ) do
    {document, info_reference} =
      add_object(
        document,
        Metadata.to_dictionary(metadata)
      )

    %{document | info_reference: info_reference}
  end

  @doc false
  @spec finalize_fonts(t()) :: t()
  def finalize_fonts(%__MODULE__{} = document) do
    document.font_registry
    |> FontRegistry.all()
    |> Enum.reduce(document, &finalize_font/2)
  end

  defp finalize_font(%Font{kind: :truetype} = font, document) do
    document
    |> finalize_true_type_cid_map(font)
    |> finalize_true_type_subset(font)
  end

  defp finalize_font(_font, document), do: document

  defp finalize_true_type_cid_map(
         %__MODULE__{compression_level: 6} = document,
         %Font{key: font_key, cid_map_reference: %Reference{} = cid_map_ref}
       ) do
    case Map.fetch(document.font_compressed_cid_maps, font_key) do
      {:ok, compressed_cid_map} ->
        update_object(document, cid_map_ref, fn %Stream{} = stream ->
          %{
            stream
            | data: compressed_cid_map,
              filters: [],
              dictionary: Map.put(stream.dictionary, "Filter", {:name, "FlateDecode"})
          }
        end)

      :error ->
        document
    end
  end

  defp finalize_true_type_cid_map(document, _font), do: document

  defp finalize_true_type_subset(document, %Font{used_glyphs: used_glyphs} = font) do
    if Cache.active?() and MapSet.size(used_glyphs) > 0 do
      apply_cached_true_type_subset(document, font)
    else
      document
    end
  end

  defp apply_cached_true_type_subset(document, font) do
    source_data = Map.fetch!(document.font_source_data, font.key)
    source_hash = font_source_hash(font, source_data)
    level = document.compression_level

    glyph_signature =
      font.used_glyphs
      |> MapSet.to_list()
      |> Enum.sort()

    gid_binary = IO.iodata_to_binary(for gid <- glyph_signature, do: <<gid::16-big>>)
    cache_key = {source_hash, font.subset, level, gid_binary}

    {widths, compressed_to_unicode, subset_entry} =
      Cache.fetch(:subset, cache_key, fn ->
        compute_cached_true_type_subset(document, font, source_data, glyph_signature, level)
      end)

    document
    |> maybe_apply_cached_font_program(font, subset_entry)
    |> update_object(font.cid_font_reference, &Map.put(&1, "W", widths))
    |> update_object(font.to_unicode_reference, fn %Stream{} = stream ->
      %{
        stream
        | data: compressed_to_unicode,
          filters: [],
          dictionary: Map.put(stream.dictionary, "Filter", {:name, "FlateDecode"})
      }
    end)
  end

  defp compute_cached_true_type_subset(document, font, source_data, glyph_signature, level) do
    widths = true_type_widths(font, font.used_glyphs)
    compressed_to_unicode = font |> to_unicode_cmap() |> Compression.flate(level)

    subset_entry =
      if font.subset and not cff_font?(document, font) do
        parsed = Map.get(document.font_parsed_data, font.key) || TrueType.parse!(source_data)
        subset_data = Subsetter.subset_parsed(parsed, glyph_signature)
        {Compression.flate(subset_data, level), byte_size(subset_data)}
      else
        nil
      end

    {widths, compressed_to_unicode, subset_entry}
  end

  defp maybe_apply_cached_font_program(document, _font, nil), do: document

  defp maybe_apply_cached_font_program(document, font, {compressed_subset, length1}) do
    program_reference = font.font_file_reference || font_program_reference(document, font)

    update_object(document, program_reference, fn %Stream{} = stream ->
      %{
        stream
        | data: compressed_subset,
          filters: [],
          dictionary:
            stream.dictionary
            |> Map.put("Filter", {:name, "FlateDecode"})
            |> Map.put("Length1", length1)
      }
    end)
  end

  @doc """
  Returns indirect objects sorted by identifier.
  """
  @spec objects(t()) :: [Object.t()]
  def objects(%__MODULE__{} = document) do
    document.objects
    |> Map.values()
    |> Enum.sort_by(& &1.id)
  end

  @doc """
  Returns the number of indirect objects.
  """
  @spec object_count(t()) :: non_neg_integer()
  def object_count(%__MODULE__{} = document) do
    map_size(document.objects)
  end

  @doc """
  Fetches an object by reference.
  """
  @spec fetch_object(t(), Reference.t()) ::
          {:ok, Object.t()} | :error
  def fetch_object(
        %__MODULE__{objects: objects},
        %Reference{object_id: id, generation: generation}
      ) do
    case objects do
      %{^id => %Object{generation: ^generation} = object} -> {:ok, object}
      _ -> :error
    end
  end

  @doc "Fetches an object by reference and raises when missing or its generation differs."
  @spec fetch_object!(t(), Reference.t()) :: Object.t()
  def fetch_object!(
        %__MODULE__{objects: objects},
        %Reference{object_id: id, generation: generation} = reference
      ) do
    case objects do
      %{^id => %Object{generation: ^generation} = object} -> object
      _ -> raise KeyError, key: reference, term: objects
    end
  end

  defp normalize_destination_name(name) when is_atom(name) do
    Atom.to_string(name)
  end

  defp normalize_destination_name(name)
       when is_binary(name) and byte_size(name) > 0 do
    name
  end

  defp normalize_destination_name(name) do
    raise ArgumentError,
          "destination name must be a non-empty string or atom, received: " <>
            inspect(name)
  end

  defp update_catalog_names(%__MODULE__{} = document) do
    names =
      document.named_destinations
      |> Enum.sort_by(fn {name, _destination} -> name end)
      |> Enum.flat_map(fn {name, destination} ->
        [
          name,
          destination
        ]
      end)

    update_object(
      document,
      document.root_reference,
      fn catalog ->
        existing_names = Map.get(catalog, "Names", %{})
        Map.put(catalog, "Names", Map.put(existing_names, "Dests", %{"Names" => names}))
      end
    )
  end

  defp ensure_outlines(%__MODULE__{outlines_reference: %Reference{} = reference} = document) do
    {
      document,
      reference
    }
  end

  defp ensure_outlines(%__MODULE__{} = document) do
    {document, outlines_reference} =
      add_object(
        document,
        %{
          "Type" => {:name, "Outlines"},
          "Count" => 0
        }
      )

    document =
      update_object(
        document,
        document.root_reference,
        &Map.put(&1, "Outlines", outlines_reference)
      )

    {
      %{document | outlines_reference: outlines_reference},
      outlines_reference
    }
  end

  defp maybe_put_previous_outline(dictionary, nil) do
    dictionary
  end

  defp maybe_put_previous_outline(dictionary, previous_reference) do
    Map.put(
      dictionary,
      "Prev",
      previous_reference
    )
  end

  defp create_and_register_font(
         %__MODULE__{} = document,
         font_key
       ) do
    definition = Builtin.fetch!(font_key)

    {document, reference} =
      add_object(
        document,
        Font.definition_to_dictionary(definition)
      )

    {updated_registry, registered_font} =
      FontRegistry.register(
        document.font_registry,
        font_key,
        reference
      )

    updated_document = %{
      document
      | font_registry: updated_registry
    }

    {updated_document, registered_font}
  end

  defp create_and_register_true_type_font(
         %__MODULE__{} = document,
         font_key,
         options
       ) do
    subset = validate_subset_option!(options)
    entry = load_true_type!(options)
    embed_parsed_font(document, font_key, subset, entry)
  end

  defp embed_parsed_font(
         %__MODULE__{} = document,
         font_key,
         subset,
         {data, hex_hash, true_type, compressed_font_data, cid_map_binary, compressed_cid_map,
          default_to_unicode}
       ) do
    cff? = Map.get(true_type, :format, :truetype) == :cff
    resource_name = FontRegistry.next_resource_name(document.font_registry)
    base_font = embedded_base_font_name(resource_name, true_type.postscript_name)

    font_file_stream =
      build_font_file_stream(document, true_type, data, compressed_font_data)

    {document, font_file_reference} =
      register_font_program(
        document,
        hex_hash,
        font_file_stream
      )

    descriptor_dictionary = %{
      "Type" => {:name, "FontDescriptor"},
      "FontName" => {:name, base_font},
      "Flags" => true_type.flags,
      "FontBBox" => true_type.bbox,
      "ItalicAngle" => true_type.italic_angle,
      "Ascent" => true_type.ascent,
      "Descent" => true_type.descent,
      "CapHeight" => true_type.cap_height,
      "StemV" => 80,
      if(cff?, do: "FontFile3", else: "FontFile2") => font_file_reference
    }

    {document, descriptor_reference} =
      add_object(
        document,
        descriptor_dictionary
      )

    {document, cid_map_reference} =
      maybe_add_cid_map(document, cff?, cid_map_binary)

    cid_font_dictionary =
      %{
        "Type" => {:name, "Font"},
        "Subtype" => {:name, if(cff?, do: "CIDFontType0", else: "CIDFontType2")},
        "BaseFont" => {:name, base_font},
        "CIDSystemInfo" => %{
          "Registry" => "Adobe",
          "Ordering" => "Identity",
          "Supplement" => 0
        },
        "FontDescriptor" => descriptor_reference,
        "DW" => 1000,
        "W" => []
      }
      |> maybe_put_cid_to_gid_map(cid_map_reference)

    {document, cid_font_reference} =
      add_object(
        document,
        cid_font_dictionary
      )

    to_unicode_stream =
      Stream.new(
        default_to_unicode,
        filters: [:flate]
      )

    {document, to_unicode_reference} =
      add_object(
        document,
        to_unicode_stream
      )

    type0_dictionary = %{
      "Type" => {:name, "Font"},
      "Subtype" => {:name, "Type0"},
      "BaseFont" => {:name, base_font},
      "Encoding" => {:name, "Identity-H"},
      "DescendantFonts" => [cid_font_reference],
      "ToUnicode" => to_unicode_reference
    }

    {document, type0_reference} =
      add_object(
        document,
        type0_dictionary
      )

    font =
      true_type
      |> Map.put(:postscript_name, base_font)
      |> then(
        &Font.true_type(
          font_key,
          &1,
          resource_name,
          type0_reference,
          cid_font_reference: cid_font_reference,
          to_unicode_reference: to_unicode_reference,
          font_file_reference: font_file_reference,
          cid_map_reference: cid_map_reference,
          data_hash: hex_hash,
          subset: if(cff?, do: false, else: subset)
        )
      )

    {font_registry, _registered_font} =
      FontRegistry.put(
        document.font_registry,
        font
      )

    font_compressed_cid_maps =
      if is_binary(compressed_cid_map) do
        Map.put(document.font_compressed_cid_maps, font_key, compressed_cid_map)
      else
        document.font_compressed_cid_maps
      end

    %{
      document
      | font_registry: font_registry,
        font_source_data: Map.put(document.font_source_data, font_key, data),
        font_parsed_data: Map.put(document.font_parsed_data, font_key, true_type),
        font_compressed_cid_maps: font_compressed_cid_maps
    }
  end

  defp build_font_file_stream(document, true_type, data, compressed_font_data) do
    if Map.get(true_type, :format, :truetype) == :cff do
      cff_data = Map.get(true_type, :cff_data) || data

      if document.compression_level == 6 do
        Stream.new(
          compressed_font_data,
          dictionary: %{
            "Subtype" => {:name, "CIDFontType0C"},
            "Filter" => {:name, "FlateDecode"}
          },
          filters: []
        )
      else
        Stream.new(
          cff_data,
          dictionary: %{
            "Subtype" => {:name, "CIDFontType0C"}
          },
          filters: [:flate]
        )
      end
    else
      if document.compression_level == 6 do
        Stream.new(
          compressed_font_data,
          dictionary: %{
            "Length1" => byte_size(data),
            "Filter" => {:name, "FlateDecode"}
          },
          filters: []
        )
      else
        Stream.new(
          data,
          dictionary: %{
            "Length1" => byte_size(data)
          },
          filters: [:flate]
        )
      end
    end
  end

  defp maybe_add_cid_map(document, true, _cid_map_binary), do: {document, nil}

  defp maybe_add_cid_map(document, false, cid_map_binary) do
    add_object(document, Stream.new(cid_map_binary, filters: [:flate]))
  end

  defp maybe_put_cid_to_gid_map(dictionary, nil), do: dictionary

  defp maybe_put_cid_to_gid_map(dictionary, cid_map_reference) do
    Map.put(dictionary, "CIDToGIDMap", cid_map_reference)
  end

  defp cff_font?(document, font) do
    case Map.get(document.font_parsed_data, font.key) do
      %{format: :cff} -> true
      _ -> false
    end
  end

  defp load_true_type!(options) do
    case {Keyword.fetch(options, :path), Keyword.fetch(options, :data)} do
      {{:ok, path}, :error} when is_binary(path) and byte_size(path) > 0 ->
        load_true_type_from_path!(path)

      {:error, {:ok, data}} when is_binary(data) and byte_size(data) > 0 ->
        font_hash = :crypto.hash(:sha256, data)
        Cache.fetch(:font, font_hash, fn -> build_cached_font_entry(data, font_hash) end)

      _other ->
        raise FontError, :invalid_font
    end
  end

  defp load_true_type_from_path!(path) do
    if Cache.active?() do
      stat = File.stat!(path)
      cache_key = {:path, path, stat.mtime, stat.size}

      Cache.fetch(:font, cache_key, fn ->
        data = File.read!(path)
        build_cached_font_entry(data, :crypto.hash(:sha256, data))
      end)
    else
      data = File.read!(path)
      build_cached_font_entry(data, :crypto.hash(:sha256, data))
    end
  end

  defp build_cached_font_entry(data, font_hash) do
    parsed = TrueType.parse!(data)
    build_cached_font_entry_from_parsed(data, font_hash, parsed)
  end

  defp build_cached_font_entry_from_parsed(data, font_hash, parsed) do
    cff? = Map.get(parsed, :format, :truetype) == :cff
    program_data = if cff?, do: Map.get(parsed, :cff_data) || data, else: data
    compressed_font_data = :zlib.compress(program_data)

    {cid_map_binary, compressed_cid_map} =
      if cff? do
        {nil, nil}
      else
        cid_map =
          parsed.unicode_to_cid
          |> Enum.sort_by(&elem(&1, 1))
          |> Enum.map(fn {codepoint, _cid} ->
            <<Map.fetch!(parsed.unicode_to_gid, codepoint)::16-big>>
          end)

        binary = IO.iodata_to_binary([<<0, 0>> | cid_map])
        {binary, :zlib.compress(binary)}
      end

    default_to_unicode = to_unicode_cmap(parsed)
    hex_hash = Base.encode16(font_hash, case: :lower)

    {data, hex_hash, parsed, compressed_font_data, cid_map_binary, compressed_cid_map,
     default_to_unicode}
  end

  defp validate_subset_option!(options) do
    case Keyword.get(options, :subset, true) do
      value when is_boolean(value) ->
        value

      other ->
        raise ArgumentError, "subset must be true or false, received: #{inspect(other)}"
    end
  end

  defp register_font_program(%__MODULE__{} = document, hash, %Stream{} = stream)
       when is_binary(hash) do
    case Map.fetch(document.font_program_registry, hash) do
      {:ok, reference} ->
        {
          document,
          reference
        }

      :error ->
        {document, reference} =
          add_object(
            document,
            stream
          )

        {
          %{
            document
            | font_program_registry:
                Map.put(
                  document.font_program_registry,
                  hash,
                  reference
                )
          },
          reference
        }
    end
  end

  defp embedded_base_font_name(resource_name, postscript_name) do
    prefix =
      resource_name
      |> String.trim_leading("F")
      |> String.pad_leading(4, "0")
      |> then(&("PF" <> &1))

    prefix <> "+" <> postscript_name
  end

  defp put_font(%__MODULE__{} = document, %Font{} = font) do
    font_registry =
      FontRegistry.replace(
        document.font_registry,
        font
      )

    %{document | font_registry: font_registry}
  end

  defp maybe_update_true_type_subset(document, font) do
    if Cache.active?() do
      document
    else
      update_true_type_subset(document, font)
    end
  end

  defp update_true_type_subset(%__MODULE__{} = document, %Font{kind: :truetype} = font) do
    document =
      if font.subset and not cff_font?(document, font) do
        update_embedded_font_program(document, font)
      else
        document
      end

    document
    |> update_object(
      font.cid_font_reference,
      fn dictionary ->
        Map.put(
          dictionary,
          "W",
          true_type_widths(font, font.used_glyphs)
        )
      end
    )
    |> update_object(
      font.to_unicode_reference,
      fn stream ->
        %{
          stream
          | data: to_unicode_cmap(font)
        }
      end
    )
  end

  defp update_embedded_font_program(document, font) do
    program_reference = font.font_file_reference || font_program_reference(document, font)
    source_data = Map.fetch!(document.font_source_data, font.key)

    source_hash = font_source_hash(font, source_data)

    glyph_signature =
      font.used_glyphs
      |> MapSet.to_list()
      |> Enum.sort()

    subset_data =
      PerformanceCache.fetch(
        :true_type_subset,
        {source_hash, glyph_signature},
        fn ->
          parsed =
            PerformanceCache.fetch(
              :true_type_parsed,
              source_hash,
              fn ->
                Map.get(document.font_parsed_data, font.key) || TrueType.parse!(source_data)
              end,
              8
            )

          Subsetter.subset_parsed(parsed, glyph_signature)
        end,
        32
      )

    update_object(document, program_reference, fn stream ->
      %{
        stream
        | data: subset_data,
          filters: [:flate],
          dictionary:
            stream.dictionary
            |> Map.delete("Filter")
            |> Map.put("Length1", byte_size(subset_data))
      }
    end)
  end

  defp font_program_reference(document, font) do
    cid_font = document |> fetch_object!(font.cid_font_reference) |> Map.fetch!(:value)
    descriptor_reference = Map.fetch!(cid_font, "FontDescriptor")
    descriptor = document |> fetch_object!(descriptor_reference) |> Map.fetch!(:value)
    Map.get(descriptor, "FontFile2") || Map.fetch!(descriptor, "FontFile3")
  end

  defp font_source_hash(%Font{data_hash: hash}, _source_data) when is_binary(hash), do: hash

  defp font_source_hash(_font, source_data) do
    :crypto.hash(:sha256, source_data) |> Base.encode16(case: :lower)
  end

  defp true_type_widths(true_type, used_glyphs) do
    true_type
    |> used_codepoint_entries(used_glyphs)
    |> Enum.flat_map(fn {codepoint, cid} ->
      [cid, [TrueType.pdf_width(true_type, true_type.unicode_to_gid[codepoint])]]
    end)
  end

  defp to_unicode_cmap(true_type) do
    used_glyphs =
      Map.get(
        true_type,
        :used_glyphs,
        MapSet.new()
      )

    entries =
      if MapSet.size(used_glyphs) == 0 do
        Enum.sort_by(true_type.unicode_to_cid, &elem(&1, 1))
      else
        used_codepoint_entries(true_type, used_glyphs)
      end

    [
      "/CIDInit /ProcSet findresource begin\n",
      "12 dict begin\n",
      "begincmap\n",
      "/CIDSystemInfo << /Registry (Adobe) /Ordering (Identity) /Supplement 0 >> def\n",
      "/CMapName /PaperForge-ToUnicode def\n",
      "/CMapType 2 def\n",
      "1 begincodespacerange\n",
      "<0000> <FFFF>\n",
      "endcodespacerange\n",
      encode_bfchar_entries(entries),
      "endcmap\n",
      "CMapName currentdict /CMap defineresource pop\n",
      "end\n",
      "end\n"
    ]
    |> IO.iodata_to_binary()
  end

  defp used_codepoint_entries(%{gid_to_codepoints: gid_to_codepoints}, used_glyphs)
       when is_map(gid_to_codepoints) do
    used_glyphs
    |> Enum.flat_map(&Map.get(gid_to_codepoints, &1, []))
    |> Enum.sort_by(&elem(&1, 1))
  end

  defp used_codepoint_entries(true_type, used_glyphs) do
    true_type.unicode_to_cid
    |> Enum.filter(fn {codepoint, _cid} ->
      MapSet.member?(used_glyphs, true_type.unicode_to_gid[codepoint])
    end)
    |> Enum.sort_by(&elem(&1, 1))
  end

  defp encode_bfchar_entries(entries) do
    entries
    |> Enum.chunk_every(100)
    |> Enum.map(fn chunk ->
      [
        Integer.to_string(length(chunk)),
        " beginbfchar\n",
        Enum.map(chunk, fn {codepoint, glyph_id} ->
          [
            "<",
            hex16(glyph_id),
            "> <",
            unicode_hex(codepoint),
            ">\n"
          ]
        end),
        "endbfchar\n"
      ]
    end)
  end

  defp hex16(value) do
    value
    |> Integer.to_string(16)
    |> String.upcase()
    |> String.pad_leading(4, "0")
  end

  defp unicode_hex(codepoint)
       when codepoint <= 0xFFFF do
    hex16(codepoint)
  end

  defp unicode_hex(codepoint) do
    adjusted =
      codepoint - 0x10000

    high =
      0xD800 + Bitwise.bsr(adjusted, 10)

    low =
      0xDC00 + Bitwise.band(adjusted, 0x3FF)

    hex16(high) <> hex16(low)
  end

  defp create_and_register_jpeg(
         %__MODULE__{} = document,
         hash,
         jpeg_data
       ) do
    metadata =
      PerformanceCache.fetch(:jpeg_parse, hash, fn -> JPEG.parse!(jpeg_data) end, 64)

    resource_name =
      ImageRegistry.next_resource_name(document.image_registry)

    image_dictionary =
      %{
        "Type" => {:name, "XObject"},
        "Subtype" => {:name, "Image"},
        "Width" => metadata.width,
        "Height" => metadata.height,
        "ColorSpace" => Image.pdf_color_space(metadata.color_space),
        "BitsPerComponent" => metadata.bits_per_component,
        "Filter" => {:name, "DCTDecode"}
      }
      |> maybe_put_cmyk_decode(metadata.color_space)

    image_stream =
      Stream.new(
        jpeg_data,
        dictionary: image_dictionary
      )

    {document, image_reference} =
      add_object(document, image_stream)

    image =
      Image.new(
        hash,
        :jpeg,
        metadata,
        jpeg_data,
        resource_name,
        image_reference
      )

    {updated_registry, registered_image} =
      ImageRegistry.register(
        document.image_registry,
        image
      )

    updated_document = %{
      document
      | image_registry: updated_registry
    }

    {updated_document, registered_image}
  end

  defp register_png(
         %__MODULE__{} = document,
         png_data
       ) do
    validate_png_data!(png_data)

    hash = Image.hash(png_data)

    case ImageRegistry.fetch(document.image_registry, hash) do
      {:ok, image} ->
        {document, image}

      :error ->
        create_and_register_png(
          document,
          hash,
          png_data
        )
    end
  end

  defp create_and_register_png(
         %__MODULE__{} = document,
         hash,
         png_data
       ) do
    metadata =
      PerformanceCache.fetch(:png_decode, hash, fn -> PNG.parse!(png_data) end, 64)

    resource_name =
      ImageRegistry.next_resource_name(document.image_registry)

    {document, smask_reference} =
      maybe_add_png_smask(
        document,
        metadata
      )

    image_dictionary =
      %{
        "Type" => {:name, "XObject"},
        "Subtype" => {:name, "Image"},
        "Width" => metadata.width,
        "Height" => metadata.height,
        "ColorSpace" => Image.pdf_color_space(metadata.color_space),
        "BitsPerComponent" => metadata.bits_per_component,
        "Filter" => {:name, "FlateDecode"},
        "DecodeParms" => png_decode_params(metadata)
      }
      |> maybe_put_smask(smask_reference)

    image_stream =
      Stream.new(
        metadata.compressed_data,
        dictionary: image_dictionary
      )

    {document, image_reference} =
      add_object(document, image_stream)

    image =
      Image.new(
        hash,
        :png,
        metadata,
        png_data,
        resource_name,
        image_reference
      )

    {updated_registry, registered_image} =
      ImageRegistry.register(
        document.image_registry,
        image
      )

    updated_document = %{
      document
      | image_registry: updated_registry
    }

    {updated_document, registered_image}
  end

  defp register_webp(
         %__MODULE__{} = document,
         webp_data
       ) do
    hash = Image.hash(webp_data)

    case ImageRegistry.fetch(document.image_registry, hash) do
      {:ok, image} ->
        {document, image}

      :error ->
        create_and_register_webp(
          document,
          hash,
          webp_data
        )
    end
  end

  defp create_and_register_webp(
         %__MODULE__{} = document,
         hash,
         webp_data
       ) do
    metadata =
      PerformanceCache.fetch(:webp_decode, hash, fn -> WebP.parse!(webp_data) end, 64)

    resource_name =
      ImageRegistry.next_resource_name(document.image_registry)

    smask_metadata = %{
      width: metadata.width,
      height: metadata.height,
      smask_compressed_data: compress_webp_alpha_for_smask(metadata.alpha_data, metadata.width)
    }

    {document, smask_reference} =
      maybe_add_png_smask(
        document,
        smask_metadata
      )

    image_dictionary =
      %{
        "Type" => {:name, "XObject"},
        "Subtype" => {:name, "Image"},
        "Width" => metadata.width,
        "Height" => metadata.height,
        "ColorSpace" => Image.pdf_color_space(metadata.color_space),
        "BitsPerComponent" => metadata.bits_per_component,
        "Filter" => {:name, "FlateDecode"}
      }
      |> maybe_put_smask(smask_reference)

    image_stream =
      Stream.new(
        :zlib.compress(metadata.rgb_data),
        dictionary: image_dictionary
      )

    {document, image_reference} =
      add_object(document, image_stream)

    image =
      Image.new(
        hash,
        :png,
        metadata,
        webp_data,
        resource_name,
        image_reference
      )

    {updated_registry, registered_image} =
      ImageRegistry.register(
        document.image_registry,
        image
      )

    updated_document = %{
      document
      | image_registry: updated_registry
    }

    {updated_document, registered_image}
  end

  defp compress_webp_alpha_for_smask(nil, _width), do: nil

  defp compress_webp_alpha_for_smask(alpha_data, width) do
    alpha_data
    |> prepend_png_filter_zero_rows(width, [])
    |> :zlib.compress()
  end

  defp prepend_png_filter_zero_rows(<<>>, _width, acc) do
    acc |> Enum.reverse() |> IO.iodata_to_binary()
  end

  defp prepend_png_filter_zero_rows(data, width, acc) do
    <<row::binary-size(^width), rest::binary>> = data
    prepend_png_filter_zero_rows(rest, width, [[0, row] | acc])
  end

  defp maybe_add_png_smask(
         %__MODULE__{} = document,
         %{smask_compressed_data: nil}
       ) do
    {document, nil}
  end

  defp maybe_add_png_smask(
         %__MODULE__{} = document,
         metadata
       ) do
    smask_hash =
      :crypto.hash(
        :sha256,
        <<metadata.width::32-big, metadata.height::32-big,
          metadata.smask_compressed_data::binary>>
      )

    case ImageRegistry.fetch_smask(document.image_registry, smask_hash) do
      {:ok, smask_reference} ->
        {document, smask_reference}

      :error ->
        smask_dictionary = %{
          "Type" => {:name, "XObject"},
          "Subtype" => {:name, "Image"},
          "Width" => metadata.width,
          "Height" => metadata.height,
          "ColorSpace" => {:name, "DeviceGray"},
          "BitsPerComponent" => 8,
          "Filter" => {:name, "FlateDecode"},
          "DecodeParms" => %{
            "Predictor" => 15,
            "Colors" => 1,
            "BitsPerComponent" => 8,
            "Columns" => metadata.width
          }
        }

        smask_stream =
          Stream.new(
            metadata.smask_compressed_data,
            dictionary: smask_dictionary
          )

        {document, smask_reference} =
          add_object(
            document,
            smask_stream
          )

        updated_registry =
          ImageRegistry.put_smask(
            document.image_registry,
            smask_hash,
            smask_reference
          )

        {%{document | image_registry: updated_registry}, smask_reference}
    end
  end

  defp maybe_put_smask(dictionary, nil) do
    dictionary
  end

  defp maybe_put_smask(dictionary, smask_reference) do
    Map.put(
      dictionary,
      "SMask",
      smask_reference
    )
  end

  defp png_decode_params(metadata) do
    %{
      "Predictor" => 15,
      "Colors" => metadata.components,
      "BitsPerComponent" => metadata.bits_per_component,
      "Columns" => metadata.width
    }
  end

  defp maybe_put_cmyk_decode(
         dictionary,
         :device_cmyk
       ) do
    Map.put(
      dictionary,
      "Decode",
      [1, 0, 1, 0, 1, 0, 1, 0]
    )
  end

  defp maybe_put_cmyk_decode(
         dictionary,
         _color_space
       ) do
    dictionary
  end

  defp validate_options!([]), do: :ok

  defp validate_options!(options) do
    invalid_options =
      for {key, _value} <- options, not MapSet.member?(@supported_options, key), do: key

    case invalid_options do
      [] ->
        :ok

      values ->
        raise ArgumentError,
              "unsupported document options: " <>
                Enum.map_join(values, ", ", &inspect/1)
    end
  end

  defp resolve_theme!(nil), do: nil
  defp resolve_theme!(%Theme{} = theme), do: theme

  defp resolve_theme!(name) when is_atom(name) or is_binary(name) do
    Theme.get!(name)
  end

  defp resolve_theme!(value) do
    raise ArgumentError,
          "theme must be nil, a PaperForge.Theme struct, or a preset name, received: " <>
            inspect(value)
  end

  defp validate_compression!(value)
       when is_boolean(value) do
    value
  end

  defp validate_compression!(value) do
    raise ArgumentError,
          "compress must be true or false, received: " <>
            inspect(value)
  end

  defp validate_compression_level!(value)
       when is_integer(value) and value in 0..9 do
    value
  end

  defp validate_compression_level!(value) do
    raise ArgumentError,
          "compression_level must be an integer between 0 and 9, received: " <>
            inspect(value)
  end

  defp validate_pdf_version!(value)
       when is_binary(value) do
    if MapSet.member?(@supported_pdf_versions, value) do
      value
    else
      raise ArgumentError,
            "unsupported PDF version #{inspect(value)}. " <>
              "Supported versions: 1.0 through 1.7 and 2.0"
    end
  end

  defp validate_pdf_version!(value) do
    raise ArgumentError,
          "pdf_version must be a string, received: " <>
            inspect(value)
  end

  defp validate_font_key!(value, _option)
       when is_atom(value) do
    value
  end

  defp validate_font_key!(value, option) do
    raise ArgumentError,
          "#{option} must be an atom, received: " <> inspect(value)
  end

  defp validate_font_variant!(variant)
       when variant in [:regular, :bold, :italic, :bold_italic] do
    :ok
  end

  defp validate_font_variant!(variant) do
    raise ArgumentError,
          "unsupported font variant #{inspect(variant)}. " <>
            "Expected :regular, :bold, :italic, or :bold_italic"
  end

  defp put_font_family_variant(document, family_key, variant, font_key) do
    font_families =
      Map.update(
        document.font_families,
        family_key,
        %{variant => font_key},
        &Map.put(&1, variant, font_key)
      )

    %{document | font_families: font_families}
  end

  defp family_font_key(family_key, variant) do
    :"#{family_key}_#{variant}"
  end

  defp font_variant(:bold, :italic), do: :bold_italic
  defp font_variant(:bold, :oblique), do: :bold_italic
  defp font_variant(:bold, _style), do: :bold
  defp font_variant(_weight, :italic), do: :italic
  defp font_variant(_weight, :oblique), do: :italic
  defp font_variant(_weight, _style), do: :regular

  defp builtin_font_variant(:helvetica, :bold, style) when style in [:italic, :oblique],
    do: :helvetica_bold_oblique

  defp builtin_font_variant(:helvetica, :bold, _style), do: :helvetica_bold

  defp builtin_font_variant(:helvetica, _weight, style) when style in [:italic, :oblique],
    do: :helvetica_oblique

  defp builtin_font_variant(:times_roman, :bold, style) when style in [:italic, :oblique],
    do: :times_bold_italic

  defp builtin_font_variant(:times_roman, :bold, _style), do: :times_bold

  defp builtin_font_variant(:times_roman, _weight, style) when style in [:italic, :oblique],
    do: :times_italic

  defp builtin_font_variant(:courier, :bold, style) when style in [:italic, :oblique],
    do: :courier_bold_oblique

  defp builtin_font_variant(:courier, :bold, _style), do: :courier_bold

  defp builtin_font_variant(:courier, _weight, style) when style in [:italic, :oblique],
    do: :courier_oblique

  defp builtin_font_variant(font_key, _weight, _style), do: font_key

  defp validate_jpeg_data!(jpeg_data) do
    cond do
      byte_size(jpeg_data) == 0 ->
        raise ArgumentError, "JPEG data cannot be empty"

      JPEG.jpeg?(jpeg_data) ->
        :ok

      true ->
        raise ArgumentError,
              "image data is not a valid JPEG binary"
    end
  end

  defp validate_png_data!(png_data) do
    cond do
      byte_size(png_data) == 0 ->
        raise ArgumentError, "PNG data cannot be empty"

      PNG.png?(png_data) ->
        :ok

      true ->
        raise ArgumentError,
              "image data is not a valid PNG binary"
    end
  end
end
