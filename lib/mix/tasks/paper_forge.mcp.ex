defmodule Mix.Tasks.PaperForge.Mcp do
  use Mix.Task

  alias PaperForge.MCP.Server

  @shortdoc "Runs the PaperForge MCP (Model Context Protocol) stdio server for AI agents"

  @moduledoc """
  Starts the pure-Elixir PaperForge Model Context Protocol (MCP) server over
  newline-delimited JSON-RPC 2.0 stdio for AI coding agents (Claude Code,
  Cursor, Antigravity, Gemini CLI, Windsurf).

      mix paper_forge.mcp
      mix paper_forge.mcp --root /path/to/workspace

  ## Options

    * `--root DIR` - optional workspace directory; when provided, all file
      read and write paths are strictly confined within `DIR`.
  """

  @impl Mix.Task
  def run(args) do
    opts = parse_args!(args)
    silence_stdout_logging()
    Mix.Task.run("app.start")
    Server.serve_stdio(opts)
  end

  defp parse_args!(args) do
    {parsed, positional, invalid} = OptionParser.parse(args, strict: [root: :string])

    if invalid != [] do
      Mix.raise("invalid options: #{inspect(invalid)}")
    end

    if positional != [] do
      Mix.raise("unexpected arguments: #{inspect(positional)}")
    end

    case Keyword.get(parsed, :root) do
      nil ->
        []

      dir when is_binary(dir) and byte_size(dir) > 0 ->
        [workspace_root: Path.expand(dir)]

      _other ->
        Mix.raise("--root must be a non-empty directory path")
    end
  end

  defp silence_stdout_logging do
    Mix.shell(Mix.Shell.Quiet)
    Logger.configure(level: :error)

    case :logger.get_handler_config(:default) do
      {:ok, %{config: config}} when is_map(config) ->
        :logger.update_handler_config(:default, :config, Map.put(config, :type, :standard_error))

      _other ->
        :ok
    end
  end
end
