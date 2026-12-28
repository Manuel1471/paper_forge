defmodule PaperForge.Release18ThemeComponentsTest do
  use ExUnit.Case, async: true

  alias PaperForge.{Color, Flow, Theme}
  alias PaperForge.Layout.Components

  describe "PaperForge.Theme presets and safe lookup" do
    test "lists all five built-in presets" do
      assert Theme.presets() == [:minimal, :corporate, :editorial, :modern, :dark]
    end

    test "fetches every preset by atom and string name" do
      for preset <- Theme.presets() do
        assert {:ok, %Theme{name: ^preset} = from_atom} = Theme.get(preset)
        assert {:ok, %Theme{name: ^preset} = from_string} = Theme.get(Atom.to_string(preset))
        assert from_atom == from_string
        assert Theme.get!(preset) == from_atom
        assert Theme.get!(Atom.to_string(preset)) == from_atom
      end
    end

    test "rejects unknown themes without creating atoms" do
      unique = "nonexistent_theme_#{System.unique_integer([:positive])}"
      assert {:error, :unknown_theme} = Theme.get(unique)
      assert {:error, :unknown_theme} = Theme.get(:does_not_exist)
      assert {:error, :unknown_theme} = Theme.get(123)

      assert_raise ArgumentError, fn ->
        String.to_existing_atom(unique)
      end

      assert_raise ArgumentError, fn ->
        Theme.get!(unique)
      end
    end

    test "preset identities match design intent" do
      editorial = Theme.get!(:editorial)
      assert editorial.typography.body_font == :times_roman
      assert editorial.typography.heading_font == :times_bold

      dark = Theme.get!(:dark)
      assert dark.page[:background_color] != nil
      assert dark.colors.text != Color.black()
    end
  end

  describe "PaperForge.Theme.new/1 and extend/2" do
    test "creates a new theme from keyword or map" do
      accent = Color.rgb255(10, 120, 90)
      from_kw = Theme.new(name: :brand, colors: %{primary: accent})
      from_map = Theme.new(%{"name" => :brand, "colors" => %{primary: accent}})

      assert from_kw.name == :brand
      assert from_kw.colors.primary == accent
      assert from_kw.colors.text == Theme.get!(:minimal).colors.text
      assert from_map == from_kw
    end

    test "deep-merges overrides in extend/2" do
      custom_primary = Color.rgb255(200, 40, 60)

      extended =
        Theme.extend(:corporate,
          colors: %{primary: custom_primary},
          radii: %{card: 10},
          table: [padding: 12]
        )

      corporate = Theme.get!(:corporate)
      assert extended.name == :corporate
      assert extended.colors.primary == custom_primary
      assert extended.colors.secondary == corporate.colors.secondary
      assert extended.radii.card == 10
      assert extended.radii.badge == corporate.radii.badge
      assert extended.table[:padding] == 12
      assert extended.table[:header_fill_color] == corporate.table[:header_fill_color]
    end
  end

  describe "PaperForge.Theme option helpers" do
    test "provides color lookup with fallback and Flow option helpers" do
      theme = Theme.get!(:modern)
      fallback = Color.rgb255(1, 2, 3)

      assert Theme.color(theme, :primary) == theme.colors.primary
      assert Theme.color(theme, :missing_token, fallback) == fallback

      h1 = Theme.heading_options(theme, 1)
      h6 = Theme.heading_options(theme, 6)
      assert h1[:level] == 1
      assert h6[:level] == 6
      assert h1[:size] > h6[:size]
      assert h1[:font] == theme.typography.heading_font

      p_opts = Theme.paragraph_options(theme)
      assert p_opts[:font] == theme.typography.body_font
      assert p_opts[:color] == theme.colors.text

      t_opts = Theme.table_options(theme)
      assert t_opts[:header_font] == theme.typography.heading_font

      c_opts = Theme.chart_options(theme)
      assert c_opts[:colors] == theme.chart_palette

      assert Theme.page_options(theme) == theme.page
    end
  end

  describe "PaperForge.Layout.Components builders and validation" do
    test "validates callout variants, badge variants, and divider styles" do
      assert_raise ArgumentError, fn ->
        Components.callout(Flow.new(), "Oops", variant: :invalid)
      end

      assert_raise ArgumentError, fn ->
        Components.badge(Flow.new(), "Oops", variant: :invalid)
      end

      assert_raise ArgumentError, fn ->
        Components.divider(Flow.new(), style: :wavy)
      end

      assert_raise ArgumentError, fn ->
        Components.kpi_card(Flow.new(), "Rev", "$10", delta: "+5%", trend: :sideways)
      end
    end

    test "renders all components to a deterministic PDF binary with expected text" do
      theme = Theme.get!(:modern)

      build_doc = fn ->
        PaperForge.new(compress: false)
        |> PaperForge.flow(fn flow ->
          flow
          |> Flow.heading("Executive Summary", Theme.heading_options(theme, 1))
          |> Flow.paragraph("Quarterly overview.", Theme.paragraph_options(theme))
          |> Components.row([gap: 12], fn r ->
            r
            |> Components.kpi_card("Revenue", "$1.24M",
              delta: "+14.2%",
              trend: :up,
              subtitle: "vs last quarter",
              theme: theme
            )
            |> Components.kpi_card("Churn", "1.8%",
              delta: "-0.4%",
              trend: :down,
              subtitle: "monthly rate",
              theme: theme
            )
          end)
          |> Components.callout("All systems operational.",
            variant: :success,
            title: "Status Update",
            theme: theme
          )
          |> Components.callout(
            fn inner ->
              Flow.paragraph(
                inner,
                "Custom nested callout content.",
                Theme.paragraph_options(theme)
              )
            end,
            variant: :warning,
            title: "Heads Up",
            theme: theme
          )
          |> Components.badge("ACTIVE", variant: :info, theme: theme)
          |> Components.progress_bar(72, label: "Goal Completion", theme: theme)
          |> Components.progress_bar(140, label: "Clamped High", show_percent: true, theme: theme)
          |> Components.progress_bar(-15, label: "Clamped Low", show_percent: true, theme: theme)
          |> Components.divider(label: "Milestones", style: :dashed, theme: theme)
          |> Components.divider(style: :dotted, theme: theme)
          |> Components.timeline(
            [
              %{date: "2026-01", title: "Kickoff", description: "Project scope finalized."},
              %{date: "2026-03", title: "Launch", description: "General availability release."}
            ],
            theme: theme
          )
          |> Components.box([padding: 10, border_width: 0.5], fn b ->
            Components.column(b, [gap: 4], fn c ->
              Flow.paragraph(c, "Nested column item", Theme.paragraph_options(theme))
            end)
          end)
          |> Flow.table(["Metric", "Value"], [["Users", "42,000"]], Theme.table_options(theme))
          |> Flow.chart([{"Q1", 10}, {"Q2", 20}], Theme.chart_options(theme))
        end)
      end

      pdf_one = build_doc.() |> PaperForge.to_binary()
      pdf_two = build_doc.() |> PaperForge.to_binary()

      assert is_binary(pdf_one)
      assert String.starts_with?(pdf_one, "%PDF-")
      assert pdf_one == pdf_two

      assert pdf_one =~ "Executive Summary"
      assert pdf_one =~ "Revenue"
      assert pdf_one =~ "$1.24M"
      assert pdf_one =~ "+14.2%"
      assert pdf_one =~ "Status Update"
      assert pdf_one =~ "All systems operational."
      assert pdf_one =~ "ACTIVE"
      assert pdf_one =~ "Goal Completion"
      assert pdf_one =~ "72%"
      assert pdf_one =~ "100%"
      assert pdf_one =~ "0%"
      assert pdf_one =~ "Milestones"
      assert pdf_one =~ "Kickoff"
      assert pdf_one =~ "General availability release."
      assert pdf_one =~ "Nested column item"
    end
  end
end
