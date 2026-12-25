defmodule PaperForge.Integrations.Oban do
  @moduledoc """
  Zero-dependency Oban worker helpers for background PDF generation.

  Builds safe, JSON-serializable Oban job arguments and executes rendering
  inside an Oban worker without requiring `:oban` as a compile-time dependency.

  ## Example

      defmodule MyApp.Workers.PdfWorker do
        use Oban.Worker, queue: :pdfs

        @impl Oban.Worker
        def perform(%Oban.Job{args: args}) do
          case PaperForge.Integrations.Oban.perform_render(args) do
            {:ok, _pdf_or_path} -> :ok
            {:error, reason} -> {:error, reason}
          end
        end
      end

      args = PaperForge.Integrations.Oban.job_args(:invoice, %{invoice_number: "INV-1"}, theme: :corporate)
  """

  alias PaperForge.Declarative
  alias PaperForge.Document
  alias PaperForge.Templates
  alias PaperForge.Theme

  @telemetry_event [:paperforge, :integrations, :oban, :render]

  @builtin_templates %{
    "invoice" => :invoice,
    "receipt" => :receipt,
    "statement" => :statement,
    "report" => :report,
    :invoice => :invoice,
    :receipt => :receipt,
    :statement => :statement,
    :report => :report
  }

  @option_key_allowlist %{
    "theme" => :theme,
    "compress" => :compress,
    "auto_tag" => :auto_tag,
    "output_path" => :output_path
  }

  @doc """
  Builds safe, JSON-serializable string-keyed Oban job arguments.

  Accepts a template name (atom or binary, including `.paperforge` file paths),
  a `params` map or keyword list, and optional `opts` (`:theme`, `:compress`,
  `:auto_tag`, `:output_path`, etc.).
  """
  @spec job_args(atom() | binary(), map() | keyword(), keyword() | map()) :: map()
  def job_args(template_name, params, opts \\ [])
      when (is_atom(template_name) or is_binary(template_name)) and
             (is_map(params) or is_list(params)) and
             (is_list(opts) or is_map(opts)) do
    %{
      "template" => normalize_template_name(template_name),
      "params" => to_json_safe(normalize_map(params)),
      "options" => to_json_safe(normalize_map(opts))
    }
  end

  @doc """
  Executes PDF rendering for an Oban job `args` map.

  Supports:
  - Built-in templates (`"invoice"`, `"receipt"`, `"statement"`, `"report"`) via
    an explicit allowlist (zero dynamic atom creation).
  - Declarative `.paperforge` template file paths.
  - Custom rendering via `render_fun:` in `opts` (`fn params -> %Document{} | {:ok, %Document{}} | {:ok, binary()} | {:error, term()} end`).

  When `:output_path` is provided in `opts` or `args["options"]`, writes the PDF
  to disk and returns `{:ok, output_path}`. Otherwise returns `{:ok, pdf_binary}`.

  Emits a `[:paperforge, :integrations, :oban, :render]` Telemetry event.
  """
  @spec perform_render(map(), keyword()) :: {:ok, binary()} | {:ok, Path.t()} | {:error, term()}
  def perform_render(args, opts \\ []) when is_map(args) and is_list(opts) do
    started_at = System.monotonic_time()
    template = fetch_arg(args, "template", :template)
    params = fetch_arg(args, "params", :params) || %{}
    raw_arg_opts = fetch_arg(args, "options", :options) || %{}

    with {:ok, merged_opts} <- merge_render_options(raw_arg_opts, opts),
         {:ok, rendered} <- execute_render(template, params, merged_opts),
         {:ok, output, output_kind, bytes} <- finalize_output(rendered, merged_opts) do
      emit_telemetry(started_at, bytes, template, output_kind, :ok)
      {:ok, output}
    else
      {:error, reason} ->
        emit_telemetry(started_at, 0, template, :error, :error)
        {:error, reason}
    end
  end

  # --- Private Helpers ---

  defp execute_render(template, params, opts) do
    case Keyword.get(opts, :render_fun) do
      fun when is_function(fun, 1) ->
        normalize_render_fun_result(fun.(params))

      fun when is_function(fun, 2) ->
        normalize_render_fun_result(fun.(params, opts))

      nil ->
        render_by_template(template, params, opts)

      other ->
        {:error, {:invalid_render_fun, other}}
    end
  rescue
    exception -> {:error, exception}
  end

  defp render_by_template(template, params, opts) do
    case Map.fetch(@builtin_templates, template) do
      {:ok, builtin} ->
        render_builtin(builtin, params, opts)

      :error ->
        render_declarative_or_unknown(template, params)
    end
  end

  defp render_builtin(builtin, params, opts) do
    template_opts = Keyword.take(opts, [:theme, :compress, :auto_tag])
    doc = apply(Templates, builtin, [params, template_opts])
    {:ok, doc}
  end

  defp render_declarative_or_unknown(path, params) when is_binary(path) do
    if String.ends_with?(path, ".paperforge") do
      render_declarative_file(path, params)
    else
      {:error, {:unknown_template, path}}
    end
  end

  defp render_declarative_or_unknown(other, _params) do
    {:error, {:unknown_template, other}}
  end

  defp render_declarative_file(path, params) do
    with {:ok, source} <- File.read(path),
         {:ok, %Document{} = doc, _report} <- Declarative.render(source, params) do
      {:ok, doc}
    end
  end

  defp normalize_render_fun_result(%Document{} = doc), do: {:ok, doc}
  defp normalize_render_fun_result({:ok, %Document{} = doc}), do: {:ok, doc}
  defp normalize_render_fun_result({:ok, bin}) when is_binary(bin), do: {:ok, bin}
  defp normalize_render_fun_result({:error, _reason} = error), do: error
  defp normalize_render_fun_result(other), do: {:error, {:invalid_render_result, other}}

  defp finalize_output(rendered, opts) do
    case Keyword.get(opts, :output_path) do
      path when is_binary(path) and byte_size(path) > 0 ->
        write_rendered(rendered, path)

      nil ->
        serialize_rendered(rendered)

      invalid ->
        {:error, {:invalid_output_path, invalid}}
    end
  end

  defp write_rendered(%Document{} = doc, path) do
    case PaperForge.write(doc, path) do
      :ok ->
        bytes = file_size(path)
        {:ok, path, :file, bytes}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp write_rendered(pdf_binary, path) when is_binary(pdf_binary) do
    case File.write(path, pdf_binary) do
      :ok -> {:ok, path, :file, byte_size(pdf_binary)}
      {:error, reason} -> {:error, reason}
    end
  end

  defp serialize_rendered(%Document{} = doc) do
    pdf = PaperForge.to_binary(doc)
    {:ok, pdf, :binary, byte_size(pdf)}
  end

  defp serialize_rendered(pdf_binary) when is_binary(pdf_binary) do
    {:ok, pdf_binary, :binary, byte_size(pdf_binary)}
  end

  defp merge_render_options(raw_arg_opts, caller_opts) do
    raw_arg_opts
    |> parse_arg_options()
    |> Keyword.merge(caller_opts)
    |> resolve_theme_option()
  end

  defp parse_arg_options(opts) when is_map(opts) do
    Enum.reduce(opts, [], fn
      {key, value}, acc when is_binary(key) ->
        case Map.fetch(@option_key_allowlist, key) do
          {:ok, atom_key} -> [{atom_key, value} | acc]
          :error -> acc
        end

      {key, value}, acc when key in [:theme, :compress, :auto_tag, :output_path] ->
        [{key, value} | acc]

      _other, acc ->
        acc
    end)
  end

  defp parse_arg_options(_other), do: []

  defp resolve_theme_option(opts) do
    case Keyword.fetch(opts, :theme) do
      :error ->
        {:ok, opts}

      {:ok, %Theme{}} ->
        {:ok, opts}

      {:ok, name} ->
        case Theme.get(name) do
          {:ok, theme} -> {:ok, Keyword.put(opts, :theme, theme)}
          {:error, :unknown_theme} -> {:error, {:unknown_theme, name}}
        end
    end
  end

  defp emit_telemetry(started_at, bytes, template, output_kind, status) do
    duration = System.monotonic_time() - started_at

    :telemetry.execute(
      @telemetry_event,
      %{duration: duration, bytes: bytes},
      %{template: template, output: output_kind, status: status}
    )
  end

  defp file_size(path) do
    case File.stat(path) do
      {:ok, %{size: size}} -> size
      _ -> 0
    end
  end

  defp fetch_arg(map, string_key, atom_key) do
    case Map.fetch(map, string_key) do
      {:ok, value} -> value
      :error -> Map.get(map, atom_key)
    end
  end

  defp normalize_template_name(name) when is_atom(name), do: Atom.to_string(name)
  defp normalize_template_name(name) when is_binary(name), do: name

  defp normalize_map(data) when is_map(data), do: data
  defp normalize_map(data) when is_list(data), do: Map.new(data)

  defp to_json_safe(value) when is_nil(value) or is_boolean(value) or is_number(value), do: value
  defp to_json_safe(value) when is_binary(value), do: value
  defp to_json_safe(value) when is_atom(value), do: Atom.to_string(value)
  defp to_json_safe(%_{} = struct), do: to_string(struct)

  defp to_json_safe(map) when is_map(map) do
    Map.new(map, fn {k, v} -> {to_string(k), to_json_safe(v)} end)
  end

  defp to_json_safe(list) when is_list(list) do
    if Keyword.keyword?(list) and list != [] do
      Map.new(list, fn {k, v} -> {Atom.to_string(k), to_json_safe(v)} end)
    else
      Enum.map(list, &to_json_safe/1)
    end
  end

  defp to_json_safe(tuple) when is_tuple(tuple) do
    tuple |> Tuple.to_list() |> Enum.map(&to_json_safe/1)
  end

  defp to_json_safe(other), do: inspect(other)
