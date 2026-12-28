defmodule PaperForge.PDF.Diff do
  @moduledoc """
  Structural and text diff engine for comparing two PDF documents.

  `PaperForge.PDF.Diff` compares two PDF sources (`PaperForge.Document`, raw PDF
  binaries, or filesystem paths) across:

  - page count;
  - Info dictionary metadata (added, removed, and changed keys);
  - per-page extracted text lines (via `PaperForge.PDF.Inspection.extract_text/2`
    and Myers line diffing);
  - embedded `/EmbeddedFiles` attachments (added, removed, and content-changed);
  - digital signature counts.

  ## Example

      {:ok, report} = PaperForge.PDF.Diff.diff(left_pdf, right_pdf)
      report.identical?
      #=> false
  """

  alias PaperForge.{Document, StringEncoding}
  alias PaperForge.PDF.{Inspection, Parser}

  @type source :: Document.t() | binary() | Path.t()
  @type page_status :: :unchanged | :modified | :added | :removed

  @type page_diff :: %{
          page: pos_integer(),
          status: page_status(),
          added_lines: [binary()],
          removed_lines: [binary()]
        }

  @type report :: %{
          page_count: %{
            left: non_neg_integer(),
            right: non_neg_integer(),
            changed?: boolean()
          },
          metadata: %{
            added: map(),
            removed: map(),
            changed: %{optional(binary()) => %{left: term(), right: term()}}
          },
          pages: [page_diff()],
          attachments: %{
            added: [binary()],
            removed: [binary()],
            changed: [binary()]
          },
          signatures: %{
            left_count: non_neg_integer(),
            right_count: non_neg_integer(),
            changed?: boolean()
          },
          identical?: boolean()
        }

  @allowed_options [:parse_options]

  @doc """
  Compares `left_source` and `right_source` and returns a structured diff report.

  Both sources may be a `%PaperForge.Document{}`, a raw PDF binary, or a file path.

  ## Options

  - `:parse_options` — keyword list forwarded to the PDF parser
    when loading binary or file path sources.
  """
  @spec diff(source(), source(), keyword()) :: {:ok, report()} | {:error, term()}
  def diff(left_source, right_source, options \\ [])

  def diff(left_source, right_source, options) when is_list(options) do
    with :ok <- validate_options(options),
         parse_opts = Keyword.get(options, :parse_options, []),
         {:ok, left_doc} <- load_source(left_source, parse_opts),
         {:ok, right_doc} <- load_source(right_source, parse_opts) do
      compute_diff(left_doc, right_doc)
    end
  end

  def diff(_left_source, _right_source, options) do
    {:error, {:invalid_options, options}}
  end

  @doc """
  Bang variant of `diff/3`. Raises `ArgumentError` when diffing fails.
  """
  @spec diff!(source(), source(), keyword()) :: report()
  def diff!(left_source, right_source, options \\ []) do
    case diff(left_source, right_source, options) do
      {:ok, report} -> report
      {:error, reason} -> raise ArgumentError, "cannot diff PDFs: #{inspect(reason)}"
    end
  end

  # --- Option & Source Loading ---

  defp validate_options(options) do
    if Keyword.keyword?(options) do
      case Enum.reject(Keyword.keys(options), &(&1 in @allowed_options)) do
        [] ->
          validate_parse_options(Keyword.get(options, :parse_options, []))

        unknown ->
          {:error, {:unknown_options, unknown}}
      end
    else
      {:error, {:invalid_options, options}}
    end
  end

  defp validate_parse_options(parse_opts) when is_list(parse_opts) do
    if Keyword.keyword?(parse_opts), do: :ok, else: {:error, {:invalid_parse_options, parse_opts}}
  end

  defp validate_parse_options(parse_opts), do: {:error, {:invalid_parse_options, parse_opts}}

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

  # --- Core Diff Computation ---

  defp compute_diff(left_doc, right_doc) do
    left_pages = Inspection.extract_text(left_doc)
    right_pages = Inspection.extract_text(right_doc)

    left_count = length(left_pages)
    right_count = length(right_pages)

    page_count = %{
      left: left_count,
      right: right_count,
      changed?: left_count != right_count
    }

    metadata = diff_metadata(left_doc, right_doc)
    pages = diff_pages(left_pages, right_pages)
    attachments = diff_attachments(left_doc, right_doc)
    signatures = diff_signatures(left_doc, right_doc)

    identical? =
      not page_count.changed? and
        metadata_identical?(metadata) and
        Enum.all?(pages, &(&1.status == :unchanged)) and
        attachments_identical?(attachments) and
        not signatures.changed?

    {:ok,
     %{
       page_count: page_count,
       metadata: metadata,
       pages: pages,
       attachments: attachments,
       signatures: signatures,
       identical?: identical?
     }}
  catch
    {:pdf_error, reason} -> {:error, reason}
  end

  # --- Metadata Diff ---

  defp diff_metadata(left_doc, right_doc) do
    left_meta = normalize_metadata(Inspection.metadata(left_doc))
    right_meta = normalize_metadata(Inspection.metadata(right_doc))

    left_keys = MapSet.new(Map.keys(left_meta))
    right_keys = MapSet.new(Map.keys(right_meta))

    added =
      right_keys
      |> MapSet.difference(left_keys)
      |> Map.new(&{&1, Map.fetch!(right_meta, &1)})

    removed =
      left_keys
      |> MapSet.difference(right_keys)
      |> Map.new(&{&1, Map.fetch!(left_meta, &1)})

    changed =
      left_keys
      |> MapSet.intersection(right_keys)
      |> Enum.reduce(%{}, fn key, acc ->
        left_val = Map.fetch!(left_meta, key)
        right_val = Map.fetch!(right_meta, key)

        if left_val == right_val do
          acc
        else
          Map.put(acc, key, %{left: left_val, right: right_val})
        end
      end)

    %{added: added, removed: removed, changed: changed}
  end

  defp normalize_metadata(meta) when is_map(meta) do
    Map.new(meta, fn {key, value} -> {key, decode_metadata_value(value)} end)
  end

  defp decode_metadata_value(value) when is_binary(value), do: StringEncoding.decode(value)
  defp decode_metadata_value({:hex_string, _} = value), do: StringEncoding.decode(value)
  defp decode_metadata_value(value), do: value

  defp metadata_identical?(%{added: added, removed: removed, changed: changed}) do
    map_size(added) == 0 and map_size(removed) == 0 and map_size(changed) == 0
  end

  # --- Page Text Diff ---

  defp diff_pages(left_pages, right_pages) do
    left_by_page = Map.new(left_pages, fn %{page: idx, text: text} -> {idx, text} end)
    right_by_page = Map.new(right_pages, fn %{page: idx, text: text} -> {idx, text} end)

    max_pages = max(length(left_pages), length(right_pages))

    if max_pages == 0 do
      []
    else
      Enum.map(1..max_pages, fn idx ->
        compare_page(idx, Map.fetch(left_by_page, idx), Map.fetch(right_by_page, idx))
      end)
    end
  end

  defp compare_page(idx, :error, {:ok, right_text}) do
    %{
      page: idx,
      status: :added,
      added_lines: split_lines(right_text),
      removed_lines: []
    }
  end

  defp compare_page(idx, {:ok, left_text}, :error) do
    %{
      page: idx,
      status: :removed,
      added_lines: [],
      removed_lines: split_lines(left_text)
    }
  end

  defp compare_page(idx, {:ok, text}, {:ok, text}) do
    %{
      page: idx,
      status: :unchanged,
      added_lines: [],
      removed_lines: []
    }
  end

  defp compare_page(idx, {:ok, left_text}, {:ok, right_text}) do
    {removed_lines, added_lines} = diff_lines(split_lines(left_text), split_lines(right_text))
    status = if added_lines == [] and removed_lines == [], do: :unchanged, else: :modified

    %{
      page: idx,
      status: status,
      added_lines: added_lines,
      removed_lines: removed_lines
    }
  end

  defp split_lines(""), do: []
  defp split_lines(text) when is_binary(text), do: String.split(text, ~r/\r\n|\r|\n/)

  defp diff_lines(left_lines, right_lines) do
    List.myers_difference(left_lines, right_lines)
    |> Enum.reduce({[], []}, fn
      {:del, lines}, {removed, added} -> {removed ++ lines, added}
      {:ins, lines}, {removed, added} -> {removed, added ++ lines}
      {:eq, _lines}, acc -> acc
    end)
  end

  # --- Attachments Diff ---

  defp diff_attachments(left_doc, right_doc) do
    left_map = attachment_fingerprints(left_doc)
    right_map = attachment_fingerprints(right_doc)

    left_names = MapSet.new(Map.keys(left_map))
    right_names = MapSet.new(Map.keys(right_map))

    added = right_names |> MapSet.difference(left_names) |> Enum.sort()
    removed = left_names |> MapSet.difference(right_names) |> Enum.sort()

    changed =
      left_names
      |> MapSet.intersection(right_names)
      |> Enum.filter(fn name -> Map.fetch!(left_map, name) != Map.fetch!(right_map, name) end)
      |> Enum.sort()

    %{added: added, removed: removed, changed: changed}
  end

  defp attachment_fingerprints(doc) do
    doc
    |> Inspection.extract_attachments()
    |> Map.new(fn attachment ->
      name = attachment.name || attachment.filename

      fingerprint =
        :crypto.hash(
          :sha256,
          :erlang.term_to_binary(
            {attachment.filename, attachment.mime_type, attachment.relationship, attachment.data},
            [:deterministic]
          )
        )

      {name, fingerprint}
    end)
  end

  defp attachments_identical?(%{added: [], removed: [], changed: []}), do: true
  defp attachments_identical?(_), do: false

  # --- Signatures Diff ---

  defp diff_signatures(left_doc, right_doc) do
    left_count = length(Inspection.signatures(left_doc))
    right_count = length(Inspection.signatures(right_doc))

    %{
      left_count: left_count,
      right_count: right_count,
      changed?: left_count != right_count
    }
  end
end
