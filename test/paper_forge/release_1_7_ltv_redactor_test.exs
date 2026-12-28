defmodule PaperForge.Release17LtvRedactorTest do
  use ExUnit.Case, async: true

  alias PaperForge.PDF.Inspection

  alias PaperForge.Document
  alias PaperForge.Interoperability
  alias PaperForge.Page
  alias PaperForge.PDF.Redactor
  alias PaperForge.Security.LTV
  alias PaperForge.Signature

  @key_path "test/fixtures/signing_key.pem"
  @cert_path "test/fixtures/signing_cert.pem"

  @sha256_oid <<0x06, 0x09, 0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x01>>
  @sha384_oid <<0x06, 0x09, 0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x02>>
  @sha512_oid <<0x06, 0x09, 0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x03>>

  describe "PaperForge.Security.LTV.build_timestamp_request/2" do
    test "emits valid ASN.1 DER TimeStampReq with SHA-256 OID and exact digest" do
      payload = "PaperForge PAdES-LTV timestamp payload"
      expected_digest = :crypto.hash(:sha256, payload)

      der = LTV.build_timestamp_request(payload, nonce: 0x80_1234, cert_req: true)

      # Top-level ASN.1 SEQUENCE tag and exact length
      <<0x30, len, body::binary>> = der
      assert len == byte_size(body)

      # version = INTEGER 1
      assert binary_part(body, 0, 3) == <<0x02, 0x01, 0x01>>
      # SHA-256 OID and exact 32-byte digest OCTET STRING
      assert :binary.match(der, @sha256_oid) != :nomatch
      assert :binary.match(der, <<0x04, 32, expected_digest::binary>>) != :nomatch
      # Positive DER integer with leading 0x00 for MSB >= 0x80
      assert :binary.match(der, <<0x02, 0x04, 0x00, 0x80, 0x12, 0x34>>) != :nomatch
      # certReq = TRUE
      assert :binary.match(der, <<0x01, 0x01, 0xFF>>) != :nomatch

      # Deterministic output
      assert der == LTV.build_timestamp_request(payload, nonce: 0x80_1234, cert_req: true)
    end

    test "supports sha384, sha512, prehashed digests, and cert_req: false" do
      digest384 = :crypto.hash(:sha384, "data-384")

      der384 =
        LTV.build_timestamp_request(digest384,
          hash_alg: :sha384,
          prehashed: true,
          cert_req: false
        )

      assert binary_part(der384, 0, 1) == <<0x30>>
      assert :binary.match(der384, @sha384_oid) != :nomatch
      assert :binary.match(der384, <<0x04, 48, digest384::binary>>) != :nomatch
      assert :binary.match(der384, <<0x01, 0x01, 0xFF>>) == :nomatch

      digest512 = :crypto.hash(:sha512, "data-512")
      der512 = LTV.build_timestamp_request("data-512", hash_alg: :sha512, nonce: 0)

      assert binary_part(der512, 0, 1) == <<0x30>>
      assert :binary.match(der512, @sha512_oid) != :nomatch
      assert :binary.match(der512, <<0x04, 64, digest512::binary>>) != :nomatch
      assert :binary.match(der512, <<0x02, 0x01, 0x00>>) != :nomatch
    end

    test "rejects unsupported hash_alg, invalid prehashed size, and unknown options" do
      assert_raise ArgumentError, ~r/unsupported hash_alg/, fn ->
        LTV.build_timestamp_request("abc", hash_alg: :md5)
      end

      assert_raise ArgumentError, ~r/expected 32-byte prehashed/, fn ->
        LTV.build_timestamp_request("short", hash_alg: :sha256, prehashed: true)
      end

      assert_raise ArgumentError, ~r/unknown timestamp request option/, fn ->
        LTV.build_timestamp_request("abc", unknown: true)
      end
    end
  end

  describe "PaperForge.Security.LTV.add_dss/3 and inspect_dss/1" do
    test "appends /DSS incrementally to a PAdES-signed PDF preserving exact signed bytes" do
      base_pdf =
        PaperForge.new()
        |> PaperForge.metadata(title: "LTV Contract", author: "PaperForge")
        |> PaperForge.add_page(fn page ->
          Page.text(page, "Long-Term Validation Agreement",
            x: 48,
            y: 740,
            font: :helvetica,
            size: 12
          )
        end)
        |> PaperForge.to_binary()

      assert {:ok, %{present?: false, certs: 0, ocsps: 0, crls: 0, vri_keys: []}} =
               LTV.inspect_dss(base_pdf)

      assert {:ok, signed_pdf} =
               Signature.sign(base_pdf,
                 certificate: {:pkcs8, key_path: @key_path, cert_path: @cert_path},
                 alg: :PS256,
                 reason: "PAdES-LTV test signature"
               )

      cert_der = extract_first_pem_der(@cert_path)
      ca_der = <<0x30, 0x82, 0x00, 0x04, 0x01, 0x02, 0x03, 0x04>>
      ocsp_der = <<0x30, 0x03, 0x0A, 0x01, 0x00>>
      crl_der = <<0x30, 0x06, 0x02, 0x01, 0x01, 0x05, 0x00>>
      sig_vri_key = Base.encode16(:crypto.hash(:sha, signed_pdf), case: :upper)

      validation_data = %{
        certs: [cert_der, ca_der],
        ocsps: [ocsp_der],
        crls: [crl_der],
        vri: %{
          sig_vri_key => %{
            certs: [cert_der],
            ocsps: [ocsp_der],
            crls: [crl_der],
            tu: "D:20261212203000Z"
          }
        }
      }

      assert {:ok, ltv_pdf} = LTV.add_dss(signed_pdf, validation_data)
      assert ltv_pdf == LTV.add_dss!(signed_pdf, validation_data)

      # Exact signed PDF byte prefix preserved for PAdES signature integrity
      assert String.starts_with?(ltv_pdf, signed_pdf)

      assert {:ok, summary} = LTV.inspect_dss(ltv_pdf)
      assert summary.present? == true
      assert summary.certs == 2
      assert summary.ocsps == 1
      assert summary.crls == 1
      assert summary.vri_keys == [sig_vri_key]

      # Reopens cleanly and inspects identically from parsed Document
      assert {:ok, %Document{} = reopened} = Interoperability.parse_pdf(ltv_pdf)
      assert {:ok, ^summary} = LTV.inspect_dss(reopened)
    end

    test "validates inputs and returns errors cleanly" do
      assert {:error, :invalid_pdf_header} = LTV.add_dss("not a pdf", %{certs: [<<1, 2, 3>>]})
      assert {:error, :invalid_pdf_header} = LTV.inspect_dss("not a pdf")

      base_pdf =
        PaperForge.new()
        |> PaperForge.add_page(fn page -> Page.text(page, "Test", x: 48, y: 740) end)
        |> PaperForge.to_binary()

      assert {:error, {:unknown_option, :bogus}} = LTV.add_dss(base_pdf, %{bogus: []})
      assert {:error, {:unknown_option, :bad_opt}} = LTV.add_dss(base_pdf, %{}, bad_opt: true)
    end
  end

  describe "PaperForge.PDF.Redactor" do
    test "physically removes emails, credit cards, SSN, CURP, RFC, phones, and custom literals from stream and raw binary" do
      email = "alice@example.com"
      card = "4532-1234-5678-9012"
      ssn = "123-45-6789"
      curp = "GAMA850101HNLRSN01"
      rfc = "GAMA850101ABC"
      phone = "+52 81 1234 5678"
      secret = "TOP-SECRET-TOKEN-999"

      pdf =
        PaperForge.new(compress: false)
        |> PaperForge.metadata(
          title: "Confidential Dossier",
          author: "Alice Secret",
          subject: "PII Audit",
          keywords: ["classified", "pii"]
        )
        |> PaperForge.add_page(fn page ->
          page
          |> Page.text("Public invoice summary", x: 48, y: 760, font: :helvetica, size: 12)
          |> Page.text("Email: #{email}", x: 48, y: 740, font: :helvetica, size: 12)
          |> Page.text("Card: #{card}", x: 48, y: 720, font: :helvetica, size: 12)
          |> Page.text("SSN: #{ssn}", x: 48, y: 700, font: :helvetica, size: 12)
          |> Page.text("CURP: #{curp} RFC: #{rfc}", x: 48, y: 680, font: :helvetica, size: 12)
          |> Page.text("Phone: #{phone}", x: 48, y: 660, font: :helvetica, size: 12)
          |> Page.text("Code: #{secret}", x: 48, y: 640, font: :helvetica, size: 12)
        end)
        |> PaperForge.to_binary()

      assert {:ok, %Document{} = redacted_doc} =
               Redactor.redact(pdf,
                 patterns: [:emails, :credit_cards, :ssn, :curp, :rfc, :phones, secret],
                 replacement: "[REDACTED]",
                 scrub_metadata: true,
                 compress: false
               )

      redacted_pdf = PaperForge.to_binary(redacted_doc)
      assert {:ok, reopened} = Interoperability.parse_pdf(redacted_pdf)
      extracted = Inspection.extract_text(reopened, format: :text)

      assert extracted =~ "Public invoice summary"
      assert extracted =~ "[REDACTED]"

      for sensitive <- [
            email,
            card,
            ssn,
            curp,
            rfc,
            phone,
            secret,
            "Alice Secret",
            "Confidential Dossier"
          ] do
        refute extracted =~ sensitive,
               "expected #{inspect(sensitive)} to be removed from extracted text"

        refute redacted_pdf =~ sensitive,
               "expected #{inspect(sensitive)} to be physically removed from raw PDF binary"
      end

      meta = Inspection.metadata(reopened)
      assert meta["Author"] == nil
      assert meta["Title"] == nil
      assert meta["Subject"] == nil
      assert meta["Keywords"] == nil
    end

    test "supports page selection, empty replacement, regex patterns, and TJ split strings" do
      pdf =
        PaperForge.new(compress: false)
        |> PaperForge.add_page(fn page ->
          Page.text(page, "Page 1 email: bob@corp.io", x: 48, y: 740, font: :helvetica, size: 12)
        end)
        |> PaperForge.add_page(fn page ->
          Page.text(page, "Page 2 email: carol@corp.io",
            x: 48,
            y: 740,
            font: :helvetica,
            size: 12
          )
        end)
        |> PaperForge.to_binary()

      redacted_doc =
        Redactor.redact!(pdf,
          patterns: [:emails],
          replacement: "",
          pages: [1],
          compress: false
        )

      redacted_pdf = PaperForge.to_binary(redacted_doc)
      refute redacted_pdf =~ "bob@corp.io"
      assert redacted_pdf =~ "carol@corp.io"

      # Test TJ split kerning array and hex string redaction directly on a Document
      {:ok, doc} = Interoperability.parse_pdf(pdf)
      [page1_ref | _] = doc.objects[doc.pages_reference.object_id].value["Kids"]
      content_ref = doc.objects[page1_ref.object_id].value["Contents"]

      tj_stream =
        "BT /F1 12 Tf 48 740 Td [(ali) -15 (ce@ex) 10 (ample.com)] TJ " <>
          "<626F6240636F72702E696F> Tj ET"

      doc_with_tj =
        Document.update_object(doc, content_ref, fn stream ->
          %{
            stream
            | data: tj_stream,
              dictionary: Map.drop(stream.dictionary, ["Filter"]),
              filters: []
          }
        end)

      {:ok, redacted_tj} =
        Redactor.redact(doc_with_tj, patterns: [:emails], replacement: "[MASK]", compress: false)

      tj_pdf = PaperForge.to_binary(redacted_tj)
      refute tj_pdf =~ "alice"
      refute tj_pdf =~ "example.com"
      refute tj_pdf =~ "626F6240636F72702E696F"
      assert tj_pdf =~ "[MASK]"
    end

    @tag :tmp_dir
    test "accepts file path input and rejects unknown presets or options", %{tmp_dir: tmp_dir} do
      path = Path.join(tmp_dir, "pii.pdf")

      pdf =
        PaperForge.new(compress: true)
        |> PaperForge.add_page(fn page ->
          Page.text(page, "Contact: dev@paperforge.dev",
            x: 48,
            y: 740,
            font: :helvetica,
            size: 12
          )
        end)
        |> PaperForge.to_binary()

      File.write!(path, pdf)

      assert {:ok, redacted_doc} = Redactor.redact(path, patterns: [:emails])
      extracted = Inspection.extract_text(redacted_doc, format: :text)
      refute extracted =~ "dev@paperforge.dev"
      assert extracted =~ "[REDACTED]"

      assert {:error, {:invalid_pattern, :not_a_preset}} =
               Redactor.redact(pdf, patterns: [:not_a_preset])

      assert {:error, {:unknown_option, :invalid_key}} =
               Redactor.redact(pdf, invalid_key: true)
    end
  end

  defp extract_first_pem_der(path) do
    path
    |> File.read!()
    |> :public_key.pem_decode()
    |> hd()
    |> elem(1)
  end
end
