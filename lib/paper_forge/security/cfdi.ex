defmodule PaperForge.Compliance.CFDI do
  @moduledoc """
  Pure-Elixir CFDI 4.0 (México SAT) XML parser, SAT verification helpers, and
  official printable PDF invoice renderer (`Representación Impresa de un CFDI`).

  This module parses CFDI 4.0 XML documents using Erlang's `:xmerl_sax_parser`
  with external entities disabled and zero dynamic atom creation, generates the
  official SAT Anexo 20 QR verification URL and TFD Cadena Original, and renders
  a deterministic printable PDF representation using `PaperForge.Flow` and
  `PaperForge.Theme`.
  """

  alias PaperForge.Color
  alias PaperForge.Document
  alias PaperForge.Flow
  alias PaperForge.Theme

  @max_xml_bytes 10_000_000
  @max_xml_depth 64
  @max_xml_elements 50_000
  @sat_qr_base_url "https://verificacfdi.facturaelectronica.sat.gob.mx/default.aspx"
  @cfdi_legend "Este documento es una representación impresa de un CFDI"

  @comprobante_attrs %{
    "Version" => :version,
    "Serie" => :serie,
    "Folio" => :folio,
    "Fecha" => :fecha,
    "FormaPago" => :forma_pago,
    "MetodoPago" => :metodo_pago,
    "TipoDeComprobante" => :tipo_de_comprobante,
    "Moneda" => :moneda,
    "SubTotal" => :subtotal,
    "Descuento" => :descuento,
    "Total" => :total,
    "LugarExpedicion" => :lugar_expedicion,
    "NoCertificado" => :no_certificado,
    "Sello" => :sello
  }

  @emisor_attrs %{
    "Rfc" => :rfc,
    "Nombre" => :nombre,
    "RegimenFiscal" => :regimen_fiscal
  }

  @receptor_attrs %{
    "Rfc" => :rfc,
    "Nombre" => :nombre,
    "DomicilioFiscalReceptor" => :domicilio_fiscal_receptor,
    "RegimenFiscalReceptor" => :regimen_fiscal_receptor,
    "UsoCFDI" => :uso_cfdi
  }

  @concepto_attrs %{
    "ClaveProdServ" => :clave_prod_serv,
    "Cantidad" => :cantidad,
    "ClaveUnidad" => :clave_unidad,
    "Unidad" => :unidad,
    "Descripcion" => :descripcion,
    "ValorUnitario" => :valor_unitario,
    "Importe" => :importe
  }

  @impuestos_attrs %{
    "TotalImpuestosTrasladados" => :total_impuestos_trasladados,
    "TotalImpuestosRetenidos" => :total_impuestos_retenidos
  }

  @timbre_attrs %{
    "UUID" => :uuid,
    "FechaTimbrado" => :fecha_timbrado,
    "RfcProvCertif" => :rfc_prov_certif,
    "SelloCFD" => :sello_cfd,
    "NoCertificadoSAT" => :no_certificado_sat,
    "SelloSAT" => :sello_sat,
    "Version" => :version
  }

  @type comprobante :: %{
          version: binary() | nil,
          serie: binary() | nil,
          folio: binary() | nil,
          fecha: binary() | nil,
          forma_pago: binary() | nil,
          metodo_pago: binary() | nil,
          tipo_de_comprobante: binary() | nil,
          moneda: binary() | nil,
          subtotal: binary() | nil,
          descuento: binary() | nil,
          total: binary() | nil,
          lugar_expedicion: binary() | nil,
          no_certificado: binary() | nil,
          sello: binary() | nil
        }

  @type emisor :: %{
          rfc: binary() | nil,
          nombre: binary() | nil,
          regimen_fiscal: binary() | nil
        }

  @type receptor :: %{
          rfc: binary() | nil,
          nombre: binary() | nil,
          domicilio_fiscal_receptor: binary() | nil,
          regimen_fiscal_receptor: binary() | nil,
          uso_cfdi: binary() | nil
        }

  @type concepto :: %{
          clave_prod_serv: binary() | nil,
          cantidad: binary() | nil,
          clave_unidad: binary() | nil,
          unidad: binary() | nil,
          descripcion: binary() | nil,
          valor_unitario: binary() | nil,
          importe: binary() | nil
        }

  @type impuestos :: %{
          total_impuestos_trasladados: binary() | nil,
          total_impuestos_retenidos: binary() | nil
        }

  @type timbre :: %{
          uuid: binary() | nil,
          fecha_timbrado: binary() | nil,
          rfc_prov_certif: binary() | nil,
          sello_cfd: binary() | nil,
          no_certificado_sat: binary() | nil,
          sello_sat: binary() | nil,
          version: binary() | nil
        }

  @type cfdi :: %{
          comprobante: comprobante(),
          emisor: emisor(),
          receptor: receptor(),
          conceptos: [concepto()],
          impuestos: impuestos(),
          timbre: timbre()
        }

  @doc """
  Parses a CFDI 4.0 XML binary into a structured map and validates required fields.

  Uses `:xmerl_sax_parser` with external entities disabled so untrusted XML
  cannot trigger XXE attacks or create dynamic atoms.
  """
  @spec parse_xml(binary()) :: {:ok, cfdi()} | {:error, term()}
  def parse_xml(xml_binary) when is_binary(xml_binary) do
    cond do
      byte_size(xml_binary) == 0 ->
        {:error, :empty_xml}

      byte_size(xml_binary) > @max_xml_bytes ->
        {:error, :xml_too_large}

      true ->
        do_parse_xml(xml_binary)
    end
  end

  def parse_xml(_other), do: {:error, :invalid_xml}

  @doc """
  Builds the official SAT Anexo 20 QR verification URL for a parsed CFDI map.
  """
  @spec sat_qr_url(cfdi()) :: binary()
  def sat_qr_url(cfdi) when is_map(cfdi) do
    uuid = get_field(cfdi, [:timbre, :uuid])
    emisor_rfc = get_field(cfdi, [:emisor, :rfc])
    receptor_rfc = get_field(cfdi, [:receptor, :rfc])
    total = get_field(cfdi, [:comprobante, :total])
    sello_cfd = resolve_sello_cfd(cfdi)
    fe = last_eight_chars(sello_cfd)

    "#{@sat_qr_base_url}?id=#{uuid}&re=#{emisor_rfc}&rr=#{receptor_rfc}&tt=#{total}&fe=#{fe}"
  end

  @doc """
  Builds the official Cadena Original del Complemento de Certificación Digital
  del SAT (TFD) for a parsed CFDI map.
  """
  @spec cadena_original_tfd(cfdi()) :: binary()
  def cadena_original_tfd(cfdi) when is_map(cfdi) do
    tfd_version = get_field(cfdi, [:timbre, :version], "1.1")
    uuid = get_field(cfdi, [:timbre, :uuid])
    fecha_timbrado = get_field(cfdi, [:timbre, :fecha_timbrado])
    rfc_prov_certif = get_field(cfdi, [:timbre, :rfc_prov_certif])
    sello_cfd = resolve_sello_cfd(cfdi)
    no_certificado_sat = get_field(cfdi, [:timbre, :no_certificado_sat])

    "||#{tfd_version}|#{uuid}|#{fecha_timbrado}|#{rfc_prov_certif}|#{sello_cfd}|#{no_certificado_sat}||"
  end

  @doc """
  Renders a CFDI 4.0 XML binary or parsed CFDI map into a printable
  `PaperForge.Document`.

  ## Options

  - `:theme` — built-in theme preset name or `%PaperForge.Theme{}` struct.
    Defaults to `:corporate`.
  - `:compress` — whether to compress PDF content streams. Defaults to `true`.
  - `:title` — custom PDF document title. Defaults to `"CFDI 4.0 - <UUID>"`.
  """
  @spec render(binary() | cfdi(), keyword()) :: {:ok, Document.t()} | {:error, term()}
  def render(xml_or_map, options \\ []) when is_list(options) do
    with {:ok, cfdi} <- normalize_input(xml_or_map),
         {:ok, theme} <- resolve_theme(Keyword.get(options, :theme, :corporate)) do
      compress = Keyword.get(options, :compress, true)
      uuid = get_field(cfdi, [:timbre, :uuid])
      title = Keyword.get(options, :title, "CFDI 4.0 - #{uuid}")

      document =
        [theme: theme, compress: compress]
        |> PaperForge.new()
        |> PaperForge.metadata(title: title, creator: "PaperForge CFDI 4.0")
        |> PaperForge.flow(fn flow -> build_cfdi_flow(flow, cfdi, theme) end)

      {:ok, document}
    end
  end

  @doc """
  Renders a CFDI 4.0 XML binary or parsed CFDI map into a `PaperForge.Document`,
  raising `ArgumentError` on invalid input or options.
  """
  @spec render!(binary() | cfdi(), keyword()) :: Document.t()
  def render!(xml_or_map, options \\ []) when is_list(options) do
    case render(xml_or_map, options) do
      {:ok, document} -> document
      {:error, reason} -> raise ArgumentError, "failed to render CFDI: #{inspect(reason)}"
    end
  end

  # -- XML SAX Parsing (zero dynamic atoms, XXE-safe) --

  defp do_parse_xml(xml_binary) do
    options = [
      :disallow_entities,
      :skip_external_dtd,
      event_fun: &sax_event/3,
      event_state: initial_sax_state()
    ]

    try do
      case :xmerl_sax_parser.stream(xml_binary, options) do
        {:ok, state, rest} ->
          finalize_sax_state(state, rest)

        {:fatal_error, _location, reason, _end_tags, _state} ->
          {:error, {:invalid_xml, format_sax_reason(reason)}}

        other ->
          {:error, {:invalid_xml, format_sax_reason(other)}}
      end
    catch
      :throw, {:cfdi_xml_limit, reason} -> {:error, reason}
      :exit, reason -> {:error, {:invalid_xml, format_sax_reason(reason)}}
      :error, reason -> {:error, {:invalid_xml, format_sax_reason(reason)}}
    end
  end

  defp initial_sax_state do
    %{
      stack: [],
      depth: 0,
      count: 0,
      has_comprobante: false,
      comprobante: empty_map(@comprobante_attrs),
      emisor: empty_map(@emisor_attrs),
      receptor: empty_map(@receptor_attrs),
      conceptos: [],
      impuestos: empty_map(@impuestos_attrs),
      timbre: empty_map(@timbre_attrs)
    }
  end

  defp empty_map(attr_spec) do
    Map.new(Map.values(attr_spec), fn key -> {key, nil} end)
  end

  defp sax_event({:startElement, _uri, local_name, _qname, attributes}, _loc, state) do
    if state.depth >= @max_xml_depth or state.count >= @max_xml_elements do
      throw({:cfdi_xml_limit, :xml_structure_limit_exceeded})
    end

    tag = List.to_string(local_name)
    parent = List.first(state.stack)

    state
    |> handle_start_tag(tag, parent, attributes)
    |> Map.put(:stack, [tag | state.stack])
    |> Map.put(:depth, state.depth + 1)
    |> Map.put(:count, state.count + 1)
  end

  defp sax_event({:endElement, _uri, _local_name, _qname}, _loc, %{stack: [_ | rest]} = state) do
    %{state | stack: rest, depth: state.depth - 1}
  end

  defp sax_event(_event, _loc, state), do: state

  defp handle_start_tag(state, "Comprobante", nil, attributes) do
    comprobante = extract_attrs(attributes, @comprobante_attrs, state.comprobante)
    %{state | has_comprobante: true, comprobante: comprobante}
  end

  defp handle_start_tag(state, "Emisor", "Comprobante", attributes) do
    %{state | emisor: extract_attrs(attributes, @emisor_attrs, state.emisor)}
  end

  defp handle_start_tag(state, "Receptor", "Comprobante", attributes) do
    %{state | receptor: extract_attrs(attributes, @receptor_attrs, state.receptor)}
  end

  defp handle_start_tag(state, "Concepto", "Conceptos", attributes) do
    concepto = extract_attrs(attributes, @concepto_attrs, empty_map(@concepto_attrs))
    %{state | conceptos: [concepto | state.conceptos]}
  end

  defp handle_start_tag(state, "Impuestos", "Comprobante", attributes) do
    %{state | impuestos: extract_attrs(attributes, @impuestos_attrs, state.impuestos)}
  end

  defp handle_start_tag(state, "TimbreFiscalDigital", _parent, attributes) do
    %{state | timbre: extract_attrs(attributes, @timbre_attrs, state.timbre)}
  end

  defp handle_start_tag(state, _tag, _parent, _attributes), do: state

  defp extract_attrs(attributes, mapping, base) do
    Enum.reduce(attributes, base, fn {_uri, _prefix, attr_name, value}, acc ->
      name = List.to_string(attr_name)

      case Map.fetch(mapping, name) do
        {:ok, key} -> Map.put(acc, key, List.to_string(value))
        :error -> acc
      end
    end)
  end

  defp finalize_sax_state(state, rest) do
    if trailing_content?(rest) do
      {:error, {:invalid_xml, "trailing content"}}
    else
      build_and_validate_cfdi(state)
    end
  end

  defp trailing_content?(rest) when is_binary(rest), do: String.trim(rest) != ""

  defp trailing_content?(rest) when is_list(rest),
    do: rest |> List.to_string() |> trailing_content?()

  defp trailing_content?(_rest), do: false

  defp build_and_validate_cfdi(%{has_comprobante: false}) do
    {:error, :missing_comprobante}
  end

  defp build_and_validate_cfdi(state) do
    cfdi = %{
      comprobante: state.comprobante,
      emisor: state.emisor,
      receptor: state.receptor,
      conceptos: Enum.reverse(state.conceptos),
      impuestos: state.impuestos,
      timbre: state.timbre
    }

    validate_cfdi(cfdi)
  end

  defp normalize_input(xml) when is_binary(xml), do: parse_xml(xml)
  defp normalize_input(cfdi) when is_map(cfdi), do: validate_cfdi(cfdi)
  defp normalize_input(_other), do: {:error, :invalid_cfdi_input}

  defp validate_cfdi(cfdi) when is_map(cfdi) do
    with :ok <- validate_version(get_in_field(cfdi, [:comprobante, :version])),
         :ok <- validate_required(cfdi, [:emisor, :rfc]),
         :ok <- validate_required(cfdi, [:receptor, :rfc]),
         :ok <- validate_required(cfdi, [:comprobante, :total]),
         :ok <- validate_required(cfdi, [:timbre, :uuid]) do
      {:ok, cfdi}
    end
  end

  defp validate_version("4.0"), do: :ok
  defp validate_version(nil), do: {:error, {:missing_field, [:comprobante, :version]}}
  defp validate_version(other), do: {:error, {:unsupported_version, other}}

  defp validate_required(cfdi, path) do
    case get_in_field(cfdi, path) do
      value when is_binary(value) and byte_size(value) > 0 -> :ok
      _other -> {:error, {:missing_field, path}}
    end
  end

  defp format_sax_reason(reason) when is_list(reason), do: List.to_string(reason)
  defp format_sax_reason(reason) when is_binary(reason), do: reason
  defp format_sax_reason(reason), do: inspect(reason)

  # -- PDF Flow Rendering --

  defp resolve_theme(%Theme{} = theme), do: {:ok, theme}
  defp resolve_theme(name) when is_atom(name) or is_binary(name), do: Theme.get(name)
  defp resolve_theme(_other), do: {:error, :unknown_theme}

  defp build_cfdi_flow(flow, cfdi, theme) do
    flow
    |> add_header_band(cfdi, theme)
    |> add_receptor_box(cfdi, theme)
    |> add_conceptos_table(cfdi, theme)
    |> add_totals_section(cfdi, theme)
    |> add_verification_block(cfdi, theme)
    |> add_footer_legend(theme)
  end

  defp add_header_band(flow, cfdi, theme) do
    primary = Theme.color(theme, :primary)
    surface_alt = Theme.color(theme, :surface_alt, Color.gray(0.95))
    border = Theme.color(theme, :border, Color.gray(0.82))
    radius = Map.get(theme.radii, :card, 4)

    Flow.row(flow, [column_widths: ["54%", :fill], gap: 12, space_after: 10], fn row ->
      row
      |> add_emisor_column(cfdi, theme, primary)
      |> add_folio_box(cfdi, theme, primary, surface_alt, border, radius)
    end)
  end

  defp add_emisor_column(row, cfdi, theme, primary) do
    heading_font = Map.get(theme.typography, :heading_font, :helvetica_bold)
    body_font = Map.get(theme.typography, :body_font, :helvetica)
    text_color = Theme.color(theme, :text)
    muted = Theme.color(theme, :muted)

    nombre = get_field(cfdi, [:emisor, :nombre], "EMISOR")
    rfc = get_field(cfdi, [:emisor, :rfc])
    regimen = get_field(cfdi, [:emisor, :regimen_fiscal])
    lugar = get_field(cfdi, [:comprobante, :lugar_expedicion])

    Flow.column(row, [gap: 3], fn col ->
      col
      |> Flow.paragraph("COMPROBANTE FISCAL DIGITAL POR INTERNET (CFDI 4.0)",
        font: heading_font,
        size: 7.5,
        color: primary,
        space_after: 2
      )
      |> Flow.paragraph(nombre,
        font: heading_font,
        size: 13,
        color: Theme.color(theme, :heading, text_color),
        line_height: 15,
        space_after: 2
      )
      |> Flow.paragraph("RFC: #{rfc}",
        font: heading_font,
        size: 9,
        color: text_color,
        space_after: 1
      )
      |> maybe_meta_line("Régimen Fiscal: ", regimen, body_font, muted)
      |> maybe_meta_line("Lugar de Expedición (C.P.): ", lugar, body_font, muted)
    end)
  end

  defp add_folio_box(row, cfdi, theme, primary, surface_alt, border, radius) do
    heading_font = Map.get(theme.typography, :heading_font, :helvetica_bold)
    body_font = Map.get(theme.typography, :body_font, :helvetica)
    text_color = Theme.color(theme, :text)

    serie_folio = format_serie_folio(cfdi)
    uuid = get_field(cfdi, [:timbre, :uuid])
    fecha = get_field(cfdi, [:comprobante, :fecha])
    fecha_timbrado = get_field(cfdi, [:timbre, :fecha_timbrado])
    no_cert = get_field(cfdi, [:comprobante, :no_certificado])
    no_cert_sat = get_field(cfdi, [:timbre, :no_certificado_sat])

    box_opts = [
      background_color: surface_alt,
      border_color: border,
      border_width: 0.75,
      border_radius: radius,
      padding: 8,
      gap: 2
    ]

    Flow.box(row, box_opts, fn box ->
      box
      |> Flow.paragraph("FACTURA #{serie_folio}",
        font: heading_font,
        size: 9.5,
        color: primary,
        space_after: 2
      )
      |> labeled_line("Folio Fiscal (UUID): ", uuid, heading_font, body_font, text_color, 7.2)
      |> labeled_line("Fecha Emisión: ", fecha, heading_font, body_font, text_color, 7.5)
      |> labeled_line(
        "Fecha Timbrado: ",
        fecha_timbrado,
        heading_font,
        body_font,
        text_color,
        7.5
      )
      |> maybe_labeled_line("No. Cert. Emisor: ", no_cert, heading_font, body_font, text_color)
      |> maybe_labeled_line("No. Cert. SAT: ", no_cert_sat, heading_font, body_font, text_color)
    end)
  end

  defp add_receptor_box(flow, cfdi, theme) do
    heading_font = Map.get(theme.typography, :heading_font, :helvetica_bold)
    body_font = Map.get(theme.typography, :body_font, :helvetica)
    primary = Theme.color(theme, :primary)
    text_color = Theme.color(theme, :text)
    surface = Theme.color(theme, :surface, Color.gray(0.98))
    border = Theme.color(theme, :border, Color.gray(0.82))
    radius = Map.get(theme.radii, :card, 4)

    box_opts = [
      background_color: surface,
      border_color: border,
      border_width: 0.75,
      border_radius: radius,
      padding: 8,
      gap: 3,
      space_after: 10
    ]

    Flow.box(flow, box_opts, fn box ->
      box
      |> Flow.paragraph("RECEPTOR",
        font: heading_font,
        size: 8,
        color: primary,
        space_after: 2
      )
      |> Flow.row([column_widths: ["56%", :fill], gap: 10], fn row ->
        row
        |> add_receptor_left(cfdi, heading_font, body_font, text_color)
        |> add_receptor_right(cfdi, heading_font, body_font, text_color)
      end)
    end)
  end

  defp add_receptor_left(row, cfdi, heading_font, body_font, text_color) do
    nombre = get_field(cfdi, [:receptor, :nombre], "—")
    rfc = get_field(cfdi, [:receptor, :rfc])
    domicilio = get_field(cfdi, [:receptor, :domicilio_fiscal_receptor])

    Flow.column(row, [gap: 2], fn col ->
      col
      |> labeled_line("Nombre: ", nombre, heading_font, body_font, text_color, 8)
      |> labeled_line("RFC: ", rfc, heading_font, body_font, text_color, 8)
      |> maybe_labeled_line(
        "Domicilio Fiscal (C.P.): ",
        domicilio,
        heading_font,
        body_font,
        text_color
      )
    end)
  end

  defp add_receptor_right(row, cfdi, heading_font, body_font, text_color) do
    regimen = get_field(cfdi, [:receptor, :regimen_fiscal_receptor])
    uso = get_field(cfdi, [:receptor, :uso_cfdi])

    Flow.column(row, [gap: 2], fn col ->
      col
      |> maybe_labeled_line("Régimen Fiscal: ", regimen, heading_font, body_font, text_color)
      |> maybe_labeled_line("Uso CFDI: ", uso, heading_font, body_font, text_color)
    end)
  end

  defp add_conceptos_table(flow, cfdi, theme) do
    columns = ["ClaveProdServ", "Cant.", "Unidad", "Descripción", "P. Unitario", "Importe"]
    conceptos = Map.get(cfdi, :conceptos, [])
    rows = Enum.map(conceptos, &concepto_row/1)

    width = content_width_for_theme(theme)
    col_widths = [0.13, 0.08, 0.12, 0.39, 0.14, 0.14] |> Enum.map(&Float.round(width * &1, 2))

    table_opts =
      theme
      |> Theme.table_options()
      |> Keyword.merge(
        column_widths: col_widths,
        size: 8,
        header_size: 8,
        padding_x: 5,
        padding_y: 4,
        space_after: 10
      )

    Flow.table(flow, columns, rows, table_opts)
  end

  defp concepto_row(concepto) do
    unidad = format_unidad(concepto)

    [
      Map.get(concepto, :clave_prod_serv) || "",
      Flow.cell(Map.get(concepto, :cantidad) || "", align: :right),
      unidad,
      Map.get(concepto, :descripcion) || "",
      Flow.cell(format_money(Map.get(concepto, :valor_unitario)), align: :right),
      Flow.cell(format_money(Map.get(concepto, :importe)), align: :right)
    ]
  end

  defp format_unidad(concepto) do
    clave = Map.get(concepto, :clave_unidad)
    unidad = Map.get(concepto, :unidad)

    case {present?(clave), present?(unidad)} do
      {true, true} -> "#{clave} - #{unidad}"
      {true, false} -> clave
      {false, true} -> unidad
      {false, false} -> ""
    end
  end

  defp add_totals_section(flow, cfdi, theme) do
    Flow.row(flow, [column_widths: ["56%", :fill], gap: 12, space_after: 10], fn row ->
      row
      |> add_payment_details(cfdi, theme)
      |> add_totals_box(cfdi, theme)
    end)
  end

  defp add_payment_details(row, cfdi, theme) do
    heading_font = Map.get(theme.typography, :heading_font, :helvetica_bold)
    body_font = Map.get(theme.typography, :body_font, :helvetica)
    text_color = Theme.color(theme, :text)

    moneda = get_field(cfdi, [:comprobante, :moneda], "MXN")
    forma_pago = get_field(cfdi, [:comprobante, :forma_pago])
    metodo_pago = get_field(cfdi, [:comprobante, :metodo_pago])
    tipo = get_field(cfdi, [:comprobante, :tipo_de_comprobante])

    Flow.column(row, [gap: 3], fn col ->
      col
      |> labeled_line("Moneda: ", moneda, heading_font, body_font, text_color, 8)
      |> maybe_labeled_line("Forma de Pago: ", forma_pago, heading_font, body_font, text_color)
      |> maybe_labeled_line("Método de Pago: ", metodo_pago, heading_font, body_font, text_color)
      |> maybe_labeled_line("Tipo de Comprobante: ", tipo, heading_font, body_font, text_color)
    end)
  end

  defp add_totals_box(row, cfdi, theme) do
    heading_font = Map.get(theme.typography, :heading_font, :helvetica_bold)
    body_font = Map.get(theme.typography, :body_font, :helvetica)
    primary = Theme.color(theme, :primary)
    text_color = Theme.color(theme, :text)
    surface = Theme.color(theme, :surface, Color.gray(0.98))
    border = Theme.color(theme, :border, Color.gray(0.82))
    radius = Map.get(theme.radii, :card, 4)

    moneda = get_field(cfdi, [:comprobante, :moneda], "MXN")
    subtotal = get_field(cfdi, [:comprobante, :subtotal])
    descuento = get_field(cfdi, [:comprobante, :descuento])
    trasladados = get_field(cfdi, [:impuestos, :total_impuestos_trasladados])
    retenidos = get_field(cfdi, [:impuestos, :total_impuestos_retenidos])
    total = get_field(cfdi, [:comprobante, :total])

    box_opts = [
      background_color: surface,
      border_color: border,
      border_width: 0.75,
      border_radius: radius,
      padding: 8,
      gap: 3
    ]

    Flow.box(row, box_opts, fn box ->
      box
      |> maybe_total_row("Subtotal", subtotal, body_font, text_color, 8.5)
      |> maybe_total_row("Descuento", descuento, body_font, text_color, 8.5)
      |> maybe_total_row("Impuestos Trasladados", trasladados, body_font, text_color, 8.5)
      |> maybe_total_row("Impuestos Retenidos", retenidos, body_font, text_color, 8.5)
      |> Flow.divider(theme: theme, space_before: 2, space_after: 2)
      |> total_row("Total (#{moneda})", format_money(total), heading_font, primary, 10)
    end)
  end

  defp add_verification_block(flow, cfdi, theme) do
    border = Theme.color(theme, :border, Color.gray(0.82))
    surface = Theme.color(theme, :surface, Color.gray(0.98))
    radius = Map.get(theme.radii, :card, 4)
    qr_url = sat_qr_url(cfdi)

    box_opts = [
      background_color: surface,
      border_color: border,
      border_width: 0.75,
      border_radius: radius,
      padding: 8,
      space_after: 6
    ]

    Flow.box(flow, box_opts, fn box ->
      Flow.row(box, [column_widths: [92, :fill], gap: 10], fn row ->
        row
        |> Flow.qr_code(qr_url, size: 84, space_after: 0)
        |> add_digital_stamps_column(cfdi, theme)
      end)
    end)
  end

  defp add_digital_stamps_column(row, cfdi, theme) do
    heading_font = Map.get(theme.typography, :heading_font, :helvetica_bold)
    mono_font = Map.get(theme.typography, :mono_font, :courier)
    primary = Theme.color(theme, :primary)
    text_color = Theme.color(theme, :text)

    sello_cfd = resolve_sello_cfd(cfdi)
    sello_sat = get_field(cfdi, [:timbre, :sello_sat])
    cadena = cadena_original_tfd(cfdi)

    Flow.column(row, [gap: 3], fn col ->
      col
      |> stamp_section(
        "Sello Digital del CFDI",
        sello_cfd,
        heading_font,
        mono_font,
        primary,
        text_color
      )
      |> stamp_section("Sello del SAT", sello_sat, heading_font, mono_font, primary, text_color)
      |> stamp_section(
        "Cadena Original del Complemento de Certificación Digital del SAT",
        cadena,
        heading_font,
        mono_font,
        primary,
        text_color
      )
    end)
  end

  defp stamp_section(col, label, value, heading_font, mono_font, primary, text_color) do
    col
    |> Flow.paragraph(label,
      font: heading_font,
      size: 6.5,
      color: primary,
      line_height: 8,
      space_after: 1
    )
    |> Flow.paragraph(wrap_token(value, 86),
      font: mono_font,
      size: 5.8,
      color: text_color,
      line_height: 7.2,
      space_after: 2
    )
  end

  defp add_footer_legend(flow, theme) do
    body_font = Map.get(theme.typography, :body_font, :helvetica)
    muted = Theme.color(theme, :muted)

    Flow.paragraph(flow, @cfdi_legend,
      font: body_font,
      size: 7.5,
      color: muted,
      align: :center,
      space_before: 2,
      space_after: 0
    )
  end

  # -- Formatting & Layout Helpers --

  defp maybe_meta_line(col, _label, "", _font, _color), do: col

  defp maybe_meta_line(col, label, value, font, color) do
    Flow.paragraph(col, label <> value,
      font: font,
      size: 8,
      color: color,
      line_height: 10.5,
      space_after: 1
    )
  end

  defp maybe_labeled_line(col, _label, "", _hf, _bf, _color), do: col

  defp maybe_labeled_line(col, label, value, hf, bf, color) do
    labeled_line(col, label, value, hf, bf, color, 7.5)
  end

  defp labeled_line(col, label, value, heading_font, body_font, color, size) do
    Flow.rich_text(
      col,
      [
        {label, [font: heading_font, size: size, color: color]},
        {value, [font: body_font, size: size, color: color]}
      ],
      line_height: size + 2.5,
      space_after: 1
    )
  end

  defp maybe_total_row(box, _label, "", _font, _color, _size), do: box

  defp maybe_total_row(box, label, value, font, color, size) do
    total_row(box, label, format_money(value), font, color, size)
  end

  defp total_row(box, label, amount, font, color, size) do
    Flow.row(box, [column_widths: ["58%", :fill], gap: 4, space_after: 0], fn row ->
      row
      |> Flow.paragraph(label, font: font, size: size, color: color, space_after: 0)
      |> Flow.paragraph(amount,
        font: font,
        size: size,
        color: color,
        align: :right,
        space_after: 0
      )
    end)
  end

  defp format_serie_folio(cfdi) do
    serie = get_field(cfdi, [:comprobante, :serie])
    folio = get_field(cfdi, [:comprobante, :folio])

    case {serie != "", folio != ""} do
      {true, true} -> "#{serie}-#{folio}"
      {true, false} -> serie
      {false, true} -> folio
      {false, false} -> "CFDI 4.0"
    end
  end

  defp format_money(nil), do: ""
  defp format_money(""), do: ""
  defp format_money(value) when is_binary(value), do: "$#{value}"
  defp format_money(value), do: "$#{value}"

  defp wrap_token("", _chunk), do: ""

  defp wrap_token(text, chunk_size) when is_binary(text) do
    text
    |> String.graphemes()
    |> Enum.chunk_every(chunk_size)
    |> Enum.map_join("\n", &Enum.join/1)
  end

  defp content_width_for_theme(%Theme{page: page_opts}) do
    page_width = page_width_for_size(Keyword.get(page_opts, :size, :letter))
    {left, right} = horizontal_margins(Keyword.get(page_opts, :margins, 54))
    max(page_width - left - right, 200.0)
  end

  defp page_width_for_size(:letter), do: 612.0
  defp page_width_for_size(:a4), do: 595.28
  defp page_width_for_size(:legal), do: 612.0
  defp page_width_for_size({w, _h}) when is_number(w), do: w * 1.0
  defp page_width_for_size(_other), do: 595.28

  defp horizontal_margins(m) when is_number(m), do: {m * 1.0, m * 1.0}

  defp horizontal_margins({_t, r, _b, l}) when is_number(l) and is_number(r),
    do: {l * 1.0, r * 1.0}

  defp horizontal_margins(opts) when is_list(opts) do
    {Keyword.get(opts, :left, 54) * 1.0, Keyword.get(opts, :right, 54) * 1.0}
  end

  defp horizontal_margins(_other), do: {54.0, 54.0}

  defp resolve_sello_cfd(cfdi) do
    case get_field(cfdi, [:timbre, :sello_cfd]) do
      "" -> get_field(cfdi, [:comprobante, :sello])
      value -> value
    end
  end

  defp last_eight_chars(text) when is_binary(text) do
    if String.length(text) <= 8 do
      text
    else
      String.slice(text, -8, 8)
    end
  end

  defp get_field(cfdi, path, default \\ "") do
    case get_in_field(cfdi, path) do
      value when is_binary(value) and byte_size(value) > 0 -> value
      _other -> default
    end
  end

  defp get_in_field(cfdi, [section, key]) when is_map(cfdi) do
    case Map.get(cfdi, section) do
      %{} = map -> Map.get(map, key)
      _other -> nil
    end
  end

  defp present?(value), do: is_binary(value) and byte_size(value) > 0
end
