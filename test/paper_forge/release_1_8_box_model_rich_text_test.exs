defmodule PaperForge.Release18BoxModelRichTextTest do
  use ExUnit.Case, async: true

  alias PaperForge.{Color, Document, Flow}
  alias PaperForge.Layout.{Block, Visual}

  defp render_flow(fun, doc_opts \\ [compress: false]) do
    {doc, report} =
      PaperForge.new(doc_opts)
      |> PaperForge.layout(fun, page_options: [size: :letter, margins: 40])

    {:ok, pdf, _} = PaperForge.render(doc)
    {pdf, report}
  end

  defp page_ops(report, page_index \\ 0) do
    Enum.at(report.rendered_pages, page_index).operations
  end

  defp visual_block(kind, children, opts) do
    %{Block.new(:visual, kind, opts) | children: children}
  end

  describe "Visual Box Model upgrades" do
    test "per-side padding tuples, lists, and directional overrides" do
      doc = Document.new()
      child = Block.new(:paragraph, "Hello", size: 10, line_height: 12, space_after: 0)

      box_tuple = visual_block(:box, [child], padding: {10, 20, 30, 40}, width: 200)
      plan = Visual.measure(box_tuple, 400, doc)
      assert plan.padding_sides == {10, 20, 30, 40}
      assert plan.width == 200
      assert [%{width: 140, height: natural}] = plan.items
      assert plan.height == natural + 40

      box_list = visual_block(:box, [child], padding: [5, 15, 25, 35], width: 200)
      assert Visual.measure(box_list, 400, doc).padding_sides == {5, 15, 25, 35}

      box_vh = visual_block(:box, [child], padding: {12, 24}, width: 200)
      assert Visual.measure(box_vh, 400, doc).padding_sides == {12, 24, 12, 24}

      box_overrides =
        visual_block(:box, [child],
          padding: 10,
          padding_x: 20,
          padding_y: 8,
          padding_top: 16,
          width: 200
        )

      assert Visual.measure(box_overrides, 400, doc).padding_sides == {16, 20, 8, 20}
    end

    test "margin_top and margin_bottom shift visual placement and advance cursor" do
      {_pdf_base, report_base} =
        render_flow(fn flow ->
          flow
          |> Flow.visual(:box, Flow.new() |> Flow.paragraph("A", space_after: 0),
            padding: 10,
            space_after: 0
          )
          |> Flow.paragraph("After", space_after: 0)
        end)

      {_pdf_margin, report_margin} =
        render_flow(fn flow ->
          flow
          |> Flow.visual(:box, Flow.new() |> Flow.paragraph("A", space_after: 0),
            padding: 10,
            space_after: 0,
            margin_top: 15,
            margin_bottom: 25
          )
          |> Flow.paragraph("After", space_after: 0)
        end)

      {:text_box, "After", base_opts} =
        Enum.find(page_ops(report_base), &match?({:text_box, "After", _}, &1))

      {:text_box, "After", margin_opts} =
        Enum.find(page_ops(report_margin), &match?({:text_box, "After", _}, &1))

      assert_in_delta margin_opts[:y] - base_opts[:y], 40.0, 0.01
    end

    test "flexible percentage and :fill column_widths in :row and :block_grid" do
      doc = Document.new()
      c1 = Block.new(:paragraph, "One", space_after: 0)
      c2 = Block.new(:paragraph, "Two", space_after: 0)
      c3 = Block.new(:paragraph, "Three", space_after: 0)

      row_pct =
        visual_block(:row, [c1, c2],
          width: 420,
          gap: 20,
          column_widths: ["25%", "75%"]
        )

      plan_pct = Visual.measure(row_pct, 500, doc)
      assert [%{width: w1, x: x1}, %{width: w2, x: x2}] = plan_pct.items
      assert_in_delta w1, 100.0, 0.01
      assert_in_delta w2, 300.0, 0.01
      assert_in_delta x1, 0.0, 0.01
      assert_in_delta x2, 120.0, 0.01

      grid_fill =
        visual_block(:block_grid, [c1, c2, c3],
          columns: 3,
          width: 420,
          gap: 10,
          column_widths: [{:percent, 20}, :fill, :fill]
        )

      plan_fill = Visual.measure(grid_fill, 500, doc)
      assert [%{width: gw1}, %{width: gw2}, %{width: gw3}] = plan_fill.items
      assert_in_delta gw1, 80.0, 0.01
      assert_in_delta gw2, 160.0, 0.01
      assert_in_delta gw3, 160.0, 0.01
    end

    test "justify modes in :row position cells accurately" do
      doc = Document.new()
      c1 = Block.new(:paragraph, "A", space_after: 0)
      c2 = Block.new(:paragraph, "B", space_after: 0)

      xs_for = fn justify ->
        row =
          visual_block(:row, [c1, c2],
            width: 400,
            gap: 0,
            column_widths: [100, 100],
            justify: justify
          )

        Visual.measure(row, 400, doc).items |> Enum.map(& &1.x)
      end

      assert xs_for.(:start) == [0, 100]
      assert xs_for.(:center) == [100.0, 200.0]
      assert xs_for.(:end) == [200, 300]
      assert xs_for.(:space_between) == [0, 300.0]
      assert xs_for.(:space_around) == [50.0, 250.0]
      assert Enum.map(xs_for.(:space_evenly), &Float.round(&1, 2)) == [66.67, 233.33]
    end

    test "per-side borders and dashed/dotted border styles" do
      {pdf, report} =
        render_flow(fn flow ->
          flow
          |> Flow.visual(:box, Flow.new() |> Flow.paragraph("Per-side", space_after: 0),
            padding: 10,
            border_top: %{width: 2, color: Color.rgb(0.8, 0.1, 0.1), style: :solid},
            border_bottom: [width: 1.5, color: Color.rgb(0.1, 0.4, 0.8), style: :dashed],
            border_left: [width: 1, color: Color.black(), style: :dotted]
          )
          |> Flow.visual(:box, Flow.new() |> Flow.paragraph("Dashed full", space_after: 0),
            padding: 10,
            border_width: 1,
            border_style: :dashed
          )
        end)

      assert String.starts_with?(pdf, "%PDF-")
      lines = Enum.filter(page_ops(report), &match?({:line, _}, &1))
      assert length(lines) > 10
    end

    test "shadow, opacity, and background_gradient render cleanly" do
      {pdf, report} =
        render_flow(fn flow ->
          flow
          |> Flow.visual(:box, Flow.new() |> Flow.paragraph("Card", space_after: 0),
            padding: 12,
            border_radius: 6,
            shadow: [dx: 3, dy: 3, color: Color.black(), opacity: 0.15],
            opacity: 0.85,
            background_gradient: [
              from: Color.rgb(0.9, 0.95, 1.0),
              to: Color.rgb(0.7, 0.85, 0.98),
              direction: :horizontal
            ]
          )
        end)

      assert String.starts_with?(pdf, "%PDF-")
      ops = page_ops(report)
      assert Enum.any?(ops, &match?({:clip_start, _}, &1))
      assert Enum.any?(ops, &(&1 == :clip_end))
      rects = Enum.filter(ops, &match?({:rectangle, _}, &1))
      assert length(rects) == 24
    end
  end

  describe "Rich Text Spans & Striped Tables" do
    test "rich_text supports background, underline, strikethrough, super/subscript, bold/italic, and href" do
      {pdf, report} =
        render_flow(fn flow ->
          Flow.rich_text(flow, [
            {"Highlighted ", background: Color.rgb(1.0, 0.95, 0.6), bold: true},
            {"Italic ", italic: true, underline: true},
            {"Strike ", strikethrough: true},
            {"x", []},
            {"2", superscript: true},
            {" + H", []},
            {"2", subscript: true},
            {"O ", []},
            {"Link", href: "https://example.com"}
          ])
        end)

      assert String.starts_with?(pdf, "%PDF-")
      ops = page_ops(report)

      assert Enum.any?(ops, &match?({:rectangle, _}, &1))
      assert Enum.any?(ops, &match?({:line, _}, &1))
      assert Enum.any?(ops, &match?({:link, "https://example.com", _}, &1))

      {:text, "2", sup_opts} =
        Enum.find(ops, fn
          {:text, "2", opts} -> opts[:size] < 10 and opts[:y] < 48
          _ -> false
        end)

      {:text, "2", sub_opts} =
        Enum.find(ops, fn
          {:text, "2", opts} -> opts[:size] < 10 and opts[:y] > 48
          _ -> false
        end)

      assert sup_opts[:y] < sub_opts[:y]
      assert_in_delta sup_opts[:size], sub_opts[:size], 0.01

      {:text, "Highlighted ", bold_opts} =
        Enum.find(ops, &match?({:text, "Highlighted ", _}, &1))

      assert bold_opts[:weight] == :bold
    end

    test "table striped: true and stripe_color: alternate body rows without affecting default tables" do
      columns = ["Name", "Role"]

      rows = [
        ["Alice", "Engineer"],
        ["Bob", "Designer"],
        ["Carol", "Manager"]
      ]

      {_pdf_plain, report_plain} =
        render_flow(fn flow -> Flow.table(flow, columns, rows, header: true) end)

      {_pdf_striped, report_striped} =
        render_flow(fn flow -> Flow.table(flow, columns, rows, header: true, striped: true) end)

      custom_stripe = Color.rgb(0.90, 0.94, 0.98)

      {_pdf_custom, report_custom} =
        render_flow(fn flow ->
          Flow.table(flow, columns, rows,
            header: true,
            striped: true,
            stripe_color: custom_stripe
          )
        end)

      plain_rects = Enum.filter(page_ops(report_plain), &match?({:rectangle, _}, &1))
      striped_rects = Enum.filter(page_ops(report_striped), &match?({:rectangle, _}, &1))
      custom_rects = Enum.filter(page_ops(report_custom), &match?({:rectangle, _}, &1))

      # Header has 2 cells; plain has only 2 filled rects (header), striped adds 4 (rows 1 and 3).
      assert length(plain_rects) == 2
      assert length(striped_rects) == 6

      assert Enum.any?(custom_rects, fn {:rectangle, opts} ->
               opts[:fill_color] == custom_stripe
             end)
    end

    test "deterministic byte-for-byte PDF output for v1.8 features" do
      build = fn ->
        render_flow(fn flow ->
          flow
          |> Flow.visual(:box, Flow.new() |> Flow.paragraph("Deterministic", space_after: 0),
            padding: {8, 12, 8, 12},
            shadow: true,
            background_gradient: {Color.rgb(0.95, 0.97, 1.0), Color.rgb(0.85, 0.9, 0.98)},
            border_bottom: [width: 1, color: Color.black(), style: :dashed]
          )
          |> Flow.rich_text([
            {"Hi ", bold: true, background: Color.rgb(1, 1, 0.7)},
            {"2", superscript: true}
          ])
          |> Flow.table(["A", "B"], [["1", "2"], ["3", "4"]], header: true, striped: true)
        end)
      end

      {pdf1, _} = build.()
      {pdf2, _} = build.()
      assert :crypto.hash(:sha256, pdf1) == :crypto.hash(:sha256, pdf2)
    end
  end
end
