defmodule PaperForge.Release18DeclarativeV2Test do
  use ExUnit.Case, async: true

  alias PaperForge.Declarative
  alias PaperForge.Declarative.Expression

  describe "expression pipe formatters" do
    test "formats currency with default USD and custom currency codes" do
      lookup = fn map, key -> Map.get(map, key) end
      ctx = %{"total" => 1234.5, "neg" => -9876.54, "whole" => 1000}

      assert Expression.resolve_interpolation("total | currency", ctx, lookup) == "$1,234.50"
      assert Expression.resolve_interpolation("total | currency:EUR", ctx, lookup) == "€1,234.50"
      assert Expression.resolve_interpolation("total | currency:GBP", ctx, lookup) == "£1,234.50"
      assert Expression.resolve_interpolation("neg | currency", ctx, lookup) == "-$9,876.54"
      assert Expression.resolve_interpolation("whole | currency:JPY", ctx, lookup) == "¥1,000.00"
    end

    test "formats numbers with thousands separators and optional decimals" do
      lookup = fn map, key -> Map.get(map, key) end
      ctx = %{"int" => 1_234_567, "float" => 1234.567, "neg" => -42_000}

      assert Expression.resolve_interpolation("int | number", ctx, lookup) == "1,234,567"
      assert Expression.resolve_interpolation("int | number:2", ctx, lookup) == "1,234,567.00"
      assert Expression.resolve_interpolation("float | number:2", ctx, lookup) == "1,234.57"
      assert Expression.resolve_interpolation("float | number:0", ctx, lookup) == "1,235"
      assert Expression.resolve_interpolation("neg | number", ctx, lookup) == "-42,000"
    end

    test "formats percent for both ratios and percentage numbers" do
      lookup = fn map, key -> Map.get(map, key) end
      ctx = %{"ratio" => 0.425, "pct" => 42.5, "whole" => 100, "zero" => 0}

      assert Expression.resolve_interpolation("ratio | percent", ctx, lookup) == "42.5%"
      assert Expression.resolve_interpolation("pct | percent", ctx, lookup) == "42.5%"
      assert Expression.resolve_interpolation("whole | percent", ctx, lookup) == "100%"
      assert Expression.resolve_interpolation("zero | percent", ctx, lookup) == "0%"
      assert Expression.resolve_interpolation("ratio | percent:2", ctx, lookup) == "42.50%"
    end

    test "formats upper, lower, capitalize, and default with chaining" do
      lookup = fn map, key -> Map.get(map, key) end
      ctx = %{"name" => "paperForge", "empty" => "", "missing" => nil, "zero" => 0}

      assert Expression.resolve_interpolation("name | upper", ctx, lookup) == "PAPERFORGE"
      assert Expression.resolve_interpolation("name | lower", ctx, lookup) == "paperforge"
      assert Expression.resolve_interpolation("name | capitalize", ctx, lookup) == "Paperforge"
      assert Expression.resolve_interpolation("empty | default:N/A", ctx, lookup) == "N/A"
      assert Expression.resolve_interpolation("missing | default:N/A", ctx, lookup) == "N/A"
      assert Expression.resolve_interpolation("zero | default:N/A", ctx, lookup) == 0

      assert Expression.resolve_interpolation(
               "missing | default:anonymous | upper",
               ctx,
               lookup
             ) == "ANONYMOUS"

      assert Expression.resolve_interpolation(
               "missing | default:0 | currency",
               ctx,
               lookup
             ) == "$0.00"
    end

    test "rejects unknown filters without creating dynamic atoms" do
      lookup = fn map, key -> Map.get(map, key) end

      assert_raise ArgumentError, ~r/unknown expression filter/, fn ->
        Expression.resolve_interpolation(
          "name | nonexistent_filter_v18_check",
          %{"name" => "ok"},
          lookup
        )
      end

      assert_raise ArgumentError, fn ->
        String.to_existing_atom("nonexistent_filter_v18_check")
      end
    end

    test "works inside declarative template interpolation" do
      template = %{
        "version" => "1",
        "blocks" => [
          %{
            "type" => "paragraph",
            "text" =>
              "Total: {{ total | currency:EUR }} ({{ rate | percent }}) - {{ owner | default:Unassigned | upper }}"
          }
        ]
      }

      assert {:ok, compiled} =
               Declarative.compile(template, %{"total" => 1234.56, "rate" => 0.425})

      [block] = Enum.reverse(compiled.flow.blocks)
      assert block.content == "Total: €1,234.56 (42.5%) - UNASSIGNED"
    end
  end

  describe "top-level theme support" do
    test "applies built-in theme presets and renders PDF" do
      for theme_name <- ~w(minimal corporate editorial modern dark) do
        template = %{
          "version" => "1",
          "theme" => theme_name,
          "blocks" => [
            %{"type" => "heading", "text" => "Report", "options" => %{"level" => 1}},
            %{"type" => "paragraph", "text" => "Body copy"}
          ]
        }

        assert {:ok, document, _report} = Declarative.render(template)
        pdf = PaperForge.to_binary(document)
        assert String.starts_with?(pdf, "%PDF-")
      end
    end

    test "returns error for unknown theme without creating atoms" do
      unknown_theme = "nonexistent_theme_v18_#{System.unique_integer([:positive])}"

      template = %{
        "version" => "1",
        "theme" => unknown_theme,
        "blocks" => [%{"type" => "paragraph", "text" => "Hi"}]
      }

      assert {:error, [%{code: :invalid_theme}]} = Declarative.compile(template)

      assert_raise ArgumentError, fn ->
        String.to_existing_atom(unknown_theme)
      end
    end
  end

  describe "v1.8.0 layout components" do
    test "compiles and renders callout, kpi_card, progress_bar, divider, and timeline" do
      template = %{
        "version" => "1",
        "theme" => "corporate",
        "blocks" => [
          %{
            "type" => "callout",
            "text" => "Revenue grew {{ growth | percent }}",
            "variant" => "success",
            "options" => %{"title" => "Heads up"}
          },
          %{
            "type" => "kpi_card",
            "options" => %{
              "label" => "ARR",
              "value" => "{{ arr | currency }}",
              "delta" => "+18.4%",
              "trend" => "up",
              "subtitle" => "vs last quarter"
            }
          },
          %{
            "type" => "progress_bar",
            "content" => 72,
            "options" => %{
              "label" => "Q4 Target",
              "show_percent" => true,
              "color" => "#2563EB",
              "height" => 10
            }
          },
          %{
            "type" => "divider",
            "options" => %{
              "label" => "Milestones",
              "style" => "dashed",
              "color" => "#94A3B8",
              "width" => 1
            }
          },
          %{
            "type" => "timeline",
            "entries" => [
              %{"date" => "2026-01", "title" => "Kickoff", "description" => "Started project"},
              %{"date" => "2026-06", "title" => "Launch", "description" => "Shipped v1.8.0"}
            ]
          }
        ]
      }

      assert {:ok, document, _report} =
               Declarative.render(template, %{"growth" => 0.184, "arr" => 125_000})

      pdf = PaperForge.to_binary(document)
      assert String.starts_with?(pdf, "%PDF-")
    end
  end

  describe "v1.8.0 block options" do
    test "supports table striped and stripe_color" do
      template = %{
        "version" => "1",
        "blocks" => [
          %{
            "type" => "table",
            "columns" => ["Item", "Amount"],
            "rows" => [["A", "$10"], ["B", "$20"], ["C", "$30"]],
            "options" => %{"striped" => true, "stripe_color" => "#F1F5F9"}
          }
        ]
      }

      assert {:ok, compiled} = Declarative.compile(template)
      [table_block] = compiled.flow.blocks
      assert Keyword.get(table_block.options, :striped) == true
      assert %PaperForge.Color{} = Keyword.get(table_block.options, :stripe_color)

      assert {:ok, document, _report} = Declarative.render(template)
      pdf = PaperForge.to_binary(document)
      assert String.starts_with?(pdf, "%PDF-")
    end

    test "exposes new chart types, annotations, value_formatter, and theme" do
      for chart_type <- ~w(stacked_bar stacked_horizontal_bar sparkline) do
        template = %{
          "version" => "1",
          "blocks" => [
            %{
              "type" => "chart",
              "content" => [["Q1", 10], ["Q2", 25], ["Q3", 40]],
              "options" => %{
                "chart_type" => chart_type,
                "value_formatter" => "currency",
                "theme" => "modern",
                "annotations" => [%{"x" => "Q2", "label" => "Target"}]
              }
            }
          ]
        }

        assert {:ok, compiled} = Declarative.compile(template)
        [chart_block] = compiled.flow.blocks

        assert Keyword.get(chart_block.options, :chart_type) ==
                 String.to_existing_atom(chart_type)

        assert Keyword.get(chart_block.options, :value_formatter) == :currency
        assert is_list(Keyword.get(chart_block.options, :annotations))
      end
    end

    test "supports visual box model options on box, row, column, and block_grid" do
      template = %{
        "version" => "1",
        "blocks" => [
          %{
            "type" => "box",
            "options" => %{
              "padding_x" => 12,
              "padding_y" => 8,
              "padding_top" => 10,
              "padding_right" => 14,
              "padding_bottom" => 10,
              "padding_left" => 14,
              "margin_top" => 6,
              "margin_bottom" => 6,
              "border_style" => "dashed",
              "border_color" => "#334155",
              "border_width" => 1,
              "shadow" => %{"dx" => 2, "dy" => 2, "color" => "#000000", "opacity" => 0.15},
              "opacity" => 0.95
            },
            "blocks" => [
              %{
                "type" => "row",
                "options" => %{"justify" => "space_between", "gap" => 8},
                "blocks" => [
                  %{"type" => "paragraph", "text" => "Left"},
                  %{"type" => "paragraph", "text" => "Right"}
                ]
              }
            ]
          }
        ]
      }

      assert {:ok, compiled} = Declarative.compile(template)
      [box_block] = compiled.flow.blocks
      assert Keyword.get(box_block.options, :padding_top) == 10
      assert Keyword.get(box_block.options, :margin_bottom) == 6
      assert Keyword.get(box_block.options, :border_style) == :dashed
      assert Keyword.get(box_block.options, :opacity) == 0.95
      assert %{dx: 2, dy: 2, opacity: 0.15} = Keyword.get(box_block.options, :shadow)

      assert {:ok, document, _report} = Declarative.render(template)
      pdf = PaperForge.to_binary(document)
      assert String.starts_with?(pdf, "%PDF-")
    end

    test "supports rich_text inline span formatting options" do
      template = %{
        "version" => "1",
        "blocks" => [
          %{
            "type" => "rich_text",
            "content" => [
              %{
                "text" => "Bold",
                "options" => %{
                  "bold" => true,
                  "italic" => true,
                  "underline" => true,
                  "strikethrough" => true,
                  "background" => "#FEF08A",
                  "href" => "https://example.com"
                }
              },
              %{"text" => "2", "superscript" => true},
              %{"text" => "O", "subscript" => true}
            ]
          }
        ]
      }

      assert {:ok, compiled} = Declarative.compile(template)
      [rich_block] = compiled.flow.blocks

      [%{text: _t1, options: opts1}, %{text: _t2, options: opts2}, %{text: _t3, options: opts3}] =
        rich_block.content

      assert Keyword.get(opts1, :weight) == :bold
      assert Keyword.get(opts1, :style) == :italic
      assert Keyword.get(opts1, :underline) == true
      assert Keyword.get(opts1, :strikethrough) == true
      assert %PaperForge.Color{} = Keyword.get(opts1, :background)
      assert Keyword.get(opts1, :href) == "https://example.com"
      assert Keyword.get(opts2, :superscript) == true
      assert Keyword.get(opts3, :subscript) == true

      assert {:ok, document, _report} = Declarative.render(template)
      pdf = PaperForge.to_binary(document)
      assert String.starts_with?(pdf, "%PDF-")
    end
  end

  describe "JSON schema" do
    test "priv/paperforge.schema.json parses cleanly and documents v1.8.0 features" do
      schema = "priv/paperforge.schema.json" |> File.read!() |> Jason.decode!()

      assert schema["properties"]["theme"]["anyOf"]
             |> Enum.any?(&(&1["enum"] == ~w(minimal corporate editorial modern dark)))

      assert "stacked_bar" in schema["$defs"]["chartOptions"]["properties"]["chart_type"]["enum"]
      assert "sparkline" in schema["$defs"]["chartOptions"]["properties"]["chart_type"]["enum"]
      assert schema["$defs"]["tableOptions"]["properties"]["striped"]["type"] == "boolean"
      assert schema["$defs"]["visualContainerOptions"]["properties"]["justify"]["enum"] != nil
      assert schema["$defs"]["textOptions"]["properties"]["superscript"]["type"] == "boolean"
    end
  end
end
