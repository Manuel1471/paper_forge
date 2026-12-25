defmodule PaperForge.Release18OTPSignerTest do
  use ExUnit.Case, async: true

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

  test "advertises invisible and incremental capabilities" do
    assert OTP.capabilities() == [:invisible, :incremental]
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

  test "rejects unsupported capabilities and missing or invalid certificates" do
    pdf = sample_pdf()

    assert {:error, {:unsupported_capability, :visible}} =
             Signature.sign(pdf, provider: OTP, visible: true)

    assert {:error, {:unsupported_capability, :multiple}} =
             Signature.sign(pdf, provider: OTP, multiple: true)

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

  test "signs and verifies via {:pkcs12, path, opts} when openssl is available" do
    if openssl = System.find_executable("openssl") do
      p12_path =
        Path.join(
          System.tmp_dir!(),
          "paper_forge_otp_test_#{System.unique_integer([:positive])}.p12"
        )

      try do
        {_out, 0} =
          System.cmd(
            openssl,
            [
              "pkcs12",
              "-export",
              "-inkey",
              @key_path,
              "-in",
              @cert_path,
              "-out",
              p12_path,
              "-passout",
              "pass:testpass"
            ],
            stderr_to_stdout: true
          )

        pdf = sample_pdf()
        cert_pem = File.read!(@cert_path)

        assert {:ok, signed} =
                 Signature.sign(pdf,
                   provider: OTP,
                   certificate: {:pkcs12, p12_path, password: "testpass"},
                   alg: :RS256,
                   reason: "PKCS12 OTP test"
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
