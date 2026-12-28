# Deterministic visual regression check (zero Mix deps; uses pdftoppm when available in CI)
alias PaperForge.{Compliance, Flow}

out_dir =
  case System.argv() do
    [dir | _] -> dir
    _ -> "tmp/visual_regression"
  end

File.mkdir_p!(out_dir)

html_95 = """
<!DOCTYPE html>
<html>
<head>
  <style>
    :root { --primary: hsl(222, 65%, 24%); --accent: #0ea5e9; }
    @page {
      size: a4 portrait;
      margin: 44pt 32pt;
      @top-left { content: "PAPERFORGE VISUAL CI"; color: #64748b; font-size: 8pt; }
      @bottom-right { content: "Page " counter(page) " of " counter(pages); color: #0f172a; font-size: 8pt; }
    }
    body { font-family: Helvetica, sans-serif; font-size: 9.5pt; color: #0f172a; }
    .hero { position: relative; background: linear-gradient(90deg, #0f172a, #1e3a8a); color: #fff; padding: 16px; border-radius: 8px; margin-bottom: 12px; }
    .badge { position: absolute; top: 10px; right: 12px; background-color: #10b981; color: #fff; font-size: 7.5pt; padding: 3px 8px; border-radius: 8px; }
    .grid { display: grid; grid-template-columns: repeat(3, 1fr); gap: 10px; margin-bottom: 12px; }
    .card { background-color: #f8fafc; border: 1px solid #cbd5e1; border-radius: 6px; padding: 10px; }
    .bar { background-color: #e2e8f0; border-radius: 4px; padding: 3px; }
    .fill { background-color: var(--accent); width: calc(100% - 36px); height: 10px; border-radius: 3px; }
  </style>
</head>
<body>
  <div class="hero">
    <div class="badge">CI VERIFIED</div>
    <p style="margin:0; font-size:15pt; font-weight:bold; color:#fff;">PaperForge v1.8.0 Visual Regression</p>
    <p style="margin:3px 0 0 0; font-size:8.5pt; color:#cbd5e1;">HTML/CSS 95% Engine &middot; Deterministic Pixel Check</p>
  </div>
  <div class="grid">
    <div class="card"><p style="margin:0; font-weight:bold;">Throughput</p><p style="margin:3px 0 0 0; font-size:13pt;">47,510/s</p></div>
    <div class="card"><p style="margin:0; font-weight:bold;">Parser</p><p style="margin:3px 0 0 0; font-size:13pt;">2.75 ms</p></div>
    <div class="card"><p style="margin:0; font-weight:bold;">Analyzer</p><p style="margin:3px 0 0 0; font-size:13pt;">1.43 ms</p></div>
  </div>
  <div class="bar"><div class="fill"></div></div>
</body>
</html>
"""

cases = [
  {"templates_invoice",
   fn ->
     PaperForge.Templates.invoice(%{
       invoice_number: "VR-2026-001",
       date: "2026-12-25",
       due_date: "2027-01-24",
       currency: "USD",
       seller: %{name: "PaperForge Labs", address: "Austin, TX"},
       buyer: %{name: "Solstice Grid", address: "CDMX, MX"},
       items: [
         %{description: "BEAM PDF Engine Cluster", quantity: 2, unit_price: 450.0},
         %{description: "PAdES-LTV Timestamping", quantity: 1, unit_price: 150.0}
       ],
       tax_rate: 0.16
     })
     |> PaperForge.to_binary()
   end},
  {"html_css_95",
   fn ->
     {:ok, flow, page_opts} = PaperForge.from_html(html_95)
     {doc, _} = PaperForge.new() |> PaperForge.layout(fn _ -> flow end, page_opts)
     PaperForge.to_binary(doc)
   end},
  {"auto_pdf_ua_report",
   fn ->
     {doc, _} =
       PaperForge.new()
       |> PaperForge.metadata(title: "Visual Accessibility Report")
       |> PaperForge.layout(
         fn f ->
           f
           |> Flow.heading("Visual Accessibility Report", level: 1, size: 16)
           |> Flow.paragraph("Verifying deterministic rendering with auto_tag: true.")
           |> Flow.table(["Metric", "Status"], [["PDF/UA-1", "Tagged"], ["Determinism", "Exact"]])
         end,
         auto_tag: true
       )

     doc
     |> Compliance.prepare_pdf_ua(title: "Visual Accessibility Report", lang: "en-US")
     |> PaperForge.to_binary()
   end}
]

pdftoppm = System.find_executable("pdftoppm")

Enum.each(cases, fn {name, builder} ->
  pdf_a = builder.()
  pdf_b = builder.()

  if pdf_a != pdf_b do
    raise "Non-deterministic PDF output detected for #{name}!"
  end

  pdf_a_path = Path.join(out_dir, "#{name}_a.pdf")
  pdf_b_path = Path.join(out_dir, "#{name}_b.pdf")
  File.write!(pdf_a_path, pdf_a)
  File.write!(pdf_b_path, pdf_b)

  if pdftoppm do
    prefix_a = Path.join(out_dir, "#{name}_a")
    prefix_b = Path.join(out_dir, "#{name}_b")

    {_, 0} = System.cmd(pdftoppm, ["-png", "-r", "150", pdf_a_path, prefix_a])
    {_, 0} = System.cmd(pdftoppm, ["-png", "-r", "150", pdf_b_path, prefix_b])

    pngs_a = Path.wildcard("#{prefix_a}-*.png") |> Enum.sort()
    pngs_b = Path.wildcard("#{prefix_b}-*.png") |> Enum.sort()

    if pngs_a == [] or length(pngs_a) != length(pngs_b) do
      raise "pdftoppm produced mismatched/empty PNGs for #{name}"
    end

    Enum.zip(pngs_a, pngs_b)
    |> Enum.each(fn {pa, pb} ->
      bin_a = File.read!(pa)
      bin_b = File.read!(pb)

      if bin_a != bin_b do
        raise "Pixel-level visual diff detected for #{name} (#{pa} vs #{pb})"
      end

      # Sanity check: a non-blank 150 DPI A4 PNG is always > 5 KB
      if byte_size(bin_a) < 5_000 do
        raise "Rendered PNG looks unexpectedly blank (#{byte_size(bin_a)} bytes) for #{name}"
      end
    end)

    IO.puts(
      "  [PASS] #{name}: #{byte_size(pdf_a)} B | #{length(pngs_a)} PNG page(s) pixel-identical"
    )
  else
    IO.puts(
      "  [PASS] #{name}: #{byte_size(pdf_a)} B | byte-for-byte deterministic (pdftoppm not installed locally)"
    )
  end
end)

IO.puts("ALL VISUAL REGRESSION CHECKS PASSED")
