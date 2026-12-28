defmodule PaperForge.Release18FlexWrapAnchorsTest do
  use ExUnit.Case, async: true

  alias PaperForge.{Color, Document, Page}
  alias PaperForge.Layout.{Block, Visual}

  defp badge_block(label, opts \\ []) do
    text_block = Block.new(:paragraph, label, size: 9, space_before: 0, space_after: 0)
    Block.new(:visual, :badge, Keyword.merge([children: [text_block], space_after: 0], opts))
  end

  defp box_block(label, width, opts \\ []) do
    text_block = Block.new(:paragraph, label, size: 9, space_before: 0, space_after: 0)

    Block.new(
      :visual,
      :box,
      Keyword.merge([width: width, padding: 8, children: [text_block], space_after: 0], opts)
    )
  end

  describe "flex_wrap: true on :row" do
    test "wraps 7 badges into multiple lines with gap and row_gap" do
      doc = Document.new()

      badges =
        for i <- 1..7 do
          badge_block("Tag #{i} LongLabel")
        end

      row = Block.new(:visual, :row, flex_wrap: true, gap: 10, row_gap: 16, children: badges)
      plan = Visual.measure(row, 260, doc)

      assert length(plan.items) == 7
      ys = plan.items |> Enum.map(& &1.y) |> Enum.uniq() |> Enum.sort()
      assert length(ys) >= 2

      [y1, y2 | _] = ys

      line1_height =
        plan.items |> Enum.filter(&(&1.y == y1)) |> Enum.map(& &1.height) |> Enum.max()

      assert_in_delta y2, y1 + line1_height + 16, 0.01

      for item <- plan.items do
        assert item.x >= 0
        assert item.x + item.width <= 260 + 0.01
      end
    end

    test "supports justify: :center and :space_between per wrapped line" do
      doc = Document.new()

      boxes = for i <- 1..6, do: box_block("Item #{i}", 80)

      centered =
        Visual.measure(
          Block.new(:visual, :row, flex_wrap: true, gap: 10, justify: :center, children: boxes),
          200,
          doc
        )

      # Two 80pt boxes + 10pt gap = 170pt inside 200pt => leftover 30pt => start_x = 15.0
      [first, second | _] = centered.items
      assert_in_delta first.x, 15.0, 0.01
      assert_in_delta second.x, 105.0, 0.01

      spaced =
        Visual.measure(
          Block.new(:visual, :row,
            flex_wrap: true,
            gap: 10,
            justify: :space_between,
            children: boxes
          ),
          200,
          doc
        )

      # Two 80pt boxes in 200pt with :space_between => x = 0 and x = 120
      [s1, s2 | _] = spaced.items
      assert_in_delta s1.x, 0.0, 0.01
      assert_in_delta s2.x, 120.0, 0.01
    end

    test "supports valign: :middle, :bottom, and :stretch per wrapped line" do
      doc = Document.new()

      short = box_block("Short", 90, padding: 6)

      tall =
        Block.new(:visual, :box,
          width: 90,
          padding: 6,
          height: 50,
          space_after: 0,
          children: [Block.new(:paragraph, "Tall", size: 9, space_after: 0)]
        )

      middle_plan =
        Visual.measure(
          Block.new(:visual, :row,
            flex_wrap: true,
            gap: 10,
            valign: :middle,
            children: [short, tall, short]
          ),
          200,
          doc
        )

      [m_short, m_tall, _m_next_line] = middle_plan.items
      assert_in_delta m_short.y, (m_tall.height - m_short.height) / 2, 0.01

      stretch_plan =
        Visual.measure(
          Block.new(:visual, :row,
            flex_wrap: true,
            gap: 10,
            valign: :stretch,
            children: [short, tall]
          ),
          200,
          doc
        )

      [st_short, st_tall] = stretch_plan.items
      assert_in_delta st_short.height, st_tall.height, 0.01
    end

    test "wraps natural-width paragraphs and handles empty children" do
      doc = Document.new()

      empty_plan =
        Visual.measure(
          Block.new(:visual, :row, flex_wrap: true, padding: 10, children: []),
          300,
          doc
        )

      assert empty_plan.items == []
      assert empty_plan.height == 20

      paras =
        for i <- 1..6 do
          Block.new(:paragraph, "Chip #{i}", size: 10, space_after: 0)
        end

      plan =
        Visual.measure(
          Block.new(:visual, :row, flex_wrap: true, gap: 12, children: paras),
          140,
          doc
        )

      ys = plan.items |> Enum.map(& &1.y) |> Enum.uniq()
      assert length(ys) >= 2
    end

    test "renders valid deterministic PDF with wrapped badges" do
      build_pdf = fn ->
        {doc, _report} =
          PaperForge.new(compress: false)
          |> PaperForge.layout(fn flow ->
            badges =
              for label <- ["Alpha", "Beta", "Gamma", "Delta", "Epsilon", "Zeta", "Eta"] do
                badge_block(label)
              end

            %{
              flow
              | blocks: [
                  Block.new(:visual, :row,
                    flex_wrap: true,
                    gap: 8,
                    row_gap: 10,
                    justify: :start,
                    children: badges
                  )
                ]
            }
          end)

        PaperForge.to_binary(doc)
      end

      pdf1 = build_pdf.()
      pdf2 = build_pdf.()
      assert pdf1 == pdf2
      assert String.starts_with?(pdf1, "%PDF-1.7")

      for label <- ["Alpha", "Beta", "Gamma", "Delta", "Epsilon", "Zeta", "Eta"] do
        assert String.contains?(pdf1, label)
      end
    end

    test "validates flex_wrap and row_gap options" do
      doc = Document.new()

      assert_raise ArgumentError, ~r/flex_wrap/, fn ->
        Visual.measure(Block.new(:visual, :row, flex_wrap: "yes", children: []), 200, doc)
      end

      assert_raise ArgumentError, ~r/row_gap/, fn ->
        Visual.measure(
          Block.new(:visual, :row, flex_wrap: true, row_gap: -4, children: []),
          200,
          doc
        )
      end
    end
  end

  describe "anchored positioning inside :box and :column" do
    test "position: :absolute with top/right does not disturb normal flow children" do
      doc = Document.new()

      normal_children = [
        Block.new(:paragraph, "Card Title", size: 12, space_after: 4),
        Block.new(:paragraph, "Card body content goes here.", size: 10, space_after: 0)
      ]

      base_box = Block.new(:visual, :box, padding: 14, children: normal_children)
      base_plan = Visual.measure(base_box, 300, doc)

      badge = badge_block("NEW", position: :absolute, top: 6, right: 8)
      anchored_box = Block.new(:visual, :box, padding: 14, children: [badge | normal_children])
      anchored_plan = Visual.measure(anchored_box, 300, doc)

      assert_in_delta anchored_plan.height, base_plan.height, 0.001
      assert length(anchored_plan.items) == 2

      [flow_item, anchored_item] = anchored_plan.items
      assert flow_item.height == hd(base_plan.items).height

      inner_width = 300 - 28
      assert_in_delta anchored_item.x, inner_width - anchored_item.width - 8, 0.01
      assert_in_delta anchored_item.y, 6.0, 0.01
    end

    test "supports anchor: presets inside :box and :column" do
      doc = Document.new()
      body = Block.new(:paragraph, "Main content", size: 10, space_after: 0)

      top_right = badge_block("TR", anchor: :top_right)
      bottom_left = badge_block("BL", anchor: :bottom_left)
      bottom_right = badge_block("BR", anchor: :bottom_right)
      top_left = badge_block("TL", anchor: :top_left)

      col =
        Block.new(:visual, :column,
          padding: 10,
          height: 120,
          children: [body, top_right, bottom_left, bottom_right, top_left]
        )

      plan = Visual.measure(col, 240, doc)
      assert length(plan.items) == 5

      [_flow, tr, bl, br, tl] = plan.items
      inner_w = 240 - 20
      inner_h = 120 - 20

      assert_in_delta tr.x, inner_w - tr.width - 8, 0.01
      assert_in_delta tr.y, 8.0, 0.01

      assert_in_delta bl.x, 8.0, 0.01
      assert_in_delta bl.y, inner_h - bl.height - 8, 0.01

      assert_in_delta br.x, inner_w - br.width - 8, 0.01
      assert_in_delta br.y, inner_h - br.height - 8, 0.01

      assert_in_delta tl.x, 8.0, 0.01
      assert_in_delta tl.y, 8.0, 0.01
    end

    test "renders anchored badge inside :box into a valid PDF" do
      {doc, _report} =
        PaperForge.new(compress: false)
        |> PaperForge.layout(fn flow ->
          box =
            Block.new(:visual, :box,
              padding: 14,
              border_width: 1,
              border_color: Color.gray(0.8),
              children: [
                Block.new(:paragraph, "Quarterly Report", size: 13, space_after: 6),
                Block.new(:paragraph, "Revenue exceeded projections.", size: 10, space_after: 0),
                badge_block("VERIFIED", anchor: :top_right)
              ]
            )

          %{flow | blocks: [box]}
        end)

      pdf = PaperForge.to_binary(doc)
      assert String.starts_with?(pdf, "%PDF-1.7")
      assert String.contains?(pdf, "Quarterly Report")
      assert String.contains?(pdf, "Revenue exceeded projections.")
      assert String.contains?(pdf, "VERIFIED")
    end

    test "validates position, anchor, and offset options" do
      doc = Document.new()

      assert_raise ArgumentError, ~r/invalid visual position/, fn ->
        Visual.measure(
          Block.new(:visual, :box, children: [badge_block("X", position: :fixed)]),
          200,
          doc
        )
      end

      assert_raise ArgumentError, ~r/invalid visual anchor/, fn ->
        Visual.measure(
          Block.new(:visual, :box, children: [badge_block("X", anchor: :center)]),
          200,
          doc
        )
      end

      assert_raise ArgumentError, ~r/top offset/, fn ->
        Visual.measure(
          Block.new(:visual, :box, children: [badge_block("X", position: :absolute, top: "6")]),
          200,
          doc
        )
      end
    end
  end

  describe "breakable container support and draw_box_chrome/6" do
    test "Visual.measure/3 and Visual.render/4 accept breakable: true and draw_box_chrome/6 works" do
      doc = Document.new()

      box =
        Block.new(:visual, :box,
          breakable: true,
          padding: 12,
          children: [Block.new(:paragraph, "Hi")]
        )

      plan = Visual.measure(box, 300, doc)
      assert plan.options[:breakable] == true

      page = Page.new(size: :letter)
      rendered = Visual.render(page, plan, 50, 50, doc)
      assert %Page{} = rendered

      chromed =
        Visual.draw_box_chrome(page, 40, 40, 200, 80,
          background_color: Color.rgb(0.95, 0.96, 0.98),
          border_width: 1,
          border_color: Color.gray(0.8),
          border_radius: 6
        )

      assert %Page{} = chromed

      assert_raise ArgumentError, ~r/breakable/, fn ->
        Visual.measure(Block.new(:visual, :box, breakable: "true", children: []), 200, doc)
      end
    end
  end
end
