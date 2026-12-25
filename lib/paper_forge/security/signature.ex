defmodule PaperForge.Signature do
  @moduledoc """
  Adds and verifies cryptographic digital signatures on PDF documents.

  `PaperForge.Signature.Providers.OTP` is built in and works out of the box on
  Elixir `1.18+` with zero external dependencies for PKCS#8 PEM keys (using
  only `:crypto` and `:public_key`). When optional `{:sign_core, "~> 0.1.4"}`
  and `{:soft_signer, "~> 0.1.0"}` are installed, `SignCore` is selected
  automatically to also support PKCS#12/PFX and SignCore workflows.

  Select another provider per call with `:provider` or configure one globally
  with `config :paper_forge, :signature_provider`.

      {:ok, signed_pdf} =
        PaperForge.Signature.sign(pdf,
          certificate: {:pkcs8, key_path: "key.pem", cert_path: "cert.pem"},
          reason: "Contract approval",
          location: "Monterrey, Mexico"
        )

      {:ok, [sig]} = PaperForge.Signature.verify(signed_pdf)
      sig.valid? #=> true

  Passwords and private keys are call-time values and are never stored in a
  declarative template or compiled-template cache.
  """

  import Bitwise

  alias PaperForge.Document
  alias PaperForge.Interoperability
  alias PaperForge.Signature.Providers.{OTP, SignCore}

  @type result :: {:ok, binary()} | {:error, term()}

  @type trust_status :: :not_checked | :trusted | :untrusted | :expired

  @type verification_result :: %{
          valid?: boolean(),
          digest_valid?: boolean(),
          signature_valid?: boolean(),
          covers_whole_document?: boolean(),
          byte_range: [non_neg_integer()],
          reason: String.t() | nil,
          signer_subject: String.t() | nil,
          hash_algorithm: :sha | :sha256 | :sha384 | :sha512,
          trust_status: trust_status(),
          trust_error: term() | nil
        }

  @oid_signed_data {1, 2, 840, 113_549, 1, 7, 2}
  @oid_message_digest {1, 2, 840, 113_549, 1, 9, 4}

  @oid_sha1 {1, 3, 14, 3, 2, 26}
  @oid_sha256 {2, 16, 840, 1, 101, 3, 4, 2, 1}
  @oid_sha384 {2, 16, 840, 1, 101, 3, 4, 2, 2}
  @oid_sha512 {2, 16, 840, 1, 101, 3, 4, 2, 3}

  @oid_rsa_encryption {1, 2, 840, 113_549, 1, 1, 1}
  @oid_sha1_with_rsa {1, 2, 840, 113_549, 1, 1, 5}
  @oid_sha256_with_rsa {1, 2, 840, 113_549, 1, 1, 11}
  @oid_sha384_with_rsa {1, 2, 840, 113_549, 1, 1, 12}
  @oid_sha512_with_rsa {1, 2, 840, 113_549, 1, 1, 13}
  @oid_rsassa_pss {1, 2, 840, 113_549, 1, 1, 10}
  @oid_mgf1 {1, 2, 840, 113_549, 1, 1, 8}

  @oid_ec_public_key {1, 2, 840, 10_045, 2, 1}
  @oid_ecdsa_sha1 {1, 2, 840, 10_045, 4, 1}
  @oid_ecdsa_sha256 {1, 2, 840, 10_045, 4, 3, 2}
  @oid_ecdsa_sha384 {1, 2, 840, 10_045, 4, 3, 3}
  @oid_ecdsa_sha512 {1, 2, 840, 10_045, 4, 3, 4}

  @rdn_labels %{
    {2, 5, 4, 3} => "CN",
    {2, 5, 4, 6} => "C",
    {2, 5, 4, 7} => "L",
    {2, 5, 4, 8} => "ST",
    {2, 5, 4, 10} => "O",
    {2, 5, 4, 11} => "OU",
    {1, 2, 840, 113_549, 1, 9, 1} => "emailAddress"
  }

  @allowed_verify_options [:provider, :password, :trust_store, :ca_certs]

  @doc "Returns the capabilities advertised by the selected provider."
  @spec capabilities(keyword()) :: [PaperForge.Signature.Provider.capability()]
  def capabilities(options \\ []) do
    provider = provider(options)
    Code.ensure_loaded?(provider)
    provider.capabilities()
  end

  @doc "Signs a PDF binary without rewriting its original revision."
  @spec sign(binary(), keyword()) :: result()
  def sign(pdf, options) when is_binary(pdf) and is_list(options) do
    provider = provider(options)
    Code.ensure_loaded?(provider)

    if function_exported?(provider, :sign, 2) do
      provider.sign(pdf, options)
    else
      {:error, {:invalid_provider, provider}}
    end
  end

  @doc "Signs a PDF binary and raises when the provider rejects the operation."
  @spec sign!(binary(), keyword()) :: binary()
  def sign!(pdf, options) do
    case sign(pdf, options) do
      {:ok, signed} -> signed
      {:error, reason} -> raise ArgumentError, "could not sign PDF: #{inspect(reason)}"
    end
  end

  @doc "Signs an existing PDF and writes the signed revision to `destination`."
  @spec sign_file(Path.t(), Path.t(), keyword()) :: :ok | {:error, term()}
  def sign_file(source, destination, options \\ []) do
    with {:ok, pdf} <- File.read(source),
         {:ok, signed} <- sign(pdf, options) do
      File.write(destination, signed)
    end
  end

  @doc """
  Verifies all cryptographic PDF signatures in `pdf_binary_or_path`.

  Accepts either a PDF binary or a file path. When a custom `:provider` is
  configured, delegates to that provider's `verify/2` callback. Otherwise
  performs pure-Elixir cryptographic verification of every PKCS#7 / CMS
  `SignedData` signature dictionary in the document (RSA PKCS#1 v1.5,
  RSA-PSS, and ECDSA).
  """
  @spec verify(binary() | Path.t(), keyword()) ::
          {:ok, [verification_result()] | term()} | {:error, term()}
  def verify(pdf_binary_or_path, options \\ [])
      when is_binary(pdf_binary_or_path) and is_list(options) do
    provider = provider(options)

    if provider in [SignCore, OTP] do
      verify_cryptographic(pdf_binary_or_path, options)
    else
      delegate_verify(provider, pdf_binary_or_path, options)
    end
  end

  @doc """
  Verifies all cryptographic PDF signatures in `pdf_binary_or_path` and raises
  on error.
  """
  @spec verify!(binary() | Path.t(), keyword()) :: [verification_result()] | term()
  def verify!(pdf_binary_or_path, options \\ []) do
    case verify(pdf_binary_or_path, options) do
      {:ok, results} ->
        results

      {:error, reason} ->
        raise ArgumentError, "could not verify PDF signatures: #{inspect(reason)}"
    end
  end

  defp delegate_verify(provider, pdf_or_path, options) do
    Code.ensure_loaded?(provider)

    if function_exported?(provider, :verify, 2) do
      provider.verify(pdf_or_path, options)
    else
      {:error, {:invalid_provider, provider}}
    end
  end

  defp verify_cryptographic(pdf_or_path, options) do
    with :ok <- validate_verify_options(options),
         {:ok, pdf} <- load_pdf_binary(pdf_or_path),
         {:ok, %Document{objects: objects}} <- parse_pdf(pdf, options) do
      trust_anchors = decode_trust_store(options)
      sig_dicts = extract_signature_dicts(objects)
      verify_all_signatures(pdf, sig_dicts, trust_anchors, [])
    end
  end

  defp validate_verify_options(options) do
    Enum.reduce_while(options, :ok, fn
      {key, value}, :ok when key in [:trust_store, :ca_certs] ->
        if valid_trust_store_opt?(value),
          do: {:cont, :ok},
          else: {:halt, {:error, {:invalid_option, {key, value}}}}

      {key, _value}, :ok when key in @allowed_verify_options ->
        {:cont, :ok}

      {key, _value}, :ok ->
        {:halt, {:error, {:unknown_option, key}}}

      other, :ok ->
        {:halt, {:error, {:invalid_option, other}}}
    end)
  end

  defp valid_trust_store_opt?(nil), do: true
  defp valid_trust_store_opt?(list) when is_list(list), do: Enum.all?(list, &is_binary/1)
  defp valid_trust_store_opt?(_), do: false

  defp load_pdf_binary(<<"%PDF-", _::binary>> = pdf), do: {:ok, pdf}

  defp load_pdf_binary(path) when is_binary(path) do
    if File.regular?(path) do
      case File.read(path) do
        {:ok, <<"%PDF-", _::binary>> = pdf} -> {:ok, pdf}
        {:ok, _} -> {:error, :invalid_pdf_header}
        {:error, reason} -> {:error, reason}
      end
    else
      {:error, :invalid_pdf_header}
    end
  end

  defp parse_pdf(pdf, options) do
    parse_opts =
      case Keyword.get(options, :password) do
        nil -> []
        password -> [password: password]
      end

    Interoperability.parse_pdf(pdf, parse_opts)
  end

  defp extract_signature_dicts(objects) do
    objects
    |> Map.keys()
    |> Enum.sort()
    |> Enum.flat_map(fn id -> collect_sig_dicts(objects[id].value) end)
    |> Enum.uniq_by(& &1["ByteRange"])
  end

  defp collect_sig_dicts(%{"ByteRange" => range, "Contents" => contents} = dict)
       when is_list(range) and (is_binary(contents) or elem(contents, 0) == :hex_string) do
    [dict]
  end

  defp collect_sig_dicts(map) when is_map(map) and not is_struct(map) do
    map
    |> Map.keys()
    |> Enum.sort()
    |> Enum.flat_map(&collect_sig_dicts(map[&1]))
  end

  defp collect_sig_dicts(list) when is_list(list) do
    Enum.flat_map(list, &collect_sig_dicts/1)
  end

  defp collect_sig_dicts(_), do: []

  defp verify_all_signatures(_pdf, [], _trust_anchors, acc), do: {:ok, Enum.reverse(acc)}

  defp verify_all_signatures(pdf, [dict | rest], trust_anchors, acc) do
    case verify_single_signature(pdf, dict, trust_anchors) do
      {:ok, result} -> verify_all_signatures(pdf, rest, trust_anchors, [result | acc])
      {:error, _} = error -> error
    end
  end

  defp verify_single_signature(pdf, dict, trust_anchors) do
    with {:ok, [o1, l1, o2, l2] = byte_range} <- validate_byte_range(dict["ByteRange"], pdf),
         {:ok, cms_der} <- extract_contents_der(dict["Contents"]),
         {:ok, cms} <- parse_cms_signed_data(cms_der),
         {:ok, signer_cert, cms_certs} <- select_signer_cert(cms.certificates, cms.signer_serial) do
      signed_bytes = binary_part(pdf, o1, l1) <> binary_part(pdf, o2, l2)
      digest_valid? = verify_message_digest(signed_bytes, cms.digest_alg, cms.message_digest)
      tbs_data = build_tbs_data(signed_bytes, cms.signed_attrs_raw)

      signature_valid? =
        verify_crypto_signature(
          tbs_data,
          cms.digest_alg,
          cms.sig_alg_oid,
          cms.sig_alg_params,
          cms.signature,
          signer_cert.public_key
        )

      {trust_status, trust_error} = validate_trust_chain(signer_cert, cms_certs, trust_anchors)

      {:ok,
       %{
         valid?: digest_valid? and signature_valid?,
         digest_valid?: digest_valid?,
         signature_valid?: signature_valid?,
         covers_whole_document?: o1 == 0 and o2 + l2 == byte_size(pdf),
         byte_range: byte_range,
         reason: extract_pdf_string(dict["Reason"]),
         signer_subject: signer_cert.subject,
         hash_algorithm: cms.digest_alg,
         trust_status: trust_status,
         trust_error: trust_error
       }}
    end
  end

  defp validate_byte_range([o1, l1, o2, l2] = range, pdf) do
    if Enum.all?(range, &(is_integer(&1) and &1 >= 0)) and o1 + l1 <= o2 and
         o2 + l2 <= byte_size(pdf) do
      {:ok, range}
    else
      {:error, {:invalid_byte_range, range}}
    end
  end

  defp validate_byte_range(other, _pdf), do: {:error, {:invalid_byte_range, other}}

  defp extract_contents_der({:hex_string, raw}) when is_binary(raw), do: slice_der_envelope(raw)
  defp extract_contents_der(raw) when is_binary(raw), do: slice_der_envelope(raw)
  defp extract_contents_der(_), do: {:error, :invalid_signature_contents}

  defp slice_der_envelope(raw) do
    case decode_tlv(raw) do
      {:ok, %{tag: 0x30, raw: der}, _trailing_padding} -> {:ok, der}
      _ -> {:error, :invalid_cms_envelope}
    end
  end

  defp extract_pdf_string({:hex_string, value}) when is_binary(value), do: value
  defp extract_pdf_string(value) when is_binary(value), do: value
  defp extract_pdf_string(_), do: nil

  # --- Pure-Elixir CMS / PKCS#7 SignedData Parser (RFC 5652) ---

  defp parse_cms_signed_data(der) do
    with {:ok, %{tag: 0x30, value: ci_body}, <<>>} <- decode_tlv(der),
         {:ok, [%{tag: 0x06, value: oid_bytes}, %{tag: 0xA0, value: content_wrap}]} <-
           decode_children(ci_body),
         {:ok, @oid_signed_data} <- decode_oid(oid_bytes),
         {:ok, %{tag: 0x30, value: sd_body}, <<>>} <- decode_tlv(content_wrap),
         {:ok, sd_children} <- decode_children(sd_body),
         {:ok, cert_ders, signer_info_tlv} <- parse_signed_data_fields(sd_children),
         {:ok, signer_info} <- parse_signer_info(signer_info_tlv) do
      {:ok, Map.put(signer_info, :certificates, cert_ders)}
    else
      {:error, _} = err -> err
      _ -> {:error, :invalid_cms_signed_data}
    end
  end

  defp parse_signed_data_fields([
         %{tag: 0x02},
         %{tag: 0x31},
         %{tag: 0x30}
         | rest
       ]) do
    {cert_ders, rest} = extract_optional_certs(rest)
    rest = skip_optional_tag(rest, 0xA1)

    case rest do
      [%{tag: 0x31, value: signer_infos_body} | _] ->
        with {:ok, [first_signer_info | _]} <- decode_children(signer_infos_body) do
          {:ok, cert_ders, first_signer_info}
        end

      _ ->
        {:error, :missing_signer_info}
    end
  end

  defp parse_signed_data_fields(_), do: {:error, :invalid_signed_data_structure}

  defp extract_optional_certs([%{tag: 0xA0, value: certs_body} | rest]) do
    case decode_children(certs_body) do
      {:ok, certs} -> {Enum.map(certs, & &1.raw), rest}
      _ -> {[], rest}
    end
  end

  defp extract_optional_certs(rest), do: {[], rest}

  defp skip_optional_tag([%{tag: tag} | rest], tag), do: rest
  defp skip_optional_tag(rest, _tag), do: rest

  defp parse_signer_info(%{tag: 0x30, value: si_body}) do
    with {:ok, [%{tag: 0x02}, sid_tlv, digest_alg_tlv | rest]} <- decode_children(si_body),
         {:ok, digest_alg} <- parse_digest_algorithm(digest_alg_tlv),
         {:ok, signed_attrs_tlv, rest} <- extract_signed_attrs(rest),
         {:ok, message_digest} <- extract_message_digest(signed_attrs_tlv),
         {:ok, sig_alg_oid, sig_alg_params, sig_bytes} <- extract_sig_alg_and_bytes(rest) do
      {:ok,
       %{
         signer_serial: extract_signer_serial(sid_tlv),
         digest_alg: digest_alg,
         signed_attrs_raw: if(signed_attrs_tlv, do: signed_attrs_tlv.raw, else: nil),
         message_digest: message_digest,
         sig_alg_oid: sig_alg_oid,
         sig_alg_params: sig_alg_params,
         signature: sig_bytes
       }}
    else
      {:error, _} = err -> err
      _ -> {:error, :invalid_signer_info}
    end
  end

  defp parse_signer_info(_), do: {:error, :invalid_signer_info}

  defp extract_signer_serial(%{tag: 0x30, value: body}) do
    case decode_children(body) do
      {:ok, [_issuer, %{tag: 0x02, value: serial_bytes}]} -> decode_integer(serial_bytes)
      _ -> nil
    end
  end

  defp extract_signer_serial(_), do: nil

  defp extract_signed_attrs([%{tag: 0xA0} = attrs_tlv | rest]), do: {:ok, attrs_tlv, rest}
  defp extract_signed_attrs(rest), do: {:ok, nil, rest}

  defp extract_message_digest(nil), do: {:ok, nil}

  defp extract_message_digest(%{tag: 0xA0, value: attrs_body}) do
    with {:ok, attrs} <- decode_children(attrs_body) do
      find_message_digest_attr(attrs)
    end
  end

  defp find_message_digest_attr([]), do: {:error, :missing_message_digest_attribute}

  defp find_message_digest_attr([%{tag: 0x30, value: attr_body} | rest]) do
    case decode_children(attr_body) do
      {:ok, [%{tag: 0x06, value: oid_bytes}, %{tag: 0x31, value: values_body}]} ->
        if decode_oid(oid_bytes) == {:ok, @oid_message_digest} do
          extract_octet_string_value(values_body)
        else
          find_message_digest_attr(rest)
        end

      _ ->
        find_message_digest_attr(rest)
    end
  end

  defp find_message_digest_attr([_ | rest]), do: find_message_digest_attr(rest)

  defp extract_octet_string_value(values_body) do
    case decode_children(values_body) do
      {:ok, [%{tag: 0x04, value: digest} | _]} -> {:ok, digest}
      _ -> {:error, :invalid_message_digest_attribute}
    end
  end

  defp extract_sig_alg_and_bytes([
         %{tag: 0x30, value: alg_body},
         %{tag: 0x04, value: sig_bytes}
         | _
       ]) do
    case decode_children(alg_body) do
      {:ok, [%{tag: 0x06, value: oid_bytes} | params]} ->
        with {:ok, oid} <- decode_oid(oid_bytes) do
          {:ok, oid, List.first(params), sig_bytes}
        end

      _ ->
        {:error, :invalid_signature_algorithm}
    end
  end

  defp extract_sig_alg_and_bytes(_), do: {:error, :invalid_signature_fields}

  defp parse_digest_algorithm(%{tag: 0x30, value: alg_body}) do
    case decode_children(alg_body) do
      {:ok, [%{tag: 0x06, value: oid_bytes} | _]} ->
        with {:ok, oid} <- decode_oid(oid_bytes) do
          oid_to_hash_alg(oid)
        end

      _ ->
        {:error, :invalid_digest_algorithm}
    end
  end

  defp parse_digest_algorithm(_), do: {:error, :invalid_digest_algorithm}

  defp oid_to_hash_alg(@oid_sha1), do: {:ok, :sha}
  defp oid_to_hash_alg(@oid_sha256), do: {:ok, :sha256}
  defp oid_to_hash_alg(@oid_sha384), do: {:ok, :sha384}
  defp oid_to_hash_alg(@oid_sha512), do: {:ok, :sha512}
  defp oid_to_hash_alg(other), do: {:error, {:unsupported_digest_algorithm, other}}

  # --- Certificate Parsing & Selection ---

  defp select_signer_cert([], _serial), do: {:error, :missing_signer_certificate}

  defp select_signer_cert(cert_ders, signer_serial) do
    decoded =
      Enum.flat_map(cert_ders, fn der ->
        case decode_x509_cert(der) do
          {:ok, info} -> [info]
          :error -> []
        end
      end)

    case decoded do
      [] ->
        {:error, :invalid_signer_certificate}

      certs ->
        matched =
          Enum.find(certs, fn cert ->
            signer_serial != nil and cert.serial == signer_serial
          end) || hd(certs)

        {:ok, matched, certs}
    end
  end

  defp decode_x509_cert(cert_der) do
    cert = :public_key.pkix_decode_cert(cert_der, :otp)
    tbs = elem(cert, 1)
    serial = elem(tbs, 2)
    issuer_raw = elem(tbs, 4)
    subject_raw = elem(tbs, 6)
    subject = format_rdn_sequence(subject_raw)
    public_key = extract_public_key(elem(tbs, 7))

    {:ok,
     %{
       der: cert_der,
       otp_cert: cert,
       serial: serial,
       issuer_raw: issuer_raw,
       subject_raw: subject_raw,
       subject: subject,
       public_key: public_key
     }}
  rescue
    _ -> :error
  end

  # --- Trust Store Chain Validation ---

  defp decode_trust_store(options) do
    raw_entries = Keyword.get(options, :trust_store) || Keyword.get(options, :ca_certs) || []

    case raw_entries do
      [] ->
        []

      entries ->
        decoded = Enum.flat_map(entries, &decode_trust_entry/1)
        if decoded == [], do: [{:invalid, :invalid_trust_anchor}], else: decoded
    end
  end

  defp decode_trust_entry(entry) when is_binary(entry) do
    ders =
      if String.contains?(entry, "-----BEGIN ") do
        entry
        |> :public_key.pem_decode()
        |> Enum.flat_map(fn
          {:Certificate, der, :not_encrypted} when is_binary(der) -> [der]
          _ -> []
        end)
      else
        [entry]
      end

    Enum.flat_map(ders, fn der ->
      case decode_x509_cert(der) do
        {:ok, cert} -> [cert]
        :error -> []
      end
    end)
  end

  defp validate_trust_chain(_signer_cert, _cms_certs, []), do: {:not_checked, nil}

  defp validate_trust_chain(signer_cert, cms_certs, trust_anchors) do
    results =
      Enum.map(trust_anchors, fn anchor ->
        validate_against_anchor(signer_cert, cms_certs, anchor)
      end)

    pick_trust_result(results)
  end

  defp validate_against_anchor(_signer_cert, _cms_certs, {:invalid, reason}) do
    {:error, reason}
  end

  defp validate_against_anchor(signer_cert, cms_certs, anchor) do
    chain = build_cert_chain(signer_cert, cms_certs, anchor)

    case :public_key.pkix_path_validation(anchor.otp_cert, chain, []) do
      {:ok, _} -> {:ok, nil}
      {:error, reason} -> {:error, reason}
    end
  rescue
    _ -> {:error, :path_validation_failed}
  end

  defp build_cert_chain(signer_cert, cms_certs, anchor) do
    if signer_cert.der == anchor.der or signer_cert.issuer_raw == anchor.subject_raw do
      [signer_cert.der]
    else
      walk_cert_parents(
        signer_cert,
        cms_certs,
        anchor,
        [signer_cert.der],
        MapSet.new([signer_cert.der])
      )
    end
  end

  defp walk_cert_parents(current, cms_certs, anchor, chain, seen) do
    if current.issuer_raw == anchor.subject_raw do
      chain
    else
      case find_parent_cert(current, cms_certs, seen) do
        nil ->
          chain

        parent ->
          walk_cert_parents(
            parent,
            cms_certs,
            anchor,
            [parent.der | chain],
            MapSet.put(seen, parent.der)
          )
      end
    end
  end

  defp find_parent_cert(cert, cms_certs, seen) do
    Enum.find(cms_certs, fn candidate ->
      candidate.subject_raw == cert.issuer_raw and not MapSet.member?(seen, candidate.der)
    end)
  end

  defp pick_trust_result(results) do
    if Enum.any?(results, &match?({:ok, nil}, &1)) do
      {:trusted, nil}
    else
      pick_untrusted_result(results)
    end
  end

  defp pick_untrusted_result(results) do
    case Enum.find(results, fn {:error, reason} -> cert_expired_reason?(reason) end) do
      {:error, reason} ->
        {:expired, reason}

      nil ->
        {:error, reason} = hd(results)
        {:untrusted, reason}
    end
  end

  defp cert_expired_reason?({:bad_cert, :cert_expired}), do: true
  defp cert_expired_reason?(:cert_expired), do: true
  defp cert_expired_reason?(_), do: false

  defp extract_public_key(
         {:OTPSubjectPublicKeyInfo, {:PublicKeyAlgorithm, @oid_ec_public_key, params}, pub_key}
       ) do
    {pub_key, params}
  end

  defp extract_public_key({:OTPSubjectPublicKeyInfo, _alg, pub_key}), do: pub_key

  defp format_rdn_sequence({:rdnSequence, rdns}) when is_list(rdns) do
    rdns
    |> Enum.flat_map(fn attrs ->
      Enum.map(attrs, fn {:AttributeTypeAndValue, oid, value} ->
        label = Map.get(@rdn_labels, oid, Enum.join(Tuple.to_list(oid), "."))
        "#{label}=#{format_rdn_value(value)}"
      end)
    end)
    |> Enum.join(", ")
  end

  defp format_rdn_sequence(_), do: nil

  defp format_rdn_value({_tag, value}) when is_binary(value), do: value
  defp format_rdn_value({_tag, value}) when is_list(value), do: to_string(value)
  defp format_rdn_value(value) when is_binary(value), do: value
  defp format_rdn_value(value) when is_list(value), do: to_string(value)
  defp format_rdn_value(value), do: inspect(value)

  # --- Cryptographic Digest & Signature Verification ---

  defp verify_message_digest(_signed_bytes, _digest_alg, nil), do: true

  defp verify_message_digest(signed_bytes, digest_alg, expected_digest) do
    computed = :crypto.hash(digest_alg, signed_bytes)

    byte_size(computed) == byte_size(expected_digest) and
      :crypto.hash_equals(computed, expected_digest)
  end

  # RFC 5652 §5.4: re-encode IMPLICIT [0] (0xA0) signedAttrs with EXPLICIT SET OF (0x31) tag.
  defp build_tbs_data(signed_bytes, nil), do: signed_bytes
  defp build_tbs_data(_signed_bytes, <<0xA0, rest::binary>>), do: <<0x31, rest::binary>>

  defp verify_crypto_signature(tbs, digest_alg, @oid_rsassa_pss, params_tlv, sig, pub_key) do
    {pss_hash, mgf1_hash, salt_len} = parse_pss_params(params_tlv, digest_alg)

    :public_key.verify(tbs, pss_hash, sig, pub_key,
      rsa_padding: :rsa_pkcs1_pss_padding,
      rsa_pss_saltlen: salt_len,
      rsa_mgf1_md: mgf1_hash
    )
  rescue
    _ -> false
  end

  defp verify_crypto_signature(tbs, digest_alg, sig_oid, _params, sig, pub_key) do
    hash_alg = sig_oid_hash_alg(sig_oid, digest_alg)
    :public_key.verify(tbs, hash_alg, sig, pub_key)
  rescue
    _ -> false
  end

  defp sig_oid_hash_alg(@oid_rsa_encryption, digest_alg), do: digest_alg
  defp sig_oid_hash_alg(@oid_sha1_with_rsa, _digest_alg), do: :sha
  defp sig_oid_hash_alg(@oid_sha256_with_rsa, _digest_alg), do: :sha256
  defp sig_oid_hash_alg(@oid_sha384_with_rsa, _digest_alg), do: :sha384
  defp sig_oid_hash_alg(@oid_sha512_with_rsa, _digest_alg), do: :sha512
  defp sig_oid_hash_alg(@oid_ec_public_key, digest_alg), do: digest_alg
  defp sig_oid_hash_alg(@oid_ecdsa_sha1, _digest_alg), do: :sha
  defp sig_oid_hash_alg(@oid_ecdsa_sha256, _digest_alg), do: :sha256
  defp sig_oid_hash_alg(@oid_ecdsa_sha384, _digest_alg), do: :sha384
  defp sig_oid_hash_alg(@oid_ecdsa_sha512, _digest_alg), do: :sha512
  defp sig_oid_hash_alg(_other, digest_alg), do: digest_alg

  defp parse_pss_params(%{tag: 0x30, value: body}, default_hash) do
    defaults = {default_hash, default_hash, hash_byte_length(default_hash)}

    case decode_children(body) do
      {:ok, fields} ->
        Enum.reduce(fields, defaults, &apply_pss_param_field/2)

      _ ->
        defaults
    end
  end

  defp parse_pss_params(_, default_hash) do
    {default_hash, default_hash, hash_byte_length(default_hash)}
  end

  defp apply_pss_param_field(%{tag: 0xA0, value: inner}, {_h, mgf, salt}) do
    with {:ok, alg_tlv, <<>>} <- decode_tlv(inner),
         {:ok, hash_alg} <- parse_digest_algorithm(alg_tlv) do
      {hash_alg, mgf, salt}
    else
      _ -> {:sha, mgf, salt}
    end
  end

  defp apply_pss_param_field(%{tag: 0xA1, value: inner}, {h, _mgf, salt}) do
    with {:ok, %{tag: 0x30, value: mgf_body}, <<>>} <- decode_tlv(inner),
         {:ok, [%{tag: 0x06, value: oid_bytes}, hash_tlv]} <- decode_children(mgf_body),
         {:ok, @oid_mgf1} <- decode_oid(oid_bytes),
         {:ok, mgf_hash} <- parse_digest_algorithm(hash_tlv) do
      {h, mgf_hash, salt}
    else
      _ -> {h, h, salt}
    end
  end

  defp apply_pss_param_field(%{tag: 0xA2, value: inner}, {h, mgf, _salt}) do
    case decode_tlv(inner) do
      {:ok, %{tag: 0x02, value: int_bytes}, <<>>} -> {h, mgf, decode_integer(int_bytes)}
      _ -> {h, mgf, hash_byte_length(h)}
    end
  end

  defp apply_pss_param_field(_, acc), do: acc

  defp hash_byte_length(:sha), do: 20
  defp hash_byte_length(:sha256), do: 32
  defp hash_byte_length(:sha384), do: 48
  defp hash_byte_length(:sha512), do: 64

  # --- Pure-Elixir ASN.1 DER TLV Codec ---

  defp decode_tlv(<<tag, len_byte, rest::binary>> = input) when len_byte < 128 do
    if byte_size(rest) >= len_byte do
      <<value::binary-size(^len_byte), tail::binary>> = rest
      raw = binary_part(input, 0, 2 + len_byte)
      {:ok, %{tag: tag, value: value, raw: raw}, tail}
    else
      {:error, :truncated_der}
    end
  end

  defp decode_tlv(<<tag, len_byte, rest::binary>> = input) when len_byte > 128 do
    num_bytes = band(len_byte, 0x7F)

    if num_bytes in 1..4 and byte_size(rest) >= num_bytes do
      <<len::unsigned-big-integer-size(^num_bytes)-unit(8), after_len::binary>> = rest

      if byte_size(after_len) >= len do
        <<value::binary-size(^len), tail::binary>> = after_len
        raw = binary_part(input, 0, 2 + num_bytes + len)
        {:ok, %{tag: tag, value: value, raw: raw}, tail}
      else
        {:error, :truncated_der}
      end
    else
      {:error, :invalid_der_length}
    end
  end

  defp decode_tlv(_), do: {:error, :invalid_der}

  defp decode_children(binary), do: decode_children(binary, [])

  defp decode_children(<<>>, acc), do: {:ok, Enum.reverse(acc)}

  defp decode_children(binary, acc) do
    case decode_tlv(binary) do
      {:ok, tlv, rest} -> decode_children(rest, [tlv | acc])
      {:error, _} = err -> err
    end
  end

  defp decode_oid(<<first, rest::binary>>) do
    a = min(div(first, 40), 2)
    b = first - 40 * a
    decode_oid_arcs(rest, 0, [b, a])
  end

  defp decode_oid(_), do: {:error, :invalid_oid}

  defp decode_oid_arcs(<<>>, 0, acc), do: {:ok, acc |> Enum.reverse() |> List.to_tuple()}
  defp decode_oid_arcs(<<>>, _partial, _acc), do: {:error, :truncated_oid}

  defp decode_oid_arcs(<<byte, rest::binary>>, current, acc) when band(byte, 0x80) != 0 do
    decode_oid_arcs(rest, bsl(current, 7) + band(byte, 0x7F), acc)
  end

  defp decode_oid_arcs(<<byte, rest::binary>>, current, acc) do
    decode_oid_arcs(rest, 0, [bsl(current, 7) + byte | acc])
  end

  defp decode_integer(bytes) when is_binary(bytes) and byte_size(bytes) > 0 do
    bits = byte_size(bytes) * 8
    <<val::signed-big-integer-size(^bits)>> = bytes
    val
  end

  defp provider(options) do
    default_provider =
      if Code.ensure_loaded?(Elixir.SignCore.PDF), do: SignCore, else: OTP

    Keyword.get(
      options,
      :provider,
      Application.get_env(:paper_forge, :signature_provider, default_provider)
    )
  end
end
