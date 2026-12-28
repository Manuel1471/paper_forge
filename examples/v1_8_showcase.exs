# PaperForge v1.8.0 — Solstice Grid Technologies FY2026 Executive Report
#
# Full-engine showcase exercising themes, asymmetric full-height sidebars,
# custom vector SVG logos, QR codes, barcodes, gradient hero cards with
# anchored badges, KPI cards, sparklines, rich inline typography, flex_wrap
# tags, callouts, stacked bar + donut + horizontal bar charts, striped tables,
# timelines, native vector math, conditional running headers, outlines,
# Bates stamping, stream optimization, and 2-up imposition.
#
# Run with:
#   mix run examples/v1_8_showcase.exs

alias PaperForge.{Color, Flow}

# --- Brand Palette (Solstice Grid Technologies, Inc.) ---
navy = Color.rgb(0.06, 0.13, 0.23)
navy_light = Color.rgb(0.11, 0.21, 0.34)
teal = Color.rgb(0.04, 0.56, 0.53)
emerald = Color.rgb(0.05, 0.50, 0.34)
amber = Color.rgb(0.84, 0.46, 0.03)
indigo = Color.rgb(0.24, 0.27, 0.72)
slate = Color.rgb(0.38, 0.44, 0.51)
rule_gray = Color.rgb(0.84, 0.87, 0.91)
soft_bg = Color.rgb(0.95, 0.97, 0.99)
white = Color.white()
mint_hl = Color.rgb(0.84, 0.96, 0.90)
gold_hl = Color.rgb(0.99, 0.94, 0.76)

# Custom vector SVG brand emblem
brand_logo_svg = """
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 120 34">
  <rect x="0" y="2" width="30" height="30" rx="7" fill="#0B8F87"/>
  <circle cx="15" cy="17" r="7" fill="none" stroke="#FFFFFF" stroke-width="2.2"/>
  <line x1="15" y1="6" x2="15" y2="10" stroke="#FFFFFF" stroke-width="2"/>
  <line x1="15" y1="24" x2="15" y2="28" stroke="#FFFFFF" stroke-width="2"/>
  <line x1="4" y1="17" x2="8" y2="17" stroke="#FFFFFF" stroke-width="2"/>
  <line x1="22" y1="17" x2="26" y2="17" stroke="#FFFFFF" stroke-width="2"/>
  <text x="38" y="16" font-family="Helvetica" font-weight="bold" font-size="13" fill="#FFFFFF">SOLSTICE</text>
  <text x="38" y="28" font-family="Helvetica" font-size="8" fill="#8FB3D9">GRID TECHNOLOGIES</text>
</svg>
"""

# --- Consistent FY2026 Financial Data (all totals sum cleanly to $48.6M) ---
# Q1: 6.4 + 2.6 + 1.2 = 10.2M
# Q2: 7.3 + 2.9 + 1.4 = 11.6M
# Q3: 8.1 + 3.2 + 1.5 = 12.8M
# Q4: 9.0 + 3.4 + 1.6 = 14.0M
# FY: 30.8 + 12.1 + 5.7 = 48.6M
revenue_by_line = [
  {"GridOS SaaS", [{"Q1", 6.4}, {"Q2", 7.3}, {"Q3", 8.1}, {"Q4", 9.0}]},
  {"Storage Dispatch", [{"Q1", 2.6}, {"Q2", 2.9}, {"Q3", 3.2}, {"Q4", 3.4}]},
  {"Edge Telemetry", [{"Q1", 1.2}, {"Q2", 1.4}, {"Q3", 1.5}, {"Q4", 1.6}]}
]

regional_mix = [
  {"North America", 26.2},
  {"Europe", 13.6},
  {"LATAM", 5.4},
  {"APAC", 3.4}
]

gross_margins = [
  {"GridOS SaaS", 84},
  {"Storage Dispatch", 71},
  {"Advisory Services", 62},
  {"Edge Telemetry", 48}
]

mrr_trend = [2.8, 3.0, 3.1, 3.3, 3.4, 3.6, 3.7, 3.9, 4.0, 4.1, 4.3, 4.4]

