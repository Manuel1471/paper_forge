defmodule PaperForge.ChartTest do
  use ExUnit.Case, async: true
  alias PaperForge.{Chart, Color, Declarative, Page, TextMetrics}

  defp draw(series, options \\ []) do
    Chart.render(
      Page.new(origin: :top_left),
      series,
      Keyword.merge([x: 20, y: 30, width: 300, height: 200], options)
    )
  end

  defp bar_boxes(page) do
    Enum.flat_map(page.operations, fn
      {:rectangle, options} ->
        [options]

      {:path, segments, options} ->
        if options[:fill] and not options[:stroke] do
          [path_bbox(segments, options)]
        else
          []
        end

      _ ->
        []
    end)
  end

  defp path_bbox(segments, options) do
    coords =
      Enum.flat_map(segments, fn
        {:move_to, x, y} -> [{x, y}]
        {:line_to, x, y} -> [{x, y}]
        {:curve_to, _, _, _, _, x, y} -> [{x, y}]
        _ -> []
      end)

    xs = Enum.map(coords, &elem(&1, 0))
    ys = Enum.map(coords, &elem(&1, 1))
    min_x = Enum.min(xs)
    min_y = Enum.min(ys)

    Keyword.merge(options,
      x: min_x,
      y: min_y,
      width: Enum.max(xs) - min_x,
      height: Enum.max(ys) - min_y
    )
  end

  test "signed bars have positive geometry on both sides of zero" do
    page = draw([{"Profit", 12}, {"Loss", -8}])
    bars = bar_boxes(page)
    assert length(bars) == 2

    zero =
      Enum.find_value(page.operations, fn
        {:line, options} -> if options[:width] == 0.8, do: options[:y1]
        _ -> nil
      end)

    assert Enum.any?(bars, &(abs(&1[:y] - zero) < 0.001))
    assert Enum.any?(bars, &(abs(&1[:y] + &1[:height] - zero) < 0.001))
    assert Enum.all?(bars, &(&1[:height] > 0))
  end

  test "dense bars remain inside the requested width without dropping data" do
    page = draw(for(n <- 1..100, do: {"Category #{n}", n}), width: 240, gap: 20)
    bars = bar_boxes(page)
    assert length(bars) == 100
    assert Enum.all?(bars, &(&1[:x] >= 20 and &1[:x] + &1[:width] <= 260))
    assert Enum.all?(bars, &(&1[:width] > 0))
  end

  test "long labels are shortened within their allocated text widths" do
    page = draw([{"An exceptionally long category title", 10}, {"Other", 20}])

    for {:text, text, options} <- page.operations do
      assert TextMetrics.line_width(text, size: options[:size], font: :helvetica) <=
               options[:width] + 0.01

      assert options[:x] >= 20
      assert options[:x] + options[:width] <= 320.01
      assert options[:y] >= 30 and options[:y] <= 230
    end
  end

  test "fractional values retain precision in automatic scale labels" do
    page = draw([{"A", 0.01}, {"B", 0.02}])
    texts = for {:text, text, _} <- page.operations, do: text
    assert "0.01" in texts
    assert "0.02" in texts
  end

  test "empty and all-zero radial data have distinct messages" do
    assert Enum.any?(draw([]).operations, &match?({:text, "No data", _}, &1))

    assert Enum.any?(
             draw([{"A", 0}], chart_type: :donut).operations,
             &match?({:text, "No positive values", _}, &1)
           )
  end

  test "a single positive pie uses a circle and legends can be disabled" do
    page = draw([{"Only", 12}], chart_type: :pie, show_legend: false)
    assert [{:circle, options}] = page.operations
    assert options[:x] == 170
  end

  test "negative radial data, invalid scales and undersized legends fail explicitly" do
    assert_raise ArgumentError, ~r/non-negative/, fn -> draw([{"A", -1}], chart_type: :pie) end
    assert_raise ArgumentError, ~r/y_min/, fn -> draw([{"A", 20}], y_max: 10) end

    assert_raise ArgumentError, ~r/legend does not fit/, fn ->
      draw(for(n <- 1..30, do: {"Category #{n}", n}), chart_type: :donut)
    end

    assert_raise ArgumentError, ~r/inner_radius/, fn ->
      draw([{"A", 1}], chart_type: :donut, inner_radius: 2)
    end
  end

  test "singleton and flat Cartesian series remain finite and renderable" do
    for type <- [:line, :area, :scatter], series <- [[{"A", 0}], [{"A", -2}, {"B", -2}]] do
      content = draw(series, chart_type: type) |> Page.content()
      refute content =~ "nan"
      refute content =~ "inf"
      assert content =~ "Tj"
    end
  end

  test "zero bars compile and signed scales expose round ticks including zero" do
    page = draw([{"A", 18}, {"B", -7}, {"C", 0}], show_values: false)
    assert length(bar_boxes(page)) == 2
    texts = for {:text, text, _} <- page.operations, do: text
    assert Enum.all?(["-10", "0", "10", "20"], &(&1 in texts))
    assert is_binary(Page.content(page))
    assert is_binary(draw([{"A", 0}], y_min: -1, y_max: 0) |> Page.content())
  end

  test "dense category sampling preserves readable complete labels" do
    page = draw(for(n <- 1..40, do: {"Corridor #{n}", n}), show_values: false)
    labels = for {:text, "Corridor " <> _ = label, _} <- page.operations, do: label
    assert length(labels) > 1
    assert length(labels) < 40
    assert "Corridor 1" in labels
  end

  test "radial values can be hidden independently of the legend" do
    page = draw([{"Only", 12}], chart_type: :pie, show_values: false)
    assert Enum.any?(page.operations, &match?({:text_box, "Only", _}, &1))

    refute Enum.any?(page.operations, fn
             {:text_box, text, _} -> String.contains?(text, "%")
             _ -> false
           end)
  end

  # --- New Executive Chart Capabilities ---

  test "bar_radius defaults to 3 with Bezier corners and 0 disables rounding" do
    rounded = draw([{"Q1", 40}, {"Q2", -20}])
    paths = for {:path, segs, opts} <- rounded.operations, opts[:fill], do: segs
    assert length(paths) == 2

    assert Enum.all?(paths, fn segs ->
             Enum.any?(segs, &match?({:curve_to, _, _, _, _, _, _}, &1))
           end)

    square = draw([{"Q1", 40}, {"Q2", -20}], bar_radius: 0)
    rects = for {:rectangle, opts} <- square.operations, do: opts
    assert length(rects) == 2
    assert Enum.empty?(for {:path, _, _} <- square.operations, do: :path)
  end

  test "horizontal_bar renders left categories, vertical gridlines, rounded right bars, and right value labels" do
    page =
      draw([{"North America", 42}, {"Europe", 31}, {"APAC", 18}],
        chart_type: :horizontal_bar,
        value_suffix: "M"
      )

    bars = bar_boxes(page)
    assert length(bars) == 3

    paths = for {:path, segs, opts} <- page.operations, opts[:fill], do: segs
    assert length(paths) == 3
    assert Enum.all?(paths, fn s -> Enum.any?(s, &match?({:curve_to, _, _, _, _, _, _}, &1)) end)

    grid_lines =
      for {:line, opts} <- page.operations, opts[:width] == 0.5, do: opts

    assert length(grid_lines) >= 2
    assert Enum.all?(grid_lines, &(&1[:x1] == &1[:x2] and &1[:y1] != &1[:y2]))

    texts = for {:text, t, _} <- page.operations, do: t
    assert "North America" in texts
    assert "42M" in texts
    assert "31M" in texts
    assert "18M" in texts

    content = Page.content(page)
    refute content =~ "nan"
    refute content =~ "inf"
  end

  test "per-bar color cycling uses :colors list while single :color stays uniform" do
    c1 = Color.rgb(0.1, 0.2, 0.3)
    c2 = Color.rgb(0.8, 0.4, 0.1)

    cycled = draw([{"A", 10}, {"B", 20}, {"C", 30}], colors: [c1, c2])
    cycled_colors = Enum.map(bar_boxes(cycled), & &1[:fill_color])
    assert cycled_colors == [c1, c2, c1]

    uniform = draw([{"A", 10}, {"B", 20}], chart_type: :horizontal_bar, color: c1)
    uniform_colors = Enum.map(bar_boxes(uniform), & &1[:fill_color])
    assert uniform_colors == [c1, c1]
  end

  test "multi-series grouped bar renders side-by-side bars with automatic top-right legend" do
    series = [
      %{
        name: "2025",
        data: [{"Q1", 10}, {"Q2", 18}, {"Q3", 24}],
        color: Color.rgb(0.0, 0.5, 0.4)
      },
      %{name: "2026", data: [{"Q1", 14}, {"Q2", 22}, {"Q3", 30}], color: Color.rgb(0.1, 0.3, 0.6)}
    ]

    page = draw(series, chart_type: :bar)
    bars = for {:path, segs, opts} <- page.operations, opts[:fill], do: path_bbox(segs, opts)
    assert length(bars) == 6

    legend_markers = for {:rectangle, opts} <- page.operations, opts[:width] == 7, do: opts
    assert length(legend_markers) == 2

    texts = for {:text, t, _} <- page.operations, do: t
    assert "2025" in texts
    assert "2026" in texts
    assert "Q1" in texts
    assert "Q3" in texts

    # Verify bars sit side-by-side without overlapping
    sorted = Enum.sort_by(bars, & &1[:x])

    for [left, right] <- Enum.chunk_every(sorted, 2, 1, :discard) do
      assert left[:x] + left[:width] <= right[:x] + 0.01
    end
  end

  test "multi-series line and area charts support smooth Bezier curves and white-haloed data points" do
    series = [
      %{name: "Revenue", data: [{"Jan", 10}, {"Feb", 25}, {"Mar", 18}, {"Apr", 32}]},
      %{name: "Target", data: [{"Jan", 12}, {"Feb", 20}, {"Mar", 24}, {"Apr", 28}]}
    ]

    for type <- [:line, :area] do
      page = draw(series, chart_type: type, smooth: true)

      stroked_paths = for {:path, segs, opts} <- page.operations, opts[:stroke], do: segs
      assert length(stroked_paths) == 2

      assert Enum.all?(stroked_paths, fn segs ->
               Enum.any?(segs, &match?({:curve_to, _, _, _, _, _, _}, &1))
             end)

      circles = for {:circle, opts} <- page.operations, do: opts
      # 2 series * 4 points * 2 circles (white halo + colored dot) = 16
      assert length(circles) == 16
      assert Enum.any?(circles, &(&1[:fill_color] == Color.white()))

      content = Page.content(page)
      refute content =~ "nan"
      refute content =~ "inf"
    end
  end

  test "smooth: false keeps sharp line segments while smooth: true emits monotone cubic curves" do
    data = [{"A", 0}, {"B", 10}, {"C", 10}, {"D", 4}, {"E", 15}]
    sharp = draw(data, chart_type: :line, smooth: false)
    smooth = draw(data, chart_type: :line, smooth: true)

    [sharp_segs] = for {:path, segs, opts} <- sharp.operations, opts[:stroke], do: segs
    refute Enum.any?(sharp_segs, &match?({:curve_to, _, _, _, _, _, _}, &1))

    [smooth_segs] = for {:path, segs, opts} <- smooth.operations, opts[:stroke], do: segs
    assert Enum.count(smooth_segs, &match?({:curve_to, _, _, _, _, _, _}, &1)) == 4
  end

  test "donut center KPI callout renders center_value and center_label cleanly" do
    page =
      draw([{"Cloud", 68}, {"On-Prem", 32}],
        chart_type: :donut,
        center_value: "$4.2M",
        center_label: "Total ARR"
      )

    val_op = Enum.find(page.operations, &match?({:text, "$4.2M", _}, &1))
    lbl_op = Enum.find(page.operations, &match?({:text, "Total ARR", _}, &1))
    assert {:text, "$4.2M", val_opts} = val_op
    assert {:text, "Total ARR", lbl_opts} = lbl_op
    assert val_opts[:font] == :helvetica_bold
    assert lbl_opts[:font] == :helvetica
    assert val_opts[:y] < lbl_opts[:y]
  end

  test "styling options and validations behave strictly" do
    axis_color = Color.rgb(0.2, 0.25, 0.3)
    grid_color = Color.rgb(0.9, 0.92, 0.94)

    page =
      draw([{"A", 10}, {"B", 20}],
        title: "Executive Summary",
        subtitle: "Quarterly Performance",
        title_font: :times_bold,
        subtitle_font: :times_italic,
        axis_color: axis_color,
        grid_color: grid_color,
        border_color: Color.gray(0.8),
        border_width: 1.5,
        border_radius: 6
      )

    assert Enum.any?(page.operations, fn
             {:line, opts} -> opts[:width] == 0.8 and opts[:color] == axis_color
             _ -> false
           end)

    assert Enum.any?(page.operations, fn
             {:line, opts} -> opts[:width] == 0.5 and opts[:color] == grid_color
             _ -> false
           end)

    assert Enum.any?(page.operations, fn
             {:text_box, "Executive Summary", opts} -> opts[:font] == :times_bold
             _ -> false
           end)

    assert Enum.any?(page.operations, fn
             {:text_box, "Quarterly Performance", opts} -> opts[:font] == :times_italic
             _ -> false
           end)

    assert_raise ArgumentError, ~r/smooth/, fn -> draw([{"A", 1}], smooth: "yes") end
    assert_raise ArgumentError, ~r/bar_radius/, fn -> draw([{"A", 1}], bar_radius: -1) end

    assert_raise ArgumentError, ~r/pie and donut/, fn ->
      draw([%{name: "S1", data: [{"A", 1}]}], chart_type: :donut)
    end
  end

  test "declarative .paperforge templates support horizontal_bar, multi-series, smooth curves, and donut KPI" do
    template = %{
      "version" => "1",
      "document" => %{"compress" => false},
      "blocks" => [
        %{
          "type" => "chart",
          "content" => [["NA", 45], ["EMEA", 30], ["APAC", 25]],
          "options" => %{
            "chart_type" => "horizontal_bar",
            "bar_radius" => 4,
            "axis_color" => "#64748B",
            "grid_color" => "#E2E8F0",
            "title" => "Regional Split",
            "title_font" => "helvetica_bold",
            "subtitle" => "FY2026",
            "subtitle_font" => "helvetica"
          }
        },
        %{
          "type" => "chart",
          "content" => [
            %{"name" => "2025", "color" => "#00887A", "data" => [["Q1", 10], ["Q2", 20]]},
            %{"name" => "2026", "color" => "#176B87", "data" => [["Q1", 15], ["Q2", 28]]}
          ],
          "options" => %{
            "chart_type" => "line",
            "smooth" => true,
            "border_color" => "#CBD5E1",
            "border_width" => 1,
            "border_radius" => 6
          }
        },
        %{
          "type" => "chart",
          "content" => [["Active", 82], ["Idle", 18]],
          "options" => %{
            "chart_type" => "donut",
            "center_value" => "82%",
            "center_label" => "Utilization"
          }
        }
      ]
    }

    assert {:ok, doc, _report} = Declarative.render(template, compress: false)
    pdf = PaperForge.to_binary(doc)
    assert is_binary(pdf)
    assert pdf =~ "Regional Split"
    assert pdf =~ "82%"
    assert pdf =~ "Utilization"
    assert pdf =~ "2025"
    assert pdf =~ "2026"
  end

  test "rendering is 100% deterministic byte-for-byte" do
    series = [
      %{name: "Actual", data: [{"Q1", 12}, {"Q2", 19}, {"Q3", 15}, {"Q4", 27}]},
      %{name: "Plan", data: [{"Q1", 10}, {"Q2", 16}, {"Q3", 18}, {"Q4", 24}]}
    ]

    first = draw(series, chart_type: :area, smooth: true) |> Page.content()
    second = draw(series, chart_type: :area, smooth: true) |> Page.content()
    assert first == second
  end
end
