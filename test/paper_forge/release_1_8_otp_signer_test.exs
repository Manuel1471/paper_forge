defmodule PaperForge.Release18OTPSignerTest do
  use ExUnit.Case, async: true

  alias PaperForge.Security.{LTV, PKCS12}
  alias PaperForge.Signature
  alias PaperForge.Signature.Providers.OTP

  @fixture_dir Path.expand("../fixtures", __DIR__)
  @key_path Path.join(@fixture_dir, "signing_key.pem")
  @cert_path Path.join(@fixture_dir, "signing_cert.pem")

  defp sample_pdf do
    PaperForge.new(compress: false)
    |> PaperForge.add_page(fn page -> page end)
    |> PaperForge.to_binary()
  end

  test "advertises all v1.8.0 OTP capabilities" do
    assert OTP.capabilities() == [:invisible, :visible, :incremental, :multiple, :timestamp]
  end

  for {alg, expected_hash} <- [
        {:RS256, :sha256},
        {:RS384, :sha384},
        {:PS256, :sha256},
        {:PS512, :sha512}
      ] do
    test "signs incrementally with #{alg} and passes cryptographic and trust verification" do
      pdf = sample_pdf()
      cert_pem = File.read!(@cert_path)

      assert {:ok, signed} =
               Signature.sign(pdf,
                 provider: OTP,
                 certificate: {:pkcs8, key_path: @key_path, cert_path: @cert_path},
                 alg: unquote(alg),
                 reason: "PaperForge OTP #{unquote(alg)} approval",
                 location: "Monterrey, Mexico",
                 contact_info: "security@paperforge.test"
               )

      assert String.starts_with?(signed, pdf)
      assert signed =~ "/ByteRange"
      assert signed =~ "/SubFilter /ETSI.CAdES.detached"
      assert signed =~ "PaperForge OTP #{unquote(alg)} approval"
      assert signed =~ "Monterrey, Mexico"

      assert {:ok, [result]} = PaperForge.verify_signatures(signed)
      assert result.valid? == true
      assert result.digest_valid? == true
      assert result.signature_valid? == true
      assert result.covers_whole_document? == true
      assert result.hash_algorithm == unquote(expected_hash)
      assert result.reason == "PaperForge OTP #{unquote(alg)} approval"
      assert result.trust_status == :not_checked

      assert {:ok, [trusted_result]} =
               PaperForge.verify_signatures(signed, trust_store: [cert_pem])

      assert trusted_result.valid? == true
      assert trusted_result.trust_status == :trusted

      assert {:ok, [otp_verified]} = OTP.verify(signed, trust_store: [cert_pem])
      assert otp_verified.valid? == true
      assert otp_verified.trust_status == :trusted
    end
  end

  test "supports inline key_pem and cert_pem and produces deterministic output" do
    pdf = sample_pdf()
    key_pem = File.read!(@key_path)
    cert_pem = File.read!(@cert_path)

    opts = [
      provider: OTP,
      certificate: {:pkcs8, key_pem: key_pem, cert_pem: cert_pem},
      reason: "Deterministic check"
    ]

    assert {:ok, signed_a} = Signature.sign(pdf, opts)
    assert {:ok, signed_b} = Signature.sign(pdf, opts)
    assert signed_a == signed_b

    assert {:ok, [result]} = PaperForge.verify_signatures(signed_a)
    assert result.valid? == true
  end

  test "detects single-byte tampering in the signed PDF" do
    pdf = sample_pdf()

    assert {:ok, signed} =
             Signature.sign(pdf,
               provider: OTP,
               certificate: {:pkcs8, key_path: @key_path, cert_path: @cert_path},
               alg: :RS256,
               reason: "Tamper target"
             )

    tampered = String.replace(signed, "Tamper target", "Tamper Xarget", global: false)
    assert byte_size(tampered) == byte_size(signed)

    assert {:ok, [result]} = PaperForge.verify_signatures(tampered)
    assert result.valid? == false
    assert result.digest_valid? == false
  end

  test "rejects invalid options and missing or invalid certificates" do
    pdf = sample_pdf()

    assert {:error, {:invalid_page, 0}} =
             Signature.sign(pdf, provider: OTP, page: 0)

    assert {:error, {:invalid_rect, [100, 100, 50, 50]}} =
             Signature.sign(pdf, provider: OTP, visible: true, rect: [100, 100, 50, 50])

    assert {:error, {:invalid_tsa_url, "ftp://bad"}} =
             Signature.sign(pdf, provider: OTP, tsa_url: "ftp://bad")

    assert {:error, :missing_certificate} =
             Signature.sign(pdf, provider: OTP)

    assert {:error, {:bundle_not_found, "missing.p12"}} =
             Signature.sign(pdf,
               provider: OTP,
               certificate: {:pkcs12, "missing.p12", password: "not-used"}
             )

    assert {:error, {:invalid_certificate_source, {:unknown_source, []}}} =
             Signature.sign(pdf, provider: OTP, certificate: {:unknown_source, []})
  end

  test "signs AES-256 encrypted PDFs both with and without explicit password" do
    encrypted_pdf =
      PaperForge.new(compress: false)
      |> PaperForge.add_page(fn page ->
        PaperForge.Page.text(page, "Confidential content", x: 72, y: 720, size: 12)
      end)
      |> PaperForge.to_binary(security: [user_password: "secret", owner_password: "owner-secret"])

    assert encrypted_pdf =~ "/CFM /AESV3"

    # 1. Signing WITH explicit password (preserves encrypted metadata & reason)
    assert {:ok, signed_with_pw} =
             Signature.sign(encrypted_pdf,
               provider: OTP,
               password: "secret",
               certificate: {:pkcs8, key_path: @key_path, cert_path: @cert_path},
               alg: :RS256,
               reason: "Encrypted approval"
             )

    assert String.starts_with?(signed_with_pw, encrypted_pdf)

    assert {:error, :password_required} =
             PaperForge.Interoperability.parse_pdf(signed_with_pw)

    assert {:ok, parsed_with_pw} =
             PaperForge.Interoperability.parse_pdf(signed_with_pw, password: "secret")

    assert parsed_with_pw.source_info.encryption.authentication == :user

    assert {:ok, [res_with_pw]} =
             PaperForge.verify_signatures(signed_with_pw, password: "secret")

    assert res_with_pw.valid? == true
    assert res_with_pw.digest_valid? == true
    assert res_with_pw.signature_valid? == true
    assert res_with_pw.covers_whole_document? == true
    assert res_with_pw.reason == "Encrypted approval"

    # 2. Signing WITHOUT explicit password (e.g. Declarative.write flow)
    assert {:ok, signed_no_pw} =
             Signature.sign(encrypted_pdf,
               provider: OTP,
               certificate: {:pkcs8, key_path: @key_path, cert_path: @cert_path},
               alg: :PS256
             )

    assert String.starts_with?(signed_no_pw, encrypted_pdf)

    assert {:error, :password_required} =
             PaperForge.Interoperability.parse_pdf(signed_no_pw)

    assert {:ok, parsed_no_pw} =
             PaperForge.Interoperability.parse_pdf(signed_no_pw, password: "secret")

    assert parsed_no_pw.source_info.encryption.authentication == :user

    assert {:ok, [res_no_pw]} =
             PaperForge.verify_signatures(signed_no_pw, password: "secret")

    assert res_no_pw.valid? == true
    assert res_no_pw.digest_valid? == true
    assert res_no_pw.signature_valid? == true
    assert res_no_pw.covers_whole_document? == true
  end

  test "builds and parses PKCS#12 in pure OTP and signs via {:pkcs12, path, opts}" do
    [{:PrivateKeyInfo, key_der, :not_encrypted}] = :public_key.pem_decode(File.read!(@key_path))
    [{:Certificate, cert_der, :not_encrypted}] = :public_key.pem_decode(File.read!(@cert_path))

    assert {:ok, p12_der} = PKCS12.build(key_der, [cert_der], "secret")
    assert {:ok, parsed} = PKCS12.parse(p12_der, "secret")
    assert parsed.key_type == :rsa
    assert parsed.cert_ders == [cert_der]

    assert {:error, :pkcs12_decryption_failed} = PKCS12.parse(p12_der, "wrong-password")

    p12_path =
      Path.join(
        System.tmp_dir!(),
        "paper_forge_pure_otp_#{System.unique_integer([:positive])}.p12"
      )

    try do
      File.write!(p12_path, p12_der)

      pdf = sample_pdf()
      cert_pem = File.read!(@cert_path)

      assert {:ok, signed} =
               Signature.sign(pdf,
                 provider: OTP,
                 certificate: {:pkcs12, p12_path, password: "secret"},
                 alg: :RS256,
                 reason: "Pure OTP PKCS12 test"
               )

      assert {:ok, [result]} =
               PaperForge.verify_signatures(signed, trust_store: [cert_pem])

      assert result.valid? == true
      assert result.digest_valid? == true
      assert result.signature_valid? == true
      assert result.covers_whole_document? == true
      assert result.trust_status == :trusted
    after
      File.rm(p12_path)
    end
  end

  test "signs with visible: true and embeds Form XObject appearance stream" do
    pdf = sample_pdf()

    assert {:ok, signed} =
             Signature.sign(pdf,
               provider: OTP,
               certificate: {:pkcs8, key_path: @key_path, cert_path: @cert_path},
               visible: true,
               rect: [50, 50, 260, 120],
               reason: "Visible approval",
               location: "Monterrey"
             )

    assert signed =~ "/Rect [50 50 260 120]"
    assert signed =~ "/AP"
    assert signed =~ "/Subtype /Form"
    assert signed =~ "Digitally signed by"

    assert {:ok, [result]} = PaperForge.verify_signatures(signed)
    assert result.valid? == true
    assert result.digest_valid? == true
    assert result.signature_valid? == true
    assert result.covers_whole_document? == true
  end

  test "supports multiple: true incremental signatures that both verify valid" do
    pdf = sample_pdf()
    cert_pem = File.read!(@cert_path)

    assert {:ok, signed_1} =
             Signature.sign(pdf,
               provider: OTP,
               certificate: {:pkcs8, key_path: @key_path, cert_path: @cert_path},
               reason: "First approval",
               multiple: true
             )

    assert {:ok, signed_2} =
             Signature.sign(signed_1,
               provider: OTP,
               certificate: {:pkcs8, key_path: @key_path, cert_path: @cert_path},
               reason: "Second approval",
               multiple: true
             )

    assert signed_2 =~ "(Signature1)"
    assert signed_2 =~ "(Signature2)"

    assert {:ok, [sig1, sig2]} =
             PaperForge.verify_signatures(signed_2, trust_store: [cert_pem])

    assert sig1.valid? == true
    assert sig1.digest_valid? == true
    assert sig1.signature_valid? == true
    assert sig1.reason == "First approval"
    assert sig1.trust_status == :trusted

    assert sig2.valid? == true
    assert sig2.digest_valid? == true
    assert sig2.signature_valid? == true
    assert sig2.covers_whole_document? == true
    assert sig2.reason == "Second approval"
    assert sig2.trust_status == :trusted
  end

  test "supports auto_ltv: true and preserves signature validity" do
    pdf = sample_pdf()
    cert_pem = File.read!(@cert_path)

    assert {:ok, signed} =
             Signature.sign(pdf,
               provider: OTP,
               certificate: {:pkcs8, key_path: @key_path, cert_path: @cert_path},
               auto_ltv: true
             )

    assert {:ok, dss} = LTV.inspect_dss(signed)
    assert dss.present? == true
    assert dss.certs >= 1

    assert {:ok, [result]} =
             PaperForge.verify_signatures(signed, trust_store: [cert_pem])

    assert result.valid? == true
    assert result.digest_valid? == true
    assert result.signature_valid? == true
    assert result.trust_status == :trusted
  end

  test "supports tsa_fun for RFC 3161 timestamping" do
    pdf = sample_pdf()

    # Minimal DER TimeStampResp: SEQUENCE { PKIStatusInfo(0), ContentInfo(SignedData) }
    status_info = <<0x30, 0x03, 0x02, 0x01, 0x00>>
    oid_signed_data = <<0x06, 0x09, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x07, 0x02>>
    fake_token = <<0x30, 0x0D>> <> oid_signed_data <> <<0xA0, 0x00>>

    ts_resp =
      <<0x30, byte_size(status_info) + byte_size(fake_token)>> <> status_info <> fake_token

    assert {:ok, signed} =
             Signature.sign(pdf,
               provider: OTP,
               certificate: {:pkcs8, key_path: @key_path, cert_path: @cert_path},
               tsa_fun: fn req_der ->
                 assert is_binary(req_der)
                 assert byte_size(req_der) > 10
                 {:ok, ts_resp}
               end
             )

    assert {:ok, [result]} = PaperForge.verify_signatures(signed)
    assert result.valid? == true
    assert result.digest_valid? == true
    assert result.signature_valid? == true
  end

  test "uses cryptographically random IVs by default for encrypted PDFs unless deterministic_iv: true" do
    encrypted_pdf =
      PaperForge.new(compress: false)
      |> PaperForge.add_page(fn page -> page end)
      |> PaperForge.to_binary(security: [user_password: "secret", owner_password: "owner-secret"])

    opts = [
      provider: OTP,
      password: "secret",
      certificate: {:pkcs8, key_path: @key_path, cert_path: @cert_path},
      reason: "IV check"
    ]

    assert {:ok, signed_rand_1} = Signature.sign(encrypted_pdf, opts)
    assert {:ok, signed_rand_2} = Signature.sign(encrypted_pdf, opts)
    assert signed_rand_1 != signed_rand_2

    det_opts = Keyword.put(opts, :deterministic_iv, true)
    assert {:ok, signed_det_1} = Signature.sign(encrypted_pdf, det_opts)
    assert {:ok, signed_det_2} = Signature.sign(encrypted_pdf, det_opts)
    assert signed_det_1 == signed_det_2
  end

  test "falls back to OTP automatically when SignCore.PDF is not loaded" do
    unless Code.ensure_loaded?(SignCore.PDF) do
      pdf = sample_pdf()

      assert {:ok, signed} =
               Signature.sign(pdf,
                 certificate: {:pkcs8, key_path: @key_path, cert_path: @cert_path}
               )

      assert {:ok, [result]} = PaperForge.verify_signatures(signed)
      assert result.valid? == true
      assert result.covers_whole_document? == true
    end
  end

  describe "pure-OTP ECDSA PAdES signing and verification" do
    for {curve, alg, expected_hash} <- [
          {:secp256r1, :ES256, :sha256},
          {:secp384r1, :ES384, :sha384},
          {:secp521r1, :ES512, :sha512}
        ] do
      test "signs and verifies #{alg} (#{curve}) with pure-OTP PKCS#8 and SEC 1 keys" do
        pdf = sample_pdf()

        {pkcs8_pem, sec1_pem, cert_pem} =
          generate_self_signed_ec(unquote(curve), "PaperForge #{unquote(alg)}")

        assert {:ok, signed} =
                 Signature.sign(pdf,
                   provider: OTP,
                   certificate: {:pkcs8, key_pem: pkcs8_pem, cert_pem: cert_pem},
                   alg: unquote(alg),
                   reason: "Pure OTP #{unquote(alg)} approval",
                   location: "Monterrey, Mexico"
                 )

        assert String.starts_with?(signed, pdf)
        assert signed =~ "/SubFilter /ETSI.CAdES.detached"

        assert {:ok, [result]} = PaperForge.verify_signatures(signed, trust_store: [cert_pem])
        assert result.valid? == true
        assert result.digest_valid? == true
        assert result.signature_valid? == true
        assert result.covers_whole_document? == true
        assert result.hash_algorithm == unquote(expected_hash)
        assert result.signer_subject == "CN=PaperForge #{unquote(alg)}"
        assert result.reason == "Pure OTP #{unquote(alg)} approval"
        assert result.trust_status == :trusted

        assert {:ok, [otp_verified]} = OTP.verify(signed, trust_store: [cert_pem])
        assert otp_verified.valid? == true
        assert otp_verified.trust_status == :trusted

        # SEC 1 PEM encoding and curve-matched default algorithm (no :alg option)
        assert {:ok, signed_sec1} =
                 Signature.sign(pdf,
                   provider: OTP,
                   certificate: {:pkcs8, key_pem: sec1_pem, cert_pem: cert_pem}
                 )

        assert {:ok, [sec1_res]} =
                 PaperForge.verify_signatures(signed_sec1, trust_store: [cert_pem])

        assert sec1_res.valid? == true
        assert sec1_res.hash_algorithm == unquote(expected_hash)
        assert sec1_res.trust_status == :trusted
      end
    end

    test "detects tampering on an ES256 signed PDF" do
      pdf = sample_pdf()

      {key_pem, _sec1_pem, cert_pem} =
        generate_self_signed_ec(:secp256r1, "PaperForge EC Tamper")

      assert {:ok, signed} =
               Signature.sign(pdf,
                 provider: OTP,
                 certificate: {:pkcs8, key_pem: key_pem, cert_pem: cert_pem},
                 alg: :ES256,
                 reason: "ECDSA tamper target"
               )

      assert {:ok, [valid_res]} = PaperForge.verify_signatures(signed, trust_store: [cert_pem])
      assert valid_res.valid? == true

      tampered =
        String.replace(signed, "ECDSA tamper target", "ECDSA Xamper target", global: false)

      assert byte_size(tampered) == byte_size(signed)

      assert {:ok, [tampered_res]} =
               PaperForge.verify_signatures(tampered, trust_store: [cert_pem])

      assert tampered_res.valid? == false
      assert tampered_res.digest_valid? == false
    end

    test "verifies ECDSA CA-to-leaf X.509 trust chain and rejects untrusted CA" do
      pdf = sample_pdf()
      {ca_pem, leaf_key_pem, leaf_pem} = generate_ec_ca_and_leaf(:secp256r1)

      {_other_key, _other_sec1, untrusted_ca_pem} =
        generate_self_signed_ec(:secp256r1, "Untrusted EC CA")

      assert {:ok, signed} =
               Signature.sign(pdf,
                 provider: OTP,
                 certificate: {:pkcs8, key_pem: leaf_key_pem, cert_pem: leaf_pem <> ca_pem},
                 alg: :ES256,
                 reason: "CA-chained ECDSA approval"
               )

      assert {:ok, [trusted]} = PaperForge.verify_signatures(signed, trust_store: [ca_pem])
      assert trusted.valid? == true
      assert trusted.digest_valid? == true
      assert trusted.signature_valid? == true
      assert trusted.signer_subject == "CN=PaperForge EC Leaf"
      assert trusted.trust_status == :trusted

      assert {:ok, [untrusted]} =
               PaperForge.verify_signatures(signed, trust_store: [untrusted_ca_pem])

      assert untrusted.valid? == true
      assert untrusted.trust_status == :untrusted
    end

    test "rejects incompatible RSA/EC algorithm combinations" do
      pdf = sample_pdf()

      {ec_key_pem, _sec1_pem, ec_cert_pem} =
        generate_self_signed_ec(:secp256r1, "PaperForge EC Key")

      assert {:error, {:incompatible_algorithm, :RS256, :ec}} =
               Signature.sign(pdf,
                 provider: OTP,
                 certificate: {:pkcs8, key_pem: ec_key_pem, cert_pem: ec_cert_pem},
                 alg: :RS256
               )

      assert {:error, {:incompatible_algorithm, :ES256, :rsa}} =
               Signature.sign(pdf,
                 provider: OTP,
                 certificate: {:pkcs8, key_path: @key_path, cert_path: @cert_path},
                 alg: :ES256
               )
    end
  end

  defp ec_sig_oid(:secp256r1), do: {1, 2, 840, 10_045, 4, 3, 2}
  defp ec_sig_oid(:secp384r1), do: {1, 2, 840, 10_045, 4, 3, 3}
  defp ec_sig_oid(:secp521r1), do: {1, 2, 840, 10_045, 4, 3, 4}

  defp generate_self_signed_ec(curve, cn) do
    key = :public_key.generate_key({:namedCurve, curve})
    {:ECPrivateKey, _ver, _priv, named_curve, pub_point, _attrs} = key

    subject = rdn_cn(cn)
    sig_alg = {:SignatureAlgorithm, ec_sig_oid(curve), :asn1_NOVALUE}

    spki =
      {:OTPSubjectPublicKeyInfo, {:PublicKeyAlgorithm, {1, 2, 840, 10_045, 2, 1}, named_curve},
       {:ECPoint, pub_point}}

    validity = {:Validity, {:utcTime, ~c"250101000000Z"}, {:utcTime, ~c"350101000000Z"}}

    tbs =
      {:OTPTBSCertificate, :v3, 2001, sig_alg, subject, validity, subject, spki, :asn1_NOVALUE,
       :asn1_NOVALUE, :asn1_NOVALUE}

    cert_der = :public_key.pkix_sign(tbs, key)
    pkcs8_pem = :public_key.pem_encode([:public_key.pem_entry_encode(:PrivateKeyInfo, key)])
    sec1_pem = :public_key.pem_encode([:public_key.pem_entry_encode(:ECPrivateKey, key)])
    cert_pem = :public_key.pem_encode([{:Certificate, cert_der, :not_encrypted}])
    {pkcs8_pem, sec1_pem, cert_pem}
  end

  defp generate_ec_ca_and_leaf(curve) do
    sig_alg = {:SignatureAlgorithm, {1, 2, 840, 10_045, 4, 3, 2}, :asn1_NOVALUE}
    validity = {:Validity, {:utcTime, ~c"250101000000Z"}, {:utcTime, ~c"350101000000Z"}}

    ca_key = :public_key.generate_key({:namedCurve, curve})
    {:ECPrivateKey, _, _, ca_curve, ca_pub, _} = ca_key
    ca_subject = rdn_cn("PaperForge EC Root CA")

    ca_spki =
      {:OTPSubjectPublicKeyInfo, {:PublicKeyAlgorithm, {1, 2, 840, 10_045, 2, 1}, ca_curve},
       {:ECPoint, ca_pub}}

    ca_bc = {:Extension, {2, 5, 29, 19}, true, {:BasicConstraints, true, :asn1_NOVALUE}}

    ca_tbs =
      {:OTPTBSCertificate, :v3, 1, sig_alg, ca_subject, validity, ca_subject, ca_spki,
       :asn1_NOVALUE, :asn1_NOVALUE, [ca_bc]}

    ca_der = :public_key.pkix_sign(ca_tbs, ca_key)
    ca_pem = :public_key.pem_encode([{:Certificate, ca_der, :not_encrypted}])

    leaf_key = :public_key.generate_key({:namedCurve, curve})
    {:ECPrivateKey, _, _, leaf_curve, leaf_pub, _} = leaf_key
    leaf_subject = rdn_cn("PaperForge EC Leaf")

    leaf_spki =
      {:OTPSubjectPublicKeyInfo, {:PublicKeyAlgorithm, {1, 2, 840, 10_045, 2, 1}, leaf_curve},
       {:ECPoint, leaf_pub}}

    leaf_tbs =
      {:OTPTBSCertificate, :v3, 2, sig_alg, ca_subject, validity, leaf_subject, leaf_spki,
       :asn1_NOVALUE, :asn1_NOVALUE, :asn1_NOVALUE}

    leaf_der = :public_key.pkix_sign(leaf_tbs, ca_key)
    leaf_pem = :public_key.pem_encode([{:Certificate, leaf_der, :not_encrypted}])

    leaf_key_pem =
      :public_key.pem_encode([:public_key.pem_entry_encode(:PrivateKeyInfo, leaf_key)])

    {ca_pem, leaf_key_pem, leaf_pem}
  end

  defp rdn_cn(cn) do
    {:rdnSequence, [[{:AttributeTypeAndValue, {2, 5, 4, 3}, {:utf8String, cn}}]]}
  end
end