milestones = [
  %{
    date: "FEB 2026",
    title: "ERCOT 2.1 GW Utility Battery Fleet Go-Live",
    description:
      "Commissioned automated sub-second frequency regulation across 14 Texas utility substations."
  },
  %{
    date: "MAY 2026",
    title: "NordPool & Continental Europe Expansion",
    description:
      "Opened Zurich operations hub and onboarded 19 municipal wind-storage operators across Sweden and Germany."
  },
  %{
    date: "SEP 2026",
    title: "GridOS 4.0 Predictive Load Balancing Launch",
    description:
      "Reduced renewable curtailment by 18.4% across customer fleets while lifting SaaS gross margin to 84%."
  },
  %{
    date: "DEC 2026",
    title: "Audited FY2026 Close — $48.6M Revenue & Debt-Free Balance Sheet",
    description:
      "Closed Q4 at $14.0M quarterly revenue with $11.8M free cash flow and 124% net revenue retention."
  }
]

# --- Conditional Running Header & Footer ---
header_fn = fn page, ctx ->
  section = ctx.current_heading || "FY2026 Investor & Operations Report"

  page
  |> PaperForge.Page.text("SOLSTICE GRID TECHNOLOGIES  |  #{section}",
    x: 42,
    y: 22,
    size: 8,
    color: slate
  )
  |> PaperForge.Page.line(
    x1: 42,
    y1: 31,
    x2: page.width - 42,
    y2: 31,
    line_width: 0.5,
    stroke_color: rule_gray
  )
end

footer_fn = fn page, ctx ->
  left_x = if ctx.page_number == 1, do: 196, else: 42

  page
  |> PaperForge.Page.line(
    x1: left_x,
    y1: page.height - 34,
    x2: page.width - 42,
    y2: page.height - 34,
    line_width: 0.5,
    stroke_color: rule_gray
  )
  |> PaperForge.Page.text(
    "Solstice Grid Technologies, Inc.  •  Confidential Investor Report (FY2026)",
    x: left_x,
    y: page.height - 22,
    size: 7.5,
    color: slate
  )
  |> PaperForge.Page.text("Page #{ctx.page_number} of #{ctx.total_pages}",
    x: page.width - 96,
    y: page.height - 22,
    size: 7.5,
    color: slate
  )
end

# --- Page 1 Full-Height Left Sidebar ---
sidebar_content = fn flow ->
  flow
  |> Flow.svg(brand_logo_svg, width: 136, height: 38, space_after: 14)
  |> Flow.badge("FY2026 AUDITED",
    background_color: teal,
    color: white,
    size: 7.5,
    padding: 5,
    border_radius: 4
  )
  |> Flow.spacer(12)
  |> Flow.divider(color: Color.rgb(0.20, 0.30, 0.44), width: 0.6, space_after: 12)
  |> Flow.paragraph("OPERATIONAL HEALTH",
    size: 7.5,
    font: :helvetica_bold,
    color: Color.rgb(0.56, 0.74, 0.90),
    space_after: 8
  )
  |> Flow.progress_bar(99.9,
    label: "GridOS Uptime SLA",
    color: teal,
    track_color: navy_light,
    label_color: white,
    height: 6
  )
  |> Flow.spacer(6)
  |> Flow.progress_bar(94,
    label: "Clean Dispatch Share",
    color: emerald,
    track_color: navy_light,
    label_color: white,
    height: 6
  )
  |> Flow.spacer(6)
  |> Flow.progress_bar(84,
    label: "SaaS Gross Margin",
    color: amber,
    track_color: navy_light,
    label_color: white,
    height: 6
  )
  |> Flow.spacer(14)
  |> Flow.divider(color: Color.rgb(0.20, 0.30, 0.44), width: 0.6, space_after: 12)
  |> Flow.paragraph("CORPORATE PROFILE",
    size: 7.5,
    font: :helvetica_bold,
    color: Color.rgb(0.56, 0.74, 0.90),
    space_after: 6
  )
  |> Flow.paragraph(
    "HQ: Austin, TX & Zurich\nEmployees: 184 FTE\nCustomers: 68 Utilities\nManaged Assets: 14.2 GW\nCash Balance: $34.2M\nLong-Term Debt: $0.0M",
    size: 8.2,
    line_height: 13,
    color: Color.rgb(0.84, 0.89, 0.95),
    space_after: 16
  )
  |> Flow.divider(color: Color.rgb(0.20, 0.30, 0.44), width: 0.6, space_after: 12)
  |> Flow.paragraph("DIGITAL DATA ROOM",
    size: 7.5,
    font: :helvetica_bold,
    color: Color.rgb(0.56, 0.74, 0.90),
    space_after: 6
  )
  |> Flow.box(
    [
      background_color: white,
      border_radius: 6,
      padding: 6,
      width: 84,
      space_after: 6
    ],
    fn f ->
      Flow.qr_code(f, "https://ir.solsticegrid.io/fy2026", size: 72)
    end
  )
  |> Flow.paragraph("Scan for audited XBRL statements & ESG telemetry.",
    size: 7.5,
    line_height: 10.5,
    color: Color.rgb(0.72, 0.80, 0.90)
  )
