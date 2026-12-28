defmodule PaperForge.Release17SigVerifyRc4Test do
  use ExUnit.Case, async: false

  alias PaperForge.PDF.Inspection

  import Bitwise

  alias PaperForge.Page
  alias PaperForge.Security.LTV
  alias PaperForge.Signature
  alias SignCore.CMS.{SignedAttributes, SignedData}
  alias SignCore.PDF.Writer

  @key_path "test/fixtures/signing_key.pem"
  @cert_path "test/fixtures/signing_cert.pem"

  @r4_padding <<0x28, 0xBF, 0x4E, 0x5E, 0x4E, 0x75, 0x8A, 0x41, 0x64, 0x00, 0x4E, 0x56, 0xFF,
                0xFA, 0x01, 0x08, 0x2E, 0x2E, 0x00, 0xB6, 0xD0, 0x68, 0x3E, 0x80, 0x2F, 0x0C,
                0xA9, 0xFE, 0x64, 0x53, 0x69, 0x7A>>

  describe "PaperForge.Signature.verify/2 and verify!/2" do
    test "verifies PS256 and RS256 PAdES-signed PDFs cryptographically" do
      base_pdf = sample_pdf("Signed Contract Content")

      assert {:ok, ps256_pdf} =
               Signature.sign(base_pdf,
                 certificate: {:pkcs8, key_path: @key_path, cert_path: @cert_path},
                 alg: :PS256,
                 reason: "Approved (PS256)"
               )

      assert {:ok, [ps256_sig]} = Signature.verify(ps256_pdf)
      assert ps256_sig == hd(Signature.verify!(ps256_pdf))
      assert ps256_sig.valid? == true
      assert ps256_sig.digest_valid? == true
      assert ps256_sig.signature_valid? == true
      assert ps256_sig.covers_whole_document? == true
      assert ps256_sig.hash_algorithm == :sha256
      assert ps256_sig.reason == "Approved (PS256)"
      assert ps256_sig.signer_subject =~ "CN=PaperForge Test"
      assert [0, l1, o2, l2] = ps256_sig.byte_range
      assert l1 > 0 and o2 > l1 and o2 + l2 == byte_size(ps256_pdf)

      rs256_pdf = sign_pdf_rs256(base_pdf, "Approved (RS256)")
      assert {:ok, [rs256_sig]} = Signature.verify(rs256_pdf)
      assert rs256_sig.valid? == true
      assert rs256_sig.digest_valid? == true
      assert rs256_sig.signature_valid? == true
      assert rs256_sig.covers_whole_document? == true
      assert rs256_sig.hash_algorithm == :sha256
      assert rs256_sig.reason == "Approved (RS256)"
      assert rs256_sig.signer_subject =~ "CN=PaperForge Test"
    end

    test "detects 1-byte tampering inside signed ByteRange" do
      base_pdf = sample_pdf("Tamper Detection Payload")

      assert {:ok, signed_pdf} =
               Signature.sign(base_pdf,
                 certificate: {:pkcs8, key_path: @key_path, cert_path: @cert_path},
                 alg: :PS256,
                 reason: "Integrity check"
               )

      {pos, _len} = :binary.match(signed_pdf, "Tamper Detection Payload")
      tampered = flip_byte_at(signed_pdf, pos)

      assert {:ok, [sig]} = Signature.verify(tampered)
      assert sig.digest_valid? == false
      assert sig.valid? == false
      assert sig.signature_valid? == true
    end

    test "verifies PAdES-signed PDF with incremental LTV /DSS update appended" do
      base_pdf = sample_pdf("LTV Incremental Update Agreement")

      assert {:ok, signed_pdf} =
               Signature.sign(base_pdf,
                 certificate: {:pkcs8, key_path: @key_path, cert_path: @cert_path},
                 alg: :PS256,
                 reason: "PAdES-LTV verification"
               )

      cert_der = extract_first_pem_der(@cert_path)
      ocsp_der = <<0x30, 0x03, 0x0A, 0x01, 0x00>>

      assert {:ok, ltv_pdf} =
               LTV.add_dss(signed_pdf, %{
                 certs: [cert_der],
                 ocsps: [ocsp_der]
               })

      assert {:ok, [sig]} = Signature.verify(ltv_pdf)
      assert sig.valid? == true
      assert sig.digest_valid? == true
      assert sig.signature_valid? == true
      assert sig.covers_whole_document? == false
      assert sig.reason == "PAdES-LTV verification"
    end

    @tag :tmp_dir
    test "accepts file paths, returns empty list for unsigned PDFs, and handles errors", %{
      tmp_dir: tmp_dir
    } do
      unsigned_pdf = sample_pdf("Unsigned Document")
      assert {:ok, []} = Signature.verify(unsigned_pdf)

      assert {:ok, signed_pdf} =
               Signature.sign(unsigned_pdf,
                 certificate: {:pkcs8, key_path: @key_path, cert_path: @cert_path},
                 alg: :PS256
               )

      path = Path.join(tmp_dir, "signed.pdf")
      File.write!(path, signed_pdf)

      assert {:ok, [sig]} = Signature.verify(path)
      assert sig.valid? == true

      assert {:error, :invalid_pdf_header} = Signature.verify("not-a-pdf")
      assert {:error, {:unknown_option, :bogus}} = Signature.verify(signed_pdf, bogus: true)

      assert_raise ArgumentError, ~r/could not verify PDF signatures/, fn ->
        Signature.verify!("not-a-pdf")
      end
    end
  end

  describe "Legacy RC4-128 (V=2, R=3) and RC4-40 (V=1, R=2) decryption" do
    @tag :tmp_dir
    test "decrypts RC4-128 (V=2, R=3) PDFs with user and owner passwords and rejects wrong passwords",
         %{tmp_dir: tmp_dir} do
      user_pw = "user-rc4-128"
      owner_pw = "owner-rc4-128"
      secret_text = "Confidential RC4-128 Payload"
      title = "Legacy RC4-128 Title"

      pdf = build_rc4_encrypted_pdf(2, 3, 128, user_pw, owner_pw, secret_text, title)
      path = Path.join(tmp_dir, "rc4_128.pdf")
      File.write!(path, pdf)

      assert {:error, :password_required} = PaperForge.open(path)
      assert {:error, :invalid_password} = PaperForge.open(path, password: "wrong-password")

      assert {:ok, user_doc} = PaperForge.open(path, password: user_pw)
      assert Inspection.extract_text(user_doc, format: :text) =~ secret_text
      assert Inspection.metadata(user_doc)["Title"] == {:hex_string, title}
      assert user_doc.source_info.encryption.revision == 3
      assert user_doc.source_info.encryption.authentication == :user

      assert {:ok, owner_doc} = PaperForge.open(path, password: owner_pw)
      assert Inspection.extract_text(owner_doc, format: :text) =~ secret_text
      assert Inspection.metadata(owner_doc)["Title"] == {:hex_string, title}
      assert owner_doc.source_info.encryption.authentication == :owner
    end

    @tag :tmp_dir
    test "decrypts RC4-40 (V=1, R=2) PDFs with user and owner passwords and rejects wrong passwords",
         %{tmp_dir: tmp_dir} do
      user_pw = "user40"
      owner_pw = "owner40"
      secret_text = "Legacy RC4-40 Content"
      title = "Legacy RC4-40 Title"

      pdf = build_rc4_encrypted_pdf(1, 2, 40, user_pw, owner_pw, secret_text, title)
      path = Path.join(tmp_dir, "rc4_40.pdf")
      File.write!(path, pdf)

      assert {:error, :password_required} = PaperForge.open(path)
      assert {:error, :invalid_password} = PaperForge.open(path, password: "bad")

      assert {:ok, user_doc} = PaperForge.open(path, password: user_pw)
      assert Inspection.extract_text(user_doc, format: :text) =~ secret_text
      assert Inspection.metadata(user_doc)["Title"] == {:hex_string, title}
      assert user_doc.source_info.encryption.revision == 2
      assert user_doc.source_info.encryption.authentication == :user

      assert {:ok, owner_doc} = PaperForge.open(path, password: owner_pw)
      assert Inspection.extract_text(owner_doc, format: :text) =~ secret_text
      assert Inspection.metadata(owner_doc)["Title"] == {:hex_string, title}
      assert owner_doc.source_info.encryption.authentication == :owner
    end
  end

  # --- Helpers ---

  defp sample_pdf(text) do
    PaperForge.new(compress: false)
    |> PaperForge.add_page(fn page ->
      Page.text(page, text, x: 48, y: 740, font: :helvetica, size: 12)
    end)
    |> PaperForge.to_binary()
  end

  defp flip_byte_at(bin, pos) do
    <<prefix::binary-size(^pos), byte, suffix::binary>> = bin
    <<prefix::binary, bxor(byte, 0x01), suffix::binary>>
  end

  defp extract_first_pem_der(path) do
    path
    |> File.read!()
    |> :public_key.pem_decode()
    |> hd()
    |> elem(1)
  end

  defp sign_pdf_rs256(base_pdf, reason) do
    cert_der = extract_first_pem_der(@cert_path)
    [key_entry] = @key_path |> File.read!() |> :public_key.pem_decode()
    priv_key = :public_key.pem_entry_decode(key_entry)

    {:ok, prepared} = Writer.prepare(base_pdf, reason: reason)
    digest = :crypto.hash(:sha256, prepared.signed_input)
    {:ok, attrs} = SignedAttributes.build(digest: digest)
    {:ok, tbs} = SignedAttributes.to_be_signed(attrs)
    raw_sig = :public_key.sign(tbs, :sha256, priv_key)

    {:ok, cms_der} =
      SignedData.build(attrs, raw_sig,
        certificates: [cert_der],
        digest_algorithm: :sha256,
        signature_algorithm: :rsa_sha256
      )

    {:ok, signed_pdf} = Writer.inject_signature(prepared, cms_der)
    signed_pdf
  end

  # Constructs a minimal, ISO 32000-1 §7.6.3 spec-compliant RC4 encrypted PDF.
  defp build_rc4_encrypted_pdf(v, r, bits, user_pw, owner_pw, text, title) do
    key_len = div(bits, 8)
    permissions = -44

    file_id =
      <<0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x88, 0x99, 0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0xFF,
        0x01>>

    o_entry = compute_o_entry(owner_pw, user_pw, key_len, r)
    file_key = compute_file_key(user_pw, o_entry, permissions, file_id, key_len, r)
    u_entry = compute_u_entry(file_key, file_id, r)

    content_plain = "BT /F1 12 Tf 48 740 Td (#{text}) Tj ET\n"
    content_enc = rc4_encrypt_object(file_key, 4, 0, content_plain)
    title_enc_hex = rc4_encrypt_object(file_key, 6, 0, title) |> Base.encode16()

    length_entry = if v == 2, do: " /Length #{bits}", else: ""

    objects = [
      {1, "<< /Type /Catalog /Pages 2 0 R >>"},
      {2, "<< /Type /Pages /Kids [3 0 R] /Count 1 >>"},
      {3,
       "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] " <>
         "/Resources << /Font << /F1 5 0 R >> >> /Contents 4 0 R >>"},
      {4, "<< /Length #{byte_size(content_enc)} >>\nstream\n#{content_enc}\nendstream"},
      {5, "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"},
      {6, "<< /Title <#{title_enc_hex}> >>"},
      {7,
       "<< /Filter /Standard /V #{v} /R #{r}#{length_entry} /P #{permissions} " <>
         "/O <#{Base.encode16(o_entry)}> /U <#{Base.encode16(u_entry)}> >>"}
    ]

    assemble_pdf(objects, file_id)
  end

  defp assemble_pdf(objects, file_id) do
    header = "%PDF-1.4\n"

    {body_chunks, offsets, final_offset} =
      Enum.reduce(objects, {[], [], byte_size(header)}, fn {id, body}, {chunks, offs, pos} ->
        chunk = "#{id} 0 obj\n#{body}\nendobj\n"
        {[chunk | chunks], [pos | offs], pos + byte_size(chunk)}
      end)

    xref_entries =
      offsets
      |> Enum.reverse()
      |> Enum.map_join("", fn off ->
        :io_lib.format(~c"~10..0B 00000 n \n", [off]) |> IO.iodata_to_binary()
      end)

    id_hex = Base.encode16(file_id)

    header <>
      (body_chunks |> Enum.reverse() |> IO.iodata_to_binary()) <>
      "xref\n0 #{length(objects) + 1}\n0000000000 65535 f \n" <>
      xref_entries <>
      "trailer\n<< /Size #{length(objects) + 1} /Root 1 0 R /Info 6 0 R /Encrypt 7 0 R " <>
      "/ID [<#{id_hex}> <#{id_hex}>] >>\n" <>
      "startxref\n#{final_offset}\n%%EOF\n"
  end

  defp compute_o_entry(owner_pw, user_pw, key_len, r) do
    digest = :crypto.hash(:md5, pad_pw(owner_pw))

    owner_key =
      if r >= 3 do
        digest |> md5_rounds(50, 16) |> binary_part(0, key_len)
      else
        binary_part(digest, 0, key_len)
      end

    padded_user = pad_pw(user_pw)

    if r >= 3 do
      Enum.reduce(0..19, padded_user, fn i, acc ->
        rc4(xor_bytes(owner_key, i), acc)
      end)
    else
      rc4(owner_key, padded_user)
    end
  end

  defp compute_file_key(user_pw, o_entry, permissions, file_id, key_len, r) do
    digest =
      :crypto.hash(
        :md5,
        pad_pw(user_pw) <> o_entry <> <<permissions::signed-little-32>> <> file_id
      )

    if r >= 3 do
      md5_rounds(digest, 50, key_len)
    else
      binary_part(digest, 0, key_len)
    end
  end

  defp compute_u_entry(file_key, _file_id, 2) do
    rc4(file_key, @r4_padding)
  end

  defp compute_u_entry(file_key, file_id, 3) do
    digest = :crypto.hash(:md5, @r4_padding <> file_id)

    encrypted =
      Enum.reduce(0..19, digest, fn i, acc ->
        rc4(xor_bytes(file_key, i), acc)
      end)

    encrypted <> :binary.copy(<<0>>, 16)
  end

  defp rc4_encrypt_object(file_key, obj_id, gen, data) do
    digest = :crypto.hash(:md5, file_key <> <<obj_id::little-24, gen::little-16>>)
    obj_key = binary_part(digest, 0, min(byte_size(file_key) + 5, 16))
    rc4(obj_key, data)
  end

  defp pad_pw(password) do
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
    key_len = byte_size(key)
    s = List.to_tuple(Enum.to_list(0..255))

    {s, _} =
      Enum.reduce(0..255, {s, 0}, fn i, {s, j} ->
        si = elem(s, i)
        j = rem(j + si + :binary.at(key, rem(i, key_len)), 256)
        sj = elem(s, j)
        {s |> put_elem(i, sj) |> put_elem(j, si), j}
      end)

    rc4_prga(data, s, 0, 0, [])
    |> Enum.reverse()
    |> :erlang.list_to_binary()
  end

  defp rc4_prga(<<>>, _s, _i, _j, acc), do: acc

  defp rc4_prga(<<byte, rest::binary>>, s, i, j, acc) do
    i = rem(i + 1, 256)
    si = elem(s, i)
    j = rem(j + si, 256)
    sj = elem(s, j)
    s = s |> put_elem(i, sj) |> put_elem(j, si)
    k = elem(s, rem(si + sj, 256))
    rc4_prga(rest, s, i, j, [bxor(byte, k) | acc])
  end
end