end

defmodule PaperForge.Integrations.LiveView do
  @moduledoc """
  Zero-dependency Phoenix LiveView preview helpers for inline PDF rendering.

  Provides base64 data URI encoding, timed preview payload construction for
  LiveView assigns, and clean HTML `<iframe>` attribute maps for HEEx templates
  without requiring `:phoenix_live_view` at compile time.
  """

  alias PaperForge.Document

  @data_uri_prefix "data:application/pdf;base64,"

  @doc """
  Converts a PDF binary or `%PaperForge.Document{}` into a base64
  `"data:application/pdf;base64,..."` URI suitable for inline `<iframe>` or
  `<object>` previews.
  """
  @spec data_uri(binary() | Document.t()) :: binary()
  def data_uri(%Document{} = document) do
    document |> PaperForge.to_binary() |> data_uri()
  end

  def data_uri(pdf_binary) when is_binary(pdf_binary) do
    @data_uri_prefix <> Base.encode64(pdf_binary)
  end

  @doc """
  Renders and measures a PDF preview payload ready for LiveView assigns.

  Accepts a `%PaperForge.Document{}` or a 0-arity builder function returning
  `%PaperForge.Document{}`, `{:ok, %PaperForge.Document{}}`, or `{:error, reason}`.

  Returns `{:ok, %{data_uri: binary(), bytes: non_neg_integer(), pages: pos_integer(), render_ms: float()}}`
  or `{:error, reason}`.
  """
  @spec render_preview(
          Document.t() | (-> Document.t() | {:ok, Document.t()} | {:error, term()}),
          keyword()
        ) ::
          {:ok,
           %{
             data_uri: binary(),
             bytes: non_neg_integer(),
             pages: pos_integer(),
             render_ms: float()
           }}
          | {:error, term()}
  def render_preview(doc_or_fun, opts \\ []) when is_list(opts) do
    started_us = System.monotonic_time(:microsecond)

    with {:ok, %Document{} = document} <- resolve_document(doc_or_fun) do
      pdf = PaperForge.to_binary(document, opts)
      elapsed_us = max(System.monotonic_time(:microsecond) - started_us, 0)

      {:ok,
       %{
         data_uri: data_uri(pdf),
         bytes: byte_size(pdf),
         pages: document_page_count(document),
         render_ms: Float.round(elapsed_us / 1_000, 3)
       }}
    end
  rescue
    exception -> {:error, exception}
  end

  @doc """
  Returns clean HTML attributes (`:src`, `:title`, `:width`, `:height`, `:style`)
  for embedding a PDF data URI in a LiveView HEEx `<iframe>`.

  ## Example

      attrs = PaperForge.Integrations.LiveView.iframe_attrs(preview.data_uri, height: "720px")
      # <iframe {@attrs}></iframe>
  """
  @spec iframe_attrs(binary(), keyword()) :: map()
  def iframe_attrs(uri, opts \\ []) when is_binary(uri) and is_list(opts) do
    %{
      src: uri,
      title: Keyword.get(opts, :title, "PDF Preview"),
      width: Keyword.get(opts, :width, "100%"),
      height: Keyword.get(opts, :height, "600px"),
      style: Keyword.get(opts, :style, "border: 1px solid #e2e8f0; border-radius: 6px;")
    }
  end

  # --- Private Helpers ---

  defp resolve_document(%Document{} = doc), do: {:ok, doc}

  defp resolve_document(fun) when is_function(fun, 0) do
    case fun.() do
      %Document{} = doc -> {:ok, doc}
      {:ok, %Document{} = doc} -> {:ok, doc}
      {:error, _reason} = error -> error
      other -> {:error, {:invalid_preview_document, other}}
    end
  end

  defp resolve_document(other), do: {:error, {:invalid_preview_document, other}}

  defp document_page_count(%Document{} = document) do
    pages_obj = Document.fetch_object!(document, document.pages_reference).value
    max(Map.get(pages_obj, "Count", 1), 1)
  end
end
