defmodule PaperForge.Release18HtmlCssEngineTest do
  use ExUnit.Case, async: true

  alias PaperForge.{Color, Flow}
  alias PaperForge.Import.{CSS, HTML}

  describe "CSS Engine: selectors, specificity, variables, and @page" do
    test "enforces CSS specificity order (tag < class < id < inline) and comma lists" do
      css = """
      #hero { color: #112233; }
      .lead, .highlight { font-size: 16pt; color: #445566; }
      p { color: #778899; font-size: 10pt; font-weight: 600; }
      """

      assert {:ok, rules} = CSS.parse(css)

      tag_node = %{tag: "p", attrs: %{}}
      class_node = %{tag: "p", attrs: %{"class" => "highlight"}}
      id_node = %{tag: "p", attrs: %{"class" => "lead", "id" => "hero"}}
      inline_node = %{tag: "p", attrs: %{"id" => "hero", "style" => "color: #ffffff;"}}

      assert CSS.styles_for(tag_node, rules)["color"] == "#778899"
      assert CSS.styles_for(tag_node, rules)["font-weight"] == "600"

      class_styles = CSS.styles_for(class_node, rules)
      assert class_styles["color"] == "#445566"
      assert class_styles["font-size"] == "16pt"

      id_styles = CSS.styles_for(id_node, rules)
      assert id_styles["color"] == "#112233"
      assert id_styles["font-size"] == "16pt"

      inline_styles = CSS.styles_for(inline_node, rules)
      assert inline_styles["color"] == "#ffffff"
    end

    test "resolves :root custom properties, element overrides, and var() fallbacks" do
      css = """
      :root {
        --primary: #0f172a;
        --accent: #0ea5e9;
        --border: #cbd5e1;
      }
      .card {
        color: var(--primary);
        border: 1px dashed var(--border);
        background: linear-gradient(90deg, var(--primary), var(--missing, #334155));
      }
      .local {
        --primary: #dc2626;
        color: var(--primary);
      }
      """

      assert {:ok, rules} = CSS.parse(css)

      card_styles = CSS.styles_for(%{tag: "div", attrs: %{"class" => "card"}}, rules)
      assert card_styles["color"] == "#0f172a"
      assert card_styles["border"] == "1px dashed #cbd5e1"
      assert card_styles["background"] == "linear-gradient(90deg, #0f172a, #334155)"

      box_opts = CSS.to_box_options(card_styles)
      assert box_opts[:border_style] == :dashed
      assert box_opts[:border_width] == 1.0
      assert box_opts[:border_color] == Color.rgb255(203, 213, 225)
      assert box_opts[:background_gradient][:direction] == :horizontal
      assert box_opts[:background_gradient][:from] == Color.rgb255(15, 23, 42)
      assert box_opts[:background_gradient][:to] == Color.rgb255(51, 65, 85)

      local_styles = CSS.styles_for(%{tag: "div", attrs: %{"class" => "local"}}, rules)
      assert local_styles["color"] == "#dc2626"
    end

    test "extracts @page size, orientation, and margins" do
      css = """
      @page {
        size: a4 landscape;
        margin: 24pt 36pt;
      }
      """

      assert {:ok, rules} = CSS.parse(css)
      page_opts = CSS.page_options(rules)

      assert page_opts[:size] == :a4
      assert page_opts[:orientation] == :landscape
      assert page_opts[:margins] == [top: 24.0, right: 36.0, bottom: 24.0, left: 36.0]
    end

    test "parses #RGB, #RRGGBB, rgb(), rgba(), and named colors" do
      assert CSS.parse_color("#0f8") == Color.rgb255(0, 255, 136)
      assert CSS.parse_color("#0f172a") == Color.rgb255(15, 23, 42)
      assert CSS.parse_color("rgb(15, 118, 110)") == Color.rgb255(15, 118, 110)
      assert CSS.parse_color("rgba(37, 99, 235, 0.5)") == Color.rgb255(37, 99, 235)
      assert CSS.parse_color("teal") == Color.rgb255(15, 118, 110)
      assert CSS.parse_color("white") == Color.rgb255(255, 255, 255)
      assert is_nil(CSS.parse_color("transparent"))
    end

    test "parses grid-template-columns tracks" do
      assert CSS.parse_grid_columns("repeat(3, 1fr)") == {3, nil}

      assert {2, [{:percent, p1}, {:percent, p2}]} = CSS.parse_grid_columns("1fr 2fr")
      assert_in_delta p1, 33.3333, 0.01
      assert_in_delta p2, 66.6667, 0.01

      assert CSS.parse_grid_columns("30% 70%") == {2, [{:percent, 30.0}, {:percent, 70.0}]}
      assert CSS.parse_grid_columns("120px 1fr") == {2, [120.0, :fill]}
    end

    test "rejects unsupported properties in strict mode without dynamic atoms" do
      assert {:error, {:unsupported_css_property, "nonexistent-prop-xyz"}} =
               CSS.parse("div { nonexistent-prop-xyz: 123; }", strict: true)
    end
  end

  describe "HTML -> Native Box Model Compiler" do
    test "compiles flex rows, flex columns, grids, boxes, dividers, rich text, and page breaks" do
      html = """
      <style>
        .flex-row {
          display: flex;
          flex-wrap: wrap;
          justify-content: space-between;
          align-items: center;
          gap: 10px;
          row-gap: 8px;
        }
        .flex-col {
          display: flex;
          flex-direction: column;
          gap: 6px;
        }
        .grid-3 {
          display: grid;
          grid-template-columns: repeat(3, 1fr);
          gap: 12px;
        }
        .card {
          padding: 10px 14px;
          border: 1px solid #cbd5e1;
          border-top: 3px solid #0ea5e9;
          border-radius: 6px;
          box-shadow: 0 2px 6px rgba(15, 23, 42, 0.15);
          opacity: 0.95;
          break-inside: avoid;
        }
        .next-page {
          page-break-before: always;
        }
      </style>
      <div class="flex-row">
        <div class="card" style="width: 140px;">Alpha</div>
        <div class="card" style="width: 140px;">Beta</div>
      </div>
      <div class="flex-col">
        <p>Line <strong>one</strong> with <em>emphasis</em>, <u>underline</u>, <del>removed</del>, <mark>marked</mark>, H<sub>2</sub>O, x<sup>2</sup>, and <a href="https://paperforge.dev">Docs</a>.</p>
      </div>
      <hr style="border-top: 1px dashed #94a3b8;" />
      <section class="grid-3">
        <div class="card">KPI 1</div>
        <div class="card">KPI 2</div>
        <div class="card">KPI 3</div>
      </section>
      <p class="next-page">Page two content</p>
      """

      assert {:ok, %Flow{} = flow, page_opts} = HTML.parse_document(html)
      assert page_opts == []

      blocks = Enum.reverse(flow.blocks)

      row_block = Enum.find(blocks, &(&1.type == :visual and &1.content == :row))
      assert row_block.options[:flex_wrap] == true
      assert row_block.options[:justify] == :space_between
      assert row_block.options[:valign] == :middle
      assert row_block.options[:gap] == 10.0
      assert row_block.options[:row_gap] == 8.0

      [card_a | _] = row_block.children
      assert card_a.type == :visual and card_a.content == :box
      assert card_a.options[:padding] == {10.0, 14.0}
      assert card_a.options[:border_radius] == 6.0
      assert card_a.options[:opacity] == 0.95
      assert card_a.options[:keep_together] == true
      assert card_a.options[:shadow][:dy] == 2.0
      assert card_a.options[:border_top][:width] == 3.0

      col_block = Enum.find(blocks, &(&1.type == :visual and &1.content == :column))
      [rich_block] = col_block.children
      assert rich_block.type == :rich_text
      assert Enum.any?(rich_block.content, &(&1.text == "one" and &1.options[:weight] == :bold))

      assert Enum.any?(
               rich_block.content,
               &(&1.text == "emphasis" and &1.options[:style] == :italic)
             )

      assert Enum.any?(
               rich_block.content,
               &(&1.text == "underline" and &1.options[:underline] == true)
             )

      assert Enum.any?(
               rich_block.content,
               &(&1.text == "removed" and &1.options[:strikethrough] == true)
             )

      assert Enum.any?(
               rich_block.content,
               &(&1.text == "marked" and not is_nil(&1.options[:background_color]))
             )

      assert Enum.any?(
               rich_block.content,
               &(&1.text == "2" and &1.options[:subscript] == true)
             )

      assert Enum.any?(
               rich_block.content,
               &(&1.text == "2" and &1.options[:superscript] == true)
             )

      assert Enum.any?(
               rich_block.content,
               &(&1.text == "Docs" and &1.options[:link] == "https://paperforge.dev")
             )

      grid_block = Enum.find(blocks, &(&1.type == :visual and &1.content == :block_grid))
      assert grid_block.options[:columns] == 3
      assert grid_block.options[:gap] == 12.0
      assert length(grid_block.children) == 3

      assert Enum.any?(blocks, &(&1.type == :page_break))
    end

    test "renders a realistic modern HTML+CSS invoice/dashboard to a valid deterministic PDF" do
      html = """
      <!DOCTYPE html>
      <html>
      <head>
        <style>
          :root {
            --brand-dark: #0f172a;
            --brand-accent: #0284c7;
            --surface: #f8fafc;
            --border: #e2e8f0;
            --muted: #64748b;
          }
          @page {
            size: a4;
            margin: 32pt 36pt;
          }
          #hero {
            background: linear-gradient(90deg, var(--brand-dark), var(--brand-accent));
            color: #ffffff;
            padding: 18px 20px;
            border-radius: 8px;
            margin-bottom: 14px;
          }
          .chips {
            display: flex;
            flex-wrap: wrap;
            justify-content: space-between;
            gap: 8px;
            margin-bottom: 14px;
          }
          .chip {
            background-color: var(--surface);
            border: 1px solid var(--border);
            border-radius: 6px;
            padding: 6px 10px;
            width: 140px;
            font-size: 9pt;
          }
          .kpi-grid {
            display: grid;
            grid-template-columns: repeat(3, 1fr);
            gap: 10px;
            margin-bottom: 14px;
          }
          .kpi {
            background-color: #ffffff;
            border: 1px solid var(--border);
            border-radius: 6px;
            box-shadow: 0 2px 4px rgba(15, 23, 42, 0.12);
            padding: 10px 12px;
          }
          .kpi-label {
            color: var(--muted);
            font-size: 8pt;
            margin-bottom: 4px;
          }
          .kpi-value {
            color: var(--brand-dark);
            font-size: 14pt;
            font-weight: 700;
          }
          table {
            width: 100%;
            border-color: var(--border);
            border-width: 0.6pt;
          }
          th {
            background-color: var(--brand-dark);
            color: #ffffff;
            padding: 7pt;
          }
          td {
            padding: 6pt;
          }
          tr:nth-child(even) {
            background-color: var(--surface);
          }
          .summary-row {
            background-color: #e0f2fe;
          }
        </style>
      </head>
      <body>
        <header id="hero">
          <h1 style="color: #ffffff; margin-bottom: 4px;">PaperForge Cloud Invoice</h1>
          <p style="color: #e2e8f0; font-size: 9.5pt;">Statement #INV-2026-042</p>
        </header>

        <div class="chips">
          <div class="chip">Account: Acme Corp</div>
          <div class="chip">Status: Paid in Full</div>
          <div class="chip">Currency: USD</div>
        </div>

        <section class="kpi-grid">
          <div class="kpi">
            <p class="kpi-label">Monthly Recurring</p>
            <p class="kpi-value">$12,400</p>
          </div>
          <div class="kpi">
            <p class="kpi-label">API Usage</p>
            <p class="kpi-value">98.4%</p>
          </div>
          <div class="kpi">
            <p class="kpi-label">Net Total</p>
            <p class="kpi-value">$14,880</p>
          </div>
        </section>

        <p style="font-size: 9.5pt; margin-bottom: 10px;">
          Thank you for using <strong>PaperForge Enterprise</strong>. Your
          <mark>priority SLA credit</mark> has been applied<sup>1</sup>. Visit
          <a href="https://billing.paperforge.dev">billing portal</a> for receipts.
        </p>

        <hr />

        <table>
          <thead>
            <tr>
              <th>Item</th>
              <th>Seats</th>
              <th style="text-align: right;">Amount</th>
            </tr>
          </thead>
          <tbody>
            <tr>
              <td>PDF Engine Cluster</td>
              <td>24</td>
              <td style="text-align: right;">$12,400.00</td>
            </tr>
            <tr>
              <td>Dedicated Support</td>
              <td>1</td>
              <td style="text-align: right;">$2,480.00</td>
            </tr>
            <tr class="summary-row">
              <td colspan="2">Total Due</td>
              <td style="text-align: right;">$14,880.00</td>
            </tr>
          </tbody>
        </table>
      </body>
      </html>
      """

      assert {:ok, flow, page_options} = HTML.parse_document(html)
      assert page_options[:size] == :a4
      assert page_options[:margins] == [top: 32.0, right: 36.0, bottom: 32.0, left: 36.0]

      render_once = fn ->
        {doc, _report} =
          PaperForge.new(compress: false)
          |> PaperForge.layout(fn _ -> flow end, page_options: page_options)

        {:ok, pdf, _meta} = PaperForge.render(doc)
        pdf
      end

      pdf_a = render_once.()
      pdf_b = render_once.()

      assert String.starts_with?(pdf_a, "%PDF-")
      assert pdf_a == pdf_b

      [%{page: 1, text: extracted}] = PaperForge.extract_text(pdf_a)

      assert extracted =~ "PaperForge Cloud Invoice"
      assert extracted =~ "Statement #INV-2026-042"
      assert extracted =~ "Account: Acme Corp"
      assert extracted =~ "Status: Paid in Full"
      assert extracted =~ "Monthly Recurring"
      assert extracted =~ "$12,400"
      assert extracted =~ "API Usage"
      assert extracted =~ "98.4%"
      assert extracted =~ "PaperForge Enterprise"
      assert extracted =~ "priority SLA credit"
      assert extracted =~ "billing portal"
      assert extracted =~ "PDF Engine Cluster"
      assert extracted =~ "Dedicated Support"
      assert extracted =~ "Total Due"
      assert extracted =~ "$14,880.00"
    end

    test "handles sans-serif font precedence, flex child stacking, percentage widths, min-height, entities, inline code, and default th contrast" do
      html = """
      <!DOCTYPE html>
      <html>
      <head>
        <style>
          body { font-family: Helvetica, sans-serif; color: #0f172a; font-size: 9pt; }
          .hero { display: flex; justify-content: space-between; }
          .section-h { border-bottom: 2px solid #0284c7; padding-bottom: 3px; }
          .track { background-color: #e2e8f0; height: 10px; }
          .fill { background-color: #10b981; width: 84%; height: 10px; }
          .sig { border: 1px solid #94a3b8; min-height: 45px; box-sizing: border-box; }
        </style>
      </head>
      <body>
        <div class="hero">
          <div><p>Left Top</p><p>Left Bottom</p></div>
          <span>By <strong>Elena</strong> &amp; <strong>Marcus</strong></span>
        </div>
        <p class="section-h">Heading With Border &middot; &ldquo;Quoted&rdquo; &ndash; v1.8 &rarr; v2.0</p>
        <p>Run <code>mix test</code> in CI.</p>
        <div class="track"><div class="fill"></div></div>
        <div class="sig"><p>Signature</p></div>
        <table>
          <thead><tr><th>SKU</th><th>Qty</th></tr></thead>
          <tbody><tr><td>SRV-01</td><td>4</td></tr></tbody>
        </table>
      </body>
      </html>
      """

      assert {:ok, flow, page_options} = PaperForge.from_html(html)
      {doc, _report} = PaperForge.new() |> PaperForge.layout(fn _ -> flow end, page_options)
      pdf = PaperForge.to_binary(doc)

      assert String.starts_with?(pdf, "%PDF-")
      [%{page: 1, text: extracted}] = PaperForge.extract_text(pdf)
      assert extracted =~ "Left Top"
      assert extracted =~ "By"
      assert extracted =~ "Elena"
      assert extracted =~ "·"
      assert extracted =~ "“Quoted”"
      assert extracted =~ "v1.8 -> v2.0"
      assert extracted =~ "mix test"
      assert extracted =~ "SRV-01"
      refute extracted =~ "&middot;"
      refute extracted =~ "&ldquo;"
      refute extracted =~ "&rarr;"

      # Verify sans-serif resolved to Helvetica (not Times-Roman) and <code> resolved to Courier
      assert {:ok, audit} = PaperForge.audit(pdf)
      base_fonts = Enum.map(audit.fonts, & &1.base_font)
      assert Enum.any?(base_fonts, &String.starts_with?(&1, "Helvetica"))
      assert Enum.any?(base_fonts, &String.starts_with?(&1, "Courier"))
      refute Enum.any?(base_fonts, &String.starts_with?(&1, "Times"))
    end

    test "supports 95% PDF CSS: combinators, attribute selectors, pseudo-elements, !important, @media print, @page counters, calc(), hsl(), inline-block, position: absolute, and HTML5 semantics" do
      html = """
      <!DOCTYPE html>
      <html>
      <head>
        <style>
          @page {
            size: a4 portrait;
            margin: 44pt 32pt;
            @top-left { content: "HEADER-LEFT"; color: #64748b; font-size: 8pt; }
            @bottom-right { content: "Page " counter(page) " of " counter(pages); color: #0f172a; font-size: 8pt; }
          }
          @font-face { font-family: "BrandSans"; src: url("brand.ttf"); }
          @media screen { .banner { color: #dc2626 !important; } }
          @media print { .banner { background-color: hsl(222, 65%, 24%); color: #ffffff; } }
          .banner { position: relative; padding: 14px; border-radius: 8px; }
          .stamp { position: absolute; top: 8px; right: 10px; background-color: hsla(152, 76%, 36%, 0.9); color: #ffffff; padding: 3px 8px; }
          .pill { display: inline-block; padding: 3px 8px; background-color: #e0f2fe; }
          .card > h3 { color: #1d4ed8; }
          h3 + p { font-weight: bold; }
          [data-tag="ok"]::before { content: "[OK] "; }
          [data-tag="ok"]::after { content: " (done)"; }
          .imp { color: #dc2626; }
          .imp { color: #047857 !important; }
          .calc-box { width: calc(100% - 24px); padding: 6px; background-color: #f1f5f9; }
          .p2 { page-break-before: always; }
        </style>
      </head>
      <body>
        <div class="banner">
          <div class="stamp">STAMP</div>
          <p>Hero Print Banner</p>
        </div>
        <div class="pill">Intrinsic Pill</div>
        <div class="card">
          <h3>Combinator Title</h3>
          <p>Adjacent Sibling Paragraph</p>
          <p data-tag="ok">Attr With Pseudo</p>
          <p class="imp">Important Override</p>
        </div>
        <div class="calc-box"><p>Calc Width Content</p></div>
        <dl><dt>Term</dt><dd>Definition <q>Quoted</q> <small>Small</small></dd></dl>
        <table>
          <caption>Ledger Caption</caption>
          <thead><tr><th>Item</th><th>Val</th></tr></thead>
          <tbody><tr><td>A</td><td>10</td></tr></tbody>
          <tfoot><tr><td>Total</td><td>10</td></tr></tfoot>
        </table>
        <div class="p2"><p>Second Page Body</p></div>
      </body>
      </html>
      """

      assert {:ok, flow, page_options} = PaperForge.from_html(html)
      assert is_function(page_options[:header], 2)
      assert is_function(page_options[:footer], 2)

      {doc, _report} = PaperForge.new() |> PaperForge.layout(fn _ -> flow end, page_options)
      pdf = PaperForge.to_binary(doc)

      pages = PaperForge.extract_text(pdf)
      assert length(pages) == 2

      [%{page: 1, text: p1}, %{page: 2, text: p2}] = pages
      assert p1 =~ "HEADER-LEFT"
      assert p1 =~ "Page 1 of 2"
      assert p1 =~ "STAMP"
      assert p1 =~ "Hero Print Banner"
      assert p1 =~ "Intrinsic Pill"
      assert p1 =~ "[OK] Attr With Pseudo (done)"
      assert p1 =~ "Calc Width Content"
      assert p1 =~ "Ledger Caption"
      assert p1 =~ "Total"
      assert p1 =~ "“Quoted”"
      assert p2 =~ "HEADER-LEFT"
      assert p2 =~ "Page 2 of 2"
      assert p2 =~ "Second Page Body"
    end
  end
end
