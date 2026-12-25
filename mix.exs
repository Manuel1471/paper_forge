defmodule PaperForge.MixProject do
  use Mix.Project

  @version "1.7.0"
  @source_url "https://github.com/Manuel1471/paper_forge"

  def project do
    [
      app: :paper_forge,
      version: @version,
      elixir: "~> 1.19",
      test_ignore_filters: [~r/test\/support\//],
      start_permanent: Mix.env() == :prod,
      deps: deps(),
      aliases: aliases(),
      description: description(),
      package: package(),
      name: "PaperForge",
      source_url: "https://github.com/Manuel1471/paper_forge",
      docs: docs()
    ]
  end

  def application do
    [
      extra_applications: [:logger, :crypto, :public_key, :xmerl]
    ]
  end

  def cli do
    [preferred_envs: ["test.fuzz": :test]]
  end

  defp aliases do
    [
      "test.fuzz": ["test --only fuzz"]
    ]
  end

  defp deps do
    [
      {:qiroex, "~> 1.0"},
      {:jason, "~> 1.4"},
      {:earmark_parser, "~> 1.4"},
      {:telemetry, "~> 1.3"},
      {:sign_core, "~> 0.1.4"},
      {:soft_signer, "~> 0.1.0"},
      {:stream_data, "~> 1.2", only: :test},
      {:credo, "~> 1.7", only: [:dev, :test], runtime: false},
      {:ex_doc, "~> 0.40", only: [:dev, :test], runtime: false}
    ]
  end

  defp description do
    """
    Document engineering for the BEAM. Build, secure, validate, and transform
    native PDF documents entirely in Elixir, with declarative templates,
    measured layout, interoperability, accessibility, and production rendering.
    """
  end

  defp package do
    [
      licenses: ["MIT"],
      links: %{
        "GitHub" => "https://github.com/Manuel1471/paper_forge",
        "Changelog" => "https://github.com/Manuel1471/paper_forge/blob/main/CHANGELOG.md"
      },
      files: [
        "lib",
        "priv",
        "docs",
        "examples",
        "skills",
        "mix.exs",
        "README.md",
        "usage-rules.md",
        "CHANGELOG.md",
        "CONTRIBUTING.md",
        "CODE_OF_CONDUCT.md",
        "BENCHMARKS.md",
        "DECLARATIVE.md",
        "VISUAL_BLOCKS.md",
        "PHOENIX.md",
        "MIGRATING.md",
        "INTEROPERABILITY.md",
        "INVOICING.md",
        "PRODUCTION.md",
        "LICENSE"
      ]
    ]
  end

  defp docs do
    [
      main: "readme",
      name: "PaperForge",
      source_ref: "v#{@version}",
      source_url: @source_url,
      assets: %{"docs" => "docs"},
      extras: [
        "README.md",
        "examples/ATLAS_REPORT.md",
        "CHANGELOG.md",
        "CONTRIBUTING.md",
        "CODE_OF_CONDUCT.md",
        "BENCHMARKS.md",
        "DECLARATIVE.md",
        "VISUAL_BLOCKS.md",
        "PHOENIX.md",
        "MIGRATING.md",
        "INTEROPERABILITY.md",
        "INVOICING.md",
        "PRODUCTION.md",
        "LICENSE"
      ]
    ]
  end
end
