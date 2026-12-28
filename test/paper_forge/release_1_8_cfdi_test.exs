defmodule PaperForge.Release18CFDITest do
  use ExUnit.Case, async: true

  alias PaperForge.PDF.Inspection

  alias PaperForge.Compliance.CFDI

  @uuid "550E8400-E29B-41D4-A716-446655440000"
  @sello_cfd "MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEA7V2x9K1pL4mN8qR0tY3uW6zB5cD8eF1gH2iJ3kL4mN5oP6qR7sT8uV9wX0yZ1aB2cD3eF4gH5iJ6kL7mN8oP9qR0sT1uV2wX3yZ4aB5cD6eF7gH8iJ9kL0mN1oP2qR3sT4uV5wX6yZ7aB8cD9eF0gH1iJ2kL3mN4oP5qR6sT7uV8wX9yZ0ABCD1234"
  @sello_sat "QWER9876TYUI5432OPAS1098DFGH7654JKLZ3210XCVB6543NMAS2109QWER8765TYUI4321OPAS0987DFGH6543JKLZ2109XCVB5432NMAS1098QWER7654TYUI3210OPAS9876DFGH5432JKLZ1098XCVB4321NMAS0987SAT98765"

  @sample_cfdi_xml """
  <?xml version="1.0" encoding="UTF-8"?>
  <cfdi:Comprobante
      xmlns:cfdi="http://www.sat.gob.mx/cfd/4"
      xmlns:tfd="http://www.sat.gob.mx/TimbreFiscalDigital"
      xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance"
      Version="4.0"
      Serie="A"
      Folio="1042"
      Fecha="2026-06-15T14:32:10"
      FormaPago="03"
      MetodoPago="PUE"
      TipoDeComprobante="I"
      Moneda="MXN"
      SubTotal="12500.00"
      Descuento="500.00"
      Total="13920.00"
      LugarExpedicion="06600"
      NoCertificado="00001000000504465028"
      Sello="#{@sello_cfd}">
    <cfdi:Emisor
        Rfc="EKU9003173C9"
        Nombre="ESCUELA KEMPER URGATE S.A. DE C.V."
        RegimenFiscal="601"/>
    <cfdi:Receptor
        Rfc="XAXX010101000"
        Nombre="COMERCIALIZADORA DEL CENTRO S.A. DE C.V."
        DomicilioFiscalReceptor="44100"
        RegimenFiscalReceptor="601"
        UsoCFDI="G03"/>
    <cfdi:Conceptos>
      <cfdi:Concepto
          ClaveProdServ="43232408"
          Cantidad="2"
          ClaveUnidad="E48"
          Unidad="Servicio"
          Descripcion="Licencia anual de plataforma de facturación electrónica"
          ValorUnitario="5000.00"
          Importe="10000.00">
        <cfdi:Impuestos>
          <cfdi:Traslados>
            <cfdi:Traslado Base="10000.00" Impuesto="002" TipoFactor="Tasa" TasaOCuota="0.160000" Importe="1600.00"/>
          </cfdi:Traslados>
        </cfdi:Impuestos>
      </cfdi:Concepto>
      <cfdi:Concepto
          ClaveProdServ="81112200"
          Cantidad="1"
          ClaveUnidad="E48"
          Unidad="Servicio"
          Descripcion="Soporte técnico y timbrado CFDI 4.0"
          ValorUnitario="2500.00"
          Importe="2500.00"/>
    </cfdi:Conceptos>
    <cfdi:Impuestos TotalImpuestosTrasladados="1920.00"/>
    <cfdi:Complemento>
      <tfd:TimbreFiscalDigital
          Version="1.1"
          UUID="#{@uuid}"
          FechaTimbrado="2026-06-15T14:32:15"
          RfcProvCertif="SAT970701NN3"
          SelloCFD="#{@sello_cfd}"
          NoCertificadoSAT="00001000000509846663"
          SelloSAT="#{@sello_sat}"/>
    </cfdi:Complemento>
  </cfdi:Comprobante>
  """

  describe "parse_xml/1" do
    test "parses all standard CFDI 4.0 fields accurately" do
      assert {:ok, cfdi} = CFDI.parse_xml(@sample_cfdi_xml)

      assert cfdi.comprobante == %{
               version: "4.0",
               serie: "A",
               folio: "1042",
               fecha: "2026-06-15T14:32:10",
               forma_pago: "03",
               metodo_pago: "PUE",
               tipo_de_comprobante: "I",
               moneda: "MXN",
               subtotal: "12500.00",
               descuento: "500.00",
               total: "13920.00",
               lugar_expedicion: "06600",
               no_certificado: "00001000000504465028",
               sello: @sello_cfd
             }

      assert cfdi.emisor == %{
               rfc: "EKU9003173C9",
               nombre: "ESCUELA KEMPER URGATE S.A. DE C.V.",
               regimen_fiscal: "601"
             }

      assert cfdi.receptor == %{
               rfc: "XAXX010101000",
               nombre: "COMERCIALIZADORA DEL CENTRO S.A. DE C.V.",
               domicilio_fiscal_receptor: "44100",
               regimen_fiscal_receptor: "601",
               uso_cfdi: "G03"
             }

      assert length(cfdi.conceptos) == 2

      assert Enum.at(cfdi.conceptos, 0) == %{
               clave_prod_serv: "43232408",
               cantidad: "2",
               clave_unidad: "E48",
               unidad: "Servicio",
               descripcion: "Licencia anual de plataforma de facturación electrónica",
               valor_unitario: "5000.00",
               importe: "10000.00"
             }

      assert cfdi.impuestos == %{
               total_impuestos_trasladados: "1920.00",
               total_impuestos_retenidos: nil
             }

      assert cfdi.timbre == %{
               uuid: @uuid,
               fecha_timbrado: "2026-06-15T14:32:15",
               rfc_prov_certif: "SAT970701NN3",
               sello_cfd: @sello_cfd,
               no_certificado_sat: "00001000000509846663",
               sello_sat: @sello_sat,
               version: "1.1"
             }
    end

    test "validates required fields and version 4.0" do
      wrong_version = String.replace(@sample_cfdi_xml, ~s(Version="4.0"), ~s(Version="3.3"))
      assert {:error, {:unsupported_version, "3.3"}} = CFDI.parse_xml(wrong_version)

      no_emisor_rfc = String.replace(@sample_cfdi_xml, ~s(Rfc="EKU9003173C9"), "")
      assert {:error, {:missing_field, [:emisor, :rfc]}} = CFDI.parse_xml(no_emisor_rfc)

      no_receptor_rfc = String.replace(@sample_cfdi_xml, ~s(Rfc="XAXX010101000"), "")
      assert {:error, {:missing_field, [:receptor, :rfc]}} = CFDI.parse_xml(no_receptor_rfc)

      no_total = String.replace(@sample_cfdi_xml, ~s(Total="13920.00"), "")
      assert {:error, {:missing_field, [:comprobante, :total]}} = CFDI.parse_xml(no_total)

      no_uuid = String.replace(@sample_cfdi_xml, ~s(UUID="#{@uuid}"), "")
      assert {:error, {:missing_field, [:timbre, :uuid]}} = CFDI.parse_xml(no_uuid)
    end

    test "returns errors on invalid XML, empty XML, and XXE without creating dynamic atoms" do
      assert {:error, :empty_xml} = CFDI.parse_xml("")
      assert {:error, :invalid_xml} = CFDI.parse_xml(nil)
      assert {:error, {:invalid_xml, _}} = CFDI.parse_xml("<cfdi:Comprobante><unclosed>")

      xxe_xml = """
      <?xml version="1.0"?>
      <!DOCTYPE foo [ <!ENTITY xxe SYSTEM "file:///etc/passwd"> ]>
      <cfdi:Comprobante Version="4.0">&xxe;</cfdi:Comprobante>
      """

      assert {:error, {:invalid_xml, _}} = CFDI.parse_xml(xxe_xml)

      # Verify zero dynamic atom creation for arbitrary untrusted tags and attributes
      nonce = System.unique_integer([:positive])

      untrusted_xml =
        Enum.map_join(1..50, "", fn i ->
          "<ns:UntrustedTagCFDI_#{nonce}_#{i} untrustedAttrCFDI_#{nonce}_#{i}=\"val_#{i}\"/>"
        end)

      root_tag = "UntrustedRootCFDI_#{nonce}"
      malformed_tag = "MalformedTagCFDI_#{nonce}"
      malformed_attr = "badAttrCFDI_#{nonce}"

      assert {:error, :missing_comprobante} =
               CFDI.parse_xml("<#{root_tag}>#{untrusted_xml}</#{root_tag}>")

      assert {:error, {:invalid_xml, _}} =
               CFDI.parse_xml("<#{malformed_tag} #{malformed_attr}=\"1\">")

      for name <- [
            root_tag,
            malformed_tag,
            malformed_attr,
            "UntrustedTagCFDI_#{nonce}_1",
            "untrustedAttrCFDI_#{nonce}_1"
          ] do
        assert_raise ArgumentError, fn -> String.to_existing_atom(name) end
      end
    end
  end

  describe "sat_qr_url/1 and cadena_original_tfd/1" do
    test "generates the official SAT Anexo 20 QR URL" do
      {:ok, cfdi} = CFDI.parse_xml(@sample_cfdi_xml)

      expected =
        "https://verificacfdi.facturaelectronica.sat.gob.mx/default.aspx" <>
          "?id=#{@uuid}&re=EKU9003173C9&rr=XAXX010101000&tt=13920.00&fe=ABCD1234"

      assert CFDI.sat_qr_url(cfdi) == expected
    end

    test "builds the official Cadena Original del Complemento de Certificación Digital" do
      {:ok, cfdi} = CFDI.parse_xml(@sample_cfdi_xml)

      expected =
        "||1.1|#{@uuid}|2026-06-15T14:32:15|SAT970701NN3|#{@sello_cfd}|00001000000509846663||"

      assert CFDI.cadena_original_tfd(cfdi) == expected
    end
  end

  describe "render/2 and render!/2" do
    test "renders a deterministic printable CFDI 4.0 PDF with all required invoice data" do
      assert {:ok, doc1} = CFDI.render(@sample_cfdi_xml)
      assert {:ok, doc2} = CFDI.render(@sample_cfdi_xml)

      pdf1 = PaperForge.to_binary(doc1)
      pdf2 = PaperForge.to_binary(doc2)

      assert String.starts_with?(pdf1, "%PDF-")
      assert pdf1 == pdf2

      parsed = PaperForge.open!(pdf1)

      extracted =
        parsed |> Inspection.extract_text() |> Enum.map_join("\n", & &1.text)

      assert extracted =~ @uuid
      assert extracted =~ "EKU9003173C9"
      assert extracted =~ "XAXX010101000"
      assert extracted =~ "ESCUELA KEMPER URGATE S.A. DE C.V."
      assert extracted =~ "COMERCIALIZADORA DEL CENTRO S.A. DE C.V."
      assert extracted =~ "43232408"
      assert extracted =~ "Soporte"
      assert extracted =~ "12500.00"
      assert extracted =~ "500.00"
      assert extracted =~ "1920.00"
      assert extracted =~ "13920.00"
      assert extracted =~ "Este documento es una representaci"
    end

    test "accepts a pre-parsed CFDI map and custom themes" do
      {:ok, cfdi} = CFDI.parse_xml(@sample_cfdi_xml)

      doc = CFDI.render!(cfdi, theme: :minimal)
      pdf = PaperForge.to_binary(doc)
      assert String.starts_with?(pdf, "%PDF-")

      assert {:error, :unknown_theme} = CFDI.render(cfdi, theme: :nonexistent_theme)

      assert_raise ArgumentError, ~r/failed to render CFDI/, fn ->
        CFDI.render!("<broken")
      end
    end
  end
end
