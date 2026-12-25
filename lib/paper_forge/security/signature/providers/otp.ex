defmodule PaperForge.Signature.Providers.OTP do
  @moduledoc """
  Pure Erlang/OTP PAdES PDF signature provider.

  Signs PDFs incrementally using only `:crypto` and `:public_key` with zero
  external dependencies. Supports PKCS#8 / PKCS#1 / SEC 1 PEM keys (`:RS256`,
  `:RS384`, `:RS512`, `:PS256`, `:PS384`, `:PS512`, `:ES256`, `:ES384`,
  `:ES512`) and produces RFC 5652 CMS `SignedData` detached signatures with
  `/SubFilter /ETSI.CAdES.detached`.

  > #### Experimental {: .warning}
  >
  > Standard PAdES signing and verification of unencrypted PDFs is
  > production-ready. Signing already-encrypted PDFs (AES-128/AES-256
  > incremental updates) is experimental and evolving; validate signed encrypted
  > outputs against your target PDF viewers before production rollout.
  """

  @behaviour PaperForge.Signature.Provider

  import Bitwise

  alias PaperForge.Document
  alias PaperForge.Object
  alias PaperForge.PDF.{Decryption, Graph, IncrementalWriter, Parser, Syntax}
  alias PaperForge.{Reference, Serializer}
  alias PaperForge.Security.{LTV, PKCS12}
  alias PaperForge.Stream, as: PDFStream

  @contents_byte_size 8192
  @byte_range_sentinel 9_999_999_999
  @byte_range_placeholder "[0 9999999999 9999999999 9999999999]"

  @oid_data <<0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x07, 0x01>>
  @oid_signed_data <<0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x07, 0x02>>
  @oid_content_type <<0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x09, 0x03>>
  @oid_message_digest <<0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x09, 0x04>>
  @oid_signature_timestamp_token <<0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x09, 0x10, 0x02,
                                   0x0E>>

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

  @oid_curve_p384 {1, 3, 132, 0, 34}
  @oid_curve_p521 {1, 3, 132, 0, 35}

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
  def capabilities, do: [:invisible, :visible, :incremental, :multiple, :timestamp]

  @impl true
  @spec sign(binary(), keyword()) :: {:ok, binary()} | {:error, term()}
  def sign(pdf, options) when is_binary(pdf) and is_list(options) do
    with :ok <- validate_options(options),
         {:ok, material} <- load_signing_material(options),
         {:ok, alg_spec} <- resolve_algorithm(options, material),
         {:ok, signed_pdf} <- sign_with_parsed_or_encrypted(pdf, options, material, alg_spec) do
      maybe_apply_auto_ltv(signed_pdf, material, options)
    end
  end

  defp sign_with_parsed_or_encrypted(pdf, options, material, alg_spec) do
    password = Keyword.get(options, :password)
    parse_opts = if is_binary(password), do: [password: password], else: []

    case Parser.parse(pdf, parse_opts) do
      {:ok, %Document{source_info: %{trailer: %{"Encrypt" => enc}}}} when not is_nil(enc) ->
        sign_encrypted_pdf(pdf, options, material, alg_spec, password)

      {:ok, base_doc} ->
        with {:ok, updated_doc} <- append_signature_objects(base_doc, options, material),
             {:ok, draft_pdf} <-
               IncrementalWriter.write(pdf, updated_doc, base_document: base_doc) do
          finalize_signature(draft_pdf, byte_size(pdf), material, alg_spec, options)
        end

      {:error, :password_required} ->
        sign_encrypted_pdf(pdf, options, material, alg_spec, nil)

      {:error, _} = err ->
        err
    end
  end

  @impl true
  @spec verify(binary() | Path.t(), keyword()) :: {:ok, term()} | {:error, term()}
  def verify(pdf_or_path, options) when is_binary(pdf_or_path) and is_list(options) do
    PaperForge.Signature.verify(pdf_or_path, Keyword.put(options, :provider, __MODULE__))
  end

  # --- Option & Capability Validation ---

  defp validate_options(options) do
    with :ok <- validate_visible_options(options) do
      validate_tsa_options(options)
    end
  end

  defp validate_visible_options(options) do
    page = Keyword.get(options, :page, 1)
    rect = Keyword.get(options, :rect, [36, 36, 236, 96])

    cond do
      not is_integer(page) or page < 1 ->
        {:error, {:invalid_page, page}}

      not valid_rect?(rect) ->
        {:error, {:invalid_rect, rect}}

      true ->
        :ok
    end
  end

  defp valid_rect?([x0, y0, x1, y1])
       when is_number(x0) and is_number(y0) and is_number(x1) and is_number(y1) do
    x1 > x0 and y1 > y0
  end

  defp valid_rect?(_), do: false

  defp validate_tsa_options(options) do
    tsa_fun = Keyword.get(options, :tsa_fun)
    tsa_url = Keyword.get(options, :tsa_url)

    cond do
      not is_nil(tsa_fun) and not is_function(tsa_fun, 1) ->
        {:error, :invalid_tsa_fun}

      not is_nil(tsa_url) and
          (not is_binary(tsa_url) or not String.starts_with?(tsa_url, ["http://", "https://"])) ->
        {:error, {:invalid_tsa_url, tsa_url}}

      true ->
        :ok
    end
  end

  defp resolve_algorithm(options, %{key_type: key_type, private_key: private_key}) do
    alg = Keyword.get(options, :alg, default_algorithm(key_type, private_key))

    case Map.fetch(@alg_specs, alg) do
      {:ok, %{key_type: ^key_type} = spec} -> {:ok, spec}
      {:ok, _other} -> {:error, {:incompatible_algorithm, alg, key_type}}
      :error -> {:error, {:unsupported_algorithm, alg}}
    end
  end

  defp default_algorithm(:ec, key) when elem(key, 0) == :ECPrivateKey and tuple_size(key) >= 4 do
    case elem(key, 3) do
      {:namedCurve, @oid_curve_p384} -> :ES384
      {:namedCurve, @oid_curve_p521} -> :ES512
      _ -> :ES256
    end
  end

  defp default_algorithm(:ec, _key), do: :ES256
  defp default_algorithm(:rsa, _key), do: :RS256

  # --- PEM Key & Certificate Loading ---

  defp load_signing_material(options) do
    case Keyword.get(options, :certificate) do
      {:pkcs8, cert_opts} when is_list(cert_opts) ->
        load_pkcs8_material(cert_opts)

      {:pkcs12, path, p12_opts} when is_binary(path) and is_list(p12_opts) ->
        load_pkcs12_material(path, p12_opts)

      nil ->
        {:error, :missing_certificate}

      other ->
        {:error, {:invalid_certificate_source, other}}
    end
  end

  defp load_pkcs12_material(path, p12_opts) do
    with {:ok, bundle} <- PKCS12.load(path, p12_opts),
         [leaf_der | _] = bundle.cert_ders,
         {:ok, _certs, leaf_info} <- extract_leaf_info(leaf_der, bundle.cert_ders) do
      {:ok,
       %{
         private_key: bundle.private_key,
         key_type: bundle.key_type,
         cert_ders: bundle.cert_ders,
         issuer_der: leaf_info.issuer_der,
         serial: leaf_info.serial,
         subject_cn: leaf_info.subject_cn
       }}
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
         serial: leaf_info.serial,
         subject_cn: leaf_info.subject_cn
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
    subject_cn = extract_subject_cn(elem(tbs, 6))
    {:ok, cert_ders, %{serial: serial, issuer_der: issuer_der, subject_cn: subject_cn}}
  rescue
    _ -> {:error, :invalid_certificate}
  end

  defp extract_subject_cn({:rdnSequence, rdns}) do
    rdns
    |> List.flatten()
    |> Enum.find_value(fn
      {:AttributeTypeAndValue, {2, 5, 4, 3}, val} -> decode_rdn_value(val)
      _ -> nil
    end)
  end

  defp extract_subject_cn(_), do: nil

  defp decode_rdn_value({:utf8String, bin}) when is_binary(bin), do: bin
  defp decode_rdn_value({:printableString, chars}) when is_list(chars), do: to_string(chars)
  defp decode_rdn_value({:ia5String, chars}) when is_list(chars), do: to_string(chars)
  defp decode_rdn_value({:teletexString, bin}) when is_binary(bin), do: bin
  defp decode_rdn_value(bin) when is_binary(bin), do: bin
  defp decode_rdn_value(chars) when is_list(chars), do: to_string(chars)
  defp decode_rdn_value(_), do: nil

  # --- PDF Incremental Object Construction ---

  defp append_signature_objects(doc, options, material) do
    page_num = Keyword.get(options, :page, 1)

    with {:ok, catalog} <- Graph.resolve(doc, doc.root_reference),
         true <- is_map(catalog),
         {:ok, page_ref, page_dict} <- find_page(doc, catalog, page_num),
         {:ok, existing_fields, acro_ref} <- resolve_acro_form_fields(doc, catalog),
         {:ok, existing_annots} <- resolve_page_annots(doc, page_dict) do
      sig_dict = build_signature_dict(options)
      {doc, sig_ref} = Document.add_object(doc, sig_dict)

      {doc, ap_ref} = maybe_add_appearance_xobject(doc, options, material)
      field_name = next_signature_field_name(doc, existing_fields)
      sig_field = build_signature_field(field_name, sig_ref, page_ref, ap_ref, options)
      {doc, field_ref} = Document.add_object(doc, sig_field)

      doc = update_page_annots(doc, page_ref, existing_annots, field_ref)
      doc = update_catalog_acro_form(doc, acro_ref, existing_fields, field_ref)

      {:ok, doc}
    else
      false -> {:error, :invalid_catalog}
      {:error, _} = err -> err
    end
  end

  defp find_page(doc, catalog, page_num) do
    with %Reference{} = pages_ref <- Map.get(catalog, "Pages"),
         {:ok, pages} <- collect_pages(doc, pages_ref, []) do
      fetch_page_at(pages, page_num)
    else
      {:error, _} = err -> err
      _ -> {:error, :missing_pages_tree}
    end
  end

  defp fetch_page_at(pages, page_num) do
    case Enum.at(pages, page_num - 1) do
      {ref, dict} -> {:ok, ref, dict}
      nil -> {:error, {:page_not_found, page_num}}
    end
  end

  defp collect_pages(doc, ref, acc) do
    with {:ok, node} <- Graph.resolve(doc, ref),
         true <- is_map(node) do
      collect_page_kids(doc, ref, node, acc)
    else
      false -> {:error, :invalid_page_node}
      {:error, _} = err -> err
    end
  end

  defp collect_page_kids(doc, _ref, %{"Kids" => kids}, acc) when is_list(kids) do
    Enum.reduce_while(kids, {:ok, acc}, &reduce_page_kid(doc, &1, &2))
  end

  defp collect_page_kids(_doc, ref, node, acc), do: {:ok, acc ++ [{ref, node}]}

  defp reduce_page_kid(doc, %Reference{} = kid_ref, {:ok, cur_acc}) do
    case collect_pages(doc, kid_ref, cur_acc) do
      {:ok, next_acc} -> {:cont, {:ok, next_acc}}
      {:error, _} = err -> {:halt, err}
    end
  end

  defp reduce_page_kid(_doc, _other, _acc), do: {:halt, {:error, :invalid_page_node}}

  defp next_signature_field_name(doc, existing_fields) do
    used =
      existing_fields
      |> Enum.reduce(MapSet.new(), fn field_ref, acc ->
        case resolve_field_name(doc, field_ref) do
          name when is_binary(name) -> MapSet.put(acc, name)
          _ -> acc
        end
      end)

    Stream.iterate(1, &(&1 + 1))
    |> Enum.find_value(fn idx ->
      candidate = "Signature#{idx}"
      unless MapSet.member?(used, candidate), do: candidate
    end)
  end

  defp resolve_field_name(doc, %Reference{} = ref) do
    case Graph.resolve(doc, ref) do
      {:ok, %{"T" => name}} -> extract_field_name_string(name)
      _ -> nil
    end
  end

  defp resolve_field_name(_doc, %{"T" => name}), do: extract_field_name_string(name)
  defp resolve_field_name(_doc, _), do: nil

  defp extract_field_name_string(name) when is_binary(name), do: name
  defp extract_field_name_string(_), do: nil

  defp maybe_add_appearance_xobject(doc, options, material) do
    if Keyword.get(options, :visible, false) do
      rect = Keyword.get(options, :rect, [36, 36, 236, 96])
      stream = build_appearance_stream(rect, options, material)
      {doc, ap_ref} = Document.add_object(doc, stream)
      {doc, ap_ref}
    else
      {doc, nil}
    end
  end

  defp build_appearance_stream([x0, y0, x1, y1], options, material) do
    width = x1 - x0
    height = y1 - y0
    content = build_appearance_content(width, height, options, material)

    dict = %{
      "Type" => {:name, "XObject"},
      "Subtype" => {:name, "Form"},
      "FormType" => 1,
      "BBox" => [0, 0, width, height],
      "Resources" => %{
        "Font" => %{
          "F1" => %{
            "Type" => {:name, "Font"},
            "Subtype" => {:name, "Type1"},
            "BaseFont" => {:name, "Helvetica"}
          }
        }
      }
    }

    PDFStream.new(content, dictionary: dict)
  end

  defp build_appearance_content(width, height, options, material) do
    lines = build_appearance_lines(options, material)
    start_y = max(height - 14, 8)
    line_ops = format_appearance_lines(lines, start_y)

    IO.iodata_to_binary([
      "q\n",
      "0.96 0.97 0.99 rg\n",
      "0 0 #{format_num(width)} #{format_num(height)} re f\n",
      "0.25 0.35 0.55 RG\n",
      "0.75 w\n",
      "0.5 0.5 #{format_num(max(width - 1, 1))} #{format_num(max(height - 1, 1))} re S\n",
      "0.1 0.15 0.25 rg\n",
      line_ops,
      "Q\n"
    ])
  end

  defp build_appearance_lines(options, material) do
    case Keyword.get(options, :appearance_text) do
      text when is_binary(text) and text != "" ->
        String.split(text, "\n", trim: true)

      _ ->
        signer = material.subject_cn || "Signer"

        timestamp =
          Keyword.get(options, :m) || Keyword.get(options, :signing_time) || utc_timestamp()

        ["Digitally signed by #{signer}"]
        |> maybe_append_line("Reason", Keyword.get(options, :reason))
        |> maybe_append_line("Location", Keyword.get(options, :location))
        |> Kernel.++(["Date: #{timestamp}"])
    end
  end

  defp maybe_append_line(lines, _label, nil), do: lines
  defp maybe_append_line(lines, _label, ""), do: lines
  defp maybe_append_line(lines, label, val) when is_binary(val), do: lines ++ ["#{label}: #{val}"]
  defp maybe_append_line(lines, _label, _val), do: lines

  defp utc_timestamp do
    DateTime.utc_now() |> Calendar.strftime("%Y-%m-%d %H:%M:%S UTC")
  end

  defp format_appearance_lines(lines, start_y) do
    lines
    |> Enum.with_index()
    |> Enum.map(fn {line, idx} ->
      size = if idx == 0, do: 9, else: 7.5
      y = start_y - idx * 11
      escaped = escape_pdf_string(line)
      "BT /F1 #{format_num(size)} Tf 8 #{format_num(y)} Td (#{escaped}) Tj ET\n"
    end)
  end

  defp escape_pdf_string(text) do
    text
    |> String.replace("\\", "\\\\")
    |> String.replace("(", "\\(")
    |> String.replace(")", "\\)")
  end

  defp format_num(n) when is_integer(n), do: Integer.to_string(n)
  defp format_num(n) when is_float(n), do: :erlang.float_to_binary(n, decimals: 2)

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

  defp build_signature_field(name, sig_ref, page_ref, nil, _options) do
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

  defp build_signature_field(name, sig_ref, page_ref, ap_ref, options) do
    rect = Keyword.get(options, :rect, [36, 36, 236, 96])

    %{
      "Type" => {:name, "Annot"},
      "Subtype" => {:name, "Widget"},
      "FT" => {:name, "Sig"},
      "T" => name,
      "Rect" => rect,
      "F" => 4,
      "AP" => %{"N" => ap_ref},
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

  # --- Encrypted PDF Raw Structural Fallback & Incremental Revision ---

  defp sign_encrypted_pdf(pdf, options, material, alg_spec, password) do
    with {:ok, raw_info} <- read_raw_structure(pdf),
         {:ok, changed_objects, size} <-
           build_encrypted_sig_objects(pdf, raw_info, options, password) do
      draft_pdf =
        encode_incremental_revision(
          pdf,
          changed_objects,
          raw_info.prev_xref_offset,
          raw_info.trailer,
          size
        )

      finalize_signature(draft_pdf, byte_size(pdf), material, alg_spec, options)
    end
  end

  defp read_raw_structure(pdf) do
    with {:ok, prev_xref_offset} <- extract_raw_startxref(pdf),
         {:ok, {entries, trailer}} <-
           read_raw_xref_chain(pdf, prev_xref_offset, MapSet.new(), %{}, %{}),
         %Reference{} = root_ref <- Map.get(trailer, "Root"),
         {:ok, catalog} when is_map(catalog) <- resolve_raw_object(pdf, entries, root_ref),
         {:ok, page1_ref, page1_dict} <- walk_raw_first_page(pdf, entries, catalog["Pages"]),
         {:ok, existing_fields, acro_ref, acro_dict} <-
           resolve_raw_acro_form(pdf, entries, catalog),
         {:ok, existing_annots} <- resolve_raw_annots(pdf, entries, page1_dict) do
      {:ok,
       %{
         prev_xref_offset: prev_xref_offset,
         entries: entries,
         trailer: trailer,
         root_ref: root_ref,
         catalog: catalog,
         page1_ref: page1_ref,
         page1_dict: page1_dict,
         existing_fields: existing_fields,
         acro_ref: acro_ref,
         acro_dict: acro_dict,
         existing_annots: existing_annots
       }}
    else
      nil -> {:error, :missing_root_reference}
      %{} -> {:error, :invalid_catalog}
      {:error, _} = err -> err
      _ -> {:error, :invalid_pdf_structure}
    end
  end

  defp extract_raw_startxref(pdf) do
    case Regex.scan(~r/startxref[\x00\t\n\f\r ]+(\d+)[\x00\t\n\f\r ]+%%EOF/, pdf,
           capture: :all_but_first
         ) do
      [] ->
        {:error, :missing_startxref}

      matches ->
        [offset_str] = List.last(matches)
        {:ok, String.to_integer(offset_str)}
    end
  end

  defp read_raw_xref_chain(pdf, offset, seen, entries, trailer) do
    cond do
      MapSet.member?(seen, offset) ->
        {:error, :cyclic_xref_chain}

      MapSet.size(seen) >= 100 ->
        {:error, {:max_depth_exceeded, 100}}

      offset < 0 or offset >= byte_size(pdf) ->
        {:error, :invalid_pdf_offset}

      true ->
        step_raw_xref_chain(pdf, offset, seen, entries, trailer)
    end
  end

  defp step_raw_xref_chain(pdf, offset, seen, entries, trailer) do
    case parse_raw_xref_section(binary_part(pdf, offset, byte_size(pdf) - offset)) do
      {:ok, current_entries, dict} ->
        merged_entries = Map.merge(current_entries, entries)
        merged_trailer = Map.merge(dict, trailer)

        case Map.get(dict, "Prev") do
          prev when is_integer(prev) ->
            read_raw_xref_chain(
              pdf,
              prev,
              MapSet.put(seen, offset),
              merged_entries,
              merged_trailer
            )

          _ ->
            {:ok, {merged_entries, merged_trailer}}
        end

      {:error, _} = err ->
        err
    end
  end

  defp parse_raw_xref_section(<<"xref", rest::binary>>) do
    {entries, dict} = parse_raw_xref_table(rest, %{})
    {:ok, entries, dict}
  catch
    {:pdf_error, reason} -> {:error, reason}
  end

  defp parse_raw_xref_section(_), do: {:error, :unsupported_xref_format}

  defp parse_raw_xref_table(source, entries) do
    case Syntax.skip(source) do
      <<"trailer", rest::binary>> ->
        {dict, _} = Syntax.value(rest, 100)

        if is_map(dict) and not is_struct(dict),
          do: {entries, dict},
          else: Syntax.fail(:invalid_trailer)

      other ->
        {first, rest} = Syntax.integer(other)
        {count, rest} = Syntax.integer(rest)
        {entries, rest} = parse_raw_xref_entries(rest, first, count, entries)
        parse_raw_xref_table(rest, entries)
    end
  end

  defp parse_raw_xref_entries(rest, _id, 0, entries), do: {entries, rest}

  defp parse_raw_xref_entries(source, id, count, entries) do
    {offset, rest} = Syntax.integer(source)
    {gen, rest} = Syntax.integer(rest)
    {flag, rest} = Syntax.word(rest)

    if flag in ["n", "f"] do
      entry = {if(flag == "n", do: :direct, else: :free), offset, gen}
      parse_raw_xref_entries(rest, id + 1, count - 1, Map.put(entries, id, entry))
    else
      Syntax.fail(:invalid_xref_entry)
    end
  end

  defp resolve_raw_object(pdf, entries, %Reference{object_id: id, generation: gen}) do
    case Map.get(entries, id) do
      {:direct, offset, ^gen} when offset >= 0 and offset < byte_size(pdf) ->
        parse_raw_indirect_object(binary_part(pdf, offset, byte_size(pdf) - offset))

      {:compressed, _, _} ->
        {:error, :unsupported_compressed_object}

      _ ->
        {:error, {:broken_reference, id, gen}}
    end
  end

  defp parse_raw_indirect_object(source) do
    {_id, rest} = Syntax.integer(source)
    {_gen, rest} = Syntax.integer(rest)

    case Syntax.word(rest) do
      {"obj", obj_rest} ->
        {value, _} = Syntax.value(obj_rest, 100)
        {:ok, value}

      _ ->
        {:error, :invalid_indirect_object}
    end
  catch
    {:pdf_error, reason} -> {:error, reason}
  end

  defp walk_raw_first_page(pdf, entries, %Reference{} = ref) do
    case resolve_raw_object(pdf, entries, ref) do
      {:ok, node} when is_map(node) ->
        case Map.get(node, "Kids") do
          [%Reference{} = first_kid | _] -> walk_raw_first_page(pdf, entries, first_kid)
          _ -> {:ok, ref, node}
        end

      {:ok, _} ->
        {:error, :invalid_page_node}

      {:error, _} = err ->
        err
    end
  end

  defp walk_raw_first_page(_pdf, _entries, _other), do: {:error, :missing_pages_tree}

  defp resolve_raw_acro_form(pdf, entries, catalog) do
    case Map.get(catalog, "AcroForm") do
      nil ->
        {:ok, [], nil, nil}

      %Reference{} = ref ->
        case resolve_raw_object(pdf, entries, ref) do
          {:ok, form} when is_map(form) ->
            {:ok, List.wrap(Map.get(form, "Fields", [])), ref, form}

          {:ok, _} ->
            {:error, :invalid_acro_form}

          {:error, _} = err ->
            err
        end

      form when is_map(form) ->
        {:ok, List.wrap(Map.get(form, "Fields", [])), nil, form}

      _ ->
        {:error, :invalid_acro_form}
    end
  end

  defp resolve_raw_annots(pdf, entries, page_dict) do
    case Map.get(page_dict, "Annots") do
      nil ->
        {:ok, []}

      annots when is_list(annots) ->
        {:ok, annots}

      %Reference{} = ref ->
        case resolve_raw_object(pdf, entries, ref) do
          {:ok, annots} when is_list(annots) -> {:ok, annots}
          _ -> {:error, :invalid_page_annots}
        end

      _ ->
        {:error, :invalid_page_annots}
    end
  end

  defp build_encrypted_sig_objects(pdf, raw_info, options, password) do
    aes_key = resolve_aes256_key(pdf, raw_info.entries, raw_info.trailer, password)

    next_id =
      max(Enum.max(Map.keys(raw_info.entries), fn -> 0 end) + 1, raw_info.trailer["Size"] || 1)

    sig_ref = Reference.new(next_id, 0)
    field_ref = Reference.new(next_id + 1, 0)

    sig_dict = build_encrypted_sig_dict(options, aes_key)
    field_name = "Signature#{length(raw_info.existing_fields) + 1}"

    sig_field =
      build_encrypted_sig_field(field_name, sig_ref, raw_info.page1_ref, aes_key, options)

    updated_page1 = %Object{
      id: raw_info.page1_ref.object_id,
      generation: raw_info.page1_ref.generation,
      value: Map.put(raw_info.page1_dict, "Annots", raw_info.existing_annots ++ [field_ref])
    }

    updated_acro_or_catalog = build_updated_acro_or_catalog(raw_info, field_ref)

    changed =
      [
        %Object{id: next_id, generation: 0, value: sig_dict},
        %Object{id: next_id + 1, generation: 0, value: sig_field},
        updated_page1,
        updated_acro_or_catalog
      ]
      |> Enum.sort_by(& &1.id)

    size = max(next_id + 2, raw_info.trailer["Size"] || 0)
    {:ok, changed, size}
  end

  defp resolve_aes256_key(_pdf, _entries, _trailer, nil), do: nil

  defp resolve_aes256_key(pdf, entries, trailer, password) when is_binary(password) do
    enc_dict =
      case Map.get(trailer, "Encrypt") do
        %Reference{} = ref ->
          case resolve_raw_object(pdf, entries, ref) do
            {:ok, dict} when is_map(dict) -> dict
            _ -> nil
          end

        dict when is_map(dict) ->
          dict

        _ ->
          nil
      end

    if is_map(enc_dict) do
      authenticate_aes256(enc_dict, trailer, password)
    else
      nil
    end
  end

  defp authenticate_aes256(enc_dict, trailer, password) do
    case Decryption.authenticate(enc_dict, trailer, password) do
      %{cipher: :aes_256_cbc, key: key} -> key
      _ -> nil
    end
  catch
    {:pdf_error, _} -> nil
  end

  defp build_encrypted_sig_dict(_options, nil) do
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
  end

  defp build_encrypted_sig_dict(options, aes_key) do
    det? = Keyword.get(options, :deterministic_iv, false)

    build_encrypted_sig_dict(options, nil)
    |> maybe_put_encrypted("Reason", Keyword.get(options, :reason), aes_key, det?)
    |> maybe_put_encrypted("Location", Keyword.get(options, :location), aes_key, det?)
    |> maybe_put_encrypted("ContactInfo", Keyword.get(options, :contact_info), aes_key, det?)
    |> maybe_put_encrypted(
      "M",
      Keyword.get(options, :m) || Keyword.get(options, :signing_time),
      aes_key,
      det?
    )
  end

  defp maybe_put_encrypted(map, _key, nil, _aes_key, _det?), do: map

  defp maybe_put_encrypted(map, key, val, aes_key, det?) when is_binary(val) do
    Map.put(map, key, encrypt_aes256_string(val, aes_key, det?))
  end

  defp maybe_put_encrypted(map, _key, _val, _aes_key, _det?), do: map

  defp build_encrypted_sig_field(_name, sig_ref, page_ref, nil, _options) do
    %{
      "Type" => {:name, "Annot"},
      "Subtype" => {:name, "Widget"},
      "FT" => {:name, "Sig"},
      "Rect" => [0, 0, 0, 0],
      "V" => sig_ref,
      "P" => page_ref
    }
  end

  defp build_encrypted_sig_field(name, sig_ref, page_ref, aes_key, options) do
    det? = Keyword.get(options, :deterministic_iv, false)

    build_encrypted_sig_field(name, sig_ref, page_ref, nil, options)
    |> Map.put("T", encrypt_aes256_string(name, aes_key, det?))
  end

  defp encrypt_aes256_string(value, aes_key, deterministic_iv?) do
    iv =
      if deterministic_iv? do
        :crypto.hash(:sha256, "paperforge-sig-iv:" <> value) |> binary_part(0, 16)
      else
        :crypto.strong_rand_bytes(16)
      end

    pad_len = 16 - rem(byte_size(value), 16)
    padded = value <> :binary.copy(<<pad_len>>, pad_len)
    encrypted = :crypto.crypto_one_time(:aes_256_cbc, aes_key, iv, padded, true)
    {:hex_string, iv <> encrypted}
  end

  defp build_updated_acro_or_catalog(%{acro_ref: nil} = raw_info, field_ref) do
    existing_form = raw_info.acro_dict || %{}

    updated_form =
      existing_form
      |> Map.put("Fields", raw_info.existing_fields ++ [field_ref])
      |> Map.put("SigFlags", 3)

    %Object{
      id: raw_info.root_ref.object_id,
      generation: raw_info.root_ref.generation,
      value: Map.put(raw_info.catalog, "AcroForm", updated_form)
    }
  end

  defp build_updated_acro_or_catalog(raw_info, field_ref) do
    updated_form =
      raw_info.acro_dict
      |> Map.put("Fields", raw_info.existing_fields ++ [field_ref])
      |> Map.put("SigFlags", 3)

    %Object{
      id: raw_info.acro_ref.object_id,
      generation: raw_info.acro_ref.generation,
      value: updated_form
    }
  end

  defp encode_incremental_revision(base_pdf, objects, prev_xref_offset, orig_trailer, size) do
    prefix =
      if byte_size(base_pdf) > 0 and :binary.last(base_pdf) == ?\n do
        base_pdf
      else
        [base_pdf, "\n"]
      end

    initial_offset = IO.iodata_length(prefix)

    {encoded_objects, offsets, xref_offset} =
      Enum.reduce(objects, {[], %{}, initial_offset}, fn object, {acc, off_map, cur_off} ->
        encoded = [
          Integer.to_string(object.id),
          " ",
          Integer.to_string(object.generation),
          " obj\n",
          Serializer.encode(object.value),
          "\nendobj\n"
        ]

        len = IO.iodata_length(encoded)

        {[encoded | acc], Map.put(off_map, object.id, {cur_off, object.generation}),
         cur_off + len}
      end)

    xref_sections = encode_raw_xref_sections(offsets)
    trailer_dict = build_encrypted_trailer(orig_trailer, prev_xref_offset, size)

    trailer = [
      "trailer\n",
      Serializer.encode(trailer_dict),
      "\n",
      "startxref\n",
      Integer.to_string(xref_offset),
      "\n",
      "%%EOF\n"
    ]

    IO.iodata_to_binary([prefix, Enum.reverse(encoded_objects), xref_sections, trailer])
  end

  defp encode_raw_xref_sections(offsets) do
    sections =
      offsets
      |> Map.keys()
      |> Enum.sort()
      |> Enum.with_index()
      |> Enum.chunk_by(fn {id, index} -> id - index end)
      |> Enum.map(fn [{first, _} | _] = group ->
        entries =
          Enum.map(group, fn {id, _idx} ->
            {offset, gen} = Map.fetch!(offsets, id)

            [
              offset |> Integer.to_string() |> String.pad_leading(10, "0"),
              " ",
              gen |> Integer.to_string() |> String.pad_leading(5, "0"),
              " n \n"
            ]
          end)

        [Integer.to_string(first), " ", Integer.to_string(length(group)), "\n", entries]
      end)

    ["xref\n", sections]
  end

  defp build_encrypted_trailer(orig_trailer, prev_xref_offset, size) do
    %{
      "Prev" => prev_xref_offset,
      "Root" => orig_trailer["Root"],
      "Size" => size
    }
    |> maybe_copy_trailer_key(orig_trailer, "Info")
    |> maybe_copy_trailer_key(orig_trailer, "Encrypt")
    |> maybe_copy_trailer_key(orig_trailer, "ID")
  end

  defp maybe_copy_trailer_key(dict, orig_trailer, key) do
    case Map.get(orig_trailer, key) do
      nil -> dict
      val -> Map.put(dict, key, val)
    end
  end

  # --- ByteRange & CMS Finalization ---

  defp finalize_signature(draft_pdf, base_size, material, alg_spec, options) do
    suffix_scope = {base_size, byte_size(draft_pdf) - base_size}
    contents_placeholder = "<" <> String.duplicate("00", @contents_byte_size) <> ">"

    with {contents_lt, contents_len} <-
           :binary.match(draft_pdf, contents_placeholder, scope: suffix_scope),
         {br_offset, br_len} <-
           :binary.match(draft_pdf, @byte_range_placeholder, scope: suffix_scope),
         l1 = contents_lt,
         o2 = contents_lt + contents_len,
         l2 = byte_size(draft_pdf) - o2,
         actual_br = format_byte_range(l1, o2, l2, br_len),
         patched_pdf = splice_binary(draft_pdf, br_offset, br_len, actual_br),
         signed_bytes = binary_part(patched_pdf, 0, l1) <> binary_part(patched_pdf, o2, l2),
         {:ok, cms_der} <- build_cms_signed_data(signed_bytes, material, alg_spec, options) do
      if byte_size(cms_der) > @contents_byte_size do
        {:error, :signature_exceeds_placeholder}
      else
        hex_len = @contents_byte_size * 2
        hex_cms = cms_der |> Base.encode16(case: :upper) |> String.pad_trailing(hex_len, "0")
        {:ok, splice_binary(patched_pdf, contents_lt, contents_len, "<" <> hex_cms <> ">")}
      end
    else
      :nomatch -> {:error, :signature_placeholder_not_found}
      {:error, _} = err -> err
    end
  end

  defp maybe_apply_auto_ltv(signed_pdf, material, options) do
    if Keyword.get(options, :auto_ltv, false) do
      password = Keyword.get(options, :password)
      parse_opts = if is_binary(password), do: [password: password], else: []
      LTV.add_dss(signed_pdf, %{certs: material.cert_ders}, parser_options: parse_opts)
    else
      {:ok, signed_pdf}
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

  defp build_cms_signed_data(signed_bytes, material, alg_spec, options) do
    digest = :crypto.hash(alg_spec.hash, signed_bytes)
    digest_alg_id = der_alg_id(alg_spec.hash_oid, der_null())

    signed_attrs_elements = build_signed_attrs_elements(digest)
    signed_attrs_der = der_set(signed_attrs_elements)
    signature = sign_tbs(signed_attrs_der, material.private_key, alg_spec)

    with {:ok, unsigned_attrs_elements} <- maybe_request_tsa_attrs(signature, alg_spec, options) do
      signed_attrs_implicit =
        <<0xA0, binary_part(signed_attrs_der, 1, byte_size(signed_attrs_der) - 1)::binary>>

      signer_info_fields =
        [
          der_integer(1),
          der_sequence([material.issuer_der, der_integer(material.serial)]),
          digest_alg_id,
          signed_attrs_implicit,
          build_signature_alg_id(alg_spec),
          der_octet_string(signature)
        ] ++ unsigned_attrs_elements

      signer_info = der_sequence(signer_info_fields)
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

      {:ok, der_sequence([der_oid(@oid_signed_data), der_tag(0xA0, signed_data)])}
    end
  end

  defp maybe_request_tsa_attrs(signature, alg_spec, options) do
    tsa_fun = Keyword.get(options, :tsa_fun)
    tsa_url = Keyword.get(options, :tsa_url)

    cond do
      is_function(tsa_fun, 1) ->
        req = LTV.build_timestamp_request(signature, hash_alg: alg_spec.hash)
        fetch_and_wrap_tsa_token(fn -> tsa_fun.(req) end)

      is_binary(tsa_url) ->
        req = LTV.build_timestamp_request(signature, hash_alg: alg_spec.hash)
        fetch_and_wrap_tsa_token(fn -> post_tsa_request(tsa_url, req) end)

      true ->
        {:ok, []}
    end
  end

  defp fetch_and_wrap_tsa_token(requester) do
    with {:ok, resp_der} <- requester.(),
         {:ok, token_der} <- extract_timestamp_token(resp_der) do
      ts_attr =
        der_sequence([
          der_oid(@oid_signature_timestamp_token),
          der_set([token_der])
        ])

      {:ok, [der_tag(0xA1, ts_attr)]}
    end
  end

  defp post_tsa_request(url, req_der) do
    :inets.start()
    :ssl.start()

    request = {to_charlist(url), [], ~c"application/timestamp-query", req_der}

    case :httpc.request(:post, request, [timeout: 15_000], body_format: :binary) do
      {:ok, {{_http_ver, 200, _reason}, _headers, body}} when is_binary(body) ->
        {:ok, body}

      {:ok, {{_http_ver, status, _reason}, _headers, _body}} ->
        {:error, {:tsa_http_error, status}}

      {:error, reason} ->
        {:error, {:tsa_request_failed, reason}}
    end
  end

  defp extract_timestamp_token(der) when is_binary(der) do
    case parse_der_tlv(der) do
      {:ok, {0x30, body}, _rest} -> extract_token_from_seq(body, der)
      _ -> {:error, :invalid_timestamp_response}
    end
  end

  defp extract_token_from_seq(body, full_der) do
    with {:ok, {first_tag, first_val}, rest} <- parse_der_tlv(body) do
      extract_token_by_tag(first_tag, first_val, rest, full_der)
    end
  end

  defp extract_token_by_tag(0x06, @oid_signed_data, _rest, full_der), do: {:ok, full_der}

  defp extract_token_by_tag(0x30, first_val, rest, _full_der) do
    with {:ok, {0x02, status_bytes}, _} <- parse_der_tlv(first_val),
         status when status in [0, 1] <- :binary.decode_unsigned(status_bytes, :big),
         {:ok, {0x30, _token_body}, _} <- parse_der_tlv(rest) do
      {:ok, rest}
    else
      status when is_integer(status) -> {:error, {:tsa_rejected, status}}
      _ -> {:error, :missing_timestamp_token}
    end
  end

  defp extract_token_by_tag(_tag, _val, _rest, _full_der),
    do: {:error, :invalid_timestamp_response}

  defp parse_der_tlv(<<tag, len, rest::binary>>) when len < 0x80 and byte_size(rest) >= len do
    <<val::binary-size(^len), trailing::binary>> = rest
    {:ok, {tag, val}, trailing}
  end

  defp parse_der_tlv(<<tag, first_len, rest::binary>>) when first_len > 0x80 do
    num_bytes = first_len &&& 0x7F

    if byte_size(rest) >= num_bytes do
      <<len_bytes::binary-size(^num_bytes), after_len::binary>> = rest
      len = :binary.decode_unsigned(len_bytes, :big)

      if byte_size(after_len) >= len do
        <<val::binary-size(^len), trailing::binary>> = after_len
        {:ok, {tag, val}, trailing}
      else
        {:error, :truncated_der}
      end
    else
      {:error, :truncated_der}
    end
  end

  defp parse_der_tlv(_), do: {:error, :invalid_der}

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
