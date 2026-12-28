defmodule PaperForge.Release18HtmlCssEngineTest do
  use ExUnit.Case, async: true

  alias PaperForge.PDF.Inspection

  alias PaperForge.{Color, Flow}
  alias PaperForge.Import.{CSS, HTML}
  alias PaperForge.Layout.Visual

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
      assert box_opts[:border_width] == 0.75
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
      assert CSS.parse_grid_columns("120px 1fr") == {2, [90.0, :fill]}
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
      assert row_block.options[:gap] == 7.5
      assert row_block.options[:row_gap] == 6.0

      [card_a | _] = row_block.children
      assert card_a.type == :visual and card_a.content == :box
      assert card_a.options[:padding] == {7.5, 10.5}
      assert card_a.options[:border_radius] == 4.5
      assert card_a.options[:opacity] == 0.95
      assert card_a.options[:keep_together] == true
      assert card_a.options[:shadow][:dy] == 1.5
      assert card_a.options[:border_top][:width] == 2.25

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
      assert grid_block.options[:gap] == 9.0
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

      [%{page: 1, text: extracted}] = Inspection.extract_text(pdf_a)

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
      [%{page: 1, text: extracted}] = Inspection.extract_text(pdf)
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

      pages = Inspection.extract_text(pdf)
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

  describe "v1.8 HTML/CSS Engine Upgrades: @font-face, css_px_ratio, and grid-column span" do
    test "resolves custom @font-face families in CSS.to_options/2 and CSS.to_box_options/2" do
      styles = %{"font-family" => ~s("MyBrand", Helvetica, sans-serif), "font-size" => "14pt"}
      custom = %{"mybrand" => "MyBrand"}

      assert CSS.to_options(styles)[:font] == :helvetica
      assert CSS.to_options(styles, custom_fonts: custom)[:font] == "MyBrand"
      assert CSS.to_box_options(styles, custom_fonts: custom)[:font] == "MyBrand"
      assert CSS.inline_options(styles, custom_fonts: custom)[:font] == "MyBrand"
    end

    test "loads and embeds real @font-face TTF via HTML.to_document/2 and PaperForge.render_html/2" do
      html = """
      <!DOCTYPE html>
      <html>
      <head>
        <style>
          @font-face {
            font-family: "BrandMono";
            src: url("SFNSMono.ttf");
          }
          @font-face {
            font-family: "BlockedTraversal";
            src: url("../fonts/SFNSMono.ttf");
          }
          body { font-family: "BrandMono", Helvetica, sans-serif; font-size: 12pt; }
          .blocked { font-family: "BlockedTraversal", Helvetica, sans-serif; }
        </style>
      </head>
      <body>
        <p>Custom Embedded Font Heading</p>
        <p class="blocked">Fallback Text</p>
      </body>
      </html>
      """

      base_dir = Path.expand("../fixtures/fonts", __DIR__)

      assert {:ok, %PaperForge.Document{} = doc} =
               HTML.to_document(html, font_base_dir: base_dir, compress: false)

      assert {:ok, %PaperForge.Document{} = doc2} =
               PaperForge.render_html(html, font_base_dir: base_dir, compress: false)

      pdf = PaperForge.to_binary(doc)
      assert pdf == PaperForge.to_binary(doc2)
      assert String.starts_with?(pdf, "%PDF-")

      assert {:ok, audit} = PaperForge.audit(pdf)
      assert Enum.any?(audit.fonts, &(&1.embedded and String.contains?(&1.base_font, "SFNSMono")))

      [%{page: 1, text: extracted}] = Inspection.extract_text(pdf)
      assert extracted =~ "Custom Embedded Font Heading"
      assert extracted =~ "Fallback Text"

      # Ensure path traversal font was NOT registered
      assert {:ok, _flow, _page_opts, registered} =
               HTML.parse_document_with_fonts(html, font_base_dir: base_dir)

      assert length(registered) == 1
    end

    test "defaults to W3C 0.75 px -> pt ratio while supporting explicit css_px_ratio: 1.0 opt-in" do
      assert CSS.parse_length("16px") == 12.0
      assert CSS.parse_length("16px", css_px_ratio: 1.0) == 16.0
      assert CSS.parse_length("calc(16px + 4pt)") == 16.0
      assert CSS.parse_length("calc(16px + 4pt)", css_px_ratio: 1.0) == 20.0

      styles = %{"font-size" => "16px", "padding" => "16px 24px", "gap" => "8px"}
      assert CSS.to_options(styles)[:size] == 12.0
      assert CSS.to_options(styles, css_px_ratio: 1.0)[:size] == 16.0

      box_default = CSS.to_box_options(styles)
      assert box_default[:size] == 12.0
      assert box_default[:padding] == {12.0, 18.0}
      assert box_default[:gap] == 6.0

      box_1_to_1 = CSS.to_box_options(styles, css_px_ratio: 1.0)
      assert box_1_to_1[:size] == 16.0
      assert box_1_to_1[:padding] == {16.0, 24.0}
      assert box_1_to_1[:gap] == 8.0

      html = """
      <style>
        p { font-size: 16px; margin-bottom: 12px; }
      </style>
      <p>Scaled paragraph</p>
      """

      assert {:ok, flow_default, _} = PaperForge.from_html(html)
      assert {:ok, flow_1_to_1, _} = PaperForge.from_html(html, css_px_ratio: 1.0)
      assert {:ok, flow_parse_default} = HTML.parse(html)
      assert {:ok, flow_parse_1_to_1} = HTML.parse(html, css_px_ratio: 1.0)

      [p_default] = Enum.reverse(flow_default.blocks)
      [p_1_to_1] = Enum.reverse(flow_1_to_1.blocks)
      [p_parse_default] = Enum.reverse(flow_parse_default.blocks)
      [p_parse_1_to_1] = Enum.reverse(flow_parse_1_to_1.blocks)

      assert p_default.options[:size] == 12.0
      assert p_default.options[:space_after] == 9.0
      assert p_1_to_1.options[:size] == 16.0
      assert p_1_to_1.options[:space_after] == 12.0
      assert p_parse_default.options[:size] == 12.0
      assert p_parse_1_to_1.options[:size] == 16.0
    end

    test "supports grid-column: span N in CSS and block_grid layout with wrapping" do
      assert CSS.to_box_options(%{"grid-column" => "span 2"})[:grid_col_span] == 2
      assert CSS.to_box_options(%{"grid-column" => "1 / span 3"})[:grid_col_span] == 3
      assert CSS.to_box_options(%{"grid-column" => "1 / 3"})[:grid_col_span] == 2

      html = """
      <style>
        .grid-3 {
          display: grid;
          grid-template-columns: repeat(3, 1fr);
          gap: 10px;
        }
        .cell {
          padding: 6px;
          border: 1px solid #cbd5e1;
        }
        .wide {
          grid-column: span 2;
        }
      </style>
      <div class="grid-3">
        <div class="cell wide">Wide Header Span 2</div>
        <div class="cell">Side 1</div>
        <div class="cell">Row 2 Col 1</div>
        <div class="cell wide">Row 2 Wide Span 2</div>
        <div class="cell">Row 3 Col 1</div>
        <div class="cell">Row 3 Col 2</div>
        <div class="cell wide">Row 4 Wrapped Span 2</div>
      </div>
      """

      assert {:ok, flow, _page_opts} = HTML.parse_document(html)
      [grid_block] = Enum.reverse(flow.blocks)
      assert grid_block.type == :visual and grid_block.content == :block_grid
      assert grid_block.options[:columns] == 3

      [c1, c2, _c3, c4, _c5, _c6, c7] = grid_block.children
      assert c1.options[:grid_col_span] == 2
      assert is_nil(c2.options[:grid_col_span])
      assert c4.options[:grid_col_span] == 2
      assert c7.options[:grid_col_span] == 2

      # Measure in a 320pt wide container -> 3 columns of 101.6667pt + two 7.5pt gaps (10px * 0.75)
      doc = PaperForge.new()
      plan = Visual.measure(grid_block, 320.0, doc)
      [i1, i2, i3, i4, i5, i6, i7] = plan.items

      col_w = (320.0 - 15.0) / 3
      span2_w = col_w * 2 + 7.5

      # Row 1: [span 2 @ x=0] [span 1 @ x=span2_w + 7.5]
      assert_in_delta i1.x, 0.0, 0.01
      assert_in_delta i1.width, span2_w, 0.01
      assert_in_delta i2.x, span2_w + 7.5, 0.01
      assert_in_delta i2.width, col_w, 0.01
      assert_in_delta i1.y, i2.y, 0.01

      # Row 2: [span 1 @ x=0] [span 2 @ x=col_w + 7.5]
      assert_in_delta i3.x, 0.0, 0.01
      assert_in_delta i3.width, col_w, 0.01
      assert_in_delta i4.x, col_w + 7.5, 0.01
      assert_in_delta i4.width, span2_w, 0.01
      assert i3.y > i1.y

      # Row 3 has 2 single cells (cols 0 and 1); c7 (span 2) doesn't fit in col 2 -> wraps to Row 4!
      assert_in_delta i5.x, 0.0, 0.01
      assert_in_delta i6.x, col_w + 7.5, 0.01
      assert_in_delta i5.y, i6.y, 0.01
      assert_in_delta i7.x, 0.0, 0.01
      assert_in_delta i7.width, span2_w, 0.01
      assert i7.y > i5.y

      # End-to-end PDF render succeeds and extracts all text
      assert {:ok, rendered_doc} = PaperForge.render_html(html, compress: false)
      pdf = PaperForge.to_binary(rendered_doc)
      [%{page: 1, text: extracted}] = Inspection.extract_text(pdf)
      assert extracted =~ "Wide Header Span 2"
      assert extracted =~ "Row 4 Wrapped Span 2"
    end

    test "parses counter-reset / counter-increment ops and resolves counter() styles without dynamic atoms" do
      assert CSS.parse_counter_ops("section", 0) == [{"section", 0}]
      assert CSS.parse_counter_ops("clause 1 sub 0", 0) == [{"clause", 1}, {"sub", 0}]
      assert CSS.parse_counter_ops("section", 1) == [{"section", 1}]
      assert CSS.parse_counter_ops("step 2", 1) == [{"step", 2}]
      assert CSS.parse_counter_ops("countdown -1", 1) == [{"countdown", -1}]
      assert CSS.parse_counter_ops("none", 0) == []
      assert CSS.parse_counter_ops(nil, 0) == []

      counters = %{"clause" => 1, "sub" => 2, "article" => 4, "item" => 27}

      assert CSS.resolve_content(~s["Clause " counter(clause) "." counter(sub) " — "], counters) ==
               "Clause 1.2 — "

      assert CSS.resolve_content(~s["Article " counter(article, upper-roman) ". "], counters) ==
               "Article IV. "

      assert CSS.resolve_content(~s["(" counter(article, lower-roman) ") "], counters) == "(iv) "
      assert CSS.resolve_content(~s[counter(article, upper-alpha) "."], counters) == "D."
      assert CSS.resolve_content(~s[counter(item, lower-alpha) ")"], counters) == "aa)"
      assert CSS.resolve_content(~s[counter(missing, decimal)], counters) == "0"
      assert CSS.resolve_content("none", counters) == ""
    end

    test "renders CSS custom counters for legal articles and nested subsections to PDF" do
      html = """
      <!DOCTYPE html>
      <html>
      <head>
        <style>
          body {
            counter-reset: clause;
            font-family: Helvetica, sans-serif;
            font-size: 10pt;
          }
          .article {
            counter-increment: clause;
            counter-reset: sub;
            margin-bottom: 10px;
          }
          .article > h2::before {
            content: "Article " counter(clause, upper-roman) ". ";
          }
          .subclause {
            counter-increment: sub;
            counter-reset: item;
          }
          .subclause::before {
            content: counter(clause) "." counter(sub) " ";
          }
          .subclause::after {
            content: " [Ref " counter(clause, upper-alpha) "-" counter(sub, lower-roman) "]";
          }
          .point {
            counter-increment: item;
          }
          .point::before {
            content: "(" counter(item, lower-alpha) ") ";
          }
        </style>
      </head>
      <body>
        <section class="article">
          <h2>Definitions</h2>
          <p class="subclause">Agreement scope and parties.</p>
          <p class="point">Provider obligations.</p>
          <p class="point">Customer obligations.</p>
          <p class="subclause">Effective date and term.</p>
        </section>
        <section class="article">
          <h2>Confidentiality</h2>
          <p class="subclause">Non-disclosure covenant.</p>
        </section>
      </body>
      </html>
      """

      assert {:ok, rendered_doc} = PaperForge.render_html(html, compress: false)
      pdf = PaperForge.to_binary(rendered_doc)
      assert String.starts_with?(pdf, "%PDF-")

      [%{page: 1, text: extracted}] = Inspection.extract_text(pdf)
      normalized = String.replace(extracted, ~r/\s+/, " ")

      assert normalized =~ "Article I. Definitions"
      assert normalized =~ "1.1 Agreement scope and parties. [Ref A-i]"
      assert normalized =~ "(a) Provider obligations."
      assert normalized =~ "(b) Customer obligations."
      assert normalized =~ "1.2 Effective date and term. [Ref A-ii]"
      assert normalized =~ "Article II. Confidentiality"
      assert normalized =~ "2.1 Non-disclosure covenant. [Ref B-i]"
    end
  end

  describe "HTML/CSS layout upgrades" do
    @tiny_png_b64 "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="

    test "embeds PNG and SVG data URI images cleanly and skips invalid data URIs gracefully" do
      svg_utf8 =
        ~s(<svg xmlns="http://www.w3.org/2000/svg" width="40" height="20" viewBox="0 0 40 20"><rect x="0" y="0" width="40" height="20" fill="#0ea5e9"/></svg>)

      svg_b64 = Base.encode64(svg_utf8)

      html = """
      <!DOCTYPE html>
      <html>
      <body>
        <p>Inline Assets</p>
        <img src="data:image/png;base64,#{@tiny_png_b64}" style="width: 24px; height: 24px;" />
        <img src='data:image/svg+xml;utf8,#{svg_utf8}' style="width: 40px; height: 20px;" />
        <img src="data:image/svg+xml;base64,#{svg_b64}" style="width: 40px; height: 20px;" />
        <img src="data:image/png;base64,!!!not-valid-base64!!!" />
      </body>
      </html>
      """

      assert {:ok, flow, _page_opts} = HTML.parse_document(html)
      blocks = Enum.reverse(flow.blocks)

      image_blocks = Enum.filter(blocks, &(&1.type == :image))
      svg_blocks = Enum.filter(blocks, &(&1.type == :svg))

      assert length(image_blocks) == 1
      assert <<137, 80, 78, 71, _::binary>> = hd(image_blocks).content
      assert length(svg_blocks) == 2

      assert {:ok, doc} = PaperForge.render_html(html, compress: false)
      pdf = PaperForge.to_binary(doc)
      assert String.starts_with?(pdf, "%PDF-")
      assert pdf =~ "/Subtype /Image"

      [%{page: 1, text: extracted}] = Inspection.extract_text(pdf)
      assert extracted =~ "Inline Assets"
    end

    test "applies table column widths from <colgroup>/<col> and <th> styles" do
      html = """
      <!DOCTYPE html>
      <html>
      <head>
        <style>
          @page { size: a4; margin: 36pt; }
        </style>
      </head>
      <body>
        <table>
          <colgroup>
            <col style="width: 20%;" />
            <col style="width: 80%;" />
          </colgroup>
          <thead>
            <tr><th>Code</th><th>Description</th></tr>
          </thead>
          <tbody>
            <tr><td>A-1</td><td>Primary colgroup row</td></tr>
          </tbody>
        </table>

        <table>
          <thead>
            <tr>
              <th style="width: 30%;">Metric</th>
              <th>Details</th>
            </tr>
          </thead>
          <tbody>
            <tr><td>Latency</td><td>Sub-millisecond layout</td></tr>
          </tbody>
        </table>
      </body>
      </html>
      """

      assert {:ok, flow, _page_opts} = HTML.parse_document(html)
      [colgroup_table, th_table] = Enum.reverse(flow.blocks)

      assert [cg_w1, cg_w2] = colgroup_table.options[:column_widths]
      assert_in_delta cg_w1 / (cg_w1 + cg_w2), 0.20, 0.001
      assert_in_delta cg_w2 / (cg_w1 + cg_w2), 0.80, 0.001

      assert [th_w1, th_w2] = th_table.options[:column_widths]
      assert_in_delta th_w1 / (th_w1 + th_w2), 0.30, 0.001
      assert_in_delta th_w2 / (th_w1 + th_w2), 0.70, 0.001

      assert {:ok, doc} = PaperForge.render_html(html, compress: false)
      pdf = PaperForge.to_binary(doc)
      [%{page: 1, text: extracted}] = Inspection.extract_text(pdf)
      assert extracted =~ "Primary colgroup row"
      assert extracted =~ "Sub-millisecond layout"
    end

    test "auto-enables breakable: true on long top-level bordered sections so they split across pages" do
      paragraphs =
        Enum.map_join(1..45, "\n", fn idx ->
          "<p>Section paragraph #{idx} with enough text to occupy vertical space on the page.</p>"
        end)

      html = """
      <!DOCTYPE html>
      <html>
      <head>
        <style>
          @page { size: a4; margin: 40pt; }
          .section {
            border: 1px solid #cbd5e1;
            padding: 12px;
            background-color: #f8fafc;
          }
          .section p {
            margin-bottom: 10px;
            font-size: 11pt;
          }
        </style>
      </head>
      <body>
        <div class="section">
          #{paragraphs}
        </div>
      </body>
      </html>
      """

      assert {:ok, flow, _page_opts} = HTML.parse_document(html)
      [section_block] = Enum.reverse(flow.blocks)
      assert section_block.options[:breakable] == true

      assert {:ok, doc} = PaperForge.render_html(html, compress: false)
      pdf = PaperForge.to_binary(doc)
      pages = Inspection.extract_text(pdf)

      assert length(pages) >= 2
      assert hd(pages).text =~ "Section paragraph 1"
      assert List.last(pages).text =~ "Section paragraph 45"
    end

    test "centers inline-block via parent text-align: center and fixed-width blocks via margin: 0 auto" do
      html = """
      <!DOCTYPE html>
      <html>
      <body>
        <div style="text-align: center;">
          <div style="display: inline-block; padding: 4px 10px; background-color: #e0f2fe;">CENTERED BADGE</div>
        </div>
        <div style="width: 200px; margin: 0 auto; padding: 8px; border: 1px solid #94a3b8;">
          <p>CENTERED BOX</p>
        </div>
      </body>
      </html>
      """

      assert {:ok, flow, _page_opts} = HTML.parse_document(html)
      [badge_block, auto_box] = Enum.reverse(flow.blocks)

      assert badge_block.options[:width] == :intrinsic
      assert badge_block.options[:align] == :center
      assert auto_box.options[:width] == 150.0
      assert auto_box.options[:align] == :center

      assert {:ok, doc} = PaperForge.render_html(html, compress: false)
      pdf = PaperForge.to_binary(doc)
      [%{page: 1, text: extracted}] = Inspection.extract_text(pdf)
      assert extracted =~ "CENTERED BADGE"
      assert extracted =~ "CENTERED BOX"
    end

    test "sizes mixed flex rows with intrinsic badge and flex: 1 fill sibling" do
      html = """
      <!DOCTYPE html>
      <html>
      <head>
        <style>
          .endpoint-row {
            display: flex;
            align-items: center;
            gap: 10px;
          }
          .badge {
            display: inline-block;
            padding: 3px 8px;
            background-color: #0ea5e9;
            color: #ffffff;
            font-weight: bold;
          }
        </style>
      </head>
      <body>
        <div class="endpoint-row">
          <div class="badge">POST</div>
          <p style="flex: 1;">/v2/documents</p>
        </div>
        <div class="endpoint-row">
          <div style="padding: 3px 8px; border: 1px solid #cbd5e1;">GET</div>
          <p style="flex: 1;">/v2/status</p>
        </div>
      </body>
      </html>
      """

      assert {:ok, flow, _page_opts} = HTML.parse_document(html)
      [row_inline_block, row_implicit_badge] = Enum.reverse(flow.blocks)

      assert row_inline_block.options[:column_widths] == [:intrinsic, :fill]
      assert row_implicit_badge.options[:column_widths] == [:intrinsic, :fill]

      doc = PaperForge.new()
      plan = Visual.measure(row_inline_block, 400.0, doc)
      [badge_item, path_item] = plan.items

      assert badge_item.width < 80.0
      assert path_item.width > 300.0
      assert_in_delta badge_item.width + 7.5 + path_item.width, 400.0, 0.5

      assert {:ok, rendered_doc} = PaperForge.render_html(html, compress: false)
      pdf = PaperForge.to_binary(rendered_doc)
      [%{page: 1, text: extracted}] = Inspection.extract_text(pdf)
      assert extracted =~ "POST"
      assert extracted =~ "/v2/documents"
      assert extracted =~ "GET"
      assert extracted =~ "/v2/status"
    end

    test "supports max-width, overflow: hidden + max-height, white-space: nowrap, text-indent, align-self, and per-corner border-radius" do
      html = """
      <!DOCTYPE html>
      <html>
      <head>
        <style>
          .clamped {
            max-width: 180px;
            max-height: 36px;
            overflow: hidden;
            border: 1px solid #cbd5e1;
            border-top-left-radius: 12px;
            border-bottom-right-radius: 8px;
            padding: 6px;
          }
          .indented {
            text-indent: 18px;
          }
          .nowrap-line {
            white-space: nowrap;
          }
          .flex-align {
            display: flex;
            align-items: flex-start;
            gap: 10px;
          }
          .tall-col {
            min-height: 60px;
            border: 1px solid #e2e8f0;
            padding: 4px;
          }
          .self-end {
            align-self: flex-end;
            border: 1px solid #0284c7;
            padding: 4px;
          }
        </style>
      </head>
      <body>
        <div class="clamped">
          <p>Clamped box header</p>
          <p>Overflowing secondary line that gets clipped</p>
        </div>
        <p class="indented">Indented paragraph content.</p>
        <p class="nowrap-line">SingleLineNoWrapToken</p>
        <div class="flex-align">
          <div class="tall-col"><p>Tall</p></div>
          <div class="self-end"><p>Bottom Aligned</p></div>
        </div>
      </body>
      </html>
      """

      assert {:ok, flow, _page_opts} = HTML.parse_document(html)
      [clamped_box, indented_p, nowrap_p, flex_row] = Enum.reverse(flow.blocks)

      assert clamped_box.options[:max_width] == 135.0
      assert clamped_box.options[:max_height] == 27.0
      assert clamped_box.options[:overflow] == :hidden
      assert clamped_box.options[:border_radius] == {9.0, 0.0, 6.0, 0.0}
      assert is_nil(clamped_box.options[:breakable])

      assert indented_p.options[:text_indent] == 13.5
      assert nowrap_p.options[:white_space] == :nowrap

      [_tall_child, self_end_child] = flex_row.children
      assert self_end_child.options[:align_self] == :bottom

      doc = PaperForge.new()
      clamped_plan = Visual.measure(clamped_box, 400.0, doc)
      assert clamped_plan.width <= 135.01
      assert clamped_plan.height <= 27.01

      flex_plan = Visual.measure(flex_row, 300.0, doc)
      [tall_item, self_end_item] = flex_plan.items
      assert self_end_item.y > tall_item.y

      assert {:ok, rendered_doc} = PaperForge.render_html(html, compress: false)
      pdf = PaperForge.to_binary(rendered_doc)
      [%{page: 1, text: extracted}] = Inspection.extract_text(pdf)
      assert extracted =~ "Clamped box header"
      assert extracted =~ "Indented paragraph content."
      assert extracted =~ "SingleLineNoWrapToken"
      assert extracted =~ "Bottom Aligned"
    end
  end

  describe "CSS Paged Media 99% parity" do
    test "supports @page :first, :left, and :right margin box overrides" do
      html = """
      <!DOCTYPE html>
      <html>
      <head>
        <style>
          @page {
            size: a4;
            margin: 60pt 40pt;
            @top-left { content: "RUNNING HEADER"; font-size: 9pt; }
          }
          @page :first {
            @top-left { content: none; }
            @bottom-center { content: "COVER FOOTER"; font-size: 9pt; }
          }
          @page :left {
            @bottom-left { content: "EVEN PAGE " counter(page); font-size: 9pt; }
          }
          @page :right {
            @bottom-right { content: "ODD PAGE " counter(page); font-size: 9pt; }
          }
          .break { page-break-before: always; }
        </style>
      </head>
      <body>
        <p>Page One Body</p>
        <p class="break">Page Two Body</p>
        <p class="break">Page Three Body</p>
      </body>
      </html>
      """

      assert {:ok, _flow, page_opts} = HTML.parse_document(html)
      refute Keyword.has_key?(page_opts, :page_variants)
      assert is_function(page_opts[:header], 2)
      assert is_function(page_opts[:footer], 2)

      assert {:ok, doc} = PaperForge.render_html(html, compress: false)
      pdf = PaperForge.to_binary(doc)
      pages = Inspection.extract_text(pdf)
      assert length(pages) == 3

      [%{page: 1, text: p1}, %{page: 2, text: p2}, %{page: 3, text: p3}] = pages

      refute p1 =~ "RUNNING HEADER"
      assert p1 =~ "COVER FOOTER"
      assert p1 =~ "ODD PAGE 1"

      assert p2 =~ "RUNNING HEADER"
      assert p2 =~ "EVEN PAGE 2"
      refute p2 =~ "COVER FOOTER"

      assert p3 =~ "RUNNING HEADER"
      assert p3 =~ "ODD PAGE 3"
    end

    test "decodes data URI background-image with cover and center positioning" do
      html = """
      <!DOCTYPE html>
      <html>
      <head>
        <style>
          .hero {
            width: 160px;
            height: 80px;
            padding: 10px;
            background-image: url("data:image/png;base64,#{@tiny_png_b64}");
            background-size: cover;
            background-position: center;
          }
          .broken {
            width: 100px;
            height: 40px;
            background-image: url("data:image/png;base64,!!!invalid!!!");
          }
        </style>
      </head>
      <body>
        <div class="hero"><p>Hero Banner</p></div>
        <div class="broken"><p>Fallback Box</p></div>
      </body>
      </html>
      """

      assert {:ok, flow, _page_opts} = HTML.parse_document(html)
      [hero_box, broken_box] = Enum.reverse(flow.blocks)

      assert is_binary(hero_box.options[:background_image])
      assert <<137, 80, 78, 71, _::binary>> = hero_box.options[:background_image]
      assert hero_box.options[:background_size] == :cover
      assert hero_box.options[:background_position] == :center
      assert is_nil(broken_box.options[:background_image])

      assert {:ok, doc} = PaperForge.render_html(html, compress: false)
      pdf = PaperForge.to_binary(doc)
      assert pdf =~ "/Subtype /Image"
      [%{page: 1, text: extracted}] = Inspection.extract_text(pdf)
      assert extracted =~ "Hero Banner"
      assert extracted =~ "Fallback Box"
    end

    test "renders per-corner border-radius 4-value shorthand to PDF" do
      html = """
      <!DOCTYPE html>
      <html>
      <head>
        <style>
          .tab {
            padding: 8px 12px;
            background-color: #e2e8f0;
            border: 1px solid #64748b;
            border-radius: 10px 10px 0 0;
          }
        </style>
      </head>
      <body>
        <div class="tab"><p>Top Rounded Tab</p></div>
      </body>
      </html>
      """

      assert {:ok, flow, _page_opts} = HTML.parse_document(html)
      [tab_box] = Enum.reverse(flow.blocks)
      assert tab_box.options[:border_radius] == {7.5, 7.5, 0.0, 0.0}

      assert {:ok, doc} = PaperForge.render_html(html, compress: false)
      pdf = PaperForge.to_binary(doc)
      [%{page: 1, text: extracted}] = Inspection.extract_text(pdf)
      assert extracted =~ "Top Rounded Tab"
    end

    test "truncates with text-overflow: ellipsis and applies word-spacing" do
      html = """
      <!DOCTYPE html>
      <html>
      <head>
        <style>
          .ellipsis-box {
            width: 110px;
            padding: 4px;
            overflow: hidden;
          }
          .ellipsis-text {
            white-space: nowrap;
            overflow: hidden;
            text-overflow: ellipsis;
          }
          .spaced {
            word-spacing: 6px;
          }
        </style>
      </head>
      <body>
        <div class="ellipsis-box">
          <p class="ellipsis-text">This is an extraordinarily long single line that must truncate cleanly</p>
        </div>
        <p class="spaced">Wide spaced words</p>
      </body>
      </html>
      """

      assert {:ok, flow, _page_opts} = HTML.parse_document(html)
      [box, spaced_p] = Enum.reverse(flow.blocks)
      [inner_p] = box.children
      assert inner_p.options[:text_overflow] == :ellipsis
      assert inner_p.options[:white_space] == :nowrap
      assert spaced_p.options[:word_spacing] == 4.5

      assert {:ok, doc} = PaperForge.render_html(html, compress: false)
      pdf = PaperForge.to_binary(doc)
      [%{page: 1, text: extracted}] = Inspection.extract_text(pdf)
      assert extracted =~ "..."
      refute extracted =~ "truncate cleanly"
      assert extracted =~ "Wide"
    end

    test "renders transform: rotate(-25deg) stamp box to PDF" do
      html = """
      <!DOCTYPE html>
      <html>
      <head>
        <style>
          .stamp {
            width: 140px;
            padding: 8px;
            border: 2px solid #dc2626;
            color: #dc2626;
            transform: rotate(-25deg);
          }
        </style>
      </head>
      <body>
        <div class="stamp"><p>APPROVED</p></div>
      </body>
      </html>
      """

      assert {:ok, flow, _page_opts} = HTML.parse_document(html)
      [stamp_box] = Enum.reverse(flow.blocks)
      assert stamp_box.options[:rotate] == -25.0

      assert {:ok, doc} = PaperForge.render_html(html, compress: false)
      pdf = PaperForge.to_binary(doc)
      assert pdf =~ " cm\n"
      [%{page: 1, text: extracted}] = Inspection.extract_text(pdf)
      assert extracted =~ "APPROVED"
    end

    test "renders 3-stop angled linear-gradient and radial-gradient" do
      html = """
      <!DOCTYPE html>
      <html>
      <head>
        <style>
          .angled {
            padding: 12px;
            background: linear-gradient(135deg, #0f172a, #1d4ed8, #0ea5e9);
            color: #ffffff;
          }
          .radial {
            padding: 12px;
            background: radial-gradient(#0ea5e9, #0f172a);
            color: #ffffff;
          }
        </style>
      </head>
      <body>
        <div class="angled"><p>Angled Multi Stop</p></div>
        <div class="radial"><p>Radial Glow</p></div>
      </body>
      </html>
      """

      assert {:ok, flow, _page_opts} = HTML.parse_document(html)
      [angled_box, radial_box] = Enum.reverse(flow.blocks)

      assert angled_box.options[:background_gradient][:angle] == 135.0
      assert length(angled_box.options[:background_gradient][:stops]) == 3
      assert radial_box.options[:background_gradient][:type] == :radial

      assert {:ok, doc} = PaperForge.render_html(html, compress: false)
      pdf = PaperForge.to_binary(doc)
      assert pdf =~ "W n"
      assert pdf =~ " rg\n"
      [%{page: 1, text: extracted}] = Inspection.extract_text(pdf)
      assert extracted =~ "Angled Multi Stop"
      assert extracted =~ "Radial Glow"
    end

    test "lays out 2D grid with template-areas, grid-area, row span, and rows" do
      html = """
      <!DOCTYPE html>
      <html>
      <head>
        <style>
          .shell {
            display: grid;
            grid-template-columns: 120px 1fr;
            grid-template-rows: 36px 80px;
            grid-template-areas: "hdr hdr" "nav main";
            gap: 8px;
          }
          .hdr { grid-area: hdr; background-color: #0f172a; color: #ffffff; padding: 6px; }
          .nav { grid-area: nav; background-color: #e2e8f0; padding: 6px; }
          .main { grid-area: main; background-color: #f8fafc; padding: 6px; }
          .spanned-grid {
            display: grid;
            grid-template-columns: 1fr 1fr;
            gap: 6px;
          }
          .tall { grid-row: span 2; border: 1px solid #94a3b8; padding: 4px; }
          .cell { border: 1px solid #cbd5e1; padding: 4px; }
        </style>
      </head>
      <body>
        <div class="shell">
          <div class="hdr"><p>Shell Header</p></div>
          <div class="nav"><p>Sidebar Nav</p></div>
          <div class="main"><p>Main Content</p></div>
        </div>
        <div class="spanned-grid">
          <div class="tall"><p>Tall Span 2</p></div>
          <div class="cell"><p>Top Right</p></div>
          <div class="cell"><p>Bottom Right</p></div>
        </div>
      </body>
      </html>
      """

      assert {:ok, flow, _page_opts} = HTML.parse_document(html)
      [shell_grid, spanned_grid] = Enum.reverse(flow.blocks)

      assert shell_grid.options[:grid_areas]["hdr"] == {0, 0, 1, 2}
      assert shell_grid.options[:grid_areas]["nav"] == {1, 0, 1, 1}
      assert shell_grid.options[:grid_areas]["main"] == {1, 1, 1, 1}
      assert shell_grid.options[:row_heights] == [27.0, 60.0]

      [tall_child | _] = spanned_grid.children
      assert tall_child.options[:grid_row_span] == 2

      doc = PaperForge.new()
      shell_plan = Visual.measure(shell_grid, 400.0, doc)
      [hdr_item, nav_item, main_item] = shell_plan.items
      assert_in_delta hdr_item.width, 400.0, 0.5
      assert nav_item.y > hdr_item.y
      assert_in_delta nav_item.y, main_item.y, 0.5
      assert main_item.x > nav_item.x

      assert {:ok, rendered} = PaperForge.render_html(html, compress: false)
      pdf = PaperForge.to_binary(rendered)
      [%{page: 1, text: extracted}] = Inspection.extract_text(pdf)
      assert extracted =~ "Shell Header"
      assert extracted =~ "Sidebar Nav"
      assert extracted =~ "Main Content"
      assert extracted =~ "Tall Span 2"
    end

    test "evaluates min(), max(), clamp() and vw, vh, ch units" do
      html = """
      <!DOCTYPE html>
      <html>
      <head>
        <style>
          .sized {
            width: clamp(120px, 50vw, 240px);
            min-height: max(24px, 4vh);
            max-width: min(300px, 80vw);
            padding: 2ch;
            border: 1px solid #cbd5e1;
          }
        </style>
      </head>
      <body>
        <div class="sized"><p>Responsive Math Box</p></div>
      </body>
      </html>
      """

      assert {:ok, flow, _page_opts} = HTML.parse_document(html)
      [sized_box] = Enum.reverse(flow.blocks)

      assert sized_box.options[:width] == 180.0
      assert_in_delta sized_box.options[:min_height], 33.68, 0.5
      assert sized_box.options[:max_width] == 225.0
      assert sized_box.options[:padding] == 11.0

      assert {:ok, doc} = PaperForge.render_html(html, compress: false)
      pdf = PaperForge.to_binary(doc)
      [%{page: 1, text: extracted}] = Inspection.extract_text(pdf)
      assert extracted =~ "Responsive Math Box"
    end

    test "matches :first-of-type, :last-of-type, :nth-of-type, :nth-last-child and ignores @keyframes/:hover" do
      html = """
      <!DOCTYPE html>
      <html>
      <head>
        <style>
          @keyframes fadeIn {
            from { opacity: 0; }
            to { opacity: 1; }
          }
          .item:hover { color: #ff00ff; }
          .wrap p:first-of-type { color: #dc2626; }
          .wrap p:nth-of-type(even) { font-weight: bold; }
          .wrap p:last-of-type { font-style: italic; }
          .wrap :nth-last-child(1) { font-size: 14pt; }
        </style>
      </head>
      <body>
        <div class="wrap">
          <div>Leading Div</div>
          <p class="item">First Para</p>
          <p class="item">Second Para</p>
          <p class="item">Third Para</p>
        </div>
      </body>
      </html>
      """

      assert {:ok, flow, _page_opts} = HTML.parse_document(html)
      [_div_block, p1, p2, p3] = Enum.reverse(flow.blocks)

      assert p1.options[:color] == Color.rgb255(220, 38, 38)
      assert p2.options[:weight] == :bold
      assert p3.options[:style] == :italic
      assert p3.options[:size] == 14.0

      assert {:ok, doc} = PaperForge.render_html(html, compress: false)
      pdf = PaperForge.to_binary(doc)
      [%{page: 1, text: extracted}] = Inspection.extract_text(pdf)
      assert extracted =~ "First Para"
      assert extracted =~ "Second Para"
      assert extracted =~ "Third Para"
    end
  end
end
