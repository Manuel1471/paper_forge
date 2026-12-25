defmodule PaperForge.Signature.Providers.OTP do
  @moduledoc """
  Pure Erlang/OTP PAdES PDF signature provider.

  Signs PDFs incrementally using only `:crypto` and `:public_key` with zero
  external dependencies. Supports PKCS#8 / PKCS#1 / SEC 1 PEM keys (`:RS256`,
  `:RS384`, `:RS512`, `:PS256`, `:PS384`, `:PS512`, `:ES256`, `:ES384`,
  `:ES512`) and produces RFC 5652 CMS `SignedData` detached signatures with
  `/SubFilter /ETSI.CAdES.detached`.
  """

  @behaviour PaperForge.Signature.Provider

  import Bitwise

  alias PaperForge.Document
  alias PaperForge.PDF.{Graph, IncrementalWriter, Parser}
  alias PaperForge.Reference

  @contents_byte_size 8192
  @byte_range_sentinel 9_999_999_999
  @byte_range_placeholder "[0 9999999999 9999999999 9999999999]"

  @oid_data <<0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x07, 0x01>>
  @oid_signed_data <<0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x07, 0x02>>
  @oid_content_type <<0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x09, 0x03>>
  @oid_message_digest <<0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x09, 0x04>>

  @oid_sha256 <<0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x01>>
  @oid_sha384 <<0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x02>>
  @oid_sha512 <<0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x03>>

  @oid_sha256_with_rsa <<0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x0B>>
  @oid_sha384_with_rsa <<0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x0C>>
  @oid_sha512_with_rsa <<0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x0D>>
  @oid_rsassa_pss <<0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x0A>>
  @oid_mgf1 <<0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x08>>

  @oid_ecdsa_sha256 <<0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x04, 0x03, 0x02>>
  @oid_ecdsa_sha384 <<0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x04, 0x03, 0x03>>
  @oid_ecdsa_sha512 <<0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x04, 0x03, 0x04>>

  @alg_specs %{
    RS256: %{
      key_type: :rsa,
      hash: :sha256,
      hash_oid: @oid_sha256,
      sig_oid: @oid_sha256_with_rsa,
      pss?: false
    },
    RS384: %{
      key_type: :rsa,
      hash: :sha384,
      hash_oid: @oid_sha384,
      sig_oid: @oid_sha384_with_rsa,
      pss?: false
    },
    RS512: %{
      key_type: :rsa,
      hash: :sha512,
      hash_oid: @oid_sha512,
      sig_oid: @oid_sha512_with_rsa,
      pss?: false
    },
    PS256: %{
      key_type: :rsa,
      hash: :sha256,
      hash_oid: @oid_sha256,
      sig_oid: @oid_rsassa_pss,
      pss?: true,
      salt_len: 32
    },
    PS384: %{
      key_type: :rsa,
      hash: :sha384,
      hash_oid: @oid_sha384,
      sig_oid: @oid_rsassa_pss,
      pss?: true,
      salt_len: 48
    },
    PS512: %{
      key_type: :rsa,
      hash: :sha512,
      hash_oid: @oid_sha512,
      sig_oid: @oid_rsassa_pss,
      pss?: true,
      salt_len: 64
    },
    ES256: %{
      key_type: :ec,
      hash: :sha256,
      hash_oid: @oid_sha256,
      sig_oid: @oid_ecdsa_sha256,
      pss?: false
    },
    ES384: %{
      key_type: :ec,
      hash: :sha384,
      hash_oid: @oid_sha384,
      sig_oid: @oid_ecdsa_sha384,
      pss?: false
    },
    ES512: %{
      key_type: :ec,
      hash: :sha512,
      hash_oid: @oid_sha512,
      sig_oid: @oid_ecdsa_sha512,
      pss?: false
    }
  }

  @impl true
  @spec capabilities() :: [PaperForge.Signature.Provider.capability()]
  def capabilities, do: [:invisible, :incremental]

  @impl true
  @spec sign(binary(), keyword()) :: {:ok, binary()} | {:error, term()}
  def sign(pdf, options) when is_binary(pdf) and is_list(options) do
    with :ok <- validate_requested_capabilities(options),
         {:ok, material} <- load_signing_material(options),
         {:ok, alg_spec} <- resolve_algorithm(options, material.key_type),
         {:ok, base_doc} <- Parser.parse(pdf),
         {:ok, updated_doc} <- append_signature_objects(base_doc, options),
         {:ok, draft_pdf} <-
           IncrementalWriter.write(pdf, updated_doc, base_document: base_doc) do
      finalize_signature(draft_pdf, byte_size(pdf), material, alg_spec)
    end
  end

  @impl true
  @spec verify(binary() | Path.t(), keyword()) :: {:ok, term()} | {:error, term()}
  def verify(pdf_or_path, options) when is_binary(pdf_or_path) and is_list(options) do
    PaperForge.Signature.verify(pdf_or_path, Keyword.put(options, :provider, __MODULE__))
  end

  # --- Option & Capability Validation ---

  defp validate_requested_capabilities(options) do
    cond do
      Keyword.get(options, :visible, false) ->
        {:error, {:unsupported_capability, :visible}}

      Keyword.get(options, :multiple, false) ->
        {:error, {:unsupported_capability, :multiple}}

      true ->
        :ok
    end
  end

  defp resolve_algorithm(options, key_type) do
    default_alg = if key_type == :ec, do: :ES256, else: :RS256
    alg = Keyword.get(options, :alg, default_alg)

    case Map.fetch(@alg_specs, alg) do
      {:ok, %{key_type: ^key_type} = spec} -> {:ok, spec}
      {:ok, _other} -> {:error, {:incompatible_algorithm, alg, key_type}}
      :error -> {:error, {:unsupported_algorithm, alg}}
    end
  end

  # --- PEM Key & Certificate Loading ---

  defp load_signing_material(options) do
    case Keyword.get(options, :certificate) do
      {:pkcs8, cert_opts} when is_list(cert_opts) ->
        load_pkcs8_material(cert_opts)

      nil ->
        {:error, :missing_certificate}

      other ->
        {:error, {:invalid_certificate_source, other}}
    end
  end

  defp load_pkcs8_material(opts) do
    with {:ok, key_pem} <- read_pem_source(opts, :key_pem, :key_path, :missing_key),
         {:ok, cert_pem} <- read_pem_source(opts, :cert_pem, :cert_path, :missing_cert),
         {:ok, private_key, key_type} <- decode_private_key(key_pem, opts),
         {:ok, cert_ders, leaf_info} <- decode_certificates(cert_pem) do
      {:ok,
       %{
         private_key: private_key,
         key_type: key_type,
         cert_ders: cert_ders,
         issuer_der: leaf_info.issuer_der,
         serial: leaf_info.serial
       }}
    end
  end

  defp read_pem_source(opts, pem_key, path_key, missing_reason) do
    cond do
      is_binary(opts[pem_key]) and opts[pem_key] != "" ->
        {:ok, opts[pem_key]}

      is_binary(opts[path_key]) and opts[path_key] != "" ->
        case File.read(opts[path_key]) do
          {:ok, content} -> {:ok, content}
          {:error, reason} -> {:error, {:file_read_error, opts[path_key], reason}}
        end

      true ->
        {:error, missing_reason}
    end
  end

  defp decode_private_key(key_pem, opts) do
    entries = :public_key.pem_decode(key_pem)

    case Enum.find(entries, &private_key_entry?/1) do
      nil -> {:error, :invalid_private_key}
      entry -> decode_key_entry(entry, Keyword.get(opts, :password))
    end
  end

  defp private_key_entry?({type, _der, _enc})
       when type in [:PrivateKeyInfo, :RSAPrivateKey, :ECPrivateKey],
       do: true

  defp private_key_entry?(_), do: false

  defp decode_key_entry({_type, _der, :not_encrypted} = entry, _password) do
    classify_private_key(:public_key.pem_entry_decode(entry))
  rescue
    _ -> {:error, :invalid_private_key}
  end

  defp decode_key_entry(_entry, nil), do: {:error, :encrypted_private_key}

  defp decode_key_entry(entry, password) when is_binary(password) do
    classify_private_key(:public_key.pem_entry_decode(entry, to_charlist(password)))
  rescue
    _ -> {:error, :invalid_private_key_password}
  end

  defp classify_private_key(key) when elem(key, 0) == :RSAPrivateKey, do: {:ok, key, :rsa}
  defp classify_private_key(key) when elem(key, 0) == :ECPrivateKey, do: {:ok, key, :ec}
  defp classify_private_key(_), do: {:error, :unsupported_private_key}

  defp decode_certificates(cert_pem) do
    cert_ders =
      cert_pem
      |> :public_key.pem_decode()
      |> Enum.flat_map(fn
        {:Certificate, der, :not_encrypted} when is_binary(der) -> [der]
        _ -> []
      end)

    case cert_ders do
      [] -> {:error, :invalid_certificate}
      [leaf_der | _] -> extract_leaf_info(leaf_der, cert_ders)
    end
  end

  defp extract_leaf_info(leaf_der, cert_ders) do
    cert = :public_key.pkix_decode_cert(leaf_der, :plain)
    tbs = elem(cert, 1)
    serial = elem(tbs, 2)
    issuer_der = :public_key.der_encode(:Name, elem(tbs, 4))
    {:ok, cert_ders, %{serial: serial, issuer_der: issuer_der}}
  rescue
    _ -> {:error, :invalid_certificate}
  end

  # --- PDF Incremental Object Construction ---

  defp append_signature_objects(doc, options) do
    with {:ok, catalog} <- Graph.resolve(doc, doc.root_reference),
         true <- is_map(catalog),
         {:ok, page1_ref, page1_dict} <- find_first_page(doc, catalog),
         {:ok, existing_fields, acro_ref} <- resolve_acro_form_fields(doc, catalog),
         {:ok, existing_annots} <- resolve_page_annots(doc, page1_dict) do
      sig_dict = build_signature_dict(options)
      {doc, sig_ref} = Document.add_object(doc, sig_dict)

      field_name = "Signature#{length(existing_fields) + 1}"
      sig_field = build_signature_field(field_name, sig_ref, page1_ref)
      {doc, field_ref} = Document.add_object(doc, sig_field)

      doc = update_page_annots(doc, page1_ref, existing_annots, field_ref)
      doc = update_catalog_acro_form(doc, acro_ref, existing_fields, field_ref)

      {:ok, doc}
    else
      false -> {:error, :invalid_catalog}
      {:error, _} = err -> err
    end
  end

  defp find_first_page(doc, catalog) do
    case Map.get(catalog, "Pages") do
      %Reference{} = pages_ref -> walk_first_page(doc, pages_ref)
      _ -> {:error, :missing_pages_tree}
    end
  end

  defp walk_first_page(doc, ref) do
    with {:ok, node} <- Graph.resolve(doc, ref),
         true <- is_map(node) do
      case Map.get(node, "Kids") do
        [%Reference{} = first_kid | _] -> walk_first_page(doc, first_kid)
        _ -> {:ok, ref, node}
      end
    else
      false -> {:error, :invalid_page_node}
      {:error, _} = err -> err
    end
  end

  defp resolve_acro_form_fields(doc, catalog) do
    case Map.get(catalog, "AcroForm") do
      nil ->
        {:ok, [], nil}

      %Reference{} = ref ->
        with {:ok, form} <- Graph.resolve(doc, ref),
             true <- is_map(form) do
          {:ok, List.wrap(Map.get(form, "Fields", [])), ref}
        else
          false -> {:error, :invalid_acro_form}
          {:error, _} = err -> err
        end

      form when is_map(form) ->
        {:ok, List.wrap(Map.get(form, "Fields", [])), nil}

      _ ->
        {:error, :invalid_acro_form}
    end
  end

  defp resolve_page_annots(doc, page_dict) do
    case Map.get(page_dict, "Annots") do
      nil ->
        {:ok, []}

      annots when is_list(annots) ->
        {:ok, annots}

      %Reference{} = ref ->
        case Graph.resolve(doc, ref) do
          {:ok, annots} when is_list(annots) -> {:ok, annots}
          _ -> {:error, :invalid_page_annots}
        end

      _ ->
        {:error, :invalid_page_annots}
    end
  end

  defp build_signature_dict(options) do
    %{
      "Type" => {:name, "Sig"},
      "Filter" => {:name, "Adobe.PPKLite"},
      "SubFilter" => {:name, "ETSI.CAdES.detached"},
      "ByteRange" => [
        0,
        @byte_range_sentinel,
        @byte_range_sentinel,
        @byte_range_sentinel
      ],
      "Contents" => {:hex_string, :binary.copy(<<0>>, @contents_byte_size)}
    }
    |> maybe_put("Reason", Keyword.get(options, :reason))
    |> maybe_put("Location", Keyword.get(options, :location))
    |> maybe_put("ContactInfo", Keyword.get(options, :contact_info))
    |> maybe_put("M", Keyword.get(options, :m) || Keyword.get(options, :signing_time))
  end

  defp build_signature_field(name, sig_ref, page_ref) do
    %{
      "Type" => {:name, "Annot"},
      "Subtype" => {:name, "Widget"},
      "FT" => {:name, "Sig"},
      "T" => name,
      "Rect" => [0, 0, 0, 0],
      "V" => sig_ref,
      "P" => page_ref
    }
  end

  defp update_page_annots(doc, page_ref, existing_annots, field_ref) do
    Document.update_object(doc, page_ref, fn page_dict ->
      Map.put(page_dict, "Annots", existing_annots ++ [field_ref])
    end)
  end

  defp update_catalog_acro_form(doc, nil, existing_fields, field_ref) do
    Document.update_object(doc, doc.root_reference, fn catalog ->
      existing_form =
        case Map.get(catalog, "AcroForm") do
          map when is_map(map) -> map
          _ -> %{}
        end

      updated_form =
        existing_form
        |> Map.put("Fields", existing_fields ++ [field_ref])
        |> Map.put("SigFlags", 3)

      Map.put(catalog, "AcroForm", updated_form)
    end)
  end

  defp update_catalog_acro_form(doc, acro_ref, existing_fields, field_ref) do
    Document.update_object(doc, acro_ref, fn form ->
      form
      |> Map.put("Fields", existing_fields ++ [field_ref])
      |> Map.put("SigFlags", 3)
    end)
  end

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, key, val) when is_binary(val), do: Map.put(map, key, val)
  defp maybe_put(map, _key, _val), do: map

  # --- ByteRange & CMS Finalization ---

  defp finalize_signature(draft_pdf, base_size, material, alg_spec) do
    suffix_scope = {base_size, byte_size(draft_pdf) - base_size}
    contents_placeholder = "<" <> String.duplicate("00", @contents_byte_size) <> ">"

    with {contents_lt, contents_len} <-
           :binary.match(draft_pdf, contents_placeholder, scope: suffix_scope),
         {br_offset, br_len} <-
           :binary.match(draft_pdf, @byte_range_placeholder, scope: suffix_scope) do
      l1 = contents_lt
      o2 = contents_lt + contents_len
      l2 = byte_size(draft_pdf) - o2

      actual_br = format_byte_range(l1, o2, l2, br_len)
      patched_pdf = splice_binary(draft_pdf, br_offset, br_len, actual_br)

      signed_bytes = binary_part(patched_pdf, 0, l1) <> binary_part(patched_pdf, o2, l2)
      cms_der = build_cms_signed_data(signed_bytes, material, alg_spec)

      if byte_size(cms_der) > @contents_byte_size do
        {:error, :signature_exceeds_placeholder}
      else
        hex_len = @contents_byte_size * 2
        hex_cms = cms_der |> Base.encode16(case: :upper) |> String.pad_trailing(hex_len, "0")
        {:ok, splice_binary(patched_pdf, contents_lt, contents_len, "<" <> hex_cms <> ">")}
      end
    else
      :nomatch -> {:error, :signature_placeholder_not_found}
    end
  end

  defp format_byte_range(l1, o2, l2, target_len) do
    prefix = "[0 #{l1} #{o2} #{l2}"
    pad_len = target_len - byte_size(prefix) - 1
    prefix <> String.duplicate(" ", max(pad_len, 0)) <> "]"
  end

  defp splice_binary(binary, offset, length, replacement) do
    before = binary_part(binary, 0, offset)
    after_offset = offset + length
    rest = binary_part(binary, after_offset, byte_size(binary) - after_offset)
    before <> replacement <> rest
  end

  # --- RFC 5652 CMS / PKCS#7 SignedData Encoding ---

  defp build_cms_signed_data(signed_bytes, material, alg_spec) do
    digest = :crypto.hash(alg_spec.hash, signed_bytes)
    digest_alg_id = der_alg_id(alg_spec.hash_oid, der_null())

    signed_attrs_elements = build_signed_attrs_elements(digest)
    signed_attrs_der = der_set(signed_attrs_elements)
    signature = sign_tbs(signed_attrs_der, material.private_key, alg_spec)

    signed_attrs_implicit =
      <<0xA0, binary_part(signed_attrs_der, 1, byte_size(signed_attrs_der) - 1)::binary>>

    signer_info =
      der_sequence([
        der_integer(1),
        der_sequence([material.issuer_der, der_integer(material.serial)]),
        digest_alg_id,
        signed_attrs_implicit,
        build_signature_alg_id(alg_spec),
        der_octet_string(signature)
      ])

    encap_content_info = der_sequence([der_oid(@oid_data)])
    certs_tag = der_tag(0xA0, IO.iodata_to_binary(material.cert_ders))

    signed_data =
      der_sequence([
        der_integer(1),
        der_set([digest_alg_id]),
        encap_content_info,
        certs_tag,
        der_set([signer_info])
      ])

    der_sequence([
      der_oid(@oid_signed_data),
      der_tag(0xA0, signed_data)
    ])
  end

  defp build_signed_attrs_elements(digest) do
    content_type_attr =
      der_sequence([
        der_oid(@oid_content_type),
        der_set([der_oid(@oid_data)])
      ])

    message_digest_attr =
      der_sequence([
        der_oid(@oid_message_digest),
        der_set([der_octet_string(digest)])
      ])

    Enum.sort([content_type_attr, message_digest_attr])
  end

  defp sign_tbs(tbs_der, private_key, %{pss?: true} = alg_spec) do
    :public_key.sign(tbs_der, alg_spec.hash, private_key,
      rsa_padding: :rsa_pkcs1_pss_padding,
      rsa_pss_saltlen: alg_spec.salt_len,
      rsa_mgf1_md: alg_spec.hash
    )
  end

  defp sign_tbs(tbs_der, private_key, alg_spec) do
    :public_key.sign(tbs_der, alg_spec.hash, private_key)
  end

  defp build_signature_alg_id(%{pss?: true} = alg_spec) do
    hash_alg = der_alg_id(alg_spec.hash_oid, der_null())
    mgf1_alg = der_alg_id(@oid_mgf1, hash_alg)

    pss_params =
      der_sequence([
        der_tag(0xA0, hash_alg),
        der_tag(0xA1, mgf1_alg),
        der_tag(0xA2, der_integer(alg_spec.salt_len))
      ])

    der_alg_id(alg_spec.sig_oid, pss_params)
  end

  defp build_signature_alg_id(%{key_type: :ec} = alg_spec) do
    der_sequence([der_oid(alg_spec.sig_oid)])
  end

  defp build_signature_alg_id(alg_spec) do
    der_alg_id(alg_spec.sig_oid, der_null())
  end

  # --- DER ASN.1 Primitives ---

  defp der_alg_id(oid_bytes, params), do: der_sequence([der_oid(oid_bytes), params])

  defp der_sequence(elements), do: der_tag(0x30, IO.iodata_to_binary(elements))
  defp der_set(elements), do: der_tag(0x31, IO.iodata_to_binary(elements))
  defp der_oid(oid_bytes), do: der_tag(0x06, oid_bytes)
  defp der_null, do: <<0x05, 0x00>>
  defp der_octet_string(bytes), do: der_tag(0x04, bytes)

  defp der_integer(0), do: <<0x02, 0x01, 0x00>>

  defp der_integer(value) when is_integer(value) and value > 0 do
    raw = :binary.encode_unsigned(value, :big)
    bytes = if :binary.first(raw) >= 0x80, do: <<0x00, raw::binary>>, else: raw
    der_tag(0x02, bytes)
  end

  defp der_tag(tag, body) do
    <<tag, der_length(byte_size(body))::binary, body::binary>>
  end

  defp der_length(len) when len < 128, do: <<len>>

  defp der_length(len) do
    len_bytes = :binary.encode_unsigned(len, :big)
    <<0x80 ||| byte_size(len_bytes), len_bytes::binary>>
  end
end
