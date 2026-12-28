defmodule PaperForge.PDF.Editor do
  @moduledoc """
  Pure-Elixir PDF editing suite for modifying existing `PaperForge.Document` structures
  and raw PDF binaries.

  Provides deterministic, zero-dependency operations for:
  - Page geometry: `crop_pages/4`, `resize_pages/4`
  - Stamping & numbering: `stamp_pages/3`, `add_page_numbers/2`, `add_bates_numbers/3`
  - Interactive forms: `fill_form/3`, `flatten_forms/2`
  - Annotations: `add_annotation/4`, `remove_annotations/2`
  - Privacy & security: `scrub_metadata/2`, `sanitize/2`
  - Page composition: `insert_pages/4`, `replace_pages/4`, `n_up/3`
  - Optimization: `optimize/2`, `optimize_with_report/2`
  - Navigation & presentation: `set_outlines/3`, `set_page_labels/3`, `set_viewer_preferences/3`
  - Attachments & repair: `add_attachment/4`, `remove_attachments/2`, `repair/2`
  """

  alias PaperForge.{
    AcroForm,
    Color,
    Compression,
    Document,
    Object,
    PageSize,
    Reference,
    Serializer,
    Stream,
    StringEncoding,
    Writer
  }

  alias PaperForge.PDF.Editor.Advanced
  alias PaperForge.PDF.{Filters, Graph, Inspection, Parser, Transformation}

  @type source :: Document.t() | binary() | Path.t()
  @type page_selection :: :all | Range.t() | [pos_integer()]
  @type rect :: [number()]
  @type annotation_kind :: :text | :highlight | :link | :free_text
  @type outline_entry :: %{
          required(:title) => binary(),
          required(:page) => pos_integer(),
          optional(:children) => [outline_entry()]
        }

  @crop_options [:trim_box, :bleed_box, :parse_options]
  @resize_options [:fit, :parse_options]
  @stamp_options [
    :pages,
    :bates_prefix,
    :bates_start,
    :bates_digits,
    :position,
    :margin,
    :size,
    :color,
    :opacity,
    :angle,
    :layer,
    :parse_options
  ]
  @stamp_positions [
    :top_left,
    :top_center,
    :top_right,
    :bottom_left,
    :bottom_center,
    :bottom_right,
    :center
  ]
  @fit_modes [:contain, :stretch, :center]
  @annotation_kinds [:text, :highlight, :link, :free_text]
  @remove_annot_options [:pages, :subtypes, :parse_options]
  @sanitize_options [:remove_annotations, :remove_attachments, :flatten_forms, :parse_options]
  @page_op_options [:source_pages, :parse_options]
  @optimize_options [
    :compression_level,
    :deduplicate_streams,
    :compress_streams,
    :remove_orphans,
    :parse_options
  ]
  @nup_options [:page_size, :orientation, :margin, :gap, :border, :parse_options]
  @nup_orientations [:portrait, :landscape]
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

  # ---------------------------------------------------------------------------
  # 1. Page Cropping
  # ---------------------------------------------------------------------------

  @doc """
  Sets `/CropBox` (and optionally `/TrimBox` and `/BleedBox`) on selected pages.

  ## Options

    * `:trim_box` - `true` to match `rect`, or `[x0, y0, x1, y1]`.
    * `:bleed_box` - `true` to match `rect`, or `[x0, y0, x1, y1]`.
    * `:parse_options` - options forwarded to `PaperForge.open/2`.
  """
  @spec crop_pages(source(), page_selection(), rect(), keyword()) ::
          {:ok, Document.t()} | {:error, term()}
  def crop_pages(source, selection, rect, options \\ []) when is_list(options) do
    with :ok <- validate_options(options, @crop_options),
         {:ok, crop_rect} <- validate_rect(rect),
         {:ok, trim_rect} <- resolve_optional_box(Keyword.get(options, :trim_box), crop_rect),
         {:ok, bleed_rect} <- resolve_optional_box(Keyword.get(options, :bleed_box), crop_rect),
         {:ok, doc} <- load_source(source, Keyword.get(options, :parse_options, [])),
         {:ok, pages} <- Graph.pages(doc),
         {:ok, selected} <- resolve_page_indices(selection, length(pages)) do
      updated = apply_crop(doc, pages, selected, crop_rect, trim_rect, bleed_rect)
      {:ok, modified(updated)}
    end
  end

  defp resolve_optional_box(nil, _default), do: {:ok, nil}
  defp resolve_optional_box(true, default), do: {:ok, default}
  defp resolve_optional_box(rect, _default), do: validate_rect(rect)

  defp apply_crop(doc, pages, selected, crop_rect, trim_rect, bleed_rect) do
    selected_set = MapSet.new(selected)

    updated_pages =
      pages
      |> Enum.with_index(1)
      |> Enum.map(fn {page, idx} ->
        if MapSet.member?(selected_set, idx) do
          dict =
            page.dictionary
            |> Map.put("CropBox", crop_rect)
            |> maybe_put("TrimBox", trim_rect)
            |> maybe_put("BleedBox", bleed_rect)

          %{page | dictionary: dict}
        else
          page
        end
      end)

    Graph.flatten(doc, updated_pages)
  end

  # ---------------------------------------------------------------------------
  # 2. Page Resizing
  # ---------------------------------------------------------------------------

  @doc """
  Resizes selected pages to `target_size` (`:a4`, `:letter`, `:legal`, `:a3`, `:a5`,
  or `{width, height}`) and scales/centers existing content streams.

  ## Options

    * `:fit` - `:contain` (default), `:stretch`, or `:center`.
    * `:parse_options` - options forwarded to `PaperForge.open/2`.
  """
  @spec resize_pages(
          source(),
          page_selection(),
          PageSize.size_name() | {number(), number()},
          keyword()
        ) ::
          {:ok, Document.t()} | {:error, term()}
  def resize_pages(source, selection, target_size, options \\ []) when is_list(options) do
    with :ok <- validate_options(options, @resize_options),
         {:ok, {tw, th}} <- resolve_page_size(target_size),
         {:ok, fit} <-
           validate_enum(Keyword.get(options, :fit, :contain), @fit_modes, :invalid_fit),
         {:ok, doc} <- load_source(source, Keyword.get(options, :parse_options, [])),
         {:ok, pages} <- Graph.pages(doc),
         {:ok, selected} <- resolve_page_indices(selection, length(pages)) do
      updated = apply_resize(doc, pages, selected, {tw, th}, fit)
      {:ok, modified(updated)}
    end
  end

  defp apply_resize(doc, pages, selected, target_dims, fit) do
    doc = Graph.flatten(doc, pages)
    selected_set = MapSet.new(selected)

    pages
    |> Enum.with_index(1)
    |> Enum.reduce(doc, fn {page, idx}, acc ->
      if MapSet.member?(selected_set, idx) do
        resize_single_page(acc, page, target_dims, fit)
      else
        acc
      end
    end)
  end

  defp resolve_page_size(size) do
    {:ok, PageSize.resolve(size)}
  rescue
    ArgumentError -> {:error, {:invalid_page_size, size}}
  end

  defp resize_single_page(doc, page, {tw, th}, fit) do
    orig_box = resolve_page_box(doc, page.dictionary)
    {sx, sy, tx, ty} = compute_fit_transform(orig_box, {tw, th}, fit)
    matrix = Enum.map_join([sx, 0, 0, sy, tx, ty], " ", &Serializer.encode/1)
    {doc, before_ref} = Document.add_object(doc, Stream.new("q #{matrix} cm\n"))
    {doc, after_ref} = Document.add_object(doc, Stream.new("\nQ\n"))
    contents = page_content_refs(doc, page.dictionary)
    new_box = [0, 0, tw, th]

    Document.update_object(doc, page.reference, fn dict ->
      dict =
        dict
        |> Map.put("MediaBox", new_box)
        |> Map.put("Contents", [before_ref | contents] ++ [after_ref])

      if Map.has_key?(dict, "CropBox") do
        Map.put(dict, "CropBox", new_box)
      else
        dict
      end
    end)
  end

  defp compute_fit_transform([ox0, oy0, ox1, oy1], {tw, th}, fit) do
    ow = max(ox1 - ox0, 1)
    oh = max(oy1 - oy0, 1)

    case fit do
      :stretch ->
        sx = tw / ow
        sy = th / oh
        {sx, sy, -ox0 * sx, -oy0 * sy}

      :contain ->
        scale = min(tw / ow, th / oh)
        {scale, scale, (tw - ow * scale) / 2 - ox0 * scale, (th - oh * scale) / 2 - oy0 * scale}

      :center ->
        {1, 1, (tw - ow) / 2 - ox0, (th - oh) / 2 - oy0}
    end
  end

  # ---------------------------------------------------------------------------
  # 3. Stamping, Page Numbers, and Bates Numbering
  # ---------------------------------------------------------------------------

  @doc """
  Stamps text onto selected pages with support for `{page}`, `{total}`, and `{bates}`
  placeholders.

  ## Options

    * `:pages` - `:all` (default), `Range`, or list of 1-based page numbers.
    * `:bates_prefix` - prefix for `{bates}` (default `""`).
    * `:bates_start` - starting integer for `{bates}` (default `1`).
    * `:bates_digits` - zero-padding width for `{bates}` (default `6`).
    * `:position` - `:top_left`, `:top_center`, `:top_right`, `:bottom_left`,
      `:bottom_center`, `:bottom_right` (default), or `:center`.
    * `:margin` - edge margin in points (default `36`).
    * `:size` - font size in points (default `10`).
    * `:color` - `PaperForge.Color.t()` (default dark gray).
    * `:opacity` - opacity from `0.0` to `1.0` (default `1.0`).
    * `:angle` - rotation angle in degrees (default `0`).
    * `:layer` - `:foreground` (default) or `:background`.
  """
  @spec stamp_pages(source(), binary(), keyword()) :: {:ok, Document.t()} | {:error, term()}
  def stamp_pages(source, template, options \\ [])
      when is_binary(template) and is_list(options) do
    with :ok <- validate_options(options, @stamp_options),
         {:ok, cfg} <- parse_stamp_config(options),
         {:ok, doc} <- load_source(source, Keyword.get(options, :parse_options, [])),
         {:ok, pages} <- Graph.pages(doc),
         {:ok, selected} <- resolve_page_indices(cfg.pages, length(pages)) do
      {doc, font_ref, gs_ref} = add_stamp_resources(doc, cfg.opacity)
      doc = Graph.flatten(doc, pages)
      total = length(pages)

      updated =
        selected
        |> Enum.with_index(0)
        |> Enum.reduce(doc, fn {page_num, seq_idx}, acc ->
          page = Enum.at(pages, page_num - 1)
          text = render_stamp_template(template, page_num, total, seq_idx, cfg)
          stamp_single_page(acc, page, {font_ref, gs_ref}, text, cfg)
        end)

      {:ok, modified(updated)}
    end
  end

  @doc """
  Adds page numbers to selected pages (defaults to `"{page} / {total}"` at `:bottom_center`).
  """
  @spec add_page_numbers(source(), keyword()) :: {:ok, Document.t()} | {:error, term()}
  def add_page_numbers(source, options \\ []) when is_list(options) do
    opts = Keyword.put_new(options, :position, :bottom_center)
    stamp_pages(source, "{page} / {total}", opts)
  end

  @doc """
  Adds sequential Bates numbers (`{bates}`) with `prefix` to selected pages.
  """
  @spec add_bates_numbers(source(), binary(), keyword()) :: {:ok, Document.t()} | {:error, term()}
  def add_bates_numbers(source, prefix, options \\ [])
      when is_binary(prefix) and is_list(options) do
    opts = Keyword.put(options, :bates_prefix, prefix)
    stamp_pages(source, "{bates}", opts)
  end

  defp parse_stamp_config(options) do
    position = Keyword.get(options, :position, :bottom_right)
    layer = Keyword.get(options, :layer, :foreground)
    margin = Keyword.get(options, :margin, 36)
    size = Keyword.get(options, :size, 10)
    opacity = Keyword.get(options, :opacity, 1.0)
    angle = Keyword.get(options, :angle, 0)
    color = Keyword.get(options, :color, Color.gray(0.25))
    bates_prefix = Keyword.get(options, :bates_prefix, "")
    bates_start = Keyword.get(options, :bates_start, 1)
    bates_digits = Keyword.get(options, :bates_digits, 6)

    with :ok <- validate_enum(position, @stamp_positions, :invalid_position) |> elem_ok(),
         :ok <- validate_enum(layer, [:foreground, :background], :invalid_layer) |> elem_ok(),
         true <- is_number(margin) and margin >= 0,
         true <- is_number(size) and size > 0,
         true <- is_number(opacity) and opacity >= 0 and opacity <= 1,
         true <- is_number(angle),
         true <- match?(%Color{}, color),
         true <- is_binary(bates_prefix) and is_integer(bates_start),
         true <- is_integer(bates_digits) and bates_digits > 0 do
      {:ok,
       %{
         pages: Keyword.get(options, :pages, :all),
         bates_prefix: bates_prefix,
         bates_start: bates_start,
         bates_digits: bates_digits,
         position: position,
         margin: margin,
         size: size,
         color: color,
         opacity: opacity,
         angle: angle,
         layer: layer
       }}
    else
      {:error, reason} -> {:error, reason}
      false -> {:error, :invalid_stamp_options}
    end
  end

  defp elem_ok({:ok, _}), do: :ok
  defp elem_ok(err), do: err

  defp add_stamp_resources(doc, opacity) do
    {doc, font_ref} =
      Document.add_object(doc, %{
        "Type" => {:name, "Font"},
        "Subtype" => {:name, "Type1"},
        "BaseFont" => {:name, "Helvetica"},
        "Encoding" => {:name, "WinAnsiEncoding"}
      })

    {doc, gs_ref} =
      Document.add_object(doc, %{
        "Type" => {:name, "ExtGState"},
        "ca" => opacity,
        "CA" => opacity
      })

    {doc, font_ref, gs_ref}
  end

  defp render_stamp_template(template, page_num, total, seq_idx, cfg) do
    bates_num =
      (cfg.bates_start + seq_idx)
      |> Integer.to_string()
      |> String.pad_leading(cfg.bates_digits, "0")

    template
    |> String.replace("{page}", Integer.to_string(page_num))
    |> String.replace("{total}", Integer.to_string(total))
    |> String.replace("{bates}", cfg.bates_prefix <> bates_num)
  end

  defp stamp_single_page(doc, page, {font_ref, gs_ref}, text, cfg) do
    resources = Graph.resolve!(doc, page.dictionary["Resources"]) || %{}
    fonts = Graph.resolve!(doc, resources["Font"]) || %{}
    states = Graph.resolve!(doc, resources["ExtGState"]) || %{}
    font_name = unique_name(fonts, "PFStamp")
    state_name = unique_name(states, "PFStampGS")
    box = resolve_page_box(doc, page.dictionary)
    {x, y} = compute_stamp_coords(box, text, cfg)
    {a, b, c, d} = rotation_matrix(cfg.angle)
    literal = StringEncoding.literal(text)

    body =
      IO.iodata_to_binary([
        "/Artifact BMC\nq\n/",
        state_name,
        " gs\n",
        color_fill_op(cfg.color),
        "\nBT\n/",
        font_name,
        " ",
        Serializer.encode(cfg.size),
        " Tf\n",
        Enum.map_intersperse([a, b, c, d, x, y], " ", &Serializer.encode/1),
        " Tm\n",
        Serializer.encode(literal),
        " Tj\nET\nQ\nEMC\n"
      ])

    filters = if(doc.compress, do: [:flate], else: [])
    contents = page_content_refs(doc, page.dictionary)

    {doc, updated_contents} =
      case cfg.layer do
        :foreground ->
          {doc, before_ref} = Document.add_object(doc, Stream.new("q\n"))
          {doc, after_ref} = Document.add_object(doc, Stream.new(["Q\n", body], filters: filters))
          {doc, [before_ref | contents] ++ [after_ref]}

        :background ->
          {doc, bg_ref} = Document.add_object(doc, Stream.new(body, filters: filters))
          {doc, [bg_ref | contents]}
      end

    Document.update_object(doc, page.reference, fn dict ->
      dict
      |> Map.put(
        "Resources",
        resources
        |> Map.put("Font", Map.put(fonts, font_name, font_ref))
        |> Map.put("ExtGState", Map.put(states, state_name, gs_ref))
      )
      |> Map.put("Contents", updated_contents)
    end)
  end

  defp compute_stamp_coords([x0, y0, x1, y1], text, %{position: pos, margin: m, size: size}) do
    text_w = byte_size(text) * size * 0.5

    case pos do
      :top_left -> {x0 + m, y1 - m - size}
      :top_center -> {(x0 + x1 - text_w) / 2, y1 - m - size}
      :top_right -> {x1 - m - text_w, y1 - m - size}
      :bottom_left -> {x0 + m, y0 + m}
      :bottom_center -> {(x0 + x1 - text_w) / 2, y0 + m}
      :bottom_right -> {x1 - m - text_w, y0 + m}
      :center -> {(x0 + x1 - text_w) / 2, (y0 + y1) / 2}
    end
  end

  # ---------------------------------------------------------------------------
  # 4. AcroForm Filling
  # ---------------------------------------------------------------------------

  @doc """
  Fills AcroForm fields from a `%{field_name => value}` map, sets `/V` and `/AS`,
  regenerates clean `/AP /N` appearance streams, and sets `/NeedAppearances false`.
  """
  @spec fill_form(source(), map(), keyword()) :: {:ok, Document.t()} | {:error, term()}
  def fill_form(source, values, options \\ []) when is_map(values) and is_list(options) do
    with :ok <- validate_options(options, [:parse_options]),
         {:ok, doc} <- load_source(source, Keyword.get(options, :parse_options, [])),
         :ok <- AcroForm.validate(doc),
         {:ok, form_ref, form_dict} <- fetch_acro_form(doc) do
      {doc, helv_ref} = ensure_helv_font(doc, form_ref, form_dict)

      doc =
        Document.update_object(doc, form_ref, fn dict ->
          Map.put(dict, "NeedAppearances", false)
        end)

      normalized_values = Map.new(values, fn {k, v} -> {to_string(k), v} end)
      updated = apply_form_values(doc, normalized_values, helv_ref)
      {:ok, modified(updated)}
    end
  end

  defp apply_form_values(doc, normalized_values, helv_ref) do
    doc
    |> Inspection.forms()
    |> Enum.reduce(doc, fn field, acc ->
      case Map.fetch(normalized_values, field.name) do
        {:ok, value} -> apply_field_fill(acc, field, value, helv_ref)
        :error -> acc
      end
    end)
  end

  defp fetch_acro_form(doc) do
    catalog = Graph.resolve!(doc, doc.root_reference)

    case catalog["AcroForm"] do
      %Reference{} = ref ->
        {:ok, ref, Graph.resolve!(doc, ref)}

      map when is_map(map) ->
        {doc, ref} = Document.add_object(doc, map)
        _ = doc
        {:ok, ref, map}

      _ ->
        {:error, :no_acroform}
    end
  end

  defp ensure_helv_font(doc, form_ref, form_dict) do
    case get_in(form_dict, ["DR", "Font", "Helv"]) do
      %Reference{} = ref ->
        {doc, ref}

      _ ->
        {doc, font_ref} =
          Document.add_object(doc, %{
            "Type" => {:name, "Font"},
            "Subtype" => {:name, "Type1"},
            "BaseFont" => {:name, "Helvetica"},
            "Encoding" => {:name, "WinAnsiEncoding"}
          })

        doc =
          Document.update_object(doc, form_ref, fn dict ->
            dr = Map.get(dict, "DR", %{})
            fonts = Map.get(dr, "Font", %{})
            Map.put(dict, "DR", Map.put(dr, "Font", Map.put(fonts, "Helv", font_ref)))
          end)

        {doc, font_ref}
    end
  end

  defp apply_field_fill(doc, %{reference: ref, dictionary: dict}, value, helv_ref) do
    case field_kind(dict) do
      :checkbox ->
        fill_checkbox_field(doc, ref, dict, value)

      :radio ->
        fill_radio_field(doc, ref, dict, value)

      _other ->
        fill_text_like_field(doc, ref, dict, value, helv_ref)
    end
  end

  defp fill_checkbox_field(doc, ref, dict, value) do
    on_name = checkbox_on_state(doc, dict)
    state = if value in [true, "Yes", :Yes, on_name], do: on_name, else: "Off"

    {doc, ap} =
      if is_map(Graph.resolve!(doc, dict["AP"])) do
        {doc, dict["AP"]}
      else
        build_checkbox_ap(doc, dict["Rect"] || [0, 0, 14, 14], on_name)
      end

    Document.update_object(doc, ref, fn existing ->
      existing
      |> Map.put("V", {:name, state})
      |> Map.put("AS", {:name, state})
      |> Map.put("AP", ap)
    end)
  end

  defp checkbox_on_state(doc, dict) do
    ap = Graph.resolve!(doc, dict["AP"]) || %{}
    normal = Graph.resolve!(doc, ap["N"])

    if is_map(normal) do
      Enum.find(Map.keys(normal), "Yes", &(&1 != "Off"))
    else
      "Yes"
    end
  end

  defp build_checkbox_ap(doc, [x0, y0, x1, y1], on_name) do
    w = max(x1 - x0, 1)
    h = max(y1 - y0, 1)

    off =
      Stream.new("q 1 1 1 rg 0 0 #{w} #{h} re f 0 0 0 RG 1 w 0 0 #{w} #{h} re S Q",
        dictionary: %{
          "Type" => {:name, "XObject"},
          "Subtype" => {:name, "Form"},
          "BBox" => [0, 0, w, h]
        }
      )

    on =
      Stream.new(
        "q 1 1 1 rg 0 0 #{w} #{h} re f 0 0 0 RG 1 w 0 0 #{w} #{h} re S " <>
          "#{w * 0.2} #{h * 0.5} m #{w * 0.4} #{h * 0.25} l #{w * 0.8} #{h * 0.75} l S Q",
        dictionary: %{
          "Type" => {:name, "XObject"},
          "Subtype" => {:name, "Form"},
          "BBox" => [0, 0, w, h]
        }
      )

    {doc, off_ref} = Document.add_object(doc, off)
    {doc, on_ref} = Document.add_object(doc, on)
    {doc, %{"N" => %{"Off" => off_ref, on_name => on_ref}}}
  end

  defp fill_radio_field(doc, ref, dict, value) do
    selected = to_string(value)
    doc = Document.update_object(doc, ref, &Map.put(&1, "V", {:name, selected}))
    kids = Graph.resolve!(doc, dict["Kids"]) || []

    Enum.reduce(kids, doc, fn kid_ref, acc ->
      kid = Graph.resolve!(acc, kid_ref) || %{}
      ap = Graph.resolve!(acc, kid["AP"]) || %{}
      states = Graph.resolve!(acc, ap["N"]) || %{}
      state = if Map.has_key?(states, selected), do: selected, else: "Off"
      Document.update_object(acc, kid_ref, &Map.put(&1, "AS", {:name, state}))
    end)
  end

  defp fill_text_like_field(doc, ref, dict, value, helv_ref) do
    text = to_string(value)
    [x0, y0, x1, y1] = Graph.resolve!(doc, dict["Rect"]) || [0, 0, 120, 20]
    w = max(x1 - x0, 1)
    h = max(y1 - y0, 1)
    font_size = min(12, max(h * 0.6, 6))
    baseline_y = max((h - font_size) / 2 + font_size * 0.2, 2)
    literal = StringEncoding.literal(text)

    content =
      IO.iodata_to_binary([
        "/Tx BMC\nq\n0 0 ",
        Serializer.encode(w),
        " ",
        Serializer.encode(h),
        " re W n\nBT\n/Helv ",
        Serializer.encode(font_size),
        " Tf\n0 g\n4 ",
        Serializer.encode(baseline_y),
        " Td\n",
        Serializer.encode(literal),
        " Tj\nET\nQ\nEMC\n"
      ])

    ap_stream =
      Stream.new(content,
        dictionary: %{
          "Type" => {:name, "XObject"},
          "Subtype" => {:name, "Form"},
          "BBox" => [0, 0, w, h],
          "Resources" => %{"Font" => %{"Helv" => helv_ref}}
        },
        filters: if(doc.compress, do: [:flate], else: [])
      )

    {doc, ap_ref} = Document.add_object(doc, ap_stream)

    Document.update_object(doc, ref, fn existing ->
      existing
      |> Map.put("V", StringEncoding.auto(text))
      |> Map.put("AP", %{"N" => ap_ref})
    end)
  end

  # ---------------------------------------------------------------------------
  # 5. Form Flattening
  # ---------------------------------------------------------------------------

  @doc """
  Flattens all interactive AcroForm fields onto their page content streams, removes
  widget annotations from `/Annots`, and removes `/AcroForm` from the catalog.
  """
  @spec flatten_forms(source(), keyword()) :: {:ok, Document.t()} | {:error, term()}
  def flatten_forms(source, options \\ []) when is_list(options) do
    with :ok <- validate_options(options, [:parse_options]),
         {:ok, doc} <- load_source(source, Keyword.get(options, :parse_options, [])),
         :ok <- AcroForm.validate(doc) do
      catalog = Graph.resolve!(doc, doc.root_reference)

      if is_nil(catalog["AcroForm"]) do
        {:ok, doc}
      else
        doc = flatten_all_form_pages(doc)
        doc = Document.update_object(doc, doc.root_reference, &Map.delete(&1, "AcroForm"))
        {:ok, modified(doc)}
      end
    end
  end

  defp flatten_all_form_pages(doc) do
    field_map =
      doc
      |> Inspection.forms()
      |> Map.new(fn f -> {f.reference, f.dictionary} end)

    {doc, fallback_font} = ensure_fallback_font(doc)

    Enum.reduce(Graph.pages!(doc), doc, fn page, acc ->
      annots = Graph.resolve!(acc, page.dictionary["Annots"]) || []
      {widgets, other} = Enum.split_with(annots, &widget_annot?(acc, &1, field_map))
      flatten_page_widgets(acc, page, widgets, other, field_map, fallback_font)
    end)
  end

  defp widget_annot?(doc, ref, field_map) do
    if Map.has_key?(field_map, ref) do
      true
    else
      case Graph.resolve!(doc, ref) do
        %{"Subtype" => {:name, "Widget"}} -> true
        _ -> false
      end
    end
  end

  defp ensure_fallback_font(doc) do
    Document.add_object(doc, %{
      "Type" => {:name, "Font"},
      "Subtype" => {:name, "Type1"},
      "BaseFont" => {:name, "Helvetica"},
      "Encoding" => {:name, "WinAnsiEncoding"}
    })
  end

  defp flatten_page_widgets(doc, _page, [], _other, _field_map, _font), do: doc

  defp flatten_page_widgets(doc, page, widgets, other, field_map, fallback_font) do
    resources = Graph.resolve!(doc, page.dictionary["Resources"]) || %{}
    xobjects = Graph.resolve!(doc, resources["XObject"]) || %{}
    fonts = Graph.resolve!(doc, resources["Font"]) || %{}
    fallback_name = unique_name(fonts, "PFFlatFont")

    {xobjects, commands, used_fallback} =
      collect_widget_commands(doc, widgets, field_map, xobjects, fallback_name)

    {doc, before_ref} = Document.add_object(doc, Stream.new("q\n"))
    {doc, after_ref} = Document.add_object(doc, Stream.new(["Q\n", Enum.reverse(commands)]))
    contents = page_content_refs(doc, page.dictionary)

    updated_resources =
      merge_flattened_resources(
        resources,
        xobjects,
        fonts,
        fallback_name,
        fallback_font,
        used_fallback
      )

    Document.update_object(doc, page.reference, fn dict ->
      dict
      |> Map.put("Contents", [before_ref | contents] ++ [after_ref])
      |> Map.put("Resources", updated_resources)
      |> update_annots_key(other)
    end)
  end

  defp collect_widget_commands(doc, widgets, field_map, xobjects, fallback_name) do
    Enum.reduce(widgets, {xobjects, [], false}, fn ref, {xobjs, cmds, fb} ->
      dict = Map.get(field_map, ref) || Graph.resolve!(doc, ref) || %{}
      rect = Graph.resolve!(doc, dict["Rect"]) || [0, 0, 100, 20]
      append_widget_command(doc, ref, dict, rect, {xobjs, cmds, fb}, fallback_name)
    end)
  end

  defp append_widget_command(doc, ref, dict, rect, {xobjs, cmds, fb}, fallback_name) do
    case resolve_normal_appearance(doc, dict) do
      %Reference{} = ap_ref ->
        name = unique_name(xobjs, "PFForm#{ref.object_id}")
        cmd = appearance_placement_cmd(doc, ap_ref, rect, name)
        {Map.put(xobjs, name, ap_ref), [cmd | cmds], fb}

      nil ->
        case fallback_widget_cmd(doc, dict, rect, fallback_name) do
          nil -> {xobjs, cmds, fb}
          cmd -> {xobjs, [cmd | cmds], true}
        end
    end
  end

  defp merge_flattened_resources(
         resources,
         xobjects,
         fonts,
         fallback_name,
         fallback_font,
         used_fb
       ) do
    resources
    |> then(&if(map_size(xobjects) > 0, do: Map.put(&1, "XObject", xobjects), else: &1))
    |> then(
      &if(used_fb,
        do: Map.put(&1, "Font", Map.put(fonts, fallback_name, fallback_font)),
        else: &1
      )
    )
  end

  defp resolve_normal_appearance(doc, dict) do
    ap = Graph.resolve!(doc, dict["AP"]) || %{}

    case ap["N"] do
      %Reference{} = ref ->
        ref

      states when is_map(states) ->
        state = dict["AS"] || dict["V"] || {:name, "Off"}

        case state do
          {:name, name} -> Map.get(states, name)
          _ -> nil
        end

      _ ->
        nil
    end
  end

  defp appearance_placement_cmd(doc, ap_ref, [x1, y1, x2, y2], name) do
    %Stream{dictionary: dict} = Graph.resolve!(doc, ap_ref)
    [bx1, by1, bx2, by2] = dict["BBox"]
    [a, b, c, d, e, f] = Map.get(dict, "Matrix", [1, 0, 0, 1, 0, 0])
    corners = for x <- [bx1, bx2], y <- [by1, by2], do: {a * x + c * y + e, b * x + d * y + f}
    {xs, ys} = Enum.unzip(corners)
    w = max(Enum.max(xs) - Enum.min(xs), 0.001)
    h = max(Enum.max(ys) - Enum.min(ys), 0.001)
    sx = (x2 - x1) / w
    sy = (y2 - y1) / h
    matrix = [sx, 0, 0, sy, x1 - sx * Enum.min(xs), y1 - sy * Enum.min(ys)]

    [
      "q ",
      Enum.map_intersperse(matrix, " ", &Serializer.encode/1),
      " cm /",
      name,
      " Do Q\n"
    ]
  end

  defp fallback_widget_cmd(doc, dict, [x0, y0, _x1, y1], font_name) do
    case Graph.resolve!(doc, dict["V"]) do
      nil ->
        nil

      "" ->
        nil

      {:name, "Off"} ->
        nil

      {:name, name} ->
        text_fallback_cmd(name, x0, y0, y1, font_name)

      val when is_binary(val) ->
        text_fallback_cmd(StringEncoding.decode(val), x0, y0, y1, font_name)

      {:hex_string, _} = val ->
        text_fallback_cmd(StringEncoding.decode(val), x0, y0, y1, font_name)

      _ ->
        nil
    end
  end

  defp text_fallback_cmd(text, x0, y0, y1, font_name) do
    size = min(10, max((y1 - y0) * 0.6, 6))
    y = y0 + max((y1 - y0 - size) / 2, 2)
    literal = StringEncoding.literal(text)

    IO.iodata_to_binary([
      "q BT /",
      font_name,
      " ",
      Serializer.encode(size),
      " Tf 0 g ",
      Serializer.encode(x0 + 2),
      " ",
      Serializer.encode(y),
      " Td ",
      Serializer.encode(literal),
      " Tj ET Q\n"
    ])
  end

  # ---------------------------------------------------------------------------
  # 6. Annotations
  # ---------------------------------------------------------------------------

  @doc """
  Adds an annotation (`:text`, `:highlight`, `:link`, or `:free_text`) to a 1-based page.
  """
  @spec add_annotation(source(), pos_integer(), annotation_kind(), keyword()) ::
          {:ok, Document.t()} | {:error, term()}
  def add_annotation(source, page_number, kind, options \\ [])
      when is_integer(page_number) and is_list(options) do
    with {:ok, kind} <- validate_enum(kind, @annotation_kinds, :unsupported_annotation_kind),
         {:ok, rect} <- validate_rect(Keyword.get(options, :rect)),
         {:ok, doc} <- load_source(source, Keyword.get(options, :parse_options, [])),
         {:ok, pages} <- Graph.pages(doc),
         {:ok, page} <- fetch_page(pages, page_number),
         {:ok, annot_dict} <- build_annotation_dict(kind, page.reference, rect, pages, options) do
      {doc, annot_ref} = Document.add_object(doc, annot_dict)

      doc =
        Document.update_object(doc, page.reference, fn dict ->
          existing = Graph.resolve!(doc, dict["Annots"]) || []
          Map.put(dict, "Annots", existing ++ [annot_ref])
        end)

      {:ok, modified(doc)}
    end
  end

  defp build_annotation_dict(:text, page_ref, rect, _pages, options) do
    color = annotation_color(Keyword.get(options, :color, Color.rgb(1, 0.92, 0.23)))

    dict =
      %{
        "Type" => {:name, "Annot"},
        "Subtype" => {:name, "Text"},
        "Rect" => rect,
        "P" => page_ref,
        "F" => 4,
        "Name" => {:name, "Note"},
        "C" => color
      }
      |> maybe_put_encoded("Contents", Keyword.get(options, :contents))
      |> maybe_put_encoded("T", Keyword.get(options, :author))

    {:ok, dict}
  end

  defp build_annotation_dict(:highlight, page_ref, [x0, y0, x1, y1] = rect, _pages, options) do
    color = annotation_color(Keyword.get(options, :color, Color.rgb(1, 1, 0)))

    dict =
      %{
        "Type" => {:name, "Annot"},
        "Subtype" => {:name, "Highlight"},
        "Rect" => rect,
        "QuadPoints" => [x0, y1, x1, y1, x0, y0, x1, y0],
        "P" => page_ref,
        "F" => 4,
        "C" => color
      }
      |> maybe_put_encoded("Contents", Keyword.get(options, :contents))

    {:ok, dict}
  end

  defp build_annotation_dict(:link, page_ref, rect, pages, options) do
    base = %{
      "Type" => {:name, "Annot"},
      "Subtype" => {:name, "Link"},
      "Rect" => rect,
      "Border" => [0, 0, 0],
      "P" => page_ref,
      "F" => 4
    }

    cond do
      is_binary(Keyword.get(options, :uri)) ->
        action = %{
          "Type" => {:name, "Action"},
          "S" => {:name, "URI"},
          "URI" => StringEncoding.auto(Keyword.fetch!(options, :uri))
        }

        {:ok, Map.put(base, "A", action)}

      is_integer(Keyword.get(options, :destination)) ->
        dest_num = Keyword.fetch!(options, :destination)

        case fetch_page(pages, dest_num) do
          {:ok, target_page} ->
            {:ok, Map.put(base, "Dest", [target_page.reference, {:name, "Fit"}])}

          error ->
            error
        end

      true ->
        {:error, :missing_link_target}
    end
  end

  defp build_annotation_dict(:free_text, page_ref, rect, _pages, options) do
    size = Keyword.get(options, :size, 12)
    color = Keyword.get(options, :color, Color.black())
    da = "/Helv #{Serializer.encode(size)} Tf #{color_fill_op(color)}"

    dict =
      %{
        "Type" => {:name, "Annot"},
        "Subtype" => {:name, "FreeText"},
        "Rect" => rect,
        "P" => page_ref,
        "F" => 4,
        "DA" => da
      }
      |> maybe_put_encoded("Contents", Keyword.get(options, :contents, ""))

    {:ok, dict}
  end

  @doc """
  Removes annotations from selected pages, optionally filtered by PDF `subtypes`
  (e.g. `["Text", "Highlight", "Link"]`).
  """
  @spec remove_annotations(source(), keyword()) :: {:ok, Document.t()} | {:error, term()}
  def remove_annotations(source, options \\ []) when is_list(options) do
    with :ok <- validate_options(options, @remove_annot_options),
         {:ok, doc} <- load_source(source, Keyword.get(options, :parse_options, [])),
         {:ok, pages} <- Graph.pages(doc),
         {:ok, selected} <-
           resolve_page_indices(Keyword.get(options, :pages, :all), length(pages)),
         {:ok, subtypes} <- validate_subtypes(Keyword.get(options, :subtypes, :all)) do
      updated = apply_remove_annotations(doc, pages, selected, subtypes)
      {:ok, modified(updated)}
    end
  end

  defp apply_remove_annotations(doc, pages, selected, subtypes) do
    selected_set = MapSet.new(selected)

    pages
    |> Enum.with_index(1)
    |> Enum.reduce(doc, fn {page, idx}, acc ->
      if MapSet.member?(selected_set, idx) do
        filter_page_annotations(acc, page, subtypes)
      else
        acc
      end
    end)
  end

  defp validate_subtypes(:all), do: {:ok, :all}

  defp validate_subtypes(list) when is_list(list) do
    if Enum.all?(list, &is_binary/1),
      do: {:ok, MapSet.new(list)},
      else: {:error, :invalid_subtypes}
  end

  defp validate_subtypes(_), do: {:error, :invalid_subtypes}

  defp filter_page_annotations(doc, page, subtypes) do
    annots = Graph.resolve!(doc, page.dictionary["Annots"]) || []

    kept =
      case subtypes do
        :all -> []
        set -> reject_matching_subtypes(doc, annots, set)
      end

    Document.update_object(doc, page.reference, &update_annots_key(&1, kept))
  end

  defp reject_matching_subtypes(doc, annots, set) do
    Enum.reject(annots, fn ref ->
      case Graph.resolve!(doc, ref) do
        %{"Subtype" => {:name, name}} -> MapSet.member?(set, name)
        _ -> false
      end
    end)
  end

  # ---------------------------------------------------------------------------
  # 7. Metadata Scrubbing & Security Sanitization
  # ---------------------------------------------------------------------------

  @doc """
  Removes the `/Info` dictionary and catalog XMP `/Metadata`, then normalizes
  unreachable objects out of the document graph.
  """
  @spec scrub_metadata(source(), keyword()) :: {:ok, Document.t()} | {:error, term()}
  def scrub_metadata(source, options \\ []) when is_list(options) do
    with :ok <- validate_options(options, [:parse_options]),
         {:ok, doc} <- load_source(source, Keyword.get(options, :parse_options, [])) do
      doc =
        doc
        |> Map.put(:info_reference, nil)
        |> Document.update_object(doc.root_reference, &Map.delete(&1, "Metadata"))
        |> Transformation.normalize()

      {:ok, modified(doc)}
    end
  end

  @doc """
  Performs a security-hardening sanitization pass: removes `/Info`, XMP `/Metadata`,
  JavaScript (`/JS`, `/JavaScript`), `/OpenAction`, `/AA`, and `/Launch` actions,
  with optional annotation removal, attachment removal, and form flattening.
  """
  @spec sanitize(source(), keyword()) :: {:ok, Document.t()} | {:error, term()}
  def sanitize(source, options \\ []) when is_list(options) do
    with :ok <- validate_options(options, @sanitize_options),
         {:ok, doc} <- load_source(source, Keyword.get(options, :parse_options, [])),
         {:ok, doc} <-
           maybe_flatten_for_sanitize(doc, Keyword.get(options, :flatten_forms, false)),
         {:ok, doc} <-
           maybe_remove_annots_for_sanitize(doc, Keyword.get(options, :remove_annotations, false)) do
      remove_attachments? = Keyword.get(options, :remove_attachments, false)

      doc =
        doc
        |> Map.put(:info_reference, nil)
        |> sanitize_catalog(remove_attachments?)
        |> sanitize_pages(remove_attachments?)
        |> sanitize_all_objects()
        |> Transformation.normalize()

      {:ok, modified(doc)}
    end
  end

  defp maybe_flatten_for_sanitize(doc, true), do: flatten_forms(doc)
  defp maybe_flatten_for_sanitize(doc, false), do: {:ok, doc}

  defp maybe_remove_annots_for_sanitize(doc, true), do: remove_annotations(doc)
  defp maybe_remove_annots_for_sanitize(doc, false), do: {:ok, doc}

  defp sanitize_catalog(doc, remove_attachments?) do
    Document.update_object(doc, doc.root_reference, fn catalog ->
      catalog =
        catalog
        |> Map.drop(["Metadata", "OpenAction", "AA", "JavaScript", "JS"])
        |> sanitize_names_dict(doc, remove_attachments?)

      if remove_attachments?, do: Map.delete(catalog, "AF"), else: catalog
    end)
  end

  defp sanitize_names_dict(catalog, doc, remove_attachments?) do
    case Graph.resolve!(doc, catalog["Names"]) do
      names when is_map(names) ->
        cleaned =
          names
          |> Map.delete("JavaScript")
          |> then(&if(remove_attachments?, do: Map.delete(&1, "EmbeddedFiles"), else: &1))

        if map_size(cleaned) == 0 do
          Map.delete(catalog, "Names")
        else
          Map.put(catalog, "Names", cleaned)
        end

      _ ->
        catalog
    end
  end

  defp sanitize_pages(doc, remove_attachments?) do
    Enum.reduce(Graph.pages!(doc), doc, fn page, acc ->
      sanitize_single_page(acc, page, remove_attachments?)
    end)
  end

  defp sanitize_single_page(doc, page, remove_attachments?) do
    annots = Graph.resolve!(doc, page.dictionary["Annots"]) || []
    cleaned_annots = Enum.reject(annots, &dangerous_annotation?(doc, &1))

    Document.update_object(doc, page.reference, fn dict ->
      dict
      |> Map.delete("AA")
      |> maybe_delete_af(remove_attachments?)
      |> update_annots_key(cleaned_annots)
    end)
  end

  defp maybe_delete_af(dict, true), do: Map.delete(dict, "AF")
  defp maybe_delete_af(dict, false), do: dict

  defp dangerous_annotation?(doc, ref) do
    case Graph.resolve!(doc, ref) do
      %{"A" => action} -> dangerous_action?(doc, action)
      _ -> false
    end
  end

  defp dangerous_action?(doc, action) do
    case Graph.resolve!(doc, action) do
      %{"S" => {:name, subtype}} when subtype in ["JavaScript", "Launch"] -> true
      _ -> false
    end
  end

  defp sanitize_all_objects(doc) do
    objects =
      Map.new(doc.objects, fn {id, %Object{value: value} = obj} ->
        {id, %{obj | value: strip_active_keys(value)}}
      end)

    %{doc | objects: objects}
  end

  defp strip_active_keys(%Stream{dictionary: dict} = stream) do
    %{stream | dictionary: strip_active_keys(dict)}
  end

  defp strip_active_keys(map) when is_map(map) and not is_struct(map) do
    map
    |> Map.drop(["AA", "JS", "JavaScript", "OpenAction", "Launch"])
    |> Map.new(fn {k, v} -> {k, strip_active_keys(v)} end)
  end

  defp strip_active_keys(list) when is_list(list), do: Enum.map(list, &strip_active_keys/1)
  defp strip_active_keys(other), do: other

  # ---------------------------------------------------------------------------
  # 8. Insert & Replace Pages
  # ---------------------------------------------------------------------------

  @doc """
  Inserts pages from `insert_source` into `target` before 1-based index `at_page`
  (or `:end` to append at the end), remapping all imported objects cleanly.
  """
  @spec insert_pages(source(), source(), pos_integer() | :end, keyword()) ::
          {:ok, Document.t()} | {:error, term()}
  def insert_pages(target, insert_source, at_page, options \\ []) when is_list(options) do
    with :ok <- validate_options(options, @page_op_options),
         parse_opts = Keyword.get(options, :parse_options, []),
         {:ok, target_doc} <- load_source(target, parse_opts),
         {:ok, src_doc} <- load_source(insert_source, parse_opts),
         {:ok, target_pages} <- Graph.pages(target_doc),
         {:ok, src_pages} <- Graph.pages(src_doc),
         {:ok, src_indices} <-
           resolve_page_indices(Keyword.get(options, :source_pages, :all), length(src_pages)),
         {:ok, insert_pos} <- resolve_insert_position(at_page, length(target_pages)) do
      selected_src = Enum.map(src_indices, &Enum.at(src_pages, &1 - 1))
      target_doc = Graph.flatten(target_doc, target_pages)
      {target_doc, imported_refs} = import_pages_into(target_doc, src_doc, selected_src)
      target_refs = Enum.map(target_pages, & &1.reference)
      {before, after_pages} = Enum.split(target_refs, insert_pos)
      new_kids = before ++ imported_refs ++ after_pages
      {:ok, update_pages_kids(target_doc, new_kids)}
    end
  end

  @doc """
  Replaces selected 1-based page indices in `target` with pages from `replacement_source`.
  """
  @spec replace_pages(source(), source(), page_selection(), keyword()) ::
          {:ok, Document.t()} | {:error, term()}
  def replace_pages(target, replacement_source, selection, options \\ []) when is_list(options) do
    with :ok <- validate_options(options, @page_op_options),
         parse_opts = Keyword.get(options, :parse_options, []),
         {:ok, target_doc} <- load_source(target, parse_opts),
         {:ok, src_doc} <- load_source(replacement_source, parse_opts),
         {:ok, target_pages} <- Graph.pages(target_doc),
         {:ok, src_pages} <- Graph.pages(src_doc),
         {:ok, target_indices} <- resolve_page_indices(selection, length(target_pages)),
         {:ok, src_indices} <-
           resolve_page_indices(Keyword.get(options, :source_pages, :all), length(src_pages)),
         :ok <- validate_replace_count(length(target_indices), length(src_indices)) do
      selected_src = Enum.map(src_indices, &Enum.at(src_pages, &1 - 1))
      target_doc = Graph.flatten(target_doc, target_pages)
      {target_doc, imported_refs} = import_pages_into(target_doc, src_doc, selected_src)
      replacements = Enum.zip(target_indices, imported_refs) |> Map.new()

      new_kids =
        target_pages
        |> Enum.with_index(1)
        |> Enum.map(fn {page, idx} -> Map.get(replacements, idx, page.reference) end)

      {:ok, update_pages_kids(target_doc, new_kids)}
    end
  end

  defp resolve_insert_position(:end, count), do: {:ok, count}

  defp resolve_insert_position(pos, count)
       when is_integer(pos) and pos >= 1 and pos <= count + 1 do
    {:ok, pos - 1}
  end

  defp resolve_insert_position(pos, _count), do: {:error, {:invalid_insert_position, pos}}

  defp validate_replace_count(count, count), do: :ok
  defp validate_replace_count(expected, got), do: {:error, {:page_count_mismatch, expected, got}}

  defp update_pages_kids(doc, kids) do
    doc
    |> Document.update_object(doc.pages_reference, fn dict ->
      dict |> Map.put("Kids", kids) |> Map.put("Count", length(kids))
    end)
    |> modified()
  end

  defp import_pages_into(target, _src_doc, []), do: {target, []}

  defp import_pages_into(target, src_doc, pages) do
    {next_id, page_slots, page_ref_map} =
      Enum.reduce(pages, {target.next_object_id, [], %{}}, fn page, {id, slots, rmap} ->
        new_ref = Reference.new(id, 0)
        rmap = Map.put_new(rmap, page.reference, new_ref)
        {id + 1, [{new_ref, page} | slots], rmap}
      end)

    page_slots = Enum.reverse(page_slots)

    cleaned_slots =
      Enum.map(page_slots, fn {new_ref, page} ->
        dict =
          page.dictionary
          |> Map.take(@preserved_page_keys)
          |> Map.put("Type", {:name, "Page"})
          |> Map.put("Parent", target.pages_reference)

        {new_ref, dict}
      end)

    root_refs =
      Enum.flat_map(cleaned_slots, fn {_new_ref, dict} ->
        collect_references(Map.delete(dict, "Parent"))
      end)

    {next_id, full_ref_map, discovered} =
      discover_objects(src_doc, root_refs, next_id, page_ref_map, [])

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
      Enum.reduce(discovered, target_objects, fn {new_ref, raw_value}, objs ->
        remapped = remap_value(raw_value, full_ref_map)
        Map.put(objs, new_ref.object_id, Object.new(new_ref.object_id, remapped))
      end)

    target = %{target | objects: target_objects, next_object_id: next_id}
    {target, Enum.map(cleaned_slots, &elem(&1, 0))}
  end

  defp discover_objects(_src_doc, [], next_id, ref_map, acc),
    do: {next_id, ref_map, Enum.reverse(acc)}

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

  defp remap_value(%Reference{} = ref, ref_map), do: Map.get(ref_map, ref)

  defp remap_value(%Stream{dictionary: dict} = s, ref_map),
    do: %{s | dictionary: remap_value(dict, ref_map)}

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

  # ---------------------------------------------------------------------------
  # 9. Outlines / Bookmarks
  # ---------------------------------------------------------------------------

  @doc """
  Sets or replaces the PDF bookmark/outline tree from a list of entries
  (`%{title: "...", page: 1, children: [...]}`).
  """
  @spec set_outlines(source(), [outline_entry()], keyword()) ::
          {:ok, Document.t()} | {:error, term()}
  def set_outlines(source, entries, options \\ []) when is_list(entries) and is_list(options) do
    with :ok <- validate_options(options, [:parse_options]),
         {:ok, doc} <- load_source(source, Keyword.get(options, :parse_options, [])),
         {:ok, pages} <- Graph.pages(doc),
         {:ok, validated} <- validate_outline_entries(entries, length(pages)) do
      doc = attach_outline_tree(doc, validated, pages)
      {:ok, modified(doc)}
    end
  end

  defp validate_outline_entries(entries, page_count) do
    Enum.reduce_while(entries, {:ok, []}, fn entry, {:ok, acc} ->
      case validate_outline_entry(entry, page_count) do
        {:ok, normalized} -> {:cont, {:ok, [normalized | acc]}}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
    |> case do
      {:ok, list} -> {:ok, Enum.reverse(list)}
      error -> error
    end
  end

  defp validate_outline_entry(%{title: title, page: page} = entry, page_count)
       when is_binary(title) and is_integer(page) and page >= 1 and page <= page_count do
    children = Map.get(entry, :children, [])

    if is_list(children) do
      with {:ok, valid_children} <- validate_outline_entries(children, page_count) do
        {:ok, %{title: title, page: page, children: valid_children}}
      end
    else
      {:error, :invalid_outline_children}
    end
  end

  defp validate_outline_entry(entry, _page_count), do: {:error, {:invalid_outline_entry, entry}}

  defp attach_outline_tree(doc, [], _pages) do
    doc
    |> Document.update_object(doc.root_reference, &Map.delete(&1, "Outlines"))
    |> Map.merge(%{outlines_reference: nil, last_outline_reference: nil, outline_count: 0})
  end

  defp attach_outline_tree(doc, entries, pages) do
    {doc, root_ref} = Document.add_object(doc, %{"Type" => {:name, "Outlines"}, "Count" => 0})
    {doc, child_refs, total_count} = insert_outline_nodes(doc, root_ref, entries, pages)

    doc =
      Document.update_object(doc, root_ref, fn dict ->
        dict
        |> Map.put("First", List.first(child_refs))
        |> Map.put("Last", List.last(child_refs))
        |> Map.put("Count", total_count)
      end)
      |> Document.update_object(doc.root_reference, &Map.put(&1, "Outlines", root_ref))

    %{
      doc
      | outlines_reference: root_ref,
        last_outline_reference: List.last(child_refs),
        outline_count: total_count
    }
  end

  defp insert_outline_nodes(doc, _parent_ref, [], _pages), do: {doc, [], 0}

  defp insert_outline_nodes(doc, parent_ref, nodes, pages) do
    {allocated, doc} =
      Enum.map_reduce(nodes, doc, fn node, acc ->
        {acc, ref} = Document.add_object(acc, %{})
        {{ref, node}, acc}
      end)

    refs = Enum.map(allocated, &elem(&1, 0))

    {doc, total_count} =
      allocated
      |> Enum.with_index()
      |> Enum.reduce({doc, 0}, fn {{ref, node}, idx}, {acc, count} ->
        {acc, child_refs, child_count} = insert_outline_nodes(acc, ref, node.children, pages)
        page_ref = Enum.at(pages, node.page - 1).reference

        dict =
          %{
            "Title" => StringEncoding.auto(node.title),
            "Parent" => parent_ref,
            "Dest" => [page_ref, {:name, "Fit"}]
          }
          |> maybe_put("Prev", if(idx > 0, do: Enum.at(refs, idx - 1)))
          |> maybe_put("Next", Enum.at(refs, idx + 1))
          |> maybe_put("First", List.first(child_refs))
          |> maybe_put("Last", List.last(child_refs))
          |> maybe_put("Count", if(child_count > 0, do: child_count))

        acc = Document.update_object(acc, ref, fn _ -> dict end)
        {acc, count + 1 + child_count}
      end)

    {doc, refs, total_count}
  end

  # ---------------------------------------------------------------------------
  # 10. PDF Optimization & Deduplication
  # ---------------------------------------------------------------------------

  @doc """
  Optimizes a PDF document or binary by normalizing the page tree, removing orphan
  objects, compressing uncompressed streams, and deduplicating identical streams.

  See `optimize_with_report/2` for supported options.
  """
  @spec optimize(source(), keyword()) :: {:ok, Document.t()} | {:error, term()}
  def optimize(source, options \\ []) when is_list(options) do
    with {:ok, document, _report} <- optimize_with_report(source, options) do
      {:ok, document}
    end
  end

  @doc """
  Optimizes a PDF document or binary and returns `{:ok, document, report}` where
  `report` includes object counts, deduplicated/compressed stream counts, and byte sizes.

  ## Options

    * `:compression_level` - zlib Flate compression level `0..9` (default `6`).
    * `:deduplicate_streams` - deduplicate identical streams by SHA-256 (default `true`).
    * `:compress_streams` - Flate-compress uncompressed streams larger than 32 bytes (default `true`).
    * `:remove_orphans` - prune objects unreachable from Root and Info (default `true`).
    * `:parse_options` - options forwarded to `PaperForge.open/2`.
  """
  @spec optimize_with_report(source(), keyword()) :: {:ok, Document.t(), map()} | {:error, term()}
  def optimize_with_report(source, options \\ []) when is_list(options) do
    with :ok <- validate_options(options, @optimize_options),
         {:ok, cfg} <- parse_optimize_config(options),
         {:ok, doc} <- load_source(source, Keyword.get(options, :parse_options, [])),
         {:ok, pages} <- Graph.pages(doc) do
      bytes_before = measure_source_bytes(source, doc)
      original_objects = map_size(doc.objects)

      doc = Graph.flatten(doc, pages)
      doc = if cfg.remove_orphans, do: prune_orphans(doc), else: doc

      {doc, compressed_count} =
        if cfg.compress_streams do
          compress_uncompressed_streams(doc, cfg.compression_level)
        else
          {doc, 0}
        end

      {doc, dedup_count} =
        if cfg.deduplicate_streams do
          deduplicate_identical_streams(doc)
        else
          {doc, 0}
        end

      doc = modified(doc)
      bytes_after = byte_size(Writer.to_binary(doc))

      report = %{
        original_objects: original_objects,
        optimized_objects: map_size(doc.objects),
        deduplicated_streams: dedup_count,
        compressed_streams: compressed_count,
        bytes_before: bytes_before,
        bytes_after: bytes_after
      }

      {:ok, doc, report}
    end
  end

  defp parse_optimize_config(options) do
    level = Keyword.get(options, :compression_level, 6)
    dedup? = Keyword.get(options, :deduplicate_streams, true)
    compress? = Keyword.get(options, :compress_streams, true)
    orphans? = Keyword.get(options, :remove_orphans, true)

    cond do
      not (is_integer(level) and level in 0..9) ->
        {:error, {:invalid_compression_level, level}}

      not (is_boolean(dedup?) and is_boolean(compress?) and is_boolean(orphans?)) ->
        {:error, :invalid_optimize_options}

      true ->
        {:ok,
         %{
           compression_level: level,
           deduplicate_streams: dedup?,
           compress_streams: compress?,
           remove_orphans: orphans?
         }}
    end
  end

  defp measure_source_bytes(%Document{}, doc), do: byte_size(Writer.to_binary(doc))

  defp measure_source_bytes(source, doc) when is_binary(source) do
    if pdf_binary?(source) do
      byte_size(source)
    else
      case File.stat(source) do
        {:ok, %{size: size}} -> size
        _ -> byte_size(Writer.to_binary(doc))
      end
    end
  end

  defp prune_orphans(doc) do
    reachable = Graph.reachable(doc, [doc.root_reference, doc.info_reference])

    objects =
      Map.filter(doc.objects, fn {id, object} ->
        MapSet.member?(reachable, Reference.new(id, object.generation))
      end)

    %{doc | objects: objects}
  end

  defp compress_uncompressed_streams(doc, level) do
    {objects, count} =
      Enum.reduce(doc.objects, {%{}, 0}, fn {id, obj}, {acc_objs, acc_count} ->
        {updated_obj, compressed?} = maybe_compress_stream_object(obj, level)
        {Map.put(acc_objs, id, updated_obj), acc_count + if(compressed?, do: 1, else: 0)}
      end)

    {%{doc | objects: objects}, count}
  end

  defp maybe_compress_stream_object(%Object{value: %Stream{filters: []} = stream} = obj, level) do
    if Map.get(stream.dictionary, "Filter") in [nil, []] do
      raw = IO.iodata_to_binary(stream.data)
      try_flate_stream(obj, stream, raw, level)
    else
      {obj, false}
    end
  end

  defp maybe_compress_stream_object(obj, _level), do: {obj, false}

  defp try_flate_stream(obj, stream, raw, level) when byte_size(raw) > 32 do
    compressed = Compression.flate(raw, level)

    if byte_size(compressed) < byte_size(raw) do
      new_dict =
        stream.dictionary
        |> Map.put("Filter", {:name, "FlateDecode"})
        |> Map.put("Length", byte_size(compressed))

      {%{obj | value: %{stream | data: compressed, dictionary: new_dict, filters: []}}, true}
    else
      {obj, false}
    end
  end

  defp try_flate_stream(obj, _stream, _raw, _level), do: {obj, false}

  defp deduplicate_identical_streams(doc) do
    sorted_objects = doc.objects |> Map.to_list() |> Enum.sort_by(&elem(&1, 0))

    {_seen, ref_remap, dropped_ids} =
      Enum.reduce(sorted_objects, {%{}, %{}, MapSet.new()}, &collect_duplicate_stream/2)

    if map_size(ref_remap) == 0 do
      {doc, 0}
    else
      objects =
        doc.objects
        |> Map.drop(MapSet.to_list(dropped_ids))
        |> Map.new(fn {id, %Object{value: value} = obj} ->
          {id, %{obj | value: rewrite_references(value, ref_remap)}}
        end)

      {%{doc | objects: objects}, map_size(ref_remap)}
    end
  end

  defp collect_duplicate_stream(
         {id, %Object{generation: gen, value: %Stream{} = stream}},
         {seen, remap, dropped}
       ) do
    dict_key = Map.delete(stream.dictionary, "Length")
    data_bin = IO.iodata_to_binary(stream.data)
    hash = :crypto.hash(:sha256, :erlang.term_to_binary({dict_key, stream.filters, data_bin}))
    ref = Reference.new(id, gen)

    case Map.fetch(seen, hash) do
      {:ok, canonical_ref} ->
        {seen, Map.put(remap, ref, canonical_ref), MapSet.put(dropped, id)}

      :error ->
        {Map.put(seen, hash, ref), remap, dropped}
    end
  end

  defp collect_duplicate_stream(_entry, acc), do: acc

  defp rewrite_references(%Reference{} = ref, remap), do: Map.get(remap, ref, ref)

  defp rewrite_references(%Stream{dictionary: dict} = stream, remap) do
    %{stream | dictionary: rewrite_references(dict, remap)}
  end

  defp rewrite_references(map, remap) when is_map(map) and not is_struct(map) do
    Map.new(map, fn {k, v} -> {k, rewrite_references(v, remap)} end)
  end

  defp rewrite_references(list, remap) when is_list(list) do
    Enum.map(list, &rewrite_references(&1, remap))
  end

  defp rewrite_references(other, _remap), do: other

  # ---------------------------------------------------------------------------
  # 11. N-Up Page Imposition
  # ---------------------------------------------------------------------------

  @doc """
  Imposes multiple source pages onto each target sheet using reusable Form XObjects.

  `layout` may be `2`, `4`, `6`, `9`, or an explicit `{cols, rows}` tuple (`1..8`).

  ## Options

    * `:page_size` - `:a4` (default), `:letter`, `:legal`, `:a3`, `:a5`, or `{w, h}`.
    * `:orientation` - `:portrait` or `:landscape` (defaults to `:landscape` for `2`, `:portrait` otherwise).
    * `:margin` - sheet margin in points (default `24`).
    * `:gap` - gap between cells in points (default `12`).
    * `:border` - draw a 0.5pt border around each imposed cell (default `false`).
    * `:parse_options` - options forwarded to `PaperForge.open/2`.
  """
  @spec n_up(source(), 2 | 4 | 6 | 9 | {pos_integer(), pos_integer()}, keyword()) ::
          {:ok, Document.t()} | {:error, term()}
  def n_up(source, layout \\ 2, options \\ []) when is_list(options) do
    with :ok <- validate_options(options, @nup_options),
         {:ok, cfg} <- parse_nup_config(layout, options),
         {:ok, src_doc} <- load_source(source, Keyword.get(options, :parse_options, [])),
         {:ok, src_pages} <- Graph.pages(src_doc),
         {:ok, target} <- build_nup_document(src_doc, src_pages, cfg) do
      {:ok, modified(target)}
    end
  end

  defp parse_nup_config(layout, options) do
    default_orientation = if layout == 2, do: :landscape, else: :portrait
    orientation = Keyword.get(options, :orientation, default_orientation)
    margin = Keyword.get(options, :margin, 24)
    gap = Keyword.get(options, :gap, 12)
    border = Keyword.get(options, :border, false)

    with {:ok, orientation} <-
           validate_enum(orientation, @nup_orientations, :invalid_orientation),
         {:ok, {cols, rows}} <- resolve_nup_layout(layout, orientation),
         {:ok, {w, h}} <- resolve_page_size(Keyword.get(options, :page_size, :a4)),
         true <- is_number(margin) and margin >= 0 and is_number(gap) and gap >= 0,
         true <- is_boolean(border) do
      {pw, ph} =
        if orientation == :landscape, do: {max(w, h), min(w, h)}, else: {min(w, h), max(w, h)}

      avail_w = pw - 2 * margin - (cols - 1) * gap
      avail_h = ph - 2 * margin - (rows - 1) * gap

      if avail_w > 0 and avail_h > 0 do
        {:ok,
         %{
           cols: cols,
           rows: rows,
           page_w: pw,
           page_h: ph,
           cell_w: avail_w / cols,
           cell_h: avail_h / rows,
           margin: margin,
           gap: gap,
           border: border
         }}
      else
        {:error, :invalid_nup_geometry}
      end
    else
      {:error, reason} -> {:error, reason}
      false -> {:error, :invalid_nup_options}
    end
  end

  defp resolve_nup_layout(2, :landscape), do: {:ok, {2, 1}}
  defp resolve_nup_layout(2, :portrait), do: {:ok, {1, 2}}
  defp resolve_nup_layout(4, _orientation), do: {:ok, {2, 2}}
  defp resolve_nup_layout(6, _orientation), do: {:ok, {3, 2}}
  defp resolve_nup_layout(9, _orientation), do: {:ok, {3, 3}}

  defp resolve_nup_layout({cols, rows}, _orientation)
       when is_integer(cols) and cols in 1..8 and is_integer(rows) and rows in 1..8 do
    {:ok, {cols, rows}}
  end

  defp resolve_nup_layout(layout, _orientation), do: {:error, {:invalid_layout, layout}}

  defp build_nup_document(_src_doc, [], _cfg), do: {:error, :empty_document}

  defp build_nup_document(src_doc, src_pages, cfg) do
    target = Document.new(compress: src_doc.compress, pdf_version: src_doc.pdf_version)

    with {:ok, target, form_entries} <- import_pages_as_forms(target, src_doc, src_pages) do
      groups = Enum.chunk_every(form_entries, cfg.cols * cfg.rows)

      {page_refs, target} =
        Enum.map_reduce(groups, target, fn group, acc_doc ->
          build_nup_sheet(acc_doc, group, cfg)
        end)

      target =
        Document.update_object(target, target.pages_reference, fn dict ->
          dict |> Map.put("Kids", page_refs) |> Map.put("Count", length(page_refs))
        end)

      {:ok, target}
    end
  end

  defp import_pages_as_forms(target, src_doc, src_pages) do
    Enum.reduce_while(src_pages, {:ok, target, %{}, []}, fn page, {:ok, doc, ref_map, acc} ->
      case import_single_page_form(doc, src_doc, page, ref_map) do
        {:ok, doc, ref_map, entry} -> {:cont, {:ok, doc, ref_map, [entry | acc]}}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
    |> case do
      {:ok, doc, _ref_map, entries} -> {:ok, doc, Enum.reverse(entries)}
      error -> error
    end
  end

  defp import_single_page_form(target, src_doc, page, ref_map) do
    with {:ok, raw_content} <- extract_page_content_bytes(src_doc, page.dictionary) do
      bbox = resolve_page_box(src_doc, page.dictionary)
      raw_resources = Graph.resolve!(src_doc, page.dictionary["Resources"]) || %{}
      root_refs = collect_references(raw_resources)

      {next_id, ref_map, discovered} =
        discover_objects(src_doc, root_refs, target.next_object_id, ref_map, [])

      target_objects =
        Enum.reduce(discovered, target.objects, fn {new_ref, raw_value}, objs ->
          remapped = remap_value(raw_value, ref_map)
          Map.put(objs, new_ref.object_id, Object.new(new_ref.object_id, remapped))
        end)

      target = %{target | objects: target_objects, next_object_id: next_id}

      form_dict = %{
        "Type" => {:name, "XObject"},
        "Subtype" => {:name, "Form"},
        "FormType" => 1,
        "BBox" => bbox,
        "Resources" => remap_value(raw_resources, ref_map)
      }

      filters = if target.compress, do: [:flate], else: []
      form_stream = Stream.new(raw_content, dictionary: form_dict, filters: filters)
      {target, form_ref} = Document.add_object(target, form_stream)
      {:ok, target, ref_map, {form_ref, bbox}}
    end
  end

  defp extract_page_content_bytes(doc, page_dict) do
    case Graph.resolve(doc, page_dict["Contents"]) do
      {:ok, nil} -> {:ok, ""}
      {:ok, %Stream{} = stream} -> Filters.decode(stream)
      {:ok, items} when is_list(items) -> decode_content_stream_list(doc, items)
      {:ok, _other} -> {:error, :invalid_page_contents}
      {:error, reason} -> {:error, reason}
    end
  end

  defp decode_content_stream_list(doc, items) do
    Enum.reduce_while(items, {:ok, []}, fn item, {:ok, acc} ->
      with {:ok, %Stream{} = stream} <- Graph.resolve(doc, item),
           {:ok, bytes} <- Filters.decode(stream) do
        {:cont, {:ok, [bytes | acc]}}
      else
        {:ok, _other} -> {:halt, {:error, :invalid_page_contents}}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
    |> case do
      {:ok, chunks} -> {:ok, chunks |> Enum.reverse() |> Enum.join("\n")}
      error -> error
    end
  end

  defp build_nup_sheet(target, group, cfg) do
    {xobjects, commands} =
      group
      |> Enum.with_index()
      |> Enum.reduce({%{}, []}, fn {{form_ref, bbox}, idx}, {xobjs, cmds} ->
        name = "PFNUp#{idx}"
        cmd = nup_cell_command(name, bbox, idx, cfg)
        {Map.put(xobjs, name, form_ref), [cmd | cmds]}
      end)

    filters = if target.compress, do: [:flate], else: []
    content_stream = Stream.new(Enum.reverse(commands), filters: filters)
    {target, content_ref} = Document.add_object(target, content_stream)

    page_dict = %{
      "Type" => {:name, "Page"},
      "Parent" => target.pages_reference,
      "MediaBox" => [0, 0, cfg.page_w, cfg.page_h],
      "Resources" => %{"XObject" => xobjects},
      "Contents" => content_ref
    }

    {target, page_ref} = Document.add_object(target, page_dict)
    {page_ref, target}
  end

  defp nup_cell_command(name, [bx0, by0, bx1, by1], idx, cfg) do
    col = rem(idx, cfg.cols)
    row = div(idx, cfg.cols)
    cell_x = cfg.margin + col * (cfg.cell_w + cfg.gap)
    cell_y = cfg.page_h - cfg.margin - (row + 1) * cfg.cell_h - row * cfg.gap

    bw = max(bx1 - bx0, 1)
    bh = max(by1 - by0, 1)
    scale = min(cfg.cell_w / bw, cfg.cell_h / bh)
    tx = cell_x + (cfg.cell_w - bw * scale) / 2 - bx0 * scale
    ty = cell_y + (cfg.cell_h - bh * scale) / 2 - by0 * scale

    draw = [
      "q ",
      Enum.map_join([scale, 0, 0, scale, tx, ty], " ", &Serializer.encode/1),
      " cm /",
      name,
      " Do Q\n"
    ]

    if cfg.border do
      [
        draw,
        "q 0.5 w 0.75 G ",
        Enum.map_join([cell_x, cell_y, cfg.cell_w, cfg.cell_h], " ", &Serializer.encode/1),
        " re S Q\n"
      ]
    else
      draw
    end
  end

  # ---------------------------------------------------------------------------
  # 12. Advanced Operations (Repair, Attachments, Page Labels, Viewer Prefs)
  # ---------------------------------------------------------------------------

  @doc """
  Rebuilds a damaged or valid PDF with a fresh cross-reference table and deterministic `/ID`.
  """
  defdelegate repair(source, options \\ []), to: Advanced

  @doc "Same as `repair/2`, raising on error."
  defdelegate repair!(source, options \\ []), to: Advanced

  @doc """
  Embeds a file into an existing PDF's `/Catalog /Names /EmbeddedFiles` tree,
  preserving existing attachments.
  """
  defdelegate add_attachment(source, filename, data, options \\ []), to: Advanced

  @doc "Same as `add_attachment/4`, raising on error."
  defdelegate add_attachment!(source, filename, data, options \\ []), to: Advanced

  @doc """
  Removes embedded file attachments from a PDF (all by default, or specific `:names`).
  """
  defdelegate remove_attachments(source, options \\ []), to: Advanced

  @doc "Same as `remove_attachments/2`, raising on error."
  defdelegate remove_attachments!(source, options \\ []), to: Advanced

  @doc """
  Writes the PDF `/Catalog /PageLabels` number tree.
  """
  defdelegate set_page_labels(source, specs, options \\ []), to: Advanced

  @doc "Same as `set_page_labels/3`, raising on error."
  defdelegate set_page_labels!(source, specs, options \\ []), to: Advanced

  @doc """
  Sets `/Catalog /ViewerPreferences` and optional `/PageLayout` / `/PageMode` entries.
  """
  defdelegate set_viewer_preferences(source, prefs, options \\ []), to: Advanced

  @doc "Same as `set_viewer_preferences/3`, raising on error."
  defdelegate set_viewer_preferences!(source, prefs, options \\ []), to: Advanced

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

  defp validate_enum(value, allowed, error_tag) do
    if value in allowed, do: {:ok, value}, else: {:error, {error_tag, value}}
  end

  defp validate_rect([x0, y0, x1, y1])
       when is_number(x0) and is_number(y0) and is_number(x1) and is_number(y1) and x1 > x0 and
              y1 > y0 do
    {:ok, [x0, y0, x1, y1]}
  end

  defp validate_rect(other), do: {:error, {:invalid_rect, other}}

  defp resolve_page_indices(:all, count) when count > 0, do: {:ok, Enum.to_list(1..count//1)}
  defp resolve_page_indices(:all, _count), do: {:error, :empty_document}

  defp resolve_page_indices(%Range{} = range, count),
    do: resolve_page_indices(Enum.to_list(range), count)

  defp resolve_page_indices([], _count), do: {:error, :empty_page_selection}

  defp resolve_page_indices(indices, count) when is_list(indices) do
    Enum.reduce_while(indices, {:ok, []}, fn idx, {:ok, acc} ->
      cond do
        not is_integer(idx) -> {:halt, {:error, {:invalid_page_index, idx}}}
        idx < 1 or idx > count -> {:halt, {:error, {:page_out_of_range, idx, count}}}
        true -> {:cont, {:ok, [idx | acc]}}
      end
    end)
    |> case do
      {:ok, list} -> {:ok, Enum.reverse(list)}
      error -> error
    end
  end

  defp resolve_page_indices(selection, _count), do: {:error, {:invalid_page_selection, selection}}

  defp fetch_page(pages, page_number) when page_number >= 1 and page_number <= length(pages) do
    {:ok, Enum.at(pages, page_number - 1)}
  end

  defp fetch_page(pages, page_number),
    do: {:error, {:page_out_of_range, page_number, length(pages)}}

  defp resolve_page_box(doc, page_dict) do
    case Graph.resolve!(doc, page_dict["CropBox"] || page_dict["MediaBox"]) do
      [x0, y0, x1, y1] = box
      when is_number(x0) and is_number(y0) and is_number(x1) and is_number(y1) ->
        box

      _ ->
        [0, 0, 612, 792]
    end
  end

  defp page_content_refs(doc, page_dict) do
    case Graph.resolve!(doc, page_dict["Contents"]) do
      nil -> []
      %Stream{} -> [page_dict["Contents"]]
      list when is_list(list) -> list
      _ -> []
    end
  end

  defp update_annots_key(dict, []), do: Map.delete(dict, "Annots")
  defp update_annots_key(dict, annots), do: Map.put(dict, "Annots", annots)

  defp unique_name(map, name),
    do: if(Map.has_key?(map, name), do: unique_name(map, name <> "_"), else: name)

  defp rotation_matrix(angle) when angle == 0, do: {1, 0, 0, 1}

  defp rotation_matrix(angle) do
    rad = angle * :math.pi() / 180.0
    cos_a = Float.round(:math.cos(rad), 6)
    sin_a = Float.round(:math.sin(rad), 6)
    {cos_a, sin_a, -sin_a, cos_a}
  end

  defp color_fill_op(%Color{space: :gray, components: [g]}), do: "#{Serializer.encode(g)} g"

  defp color_fill_op(%Color{space: :rgb, components: [r, g, b]}),
    do: "#{Serializer.encode(r)} #{Serializer.encode(g)} #{Serializer.encode(b)} rg"

  defp annotation_color(%Color{space: :gray, components: [g]}), do: [g, g, g]
  defp annotation_color(%Color{space: :rgb, components: [r, g, b]}), do: [r, g, b]
  defp annotation_color(_), do: [1, 1, 0]

  defp field_kind(%{"FT" => {:name, "Btn"}, "Ff" => f})
       when is_integer(f) and Bitwise.band(f, 32_768) == 0,
       do: :checkbox

  defp field_kind(%{"FT" => {:name, "Btn"}, "Ff" => f})
       when is_integer(f) and Bitwise.band(f, 32_768) != 0,
       do: :radio

  defp field_kind(%{"FT" => {:name, "Btn"}}), do: :checkbox
  defp field_kind(_), do: :text

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)

  defp maybe_put_encoded(map, _key, nil), do: map
  defp maybe_put_encoded(map, key, value), do: Map.put(map, key, StringEncoding.auto(value))

  defp modified(doc), do: %{doc | source_info: Map.put(doc.source_info, :modified, true)}
end
