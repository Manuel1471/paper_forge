defmodule PaperForge.CryptoComprehensiveTest do
  use ExUnit.Case, async: true

  alias PaperForge.PDF.Inspection
  use ExUnitProperties

  import Bitwise

  alias PaperForge.Page
  alias PaperForge.PDF.Decryption
  alias PaperForge.Security
  alias PaperForge.Security.{LTV, PKCS12}
  alias PaperForge.Signature
  alias PaperForge.Signature.Providers.OTP
  alias PaperForge.Stream

  @fixture_dir Path.expand("../fixtures", __DIR__)
  @key_path Path.join(@fixture_dir, "signing_key.pem")
  @cert_path Path.join(@fixture_dir, "signing_cert.pem")

  @r4_padding <<0x28, 0xBF, 0x4E, 0x5E, 0x4E, 0x75, 0x8A, 0x41, 0x64, 0x00, 0x4E, 0x56, 0xFF,
                0xFA, 0x01, 0x08, 0x2E, 0x2E, 0x00, 0xB6, 0xD0, 0x68, 0x3E, 0x80, 0x2F, 0x0C,
                0xA9, 0xFE, 0x64, 0x53, 0x69, 0x7A>>

  describe "PKCS12 build, parse, and load" do
    test "round-trips RSA and ECDSA bundles with PBES2 AES-256-CBC" do
      rsa_key_der = read_first_pem_der(@key_path)
      rsa_cert_der = read_first_pem_der(@cert_path)

      assert {:ok, rsa_pfx} =
               PKCS12.build(rsa_key_der, [rsa_cert_der], "rsa-pass", iterations: 100)

      assert {:ok, parsed_rsa} = PKCS12.parse(rsa_pfx, "rsa-pass")
      assert parsed_rsa.key_type == :rsa
      assert parsed_rsa.cert_ders == [rsa_cert_der]

      for curve <- [:secp256r1, :secp384r1] do
        {key_der, cert_der} = generate_ec_der(curve, "PKCS12 #{curve}")

        assert {:ok, ec_pfx} =
                 PKCS12.build(key_der, [cert_der, rsa_cert_der], "ec-secret", iterations: 100)

        assert {:ok, parsed_ec} = PKCS12.parse(ec_pfx, "ec-secret")
        assert parsed_ec.key_type == :ec
        assert parsed_ec.cert_ders == [cert_der, rsa_cert_der]
      end
    end

    @tag :tmp_dir
    test "loads from disk, handles empty password, and rejects wrong or malformed inputs", %{
      tmp_dir: tmp_dir
    } do
      {key_der, cert_der} = generate_ec_der(:secp256r1, "Disk Bundle")
      assert {:ok, pfx} = PKCS12.build(key_der, [cert_der], "", iterations: 50)
      path = Path.join(tmp_dir, "bundle.p12")
      File.write!(path, pfx)

      assert {:ok, loaded} = PKCS12.load(path)
      assert loaded.key_type == :ec
      assert loaded.cert_ders == [cert_der]

      assert {:ok, protected_pfx} = PKCS12.build(key_der, [cert_der], "correct", iterations: 50)
      assert {:error, _} = PKCS12.parse(protected_pfx, "wrong-password")
      assert {:error, _} = PKCS12.parse(binary_part(protected_pfx, 0, 20), "correct")
      assert {:error, _} = PKCS12.parse("not-a-valid-der-blob", "correct")
      assert {:error, :invalid_pkcs12_arguments} = PKCS12.parse(:not_binary, "pw")
      assert {:error, :invalid_pkcs12_build_arguments} = PKCS12.build(key_der, [], "pw")
      assert {:error, {:bundle_not_found, _}} = PKCS12.load(Path.join(tmp_dir, "missing.p12"))
    end

    property "round-trips arbitrary printable passwords through PKCS12.build/4 and parse/2" do
      {key_der, cert_der} = generate_ec_der(:secp256r1, "Prop PKCS12")

      check all(password <- string(:printable, max_length: 32), max_runs: 25) do
        assert {:ok, pfx} = PKCS12.build(key_der, [cert_der], password, iterations: 20)
        assert {:ok, parsed} = PKCS12.parse(pfx, password)
        assert parsed.key_type == :ec
        assert parsed.cert_ders == [cert_der]
      end
    end
  end

  describe "Signature RSA, ECDSA, trust store, and tampering" do
    for {alg, expected_hash} <- [
          {:RS256, :sha256},
          {:RS384, :sha384},
          {:RS512, :sha512},
          {:PS256, :sha256},
          {:PS384, :sha384},
          {:PS512, :sha512}
        ] do
      test "signs and verifies RSA #{alg} with trust_store" do
        pdf = sample_pdf("RSA #{unquote(alg)} payload")
        cert_pem = File.read!(@cert_path)

        assert {:ok, signed} =
                 Signature.sign(pdf,
                   provider: OTP,
                   certificate: {:pkcs8, key_path: @key_path, cert_path: @cert_path},
                   alg: unquote(alg),
                   reason: "RSA #{unquote(alg)} check"
                 )

        assert {:ok, [sig]} = Signature.verify(signed, trust_store: [cert_pem])
        assert sig.valid? == true
        assert sig.digest_valid? == true
        assert sig.signature_valid? == true
        assert sig.covers_whole_document? == true
        assert sig.hash_algorithm == unquote(expected_hash)
        assert sig.trust_status == :trusted
      end
    end

    for {curve, alg, expected_hash} <- [
          {:secp256r1, :ES256, :sha256},
          {:secp384r1, :ES384, :sha384},
          {:secp521r1, :ES512, :sha512}
        ] do
      test "signs and verifies ECDSA #{alg} (#{curve}) and detects tampering" do
        pdf = sample_pdf("ECDSA #{unquote(alg)} payload")
        {key_pem, cert_pem} = generate_ec_pem(unquote(curve), "EC #{unquote(alg)}")

        assert {:ok, signed} =
                 Signature.sign(pdf,
                   provider: OTP,
                   certificate: {:pkcs8, key_pem: key_pem, cert_pem: cert_pem},
                   alg: unquote(alg),
                   reason: "ECDSA #{unquote(alg)} check"
                 )

        assert {:ok, [sig]} = Signature.verify(signed, trust_store: [cert_pem])
        assert sig.valid? == true
        assert sig.hash_algorithm == unquote(expected_hash)
        assert sig.trust_status == :trusted

        {pos, _} = :binary.match(signed, "ECDSA #{unquote(alg)} payload")
        tampered = flip_byte(signed, pos)
        assert {:ok, [bad]} = Signature.verify(tampered, trust_store: [cert_pem])
        assert bad.valid? == false
        assert bad.digest_valid? == false
      end
    end

    test "distinguishes trusted, untrusted, and expired certificates via trust_store" do
      pdf = sample_pdf("Trust chain test")
      {ca_pem, leaf_key_pem, leaf_pem} = generate_ec_ca_chain(:secp256r1)
      {_other_key, other_ca_pem} = generate_ec_pem(:secp256r1, "Other CA")
      {exp_key, exp_cert} = generate_expired_ec_pem(:secp256r1, "Expired Signer")

      assert {:ok, signed_chain} =
               Signature.sign(pdf,
                 provider: OTP,
                 certificate: {:pkcs8, key_pem: leaf_key_pem, cert_pem: leaf_pem <> ca_pem},
                 alg: :ES256
               )

      assert {:ok, [trusted]} = Signature.verify(signed_chain, trust_store: [ca_pem])
      assert trusted.trust_status == :trusted

      assert {:ok, [untrusted]} = Signature.verify(signed_chain, trust_store: [other_ca_pem])
      assert untrusted.valid? == true
      assert untrusted.trust_status == :untrusted

      assert {:ok, signed_exp} =
               Signature.sign(pdf,
                 provider: OTP,
                 certificate: {:pkcs8, key_pem: exp_key, cert_pem: exp_cert},
                 alg: :ES256
               )

      assert {:ok, [expired]} = Signature.verify(signed_exp, trust_store: [exp_cert])
      assert expired.trust_status == :expired
    end

    test "supports 3-signer incremental chains, visible signatures, and LTV/DSS" do
      pdf = sample_pdf("Multi-signature and LTV agreement")
      rsa_cert_pem = File.read!(@cert_path)
      {ec1_key, ec1_cert} = generate_ec_pem(:secp256r1, "Signer Two")
      {ec2_key, ec2_cert} = generate_ec_pem(:secp384r1, "Signer Three")

      assert {:ok, s1} =
               Signature.sign(pdf,
                 provider: OTP,
                 certificate: {:pkcs8, key_path: @key_path, cert_path: @cert_path},
                 alg: :RS256,
                 reason: "Step 1",
                 visible: true,
                 rect: [40, 40, 220, 100],
                 multiple: true
               )

      assert s1 =~ "/Rect [40 40 220 100]"
      assert s1 =~ "/AP"

      assert {:ok, s2} =
               Signature.sign(s1,
                 provider: OTP,
                 certificate: {:pkcs8, key_pem: ec1_key, cert_pem: ec1_cert},
                 alg: :ES256,
                 reason: "Step 2",
                 multiple: true
               )

      assert {:ok, s3} =
               Signature.sign(s2,
                 provider: OTP,
                 certificate: {:pkcs8, key_pem: ec2_key, cert_pem: ec2_cert},
                 alg: :ES384,
                 reason: "Step 3",
                 multiple: true
               )

      assert {:ok, [v1, v2, v3]} =
               Signature.verify(s3, trust_store: [rsa_cert_pem, ec1_cert, ec2_cert])

      assert [v1.valid?, v2.valid?, v3.valid?] == [true, true, true]
      assert [v1.trust_status, v2.trust_status, v3.trust_status] == [:trusted, :trusted, :trusted]

      assert [v1.covers_whole_document?, v2.covers_whole_document?, v3.covers_whole_document?] ==
               [false, false, true]

      cert_der = read_first_pem_der(@cert_path)
      ocsp_der = <<0x30, 0x03, 0x0A, 0x01, 0x00>>
      crl_der = <<0x30, 0x04, 0x04, 0x02, 0x01, 0x02>>

      assert {:ok, ltv_pdf} =
               LTV.add_dss(s3, %{
                 certs: [cert_der],
                 ocsps: [ocsp_der],
                 crls: [crl_der],
                 vri: %{"AABBCCDD" => %{certs: [cert_der], ocsps: [ocsp_der], crls: [crl_der]}}
               })

      assert {:ok, dss} = LTV.inspect_dss(ltv_pdf)
      assert dss.present? == true
      assert dss.certs >= 1
      assert dss.ocsps >= 1
      assert dss.crls >= 1
      assert "AABBCCDD" in dss.vri_keys

      assert {:ok, after_ltv} = Signature.verify(ltv_pdf)
      assert Enum.all?(after_ltv, &(&1.valid? and &1.digest_valid? and &1.signature_valid?))
    end

    test "builds valid RFC 3161 timestamp requests for SHA-256, SHA-384, and SHA-512" do
      for {alg, digest_len} <- [sha256: 32, sha384: 48, sha512: 64] do
        req = LTV.build_timestamp_request("payload", hash_alg: alg, nonce: 12_345, cert_req: true)
        assert <<0x30, _::binary>> = req

        digest = :crypto.hash(alg, "payload")
        assert byte_size(digest) == digest_len

        prehashed_req =
          LTV.build_timestamp_request(digest,
            hash_alg: alg,
            prehashed: true,
            nonce: 12_345,
            cert_req: true
          )

        assert prehashed_req == req
      end
    end
  end

  describe "Encryption AES-256, AES-128, RC4, IV non-reuse, and permissions" do
    test "encrypts and decrypts AES-256 PDFs with user/owner passwords and permission flags" do
      pdf =
        PaperForge.new(compress: false)
        |> PaperForge.add_page(fn page ->
          Page.text(page, "Top Secret AES-256", x: 72, y: 720, size: 12)
        end)
        |> PaperForge.to_binary(
          security: [
            user_password: "user-256",
            owner_password: "owner-256",
            permissions: [print: :high_resolution, copy: true, modify: false],
            encrypt_metadata: false
          ]
        )

      assert {:error, :password_required} = PaperForge.open(pdf)
      assert {:error, :invalid_password} = PaperForge.open(pdf, password: "wrong")

      assert {:ok, udoc} = PaperForge.open(pdf, password: "user-256")
      assert udoc.source_info.encryption.authentication == :user
      assert Inspection.extract_text(udoc, format: :text) =~ "Top Secret AES-256"

      assert {:ok, odoc} = PaperForge.open(pdf, password: "owner-256")
      assert odoc.source_info.encryption.authentication == :owner
      assert Inspection.extract_text(odoc, format: :text) =~ "Top Secret AES-256"

      # Verify permission bit flags directly
      {:ok, _, enc_all} =
        Security.prepare([],
          owner_password: "o",
          permissions: [print: :high_resolution, copy: true, extract: true, modify: true]
        )

      {:ok, _, enc_none} = Security.prepare([], owner_password: "o", permissions: [])
      assert enc_all.value["P"] != enc_none.value["P"]
      assert band(enc_all.value["P"], 1 <<< 2) != 0
      assert band(enc_all.value["P"], 1 <<< 4) != 0
      assert band(enc_all.value["P"], 1 <<< 11) != 0
      assert band(enc_none.value["P"], 1 <<< 2) == 0

      assert {:error, {:unsupported_algorithm, :rc4}} =
               Security.prepare([], algorithm: :rc4, owner_password: "o")

      assert {:error, {:password_too_long, :user_password}} =
               Security.prepare([],
                 user_password: String.duplicate("a", 128),
                 owner_password: "o"
               )
    end

    test "decrypts AES-128 (V=4, R=4, AESV2) PDFs with user and owner passwords" do
      pdf = build_aes128_pdf("user-128", "owner-128", "AES-128 Secret Body", "AES-128 Title")

      assert {:error, :password_required} = PaperForge.open(pdf)
      assert {:error, :invalid_password} = PaperForge.open(pdf, password: "nope")

      assert {:ok, udoc} = PaperForge.open(pdf, password: "user-128")
      assert udoc.source_info.encryption.authentication == :user
      assert udoc.source_info.encryption.revision == 4
      assert Inspection.extract_text(udoc, format: :text) =~ "AES-128 Secret Body"
      assert Inspection.metadata(udoc)["Title"] == {:hex_string, "AES-128 Title"}

      assert {:ok, odoc} = PaperForge.open(pdf, password: "owner-128")
      assert odoc.source_info.encryption.authentication == :owner
      assert Inspection.extract_text(odoc, format: :text) =~ "AES-128 Secret Body"
    end

    test "decrypts legacy RC4-128 (V=2, R=3) and RC4-40 (V=1, R=2) PDFs and rejects bad passwords" do
      for {v, r, bits} <- [{2, 3, 128}, {1, 2, 40}] do
        pdf = build_rc4_pdf(v, r, bits, "u-#{bits}", "o-#{bits}", "RC4-#{bits} Text", "T#{bits}")

        assert {:error, :password_required} = PaperForge.open(pdf)
        assert {:error, :invalid_password} = PaperForge.open(pdf, password: "bad-#{bits}")

        assert {:ok, udoc} = PaperForge.open(pdf, password: "u-#{bits}")
        assert udoc.source_info.encryption.authentication == :user
        assert Inspection.extract_text(udoc, format: :text) =~ "RC4-#{bits} Text"

        assert {:ok, odoc} = PaperForge.open(pdf, password: "o-#{bits}")
        assert odoc.source_info.encryption.authentication == :owner
        assert Inspection.extract_text(odoc, format: :text) =~ "RC4-#{bits} Text"
      end
    end

    property "AES-256 encryption uses unique random IVs and round-trips arbitrary payloads" do
      {:ok, ctx, enc_obj} = Security.prepare([], user_password: "pw", owner_password: "opw")
      decoder = Decryption.authenticate(enc_obj.value, %{}, "pw")

      check all(payload <- binary(min_length: 1, max_length: 128), max_runs: 40) do
        {:hex_string, ct1} = Security.encrypt_object(payload, ctx)
        {:hex_string, ct2} = Security.encrypt_object(payload, ctx)

        assert ct1 != ct2
        assert binary_part(ct1, 0, 16) != binary_part(ct2, 0, 16)
        assert {:hex_string, ^payload} = Decryption.decrypt({:hex_string, ct1}, decoder)
        assert {:hex_string, ^payload} = Decryption.decrypt({:hex_string, ct2}, decoder)

        enc_stream = Security.encrypt_object(Stream.new(payload), ctx)
        assert %Stream{data: ^payload} = Decryption.decrypt(enc_stream, decoder)
      end
    end
  end

  # --- Helpers ---

  defp sample_pdf(text) do
    PaperForge.new(compress: false)
    |> PaperForge.add_page(fn page -> Page.text(page, text, x: 72, y: 720, size: 12) end)
    |> PaperForge.to_binary()
  end

  defp read_first_pem_der(path) do
    [{_, der, :not_encrypted} | _] = path |> File.read!() |> :public_key.pem_decode()
    der
  end

  defp flip_byte(bin, pos) do
    <<head::binary-size(^pos), byte, tail::binary>> = bin
    <<head::binary, bxor(byte, 0x01), tail::binary>>
  end

  defp ec_sig_oid(:secp256r1), do: {1, 2, 840, 10_045, 4, 3, 2}
  defp ec_sig_oid(:secp384r1), do: {1, 2, 840, 10_045, 4, 3, 3}
  defp ec_sig_oid(:secp521r1), do: {1, 2, 840, 10_045, 4, 3, 4}

  defp generate_ec_der(curve, cn) do
    validity = {:Validity, {:utcTime, ~c"250101000000Z"}, {:utcTime, ~c"350101000000Z"}}
    generate_ec_der_with_validity(curve, cn, validity)
  end

  defp generate_ec_der_with_validity(curve, cn, validity) do
    key = :public_key.generate_key({:namedCurve, curve})
    {:ECPrivateKey, _ver, _priv, named_curve, pub_point, _attrs} = key
    subject = rdn_cn(cn)
    sig_alg = {:SignatureAlgorithm, ec_sig_oid(curve), :asn1_NOVALUE}

    spki =
      {:OTPSubjectPublicKeyInfo, {:PublicKeyAlgorithm, {1, 2, 840, 10_045, 2, 1}, named_curve},
       {:ECPoint, pub_point}}

    tbs =
      {:OTPTBSCertificate, :v3, System.unique_integer([:positive]), sig_alg, subject, validity,
       subject, spki, :asn1_NOVALUE, :asn1_NOVALUE, :asn1_NOVALUE}

    cert_der = :public_key.pkix_sign(tbs, key)
    {_, key_der, :not_encrypted} = :public_key.pem_entry_encode(:PrivateKeyInfo, key)
    {key_der, cert_der}
  end

  defp generate_ec_pem(curve, cn) do
    {key_der, cert_der} = generate_ec_der(curve, cn)
    key_pem = :public_key.pem_encode([{:PrivateKeyInfo, key_der, :not_encrypted}])
    cert_pem = :public_key.pem_encode([{:Certificate, cert_der, :not_encrypted}])
    {key_pem, cert_pem}
  end

  defp generate_expired_ec_pem(curve, cn) do
    validity = {:Validity, {:utcTime, ~c"180101000000Z"}, {:utcTime, ~c"200101000000Z"}}
    {key_der, cert_der} = generate_ec_der_with_validity(curve, cn, validity)
    key_pem = :public_key.pem_encode([{:PrivateKeyInfo, key_der, :not_encrypted}])
    cert_pem = :public_key.pem_encode([{:Certificate, cert_der, :not_encrypted}])
    {key_pem, cert_pem}
  end

  defp generate_ec_ca_chain(curve) do
    sig_alg = {:SignatureAlgorithm, ec_sig_oid(curve), :asn1_NOVALUE}
    validity = {:Validity, {:utcTime, ~c"250101000000Z"}, {:utcTime, ~c"350101000000Z"}}

    ca_key = :public_key.generate_key({:namedCurve, curve})
    {:ECPrivateKey, _, _, ca_curve, ca_pub, _} = ca_key
    ca_sub = rdn_cn("Test Root CA")

    ca_spki =
      {:OTPSubjectPublicKeyInfo, {:PublicKeyAlgorithm, {1, 2, 840, 10_045, 2, 1}, ca_curve},
       {:ECPoint, ca_pub}}

    ca_bc = {:Extension, {2, 5, 29, 19}, true, {:BasicConstraints, true, :asn1_NOVALUE}}

    ca_tbs =
      {:OTPTBSCertificate, :v3, 1, sig_alg, ca_sub, validity, ca_sub, ca_spki, :asn1_NOVALUE,
       :asn1_NOVALUE, [ca_bc]}

    ca_der = :public_key.pkix_sign(ca_tbs, ca_key)
    ca_pem = :public_key.pem_encode([{:Certificate, ca_der, :not_encrypted}])

    leaf_key = :public_key.generate_key({:namedCurve, curve})
    {:ECPrivateKey, _, _, leaf_curve, leaf_pub, _} = leaf_key
    leaf_sub = rdn_cn("Test Leaf")

    leaf_spki =
      {:OTPSubjectPublicKeyInfo, {:PublicKeyAlgorithm, {1, 2, 840, 10_045, 2, 1}, leaf_curve},
       {:ECPoint, leaf_pub}}

    leaf_tbs =
      {:OTPTBSCertificate, :v3, 2, sig_alg, ca_sub, validity, leaf_sub, leaf_spki, :asn1_NOVALUE,
       :asn1_NOVALUE, :asn1_NOVALUE}

    leaf_der = :public_key.pkix_sign(leaf_tbs, ca_key)
    leaf_pem = :public_key.pem_encode([{:Certificate, leaf_der, :not_encrypted}])

    leaf_key_pem =
      :public_key.pem_encode([:public_key.pem_entry_encode(:PrivateKeyInfo, leaf_key)])

    {ca_pem, leaf_key_pem, leaf_pem}
  end

  defp rdn_cn(cn) do
    {:rdnSequence, [[{:AttributeTypeAndValue, {2, 5, 4, 3}, {:utf8String, cn}}]]}
  end

  defp build_aes128_pdf(user_pw, owner_pw, text, title) do
    permissions = -44
    file_id = <<1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16>>
    o_entry = compute_o_entry(owner_pw, user_pw, 16, 4)
    file_key = compute_file_key(user_pw, o_entry, permissions, file_id, 16, 4)
    u_entry = compute_u_entry(file_key, file_id, 4)

    content_enc = aes128_encrypt_obj(file_key, 4, 0, "BT /F1 12 Tf 48 740 Td (#{text}) Tj ET\n")
    title_hex = aes128_encrypt_obj(file_key, 6, 0, title) |> Base.encode16()

    encrypt_dict =
      "<< /Filter /Standard /V 4 /R 4 /Length 128 /P #{permissions} " <>
        "/O <#{Base.encode16(o_entry)}> /U <#{Base.encode16(u_entry)}> " <>
        "/CF << /StdCF << /AuthEvent /DocOpen /CFM /AESV2 /Length 16 >> >> " <>
        "/StmF /StdCF /StrF /StdCF >>"

    assemble_encrypted_pdf(content_enc, title_hex, encrypt_dict, file_id)
  end

  defp build_rc4_pdf(v, r, bits, user_pw, owner_pw, text, title) do
    key_len = div(bits, 8)
    permissions = -44
    file_id = <<16, 15, 14, 13, 12, 11, 10, 9, 8, 7, 6, 5, 4, 3, 2, 1>>
    o_entry = compute_o_entry(owner_pw, user_pw, key_len, r)
    file_key = compute_file_key(user_pw, o_entry, permissions, file_id, key_len, r)
    u_entry = compute_u_entry(file_key, file_id, r)

    content_enc = rc4_encrypt_obj(file_key, 4, 0, "BT /F1 12 Tf 48 740 Td (#{text}) Tj ET\n")
    title_hex = rc4_encrypt_obj(file_key, 6, 0, title) |> Base.encode16()
    len_entry = if v == 2, do: " /Length #{bits}", else: ""

    encrypt_dict =
      "<< /Filter /Standard /V #{v} /R #{r}#{len_entry} /P #{permissions} " <>
        "/O <#{Base.encode16(o_entry)}> /U <#{Base.encode16(u_entry)}> >>"

    assemble_encrypted_pdf(content_enc, title_hex, encrypt_dict, file_id)
  end

  defp assemble_encrypted_pdf(content_enc, title_hex, encrypt_dict, file_id) do
    objects = [
      {1, "<< /Type /Catalog /Pages 2 0 R >>"},
      {2, "<< /Type /Pages /Kids [3 0 R] /Count 1 >>"},
      {3,
       "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] " <>
         "/Resources << /Font << /F1 5 0 R >> >> /Contents 4 0 R >>"},
      {4, "<< /Length #{byte_size(content_enc)} >>\nstream\n#{content_enc}\nendstream"},
      {5, "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"},
      {6, "<< /Title <#{title_hex}> >>"},
      {7, encrypt_dict}
    ]

    header = "%PDF-1.6\n"

    {chunks, offsets, pos} =
      Enum.reduce(objects, {[], [], byte_size(header)}, fn {id, body}, {c, offs, p} ->
        chunk = "#{id} 0 obj\n#{body}\nendobj\n"
        {[chunk | c], [p | offs], p + byte_size(chunk)}
      end)

    xref =
      offsets
      |> Enum.reverse()
      |> Enum.map_join("", fn off ->
        :io_lib.format(~c"~10..0B 00000 n \n", [off]) |> IO.iodata_to_binary()
      end)

    id_hex = Base.encode16(file_id)

    header <>
      (chunks |> Enum.reverse() |> IO.iodata_to_binary()) <>
      "xref\n0 #{length(objects) + 1}\n0000000000 65535 f \n" <>
      xref <>
      "trailer\n<< /Size #{length(objects) + 1} /Root 1 0 R /Info 6 0 R /Encrypt 7 0 R " <>
      "/ID [<#{id_hex}> <#{id_hex}>] >>\nstartxref\n#{pos}\n%%EOF\n"
  end

  defp aes128_encrypt_obj(file_key, obj_id, gen, data) do
    obj_key = :crypto.hash(:md5, file_key <> <<obj_id::little-24, gen::little-16>> <> "sAlT")
    iv = :crypto.strong_rand_bytes(16)
    pad_len = 16 - rem(byte_size(data), 16)
    padded = data <> :binary.copy(<<pad_len>>, pad_len)
    iv <> :crypto.crypto_one_time(:aes_128_cbc, obj_key, iv, padded, true)
  end

  defp rc4_encrypt_obj(file_key, obj_id, gen, data) do
    digest = :crypto.hash(:md5, file_key <> <<obj_id::little-24, gen::little-16>>)
    rc4(binary_part(digest, 0, min(byte_size(file_key) + 5, 16)), data)
  end

  defp compute_o_entry(owner_pw, user_pw, key_len, r) do
    digest = :crypto.hash(:md5, pad_pw(owner_pw))

    owner_key =
      if r >= 3, do: md5_rounds(digest, 50, key_len), else: binary_part(digest, 0, key_len)

    padded_user = pad_pw(user_pw)

    if r >= 3 do
      Enum.reduce(0..19, padded_user, fn i, acc -> rc4(xor_bytes(owner_key, i), acc) end)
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

    if r >= 3, do: md5_rounds(digest, 50, key_len), else: binary_part(digest, 0, key_len)
  end

  defp compute_u_entry(file_key, _file_id, 2), do: rc4(file_key, @r4_padding)

  defp compute_u_entry(file_key, file_id, r) when r >= 3 do
    digest = :crypto.hash(:md5, @r4_padding <> file_id)
    enc = Enum.reduce(0..19, digest, fn i, acc -> rc4(xor_bytes(file_key, i), acc) end)
    enc <> :binary.copy(<<0>>, 16)
  end

  defp pad_pw(pw) do
    len = min(byte_size(pw), 32)
    binary_part(pw, 0, len) <> binary_part(@r4_padding, 0, 32 - len)
  end

  defp md5_rounds(digest, 0, key_len), do: binary_part(digest, 0, key_len)

  defp md5_rounds(digest, n, key_len) do
    digest
    |> binary_part(0, key_len)
    |> then(&:crypto.hash(:md5, &1))
    |> md5_rounds(n - 1, key_len)
  end

  defp xor_bytes(bytes, mask), do: for(<<b <- bytes>>, into: <<>>, do: <<bxor(b, mask)>>)

  defp rc4(key, data) do
    klen = byte_size(key)
    s0 = List.to_tuple(Enum.to_list(0..255))

    {s, _} =
      Enum.reduce(0..255, {s0, 0}, fn i, {s, j} ->
        si = elem(s, i)
        j = rem(j + si + :binary.at(key, rem(i, klen)), 256)
        sj = elem(s, j)
        {s |> put_elem(i, sj) |> put_elem(j, si), j}
      end)

    rc4_prga(data, s, 0, 0, []) |> Enum.reverse() |> :erlang.list_to_binary()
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
