defmodule PaperForge.PDF.Transformation do
  @moduledoc """
  Applies page-level and metadata transformations to `%PaperForge.Document{}` graphs.

  Supports deleting, reordering, and rotating pages, updating Info dictionary
  metadata, normalizing inherited page attributes and unreachable objects, and
  adding text watermarks.
  """

  alias PaperForge.{Color, Document, Metadata, Reference, Serializer, Stream, StringEncoding}
  alias PaperForge.PDF.Graph

  def delete_pages(document, selection) do
    pages = pages(document)
    indexes = indexes(selection, length(pages)) |> MapSet.new()

    retained =
      pages
      |> Enum.with_index(1)
      |> Enum.reject(fn {_, index} -> MapSet.member?(indexes, index) end)
      |> Enum.map(&elem(&1, 0))

    document |> Graph.flatten(retained) |> modified()
  end

  def reorder_pages(document, selection) do
    pages = pages(document)
    indexes = indexes(selection, length(pages))

    unless Enum.sort(indexes) == Enum.to_list(1..length(pages)//1),
      do: raise(ArgumentError, "page order must contain every page exactly once")

    document |> Graph.flatten(Enum.map(indexes, &Enum.at(pages, &1 - 1))) |> modified()
  end

  def rotate_pages(document, selection, angle) do
    unless is_integer(angle) and rem(angle, 90) == 0,
      do: raise(ArgumentError, "rotation must be a multiple of 90 degrees")

    pages = pages(document)
    indexes = indexes(selection, length(pages)) |> MapSet.new()

    pages =
      pages
      |> Enum.with_index(1)
      |> Enum.map(fn {page, index} ->
        if MapSet.member?(indexes, index) do
          rotate_page(document, page, angle)
        else
          page
        end
      end)

    document |> Graph.flatten(pages) |> modified()
  end

  defp rotate_page(document, page, angle) do
    rotation = Graph.resolve!(document, Map.get(page.dictionary, "Rotate", 0))
    unless is_integer(rotation), do: raise(ArgumentError, "invalid page rotation")

    %{
      page
      | dictionary: Map.put(page.dictionary, "Rotate", Integer.mod(rotation + angle, 360))
    }
  end

  def update_metadata(document, options) do
    encoded = options |> Metadata.new() |> Metadata.to_dictionary()

    mapping = %{
      title: "Title",
      author: "Author",
      subject: "Subject",
      keywords: "Keywords",
      creator: "Creator",
      producer: "Producer",
      creation_date: "CreationDate",
      modification_date: "ModDate"
    }

    keys = Enum.map(options, fn {key, _} -> Map.fetch!(mapping, key) end)
    existing = Graph.resolve!(document, document.info_reference) || %{}
    value = Map.merge(Map.drop(existing, keys), Map.take(encoded, keys))

    document =
      if document.info_reference do
        Document.update_object(document, document.info_reference, fn _ -> value end)
      else
        {document, reference} = Document.add_object(document, value)
        %{document | info_reference: reference}
      end

    modified(document)
  end

  def normalize(document) do
    document = Graph.flatten(document, pages(document))
    reachable = Graph.reachable(document, [document.root_reference, document.info_reference])

    objects =
      Map.filter(document.objects, fn {id, object} ->
        MapSet.member?(reachable, Reference.new(id, object.generation))
      end)

    modified(%{document | objects: objects})
  end

  @watermark_positions [:center, :tiled, :top, :bottom]
  @watermark_layers [:foreground, :background]

  def add_watermark(document, text, options \\ []) do
    unless is_binary(text) and text != "",
      do: raise(ArgumentError, "watermark text cannot be empty")

    config = parse_watermark_options!(text, options)
    pages = pages(document)
    selected = indexes(config.pages, length(pages)) |> MapSet.new()

    {document, font} =
      Document.add_object(document, %{
        "Type" => {:name, "Font"},
        "Subtype" => {:name, "Type1"},
        "BaseFont" => {:name, "Helvetica-Bold"},
        "Encoding" => {:name, "WinAnsiEncoding"}
      })

    {document, state} =
      Document.add_object(document, %{
        "Type" => {:name, "ExtGState"},
        "ca" => config.opacity,
        "CA" => config.opacity
      })

    document = Graph.flatten(document, pages)

    pages
    |> Enum.with_index(1)
    |> Enum.reduce(document, fn {page, index}, acc ->
      if MapSet.member?(selected, index) do
        watermark_page(acc, page, {font, state}, config)
      else
        acc
      end
    end)
    |> modified()
  end

  defp parse_watermark_options!(text, options) do
    config = %{
      text: StringEncoding.literal(text),
      raw_text: text,
      size: Keyword.get(options, :size, 36),
      opacity: Keyword.get(options, :opacity, 0.2),
      angle: Keyword.get(options, :angle, 0),
      color: Keyword.get(options, :color, Color.gray(0.5)),
      position: Keyword.get(options, :position, :center),
      layer: Keyword.get(options, :layer, :foreground),
      pages: Keyword.get(options, :pages, :all)
    }

    validate_watermark_options!(config)
    config
  end

  defp validate_watermark_options!(cfg) do
    validate_watermark_numbers!(cfg)
    unless match?(%Color{}, cfg.color), do: raise(ArgumentError, "invalid watermark color")

    unless cfg.position in @watermark_positions,
      do: raise(ArgumentError, "invalid watermark position: #{inspect(cfg.position)}")

    unless cfg.layer in @watermark_layers,
      do: raise(ArgumentError, "invalid watermark layer: #{inspect(cfg.layer)}")
  end

  defp validate_watermark_numbers!(cfg) do
    unless is_number(cfg.size) and cfg.size > 0,
      do: raise(ArgumentError, "invalid watermark size or opacity")

    unless is_number(cfg.opacity) and cfg.opacity >= 0 and cfg.opacity <= 1,
      do: raise(ArgumentError, "invalid watermark size or opacity")

    unless is_number(cfg.angle), do: raise(ArgumentError, "invalid watermark angle")
  end

  defp watermark_page(document, page, {font, state}, config) do
    resources = Graph.resolve!(document, page.dictionary["Resources"]) || %{}
    fonts = Graph.resolve!(document, resources["Font"]) || %{}
    states = Graph.resolve!(document, resources["ExtGState"]) || %{}
    font_name = unique_name(fonts, "PFWatermark")
    state_name = unique_name(states, "PFWatermarkGS")
    box = resolve_watermark_box!(document, page)
    body = build_watermark_body(box, font_name, state_name, config)
    contents = page_contents(document, page)
    {document, updated_contents} = apply_watermark_layer(document, contents, body, config.layer)

    Document.update_object(document, page.reference, fn value ->
      value
      |> Map.put(
        "Resources",
        resources
        |> Map.put("Font", Map.put(fonts, font_name, font))
        |> Map.put("ExtGState", Map.put(states, state_name, state))
      )
      |> Map.put("Contents", updated_contents)
    end)
  end

  defp resolve_watermark_box!(document, page) do
    box = Graph.resolve!(document, page.dictionary["CropBox"] || page.dictionary["MediaBox"])

    unless is_list(box) and length(box) == 4 and Enum.all?(box, &is_number/1),
      do: raise(ArgumentError, "invalid page box")

    box
  end

  defp apply_watermark_layer(document, contents, body, :foreground) do
    filters = if(document.compress, do: [:flate], else: [])
    {document, before} = Document.add_object(document, Stream.new("q\n"))

    {document, after_ref} =
      Document.add_object(document, Stream.new(["Q\n", body], filters: filters))

    {document, [before | contents] ++ [after_ref]}
  end

  defp apply_watermark_layer(document, contents, body, :background) do
    filters = if(document.compress, do: [:flate], else: [])
    {document, bg_ref} = Document.add_object(document, Stream.new(body, filters: filters))
    {document, [bg_ref | contents]}
  end

  defp build_watermark_body(box, font_name, state_name, config) do
    positions = watermark_positions(box, config)
    color_op = watermark_color_op(config.color)
    {a, b, c, d} = rotation_matrix(config.angle)
    encoded_text = Serializer.encode(config.text)
    encoded_size = Serializer.encode(config.size)

    draws =
      Enum.map(positions, fn {x, y} ->
        [
          "BT\n/",
          font_name,
          " ",
          encoded_size,
          " Tf\n",
          Enum.map_intersperse([a, b, c, d, x, y], " ", &Serializer.encode/1),
          " Tm\n",
          encoded_text,
          " Tj\nET\n"
        ]
      end)

    IO.iodata_to_binary([
      "/Artifact BMC\nq\n/",
      state_name,
      " gs\n",
      color_op,
      "\n",
      draws,
      "Q\nEMC\n"
    ])
  end

  defp watermark_positions([x0, y0, x1, y1], %{position: :tiled, raw_text: raw, size: size}) do
    step_x = max(byte_size(raw) * size * 0.65 + 48, 160)
    step_y = max(size * 3.5, 120)
    xs = stream_steps(x0 + 40, x1 - 40, step_x)
    ys = stream_steps(y0 + 40, y1 - 40, step_y)
    for y <- ys, x <- xs, do: {x, y}
  end

  defp watermark_positions([x0, y0, x1, y1], %{position: position, text: text, size: size} = cfg) do
    text_w = byte_size(text) * size * 0.5
    {a, b, _c, _d} = rotation_matrix(cfg.angle)
    cx = (x0 + x1) / 2

    cy =
      case position do
        :center -> (y0 + y1) / 2
        :top -> y1 - max(size * 2, 48)
        :bottom -> y0 + max(size * 2, 48)
      end

    [{cx - text_w / 2 * a, cy - text_w / 2 * b}]
  end

  defp stream_steps(start, stop, step) when start <= stop do
    Elixir.Stream.iterate(start, &(&1 + step)) |> Enum.take_while(&(&1 <= stop))
  end

  defp stream_steps(start, _stop, _step), do: [start]

  defp rotation_matrix(angle) when angle == 0, do: {1, 0, 0, 1}

  defp rotation_matrix(angle) do
    rad = angle * :math.pi() / 180.0
    cos_a = Float.round(:math.cos(rad), 6)
    sin_a = Float.round(:math.sin(rad), 6)
    {cos_a, sin_a, -sin_a, cos_a}
  end

  defp watermark_color_op(%Color{space: :gray, components: [g]}) do
    "#{Serializer.encode(g)} g"
  end

  defp watermark_color_op(%Color{space: :rgb, components: [r, g, b]}) do
    "#{Serializer.encode(r)} #{Serializer.encode(g)} #{Serializer.encode(b)} rg"
  end

  defp page_contents(document, page) do
    case Graph.resolve!(document, page.dictionary["Contents"]) do
      nil -> []
      %Stream{} -> [page.dictionary["Contents"]]
      list when is_list(list) -> list
      _ -> raise ArgumentError, "invalid page contents"
    end
  end

  defp unique_name(map, name),
    do: if(Map.has_key?(map, name), do: unique_name(map, name <> "_"), else: name)

  defp pages(document) do
    case Graph.pages(document) do
      {:ok, pages} -> pages
      {:error, reason} -> raise ArgumentError, "invalid page tree: #{inspect(reason)}"
    end
  end

  defp indexes(:all, count), do: Enum.to_list(1..count//1)
  defp indexes(%Range{} = range, count), do: indexes(Enum.to_list(range), count)

  defp indexes(selection, count) when is_list(selection) do
    unless Enum.all?(selection, &(is_integer(&1) and &1 > 0 and &1 <= count)),
      do: raise(ArgumentError, "page index out of range")

    unless length(Enum.uniq(selection)) == length(selection),
      do: raise(ArgumentError, "duplicate page indexes")

    selection
  end

  defp indexes(_, _), do: raise(ArgumentError, "invalid page selection")

  defp modified(document),
    do: %{document | source_info: Map.put(document.source_info, :modified, true)}
end
