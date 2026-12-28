defmodule PaperForge.PDF.Redactor do
  @moduledoc """
  Physically redacts PII and sensitive text from PDF content streams and metadata.

  Unlike visual-only redaction (which draws an opaque box over existing text),
  `PaperForge.PDF.Redactor` decodes target page content streams, rewrites the
  string operands of PDF text-showing operators (`Tj`, `TJ`, `'`, `"`), and
  re-encodes the streams so the original sensitive bytes are permanently removed
  from the PDF.

  ## Built-in Pattern Presets

  - `:emails` — email addresses
  - `:credit_cards` — 13–19 digit payment card numbers (with optional spaces or hyphens)
  - `:ssn` — US Social Security Numbers (`XXX-XX-XXXX`)
  - `:curp` — Mexican CURP (18-character population registry code)
  - `:rfc` — Mexican RFC (taxpayer identification code)
  - `:phones` — international and North American phone numbers
  """

  import Bitwise

  alias PaperForge.Document
  alias PaperForge.PDF.{Filters, Graph, Parser}
  alias PaperForge.Reference
  alias PaperForge.Serializer
  alias PaperForge.Stream
  alias PaperForge.StringEncoding

  @white [0, 9, 10, 12, 13, 32]
  @delimiters @white ++ [?(, ?), ?<, ?>, ?[, ?], ?/, ?%]

  @allowed_options [:patterns, :replacement, :scrub_metadata, :pages, :compress]

  @sensitive_info_keys ["Title", "Author", "Subject", "Keywords", "Creator", "Producer"]

  @type preset :: :emails | :credit_cards | :ssn | :curp | :rfc | :phones
  @type pattern :: preset() | Regex.t() | binary()
  @type source :: Document.t() | binary()

  @doc """
  Redacts matched patterns from `source` (`%PaperForge.Document{}`, PDF binary, or file path).

  ## Options

  - `:patterns` — list of preset atoms (`:emails`, `:credit_cards`, `:ssn`, `:curp`,
    `:rfc`, `:phones`), `Regex.t()`, or literal `binary()` strings. Defaults to `[]`.
  - `:replacement` — replacement string (default `"[REDACTED]"`). Pass `""` to strip.
  - `:scrub_metadata` — when `true`, removes sensitive Info dictionary fields
    (`Title`, `Author`, `Subject`, `Keywords`, `Creator`, `Producer`) and redacts any
    remaining Info string entries. Defaults to `false`.
  - `:pages` — `:all` (default), a `Range.t()`, or a list of 1-based page numbers.
  - `:compress` — `:preserve` (default), `true`, or `false` controlling Flate
    re-compression of rewritten streams.
  """
  @spec redact(source(), keyword()) :: {:ok, Document.t()} | {:error, term()}
  def redact(source, options \\ [])

  def redact(source, options) when is_list(options) do
    with {:ok, config} <- validate_options(options),
         {:ok, document} <- load_document(source),
         {:ok, pages} <- Graph.pages(document),
         {:ok, target_pages} <- select_pages(pages, config.pages),
         {:ok, redacted_doc} <- redact_pages(document, target_pages, config) do
      {:ok, maybe_scrub_metadata(redacted_doc, config)}
    end
  end

  def redact(_source, _options), do: {:error, :invalid_options}

  @doc """
  Redacts matched patterns from `source` and raises `ArgumentError` on failure.
  """
  @spec redact!(source(), keyword()) :: Document.t()
  def redact!(source, options \\ []) do
    case redact(source, options) do
      {:ok, document} ->
        document

      {:error, reason} ->
        raise ArgumentError, "could not redact PDF: #{inspect(reason)}"
    end
  end

  # --- Source Loading & Option Validation ---

  defp load_document(%Document{} = document), do: {:ok, document}

  defp load_document(<<"%PDF-", _::binary>> = pdf), do: Parser.parse(pdf)

  defp load_document(path) when is_binary(path) do
    with {:ok, bytes} <- File.read(path) do
      Parser.parse(bytes)
    end
  end

  defp load_document(_other), do: {:error, :invalid_source}

  defp validate_options(options) do
    with :ok <- validate_option_keys(options),
         {:ok, patterns} <- compile_patterns(Keyword.get(options, :patterns, [])),
         {:ok, replacement} <-
           validate_replacement(Keyword.get(options, :replacement, "[REDACTED]")),
         {:ok, scrub_metadata} <-
           validate_boolean(Keyword.get(options, :scrub_metadata, false), :scrub_metadata),
         {:ok, compress} <- validate_compress(Keyword.get(options, :compress, :preserve)),
         pages = Keyword.get(options, :pages, :all),
         :ok <- validate_pages_option(pages) do
      {:ok,
       %{
         patterns: patterns,
         replacement: replacement,
         scrub_metadata: scrub_metadata,
         pages: pages,
         compress: compress
       }}
    end
  end

  defp validate_option_keys(options) do
    case Enum.find(Keyword.keys(options), &(&1 not in @allowed_options)) do
      nil -> :ok
      unknown -> {:error, {:unknown_option, unknown}}
    end
  end

  defp compile_patterns(patterns) when is_list(patterns) do
    Enum.reduce_while(patterns, {:ok, []}, fn item, {:ok, acc} ->
      case compile_pattern(item) do
        {:ok, compiled} -> {:cont, {:ok, [compiled | acc]}}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
    |> case do
      {:ok, list} -> {:ok, Enum.reverse(list)}
      error -> error
    end
  end

  defp compile_patterns(other), do: {:error, {:invalid_patterns, other}}

  defp compile_pattern(atom) when is_atom(atom) do
    case fetch_preset_pattern(atom) do
      {:ok, regex} -> {:ok, {:regex, regex}}
      :error -> {:error, {:invalid_pattern, atom}}
    end
  end

  defp compile_pattern(%Regex{} = regex), do: {:ok, {:regex, regex}}

  defp compile_pattern(literal) when is_binary(literal) and byte_size(literal) > 0 do
    {:ok, {:literal, literal}}
  end

  defp compile_pattern(other), do: {:error, {:invalid_pattern, other}}

  defp fetch_preset_pattern(:emails),
    do: {:ok, ~r/[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}/}

  defp fetch_preset_pattern(:credit_cards),
    do:
      {:ok, ~r/\b(?:\d{4}[ -]?\d{4}[ -]?\d{4}[ -]?\d{1,7}|\d{4}[ -]?\d{6}[ -]?\d{5}|\d{13,19})\b/}

  defp fetch_preset_pattern(:ssn), do: {:ok, ~r/\b\d{3}-\d{2}-\d{4}\b/}
  defp fetch_preset_pattern(:curp), do: {:ok, ~r/\b[A-Z]{4}\d{6}[HM][A-Z]{5}[A-Z0-9]\d\b/i}
  defp fetch_preset_pattern(:rfc), do: {:ok, ~r/\b[A-ZÑ&]{3,4}\d{6}[A-Z0-9]{3}\b/i}

  defp fetch_preset_pattern(:phones),
    do:
      {:ok,
       ~r/(?<!\d)(?:\+\d{1,3}[\s.-]?)?(?:\(\d{2,4}\)|\d{2,4})[\s.-]?\d{3,4}[\s.-]?\d{4}(?!\d)/}

  defp fetch_preset_pattern(_other), do: :error

  defp validate_replacement(value) when is_binary(value), do: {:ok, value}
  defp validate_replacement(other), do: {:error, {:invalid_replacement, other}}

  defp validate_boolean(value, _key) when is_boolean(value), do: {:ok, value}
  defp validate_boolean(other, key), do: {:error, {:invalid_option, key, other}}

  defp validate_compress(value) when value in [:preserve, true, false], do: {:ok, value}
  defp validate_compress(other), do: {:error, {:invalid_option, :compress, other}}

  defp validate_pages_option(:all), do: :ok
  defp validate_pages_option(%Range{}), do: :ok

  defp validate_pages_option(list) when is_list(list) do
    if Enum.all?(list, &(is_integer(&1) and &1 > 0)) do
      :ok
    else
      {:error, {:invalid_pages, list}}
    end
  end

  defp validate_pages_option(other), do: {:error, {:invalid_pages, other}}

  defp select_pages(pages, :all), do: {:ok, pages}

  defp select_pages(pages, %Range{} = range), do: select_pages(pages, Enum.to_list(range))

  defp select_pages(pages, indices) when is_list(indices) do
    count = length(pages)

    Enum.reduce_while(indices, {:ok, []}, fn idx, {:ok, acc} ->
      if idx >= 1 and idx <= count do
        {:cont, {:ok, [Enum.at(pages, idx - 1) | acc]}}
      else
        {:halt, {:error, {:page_out_of_range, idx}}}
      end
    end)
    |> case do
      {:ok, selected} -> {:ok, Enum.reverse(selected)}
      error -> error
    end
  end

  # --- Page & Stream Redaction ---

  defp redact_pages(document, _pages, %{patterns: []}), do: {:ok, document}

  defp redact_pages(document, pages, config) do
    Enum.reduce_while(pages, {:ok, {document, MapSet.new()}}, fn page, {:ok, {doc, seen}} ->
      case redact_page(doc, page, config, seen) do
        {:ok, updated_doc, updated_seen} -> {:cont, {:ok, {updated_doc, updated_seen}}}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
    |> case do
      {:ok, {doc, _seen}} -> {:ok, doc}
      error -> error
    end
  end

  defp redact_page(document, page, config, seen) do
    with {:ok, doc, seen} <-
           redact_contents(document, page.dictionary["Contents"], config, seen) do
      redact_form_xobjects(doc, page.dictionary["Resources"], config, seen)
    end
  end

  defp redact_contents(document, nil, _config, seen), do: {:ok, document, seen}

  defp redact_contents(document, %Reference{} = ref, config, seen) do
    case Graph.resolve(document, ref) do
      {:ok, %Stream{} = stream} ->
        redact_stream_ref(document, ref, stream, config, seen)

      {:ok, list} when is_list(list) ->
        redact_contents(document, list, config, seen)

      {:ok, nil} ->
        {:ok, document, seen}

      {:ok, _other} ->
        {:error, :invalid_page_contents}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp redact_contents(document, refs, config, seen) when is_list(refs) do
    Enum.reduce_while(refs, {:ok, document, seen}, fn item, {:ok, doc, acc_seen} ->
      case redact_contents(doc, item, config, acc_seen) do
        {:ok, next_doc, next_seen} -> {:cont, {:ok, next_doc, next_seen}}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
  end

  defp redact_contents(document, _other, _config, seen), do: {:ok, document, seen}

  defp redact_form_xobjects(document, nil, _config, seen), do: {:ok, document, seen}

  defp redact_form_xobjects(document, resources_ref, config, seen) do
    with {:ok, resources} <- Graph.resolve(document, resources_ref),
         true <- is_map(resources),
         {:ok, xobjects} <- Graph.resolve(document, resources["XObject"]),
         true <- is_map(xobjects) do
      Enum.reduce_while(xobjects, {:ok, document, seen}, fn {_name, ref}, {:ok, doc, acc_seen} ->
        redact_xobject_ref(doc, ref, config, acc_seen)
      end)
    else
      _ -> {:ok, document, seen}
    end
  end

  defp redact_xobject_ref(document, %Reference{} = ref, config, seen) do
    if MapSet.member?(seen, ref) do
      {:cont, {:ok, document, seen}}
    else
      redact_unseen_xobject(document, ref, config, seen)
    end
  end

  defp redact_xobject_ref(document, _other, _config, seen), do: {:cont, {:ok, document, seen}}

  defp redact_unseen_xobject(document, ref, config, seen) do
    case Graph.resolve(document, ref) do
      {:ok, %Stream{dictionary: %{"Subtype" => {:name, "Form"}}} = stream} ->
        redact_form_xobject_stream(document, ref, stream, config, seen)

      _ ->
        {:cont, {:ok, document, seen}}
    end
  end

  defp redact_form_xobject_stream(document, ref, stream, config, seen) do
    with {:ok, doc, next_seen} <- redact_stream_ref(document, ref, stream, config, seen),
         {:ok, doc, next_seen} <-
           redact_form_xobjects(doc, stream.dictionary["Resources"], config, next_seen) do
      {:cont, {:ok, doc, next_seen}}
    else
      {:error, reason} -> {:halt, {:error, reason}}
    end
  end

  defp redact_stream_ref(document, %Reference{} = ref, %Stream{} = stream, config, seen) do
    if MapSet.member?(seen, ref) do
      {:ok, document, seen}
    else
      do_redact_stream_ref(document, ref, stream, config, MapSet.put(seen, ref))
    end
  end

  defp do_redact_stream_ref(document, ref, stream, config, seen) do
    with {:ok, decoded} <- Filters.decode(stream) do
      rewritten = rewrite_content_stream(decoded, config)
      updated_doc = maybe_update_stream_object(document, ref, stream, decoded, rewritten, config)
      {:ok, updated_doc, seen}
    end
  end

  defp maybe_update_stream_object(document, _ref, _stream, decoded, decoded, _config),
    do: document

  defp maybe_update_stream_object(document, ref, stream, _decoded, rewritten, config) do
    updated_stream = rebuild_stream(stream, rewritten, config.compress)
    Document.update_object(document, ref, fn _ -> updated_stream end)
  end

  defp rebuild_stream(%Stream{} = stream, new_data, compress_mode) do
    originally_flate? = stream_flate?(stream)

    filters =
      case compress_mode do
        true -> [:flate]
        false -> []
        :preserve -> if originally_flate?, do: [:flate], else: []
      end

    clean_dict = Map.drop(stream.dictionary, ["Filter", "DecodeParms", "Length"])

    %Stream{
      dictionary: clean_dict,
      data: new_data,
      filters: filters
    }
  end

  defp stream_flate?(%Stream{filters: filters, dictionary: dict}) do
    :flate in filters or
      match?({:name, name} when name in ["FlateDecode", "Fl"], dict["Filter"]) or
      (is_list(dict["Filter"]) and
         Enum.any?(dict["Filter"], &match?({:name, n} when n in ["FlateDecode", "Fl"], &1)))
  end

  # --- Metadata Scrubbing ---

  defp maybe_scrub_metadata(document, %{scrub_metadata: false}), do: document

  defp maybe_scrub_metadata(%Document{} = document, config) do
    document
    |> scrub_info_object(config)
    |> scrub_catalog_xmp()
  end

  defp scrub_info_object(%Document{info_reference: nil} = document, _config), do: document

  defp scrub_info_object(%Document{info_reference: %Reference{} = ref} = document, config) do
    case Graph.resolve(document, ref) do
      {:ok, info_dict} when is_map(info_dict) ->
        scrubbed =
          info_dict
          |> Map.drop(@sensitive_info_keys)
          |> Map.new(fn {k, v} -> {k, redact_info_value(v, config)} end)

        Document.update_object(document, ref, fn _ -> scrubbed end)

      _ ->
        document
    end
  end

  defp redact_info_value(value, %{patterns: []}), do: value

  defp redact_info_value({:hex_string, _} = value, config) do
    decoded = safe_decode_pdf_string(value)
    redacted = apply_patterns(decoded, config)

    if redacted == decoded do
      value
    else
      StringEncoding.auto(redacted)
    end
  end

  defp redact_info_value(value, config) when is_binary(value) do
    decoded = safe_decode_pdf_string(value)
    redacted = apply_patterns(decoded, config)

    if redacted == decoded do
      value
    else
      StringEncoding.auto(redacted)
    end
  end

  defp redact_info_value(other, _config), do: other

  defp safe_decode_pdf_string(value) do
    StringEncoding.decode(value)
  rescue
    ArgumentError ->
      case value do
        {:hex_string, bytes} -> bytes
        bytes when is_binary(bytes) -> bytes
      end
  end

  defp scrub_catalog_xmp(%Document{root_reference: %Reference{} = root_ref} = document) do
    case Graph.resolve(document, root_ref) do
      {:ok, %{"Metadata" => _} = catalog} ->
        Document.update_object(document, root_ref, fn _ -> Map.delete(catalog, "Metadata") end)

      _ ->
        document
    end
  end

  defp scrub_catalog_xmp(document), do: document

  # --- Content Stream Tokenizer & Rewriter ---

  defp rewrite_content_stream(content, config) do
    content
    |> tokenize_stream([])
    |> rewrite_tokens([], config)
    |> Enum.map(&token_raw/1)
    |> IO.iodata_to_binary()
  end

  defp token_raw({:ws, raw}), do: raw
  defp token_raw({:inline_image, raw}), do: raw
  defp token_raw({:literal, _decoded, raw}), do: raw
  defp token_raw({:hex, _decoded, raw}), do: raw
  defp token_raw({:array, _elements, raw}), do: raw
  defp token_raw({:other, raw}), do: raw
  defp token_raw({:op, _word, raw}), do: raw

  defp rewrite_tokens([], acc, _config), do: Enum.reverse(acc)

  defp rewrite_tokens([{:op, op, _raw} = op_token | rest], acc, config)
       when op in ["Tj", "'", "\""] do
    updated_acc = rewrite_last_string_operand(acc, config)
    rewrite_tokens(rest, [op_token | updated_acc], config)
  end

  defp rewrite_tokens([{:op, "TJ", _raw} = op_token | rest], acc, config) do
    updated_acc = rewrite_last_array_operand(acc, config)
    rewrite_tokens(rest, [op_token | updated_acc], config)
  end

  defp rewrite_tokens([token | rest], acc, config) do
    rewrite_tokens(rest, [token | acc], config)
  end

  defp rewrite_last_string_operand(acc, config) do
    {ws_prefix, rest} = Enum.split_while(acc, &match?({:ws, _}, &1))

    case rest do
      [{:literal, decoded, _raw} | tail] ->
        redacted = apply_patterns(decoded, config)

        if redacted == decoded do
          acc
        else
          ws_prefix ++ [{:literal, redacted, encode_literal(redacted)} | tail]
        end

      [{:hex, decoded, _raw} | tail] ->
        redacted = apply_patterns(decoded, config)

        if redacted == decoded do
          acc
        else
          ws_prefix ++ [{:hex, redacted, encode_hex(redacted)} | tail]
        end

      _ ->
        acc
    end
  end

  defp rewrite_last_array_operand(acc, config) do
    {ws_prefix, rest} = Enum.split_while(acc, &match?({:ws, _}, &1))

    case rest do
      [{:array, elements, _raw} | tail] ->
        case rewrite_tj_array(elements, config) do
          :unchanged ->
            acc

          {:changed, new_elements, new_raw} ->
            ws_prefix ++ [{:array, new_elements, new_raw} | tail]
        end

      _ ->
        acc
    end
  end

  defp rewrite_tj_array(elements, config) do
    {rewritten_elements, any_changed?} =
      Enum.map_reduce(elements, false, fn elem, changed? ->
        rewrite_tj_element(elem, config, changed?)
      end)

    joined_after = join_array_strings(rewritten_elements)
    redacted_joined = apply_patterns(joined_after, config)

    cond do
      redacted_joined != joined_after ->
        encoded = encode_literal(redacted_joined)
        new_elem = {:literal, redacted_joined, encoded}
        {:changed, [new_elem], "[" <> encoded <> "]"}

      any_changed? ->
        new_raw = IO.iodata_to_binary(["[", Enum.map(rewritten_elements, &token_raw/1), "]"])
        {:changed, rewritten_elements, new_raw}

      true ->
        :unchanged
    end
  end

  defp rewrite_tj_element({:literal, decoded, _raw} = elem, config, changed?) do
    redacted = apply_patterns(decoded, config)

    if redacted == decoded do
      {elem, changed?}
    else
      {{:literal, redacted, encode_literal(redacted)}, true}
    end
  end

  defp rewrite_tj_element({:hex, decoded, _raw} = elem, config, changed?) do
    redacted = apply_patterns(decoded, config)

    if redacted == decoded do
      {elem, changed?}
    else
      {{:hex, redacted, encode_hex(redacted)}, true}
    end
  end

  defp rewrite_tj_element(elem, _config, changed?), do: {elem, changed?}

  defp join_array_strings(elements) do
    elements
    |> Enum.flat_map(fn
      {:literal, decoded, _} -> [decoded]
      {:hex, decoded, _} -> [decoded]
      _ -> []
    end)
    |> IO.iodata_to_binary()
  end

  # --- Pattern Application ---

  defp apply_patterns(text, %{patterns: patterns, replacement: replacement}) do
    Enum.reduce(patterns, text, fn
      {:regex, regex}, acc -> Regex.replace(regex, acc, replacement)
      {:literal, needle}, acc -> String.replace(acc, needle, replacement)
    end)
  end

  defp encode_literal(bytes) do
    bytes
    |> Serializer.encode()
    |> IO.iodata_to_binary()
  end

  defp encode_hex(bytes) do
    {:hex_string, bytes}
    |> Serializer.encode()
    |> IO.iodata_to_binary()
  end

  # --- Lossless Content Stream Tokenizer ---

  defp tokenize_stream(<<>>, acc), do: Enum.reverse(acc)

  defp tokenize_stream(<<c, _::binary>> = bin, acc) when c in @white do
    {ws, tail} = take_ws(bin, [])
    tokenize_stream(tail, [{:ws, ws} | acc])
  end

  defp tokenize_stream(<<"%", _::binary>> = bin, acc) do
    {comment, tail} = take_comment(bin, [])
    tokenize_stream(tail, [{:ws, comment} | acc])
  end

  defp tokenize_stream(<<"<<", rest::binary>>, acc) do
    tokenize_stream(rest, [{:other, "<<"} | acc])
  end

  defp tokenize_stream(<<">>", rest::binary>>, acc) do
    tokenize_stream(rest, [{:other, ">>"} | acc])
  end

  defp tokenize_stream(<<"(", rest::binary>>, acc) do
    {decoded, raw_inner, tail} = take_literal(rest, 1, [], [])
    raw = IO.iodata_to_binary(["(", raw_inner])
    tokenize_stream(tail, [{:literal, decoded, raw} | acc])
  end

  defp tokenize_stream(<<"<", rest::binary>>, acc) do
    {hex_digits, raw_inner, tail} = take_hex(rest, [], [])
    raw = IO.iodata_to_binary(["<", raw_inner])
    tokenize_stream(tail, [{:hex, decode_hex_bytes(hex_digits), raw} | acc])
  end

  defp tokenize_stream(<<"[", rest::binary>>, acc) do
    {elements, raw_inner, tail} = take_array(rest, [], [])
    raw = IO.iodata_to_binary(["[", raw_inner])
    tokenize_stream(tail, [{:array, elements, raw} | acc])
  end

  defp tokenize_stream(<<"]", rest::binary>>, acc) do
    tokenize_stream(rest, [{:other, "]"} | acc])
  end

  defp tokenize_stream(<<"/", rest::binary>>, acc) do
    {word, tail} = take_word(rest, [])
    tokenize_stream(tail, [{:other, "/" <> word} | acc])
  end

  defp tokenize_stream(bin, acc) do
    {word, tail} = take_word(bin, [])

    cond do
      word == "" ->
        <<byte, rest::binary>> = bin
        tokenize_stream(rest, [{:other, <<byte>>} | acc])

      word == "BI" ->
        {img_rest, after_img} = take_inline_image(tail, [])
        raw = IO.iodata_to_binary(["BI", img_rest])
        tokenize_stream(after_img, [{:inline_image, raw} | acc])

      true ->
        tokenize_stream(tail, [{:op, word, word} | acc])
    end
  end

  defp take_array(<<>>, elems, raw_acc) do
    {Enum.reverse(elems), Enum.reverse(raw_acc), <<>>}
  end

  defp take_array(<<"]", rest::binary>>, elems, raw_acc) do
    {Enum.reverse(elems), Enum.reverse([<<"]">> | raw_acc]), rest}
  end

  defp take_array(<<c, _::binary>> = bin, elems, raw_acc) when c in @white do
    {ws, tail} = take_ws(bin, [])
    take_array(tail, [{:ws, ws} | elems], [ws | raw_acc])
  end

  defp take_array(<<"%", _::binary>> = bin, elems, raw_acc) do
    {comment, tail} = take_comment(bin, [])
    take_array(tail, [{:ws, comment} | elems], [comment | raw_acc])
  end

  defp take_array(<<"(", rest::binary>>, elems, raw_acc) do
    {decoded, raw_inner, tail} = take_literal(rest, 1, [], [])
    raw = IO.iodata_to_binary(["(", raw_inner])
    take_array(tail, [{:literal, decoded, raw} | elems], [raw | raw_acc])
  end

  defp take_array(<<"<<", rest::binary>>, elems, raw_acc) do
    take_array(rest, [{:other, "<<"} | elems], ["<<" | raw_acc])
  end

  defp take_array(<<">>", rest::binary>>, elems, raw_acc) do
    take_array(rest, [{:other, ">>"} | elems], [">>" | raw_acc])
  end

  defp take_array(<<"<", rest::binary>>, elems, raw_acc) do
    {hex_digits, raw_inner, tail} = take_hex(rest, [], [])
    raw = IO.iodata_to_binary(["<", raw_inner])
    take_array(tail, [{:hex, decode_hex_bytes(hex_digits), raw} | elems], [raw | raw_acc])
  end

  defp take_array(<<"[", rest::binary>>, elems, raw_acc) do
    {nested, nested_raw, tail} = take_array(rest, [], [])
    raw = IO.iodata_to_binary(["[", nested_raw])
    take_array(tail, [{:array, nested, raw} | elems], [raw | raw_acc])
  end

  defp take_array(<<"/", rest::binary>>, elems, raw_acc) do
    {word, tail} = take_word(rest, [])
    raw = "/" <> word
    take_array(tail, [{:other, raw} | elems], [raw | raw_acc])
  end

  defp take_array(bin, elems, raw_acc) do
    {word, tail} = take_word(bin, [])

    if word == "" do
      <<byte, rest::binary>> = bin
      take_array(rest, [{:other, <<byte>>} | elems], [<<byte>> | raw_acc])
    else
      take_array(tail, [{:other, word} | elems], [word | raw_acc])
    end
  end

  defp take_ws(<<c, rest::binary>>, acc) when c in @white, do: take_ws(rest, [c | acc])
  defp take_ws(rest, acc), do: {acc |> Enum.reverse() |> :erlang.list_to_binary(), rest}

  defp take_comment(<<>>, acc), do: {acc |> Enum.reverse() |> :erlang.list_to_binary(), <<>>}

  defp take_comment(<<"\r\n", rest::binary>>, acc) do
    {IO.iodata_to_binary([Enum.reverse(acc), "\r\n"]), rest}
  end

  defp take_comment(<<c, rest::binary>>, acc) when c in [?\n, ?\r] do
    {IO.iodata_to_binary([Enum.reverse(acc), <<c>>]), rest}
  end

  defp take_comment(<<c, rest::binary>>, acc), do: take_comment(rest, [c | acc])

  defp take_word(<<c, rest::binary>>, acc) when c not in @delimiters do
    take_word(rest, [c | acc])
  end

  defp take_word(rest, acc), do: {acc |> Enum.reverse() |> :erlang.list_to_binary(), rest}

  defp take_hex(<<>>, digits, raw) do
    {digits |> Enum.reverse() |> :erlang.list_to_binary(), Enum.reverse(raw), <<>>}
  end

  defp take_hex(<<">", rest::binary>>, digits, raw) do
    {digits |> Enum.reverse() |> :erlang.list_to_binary(), Enum.reverse([<<">">> | raw]), rest}
  end

  defp take_hex(<<c, rest::binary>>, digits, raw) when c in @white do
    take_hex(rest, digits, [<<c>> | raw])
  end

  defp take_hex(<<c, rest::binary>>, digits, raw) do
    take_hex(rest, [c | digits], [<<c>> | raw])
  end

  defp decode_hex_bytes(hex) do
    hex = if rem(byte_size(hex), 2) == 1, do: hex <> "0", else: hex

    case Base.decode16(hex, case: :mixed) do
      {:ok, bytes} -> bytes
      :error -> <<>>
    end
  end

  defp take_literal(<<>>, _depth, dec, raw) do
    {IO.iodata_to_binary(Enum.reverse(dec)), Enum.reverse(raw), <<>>}
  end

  defp take_literal(<<"\\\r\n", rest::binary>>, depth, dec, raw) do
    take_literal(rest, depth, dec, ["\\\r\n" | raw])
  end

  defp take_literal(<<"\\", c, rest::binary>>, depth, dec, raw) when c in [10, 13] do
    take_literal(rest, depth, dec, [<<"\\", c>> | raw])
  end

  defp take_literal(<<"\\", c, rest::binary>>, depth, dec, raw) when c in ?0..?7 do
    {digits, tail} = take_octal(rest, [c], 2)
    byte = band(String.to_integer(digits, 8), 255)
    take_literal(tail, depth, [<<byte>> | dec], ["\\" <> digits | raw])
  end

  defp take_literal(<<"\\", c, rest::binary>>, depth, dec, raw) do
    escaped = Map.get(%{?n => 10, ?r => 13, ?t => 9, ?b => 8, ?f => 12}, c, c)
    take_literal(rest, depth, [<<escaped>> | dec], [<<"\\", c>> | raw])
  end

  defp take_literal(<<"(", rest::binary>>, depth, dec, raw) do
    take_literal(rest, depth + 1, ["(" | dec], ["(" | raw])
  end

  defp take_literal(<<")", rest::binary>>, 1, dec, raw) do
    {IO.iodata_to_binary(Enum.reverse(dec)), Enum.reverse([")" | raw]), rest}
  end

  defp take_literal(<<")", rest::binary>>, depth, dec, raw) do
    take_literal(rest, depth - 1, [")" | dec], [")" | raw])
  end

  defp take_literal(<<"\r\n", rest::binary>>, depth, dec, raw) do
    take_literal(rest, depth, ["\n" | dec], ["\r\n" | raw])
  end

  defp take_literal(<<"\r", rest::binary>>, depth, dec, raw) do
    take_literal(rest, depth, ["\n" | dec], ["\r" | raw])
  end

  defp take_literal(<<c, rest::binary>>, depth, dec, raw) do
    take_literal(rest, depth, [<<c>> | dec], [<<c>> | raw])
  end

  defp take_octal(<<c, rest::binary>>, acc, n) when c in ?0..?7 and n > 0 do
    take_octal(rest, acc ++ [c], n - 1)
  end

  defp take_octal(rest, acc, _n), do: {:erlang.list_to_binary(acc), rest}

  defp take_inline_image(<<>>, acc), do: {Enum.reverse(acc), <<>>}

  defp take_inline_image(<<w1, "EI", w2, rest::binary>>, acc)
       when w1 in @white and w2 in @delimiters do
    {Enum.reverse([<<w1, "EI">> | acc]), <<w2, rest::binary>>}
  end

  defp take_inline_image(<<w1, "EI">>, acc) when w1 in @white do
    {Enum.reverse([<<w1, "EI">> | acc]), <<>>}
  end

  defp take_inline_image(<<c, rest::binary>>, acc) do
    take_inline_image(rest, [<<c>> | acc])
  end
end