end

# --- Build the 3-Page Report ---
{document, _report} =
  PaperForge.new(theme: :corporate, compress: true)
  |> PaperForge.PDF.Transformation.update_metadata(
    title: "Solstice Grid Technologies — FY2026 Investor & Operations Report",
    author: "Solstice Grid Technologies, Inc.",
    subject: "FY2026 Financial Performance, Regional Revenue & Grid Operations",
    keywords: ["Solstice Grid", "FY2026", "Clean Energy", "SaaS", "Investor Report"]
  )
  |> PaperForge.layout(
    fn flow ->
      flow
      # ==================== PAGE 1: EXECUTIVE PULSE ====================
      |> Flow.box(
        [
          background_gradient: [from: navy, to: navy_light, direction: :horizontal],
          border_radius: 10,
          padding: [13, 16, 13, 16],
          shadow: [dx: 2, dy: -2, opacity: 0.14],
          space_after: 9
        ],
        fn f ->
          f
          |> Flow.badge("AUDITED Q4",
            anchor: :top_right,
            background_color: emerald,
            color: white,
            size: 7.5,
            padding: 4,
            border_radius: 4
          )
          |> Flow.paragraph("ANNUAL INVESTOR & OPERATIONS REPORT",
            size: 7.5,
            font: :helvetica_bold,
            color: Color.rgb(0.52, 0.84, 0.82),
            space_after: 3
          )
          |> Flow.paragraph("FY2026 Financial & Grid Performance",
            size: 15.5,
            font: :helvetica_bold,
            color: white,
            space_after: 4
          )
          |> Flow.paragraph(
            "Solstice Grid Technologies closed FY2026 at $48.6M in audited revenue (+31.4% YoY) with 28.4% EBITDA margin and 14.2 GW of utility storage under automated dispatch.",
            size: 8.6,
            line_height: 12,
            color: Color.rgb(0.83, 0.89, 0.95),
            space_after: 0
          )
        end
      )
      |> Flow.row([gap: 8, valign: :stretch, space_after: 9], fn f ->
        f
        |> Flow.kpi_card("FY2026 Revenue", "$48.6M",
          delta: "+31.4% YoY",
          trend: :up,
          padding: 9,
          theme: :corporate
        )
        |> Flow.kpi_card("EBITDA Margin", "28.4%",
          delta: "+410 bps",
          trend: :up,
          padding: 9,
          theme: :corporate
        )
        |> Flow.kpi_card("Active Capacity", "14.2 GW",
          delta: "+3.8 GW",
          trend: :up,
          padding: 9,
          theme: :corporate
        )
      end)
      |> Flow.box(
        [
          background_color: soft_bg,
          border_left: [width: 3, color: teal, style: :solid],
          border_radius: 6,
          padding: [8, 12, 8, 12],
          space_after: 9
        ],
        fn f ->
          f
          |> Flow.paragraph(
            "Monthly Recurring Revenue (MRR) Trajectory — Jan to Dec 2026 ($2.8M to $4.4M)",
            size: 8.4,
            font: :helvetica_bold,
            color: navy,
            space_after: 4
          )
          |> Flow.sparkline(mrr_trend,
            height: 20,
            color: teal,
            fill: true,
            endpoint_dot: true,
            smooth: true
          )
        end
      )
      |> Flow.rich_text(
        [
          {"Executive Summary: ", bold: true, color: navy},
          {"Enterprise utility adoption drove ", []},
          {"+31.4% YoY revenue growth", bold: true, background: mint_hl, color: emerald},
          {" while expanding software mix to ", []},
          {"63.4% of total revenue", underline: true, color: navy},
          {". Net Revenue Retention reached ", []},
          {"124%", bold: true, background: gold_hl, color: navy},
          {"1", superscript: true, color: slate},
          {" across 68 utility operators. Full SEC/IFRS schedules are published at ", []},
          {"ir.solsticegrid.io/fy2026",
           color: teal, underline: true, href: "https://ir.solsticegrid.io/fy2026"},
          {".", []}
        ],
        size: 8.8,
        line_height: 13,
        space_after: 9
      )
      |> Flow.paragraph("ACTIVE ISO / RTO MARKETS & CERTIFICATIONS",
        size: 7.5,
        font: :helvetica_bold,
        color: slate,
        space_after: 5
      )
      |> Flow.row([flex_wrap: true, gap: 5, row_gap: 5, space_after: 9], fn f ->
        f
        |> Flow.badge("ERCOT Texas", variant: :info, size: 7.5, padding: 4)
        |> Flow.badge("CAISO California", variant: :info, size: 7.5, padding: 4)
        |> Flow.badge("PJM Mid-Atlantic", variant: :neutral, size: 7.5, padding: 4)
        |> Flow.badge("NordPool EU", variant: :success, size: 7.5, padding: 4)
        |> Flow.badge("CENACE Mexico", variant: :warning, size: 7.5, padding: 4)
        |> Flow.badge("AEMO Australia", variant: :neutral, size: 7.5, padding: 4)
        |> Flow.badge("SOC 2 Type II", variant: :success, size: 7.5, padding: 4)
        |> Flow.badge("ISO 27001", variant: :success, size: 7.5, padding: 4)
      end)
      |> Flow.callout(
        "Solstice generated $11.8M in Free Cash Flow (24.3% FCF margin) in FY2026, ending the year with $34.2M in cash and zero long-term debt — fully funding our 2027 European expansion without dilution.",
        title: "CFO Balance Sheet Note",
        variant: :success,
        padding: 9,
        theme: :corporate,
        space_after: 5
      )
      |> Flow.paragraph(
        "1. Net Revenue Retention (NRR) is calculated on trailing 12-month GridOS SaaS & Storage Dispatch recurring contracts.",
        size: 7.2,
        color: slate,
        space_after: 0
      )

      # ==================== PAGE 2: REVENUE & UNIT ECONOMICS ====================
      |> Flow.page_break()
      |> Flow.heading("Revenue Architecture & Regional Mix",
        level: 1,
        size: 20,
        space_before: 2,
        space_after: 6
      )
      |> Flow.divider(
        label: "QUARTERLY REVENUE BY PRODUCT LINE ($M)",
        style: :dashed,
        space_after: 8
      )
      |> Flow.chart(revenue_by_line,
        chart_type: :stacked_bar,
        title: "FY2026 Quarterly Revenue Progression ($M USD)",
        height: 158,
        bar_radius: 3,
        colors: [navy, teal, indigo],
        value_formatter: :currency,
        annotations: [
          %{value: 14.0, label: "$14M Q4 Target", color: amber, style: :dashed}
        ],
        space_after: 10
      )
      |> Flow.row([gap: 12, valign: :stretch, space_after: 10], fn f ->
        f
        |> Flow.chart(regional_mix,
          chart_type: :donut,
          title: "Revenue by Region ($M)",
          height: 138,
          colors: [navy, teal, indigo, amber],
          center_value: "$48.6M",
          center_label: "FY2026 Total"
        )
        |> Flow.chart(gross_margins,
          chart_type: :horizontal_bar,
          title: "Gross Margin by Segment (%)",
          height: 138,
          colors: [emerald, teal, indigo, amber],
          bar_radius: 3,
          value_formatter: :percent
        )
      end)
      |> Flow.heading("Consolidated Quarterly P&L (USD Millions)",
        level: 2,
        size: 15,
        space_before: 4,
        space_after: 5
      )
      |> Flow.table(
        ["Line Item", "Q1 2026", "Q2 2026", "Q3 2026", "Q4 2026", "FY 2026"],
        [
          ["GridOS SaaS", "$6.4M", "$7.3M", "$8.1M", "$9.0M", "$30.8M"],
          ["Storage Dispatch", "$2.6M", "$2.9M", "$3.2M", "$3.4M", "$12.1M"],
          ["Edge Telemetry", "$1.2M", "$1.4M", "$1.5M", "$1.6M", "$5.7M"],
          [
            Flow.cell("Total Revenue", color: navy),
            Flow.cell("$10.2M", color: navy),
            Flow.cell("$11.6M", color: navy),
            Flow.cell("$12.8M", color: navy),
            Flow.cell("$14.0M", color: navy),
            Flow.cell("$48.6M", color: emerald, fill_color: mint_hl)
          ],
          ["Gross Profit (76.1%)", "$7.6M", "$8.8M", "$9.8M", "$10.8M", "$37.0M"],
          ["Adjusted EBITDA (28.4%)", "$2.6M", "$3.2M", "$3.7M", "$4.3M", "$13.8M"],
          ["Free Cash Flow (24.3%)", "$2.1M", "$2.7M", "$3.2M", "$3.8M", "$11.8M"]
        ],
        striped: true,
        padding_x: 8,
        padding_y: 4.5,
        space_after: 4
      )

      # ==================== PAGE 3: ROADMAP, DISPATCH MODEL & GOVERNANCE ====================
      |> Flow.page_break()
      |> Flow.heading("Strategic Delivery & Dispatch Model",
        level: 1,
        size: 20,
        space_before: 2,
        space_after: 8
      )
      |> Flow.box(
        [
          breakable: true,
          background_color: soft_bg,
          border_color: rule_gray,
          border_width: 0.75,
          border_radius: 8,
          padding: [10, 14, 10, 14],
          space_after: 12
        ],
        fn f ->
          f
          |> Flow.paragraph("2026 OPERATIONAL MILESTONES",
            size: 8.5,
            font: :helvetica_bold,
            color: navy,
            space_after: 6
          )
          |> Flow.timeline(milestones, color: teal, theme: :corporate)
        end
      )
      |> Flow.heading("GridOS 4.0 Dispatch Optimization Objective",
        level: 2,
        size: 15,
        space_before: 4,
        space_after: 6
      )
      |> Flow.box(
        [
          background_color: soft_bg,
          border_left: [width: 3, color: indigo, style: :solid],
          border_radius: 6,
          padding: [10, 14, 10, 14],
          space_after: 12
        ],
        fn f ->
          f
          |> Flow.paragraph(
            "Every 250ms, GridOS 4.0 solves the multi-node storage dispatch objective across connected substations:",
            size: 9,
            color: slate,
            space_after: 8
          )
          |> Flow.math(
            {:row,
             [
               {:symbol, "J(T) = "},
               {:integral, {:symbol, "0"}, {:symbol, "T"},
                {:fraction,
                 {:row,
                  [
                    {:subscript, {:symbol, "P"}, {:symbol, "t"}},
                    {:symbol, " * "},
                    {:subscript, {:symbol, "c"}, {:symbol, "t"}}
                  ]}, {:subscript, {:symbol, "e"}, {:symbol, "t"}}}, "t"}
             ]},
            size: 13,
            align: :center,
            color: navy,
            space_after: 6
          )
          |> Flow.paragraph(
            "Where P_t is net megawatt dispatch in interval t, c_t is real-time locational marginal price ($/MWh), and eta_t is round-trip battery efficiency.",
            size: 8.2,
            color: slate,
            space_after: 0
          )
        end
      )
      |> Flow.divider(label: "AUDIT & DOCUMENT CONTROL", style: :solid, space_after: 12)
      |> Flow.row([column_widths: ["66%", "34%"], gap: 14, valign: :middle], fn f ->
        f
        |> Flow.box(
          [
            background_color: white,
            border_color: rule_gray,
            border_width: 0.75,
            border_radius: 6,
            padding: [10, 12, 10, 12]
          ],
          fn inner ->
            inner
            |> Flow.paragraph("Independent Audit & Governance Attestation",
              size: 9,
              font: :helvetica_bold,
              color: navy,
              space_after: 4
            )
            |> Flow.paragraph(
              "Financial figures for the fiscal year ended December 31, 2026 have been audited in accordance with US GAAP and IFRS S2 climate-disclosure guidelines. Approved by the Audit Committee on January 18, 2027.",
              size: 8.2,
              line_height: 12,
              color: slate,
              space_after: 0
            )
          end
        )
        |> Flow.box(
          [
            background_color: soft_bg,
            border_color: rule_gray,
            border_width: 0.75,
            border_radius: 6,
            padding: [8, 10, 8, 10]
          ],
          fn inner ->
            inner
            |> Flow.paragraph("FILING CONTROL ID",
              size: 7.5,
              font: :helvetica_bold,
              color: slate,
              space_after: 4
            )
            |> Flow.barcode("2026048612", width: 140, height: 34, space_after: 4)
            |> Flow.paragraph("SGT-FY2026-048612",
              size: 7.5,
              font: :courier,
              color: navy,
              space_after: 0
            )
          end
        )
      end)
    end,
    margins: [top: 38, right: 34, bottom: 44, left: 34],
    header: %{first: nil, default: header_fn},
    footer: footer_fn,
    sidebar: [
      width: 176,
      side: :left,
      background: navy,
      padding: 18,
      gap: 20,
      pages: :first,
      content: sidebar_content
    ]
  )

