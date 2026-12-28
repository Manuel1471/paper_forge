defmodule PaperForge.Release18ChartsV2Test do
  use ExUnit.Case, async: true

  alias PaperForge.{Chart, Color, Page, Theme}

  defp render_chart(series, options) do
    Chart.render(
      Page.new(origin: :top_left),
      series,
      Keyword.merge([x: 20, y: 20, width: 320, height: 200], options)
    )
  end

  defp filled_shapes(page) do
    Enum.flat_map(page.operations, fn
      {:rectangle, opts} ->
        if opts[:fill] and not opts[:stroke], do: [opts], else: []

      {:path, segments, opts} ->
        if opts[:fill] and not opts[:stroke], do: [path_bbox(segments, opts)], else: []

      _ ->
        []
    end)
  end

  defp path_bbox(segments, opts) do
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

    Keyword.merge(opts,
      x: min_x,
      y: min_y,
      width: Enum.max(xs) - min_x,
      height: Enum.max(ys) - min_y
    )
  end

  defp texts(page) do
    for {:text, text, _opts} <- page.operations, do: text
  end

  describe "stacked bar charts" do
    test "renders :stacked_bar with tuple multi-series, cumulative totals, and legend" do
      data = [
        {"Series A", [{"Q1", 10}, {"Q2", 20}]},
        {"Series B", [{"Q1", 15}, {"Q2", 12}]}
      ]

      page = render_chart(data, chart_type: :stacked_bar)
      all_texts = texts(page)

      assert "Series A" in all_texts
      assert "Series B" in all_texts
      assert "Q1" in all_texts
      assert "Q2" in all_texts
      assert "25" in all_texts
      assert "32" in all_texts

      # 2 legend markers + 4 stacked bar segments = 6 filled shapes
      shapes = filled_shapes(page)
      assert length(shapes) == 6

      colors = shapes |> Enum.map(& &1[:fill_color]) |> Enum.uniq()
      assert length(colors) == 2
    end

    test "renders :stacked_bar with map multi-series and signed values" do
      data = [
        %{name: "Revenue", data: [{"Jan", 30}, {"Feb", 20}]},
        %{name: "Refunds", data: [{"Jan", -10}, {"Feb", -5}]}
      ]

      page = render_chart(data, chart_type: :stacked_bar)
      all_texts = texts(page)

      assert "Revenue" in all_texts
      assert "Refunds" in all_texts
      assert "30" in all_texts
      assert "-10" in all_texts
    end

    test "renders :stacked_horizontal_bar with cumulative totals and legend" do
      data = [
        {"Desktop", [{"North", 40}, {"South", 25}]},
        {"Mobile", [{"North", 30}, {"South", 35}]}
      ]

      page = render_chart(data, chart_type: :stacked_horizontal_bar)
      all_texts = texts(page)

      assert "Desktop" in all_texts
      assert "Mobile" in all_texts
      assert "North" in all_texts
      assert "South" in all_texts
      assert "70" in all_texts
      assert "60" in all_texts
    end
  end

  describe "sparklines" do
    test "renders compact sparkline from list of numbers with zero axis/title chrome" do
      page =
        Chart.render(
          Page.new(origin: :top_left),
          [10, 14, 12, 18, 22],
          chart_type: :sparkline,
          x: 10,
          y: 10,
          width: 80,
          height: 12
        )

      assert texts(page) == []
      assert [{:path, segments, opts}] = page.operations
      assert opts[:stroke] == true
      assert opts[:fill] == false
      assert length(segments) == 5
    end

    test "renders sparkline from {label, number} pairs with fill, smooth, endpoint_dot, and color" do
      brand = Color.rgb255(16, 185, 129)

      page =
        Chart.render(
          Page.new(origin: :top_left),
          [{"D1", 5}, {"D2", 12}, {"D3", 9}, {"D4", 20}],
          chart_type: :sparkline,
          x: 0,
          y: 0,
          width: 100,
          height: 24,
          fill: true,
          smooth: true,
          endpoint_dot: true,
          color: brand
        )

      assert texts(page) == []

      assert Enum.any?(page.operations, fn
               {:path, segs, opts} ->
                 opts[:fill] and Enum.any?(segs, &match?({:curve_to, _, _, _, _, _, _}, &1))

               _ ->
                 false
             end)

      assert Enum.any?(page.operations, fn
               {:path, _segs, opts} -> opts[:stroke] and opts[:stroke_color] == brand
               _ -> false
             end)

      assert Enum.any?(page.operations, fn
               {:circle, opts} -> opts[:fill_color] == brand
               _ -> false
             end)
    end

    test "handles flat and single-point sparklines without error" do
      flat =
        Chart.render(
          Page.new(origin: :top_left),
          [5, 5, 5],
          chart_type: :sparkline,
          width: 60,
          height: 16
        )

      single =
        Chart.render(
          Page.new(origin: :top_left),
          [42],
          chart_type: :sparkline,
          width: 60,
          height: 16,
          endpoint_dot: true
        )

      assert Enum.any?(flat.operations, &match?({:path, _, _}, &1))
      assert Enum.any?(single.operations, &match?({:circle, _}, &1))
    end

    test "rejects invalid sparkline data" do
      assert_raise ArgumentError, ~r/sparkline data/, fn ->
        Chart.render(
          Page.new(origin: :top_left),
          ["bad"],
          chart_type: :sparkline,
          width: 60,
          height: 16
        )
      end
    end
  end

  describe "annotations (reference / threshold lines)" do
    test "draws dashed and solid horizontal reference lines with labels on cartesian charts" do
      red = Color.rgb255(220, 38, 38)
      blue = Color.rgb255(37, 99, 235)

      for type <- [:bar, :line, :area, :scatter] do
        page =
          render_chart(
            [{"A", 10}, {"B", 25}, {"C", 15}],
            chart_type: type,
            annotations: [
              %{value: 20, label: "Target", color: red, style: :dashed},
              %{value: 12, label: "Floor", color: blue, style: :solid}
            ]
          )

        all_texts = texts(page)
        assert "Target" in all_texts
        assert "Floor" in all_texts

        red_lines =
          Enum.filter(page.operations, fn
            {:line, opts} -> opts[:color] == red
            _ -> false
          end)

        blue_lines =
          Enum.filter(page.operations, fn
            {:line, opts} -> opts[:color] == blue
            _ -> false
          end)

        assert length(red_lines) > 1
        assert length(blue_lines) == 1
        assert Enum.all?(red_lines, fn {:line, o} -> abs(o[:y1] - o[:y2]) < 0.001 end)
      end
    end

    test "draws vertical reference lines on :horizontal_bar and :stacked_horizontal_bar" do
      red = Color.rgb255(220, 38, 38)

      page_h =
        render_chart(
          [{"A", 10}, {"B", 30}],
          chart_type: :horizontal_bar,
          annotations: [%{value: 25, label: "Quota", color: red, style: :solid}]
        )

      page_sh =
        render_chart(
          [{"S1", [{"A", 10}, {"B", 20}]}, {"S2", [{"A", 15}, {"B", 15}]}],
          chart_type: :stacked_horizontal_bar,
          annotations: [%{value: 30, label: "Max", color: red, style: :dashed}]
        )

      assert "Quota" in texts(page_h)
      assert "Max" in texts(page_sh)

      assert Enum.any?(page_h.operations, fn
               {:line, o} -> o[:color] == red and abs(o[:x1] - o[:x2]) < 0.001
               _ -> false
             end)

      assert Enum.any?(page_sh.operations, fn
               {:line, o} -> o[:color] == red and abs(o[:x1] - o[:x2]) < 0.001
               _ -> false
             end)
    end

    test "validates annotation options and supported chart types" do
      assert_raise ArgumentError, ~r/not supported/, fn ->
        render_chart([{"A", 10}], chart_type: :pie, annotations: [%{value: 5}])
      end

      assert_raise ArgumentError, ~r/:value must be a number/, fn ->
        render_chart([{"A", 10}], annotations: [%{value: "10"}])
      end

      assert_raise ArgumentError, ~r/:style must be :dashed or :solid/, fn ->
        render_chart([{"A", 10}], annotations: [%{value: 5, style: :dotted}])
      end
    end
  end

  describe "value_formatter and theme integration" do
    test "formats values with :currency, :percent, :compact, and custom functions" do
      currency_page =
        render_chart([{"Q1", 1250}, {"Q2", -1250}], value_formatter: :currency)

      assert "$1,250" in texts(currency_page)
      assert "-$1,250" in texts(currency_page)

      percent_page =
        render_chart([{"A", 42}, {"B", 58.5}], value_formatter: :percent)

      assert "42%" in texts(percent_page)
      assert "58.5%" in texts(percent_page)

      compact_page =
        render_chart([{"A", 1200}, {"B", 3_400_000}], value_formatter: :compact)

      assert "1.2K" in texts(compact_page)
      assert "3.4M" in texts(compact_page)

      custom_page =
        render_chart([{"A", 7}], value_formatter: fn v -> "#{trunc(v)} pts" end)

      assert "7 pts" in texts(custom_page)
    end

    test "rejects invalid value_formatter" do
      assert_raise ArgumentError, ~r/unsupported value_formatter/, fn ->
        render_chart([{"A", 10}], value_formatter: :scientific)
      end
    end

    test "applies theme chart_palette automatically and allows explicit :colors override" do
      {:ok, corp} = Theme.get(:corporate)
      first_corp_color = hd(corp.chart_palette)
      custom_color = Color.rgb255(11, 22, 33)

      themed_page = render_chart([{"A", 10}], theme: :corporate)
      assert Enum.any?(filled_shapes(themed_page), &(&1[:fill_color] == first_corp_color))

      struct_page = render_chart([{"A", 10}], theme: corp)
      assert themed_page.operations == struct_page.operations

      overridden_page = render_chart([{"A", 10}], theme: :corporate, colors: [custom_color])
      assert Enum.any?(filled_shapes(overridden_page), &(&1[:fill_color] == custom_color))
    end

    test "rejects unknown theme without creating dynamic atoms" do
      assert_raise ArgumentError, ~r/unknown theme/, fn ->
        render_chart([{"A", 10}], theme: :nonexistent_theme_v18)
      end
    end
  end

  test "chart rendering is byte-for-byte deterministic" do
    data = [
      {"Series A", [{"Q1", 1200}, {"Q2", 2400}]},
      {"Series B", [{"Q1", 800}, {"Q2", 1600}]}
    ]

    opts = [
      chart_type: :stacked_bar,
      theme: :modern,
      value_formatter: :compact,
      annotations: [%{value: 3000, label: "Goal", style: :dashed}]
    ]

    p1 = render_chart(data, opts)
    p2 = render_chart(data, opts)
    assert p1.operations == p2.operations
  end
end
