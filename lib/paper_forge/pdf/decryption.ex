defmodule PaperForge.PDF.Decryption do
  @moduledoc false
  import Bitwise
  alias PaperForge.PDF.Syntax
  alias PaperForge.{Reference, Security, Stream}

  @r4_padding <<0x28, 0xBF, 0x4E, 0x5E, 0x4E, 0x75, 0x8A, 0x41, 0x64, 0x00, 0x4E, 0x56, 0xFF,
                0xFA, 0x01, 0x08, 0x2E, 0x2E, 0x00, 0xB6, 0xD0, 0x68, 0x3E, 0x80, 0x2F, 0x0C,
                0xA9, 0xFE, 0x64, 0x53, 0x69, 0x7A>>

  def authenticate(_, _, nil), do: Syntax.fail(:password_required)

  def authenticate(_, _, password) when not is_binary(password),
    do: Syntax.fail(:invalid_password)

  def authenticate(dictionary, _, _) when not is_map(dictionary),
    do: Syntax.fail(:invalid_encryption_dictionary)

  def authenticate(dictionary, trailer, password) do
    case {dictionary["Filter"], dictionary["V"], dictionary["R"]} do
      {{:name, "Standard"}, 5, revision} when revision in [5, 6] ->
        authenticate_v5(dictionary, password, revision)

      {{:name, "Standard"}, 4, 4} ->
        authenticate_v4(dictionary, trailer, password)

      {{:name, "Standard"}, 1, 2} ->
        authenticate_rc4(dictionary, trailer, password, 1, 2)

      {{:name, "Standard"}, 2, revision} when revision in [2, 3] ->
        authenticate_rc4(dictionary, trailer, password, 2, revision)

      _ ->
        Syntax.fail({:unsupported_encryption, Map.take(dictionary, ["Filter", "V", "R"])})
    end
  end

  defp authenticate_v5(dictionary, password, revision) do
    validate_crypt_filters(dictionary, "AESV3")
    password = binary_part(password, 0, min(byte_size(password), 127))
    user = bytes(dictionary["U"])
    owner = bytes(dictionary["O"])

    unless byte_size(user) == 48 and byte_size(owner) == 48,
      do: Syntax.fail(:invalid_encryption_dictionary)

    {key, authentication} =
      cond do
        valid_password?(password, owner, user, revision) ->
          {unwrap(password, owner, user, bytes(dictionary["OE"]), revision), :owner}

        valid_password?(password, user, "", revision) ->
          {unwrap(password, user, "", bytes(dictionary["UE"]), revision), :user}

        true ->
          Syntax.fail(:invalid_password)
      end

    permissions = dictionary["P"]
    encrypt_metadata = Map.get(dictionary, "EncryptMetadata", true)
    verify_permissions(key, bytes(dictionary["Perms"]), permissions, encrypt_metadata)

    build_context(
      :aes_256_cbc,
      key,
      revision,
      permissions,
      encrypt_metadata,
      authentication,
      dictionary
    )
  end

  defp authenticate_v4(dictionary, trailer, password) do
    validate_crypt_filters(dictionary, "AESV2")
    key_len = v4_key_length(dictionary)
    user = bytes(dictionary["U"])
    owner = bytes(dictionary["O"])
    permissions = dictionary["P"]

    unless byte_size(user) == 32 and byte_size(owner) == 32 and is_integer(permissions),
      do: Syntax.fail(:invalid_encryption_dictionary)

    file_id = extract_file_id(trailer)
    encrypt_metadata = Map.get(dictionary, "EncryptMetadata", true)

    {key, authentication} =
      v4_authenticate_passwords(
        password,
        user,
        owner,
        permissions,
        file_id,
        encrypt_metadata,
        key_len
      )

    build_context(
      :aes_128_cbc,
      key,
      4,
      permissions,
      encrypt_metadata,
      authentication,
      dictionary
    )
  end

  defp authenticate_rc4(dictionary, trailer, password, version, revision) do
    key_len = rc4_key_length(dictionary, version)
    user = bytes(dictionary["U"])
    owner = bytes(dictionary["O"])
    permissions = dictionary["P"]

    unless byte_size(user) == 32 and byte_size(owner) == 32 and is_integer(permissions),
      do: Syntax.fail(:invalid_encryption_dictionary)

    file_id = extract_file_id(trailer)

    {key, authentication} =
      rc4_authenticate_passwords(password, user, owner, permissions, file_id, key_len, revision)

    build_context(:rc4, key, revision, permissions, true, authentication, dictionary)
  end

  defp rc4_key_length(dictionary, 1) do
    bits = Map.get(dictionary, "Length", 40)
    unless bits == 40, do: Syntax.fail(:invalid_encryption_dictionary)
    5
  end

  defp rc4_key_length(dictionary, 2) do
    bits = Map.get(dictionary, "Length", 40)

    unless is_integer(bits) and bits in 40..128 and rem(bits, 8) == 0,
      do: Syntax.fail(:invalid_encryption_dictionary)

    div(bits, 8)
  end

  defp build_context(
         cipher,
         key,
         revision,
         permissions,
         encrypt_metadata,
         authentication,
         dictionary
       ) do
    %{
      cipher: cipher,
      key: key,
      revision: revision,
      permissions: permissions,
      encrypt_metadata: encrypt_metadata,
      authentication: authentication,
      streams: dictionary["StmF"] != {:name, "Identity"},
      strings: dictionary["StrF"] != {:name, "Identity"}
    }
  end

  defp validate_crypt_filters(dictionary, cfm) do
    Enum.each(["StmF", "StrF"], fn field ->
      name = dictionary[field]

      unless name == {:name, "Identity"} or valid_filter?(dictionary, name, cfm),
        do: Syntax.fail(:unsupported_crypt_filter)
    end)

    if dictionary["EFF"] && dictionary["EFF"] != dictionary["StmF"],
      do: Syntax.fail(:unsupported_embedded_file_crypt_filter)
  end

  defp valid_filter?(%{"CF" => cf}, {:name, name}, cfm) when is_map(cf) do
    case cf[name] do
      %{"CFM" => {:name, ^cfm}} -> true
      _ -> false
    end
  end

  defp valid_filter?(_, _, _), do: false

  defp v4_key_length(dictionary) do
    bits = Map.get(dictionary, "Length", 128)

    unless is_integer(bits) and rem(bits, 8) == 0,
      do: Syntax.fail(:invalid_encryption_dictionary)

    key_len = div(bits, 8)
    unless key_len == 16, do: Syntax.fail(:invalid_encryption_dictionary)
    key_len
  end

  defp extract_file_id(%{"ID" => [first | _]}), do: bytes(first)
  defp extract_file_id(_), do: ""

  defp bytes({:hex_string, data}) when is_binary(data), do: data
  defp bytes(data) when is_binary(data), do: data
  defp bytes(_), do: Syntax.fail(:invalid_encryption_dictionary)

  defp hash(password, salt, user, 5), do: :crypto.hash(:sha256, password <> salt <> user)
  defp hash(password, salt, user, 6), do: Security.password_hash(password, salt, user)

  defp valid_password?(password, entry, user, revision) do
    <<expected::binary-size(32), salt::binary-size(8), _::binary>> = entry
    :crypto.hash_equals(expected, hash(password, salt, user, revision))
  end

  defp unwrap(password, entry, user, wrapped, revision) do
    unless byte_size(wrapped) == 32, do: Syntax.fail(:invalid_encryption_dictionary)
    salt = binary_part(entry, 40, 8)
    key = hash(password, salt, user, revision)
    :crypto.crypto_one_time(:aes_256_cbc, key, <<0::128>>, wrapped, false)
  end

  defp verify_permissions(key, perms, expected, metadata) when byte_size(perms) == 16 do
    case :crypto.crypto_one_time(:aes_256_ecb, key, perms, false) do
      <<^expected::signed-little-32, 0xFFFFFFFF::little-32, flag, "adb", _::binary-size(4)>>
      when flag in [?T, ?F] ->
        if flag == ?T != metadata, do: Syntax.fail(:invalid_encrypted_permissions)

      _ ->
        Syntax.fail(:invalid_encrypted_permissions)
    end
  end

  defp verify_permissions(_, _, _, _), do: Syntax.fail(:invalid_encrypted_permissions)

  defp v4_authenticate_passwords(
         password,
         user,
         owner,
         permissions,
         file_id,
         encrypt_metadata,
         key_len
       ) do
    case v4_owner_key(password, owner, permissions, file_id, encrypt_metadata, key_len, user) do
      {:ok, key} ->
        {key, :owner}

      :error ->
        key = v4_file_key(password, owner, permissions, file_id, encrypt_metadata, key_len)

        if valid_v4_user?(key, user, file_id),
          do: {key, :user},
          else: Syntax.fail(:invalid_password)
    end
  end

  defp v4_owner_key(password, owner, permissions, file_id, encrypt_metadata, key_len, user) do
    owner_rc4_key =
      password
      |> pad_r4()
      |> then(&:crypto.hash(:md5, &1))
      |> md5_rounds(50, key_len)

    recovered_user =
      Enum.reduce(19..0//-1, owner, fn i, acc ->
        rc4(xor_bytes(owner_rc4_key, i), acc)
      end)

    file_key =
      v4_file_key(recovered_user, owner, permissions, file_id, encrypt_metadata, key_len)

    if valid_v4_user?(file_key, user, file_id), do: {:ok, file_key}, else: :error
  end

  defp v4_file_key(password, owner, permissions, file_id, encrypt_metadata, key_len) do
    metadata_suffix = if encrypt_metadata, do: <<>>, else: <<0xFF, 0xFF, 0xFF, 0xFF>>

    payload =
      pad_r4(password) <>
        owner <>
        <<permissions::signed-little-32>> <>
        file_id <>
        metadata_suffix

    :crypto.hash(:md5, payload)
    |> md5_rounds(50, key_len)
  end

  defp valid_v4_user?(file_key, user, file_id) do
    digest = :crypto.hash(:md5, @r4_padding <> file_id)

    computed =
      Enum.reduce(0..19, digest, fn i, acc ->
        rc4(xor_bytes(file_key, i), acc)
      end)

    :crypto.hash_equals(computed, binary_part(user, 0, 16))
  end

  defp rc4_authenticate_passwords(password, user, owner, permissions, file_id, key_len, revision) do
    case rc4_owner_key(password, owner, permissions, file_id, key_len, user, revision) do
      {:ok, key} ->
        {key, :owner}

      :error ->
        key = rc4_file_key(password, owner, permissions, file_id, key_len, revision)

        if valid_rc4_user?(key, user, file_id, revision),
          do: {key, :user},
          else: Syntax.fail(:invalid_password)
    end
  end

  defp rc4_owner_key(password, owner, permissions, file_id, key_len, user, revision) do
    digest = password |> pad_r4() |> then(&:crypto.hash(:md5, &1))

    owner_rc4_key =
      if revision >= 3 do
        digest |> md5_rounds(50, 16) |> binary_part(0, key_len)
      else
        binary_part(digest, 0, key_len)
      end

    recovered_user =
      if revision >= 3 do
        Enum.reduce(19..0//-1, owner, fn i, acc ->
          rc4(xor_bytes(owner_rc4_key, i), acc)
        end)
      else
        rc4(owner_rc4_key, owner)
      end

    file_key = rc4_file_key(recovered_user, owner, permissions, file_id, key_len, revision)

    if valid_rc4_user?(file_key, user, file_id, revision), do: {:ok, file_key}, else: :error
  end

  defp rc4_file_key(password, owner, permissions, file_id, key_len, revision) do
    payload = pad_r4(password) <> owner <> <<permissions::signed-little-32>> <> file_id
    digest = :crypto.hash(:md5, payload)

    if revision >= 3 do
      md5_rounds(digest, 50, key_len)
    else
      binary_part(digest, 0, key_len)
    end
  end

  defp valid_rc4_user?(file_key, user, _file_id, 2) do
    :crypto.hash_equals(rc4(file_key, @r4_padding), user)
  end

  defp valid_rc4_user?(file_key, user, file_id, 3) do
    valid_v4_user?(file_key, user, file_id)
  end

  defp pad_r4(password) do
    len = min(byte_size(password), 32)
    binary_part(password, 0, len) <> binary_part(@r4_padding, 0, 32 - len)
  end

  defp md5_rounds(digest, 0, key_len), do: binary_part(digest, 0, key_len)

  defp md5_rounds(digest, rounds, key_len) do
    digest
    |> binary_part(0, key_len)
    |> then(&:crypto.hash(:md5, &1))
    |> md5_rounds(rounds - 1, key_len)
  end

  defp xor_bytes(bytes, mask) do
    for <<b <- bytes>>, into: <<>>, do: <<bxor(b, mask)>>
  end

  defp rc4(key, data) do
    s = rc4_ksa(key)
    {out, _, _, _} = rc4_prga(data, s, 0, 0, [])
    out |> Enum.reverse() |> :erlang.list_to_binary()
  end

  defp rc4_ksa(key) do
    key_len = byte_size(key)
    s = List.to_tuple(Enum.to_list(0..255))

    {s, _} =
      Enum.reduce(0..255, {s, 0}, fn i, {s, j} ->
        si = elem(s, i)
        j = rem(j + si + :binary.at(key, rem(i, key_len)), 256)
        sj = elem(s, j)
        {s |> put_elem(i, sj) |> put_elem(j, si), j}
      end)

    s
  end

  defp rc4_prga(<<>>, s, i, j, acc), do: {acc, s, i, j}

  defp rc4_prga(<<byte, rest::binary>>, s, i, j, acc) do
    i = rem(i + 1, 256)
    si = elem(s, i)
    j = rem(j + si, 256)
    sj = elem(s, j)
    s = s |> put_elem(i, sj) |> put_elem(j, si)
    k = elem(s, rem(si + sj, 256))
    rc4_prga(rest, s, i, j, [bxor(byte, k) | acc])
  end

  def decrypt(value, context), do: decrypt(value, context, 0, 0)

  def decrypt(%Reference{} = reference, _, _, _), do: reference
  def decrypt({:name, _} = name, _, _, _), do: name

  def decrypt(%Stream{} = stream, context, object_id, generation) do
    metadata = stream.dictionary["Type"] == {:name, "Metadata"}

    data =
      if context.streams and (not metadata or context.encrypt_metadata),
        do: decrypt_binary(stream.data, context, object_id, generation),
        else: stream.data

    %{stream | data: data, dictionary: decrypt(stream.dictionary, context, object_id, generation)}
  end

  def decrypt({:hex_string, data}, %{strings: true} = context, object_id, generation),
    do: {:hex_string, decrypt_binary(data, context, object_id, generation)}

  def decrypt(value, %{strings: true} = context, object_id, generation) when is_binary(value),
    do: decrypt_binary(value, context, object_id, generation)

  # Signature Contents is excluded from document encryption by the PDF format.
  def decrypt(%{"Type" => {:name, "Sig"}} = value, context, object_id, generation),
    do: decrypt_signature(value, context, object_id, generation)

  def decrypt(%{"ByteRange" => _, "Contents" => _} = value, context, object_id, generation),
    do: decrypt_signature(value, context, object_id, generation)

  def decrypt(value, context, object_id, generation) when is_map(value) do
    Map.new(value, fn {key, val} -> {key, decrypt(val, context, object_id, generation)} end)
  end

  def decrypt(value, context, object_id, generation) when is_list(value),
    do: Enum.map(value, &decrypt(&1, context, object_id, generation))

  def decrypt(value, _, _, _), do: value

  defp decrypt_signature(value, context, object_id, generation) do
    Map.new(value, fn
      {"Contents", contents} -> {"Contents", contents}
      {key, item} -> {key, decrypt(item, context, object_id, generation)}
    end)
  end

  defp decrypt_binary(data, %{cipher: :rc4} = context, object_id, generation)
       when is_binary(data) do
    {:rc4, obj_key} = object_cipher_key(context, object_id, generation)
    rc4(obj_key, data)
  end

  defp decrypt_binary(<<iv::binary-size(16), encrypted::binary>>, context, object_id, generation)
       when byte_size(encrypted) > 0 and rem(byte_size(encrypted), 16) == 0 do
    {cipher, key} = object_cipher_key(context, object_id, generation)
    plain = :crypto.crypto_one_time(cipher, key, iv, encrypted, false)
    n = :binary.last(plain)

    unless n in 1..16 and binary_part(plain, byte_size(plain) - n, n) == :binary.copy(<<n>>, n),
      do: Syntax.fail(:invalid_encrypted_stream)

    binary_part(plain, 0, byte_size(plain) - n)
  end

  defp decrypt_binary(_, _, _, _), do: Syntax.fail(:invalid_encrypted_stream)

  defp object_cipher_key(%{cipher: :rc4, key: key}, object_id, generation) do
    digest = :crypto.hash(:md5, key <> <<object_id::little-24, generation::little-16>>)
    {:rc4, binary_part(digest, 0, min(byte_size(key) + 5, 16))}
  end

  defp object_cipher_key(%{cipher: :aes_128_cbc, key: key}, object_id, generation) do
    obj_key = :crypto.hash(:md5, key <> <<object_id::little-24, generation::little-16>> <> "sAlT")
    {:aes_128_cbc, obj_key}
  end

  defp object_cipher_key(%{key: key}, _object_id, _generation), do: {:aes_256_cbc, key}
end
