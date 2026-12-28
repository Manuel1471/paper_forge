defmodule PaperForge.MCP.Server do
  @moduledoc """
  Pure-Elixir Model Context Protocol (MCP) server exposing PaperForge v1.8.0
  capabilities to AI coding agents over newline-delimited JSON-RPC 2.0 stdio.

  Implements the MCP `2024-11-05` protocol with zero extra dependencies
  (using only `Jason` and OTP), zero dynamic atom creation from untrusted
  input, and optional `:workspace_root` path sandboxing.

  ## Example

      PaperForge.MCP.Server.serve_stdio(workspace_root: File.cwd!())

  For unit tests or embedded transports, call `handle_message/2` directly:

      {:reply, response} =
        PaperForge.MCP.Server.handle_message(%{
          "jsonrpc" => "2.0",
          "id" => 1,
          "method" => "ping"
        })
  """

  alias PaperForge.Compliance
  alias PaperForge.Compliance.CFDI
  alias PaperForge.Declarative
  alias PaperForge.Interoperability
  alias PaperForge.PDF.Analyzer
  alias PaperForge.PDF.Editor
  alias PaperForge.PDF.Inspection
  alias PaperForge.PDF.TextExtractor
  alias PaperForge.PDF.Transformation
  alias PaperForge.Signature
  alias PaperForge.Signature.Providers.OTP
  alias PaperForge.Templates

  @protocol_version "2024-11-05"
  @server_name "paper_forge"
  @server_version "1.8.0"

  @reading_order_allowlist %{
    "auto" => :auto,
    "columns" => :columns,
    "layout" => :layout,
    "stream" => :stream
  }

  @page_label_style_allowlist %{
    "decimal" => :decimal,
    "roman_upper" => :roman_upper,
    "roman_lower" => :roman_lower,
    "alpha_upper" => :alpha_upper,
    "alpha_lower" => :alpha_lower,
    "none" => :none
  }

  @theme_allowlist %{
    "minimal" => :minimal,
    "corporate" => :corporate,
    "editorial" => :editorial,
    "modern" => :modern,
    "dark" => :dark
  }

  @template_allowlist %{
    "invoice" => :invoice,
    "receipt" => :receipt,
    "statement" => :statement,
    "report" => :report
  }

  @template_param_keys %{
    "invoice_number" => :invoice_number,
    "receipt_number" => :receipt_number,
    "date" => :date,
    "due_date" => :due_date,
    "issuer" => :issuer,
    "customer" => :customer,
    "payer" => :payer,
    "payee" => :payee,
    "payment_method" => :payment_method,
    "reference" => :reference,
    "items" => :items,
    "subtotal" => :subtotal,
    "tax" => :tax,
    "total" => :total,
    "currency" => :currency,
    "notes" => :notes,
    "qr_url" => :qr_url,
    "account_name" => :account_name,
    "account_id" => :account_id,
    "period" => :period,
    "opening_balance" => :opening_balance,
    "closing_balance" => :closing_balance,
    "transactions" => :transactions,
    "title" => :title,
    "subtitle" => :subtitle,
    "kpis" => :kpis,
    "summary" => :summary,
    "chart" => :chart,
    "table" => :table
  }

  @alg_allowlist %{
    "RS256" => :RS256,
    "RS384" => :RS384,
    "RS512" => :RS512,
    "PS256" => :PS256,
    "PS384" => :PS384,
    "PS512" => :PS512,
    "ES256" => :ES256,
    "ES384" => :ES384,
    "ES512" => :ES512
  }

  @stamp_position_allowlist %{
    "top_left" => :top_left,
    "top_center" => :top_center,
    "top_right" => :top_right,
    "bottom_left" => :bottom_left,
    "bottom_center" => :bottom_center,
    "bottom_right" => :bottom_right,
    "center" => :center
  }

  @watermark_position_allowlist %{
    "center" => :center,
    "tiled" => :tiled,
    "top" => :top,
    "bottom" => :bottom
  }

  @layer_allowlist %{
    "foreground" => :foreground,
    "background" => :background
  }

  @orientation_allowlist %{
    "portrait" => :portrait,
    "landscape" => :landscape
  }

  @redact_preset_allowlist %{
    "emails" => :emails,
    "credit_cards" => :credit_cards,
    "ssn" => :ssn,
    "curp" => :curp,
    "rfc" => :rfc,
    "phones" => :phones
  }

  @factur_x_level_allowlist %{
    "minimum" => :minimum,
    "basic_wl" => :basic_wl,
    "basic" => :basic,
    "en16931" => :en16931,
    "extended" => :extended
  }

  @known_tools MapSet.new([
                 "list_capabilities",
                 "render_html",
                 "render_template",
                 "render_declarative",
                 "render_cfdi",
                 "audit_pdf",
                 "extract_pdf",
                 "edit_pdf",
                 "sign_pdf",
                 "verify_signatures",
                 "prepare_compliance"
               ])

  @type handle_result :: {:reply, map()} | :noreply

  @doc """
  Runs the stdio JSON-RPC 2.0 loop until EOF.

  ## Options

  - `:workspace_root` — optional directory path; when set, all file read/write
    paths are strictly validated to stay inside this directory.
  - `:input` — input IO device (defaults to `:stdio`).
  - `:output` — output IO device (defaults to `:stdio`).
  """
  @spec serve_stdio(keyword()) :: :ok
  def serve_stdio(options \\ []) when is_list(options) do
    input = Keyword.get(options, :input, :stdio)
    output = Keyword.get(options, :output, :stdio)
    loop_stdio(input, output, options)
  end

  defp loop_stdio(input, output, options) do
    case IO.read(input, :line) do
      :eof ->
        :ok

      {:error, _reason} ->
        :ok

      line when is_binary(line) ->
        process_stdio_line(String.trim(line), output, options)
        loop_stdio(input, output, options)
    end
  end

  defp process_stdio_line("", _output, _options), do: :ok

  defp process_stdio_line(line, output, options) do
    case handle_message(line, options) do
      {:reply, response} ->
        IO.write(output, Jason.encode!(response) <> "\n")

      :noreply ->
        :ok
    end
  end

  @doc """
  Handles a single JSON-RPC 2.0 message (raw JSON string or decoded map).

  Returns `{:reply, response_map}` for requests or `:noreply` for notifications.
  """
  @spec handle_message(binary() | map(), keyword()) :: handle_result()
  def handle_message(message, options \\ [])

  def handle_message(json, options) when is_binary(json) and is_list(options) do
    case Jason.decode(json) do
      {:ok, decoded} when is_map(decoded) ->
        handle_message(decoded, options)

      {:ok, _other} ->
        {:reply, jsonrpc_error(nil, -32_600, "Invalid Request")}

      {:error, _reason} ->
        {:reply, jsonrpc_error(nil, -32_700, "Parse error")}
    end
  end

  def handle_message(request, options) when is_map(request) and is_list(options) do
    id = Map.get(request, "id")
    method = Map.get(request, "method")
    params = Map.get(request, "params", %{})

    if is_binary(method) and is_map(params) do
      dispatch_method(method, id, params, build_context(options))
    else
      {:reply, jsonrpc_error(id, -32_600, "Invalid Request")}
    end
  end

  def handle_message(_other, _options) do
    {:reply, jsonrpc_error(nil, -32_600, "Invalid Request")}
  end

  defp build_context(options) do
    root =
      case Keyword.get(options, :workspace_root) do
        dir when is_binary(dir) and byte_size(dir) > 0 -> Path.expand(dir)
        _ -> nil
      end

    %{workspace_root: root}
  end

  defp dispatch_method("initialize", id, _params, _ctx) do
    {:reply,
     jsonrpc_result(id, %{
       "protocolVersion" => @protocol_version,
       "capabilities" => %{"tools" => %{}},
       "serverInfo" => %{
         "name" => @server_name,
         "version" => @server_version
       }
     })}
  end

  defp dispatch_method("notifications/initialized", _id, _params, _ctx), do: :noreply
  defp dispatch_method("notifications/" <> _rest, _id, _params, _ctx), do: :noreply

  defp dispatch_method("ping", id, _params, _ctx) do
    {:reply, jsonrpc_result(id, %{})}
  end

  defp dispatch_method("tools/list", id, _params, _ctx) do
    {:reply, jsonrpc_result(id, %{"tools" => tool_definitions()})}
  end

  defp dispatch_method("tools/call", id, params, ctx) do
    name = Map.get(params, "name")
    arguments = Map.get(params, "arguments", %{})

    cond do
      not is_binary(name) or not is_map(arguments) ->
        {:reply, jsonrpc_error(id, -32_602, "Invalid params: expected name and arguments map")}

      not MapSet.member?(@known_tools, name) ->
        {:reply, jsonrpc_error(id, -32_602, "Unknown tool: #{name}")}

      true ->
        execute_tool(id, name, arguments, ctx)
    end
  end

  defp dispatch_method(_method, nil, _params, _ctx), do: :noreply

  defp dispatch_method(method, id, _params, _ctx) do
    {:reply, jsonrpc_error(id, -32_601, "Method not found: #{method}")}
  end

  defp execute_tool(id, name, arguments, ctx) do
    case safe_call_tool(name, arguments, ctx) do
      {:ok, result} ->
        {:reply,
         jsonrpc_result(id, %{
           "content" => [%{"type" => "text", "text" => Jason.encode!(json_safe(result))}],
           "isError" => false
         })}

      {:error, reason} ->
        {:reply,
         jsonrpc_result(id, %{
           "content" => [
             %{"type" => "text", "text" => Jason.encode!(%{"error" => format_error(reason)})}
           ],
           "isError" => true
         })}
    end
  end

  defp safe_call_tool(name, arguments, ctx) do
    call_tool(name, arguments, ctx)
  rescue
    error in [ArgumentError, File.Error, PaperForge.FontError, PaperForge.ValidationError] ->
      {:error, Exception.message(error)}

    error ->
      {:error, Exception.message(error)}
  catch
    {:pdf_error, reason} ->
      {:error, reason}
  end

  # --- Tool Implementations ---

  defp call_tool("list_capabilities", _args, _ctx) do
    {:ok,
     %{
       name: @server_name,
       version: @server_version,
       runtime: "100% pure Elixir & OTP (zero native dependencies)",
       themes: ["minimal", "corporate", "editorial", "modern", "dark"],
       templates: ["invoice", "receipt", "statement", "report"],
       css_paged_media: [
         "css_grid",
         "flexbox",
         "@page",
         "@font-face",
         "page_counters",
         "running_headers_footers",
         "css_variables",
         "calc",
         "multi_column",
         "tables"
       ],
       compliance_profiles: ["pdf_a_2b", "pdf_a_3b", "pdf_ua_1", "factur_x", "cfdi_4_0"],
       editing_operations: [
         "merge",
         "split",
         "extract_pages",
         "overlay",
         "stamp",
         "watermark",
         "page_numbers",
         "bates_numbers",
         "n_up",
         "optimize",
         "scrub_metadata",
         "sanitize",
         "redact",
         "diff"
       ],
       extraction_modes: ["text", "layout", "tables", "links", "attachments", "search"],
       signature_algorithms: [
         "RS256",
         "RS384",
         "RS512",
         "PS256",
         "PS384",
         "PS512",
         "ES256",
         "ES384",
         "ES512"
       ],
       tools: Enum.map(tool_definitions(), & &1["name"])
     }}
  end

  defp call_tool("render_html", args, ctx) do
    with {:ok, html} <- require_string(args, "html"),
         {:ok, output_path} <- resolve_required_path(args, "output_path", ctx),
         {:ok, html_opts} <- build_html_options(args, ctx) do
      start_ms = System.monotonic_time(:millisecond)

      with {:ok, doc} <- PaperForge.render_html(html, html_opts),
           doc = maybe_auto_tag(doc, Map.get(args, "auto_tag", false)),
           {:ok, bytes} <- write_document(doc, output_path) do
        render_ms = System.monotonic_time(:millisecond) - start_ms

        {:ok,
         %{
           path: output_path,
           bytes: bytes,
           pages: Inspection.page_count(doc),
           render_ms: render_ms
         }}
      end
    end
  end

  defp call_tool("render_template", args, ctx) do
    with {:ok, template_name} <- require_string(args, "template"),
         {:ok, template_atom} <- fetch_allowlisted(@template_allowlist, template_name, :template),
         {:ok, params} <- require_map(args, "params"),
         {:ok, output_path} <- resolve_required_path(args, "output_path", ctx),
         {:ok, theme_atom, theme_name} <- resolve_theme_opt(args),
         opts = build_template_options(args, theme_atom),
         safe_params = allowlist_template_params(params),
         doc = render_builtin_template(template_atom, safe_params, opts),
         {:ok, bytes} <- write_document(doc, output_path) do
      {:ok,
       %{
         path: output_path,
         template: template_name,
         theme: theme_name,
         bytes: bytes,
         pages: Inspection.page_count(doc)
       }}
    end
  end

  defp call_tool("render_declarative", args, ctx) do
    with {:ok, source, source_dir} <- resolve_declarative_source(args, ctx),
         {:ok, data} <- optional_map(args, "data", %{}),
         {:ok, output_path} <- resolve_required_path(args, "output_path", ctx),
         {:ok, opts} <- build_declarative_options(args, source_dir, ctx),
         {:ok, doc, report} <- Declarative.render(source, data, opts),
         {:ok, bytes} <- write_document(doc, output_path) do
      {:ok,
       %{
         path: output_path,
         bytes: bytes,
         pages: Map.get(report, :pages, Inspection.page_count(doc)),
         template_hash: Map.get(report, :template_hash)
       }}
    end
  end

  defp call_tool("render_cfdi", args, ctx) do
    with {:ok, xml} <- resolve_text_or_path(args, "xml", "xml_path", ctx),
         {:ok, output_path} <- resolve_required_path(args, "output_path", ctx),
         {:ok, theme_atom, _theme_name} <- resolve_theme_opt(args),
         {:ok, cfdi} <- CFDI.parse_xml(xml),
         cfdi_opts = build_cfdi_options(args, theme_atom),
         {:ok, doc} <- PaperForge.cfdi_invoice(cfdi, cfdi_opts),
         {:ok, bytes} <- write_document(doc, output_path) do
      {:ok,
       %{
         uuid: get_in(cfdi, [:timbre, :uuid]),
         total: get_in(cfdi, [:comprobante, :total]),
         sat_qr_url: CFDI.sat_qr_url(cfdi),
         path: output_path,
         bytes: bytes,
         pages: Inspection.page_count(doc)
       }}
    end
  end

  defp call_tool("audit_pdf", args, ctx) do
    with {:ok, path} <- resolve_required_path(args, "path", ctx),
         {:ok, pdf_bytes} <- read_file(path) do
      PaperForge.audit(pdf_bytes, maybe_password_opt(args))
    end
  end

  defp call_tool("extract_pdf", args, ctx) do
    with {:ok, path} <- resolve_required_path(args, "path", ctx),
         {:ok, mode} <- require_string(args, "mode"),
         {:ok, doc} <- PaperForge.open(path, maybe_password_opt(args)),
         {:ok, concurrency_opts} <- parse_concurrency_opt(args),
         {:ok, extracted} <- run_extraction(mode, doc, args, concurrency_opts) do
      {:ok, %{mode: mode, path: path, result: extracted}}
    end
  end

  defp call_tool("edit_pdf", args, ctx) do
    with {:ok, operation} <- require_string(args, "operation") do
      dispatch_edit(operation, args, ctx)
    end
  end

  defp call_tool("sign_pdf", args, ctx) do
    with {:ok, input_path} <- resolve_required_path(args, "input_path", ctx),
         {:ok, output_path} <- resolve_required_path(args, "output_path", ctx),
         {:ok, pdf_bytes} <- read_file(input_path),
         {:ok, sign_opts} <- build_sign_options(args, ctx),
         {:ok, signed_pdf} <- Signature.sign(pdf_bytes, sign_opts),
         :ok <- write_binary(output_path, signed_pdf) do
      {:ok, %{path: output_path, bytes: byte_size(signed_pdf), signed: true}}
    end
  end

  defp call_tool("verify_signatures", args, ctx) do
    with {:ok, path} <- resolve_required_path(args, "path", ctx),
         {:ok, verify_opts} <- build_verify_options(args, ctx),
         {:ok, signatures} <- PaperForge.verify_signatures(path, verify_opts) do
      {:ok,
       %{
         path: path,
         count: length(signatures),
         all_valid: signatures != [] and Enum.all?(signatures, & &1.valid?),
         signatures: signatures
       }}
    end
  end

  defp call_tool("prepare_compliance", args, ctx) do
    with {:ok, profile} <- require_string(args, "profile"),
         {:ok, input_path} <- resolve_required_path(args, "input_path", ctx),
         {:ok, output_path} <- resolve_required_path(args, "output_path", ctx),
         {:ok, doc} <- PaperForge.open(input_path, maybe_password_opt(args)),
         {:ok, prepared} <- apply_compliance_profile(profile, doc, args, ctx),
         {:ok, bytes} <- write_document(prepared, output_path) do
      {:ok,
       %{
         profile: profile,
         path: output_path,
         bytes: bytes,
         pages: Inspection.page_count(prepared)
       }}
    end
  end

  # --- HTML / Template / Declarative / CFDI Helpers ---

  defp build_html_options(args, ctx) do
    with {:ok, font_base_dir} <- resolve_optional_path(args, "font_base_dir", ctx) do
      opts =
        []
        |> maybe_put_string(:css, Map.get(args, "css"))
        |> maybe_put_number(:css_px_ratio, Map.get(args, "css_px_ratio"))
        |> maybe_put_string(:font_base_dir, font_base_dir)
        |> maybe_put_bool(:compress, Map.get(args, "compress"))
        |> maybe_put_int(:compression_level, Map.get(args, "compression_level"))

      {:ok, opts}
    end
  end

  defp maybe_auto_tag(doc, true), do: PaperForge.prepare_pdf_ua(doc)
  defp maybe_auto_tag(doc, _other), do: doc

  defp resolve_theme_opt(args) do
    case Map.get(args, "theme") do
      nil ->
        {:ok, :corporate, "corporate"}

      theme when is_binary(theme) ->
        with {:ok, atom} <- fetch_allowlisted(@theme_allowlist, theme, :theme) do
          {:ok, atom, theme}
        end

      _other ->
        {:error, :invalid_theme}
    end
  end

  defp build_template_options(args, theme_atom) do
    [theme: theme_atom]
    |> maybe_put_bool(:compress, Map.get(args, "compress"))
    |> maybe_put_bool(:auto_tag, Map.get(args, "auto_tag"))
  end

  defp allowlist_template_params(params) do
    Map.new(params, fn {key, value} ->
      case Map.fetch(@template_param_keys, key) do
        {:ok, atom_key} -> {atom_key, value}
        :error -> {key, value}
      end
    end)
  end

  defp render_builtin_template(:invoice, params, opts), do: Templates.invoice(params, opts)
  defp render_builtin_template(:receipt, params, opts), do: Templates.receipt(params, opts)
  defp render_builtin_template(:statement, params, opts), do: Templates.statement(params, opts)
  defp render_builtin_template(:report, params, opts), do: Templates.report(params, opts)

  defp resolve_declarative_source(args, ctx) do
    case {Map.get(args, "source"), Map.get(args, "source_path")} do
      {source, _} when is_binary(source) and byte_size(source) > 0 ->
        {:ok, source, ctx.workspace_root}

      {_, source_path} when is_binary(source_path) and byte_size(source_path) > 0 ->
        with {:ok, resolved} <- resolve_path(source_path, ctx),
             {:ok, content} <- read_file(resolved) do
          {:ok, content, Path.dirname(resolved)}
        end

      _ ->
        {:error, :missing_source_or_source_path}
    end
  end

  defp build_declarative_options(args, source_dir, ctx) do
    root = ctx.workspace_root || source_dir

    case Map.get(args, "theme") do
      nil ->
        {:ok, maybe_put_string([], :root, root)}

      theme when is_binary(theme) ->
        with {:ok, theme_atom} <- fetch_allowlisted(@theme_allowlist, theme, :theme) do
          opts =
            [theme: theme_atom]
            |> maybe_put_string(:root, root)

          {:ok, opts}
        end

      _other ->
        {:error, :invalid_theme}
    end
  end

  defp build_cfdi_options(args, theme_atom) do
    [theme: theme_atom]
    |> maybe_put_bool(:compress, Map.get(args, "compress"))
  end

  # --- Extraction Helpers ---

  defp parse_concurrency_opt(args) do
    case Map.get(args, "concurrency") do
      nil -> {:ok, []}
      "auto" -> {:ok, [concurrency: :auto]}
      n when is_integer(n) and n > 0 -> {:ok, [concurrency: n]}
      _other -> {:error, :invalid_concurrency}
    end
  end

  defp run_extraction("text", doc, args, concurrency_opts) do
    with {:ok, ro_opts} <- parse_reading_order_opt(args) do
      {:ok, Inspection.extract_text(doc, ro_opts ++ concurrency_opts)}
    end
  end

  defp run_extraction("layout", doc, args, concurrency_opts) do
    with {:ok, ro_opts} <- parse_reading_order_opt(args) do
      {:ok, Inspection.extract_text(doc, [{:layout, true} | ro_opts ++ concurrency_opts])}
    end
  end

  defp run_extraction("markdown", doc, args, concurrency_opts) do
    with {:ok, ro_opts} <- parse_reading_order_opt(args) do
      TextExtractor.extract_markdown(doc, ro_opts ++ concurrency_opts)
    end
  end

  defp run_extraction("structured", doc, _args, concurrency_opts) do
    Analyzer.extract_structured(doc, concurrency_opts)
  end

  defp run_extraction("fonts", doc, _args, _concurrency_opts) do
    Analyzer.extract_fonts(doc)
  end

  defp run_extraction("page_labels", doc, _args, _concurrency_opts) do
    Analyzer.extract_page_labels(doc)
  end

  defp run_extraction("metadata", doc, _args, _concurrency_opts) do
    Analyzer.extract_metadata(doc)
  end

  defp run_extraction("tables", doc, _args, concurrency_opts) do
    {:ok, Inspection.extract_tables(doc, concurrency_opts)}
  end

  defp run_extraction("links", doc, _args, _concurrency_opts) do
    Analyzer.extract_links(doc)
  end

  defp run_extraction("attachments", doc, _args, _concurrency_opts) do
    {:ok, Inspection.extract_attachments(doc)}
  end

  defp run_extraction("search", doc, args, _concurrency_opts) do
    with {:ok, query} <- require_string(args, "query") do
      Analyzer.search_text(doc, query)
    end
  end

  defp run_extraction(mode, _doc, _args, _concurrency_opts) do
    {:error, {:unsupported_extract_mode, mode}}
  end

  # --- Edit Operations ---

  defp dispatch_edit("merge", args, ctx) do
    with {:ok, input_paths} <- resolve_required_paths(args, "input_paths", ctx),
         {:ok, output_path} <- resolve_required_path(args, "output_path", ctx),
         {:ok, binaries} <- read_files(input_paths),
         {:ok, merged} <- PaperForge.merge(binaries),
         {:ok, bytes} <- write_document(merged, output_path) do
      {:ok,
       %{
         operation: "merge",
         path: output_path,
         bytes: bytes,
         pages: Inspection.page_count(merged)
       }}
    end
  end

  defp dispatch_edit("split", args, ctx) do
    with {:ok, input_path} <- resolve_required_path(args, "input_path", ctx),
         {:ok, output_dir} <- resolve_required_path(args, "output_dir", ctx),
         {:ok, chunk_size} <- optional_pos_int(args, "chunk_size", 1),
         {:ok, docs} <- PaperForge.split(input_path, chunk_size: chunk_size),
         :ok <- File.mkdir_p(output_dir),
         {:ok, files} <- write_split_documents(docs, output_dir) do
      {:ok, %{operation: "split", files: files, count: length(files)}}
    end
  end

  defp dispatch_edit("extract_pages", args, ctx) do
    with {:ok, input_path} <- resolve_required_path(args, "input_path", ctx),
         {:ok, output_path} <- resolve_required_path(args, "output_path", ctx),
         {:ok, pages} <- parse_required_pages(args),
         {:ok, doc} <- PaperForge.open(input_path, maybe_password_opt(args)),
         {:ok, extracted} <- Interoperability.import_pages(doc, pages),
         {:ok, bytes} <- write_document(extracted, output_path) do
      {:ok,
       %{
         operation: "extract_pages",
         path: output_path,
         bytes: bytes,
         pages: Inspection.page_count(extracted)
       }}
    end
  end

  defp dispatch_edit("overlay", args, ctx) do
    with {:ok, input_path} <- resolve_required_path(args, "input_path", ctx),
         {:ok, overlay_path} <- resolve_required_path(args, "overlay_path", ctx),
         {:ok, output_path} <- resolve_required_path(args, "output_path", ctx),
         {:ok, opts} <- build_overlay_options(args),
         {:ok, doc} <- PaperForge.overlay(input_path, overlay_path, opts),
         {:ok, bytes} <- write_document(doc, output_path) do
      {:ok, %{operation: "overlay", path: output_path, bytes: bytes}}
    end
  end

  defp dispatch_edit("stamp", args, ctx) do
    with {:ok, input_path} <- resolve_required_path(args, "input_path", ctx),
         {:ok, text} <- require_string(args, "text"),
         {:ok, output_path} <- resolve_required_path(args, "output_path", ctx),
         {:ok, opts} <- build_stamp_options(args),
         {:ok, doc} <- Editor.stamp_pages(input_path, text, opts),
         {:ok, bytes} <- write_document(doc, output_path) do
      {:ok, %{operation: "stamp", path: output_path, bytes: bytes}}
    end
  end

  defp dispatch_edit("watermark", args, ctx) do
    with {:ok, input_path} <- resolve_required_path(args, "input_path", ctx),
         {:ok, text} <- require_string(args, "text"),
         {:ok, output_path} <- resolve_required_path(args, "output_path", ctx),
         {:ok, opts} <- build_watermark_options(args),
         {:ok, doc} <- PaperForge.open(input_path, maybe_password_opt(args)),
         watermarked = Transformation.add_watermark(doc, text, opts),
         {:ok, bytes} <- write_document(watermarked, output_path) do
      {:ok, %{operation: "watermark", path: output_path, bytes: bytes}}
    end
  end

  defp dispatch_edit("page_numbers", args, ctx) do
    with {:ok, input_path} <- resolve_required_path(args, "input_path", ctx),
         {:ok, output_path} <- resolve_required_path(args, "output_path", ctx),
         {:ok, opts} <- build_stamp_options(args),
         {:ok, doc} <- Editor.add_page_numbers(input_path, opts),
         {:ok, bytes} <- write_document(doc, output_path) do
      {:ok, %{operation: "page_numbers", path: output_path, bytes: bytes}}
    end
  end

  defp dispatch_edit("bates_numbers", args, ctx) do
    with {:ok, input_path} <- resolve_required_path(args, "input_path", ctx),
         {:ok, prefix} <- require_string(args, "prefix"),
         {:ok, output_path} <- resolve_required_path(args, "output_path", ctx),
         {:ok, opts} <- build_bates_options(args),
         {:ok, doc} <- Editor.add_bates_numbers(input_path, prefix, opts),
         {:ok, bytes} <- write_document(doc, output_path) do
      {:ok, %{operation: "bates_numbers", path: output_path, bytes: bytes}}
    end
  end

  defp dispatch_edit("n_up", args, ctx) do
    with {:ok, input_path} <- resolve_required_path(args, "input_path", ctx),
         {:ok, output_path} <- resolve_required_path(args, "output_path", ctx),
         {:ok, n} <- parse_nup_layout(Map.get(args, "n", 2)),
         {:ok, opts} <- build_nup_options(args),
         {:ok, doc} <- Editor.n_up(input_path, n, opts),
         {:ok, bytes} <- write_document(doc, output_path) do
      {:ok,
       %{
         operation: "n_up",
         path: output_path,
         bytes: bytes,
         pages: Inspection.page_count(doc)
       }}
    end
  end

  defp dispatch_edit("optimize", args, ctx) do
    with {:ok, input_path} <- resolve_required_path(args, "input_path", ctx),
         {:ok, output_path} <- resolve_required_path(args, "output_path", ctx),
         opts = build_optimize_options(args),
         {:ok, doc, report} <- Editor.optimize_with_report(input_path, opts),
         {:ok, bytes} <- write_document(doc, output_path) do
      {:ok, %{operation: "optimize", path: output_path, bytes: bytes, report: report}}
    end
  end

  defp dispatch_edit("scrub_metadata", args, ctx) do
    with {:ok, input_path} <- resolve_required_path(args, "input_path", ctx),
         {:ok, output_path} <- resolve_required_path(args, "output_path", ctx),
         {:ok, doc} <- Editor.scrub_metadata(input_path),
         {:ok, bytes} <- write_document(doc, output_path) do
      {:ok, %{operation: "scrub_metadata", path: output_path, bytes: bytes}}
    end
  end

  defp dispatch_edit("sanitize", args, ctx) do
    with {:ok, input_path} <- resolve_required_path(args, "input_path", ctx),
         {:ok, output_path} <- resolve_required_path(args, "output_path", ctx),
         opts = build_sanitize_options(args),
         {:ok, doc} <- Editor.sanitize(input_path, opts),
         {:ok, bytes} <- write_document(doc, output_path) do
      {:ok, %{operation: "sanitize", path: output_path, bytes: bytes}}
    end
  end

  defp dispatch_edit("redact", args, ctx) do
    with {:ok, input_path} <- resolve_required_path(args, "input_path", ctx),
         {:ok, output_path} <- resolve_required_path(args, "output_path", ctx),
         {:ok, opts} <- build_redact_options(args),
         {:ok, doc} <- PaperForge.redact(input_path, opts),
         {:ok, bytes} <- write_document(doc, output_path) do
      {:ok, %{operation: "redact", path: output_path, bytes: bytes}}
    end
  end

  defp dispatch_edit("repair", args, ctx) do
    with {:ok, input_path} <- resolve_required_path(args, "input_path", ctx),
         {:ok, output_path} <- resolve_required_path(args, "output_path", ctx),
         {:ok, repaired_bytes} <- Editor.repair(input_path, maybe_password_opt(args)),
         :ok <- write_binary(output_path, repaired_bytes) do
      {:ok, %{operation: "repair", path: output_path, bytes: byte_size(repaired_bytes)}}
    end
  end

  defp dispatch_edit("add_attachment", args, ctx) do
    with {:ok, input_path} <- resolve_required_path(args, "input_path", ctx),
         {:ok, output_path} <- resolve_required_path(args, "output_path", ctx),
         {:ok, attachment_path} <- resolve_required_path(args, "attachment_path", ctx),
         {:ok, data} <- read_file(attachment_path),
         filename = Map.get(args, "filename") || Path.basename(attachment_path),
         opts =
           []
           |> maybe_put_string(:mime_type, Map.get(args, "mime_type"))
           |> maybe_put_string(:description, Map.get(args, "description")),
         {:ok, pdf_bytes} <- Editor.add_attachment(input_path, filename, data, opts),
         :ok <- write_binary(output_path, pdf_bytes) do
      {:ok,
       %{
         operation: "add_attachment",
         path: output_path,
         filename: filename,
         bytes: byte_size(pdf_bytes)
       }}
    end
  end

  defp dispatch_edit("remove_attachments", args, ctx) do
    with {:ok, input_path} <- resolve_required_path(args, "input_path", ctx),
         {:ok, output_path} <- resolve_required_path(args, "output_path", ctx),
         opts = maybe_put_list([], :names, Map.get(args, "names")),
         {:ok, pdf_bytes} <- Editor.remove_attachments(input_path, opts),
         :ok <- write_binary(output_path, pdf_bytes) do
      {:ok, %{operation: "remove_attachments", path: output_path, bytes: byte_size(pdf_bytes)}}
    end
  end

  defp dispatch_edit("set_page_labels", args, ctx) do
    with {:ok, input_path} <- resolve_required_path(args, "input_path", ctx),
         {:ok, output_path} <- resolve_required_path(args, "output_path", ctx),
         {:ok, specs} <- parse_page_label_specs(Map.get(args, "labels")),
         {:ok, pdf_bytes} <- Editor.set_page_labels(input_path, specs),
         :ok <- write_binary(output_path, pdf_bytes) do
      {:ok, %{operation: "set_page_labels", path: output_path, bytes: byte_size(pdf_bytes)}}
    end
  end

  defp dispatch_edit("diff", args, ctx) do
    with {:ok, input_path} <- resolve_required_path(args, "input_path", ctx),
         {:ok, other_path} <- resolve_required_path(args, "other_path", ctx),
         {:ok, report} <- PaperForge.diff(input_path, other_path) do
      {:ok, %{operation: "diff", diff: report}}
    end
  end

  defp dispatch_edit(operation, _args, _ctx) do
    {:error, {:unsupported_edit_operation, operation}}
  end

  defp parse_reading_order_opt(args) do
    case optional_allowlisted(@reading_order_allowlist, args, "reading_order", :reading_order) do
      {:ok, nil} -> {:ok, []}
      {:ok, mode} -> {:ok, [reading_order: mode]}
      error -> error
    end
  end

  defp parse_page_label_specs(labels) when is_list(labels) and labels != [] do
    Enum.reduce_while(labels, {:ok, []}, fn entry, {:ok, acc} ->
      with true <- is_map(entry),
           page when is_integer(page) and page >= 1 <- Map.get(entry, "page"),
           {:ok, style} <-
             optional_allowlisted(@page_label_style_allowlist, entry, "style", :style) do
        opts =
          []
          |> maybe_put_atom(:style, style || :decimal)
          |> maybe_put_string(:prefix, Map.get(entry, "prefix"))
          |> maybe_put_int(:start, Map.get(entry, "start"))

        {:cont, {:ok, [{page, opts} | acc]}}
      else
        _ -> {:halt, {:error, :invalid_page_labels}}
      end
    end)
    |> case do
      {:ok, specs} -> {:ok, Enum.reverse(specs)}
      error -> error
    end
  end

  defp parse_page_label_specs(_), do: {:error, :invalid_page_labels}

  defp write_split_documents(docs, output_dir) do
    docs
    |> Enum.with_index(1)
    |> Enum.reduce_while({:ok, []}, fn {doc, idx}, {:ok, acc} ->
      suffix = idx |> Integer.to_string() |> String.pad_leading(3, "0")
      path = Path.join(output_dir, "part_#{suffix}.pdf")

      case write_document(doc, path) do
        {:ok, _bytes} -> {:cont, {:ok, [path | acc]}}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
    |> case do
      {:ok, paths} -> {:ok, Enum.reverse(paths)}
      error -> error
    end
  end

  defp build_overlay_options(args) do
    with {:ok, pos} <- optional_allowlisted(@layer_allowlist, args, "position", :position),
         {:ok, pages} <- optional_pages(args) do
      opts =
        []
        |> maybe_put_atom(:position, pos)
        |> maybe_put_int(:overlay_page, Map.get(args, "overlay_page"))
        |> maybe_put_pages(pages)

      {:ok, opts}
    end
  end

  defp build_stamp_options(args) do
    with {:ok, pos} <-
           optional_allowlisted(@stamp_position_allowlist, args, "position", :position),
         {:ok, layer} <- optional_allowlisted(@layer_allowlist, args, "layer", :layer),
         {:ok, pages} <- optional_pages(args) do
      opts =
        []
        |> maybe_put_atom(:position, pos)
        |> maybe_put_atom(:layer, layer)
        |> maybe_put_number(:angle, Map.get(args, "angle"))
        |> maybe_put_number(:opacity, Map.get(args, "opacity"))
        |> maybe_put_number(:size, Map.get(args, "size"))
        |> maybe_put_number(:margin, Map.get(args, "margin"))
        |> maybe_put_pages(pages)

      {:ok, opts}
    end
  end

  defp build_bates_options(args) do
    with {:ok, base} <- build_stamp_options(args) do
      opts =
        base
        |> maybe_put_int(:bates_start, Map.get(args, "bates_start"))
        |> maybe_put_int(:bates_digits, Map.get(args, "bates_digits"))

      {:ok, opts}
    end
  end

  defp build_watermark_options(args) do
    with {:ok, pos} <-
           optional_allowlisted(@watermark_position_allowlist, args, "position", :position),
         {:ok, layer} <- optional_allowlisted(@layer_allowlist, args, "layer", :layer),
         {:ok, pages} <- optional_pages(args) do
      opts =
        []
        |> maybe_put_atom(:position, pos)
        |> maybe_put_atom(:layer, layer)
        |> maybe_put_number(:angle, Map.get(args, "angle"))
        |> maybe_put_number(:opacity, Map.get(args, "opacity"))
        |> maybe_put_number(:size, Map.get(args, "size"))
        |> maybe_put_pages(pages)

      {:ok, opts}
    end
  end

  defp parse_nup_layout(n) when n in [2, 4, 6, 9], do: {:ok, n}
  defp parse_nup_layout(_other), do: {:error, :invalid_nup_layout}

  defp build_nup_options(args) do
    with {:ok, orientation} <-
           optional_allowlisted(@orientation_allowlist, args, "orientation", :orientation) do
      opts =
        []
        |> maybe_put_atom(:orientation, orientation)
        |> maybe_put_number(:margin, Map.get(args, "margin"))
        |> maybe_put_number(:gap, Map.get(args, "gap"))
        |> maybe_put_bool(:border, Map.get(args, "border"))

      {:ok, opts}
    end
  end

  defp build_optimize_options(args) do
    level = Map.get(args, "level", Map.get(args, "compression_level"))

    []
    |> maybe_put_int(:compression_level, level)
    |> maybe_put_bool(:deduplicate_streams, Map.get(args, "deduplicate_streams"))
    |> maybe_put_bool(:compress_streams, Map.get(args, "compress_streams"))
    |> maybe_put_bool(:remove_orphans, Map.get(args, "remove_orphans"))
  end

  defp build_sanitize_options(args) do
    []
    |> maybe_put_bool(:flatten_forms, Map.get(args, "flatten_forms"))
    |> maybe_put_bool(:remove_annotations, Map.get(args, "remove_annotations"))
    |> maybe_put_bool(:remove_attachments, Map.get(args, "remove_attachments"))
  end

  defp build_redact_options(args) do
    with {:ok, raw_patterns} <- require_string_list(args, "patterns"),
         {:ok, pages} <- optional_pages(args) do
      patterns =
        Enum.map(raw_patterns, fn item ->
          Map.get(@redact_preset_allowlist, item, item)
        end)

      opts =
        [patterns: patterns]
        |> maybe_put_string(:replacement, Map.get(args, "replacement"))
        |> maybe_put_bool(:scrub_metadata, Map.get(args, "scrub_metadata"))
        |> maybe_put_pages(pages)

      {:ok, opts}
    end
  end

  # --- Signing & Compliance Helpers ---

  defp build_sign_options(args, ctx) do
    with {:ok, certificate} <- resolve_sign_certificate(args, ctx),
         {:ok, alg} <- optional_allowlisted(@alg_allowlist, args, "alg", :alg),
         {:ok, rect} <- parse_optional_rect(Map.get(args, "rect")) do
      opts =
        [provider: OTP, certificate: certificate]
        |> maybe_put_atom(:alg, alg)
        |> maybe_put_string(:reason, Map.get(args, "reason"))
        |> maybe_put_string(:location, Map.get(args, "location"))
        |> maybe_put_bool(:visible, Map.get(args, "visible"))
        |> maybe_put_list(:rect, rect)
        |> maybe_put_int(:page, Map.get(args, "page"))
        |> maybe_put_bool(:multiple, Map.get(args, "multiple"))

      {:ok, opts}
    end
  end

  defp resolve_sign_certificate(args, ctx) do
    case {Map.get(args, "p12_path"), Map.get(args, "key_path"), Map.get(args, "cert_path")} do
      {p12_path, _, _} when is_binary(p12_path) and byte_size(p12_path) > 0 ->
        with {:ok, resolved_p12} <- resolve_path(p12_path, ctx) do
          p12_opts = maybe_put_string([], :password, Map.get(args, "p12_password"))
          {:ok, {:pkcs12, resolved_p12, p12_opts}}
        end

      {_, key_path, cert_path}
      when is_binary(key_path) and byte_size(key_path) > 0 and is_binary(cert_path) and
             byte_size(cert_path) > 0 ->
        with {:ok, resolved_key} <- resolve_path(key_path, ctx),
             {:ok, resolved_cert} <- resolve_path(cert_path, ctx) do
          {:ok, {:pkcs8, key_path: resolved_key, cert_path: resolved_cert}}
        end

      _ ->
        {:error, :missing_certificate_credentials}
    end
  end

  defp parse_optional_rect(nil), do: {:ok, nil}

  defp parse_optional_rect([x0, y0, x1, y1] = rect)
       when is_number(x0) and is_number(y0) and is_number(x1) and is_number(y1) do
    {:ok, rect}
  end

  defp parse_optional_rect(_other), do: {:error, :invalid_rect}

  defp build_verify_options(args, ctx) do
    base = maybe_password_opt(args)

    case Map.get(args, "trust_store_paths") do
      nil ->
        {:ok, base}

      paths when is_list(paths) ->
        with {:ok, resolved} <- resolve_path_list(paths, ctx),
             {:ok, binaries} <- read_files(resolved) do
          {:ok, [{:trust_store, binaries} | base]}
        end

      _other ->
        {:error, :invalid_trust_store_paths}
    end
  end

  defp apply_compliance_profile("pdf_a_3b", doc, args, _ctx) do
    opts =
      [profile: :pdf_a_3b]
      |> maybe_put_string(:title, Map.get(args, "title"))
      |> maybe_put_string(:author, Map.get(args, "author"))
      |> maybe_put_string(:lang, Map.get(args, "lang"))

    {:ok, Compliance.prepare_pdf_a(doc, opts)}
  end

  defp apply_compliance_profile("pdf_ua_1", doc, args, _ctx) do
    opts =
      []
      |> maybe_put_string(:title, Map.get(args, "title"))
      |> maybe_put_string(:author, Map.get(args, "author"))
      |> maybe_put_string(:lang, Map.get(args, "lang"))

    {:ok, PaperForge.prepare_pdf_ua(doc, opts)}
  end

  defp apply_compliance_profile("factur_x", doc, args, ctx) do
    with {:ok, xml} <- resolve_text_or_path(args, "xml", "xml_path", ctx),
         {:ok, level} <-
           optional_allowlisted(
             @factur_x_level_allowlist,
             args,
             "conformance_level",
             :conformance_level
           ) do
      opts =
        []
        |> maybe_put_atom(:conformance_level, level)
        |> maybe_put_string(:title, Map.get(args, "title"))
        |> maybe_put_string(:author, Map.get(args, "author"))
        |> maybe_put_string(:lang, Map.get(args, "lang"))

      {:ok, PaperForge.factur_x(doc, xml, opts)}
    end
  end

  defp apply_compliance_profile(profile, _doc, _args, _ctx) do
    {:error, {:unsupported_compliance_profile, profile}}
  end

  # --- Path & File Safety Helpers ---

  defp resolve_required_path(args, key, ctx) do
    with {:ok, raw} <- require_string(args, key) do
      resolve_path(raw, ctx)
    end
  end

  defp resolve_optional_path(args, key, ctx) do
    case Map.get(args, key) do
      nil -> {:ok, nil}
      raw when is_binary(raw) and byte_size(raw) > 0 -> resolve_path(raw, ctx)
      _other -> {:error, {:invalid_path, key}}
    end
  end

  defp resolve_required_paths(args, key, ctx) do
    with {:ok, list} <- require_string_list(args, key) do
      resolve_path_list(list, ctx)
    end
  end

  defp resolve_path_list(paths, ctx) do
    paths
    |> Enum.reduce_while({:ok, []}, fn raw, {:ok, acc} ->
      case resolve_path(raw, ctx) do
        {:ok, resolved} -> {:cont, {:ok, [resolved | acc]}}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
    |> case do
      {:ok, resolved} -> {:ok, Enum.reverse(resolved)}
      error -> error
    end
  end

  defp resolve_path(path, %{workspace_root: nil}) when is_binary(path) and byte_size(path) > 0 do
    {:ok, Path.expand(path)}
  end

  defp resolve_path(path, %{workspace_root: root})
       when is_binary(path) and byte_size(path) > 0 and is_binary(root) do
    expanded = Path.expand(path, root)

    if expanded == root or String.starts_with?(expanded, root <> "/") do
      {:ok, expanded}
    else
      {:error, {:path_outside_workspace, path}}
    end
  end

  defp resolve_path(path, _ctx), do: {:error, {:invalid_path, path}}

  defp resolve_text_or_path(args, text_key, path_key, ctx) do
    case {Map.get(args, text_key), Map.get(args, path_key)} do
      {text, _} when is_binary(text) and byte_size(text) > 0 ->
        {:ok, text}

      {_, path} when is_binary(path) and byte_size(path) > 0 ->
        with {:ok, resolved} <- resolve_path(path, ctx) do
          read_file(resolved)
        end

      _ ->
        {:error, {:missing_required_field, "#{text_key} or #{path_key}"}}
    end
  end

  defp read_file(path) do
    case File.read(path) do
      {:ok, content} -> {:ok, content}
      {:error, reason} -> {:error, {:file_read_error, path, reason}}
    end
  end

  defp read_files(paths) do
    paths
    |> Enum.reduce_while({:ok, []}, fn path, {:ok, acc} ->
      case read_file(path) do
        {:ok, bytes} -> {:cont, {:ok, [bytes | acc]}}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
    |> case do
      {:ok, list} -> {:ok, Enum.reverse(list)}
      error -> error
    end
  end

  defp write_document(doc, output_path) do
    with :ok <- File.mkdir_p(Path.dirname(output_path)),
         :ok <- PaperForge.write(doc, output_path),
         {:ok, %{size: bytes}} <- File.stat(output_path) do
      {:ok, bytes}
    end
  end

  defp write_binary(output_path, binary) do
    with :ok <- File.mkdir_p(Path.dirname(output_path)) do
      File.write(output_path, binary)
    end
  end

  # --- Argument Validation Helpers ---

  defp require_string(args, key) do
    case Map.get(args, key) do
      val when is_binary(val) and byte_size(val) > 0 -> {:ok, val}
      _ -> {:error, {:missing_or_invalid_string, key}}
    end
  end

  defp require_map(args, key) do
    case Map.get(args, key) do
      val when is_map(val) -> {:ok, val}
      _ -> {:error, {:missing_or_invalid_object, key}}
    end
  end

  defp optional_map(args, key, default) do
    case Map.get(args, key, default) do
      val when is_map(val) -> {:ok, val}
      _ -> {:error, {:invalid_object, key}}
    end
  end

  defp require_string_list(args, key) do
    case Map.get(args, key) do
      list when is_list(list) and list != [] ->
        if Enum.all?(list, &(is_binary(&1) and byte_size(&1) > 0)) do
          {:ok, list}
        else
          {:error, {:invalid_string_list, key}}
        end

      _ ->
        {:error, {:missing_or_invalid_list, key}}
    end
  end

  defp optional_pos_int(args, key, default) do
    case Map.get(args, key, default) do
      n when is_integer(n) and n > 0 -> {:ok, n}
      _ -> {:error, {:invalid_positive_integer, key}}
    end
  end

  defp parse_required_pages(args) do
    case Map.get(args, "pages") do
      list when is_list(list) and list != [] ->
        if Enum.all?(list, &(is_integer(&1) and &1 > 0)) do
          {:ok, list}
        else
          {:error, :invalid_pages}
        end

      _ ->
        {:error, :missing_or_invalid_pages}
    end
  end

  defp optional_pages(args) do
    case Map.get(args, "pages") do
      nil ->
        {:ok, nil}

      "all" ->
        {:ok, :all}

      list when is_list(list) and list != [] ->
        if Enum.all?(list, &(is_integer(&1) and &1 > 0)) do
          {:ok, list}
        else
          {:error, :invalid_pages}
        end

      _ ->
        {:error, :invalid_pages}
    end
  end

  defp fetch_allowlisted(map, value, field) do
    case Map.fetch(map, value) do
      {:ok, atom} -> {:ok, atom}
      :error -> {:error, {:invalid_value, field, value}}
    end
  end

  defp optional_allowlisted(map, args, key, field) do
    case Map.get(args, key) do
      nil -> {:ok, nil}
      val when is_binary(val) -> fetch_allowlisted(map, val, field)
      val -> {:error, {:invalid_value, field, val}}
    end
  end

  defp maybe_password_opt(args) do
    maybe_put_string([], :password, Map.get(args, "password"))
  end

  defp maybe_put_string(opts, key, val) when is_binary(val) and byte_size(val) > 0,
    do: Keyword.put(opts, key, val)

  defp maybe_put_string(opts, _key, _val), do: opts

  defp maybe_put_bool(opts, key, val) when is_boolean(val), do: Keyword.put(opts, key, val)
  defp maybe_put_bool(opts, _key, _val), do: opts

  defp maybe_put_int(opts, key, val) when is_integer(val), do: Keyword.put(opts, key, val)
  defp maybe_put_int(opts, _key, _val), do: opts

  defp maybe_put_number(opts, key, val) when is_number(val), do: Keyword.put(opts, key, val)
  defp maybe_put_number(opts, _key, _val), do: opts

  defp maybe_put_atom(opts, key, val) when is_atom(val) and not is_nil(val),
    do: Keyword.put(opts, key, val)

  defp maybe_put_atom(opts, _key, _val), do: opts

  defp maybe_put_list(opts, key, val) when is_list(val), do: Keyword.put(opts, key, val)
  defp maybe_put_list(opts, _key, _val), do: opts

  defp maybe_put_pages(opts, nil), do: opts
  defp maybe_put_pages(opts, pages), do: Keyword.put(opts, :pages, pages)

  # --- JSON-RPC & Serialization Helpers ---

  defp jsonrpc_result(id, result) do
    %{"jsonrpc" => "2.0", "id" => id, "result" => result}
  end

  defp jsonrpc_error(id, code, message) do
    %{
      "jsonrpc" => "2.0",
      "id" => id,
      "error" => %{"code" => code, "message" => message}
    }
  end

  defp json_safe(value) when is_nil(value) or is_boolean(value) or is_number(value), do: value
  defp json_safe(value) when is_atom(value), do: Atom.to_string(value)

  defp json_safe(value) when is_binary(value) do
    if String.valid?(value), do: value, else: Base.encode64(value)
  end

  defp json_safe(%MapSet{} = set) do
    set |> MapSet.to_list() |> Enum.map(&json_safe/1)
  end

  defp json_safe(%{__struct__: _} = struct) do
    struct |> Map.from_struct() |> json_safe()
  end

  defp json_safe(map) when is_map(map) do
    Map.new(map, fn {key, value} -> {json_key(key), json_safe(value)} end)
  end

  defp json_safe(list) when is_list(list) do
    Enum.map(list, &json_safe/1)
  end

  defp json_safe(tuple) when is_tuple(tuple) do
    tuple |> Tuple.to_list() |> Enum.map(&json_safe/1)
  end

  defp json_safe(other), do: inspect(other)

  defp json_key(key) when is_binary(key), do: key
  defp json_key(key) when is_atom(key), do: Atom.to_string(key)
  defp json_key(key), do: inspect(key)

  defp format_error(reason) when is_binary(reason), do: reason
  defp format_error(reason), do: inspect(reason)

  # --- MCP Tool Schemas ---

  @doc """
  Returns the static list of MCP tool definitions with JSON Schemas.
  """
  @spec tool_definitions() :: [map()]
  def tool_definitions do
    [
      tool_schema(
        "list_capabilities",
        "Returns a structured JSON catalog of PaperForge v1.8.0 features, built-in themes, templates, CSS Paged Media support, editing operations, and compliance profiles.",
        %{},
        []
      ),
      tool_schema(
        "render_html",
        "Compiles modern HTML + CSS (CSS Grid, Flexbox, @page, counters, @font-face) into a deterministic PDF file.",
        %{
          "html" => %{"type" => "string", "description" => "HTML document source"},
          "output_path" => %{"type" => "string", "description" => "Destination PDF path"},
          "css" => %{"type" => "string", "description" => "Optional external CSS stylesheet"},
          "css_px_ratio" => %{
            "type" => "number",
            "description" => "px-to-pt conversion ratio (default 0.75 for 96 DPI; 1.0 for 1:1)"
          },
          "font_base_dir" => %{
            "type" => "string",
            "description" => "Base directory for local @font-face files"
          },
          "auto_tag" => %{"type" => "boolean", "description" => "Apply PDF/UA-1 structural tags"},
          "compress" => %{"type" => "boolean", "description" => "Enable Flate compression"},
          "compression_level" => %{
            "type" => "integer",
            "minimum" => 0,
            "maximum" => 9,
            "description" => "Zlib compression level 0..9"
          }
        },
        ["html", "output_path"]
      ),
      tool_schema(
        "render_template",
        "Renders a built-in PaperForge executive template (invoice, receipt, statement, report) with a selected theme.",
        %{
          "template" => %{
            "type" => "string",
            "enum" => ["invoice", "receipt", "statement", "report"]
          },
          "params" => %{"type" => "object", "description" => "Template data parameters"},
          "theme" => %{
            "type" => "string",
            "enum" => ["minimal", "corporate", "editorial", "modern", "dark"]
          },
          "output_path" => %{"type" => "string"},
          "compress" => %{"type" => "boolean"},
          "auto_tag" => %{"type" => "boolean"}
        },
        ["template", "params", "output_path"]
      ),
      tool_schema(
        "render_declarative",
        "Renders a declarative .paperforge JSON template (inline source or file path) with data to a PDF.",
        %{
          "source" => %{"type" => "string", "description" => "Inline .paperforge JSON string"},
          "source_path" => %{"type" => "string", "description" => "Path to .paperforge file"},
          "data" => %{"type" => "object", "description" => "Template binding data"},
          "theme" => %{
            "type" => "string",
            "enum" => ["minimal", "corporate", "editorial", "modern", "dark"]
          },
          "output_path" => %{"type" => "string"}
        },
        ["output_path"]
      ),
      tool_schema(
        "render_cfdi",
        "Parses a Mexican SAT CFDI 4.0 XML invoice and renders its official printable PDF representation with SAT QR URL.",
        %{
          "xml" => %{"type" => "string", "description" => "Raw CFDI 4.0 XML string"},
          "xml_path" => %{"type" => "string", "description" => "Path to CFDI 4.0 XML file"},
          "output_path" => %{"type" => "string"},
          "theme" => %{
            "type" => "string",
            "enum" => ["minimal", "corporate", "editorial", "modern", "dark"]
          },
          "compress" => %{"type" => "boolean"}
        },
        ["output_path"]
      ),
      tool_schema(
        "audit_pdf",
        "Audits a PDF file returning page geometry, fonts, image DPI preflight, security risk flags, and optimization hints.",
        %{
          "path" => %{"type" => "string", "description" => "Path to PDF file"},
          "password" => %{
            "type" => "string",
            "description" => "Optional password for encrypted PDF"
          }
        },
        ["path"]
      ),
      tool_schema(
        "extract_pdf",
        "Extracts text, positioned layout spans, structured Markdown, single-pass structured document intelligence, tables, fonts, page labels, metadata, links, embedded attachments, or search matches from a PDF.",
        %{
          "path" => %{"type" => "string"},
          "mode" => %{
            "type" => "string",
            "enum" => [
              "text",
              "layout",
              "markdown",
              "structured",
              "tables",
              "fonts",
              "page_labels",
              "metadata",
              "links",
              "attachments",
              "search"
            ]
          },
          "reading_order" => %{
            "type" => "string",
            "enum" => ["auto", "columns", "layout", "stream"],
            "description" => "Multi-column XY-Cut reading order mode (default auto)"
          },
          "query" => %{"type" => "string", "description" => "Search query when mode is search"},
          "password" => %{"type" => "string"},
          "concurrency" => %{
            "description" => "Parallel page extraction workers (positive integer or \"auto\")"
          }
        },
        ["path", "mode"]
      ),
      tool_schema(
        "edit_pdf",
        "Unified PDF editing tool supporting merge, split, extract_pages, overlay, stamp, watermark, page_numbers, bates_numbers, n_up, optimize, scrub_metadata, sanitize, redact, repair, add_attachment, remove_attachments, set_page_labels, and diff.",
        %{
          "operation" => %{
            "type" => "string",
            "enum" => [
              "merge",
              "split",
              "extract_pages",
              "overlay",
              "stamp",
              "watermark",
              "page_numbers",
              "bates_numbers",
              "n_up",
              "optimize",
              "scrub_metadata",
              "sanitize",
              "redact",
              "repair",
              "add_attachment",
              "remove_attachments",
              "set_page_labels",
              "diff"
            ]
          },
          "input_path" => %{"type" => "string"},
          "input_paths" => %{"type" => "array", "items" => %{"type" => "string"}},
          "output_path" => %{"type" => "string"},
          "output_dir" => %{"type" => "string"},
          "overlay_path" => %{"type" => "string"},
          "other_path" => %{"type" => "string"},
          "attachment_path" => %{"type" => "string"},
          "filename" => %{"type" => "string"},
          "mime_type" => %{"type" => "string"},
          "description" => %{"type" => "string"},
          "names" => %{"type" => "array", "items" => %{"type" => "string"}},
          "labels" => %{"type" => "array", "items" => %{"type" => "object"}},
          "text" => %{"type" => "string"},
          "prefix" => %{"type" => "string"},
          "position" => %{"type" => "string"},
          "layer" => %{"type" => "string", "enum" => ["foreground", "background"]},
          "angle" => %{"type" => "number"},
          "opacity" => %{"type" => "number"},
          "size" => %{"type" => "number"},
          "margin" => %{"type" => "number"},
          "pages" => %{"description" => "List of 1-based page numbers or \"all\""},
          "chunk_size" => %{"type" => "integer", "minimum" => 1},
          "n" => %{"type" => "integer", "enum" => [2, 4, 6, 9]},
          "level" => %{"type" => "integer", "minimum" => 0, "maximum" => 9},
          "patterns" => %{"type" => "array", "items" => %{"type" => "string"}},
          "replacement" => %{"type" => "string"},
          "scrub_metadata" => %{"type" => "boolean"},
          "flatten_forms" => %{"type" => "boolean"},
          "remove_annotations" => %{"type" => "boolean"},
          "remove_attachments" => %{"type" => "boolean"}
        },
        ["operation"]
      ),
      tool_schema(
        "sign_pdf",
        "Signs a PDF incrementally using pure-OTP PAdES (PKCS#8 key+cert PEM or PKCS#12 bundle).",
        %{
          "input_path" => %{"type" => "string"},
          "output_path" => %{"type" => "string"},
          "key_path" => %{"type" => "string"},
          "cert_path" => %{"type" => "string"},
          "p12_path" => %{"type" => "string"},
          "p12_password" => %{"type" => "string"},
          "alg" => %{
            "type" => "string",
            "enum" => [
              "RS256",
              "RS384",
              "RS512",
              "PS256",
              "PS384",
              "PS512",
              "ES256",
              "ES384",
              "ES512"
            ]
          },
          "reason" => %{"type" => "string"},
          "location" => %{"type" => "string"},
          "visible" => %{"type" => "boolean"},
          "rect" => %{
            "type" => "array",
            "items" => %{"type" => "number"},
            "minItems" => 4,
            "maxItems" => 4
          },
          "page" => %{"type" => "integer", "minimum" => 1},
          "multiple" => %{"type" => "boolean"}
        },
        ["input_path", "output_path"]
      ),
      tool_schema(
        "verify_signatures",
        "Cryptographically verifies all PAdES / PKCS#7 digital signatures in a PDF file.",
        %{
          "path" => %{"type" => "string"},
          "trust_store_paths" => %{
            "type" => "array",
            "items" => %{"type" => "string"},
            "description" => "Optional CA certificate PEM/DER file paths for trust validation"
          },
          "password" => %{"type" => "string"}
        },
        ["path"]
      ),
      tool_schema(
        "prepare_compliance",
        "Prepares and validates a PDF for PDF/A-3b, PDF/UA-1, or Factur-X / ZUGFeRD compliance.",
        %{
          "profile" => %{
            "type" => "string",
            "enum" => ["pdf_a_3b", "pdf_ua_1", "factur_x"]
          },
          "input_path" => %{"type" => "string"},
          "output_path" => %{"type" => "string"},
          "title" => %{"type" => "string"},
          "author" => %{"type" => "string"},
          "lang" => %{"type" => "string"},
          "xml" => %{"type" => "string", "description" => "Factur-X XML payload"},
          "xml_path" => %{"type" => "string", "description" => "Path to Factur-X XML file"},
          "conformance_level" => %{
            "type" => "string",
            "enum" => ["minimum", "basic_wl", "basic", "en16931", "extended"]
          }
        },
        ["profile", "input_path", "output_path"]
      )
    ]
  end

  defp tool_schema(name, description, properties, required) do
    %{
      "name" => name,
      "description" => description,
      "inputSchema" => %{
        "type" => "object",
        "properties" => properties,
        "required" => required,
        "additionalProperties" => false
      }
    }
  end
end
