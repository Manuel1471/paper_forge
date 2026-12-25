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
end
