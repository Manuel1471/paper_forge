defmodule Mix.Tasks.PaperForge.Render do
  use Mix.Task

  alias PaperForge.Declarative
  alias PaperForge.Declarative.LocationMap
  alias PaperForge.Declarative.Registry

  @shortdoc "Renders a declarative .paperforge template to a PDF file"

  @moduledoc """
  Renders a declarative `.paperforge` template to a PDF file.

      mix paper_forge.render template.paperforge --output report.pdf
      mix paper_forge.render template.paperforge -o report.pdf --data data.json --root templates/ --theme dark --cache

  Options:

    * `-o`, `--output PATH` - output PDF file path (required)
    * `-d`, `--data PATH` - optional JSON data file path
    * `--root PATH` - allowed root for template imports and local resources
    * `--theme NAME` - optional design-system theme override
    * `--cache` - enable bounded compiled-template caching
  """

  @impl Mix.Task
  def run(arguments) do
    Mix.Task.run("app.start")

    {options, template_path, output_path} = parse_arguments!(arguments)
    {data, data_options} = read_data!(options[:data])
    root = Keyword.get(options, :root, Path.dirname(Path.expand(template_path)))
    render_options = build_render_options(root, options, data_options)

    render_and_write!(template_path, data, output_path, root, render_options)
  end

  defp render_and_write!(template_path, data, output_path, root, render_options) do
    with {:ok, template} <- Declarative.load(template_path, root: root),
         {:ok, report} <- Declarative.write(template, data, output_path, render_options) do
      Mix.shell().info("Rendered #{output_path} (#{report.pages} pages)")
    else
      {:error, errors} when is_list(errors) ->
        Enum.each(errors, &Mix.shell().error(format_error(&1)))
        Mix.raise(".paperforge render failed")

      {:error, reason} ->
        Mix.raise("Cannot render PDF: #{inspect(reason)}")
    end
  rescue
    exception in [ArgumentError, File.Error] ->
      Mix.raise("Cannot render PDF: #{Exception.message(exception)}")
  end

  defp parse_arguments!(arguments) do
    {options, positional, invalid} =
      OptionParser.parse(arguments,
        strict: [
          output: :string,
          data: :string,
          root: :string,
          theme: :string,
          cache: :boolean
        ],
        aliases: [o: :output, d: :data]
      )

    if invalid != [], do: Mix.raise("invalid options: #{inspect(invalid)}")

    template_path =
      case positional do
        [path] ->
          path

        _ ->
          Mix.raise(
            "usage: mix paper_forge.render TEMPLATE --output OUTPUT.pdf [--data DATA.json] [--root PATH] [--theme THEME] [--cache]"
          )
      end

    output_path =
      case Keyword.get(options, :output) do
        value when is_binary(value) and value != "" -> value
        _ -> Mix.raise("missing required --output (-o) option")
      end

    {options, template_path, output_path}
  end

  defp read_data!(nil), do: {%{}, []}

  defp read_data!(path) do
    case File.read(path) do
      {:ok, source} ->
        decode_data!(source, path)

      {:error, reason} ->
        Mix.raise("cannot read data JSON #{path}: #{:file.format_error(reason)}")
    end
  end

  defp decode_data!(source, path) do
    expanded = Path.expand(path)

    case Jason.decode(source) do
      {:ok, data} when is_map(data) ->
        {data,
         [
           data_source: expanded,
           data_locations: LocationMap.build(source, expanded)
         ]}

      {:ok, _other} ->
        Mix.raise("data JSON root must be an object")

      {:error, reason} ->
        Mix.raise("invalid data JSON: #{Exception.message(reason)}")
    end
  end

  defp build_render_options(root, options, data_options) do
    [
      registry: Registry.new(resource_root: root),
      cache: Keyword.get(options, :cache, false)
    ] ++ theme_option(options[:theme]) ++ data_options
  end

  defp theme_option(nil), do: []
  defp theme_option(theme), do: [theme: theme]

  defp format_error(error) do
    location =
      [error.source, error.line, error.column]
      |> Enum.reject(&is_nil/1)
      |> Enum.join(":")

    prefix = if location == "", do: error.path, else: "#{location} #{error.path}"
    "#{prefix} [#{error.code}] #{error.message}"
  end
end
