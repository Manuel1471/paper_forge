defmodule PaperForge.Security.LTV do
  @moduledoc """
  Pure Elixir/OTP PAdES-LTV (Long-Term Validation) and RFC 3161 TSA support.

  Provides three core building blocks for archival-grade PDF signatures:

  - `build_timestamp_request/2` — encodes a DER RFC 3161 `TimeStampReq`
    message for SHA-256, SHA-384, or SHA-512 digests without external tools.
  - `add_dss/3` and `add_dss!/3` — embeds a PDF 2.0 / PAdES-LTV Document
    Security Store (`/DSS`) with X.509 certificates, OCSP responses, CRLs,
    and per-signature `/VRI` entries using `PaperForge.PDF.IncrementalWriter`
    so the signed PDF byte prefix remains 100% intact.
  - `inspect_dss/1` — inspects an existing PDF binary or `%PaperForge.Document{}`
    and reports `/DSS` presence, counts, and `/VRI` keys.
  """

  import Bitwise

  alias PaperForge.Document
  alias PaperForge.PDF.{Graph, IncrementalWriter, Parser}
  alias PaperForge.Reference
  alias PaperForge.Stream

  @hash_specs %{
    sha256: %{
      oid: <<0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x01>>,
      digest_size: 32
    },
    sha384: %{
      oid: <<0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x02>>,
      digest_size: 48
    },
    sha512: %{
      oid: <<0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x03>>,
      digest_size: 64
    }
  }

  @tsa_option_keys [:hash_alg, :prehashed, :nonce, :cert_req]
  @dss_option_keys [:compress, :parser_options]
  @validation_data_keys [:certs, :ocsps, :crls, :vri]
  @vri_entry_keys [:certs, :ocsps, :crls, :tu]

  @type hash_alg :: :sha256 | :sha384 | :sha512

  @type vri_entry :: %{
          optional(:certs) => [binary()],
          optional(:ocsps) => [binary()],
          optional(:crls) => [binary()],
          optional(:tu) => binary()
        }

  @type validation_data ::
          %{
            optional(:certs) => [binary()],
            optional(:ocsps) => [binary()],
            optional(:crls) => [binary()],
            optional(:vri) => %{optional(binary()) => vri_entry() | keyword()}
          }
          | keyword()

  @type dss_summary :: %{
          present?: boolean(),
          certs: non_neg_integer(),
          ocsps: non_neg_integer(),
          crls: non_neg_integer(),
          vri_keys: [binary()]
        }

  @doc """
  Builds a DER-encoded RFC 3161 `TimeStampReq` binary.

  ## Options

  - `:hash_alg` — `:sha256` (default), `:sha384`, or `:sha512`.
  - `:prehashed` — when `true`, treats `data_or_hash` as an already-computed
    digest of the exact length required by `:hash_alg`. Defaults to `false`.
  - `:nonce` — optional non-negative integer included as the RFC 3161 `nonce`.
    Defaults to `nil` (omitted).
  - `:cert_req` — boolean indicating whether the TSA should include its
    signing certificate in the response. Defaults to `true`.
  """
  @spec build_timestamp_request(binary(), keyword()) :: binary()
  def build_timestamp_request(data_or_hash, options \\ [])

  def build_timestamp_request(data_or_hash, options)
      when is_binary(data_or_hash) and is_list(options) do
    validate_allowed_keys!(options, @tsa_option_keys, "timestamp request option")

    hash_alg = Keyword.get(options, :hash_alg, :sha256)
    prehashed? = Keyword.get(options, :prehashed, false)
    nonce = Keyword.get(options, :nonce, nil)
    cert_req? = Keyword.get(options, :cert_req, true)

    spec = fetch_hash_spec!(hash_alg)
    validate_boolean!(prehashed?, :prehashed)
    validate_boolean!(cert_req?, :cert_req)
    validate_nonce!(nonce)

    digest = compute_or_validate_digest!(data_or_hash, hash_alg, prehashed?, spec.digest_size)

    version = der_integer(1)
    alg_id = der_sequence([der_oid(spec.oid), der_null()])
    message_imprint = der_sequence([alg_id, der_octet_string(digest)])

    fields =
      [version, message_imprint]
      |> maybe_append(nonce != nil, fn -> der_integer(nonce) end)
      |> maybe_append(cert_req?, fn -> der_boolean(true) end)

    der_sequence(fields)
  end

  def build_timestamp_request(_data_or_hash, _options) do
    raise ArgumentError, "expected binary data_or_hash and keyword list options"
  end

  @doc """
  Embeds a PAdES-LTV Document Security Store (`/DSS`) into `signed_pdf_binary`
  using an incremental PDF update.

  The returned PDF binary starts with the exact `signed_pdf_binary` bytes so
  existing PAdES `/ByteRange` digital signatures remain valid.

  ## `validation_data`

  A map or keyword list with optional keys:

  - `:certs` — list of DER-encoded X.509 certificate binaries.
  - `:ocsps` — list of DER-encoded OCSP response binaries.
  - `:crls` — list of DER-encoded CRL binaries.
  - `:vri` — map of `sig_hex_sha1 => %{certs: [...], ocsps: [...], crls: [...], tu: binary()}`.

  ## Options

  - `:compress` — when `true` (default), applies Flate compression to embedded
    validation streams.
  - `:parser_options` — keyword list forwarded to the PDF parser.
  """
  @spec add_dss(binary(), validation_data(), keyword()) :: {:ok, binary()} | {:error, term()}
  def add_dss(signed_pdf_binary, validation_data, options \\ [])

  def add_dss(<<"%PDF-", _::binary>> = signed_pdf_binary, validation_data, options)
      when (is_map(validation_data) or is_list(validation_data)) and is_list(options) do
    with :ok <- validate_dss_options(options),
         {:ok, normalized} <- normalize_validation_data(validation_data),
         parser_opts = Keyword.get(options, :parser_options, []),
         {:ok, base_doc} <- Parser.parse(signed_pdf_binary, parser_opts),
         {:ok, updated_doc} <- apply_dss(base_doc, normalized, options) do
      IncrementalWriter.write(signed_pdf_binary, updated_doc,
        base_document: base_doc,
        parser_options: parser_opts
      )
    end
  end

  def add_dss(pdf, _validation_data, options) when is_binary(pdf) and is_list(options) do
    {:error, :invalid_pdf_header}
  end

  def add_dss(_pdf, _validation_data, _options) do
    {:error, :invalid_arguments}
  end

  @doc """
  Embeds a `/DSS` dictionary into `signed_pdf_binary` and raises `ArgumentError` on failure.
  """
  @spec add_dss!(binary(), validation_data(), keyword()) :: binary()
  def add_dss!(signed_pdf_binary, validation_data, options \\ []) do
    case add_dss(signed_pdf_binary, validation_data, options) do
      {:ok, pdf} ->
        pdf

      {:error, reason} ->
        raise ArgumentError, "could not add PAdES-LTV DSS: #{inspect(reason)}"
    end
  end

  @doc """
  Inspects the `/DSS` Document Security Store of a PDF binary or `%PaperForge.Document{}`.
  """
  @spec inspect_dss(binary() | Document.t()) :: {:ok, dss_summary()} | {:error, term()}
  def inspect_dss(%Document{} = document) do
    with {:ok, catalog} <- Graph.resolve(document, document.root_reference),
         true <- is_map(catalog) do
      inspect_catalog_dss(document, Map.get(catalog, "DSS"))
    else
      false -> {:error, :invalid_catalog}
      {:error, reason} -> {:error, reason}
    end
  end

  def inspect_dss(<<"%PDF-", _::binary>> = pdf) do
    with {:ok, document} <- Parser.parse(pdf) do
      inspect_dss(document)
    end
  end

  def inspect_dss(pdf) when is_binary(pdf), do: {:error, :invalid_pdf_header}
  def inspect_dss(_other), do: {:error, :invalid_pdf}

  # --- DSS Inspection ---

  defp inspect_catalog_dss(_document, nil) do
    {:ok, %{present?: false, certs: 0, ocsps: 0, crls: 0, vri_keys: []}}
  end

  defp inspect_catalog_dss(document, dss_value) do
    with {:ok, dss} <- Graph.resolve(document, dss_value),
         true <- is_map(dss),
         {:ok, certs} <- count_dss_array(document, Map.get(dss, "Certs")),
         {:ok, ocsps} <- count_dss_array(document, Map.get(dss, "OCSPs")),
         {:ok, crls} <- count_dss_array(document, Map.get(dss, "CRLs")),
         {:ok, vri_keys} <- extract_vri_keys(document, Map.get(dss, "VRI")) do
      {:ok,
       %{
         present?: true,
         certs: certs,
         ocsps: ocsps,
         crls: crls,
         vri_keys: vri_keys
       }}
    else
      false -> {:error, :invalid_dss_dictionary}
      {:error, reason} -> {:error, reason}
    end
  end

  defp count_dss_array(_document, nil), do: {:ok, 0}

  defp count_dss_array(document, value) do
    case Graph.resolve(document, value) do
      {:ok, items} when is_list(items) -> {:ok, length(items)}
      {:ok, _other} -> {:error, :invalid_dss_array}
      {:error, reason} -> {:error, reason}
    end
  end

  defp extract_vri_keys(_document, nil), do: {:ok, []}

  defp extract_vri_keys(document, value) do
    case Graph.resolve(document, value) do
      {:ok, vri} when is_map(vri) ->
        keys =
          vri
          |> Map.keys()
          |> Enum.filter(&is_binary/1)
          |> Enum.sort()

        {:ok, keys}

      {:ok, _other} ->
        {:error, :invalid_vri_dictionary}

      {:error, reason} ->
        {:error, reason}
    end
  end

  # --- DSS Construction ---

  defp apply_dss(document, data, options) do
    compress? = Keyword.get(options, :compress, true)
    filters = if compress?, do: [:flate], else: []

    with {:ok, catalog} <- Graph.resolve(document, document.root_reference),
         true <- is_map(catalog),
         {:ok, existing_dss, existing_ref} <- resolve_existing_dss(document, catalog) do
      state = %{doc: document, refs: %{}, filters: filters}

      {cert_refs, state} = add_der_streams(state, data.certs)
      {ocsp_refs, state} = add_der_streams(state, data.ocsps)
      {crl_refs, state} = add_der_streams(state, data.crls)
      {vri_map, state} = build_vri_map(state, data.vri)

      merged_dss =
        existing_dss
        |> Map.put("Type", {:name, "DSS"})
        |> merge_ref_array("Certs", cert_refs)
        |> merge_ref_array("OCSPs", ocsp_refs)
        |> merge_ref_array("CRLs", crl_refs)
        |> merge_vri_dict(vri_map)

      {doc, dss_ref} = persist_dss_object(state.doc, existing_ref, merged_dss)

      updated_doc =
        Document.update_object(doc, doc.root_reference, fn root_dict ->
          Map.put(root_dict, "DSS", dss_ref)
        end)

      {:ok, updated_doc}
    else
      false -> {:error, :invalid_catalog}
      {:error, reason} -> {:error, reason}
    end
  end

  defp resolve_existing_dss(document, catalog) do
    case Map.get(catalog, "DSS") do
      nil ->
        {:ok, %{}, nil}

      %Reference{} = ref ->
        case Graph.resolve(document, ref) do
          {:ok, dict} when is_map(dict) -> {:ok, dict, ref}
          {:ok, _other} -> {:error, :invalid_dss_dictionary}
          {:error, reason} -> {:error, reason}
        end

      dict when is_map(dict) ->
        {:ok, dict, nil}

      _other ->
        {:error, :invalid_dss_dictionary}
    end
  end

  defp add_der_streams(state, binaries) do
    Enum.map_reduce(binaries, state, fn der_binary, acc ->
      case Map.fetch(acc.refs, der_binary) do
        {:ok, ref} ->
          {ref, acc}

        :error ->
          stream = Stream.new(der_binary, filters: acc.filters)
          {doc, ref} = Document.add_object(acc.doc, stream)
          {ref, %{acc | doc: doc, refs: Map.put(acc.refs, der_binary, ref)}}
      end
    end)
  end

  defp build_vri_map(state, vri) when map_size(vri) == 0, do: {%{}, state}

  defp build_vri_map(state, vri) do
    vri
    |> Enum.sort_by(&elem(&1, 0))
    |> Enum.reduce({%{}, state}, fn {sig_key, entry}, {acc_vri, acc_state} ->
      {cert_refs, acc_state} = add_der_streams(acc_state, entry.certs)
      {ocsp_refs, acc_state} = add_der_streams(acc_state, entry.ocsps)
      {crl_refs, acc_state} = add_der_streams(acc_state, entry.crls)

      vri_entry_dict =
        %{"Type" => {:name, "VRI"}}
        |> maybe_put_non_empty("Cert", cert_refs)
        |> maybe_put_non_empty("OCSP", ocsp_refs)
        |> maybe_put_non_empty("CRL", crl_refs)
        |> maybe_put_value("TU", entry.tu)

      {doc, vri_entry_ref} = Document.add_object(acc_state.doc, vri_entry_dict)
      {Map.put(acc_vri, sig_key, vri_entry_ref), %{acc_state | doc: doc}}
    end)
  end

  defp persist_dss_object(doc, nil, dss_dict), do: Document.add_object(doc, dss_dict)

  defp persist_dss_object(doc, %Reference{} = ref, dss_dict) do
    {Document.update_object(doc, ref, fn _ -> dss_dict end), ref}
  end

  defp merge_ref_array(dict, _key, []), do: dict

  defp merge_ref_array(dict, key, new_refs) do
    existing =
      case Map.get(dict, key) do
        list when is_list(list) -> list
        _ -> []
      end

    Map.put(dict, key, existing ++ new_refs)
  end

  defp merge_vri_dict(dict, new_vri) when map_size(new_vri) == 0, do: dict

  defp merge_vri_dict(dict, new_vri) do
    existing =
      case Map.get(dict, "VRI") do
        map when is_map(map) -> map
        _ -> %{}
      end

    Map.put(dict, "VRI", Map.merge(existing, new_vri))
  end

  defp maybe_put_non_empty(dict, _key, []), do: dict
  defp maybe_put_non_empty(dict, key, list), do: Map.put(dict, key, list)

  defp maybe_put_value(dict, _key, nil), do: dict
  defp maybe_put_value(dict, key, value), do: Map.put(dict, key, value)

  # --- Validation ---

  defp validate_dss_options(options) do
    with :ok <- validate_keys_tuple(options, @dss_option_keys),
         :ok <- validate_bool_opt(Keyword.get(options, :compress, true), :compress) do
      validate_list_opt(Keyword.get(options, :parser_options, []), :parser_options)
    end
  end

  defp normalize_validation_data(data) when is_list(data) do
    if Keyword.keyword?(data) do
      normalize_validation_data(Map.new(data))
    else
      {:error, :invalid_validation_data}
    end
  end

  defp normalize_validation_data(data) when is_map(data) do
    with :ok <- validate_map_keys(data, @validation_data_keys),
         {:ok, certs} <- validate_binary_list(Map.get(data, :certs, []), :certs),
         {:ok, ocsps} <- validate_binary_list(Map.get(data, :ocsps, []), :ocsps),
         {:ok, crls} <- validate_binary_list(Map.get(data, :crls, []), :crls),
         {:ok, vri} <- normalize_vri(Map.get(data, :vri, %{})) do
      {:ok, %{certs: certs, ocsps: ocsps, crls: crls, vri: vri}}
    end
  end

  defp normalize_vri(vri) when is_map(vri) do
    Enum.reduce_while(vri, {:ok, %{}}, fn {sig_key, entry}, {:ok, acc} ->
      with :ok <- validate_vri_key(sig_key),
           {:ok, normalized_entry} <- normalize_vri_entry(entry) do
        {:cont, {:ok, Map.put(acc, sig_key, normalized_entry)}}
      else
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
  end

  defp normalize_vri(_other), do: {:error, {:invalid_option, :vri}}

  defp validate_vri_key(key) when is_binary(key) and byte_size(key) > 0, do: :ok
  defp validate_vri_key(key), do: {:error, {:invalid_vri_key, key}}

  defp normalize_vri_entry(entry) when is_list(entry) do
    if Keyword.keyword?(entry) do
      normalize_vri_entry(Map.new(entry))
    else
      {:error, :invalid_vri_entry}
    end
  end

  defp normalize_vri_entry(entry) when is_map(entry) do
    with :ok <- validate_map_keys(entry, @vri_entry_keys),
         {:ok, certs} <- validate_binary_list(Map.get(entry, :certs, []), :certs),
         {:ok, ocsps} <- validate_binary_list(Map.get(entry, :ocsps, []), :ocsps),
         {:ok, crls} <- validate_binary_list(Map.get(entry, :crls, []), :crls),
         {:ok, tu} <- validate_optional_binary(Map.get(entry, :tu, nil), :tu) do
      {:ok, %{certs: certs, ocsps: ocsps, crls: crls, tu: tu}}
    end
  end

  defp normalize_vri_entry(_other), do: {:error, :invalid_vri_entry}

  defp validate_binary_list(list, key) when is_list(list) do
    if Enum.all?(list, &(is_binary(&1) and byte_size(&1) > 0)) do
      {:ok, list}
    else
      {:error, {:invalid_option, key}}
    end
  end

  defp validate_binary_list(_other, key), do: {:error, {:invalid_option, key}}

  defp validate_optional_binary(nil, _key), do: {:ok, nil}
  defp validate_optional_binary(val, _key) when is_binary(val), do: {:ok, val}
  defp validate_optional_binary(_other, key), do: {:error, {:invalid_option, key}}

  defp validate_keys_tuple(options, allowed) do
    case Enum.find(Keyword.keys(options), &(&1 not in allowed)) do
      nil -> :ok
      unknown -> {:error, {:unknown_option, unknown}}
    end
  end

  defp validate_map_keys(map, allowed) do
    case Enum.find(Map.keys(map), &(&1 not in allowed)) do
      nil -> :ok
      unknown -> {:error, {:unknown_option, unknown}}
    end
  end

  defp validate_bool_opt(val, _key) when is_boolean(val), do: :ok
  defp validate_bool_opt(_val, key), do: {:error, {:invalid_option, key}}

  defp validate_list_opt(val, _key) when is_list(val), do: :ok
  defp validate_list_opt(_val, key), do: {:error, {:invalid_option, key}}

  defp validate_allowed_keys!(options, allowed, label) do
    Enum.each(Keyword.keys(options), fn key ->
      unless key in allowed do
        raise ArgumentError, "unknown #{label}: #{inspect(key)}"
      end
    end)
  end

  defp fetch_hash_spec!(hash_alg) do
    case Map.fetch(@hash_specs, hash_alg) do
      {:ok, spec} ->
        spec

      :error ->
        raise ArgumentError,
              "unsupported hash_alg #{inspect(hash_alg)}; expected :sha256, :sha384, or :sha512"
    end
  end

  defp validate_boolean!(value, _key) when is_boolean(value), do: :ok

  defp validate_boolean!(value, key) do
    raise ArgumentError, "expected boolean for #{inspect(key)}, got: #{inspect(value)}"
  end

  defp validate_nonce!(nil), do: :ok
  defp validate_nonce!(n) when is_integer(n) and n >= 0, do: :ok

  defp validate_nonce!(other) do
    raise ArgumentError, "expected non-negative integer or nil for :nonce, got: #{inspect(other)}"
  end

  defp compute_or_validate_digest!(data, hash_alg, false, _expected_size) do
    :crypto.hash(hash_alg, data)
  end

  defp compute_or_validate_digest!(hash, _hash_alg, true, expected_size)
       when byte_size(hash) == expected_size do
    hash
  end

  defp compute_or_validate_digest!(hash, hash_alg, true, expected_size) do
    raise ArgumentError,
          "expected #{expected_size}-byte prehashed #{inspect(hash_alg)} digest, got #{byte_size(hash)} bytes"
  end

  # --- DER ASN.1 Encoding ---

  defp maybe_append(list, false, _fun), do: list
  defp maybe_append(list, true, fun), do: list ++ [fun.()]

  defp der_sequence(elements) do
    body = IO.iodata_to_binary(elements)
    <<0x30, der_length(byte_size(body))::binary, body::binary>>
  end

  defp der_oid(oid_bytes) do
    <<0x06, der_length(byte_size(oid_bytes))::binary, oid_bytes::binary>>
  end

  defp der_null, do: <<0x05, 0x00>>

  defp der_octet_string(bytes) do
    <<0x04, der_length(byte_size(bytes))::binary, bytes::binary>>
  end

  defp der_boolean(true), do: <<0x01, 0x01, 0xFF>>

  defp der_integer(0), do: <<0x02, 0x01, 0x00>>

  defp der_integer(value) when is_integer(value) and value > 0 do
    raw = :binary.encode_unsigned(value, :big)

    bytes =
      if :binary.first(raw) >= 0x80 do
        <<0x00, raw::binary>>
      else
        raw
      end

    <<0x02, der_length(byte_size(bytes))::binary, bytes::binary>>
  end

  defp der_length(len) when len < 128, do: <<len>>

  defp der_length(len) do
    len_bytes = :binary.encode_unsigned(len, :big)
    <<0x80 ||| byte_size(len_bytes), len_bytes::binary>>
  end
end
