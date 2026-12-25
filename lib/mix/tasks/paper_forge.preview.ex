defmodule Mix.Tasks.PaperForge.Preview do
  use Mix.Task

  alias PaperForge.Declarative
  alias PaperForge.Declarative.{LocationMap, Registry}

  @shortdoc "Starts a live hot-reload HTTP preview server for a .paperforge template"

  @moduledoc """
  Starts a pure-OTP `:gen_tcp` live-reloading preview server for a `.paperforge` template.

      mix paper_forge.preview template.paperforge
      mix paper_forge.preview template.paperforge --port 4040 --host 127.0.0.1 --data data.json --root templates/ --theme dark

  Options:

    * `-p`, `--port PORT` - TCP port to bind (default `4040`)
    * `--host HOST` - bind host IP address (default `127.0.0.1`)
    * `-d`, `--data PATH` - optional JSON data file path
    * `--root PATH` - allowed root for template imports and local resources
    * `--theme NAME` - optional design-system theme override

  Endpoints:

    * `GET /` - minimal HTML5 preview shell with embedded PDF iframe and 400ms auto-reload
    * `GET /preview.pdf` - live-rendered PDF (`application/pdf`) or `422` HTML error page
    * `GET /status` - JSON status `{"version": "<mtime_hash>", "ok": true}`
  """

  @default_port 4040
  @default_host "127.0.0.1"
  @max_headers 64
  @recv_timeout_ms 5_000

  @impl Mix.Task
  def run(arguments) do
    Mix.Task.run("app.start")

    {options, template_path} = parse_arguments!(arguments)
    host = Keyword.get(options, :host, @default_host)

    case start_server(template_path, options) do
      {:ok, pid, port} ->
        Mix.shell().info(
          "PaperForge preview serving #{template_path} at http://#{host}:#{port}/ (Ctrl+C to stop)"
        )

        ref = Process.monitor(pid)

        receive do
          {:DOWN, ^ref, :process, ^pid, _reason} -> :ok
        end

      {:error, reason} ->
        Mix.raise("Cannot start preview server: #{inspect(reason)}")
    end
  end

  @doc """
  Renders a `.paperforge` template to PDF bytes without writing to disk.
  """
  @spec render_preview(Path.t(), keyword()) :: {:ok, binary(), map()} | {:error, term()}
  def render_preview(template_path, options \\ [])
      when is_binary(template_path) and is_list(options) do
    root = Keyword.get(options, :root) || Path.dirname(Path.expand(template_path))

    with {:ok, data, data_options} <- read_data(options[:data]),
         {:ok, template} <- Declarative.load(template_path, root: root),
         render_options = build_render_options(root, options, data_options),
         {:ok, document, report} <- Declarative.render(template, data, render_options) do
      {:ok, PaperForge.to_binary(document), report}
    end
  rescue
    exception in [ArgumentError, File.Error] ->
      {:error, Exception.message(exception)}
  end

  @doc """
  Computes a deterministic hash of the template (and optional data file) modification
  timestamps and sizes so the browser shell can detect edits and reload automatically.
  """
  @spec version_hash(Path.t(), keyword()) :: binary()
  def version_hash(template_path, options \\ []) when is_binary(template_path) do
    paths =
      [template_path, options[:data]]
      |> Enum.reject(&is_nil/1)

    fingerprint =
      Enum.map(paths, fn path ->
        case File.stat(path, time: :posix) do
          {:ok, %File.Stat{mtime: mtime, size: size}} -> {path, mtime, size}
          {:error, reason} -> {path, :error, reason}
        end
      end)

    :sha256
    |> :crypto.hash(:erlang.term_to_binary(fingerprint, [:deterministic]))
    |> Base.encode16(case: :lower)
    |> binary_part(0, 16)
  end

  @doc """
  Builds a complete HTTP/1.1 response binary for the given request path and preview config.

  Accepts `%{template_path: path, options: opts}` or `{template_path, opts}` as `config`.
  """
  @spec http_response(binary(), map() | {Path.t(), keyword()}) :: binary()
  def http_response(request_path, %{template_path: template_path} = config) do
    http_response(request_path, {template_path, Map.get(config, :options, [])})
  end

  def http_response(request_path, {template_path, options})
      when is_binary(request_path) and is_binary(template_path) and is_list(options) do
    case strip_query(request_path) do
      "/" ->
        build_http_response(
          "200 OK",
          "text/html; charset=utf-8",
          preview_shell_html(template_path)
        )

      "/status" ->
        payload =
          Jason.encode!(%{
            version: version_hash(template_path, options),
            ok: true
          })

        build_http_response("200 OK", "application/json; charset=utf-8", payload)

      "/preview.pdf" ->
        case render_preview(template_path, options) do
          {:ok, pdf_bytes, _report} ->
            build_http_response("200 OK", "application/pdf", pdf_bytes)

          {:error, reason} ->
            build_http_response(
              "422 Unprocessable Entity",
              "text/html; charset=utf-8",
              error_html(template_path, reason)
            )
        end

      _other ->
        build_http_response("404 Not Found", "text/plain; charset=utf-8", "Not Found")
    end
  end

  @doc """
  Starts a lightweight pure-OTP `:gen_tcp` HTTP/1.1 preview server.

  Pass `port: 0` to bind an ephemeral port (useful in tests). Returns `{:ok, pid, port}`.
  """
  @spec start_server(Path.t(), keyword()) :: {:ok, pid(), :inet.port_number()} | {:error, term()}
  def start_server(template_path, options \\ [])
      when is_binary(template_path) and is_list(options) do
    port = Keyword.get(options, :port, @default_port)
    host = Keyword.get(options, :host, @default_host)

    with {:ok, ip} <- parse_host(host),
         {:ok, listen_socket} <-
           :gen_tcp.listen(port, [
             :binary,
             packet: :http_bin,
             active: false,
             reuseaddr: true,
             ip: ip
           ]),
         {:ok, actual_port} <- :inet.port(listen_socket) do
      config = %{template_path: template_path, options: options}

      pid =
        spawn_link(fn ->
          accept_loop(listen_socket, config)
        end)

      :ok = :gen_tcp.controlling_process(listen_socket, pid)
      send(pid, :start_accept)
      {:ok, pid, actual_port}
    end
  end

  @doc """
  Stops a running preview server started by `start_server/2`.
  """
  @spec stop_server(pid()) :: :ok
  def stop_server(pid) when is_pid(pid) do
    if Process.alive?(pid) do
      ref = Process.monitor(pid)
      send(pid, :stop)

      receive do
        {:DOWN, ^ref, :process, ^pid, _reason} -> :ok
      after
        2_000 ->
          Process.exit(pid, :kill)
          :ok
      end
    else
      :ok
    end
  end

  # --- TCP Accept Loop ---

  defp accept_loop(listen_socket, config) do
    receive do
      :start_accept -> do_accept(listen_socket, config)
      :stop -> :gen_tcp.close(listen_socket)
    end
  end

  defp do_accept(listen_socket, config) do
    receive do
      :stop ->
        :gen_tcp.close(listen_socket)
    after
      0 ->
        case :gen_tcp.accept(listen_socket, 200) do
          {:ok, client_socket} ->
            pid = spawn(fn -> handle_client(client_socket, config) end)
            :ok = :gen_tcp.controlling_process(client_socket, pid)
            send(pid, :socket_ready)
            do_accept(listen_socket, config)

          {:error, :timeout} ->
            do_accept(listen_socket, config)

          {:error, :closed} ->
            :ok

          {:error, _reason} ->
            :gen_tcp.close(listen_socket)
        end
    end
  end

  defp handle_client(socket, config) do
    receive do
      :socket_ready ->
        serve_request(socket, config)
    after
      @recv_timeout_ms ->
        :gen_tcp.close(socket)
    end
  end

  defp serve_request(socket, config) do
    case read_request_path(socket) do
      {:ok, path} ->
        response = http_response(path, config)
        :gen_tcp.send(socket, response)

      :error ->
        :ok
    end
  after
    :gen_tcp.close(socket)
  end

  defp read_request_path(socket) do
    case :gen_tcp.recv(socket, 0, @recv_timeout_ms) do
      {:ok, {:http_request, _method, {:abs_path, path}, _version}} ->
        drain_headers(socket, 0)
        {:ok, path}

      _ ->
        :error
    end
  end

  defp drain_headers(_socket, count) when count >= @max_headers, do: :ok

  defp drain_headers(socket, count) do
    case :gen_tcp.recv(socket, 0, @recv_timeout_ms) do
      {:ok, :http_eoh} -> :ok
      {:ok, {:http_header, _, _, _, _}} -> drain_headers(socket, count + 1)
      _ -> :ok
    end
  end

  # --- HTTP & HTML Formatting ---

  defp strip_query(path) do
    case String.split(path, "?", parts: 2) do
      [clean | _] -> clean
      [] -> "/"
    end
  end

  defp build_http_response(status, content_type, body) when is_binary(body) do
    IO.iodata_to_binary([
      "HTTP/1.1 ",
      status,
      "\r\n",
      "Content-Type: ",
      content_type,
      "\r\n",
      "Content-Length: ",
      Integer.to_string(byte_size(body)),
      "\r\n",
      "Cache-Control: no-store\r\n",
      "Connection: close\r\n\r\n",
      body
    ])
  end

  defp preview_shell_html(template_path) do
    title = html_escape(Path.basename(template_path))

    """
    <!DOCTYPE html>
    <html lang="en">
    <head>
      <meta charset="utf-8" />
      <meta name="viewport" content="width=device-width, initial-scale=1" />
      <title>PaperForge Preview — #{title}</title>
      <style>
        html, body { margin: 0; padding: 0; height: 100%; font-family: system-ui, -apple-system, sans-serif; background: #111827; color: #f9fafb; }
        header { height: 40px; padding: 0 16px; display: flex; align-items: center; justify-content: space-between; background: #1f2937; border-bottom: 1px solid #374151; font-size: 13px; }
        #status { color: #34d399; font-weight: 600; }
        iframe { width: 100%; height: calc(100% - 41px); border: 0; background: #374151; }
      </style>
    </head>
    <body>
      <header>
        <span>PaperForge Live Preview: <strong>#{title}</strong></span>
        <span id="status">Watching</span>
      </header>
      <iframe id="preview" src="/preview.pdf"></iframe>
      <script>
        (function () {
          var currentVersion = null;
          var iframe = document.getElementById("preview");
          var statusEl = document.getElementById("status");
          function poll() {
            fetch("/status", { cache: "no-store" })
              .then(function (r) { return r.json(); })
              .then(function (data) {
                if (currentVersion === null) {
                  currentVersion = data.version;
                } else if (data.version !== currentVersion) {
                  currentVersion = data.version;
                  iframe.src = "/preview.pdf?v=" + encodeURIComponent(currentVersion);
                  statusEl.textContent = "Reloaded";
                }
              })
              .catch(function () {
                statusEl.textContent = "Disconnected";
              });
          }
          setInterval(poll, 400);
        })();
      </script>
    </body>
    </html>
    """
  end

  defp error_html(template_path, reason) do
    title = html_escape(Path.basename(template_path))
    details = reason |> format_error_reason() |> html_escape()

    """
    <!DOCTYPE html>
    <html lang="en">
    <head>
      <meta charset="utf-8" />
      <title>PaperForge Preview Error — #{title}</title>
      <style>
        body { font-family: ui-monospace, SFMono-Regular, Menlo, monospace; background: #1f2937; color: #fef2f2; padding: 24px; }
        h1 { color: #f87171; font-size: 18px; }
        pre { background: #111827; padding: 16px; border-radius: 6px; overflow-x: auto; white-space: pre-wrap; border: 1px solid #991b1b; }
      </style>
    </head>
    <body>
      <h1>Template Render Error: #{title}</h1>
      <pre>#{details}</pre>
    </body>
    </html>
    """
  end

  defp format_error_reason(errors) when is_list(errors) do
    Enum.map_join(errors, "\n", &format_single_error/1)
  end

  defp format_error_reason(reason) when is_binary(reason), do: reason
  defp format_error_reason(reason), do: inspect(reason)

  defp format_single_error(%{path: path, code: code, message: message} = error) do
    location =
      [Map.get(error, :source), Map.get(error, :line), Map.get(error, :column)]
      |> Enum.reject(&is_nil/1)
      |> Enum.join(":")

    prefix = if location == "", do: path, else: "#{location} #{path}"
    "#{prefix} [#{code}] #{message}"
  end

  defp format_single_error(other), do: inspect(other)

  defp html_escape(text) when is_binary(text) do
    text
    |> String.replace("&", "&amp;")
    |> String.replace("<", "&lt;")
    |> String.replace(">", "&gt;")
    |> String.replace("\"", "&quot;")
    |> String.replace("'", "&#39;")
  end

  # --- CLI Parsing & Data Loading ---

  defp parse_arguments!(arguments) do
    {options, positional, invalid} =
      OptionParser.parse(arguments,
        strict: [
          port: :integer,
          host: :string,
          data: :string,
          root: :string,
          theme: :string
        ],
        aliases: [p: :port, d: :data]
      )

    if invalid != [], do: Mix.raise("invalid options: #{inspect(invalid)}")

    template_path =
      case positional do
        [path] ->
          path

        _ ->
          Mix.raise(
            "usage: mix paper_forge.preview TEMPLATE [--port 4040] [--host 127.0.0.1] [--data DATA.json] [--root PATH] [--theme THEME]"
          )
      end

    port = Keyword.get(options, :port, @default_port)

    unless is_integer(port) and port >= 0 and port <= 65_535 do
      Mix.raise("invalid --port value: #{inspect(port)}")
    end

    {options, template_path}
  end

  defp parse_host(host) when is_binary(host) do
    case :inet.parse_address(String.to_charlist(host)) do
      {:ok, ip} -> {:ok, ip}
      {:error, _} -> {:error, {:invalid_host, host}}
    end
  end

  defp read_data(nil), do: {:ok, %{}, []}

  defp read_data(path) when is_binary(path) do
    case File.read(path) do
      {:ok, source} ->
        decode_data(source, path)

      {:error, reason} ->
        {:error, "cannot read data JSON #{path}: #{:file.format_error(reason)}"}
    end
  end

  defp decode_data(source, path) do
    expanded = Path.expand(path)

    case Jason.decode(source) do
      {:ok, data} when is_map(data) ->
        {:ok, data,
         [
           data_source: expanded,
           data_locations: LocationMap.build(source, expanded)
         ]}

      {:ok, _other} ->
        {:error, "data JSON root must be an object"}

      {:error, reason} ->
        {:error, "invalid data JSON: #{Exception.message(reason)}"}
    end
  end

  defp build_render_options(root, options, data_options) do
    [
      registry: Registry.new(resource_root: root),
      cache: false
    ] ++ theme_option(options[:theme]) ++ data_options
  end

  defp theme_option(nil), do: []
  defp theme_option(theme), do: [theme: theme]
end
