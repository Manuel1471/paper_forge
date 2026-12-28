defmodule PaperForge.Release18PreflightTrustTest do
  use ExUnit.Case, async: true

  alias PaperForge.{Document, Object, Page, Reference, Signature, Stream}
  alias PaperForge.PDF.Analyzer

  @key_path "test/fixtures/signing_key.pem"
  @cert_path "test/fixtures/signing_cert.pem"

  defp put_obj(doc, id, value) do
    objects = Map.put(doc.objects, id, Object.new(id, value))
    next_id = max(doc.next_object_id, id + 1)
    %{doc | objects: objects, next_object_id: next_id}
  end

  defp attach_pages(doc, page_refs) do
    Document.update_object(doc, doc.pages_reference, fn pages_dict ->
      pages_dict
      |> Map.put("Kids", page_refs)
      |> Map.put("Count", length(page_refs))
    end)
  end

  defp build_image_doc(width, height, content_stream, extra_xobjs \\ %{}) do
    doc = Document.new()
    img_ref = Reference.new(30)
    content_ref = Reference.new(31)
    page_ref = Reference.new(32)

    img_stream =
      Stream.new(
        :binary.copy(<<0>>, 12),
        dictionary: %{
          "Type" => {:name, "XObject"},
          "Subtype" => {:name, "Image"},
          "Width" => width,
          "Height" => height,
          "ColorSpace" => {:name, "DeviceRGB"},
          "BitsPerComponent" => 8
        }
      )

    xobjects = Map.merge(%{"Im1" => img_ref}, extra_xobjs)

    doc
    |> put_obj(30, img_stream)
    |> put_obj(31, Stream.new(content_stream))
    |> put_obj(32, %{
      "Type" => {:name, "Page"},
      "Parent" => doc.pages_reference,
      "MediaBox" => [0, 0, 612, 792],
      "Resources" => %{"XObject" => xobjects},
      "Contents" => content_ref
    })
    |> attach_pages([page_ref])
  end

  defp sample_pdf(text) do
    PaperForge.new(compress: false)
    |> PaperForge.add_page(fn page ->
      Page.text(page, text, x: 48, y: 740, font: :helvetica, size: 12)
    end)
    |> PaperForge.to_binary()
  end

  defp extract_first_pem_der(path) do
    path
    |> File.read!()
    |> :public_key.pem_decode()
    |> Enum.find_value(fn
      {:Certificate, der, :not_encrypted} -> der
      _ -> nil
    end)
  end

  defp generate_unrelated_ca_der do
    priv_key = :public_key.generate_key({:rsa, 2048, 65_537})
    {:RSAPrivateKey, _, modulus, pub_exp, _, _, _, _, _, _, _} = priv_key
    pub_key = {:RSAPublicKey, modulus, pub_exp}

    spki =
      {:OTPSubjectPublicKeyInfo, {:PublicKeyAlgorithm, {1, 2, 840, 113_549, 1, 1, 1}, :NULL},
       pub_key}

    rdn =
      {:rdnSequence, [[{:AttributeTypeAndValue, {2, 5, 4, 3}, {:utf8String, "Unrelated CA"}}]]}

    validity = {:Validity, {:utcTime, ~c"240101000000Z"}, {:utcTime, ~c"340101000000Z"}}
    sig_alg = {:SignatureAlgorithm, {1, 2, 840, 113_549, 1, 1, 11}, :asn1_NOVALUE}

    tbs =
      {:OTPTBSCertificate, :v3, 999_999, sig_alg, rdn, validity, rdn, spki, :asn1_NOVALUE,
       :asn1_NOVALUE, :asn1_NOVALUE}

    :public_key.pkix_sign(tbs, priv_key)
  end

  describe "effective image DPI preflight in Analyzer.analyze/2" do
    test "computes ~200 DPI for a 200x200 image drawn at 72x72pt with no DPI hints" do
      doc = build_image_doc(200, 200, "q 72 0 0 72 100 500 cm /Im1 Do Q")

      assert {:ok, report} = Analyzer.analyze(doc)
      assert [img] = report.images
      assert img.effective_dpi == 200.0
      assert img.effective_dpi_x == 200.0
      assert img.effective_dpi_y == 200.0
      refute :low_resolution_images in report.structure.optimization_hints
      refute :oversized_images in report.structure.optimization_hints
    end

    test "computes ~36 DPI for a 100x100 image drawn at 200x200pt and emits low_resolution_images hint" do
      doc = build_image_doc(100, 100, "q 200 0 0 200 50 50 cm /Im1 Do Q")

      assert {:ok, report} = Analyzer.analyze(doc)
      assert [img] = report.images
      assert img.effective_dpi == 36.0
      assert img.effective_dpi_x == 36.0
      assert img.effective_dpi_y == 36.0
      assert :low_resolution_images in report.structure.optimization_hints
      refute :oversized_images in report.structure.optimization_hints
    end

    test "computes ~1000 DPI for a 1000x1000 image drawn at 72x72pt and emits oversized_images hint" do
      doc = build_image_doc(1000, 1000, "q 72 0 0 72 100 500 cm /Im1 Do Q")

      assert {:ok, report} = Analyzer.analyze(doc)
      assert [img] = report.images
      assert img.effective_dpi == 1000.0
      assert img.effective_dpi_x == 1000.0
      assert img.effective_dpi_y == 1000.0
      assert :oversized_images in report.structure.optimization_hints
      refute :low_resolution_images in report.structure.optimization_hints
    end

    test "tracks minimum effective DPI across multiple placements and handles nested cm / unplaced images" do
      doc =
        build_image_doc(
          300,
          300,
          "q 1 0 0 1 10 20 cm q 72 0 0 72 0 0 cm /Im1 Do Q 216 0 0 216 0 0 cm /Im1 Do Q",
          %{"ImUnused" => Reference.new(35)}
        )
        |> put_obj(
          35,
          Stream.new(<<1, 2, 3>>,
            dictionary: %{
              "Type" => {:name, "XObject"},
              "Subtype" => {:name, "Image"},
              "Width" => 50,
              "Height" => 50,
              "ColorSpace" => {:name, "DeviceGray"},
              "BitsPerComponent" => 8
            }
          )
        )

      assert {:ok, report} = Analyzer.analyze(doc)
      im1 = Enum.find(report.images, &(&1.name == "Im1"))
      unused = Enum.find(report.images, &(&1.name == "ImUnused"))

      assert im1.effective_dpi == 100.0
      assert unused.effective_dpi == nil
      assert unused.effective_dpi_x == nil
      assert unused.effective_dpi_y == nil
      assert :low_resolution_images in report.structure.optimization_hints
    end
  end

  describe "X.509 trust store chain validation in Signature.verify/2" do
    test "returns :not_checked when trust_store is omitted or empty" do
      base_pdf = sample_pdf("Trust Store Baseline")

      assert {:ok, signed_pdf} =
               Signature.sign(base_pdf,
                 certificate: {:pkcs8, key_path: @key_path, cert_path: @cert_path},
                 alg: :PS256,
                 reason: "Trust Check"
               )

      assert {:ok, [sig_default]} = Signature.verify(signed_pdf)
      assert sig_default.valid? == true
      assert sig_default.trust_status == :not_checked
      assert sig_default.trust_error == nil

      assert {:ok, [sig_empty]} = Signature.verify(signed_pdf, trust_store: [])
      assert sig_empty.valid? == true
      assert sig_empty.trust_status == :not_checked
      assert sig_empty.trust_error == nil
    end

    test "returns :trusted when matching cert (PEM or DER) is in trust_store or ca_certs" do
      base_pdf = sample_pdf("Trusted Document")
      cert_pem = File.read!(@cert_path)
      cert_der = extract_first_pem_der(@cert_path)

      assert {:ok, signed_pdf} =
               Signature.sign(base_pdf,
                 certificate: {:pkcs8, key_path: @key_path, cert_path: @cert_path},
                 alg: :PS256,
                 reason: "Trusted Sign"
               )

      assert {:ok, [sig_pem]} = Signature.verify(signed_pdf, trust_store: [cert_pem])
      assert sig_pem.valid? == true
      assert sig_pem.trust_status == :trusted
      assert sig_pem.trust_error == nil

      assert {:ok, [sig_der]} = Signature.verify(signed_pdf, ca_certs: [cert_der])
      assert sig_der.valid? == true
      assert sig_der.trust_status == :trusted
      assert sig_der.trust_error == nil
    end

    test "returns :untrusted when trust_store contains only an unrelated CA cert" do
      base_pdf = sample_pdf("Untrusted Document")
      unrelated_der = generate_unrelated_ca_der()

      assert {:ok, signed_pdf} =
               Signature.sign(base_pdf,
                 certificate: {:pkcs8, key_path: @key_path, cert_path: @cert_path},
                 alg: :PS256,
                 reason: "Untrusted Check"
               )

      assert {:ok, [sig]} = Signature.verify(signed_pdf, trust_store: [unrelated_der])
      assert sig.valid? == true
      assert sig.trust_status == :untrusted
      assert sig.trust_error != nil
    end

    test "rejects invalid trust_store option types" do
      base_pdf = sample_pdf("Invalid Option")

      assert {:error, {:invalid_option, {:trust_store, :bad}}} =
               Signature.verify(base_pdf, trust_store: :bad)
    end
  end
end