File.mkdir_p!("tmp")
output_path = "tmp/v1_8_showcase.pdf"
nup_path = "tmp/v1_8_showcase_2up.pdf"

# Post-processing with PaperForge.PDF.Editor:
# 1) Add navigable PDF bookmarks/outlines
{:ok, outlined_doc} =
  PaperForge.PDF.Editor.set_outlines(document, [
    %{title: "1. Executive Summary & FY2026 Pulse", page: 1},
    %{title: "2. Revenue Architecture & Regional Mix", page: 2},
    %{title: "3. Strategic Milestones & Dispatch Model", page: 3}
  ])

# 2) Stamp Bates control numbers on pages 2-3
{:ok, stamped_doc} =
  PaperForge.PDF.Editor.add_bates_numbers(outlined_doc, "SGT-2026-",
    position: :top_right,
    margin: 18,
    size: 7.5,
    color: slate,
    pages: 2..3
  )

# 3) Optimize streams & objects
{:ok, optimized_doc, opt_report} = PaperForge.PDF.Editor.optimize_with_report(stamped_doc)
pdf = PaperForge.to_binary(optimized_doc)
File.write!(output_path, pdf)

# 4) Generate a 2-up executive handout sheet
{:ok, nup_doc} = PaperForge.PDF.Editor.n_up(optimized_doc, 2, border: true)
nup_pdf = PaperForge.to_binary(nup_doc)
File.write!(nup_path, nup_pdf)

audit = PaperForge.audit!(pdf)
{:ok, links} = PaperForge.PDF.Analyzer.extract_links(pdf)

IO.puts("Generated: #{output_path} (#{byte_size(pdf)} bytes, #{audit.page_count} pages)")

IO.puts(
  "Generated 2-up handout: #{nup_path} (#{byte_size(nup_pdf)} bytes, #{PaperForge.audit!(nup_pdf).page_count} pages)"
)

IO.puts(
  "Fonts: #{length(audit.fonts)} | Outlines: #{audit.structure.has_outlines} | Links: #{length(links)} | Security: #{inspect(audit.security.risk_flags)}"
)

IO.puts("Optimize report: #{inspect(opt_report)}")
