defmodule PaperForge.PDF.Parser do
  @moduledoc false
  alias PaperForge.{Document, FontRegistry, ImageRegistry, Reference}
  alias PaperForge.PDF.{Filters, Reader, Syntax}
  alias PaperForge.Runtime.{CircuitBreaker, Guard}

  @spec parse(binary(), keyword()) :: {:ok, Document.t()} | {:error, term()}
  def parse(pdf, options \\ [])

  def parse(pdf, options) when is_binary(pdf) and is_list(options) do
    CircuitBreaker.protect(
      {:pdf_parser, :crypto.hash(:sha256, pdf)},
      fn -> guarded_parse(pdf, options) end,
      Keyword.take(options, [:failure_threshold, :reset_after_ms]) ++ [trip_on: :runtime]
    )
  end

  def parse(_, _), do: {:error, :invalid_pdf_header}

  defp guarded_parse(pdf, options) do
    case Guard.run(:import, fn -> parse_with_limits(pdf, options) end,
           timeout: Keyword.get(options, :timeout, :infinity)
         ) do
      {:ok, result} -> result
      {:error, reason} -> {:error, reason}
    end
  end

  defp parse_with_limits(pdf, options) do
    limits = parse_limits(pdf, options)
    version = header_version(pdf)
    {objects, trailer, structure} = Reader.read(pdf, limits, options)

    if map_size(objects) > limits.max_objects,
      do: Syntax.fail({:max_objects_exceeded, limits.max_objects})

    {decoded_bytes, linearized, max_object_id} = inspect_objects(objects, limits)

    structure =
      Map.merge(structure, %{linearized: linearized, decoded_stream_bytes: decoded_bytes})

    root = trailer["Root"]
    {catalog, pages} = catalog_and_pages(objects, root)

    version =
      case catalog["Version"] do
        {:name, override}
        when override in ["1.0", "1.1", "1.2", "1.3", "1.4", "1.5", "1.6", "1.7", "2.0"] ->
          max(version, override)

        _ ->
          version
      end

    document = %Document{
      objects: objects,
      next_object_id: max_object_id + 1,
      root_reference: root,
      pages_reference: pages,
      info_reference: trailer["Info"],
      pdf_version: version,
      font_registry: FontRegistry.new(),
      image_registry: ImageRegistry.new(),
      outlines_reference: catalog["Outlines"],
      source_info: Map.merge(structure, %{file_size: byte_size(pdf), trailer: trailer})
    }

    {:ok, document}
  catch
    {:pdf_error, reason} -> {:error, reason}
  end

  defp inspect_objects(objects, limits) do
    max_stream_size = limits.max_stream_size
    max_total = limits.max_total_decoded_bytes
    z = :zlib.open()

    try do
      {decoded_bytes, linearized, max_id} =
        Enum.reduce(objects, {0, false, nil}, fn {id, object}, {total, lin?, max_id} ->
          value = object.value
          next_total = total + validate_stream(value, max_stream_size, z)

          if next_total > max_total,
            do: Syntax.fail({:max_total_decoded_bytes_exceeded, max_total})

          next_lin? = lin? or linearized_dict?(value)
          next_max_id = if max_id == nil or id > max_id, do: id, else: max_id
          {next_total, next_lin?, next_max_id}
        end)

      {decoded_bytes, linearized, max_id || 2}
    after
      :zlib.close(z)
    end
  end

  defp linearized_dict?(%{} = value) when not is_struct(value),
    do: is_number(value["Linearized"])

  defp linearized_dict?(_), do: false

  defp parse_limits(pdf, options) do
    max_file_size = Keyword.get(options, :max_file_size, 100_000_000)
    max_objects = Keyword.get(options, :max_objects, 500_000)
    max_total_decoded_bytes = Keyword.get(options, :max_total_decoded_bytes, 200_000_000)

    max_depth =
      Keyword.get(options, :max_recursion_depth, Keyword.get(options, :max_depth, 100))

    max_stream_size =
      Keyword.get(
        options,
        :max_uncompressed_stream_bytes,
        Keyword.get(options, :max_stream_size, 50_000_000)
      )

    unless valid_limit?(max_file_size) and valid_limit?(max_objects) and
             valid_limit?(max_total_decoded_bytes) and valid_limit?(max_depth) and
             valid_limit?(max_stream_size) do
      Syntax.fail(:invalid_parse_limits)
    end

    if byte_size(pdf) > max_file_size,
      do: Syntax.fail({:max_file_size_exceeded, max_file_size})

    %{
      max_file_size: max_file_size,
      max_objects: max_objects,
      max_total_decoded_bytes: max_total_decoded_bytes,
      max_depth: max_depth,
      max_stream_size: max_stream_size
    }
  end

  defp valid_limit?(value), do: is_integer(value) and value > 0

  defp header_version(<<"%PDF-1.", minor, delim, _rest::binary>>)
       when minor in ?0..?7 and delim in [?\r, ?\n, 0, ?\t, ?\s],
       do: <<"1.", minor>>

  defp header_version(<<"%PDF-2.0", delim, _rest::binary>>)
       when delim in [?\r, ?\n, 0, ?\t, ?\s],
       do: "2.0"

  defp header_version(_), do: Syntax.fail(:invalid_pdf_header)

  defp validate_stream(%PaperForge.Stream{} = stream, limit, z) do
    case Filters.decoded_size(stream, limit, z) do
      {:ok, size} -> size
      {:error, {:unsupported_stream_filter, _}} -> IO.iodata_length(stream.data)
      {:error, {:unsupported_predictor, _}} -> IO.iodata_length(stream.data)
      {:error, reason} -> Syntax.fail(reason)
    end
  end

  defp validate_stream(_, _, _), do: 0

  defp catalog_and_pages(objects, root) do
    catalog = resolve(objects, root)

    unless is_map(catalog) and catalog["Type"] == {:name, "Catalog"},
      do: Syntax.fail(:pdf_catalog_not_found)

    pages = catalog["Pages"]
    unless match?(%Reference{}, pages), do: Syntax.fail(:invalid_page_tree)
    page_root = resolve(objects, pages)

    unless is_map(page_root) and page_root["Type"] == {:name, "Pages"},
      do: Syntax.fail(:invalid_page_tree)

    {catalog, pages}
  end

  defp resolve(objects, %Reference{object_id: id, generation: generation}) do
    case objects[id] do
      %{generation: ^generation, value: value} -> value
      _ -> Syntax.fail({:broken_reference, id, generation})
    end
  end

  defp resolve(_, _), do: Syntax.fail(:invalid_required_reference)
end
