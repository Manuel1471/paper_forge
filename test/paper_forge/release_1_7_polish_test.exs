defmodule PaperForge.Release17PolishTest do
  use ExUnit.Case, async: true

  alias PaperForge.PDF.Inspection

  alias PaperForge.{AcroForm, Chart, Declarative, Page}

  describe "declarative .paperforge literal dollar signs" do
    test "passes through standalone $, $842M, and escaped \\$colors.navy while rejecting unknown dotted tokens" do
      source = %{
        "version" => "1",
        "document" => %{"compress" => false},
        "design_system" => %{
          "tokens" => %{
            "colors" => %{
              "navy" => "#1B365D"
            }
          }
        },
        "blocks" => [
          %{
            "type" => "chart",
            "content" => [["Q1", 40], ["Q2", 60]],
            "options" => %{
              "chart_type" => "donut",
              "width" => 260,
              "height" => 180,
              "value_prefix" => "$",
              "center_value" => "$842M",
              "center_label" => "\\$colors.navy",
              "color" => "$colors.navy"
            }
          }
        ]
      }

      assert {:ok, compiled} = Declarative.compile(source)
      [chart_block] = compiled.flow.blocks
      assert chart_block.options[:value_prefix] == "$"
      assert chart_block.options[:center_value] == "$842M"
      assert chart_block.options[:center_label] == "$colors.navy"
      assert chart_block.options[:color] == PaperForge.Color.rgb255(0x1B, 0x36, 0x5D)

      assert {:ok, document, _report} = Declarative.render(source)
      [%{text: text}] = Inspection.extract_text(document)
      assert text =~ "$842M"
      assert text =~ "$colors.navy"

      invalid_source = %{
        "version" => "1",
        "design_system" => %{"tokens" => %{"colors" => %{"navy" => "#1B365D"}}},
        "blocks" => [
          %{
            "type" => "paragraph",
            "text" => "Hello",
            "options" => %{"color" => "$colors.missing"}
          }
        ]
      }

      assert {:error, errors} = Declarative.compile(invalid_source)

      assert Enum.any?(
               errors,
               &String.contains?(&1.message, "unknown design token $colors.missing")
             )
    end
  end

  describe "horizontal_bar auto-width Y-axis labels" do
    test "renders long category labels without ellipsis truncation when chart width allows" do
      series = [
        {"Gulf Storage Hub", 84},
        {"Andean High-Alt", 67},
        {"Nordic Grid", 52}
      ]

      document =
        PaperForge.new(compress: false)
        |> PaperForge.add_page([origin: :top_left], fn page ->
          Chart.render(page, series,
            chart_type: :horizontal_bar,
            x: 40,
            y: 40,
            width: 500,
            height: 200
          )
        end)

      [%{text: text}] = Inspection.extract_text(document)
      assert text =~ "Gulf Storage Hub"
      assert text =~ "Andean High-Alt"
      assert text =~ "Nordic Grid"
      refute text =~ "…"
    end
  end

  describe "AcroForm checkbox and radio group integrated labels" do
    test "renders checkbox and radio option labels onto the page content stream" do
      document =
        PaperForge.new(compress: false)
        |> PaperForge.add_page(fn page ->
          Page.text(page, "Preferences", x: 72, y: 740, font: :helvetica_bold, size: 14)
        end)
        |> AcroForm.add_field(1, :checkbox, "accept_terms",
          rect: [72, 700, 86, 714],
          value: true,
          label: "Accept terms"
        )
        |> AcroForm.add_radio_group(
          "risk_profile",
          [
            [page: 1, rect: [72, 660, 86, 674], value: "stable", label: "Stable"],
            [page: 1, rect: [180, 660, 194, 674], value: "growth", label: "Growth"]
          ],
          value: "stable"
        )

      [%{text: text}] = Inspection.extract_text(document)

      assert text =~ "Preferences"
      assert text =~ "Accept terms"
      assert text =~ "Stable"
      assert text =~ "Growth"

      assert AcroForm.export_data(document) == %{
               "accept_terms" => "Yes",
               "risk_profile" => "stable"
             }
    end

    test "remains backward compatible when :label is omitted" do
      document =
        PaperForge.new(compress: false)
        |> PaperForge.add_page(fn page -> page end)
        |> AcroForm.add_field(1, :checkbox, "plain_check", rect: [72, 700, 86, 714], value: false)
        |> AcroForm.add_radio_group(
          "plain_radio",
          [[page: 1, rect: [72, 660, 86, 674], value: "a"]],
          value: "a"
        )

      [%{text: text}] = Inspection.extract_text(document)
      assert String.trim(text) == ""
    end
  end

  describe "declarative .paperforge v1.7.0 typography options" do
    test "compiles and renders line_breaking, hyphenate, direction, and kerning options" do
      source = %{
        "version" => "1",
        "document" => %{"compress" => false},
        "blocks" => [
          %{
            "type" => "paragraph",
            "text" =>
              "La internacionalizacion tipografica mejora la distribucion de lineas en documentos extensos.",
            "options" => %{
              "line_breaking" => "knuth_plass",
              "hyphenate" => "es",
              "direction" => "auto",
              "kerning" => true,
              "align" => "justify",
              "size" => 11
            }
          }
        ]
      }

      assert {:ok, compiled} = Declarative.compile(source)
      [paragraph_block] = compiled.flow.blocks
      assert paragraph_block.options[:line_breaking] == :knuth_plass
      assert paragraph_block.options[:hyphenate] == :es
      assert paragraph_block.options[:direction] == :auto
      assert paragraph_block.options[:kerning] == true

      assert {:ok, document, _report} = Declarative.render(source)
      pdf = PaperForge.to_binary(document)
      assert String.starts_with?(pdf, "%PDF-")
      assert String.ends_with?(pdf, "%%EOF\n")

      [%{text: text}] = Inspection.extract_text(document)
      assert text =~ "tipografica"
    end
  end
end
