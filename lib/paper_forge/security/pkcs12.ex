defmodule PaperForge.Security.PKCS12 do
  @moduledoc """
  Pure Erlang/OTP PKCS#12 (`PFX`) parser and builder.

  Decodes and constructs PKCS#12 (`.p12` / `.pfx`) bundles using only `:crypto`
  and `:public_key` with zero external binary dependencies. Supports:

  - `data` and `encryptedData` `AuthenticatedSafe` contents
  - PBES2 (`PBKDF2-HMAC-SHA1/SHA256/SHA384/SHA512` + `AES-128/192/256-CBC`)
  - `certBag` (`x509Certificate`), `keyBag`, and `pkcs8ShroudedKeyBag`
  """

  import Bitwise

  # PKCS#7 / CMS ContentType OIDs
  @oid_data <<0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x07, 0x01>>
  @oid_encrypted_data <<0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x07, 0x06>>

  # PKCS#12 BagType OIDs
  @oid_key_bag <<0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x0C, 0x0A, 0x01, 0x01>>
  @oid_shrouded_key_bag <<0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x0C, 0x0A, 0x01, 0x02>>
  @oid_cert_bag <<0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x0C, 0x0A, 0x01, 0x03>>
  @oid_x509_cert <<0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x09, 0x16, 0x01>>

  # PBES2 / PBKDF2 / PRF / AES-CBC OIDs
  @oid_pbes2 <<0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x05, 0x0D>>
  @oid_pbkdf2 <<0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x05, 0x0C>>
  @oid_hmac_sha1 <<0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x02, 0x07>>
  @oid_hmac_sha256 <<0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x02, 0x09>>
  @oid_hmac_sha384 <<0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x02, 0x0A>>
  @oid_hmac_sha512 <<0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x02, 0x0B>>
  @oid_aes_128_cbc <<0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x01, 0x02>>
  @oid_aes_192_cbc <<0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x01, 0x16>>
  @oid_aes_256_cbc <<0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x01, 0x2A>>

  @prf_oids %{
    @oid_hmac_sha1 => :sha,
    @oid_hmac_sha256 => :sha256,
    @oid_hmac_sha384 => :sha384,
    @oid_hmac_sha512 => :sha512
  }

  @cipher_oids %{
    @oid_aes_128_cbc => {:aes_128_cbc, 16},
    @oid_aes_192_cbc => {:aes_192_cbc, 24},
    @oid_aes_256_cbc => {:aes_256_cbc, 32}
  }

  @default_iterations 10_000

  @type parsed_bundle :: %{
          private_key: tuple(),
          key_type: :rsa | :ec,
          cert_ders: [binary()]
        }

  @doc """
  Loads and parses a PKCS#12 file at `path`.

  ## Options

  - `:password` — bundle password (defaults to `""`).
  """
  @spec load(Path.t(), keyword()) :: {:ok, parsed_bundle()} | {:error, term()}
  def load(path, options \\ []) when is_binary(path) and is_list(options) do
    if File.exists?(path) do
      password = Keyword.get(options, :password) || ""

      case File.read(path) do
        {:ok, der} -> parse(der, password)
        {:error, reason} -> {:error, {:file_read_error, path, reason}}
      end
    else
      {:error, {:bundle_not_found, path}}
    end
  end

  @doc """
  Parses a DER/BER-encoded PKCS#12 `PFX` binary using `password`.
  """
  @spec parse(binary(), binary()) :: {:ok, parsed_bundle()} | {:error, term()}
  def parse(der_binary, password \\ "")

  def parse(der_binary, password) when is_binary(der_binary) and is_binary(password) do
    with {:ok, {0x30, pfx_body}, _rest} <- parse_tlv(der_binary),
         {:ok, [_version, auth_safe_tlv | _mac]} <- parse_sequence(pfx_body),
         {:ok, auth_safe_bytes} <- decode_data_content_info(auth_safe_tlv),
         {:ok, {0x30, auth_safe_seq}, _} <- parse_tlv(auth_safe_bytes),
         {:ok, content_infos} <- parse_sequence(auth_safe_seq),
         {:ok, bags} <- collect_all_bags(content_infos, password) do
      extract_key_and_certs(bags, password)
    else
      {:error, _} = err -> err
      _ -> {:error, :invalid_pkcs12}
    end
  end

  def parse(_der_binary, _password), do: {:error, :invalid_pkcs12_arguments}

  @doc """
  Builds a DER-encoded PKCS#12 `PFX` binary encrypted with PBES2
  (`PBKDF2-HMAC-SHA256` + `AES-256-CBC`).

  `private_key_der` must be a PKCS#8 `PrivateKeyInfo` DER binary.
  `cert_ders` must be a non-empty list of X.509 certificate DER binaries.
  """
  @spec build(binary(), [binary()], binary(), keyword()) :: {:ok, binary()} | {:error, term()}
  def build(private_key_der, cert_ders, password, options \\ [])

  def build(private_key_der, cert_ders, password, options)
      when is_binary(private_key_der) and is_list(cert_ders) and cert_ders != [] and
             is_binary(password) and is_list(options) do
    iterations = Keyword.get(options, :iterations, @default_iterations)

    with {:ok, shrouded_bag} <- build_shrouded_key_bag(private_key_der, password, iterations),
         {:ok, cert_bags} <- build_cert_bags(cert_ders),
         {:ok, key_ci} <- build_data_content_info(der_sequence([shrouded_bag])),
         {:ok, certs_ci} <-
           build_encrypted_content_info(der_sequence(cert_bags), password, iterations) do
      auth_safe = der_sequence([key_ci, certs_ci])
      {:ok, auth_safe_ci} = build_data_content_info(auth_safe)
      {:ok, der_sequence([der_integer(3), auth_safe_ci])}
    end
  end

  def build(_private_key_der, _cert_ders, _password, _options) do
    {:error, :invalid_pkcs12_build_arguments}
  end

  # --- PKCS#12 Decoding ---

  defp decode_data_content_info({0x30, body}) do
    case parse_sequence(body) do
      {:ok, [{0x06, @oid_data}, {0xA0, explicit_inner}]} ->
        decode_octet_string_tlv(explicit_inner)

      _ ->
        {:error, :invalid_pkcs12_content_info}
    end
  end

  defp decode_data_content_info(_), do: {:error, :invalid_pkcs12_content_info}

  defp collect_all_bags(content_infos, password) do
    Enum.reduce_while(content_infos, {:ok, []}, fn ci, {:ok, acc} ->
      case decode_safe_contents(ci, password) do
        {:ok, bags} -> {:cont, {:ok, acc ++ bags}}
        {:error, _} = err -> {:halt, err}
      end
    end)
  end

  defp decode_safe_contents({0x30, body}, password) do
    case parse_sequence(body) do
      {:ok, [{0x06, @oid_data}, {0xA0, explicit_inner}]} ->
        with {:ok, safe_bytes} <- decode_octet_string_tlv(explicit_inner),
             {:ok, {0x30, safe_seq}, _} <- parse_tlv(safe_bytes) do
          parse_sequence(safe_seq)
        end

      {:ok, [{0x06, @oid_encrypted_data}, {0xA0, explicit_inner}]} ->
        decode_encrypted_safe_contents(explicit_inner, password)

      _ ->
        {:error, :unsupported_pkcs12_content_type}
    end
  end

  defp decode_safe_contents(_, _password), do: {:error, :invalid_safe_contents}

  defp decode_encrypted_safe_contents(explicit_inner, password) do
    with {:ok, {0x30, enc_data_body}, _} <- parse_tlv(explicit_inner),
         {:ok, [_ver, {0x30, eci_body}]} <- parse_sequence(enc_data_body),
         {:ok, [{0x06, @oid_data}, alg_id_tlv, enc_content_tlv]} <- parse_sequence(eci_body),
         {:ok, ciphertext} <- decode_implicit_octet_string(enc_content_tlv),
         {:ok, plaintext} <- decrypt_pbes2(alg_id_tlv, ciphertext, password),
         {:ok, {0x30, safe_seq}, _} <- parse_tlv(plaintext) do
      parse_sequence(safe_seq)
    else
      {:error, _} = err -> err
      _ -> {:error, :invalid_encrypted_data}
    end
  end

  defp extract_key_and_certs(bags, password) do
    initial = %{key: nil, key_type: nil, certs: []}

    with {:ok, acc} <- process_bags(bags, password, initial),
         :ok <- validate_extracted(acc) do
      {:ok, %{private_key: acc.key, key_type: acc.key_type, cert_ders: Enum.reverse(acc.certs)}}
    end
  end

  defp process_bags(bags, password, acc) do
    Enum.reduce_while(bags, {:ok, acc}, fn bag, {:ok, state} ->
      case process_single_bag(bag, password, state) do
        {:ok, next_state} -> {:cont, {:ok, next_state}}
        {:error, _} = err -> {:halt, err}
      end
    end)
  end

  defp process_single_bag({0x30, body}, password, state) do
    case parse_sequence(body) do
      {:ok, [{0x06, @oid_cert_bag}, {0xA0, bag_val} | _attrs]} ->
        with {:ok, cert_der} <- decode_cert_bag(bag_val) do
          {:ok, %{state | certs: [cert_der | state.certs]}}
        end

      {:ok, [{0x06, @oid_key_bag}, {0xA0, key_der} | _attrs]} ->
        decode_and_store_key(key_der, state)

      {:ok, [{0x06, @oid_shrouded_key_bag}, {0xA0, enc_key_tlv} | _attrs]} ->
        with {:ok, key_der} <- decrypt_shrouded_key_bag(enc_key_tlv, password) do
          decode_and_store_key(key_der, state)
        end

      {:ok, [{0x06, _other_bag} | _]} ->
        {:ok, state}

      _ ->
        {:error, :invalid_safe_bag}
    end
  end

  defp process_single_bag(_, _password, _state), do: {:error, :invalid_safe_bag}

  defp decode_cert_bag(bag_val) do
    with {:ok, {0x30, body}, _} <- parse_tlv(bag_val),
         {:ok, [{0x06, @oid_x509_cert}, {0xA0, inner}]} <- parse_sequence(body) do
      decode_octet_string_tlv(inner)
    else
      _ -> {:error, :invalid_cert_bag}
    end
  end

  defp decrypt_shrouded_key_bag(enc_key_tlv, password) do
    with {:ok, {0x30, body}, _} <- parse_tlv(enc_key_tlv),
         {:ok, [alg_id_tlv, {0x04, ciphertext}]} <- parse_sequence(body) do
      decrypt_pbes2(alg_id_tlv, ciphertext, password)
    else
      _ -> {:error, :invalid_shrouded_key_bag}
    end
  end

  defp decode_and_store_key(key_der, %{key: nil} = state) do
    decoded = :public_key.der_decode(:PrivateKeyInfo, key_der)

    case elem(decoded, 0) do
      :RSAPrivateKey -> {:ok, %{state | key: decoded, key_type: :rsa}}
      :ECPrivateKey -> {:ok, %{state | key: decoded, key_type: :ec}}
      _ -> {:error, :unsupported_private_key}
    end
  rescue
    _ -> {:error, :invalid_private_key}
  end

  defp decode_and_store_key(_key_der, state), do: {:ok, state}

  defp validate_extracted(%{key: nil}), do: {:error, :missing_private_key}
  defp validate_extracted(%{certs: []}), do: {:error, :missing_certificate}
  defp validate_extracted(_), do: :ok

  # --- PBES2 Decryption ---

  defp decrypt_pbes2({0x30, alg_body}, ciphertext, password) do
    with {:ok, [{0x06, @oid_pbes2}, {0x30, pbes2_body}]} <- parse_sequence(alg_body),
         {:ok, [kdf_tlv, enc_tlv]} <- parse_sequence(pbes2_body),
         {:ok, {salt, iterations, key_len_opt, prf}} <- parse_pbkdf2_params(kdf_tlv),
         {:ok, {cipher, default_len, iv}} <- parse_enc_scheme(enc_tlv) do
      key_len = key_len_opt || default_len
      key = :crypto.pbkdf2_hmac(prf, password, salt, iterations, key_len)
      decrypted = :crypto.crypto_one_time(cipher, key, iv, ciphertext, false)
      pkcs7_unpad(decrypted)
    else
      {:error, _} = err -> err
      _ -> {:error, :unsupported_pbes2_algorithm}
    end
  end

  defp decrypt_pbes2(_, _ciphertext, _password), do: {:error, :unsupported_encryption_algorithm}

  defp parse_pbkdf2_params({0x30, kdf_body}) do
    with {:ok, [{0x06, @oid_pbkdf2}, {0x30, params_body}]} <- parse_sequence(kdf_body),
         {:ok, [{0x04, salt}, {0x02, iter_bytes} | rest]} <- parse_sequence(params_body),
         {:ok, key_len, prf} <- parse_pbkdf2_optional(rest) do
      iterations = :binary.decode_unsigned(iter_bytes, :big)
      {:ok, {salt, iterations, key_len, prf}}
    else
      _ -> {:error, :invalid_pbkdf2_params}
    end
  end

  defp parse_pbkdf2_params(_), do: {:error, :invalid_pbkdf2_params}

  defp parse_pbkdf2_optional([]), do: {:ok, nil, :sha}

  defp parse_pbkdf2_optional([{0x02, len_bytes} | rest]) do
    key_len = :binary.decode_unsigned(len_bytes, :big)

    with {:ok, prf} <- parse_pbkdf2_prf(rest) do
      {:ok, key_len, prf}
    end
  end

  defp parse_pbkdf2_optional([prf_tlv]) do
    with {:ok, prf} <- parse_pbkdf2_prf([prf_tlv]) do
      {:ok, nil, prf}
    end
  end

  defp parse_pbkdf2_optional(_), do: {:error, :invalid_pbkdf2_params}

  defp parse_pbkdf2_prf([]), do: {:ok, :sha}

  defp parse_pbkdf2_prf([{0x30, body}]) do
    with {:ok, [{0x06, oid} | _]} <- parse_sequence(body),
         {:ok, hash} <- Map.fetch(@prf_oids, oid) do
      {:ok, hash}
    else
      _ -> {:error, :unsupported_pbkdf2_prf}
    end
  end

  defp parse_pbkdf2_prf(_), do: {:error, :unsupported_pbkdf2_prf}

  defp parse_enc_scheme({0x30, body}) do
    with {:ok, [{0x06, oid}, {0x04, iv}]} <- parse_sequence(body),
         {:ok, {cipher, key_len}} <- Map.fetch(@cipher_oids, oid) do
      {:ok, {cipher, key_len, iv}}
    else
      _ -> {:error, :unsupported_cipher_scheme}
    end
  end

  defp parse_enc_scheme(_), do: {:error, :unsupported_cipher_scheme}

  defp pkcs7_unpad(binary) when byte_size(binary) >= 16 do
    pad_len = :binary.last(binary)
    data_len = byte_size(binary) - pad_len

    if pad_len >= 1 and pad_len <= 16 and data_len >= 0 do
      expected = :binary.copy(<<pad_len>>, pad_len)
      actual = binary_part(binary, data_len, pad_len)

      if actual == expected,
        do: {:ok, binary_part(binary, 0, data_len)},
        else: {:error, :pkcs12_decryption_failed}
    else
      {:error, :pkcs12_decryption_failed}
    end
  end

  defp pkcs7_unpad(_), do: {:error, :pkcs12_decryption_failed}

  # --- PKCS#12 Building ---

  defp build_shrouded_key_bag(private_key_der, password, iterations) do
    {pbes2_alg_id, ciphertext} = encrypt_pbes2(private_key_der, password, iterations)
    enc_key_info = der_sequence([pbes2_alg_id, der_octet_string(ciphertext)])

    bag =
      der_sequence([
        der_oid(@oid_shrouded_key_bag),
        der_tag(0xA0, enc_key_info)
      ])

    {:ok, bag}
  end

  defp build_cert_bags(cert_ders) do
    bags =
      Enum.map(cert_ders, fn cert_der ->
        cert_bag =
          der_sequence([der_oid(@oid_x509_cert), der_tag(0xA0, der_octet_string(cert_der))])

        der_sequence([der_oid(@oid_cert_bag), der_tag(0xA0, cert_bag)])
      end)

    {:ok, bags}
  end

  defp build_data_content_info(inner_bytes) do
    {:ok, der_sequence([der_oid(@oid_data), der_tag(0xA0, der_octet_string(inner_bytes))])}
  end

  defp build_encrypted_content_info(plaintext, password, iterations) do
    {pbes2_alg_id, ciphertext} = encrypt_pbes2(plaintext, password, iterations)

    eci =
      der_sequence([
        der_oid(@oid_data),
        pbes2_alg_id,
        der_tag(0x80, ciphertext)
      ])

    enc_data = der_sequence([der_integer(0), eci])
    {:ok, der_sequence([der_oid(@oid_encrypted_data), der_tag(0xA0, enc_data)])}
  end

  defp encrypt_pbes2(plaintext, password, iterations) do
    salt = :crypto.strong_rand_bytes(16)
    iv = :crypto.strong_rand_bytes(16)
    key = :crypto.pbkdf2_hmac(:sha256, password, salt, iterations, 32)
    pad_len = 16 - rem(byte_size(plaintext), 16)
    padded = plaintext <> :binary.copy(<<pad_len>>, pad_len)
    ciphertext = :crypto.crypto_one_time(:aes_256_cbc, key, iv, padded, true)

    prf_alg = der_sequence([der_oid(@oid_hmac_sha256), der_null()])

    pbkdf2_params =
      der_sequence([
        der_octet_string(salt),
        der_integer(iterations),
        der_integer(32),
        prf_alg
      ])

    kdf_alg = der_sequence([der_oid(@oid_pbkdf2), pbkdf2_params])
    enc_alg = der_sequence([der_oid(@oid_aes_256_cbc), der_octet_string(iv)])
    pbes2_alg = der_sequence([der_oid(@oid_pbes2), der_sequence([kdf_alg, enc_alg])])

    {pbes2_alg, ciphertext}
  end

  # --- ASN.1 DER/BER TLV Parser ---

  defp decode_octet_string_tlv(bytes) do
    case parse_tlv(bytes) do
      {:ok, {0x04, val}, _} -> {:ok, val}
      {:ok, {0x24, inner}, _} -> concat_constructed_octet_strings(inner, [])
      _ -> {:error, :invalid_octet_string}
    end
  end

  defp decode_implicit_octet_string({0x80, val}), do: {:ok, val}

  defp decode_implicit_octet_string({0xA0, inner}),
    do: concat_constructed_octet_strings(inner, [])

  defp decode_implicit_octet_string(_), do: {:error, :invalid_octet_string}

  defp concat_constructed_octet_strings(<<>>, acc),
    do: {:ok, IO.iodata_to_binary(Enum.reverse(acc))}

  defp concat_constructed_octet_strings(bytes, acc) do
    case parse_tlv(bytes) do
      {:ok, {0x04, chunk}, rest} ->
        concat_constructed_octet_strings(rest, [chunk | acc])

      {:ok, {0x24, inner}, rest} ->
        with {:ok, chunk} <- concat_constructed_octet_strings(inner, []) do
          concat_constructed_octet_strings(rest, [chunk | acc])
        end

      _ ->
        {:error, :invalid_octet_string}
    end
  end

  defp parse_sequence(bytes), do: parse_sequence(bytes, [])

  defp parse_sequence(<<>>, acc), do: {:ok, Enum.reverse(acc)}

  defp parse_sequence(bytes, acc) do
    case parse_tlv(bytes) do
      {:ok, tlv, rest} -> parse_sequence(rest, [tlv | acc])
      {:error, _} = err -> err
    end
  end

  defp parse_tlv(<<tag, 0x80, rest::binary>>) do
    collect_indefinite(rest, tag, [])
  end

  defp parse_tlv(<<tag, len, rest::binary>>) when len < 0x80 and byte_size(rest) >= len do
    <<val::binary-size(^len), trailing::binary>> = rest
    {:ok, {tag, val}, trailing}
  end

  defp parse_tlv(<<tag, first_len, rest::binary>>) when first_len > 0x80 do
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

  defp parse_tlv(_), do: {:error, :invalid_der}

  defp collect_indefinite(<<0x00, 0x00, rest::binary>>, tag, acc) do
    {:ok, {tag, IO.iodata_to_binary(Enum.reverse(acc))}, rest}
  end

  defp collect_indefinite(bytes, tag, acc) do
    case parse_tlv(bytes) do
      {:ok, {inner_tag, inner_val}, rest} ->
        encoded = der_tag(inner_tag, inner_val)
        collect_indefinite(rest, tag, [encoded | acc])

      {:error, _} = err ->
        err
    end
  end

  # --- DER Primitives ---

  defp der_sequence(elements), do: der_tag(0x30, IO.iodata_to_binary(elements))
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
