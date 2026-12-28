defmodule PaperForge.Benchmarks.V18Suite do
  @moduledoc false

  alias PaperForge.Cache
  alias PaperForge.Flow
  alias PaperForge.Import.HTML
  alias PaperForge.Page

  @quick? System.get_env("PAPERFORGE_BENCH_QUICK") == "1"

  @invoice_html """
  <style>
    h1 { font-size: 20px; color: #1e3a8a; }
    p { font-size: 10px; color: #1f2937; }
    table { width: 100%; }
  </style>
  <h1>INVOICE INV-2026-001</h1>
  <p>Billed to Acme Corp — Issued 2026-01-15 — Due 2026-02-14</p>
  <table>
    <tr><th>Description</th><th>Qty</th><th>Unit Price</th><th>Amount</th></tr>
    <tr><td>PaperForge Enterprise License</td><td>1</td><td>$2,400.00</td><td>$2,400.00</td></tr>
    <tr><td>Priority Support Plan</td><td>1</td><td>$600.00</td><td>$600.00</td></tr>
    <tr><td>Onboarding Workshop</td><td>2</td><td>$350.00</td><td>$700.00</td></tr>
  </table>
  <p>Total Due: $3,700.00. Thank you for your business.</p>
  """

  def run do
    ensure_cache_started()
    print_environment()

    schedulers = System.schedulers_online()
    medium_rows = build_table_rows(500)
    large_rows = build_table_rows(5_000)

    scenarios = [
      %{
        name: "Small 1p",
        single_iters: pick_iters(5, 40),
        concurrent_iters: pick_iters(schedulers, schedulers * 8),
        fun: fn _worker_id -> run_small_invoice() end
      },
      %{
        name: "Medium 18p",
        single_iters: pick_iters(3, 12),
        concurrent_iters: pick_iters(schedulers, schedulers * 2),
        fun: fn _worker_id -> run_table_doc(medium_rows) end
      },
      %{
        name: "Large 179p",
        single_iters: pick_iters(1, 4),
        concurrent_iters: pick_iters(min(schedulers, 2), schedulers),
        fun: fn _worker_id -> run_table_doc(large_rows) end
      },
      %{
        name: "Streaming 10,000p",
        single_iters: pick_iters(1, 2),
        concurrent_iters: pick_iters(min(schedulers, 2), min(schedulers, 4)),
        fun: fn worker_id -> run_streaming_10k(worker_id) end
      },
      %{
        name: "HTML/CSS Invoice",
        single_iters: pick_iters(5, 30),
        concurrent_iters: pick_iters(schedulers, schedulers * 6),
        fun: fn _worker_id -> run_html_invoice() end
      }
    ]

    results = Enum.map(scenarios, &run_scenario(&1, schedulers))
    print_summary_table(results, schedulers)
  end

  defp pick_iters(quick_val, full_val), do: if(@quick?, do: quick_val, else: full_val)

  defp ensure_cache_started do
    case Cache.start_link(max_templates: 256, max_fonts: 64) do
      {:ok, _pid} -> :ok
      {:error, {:already_started, _pid}} -> :ok
    end
  end

  defp print_environment do
    {os_family, os_name} = :os.type()
    arch = :erlang.system_info(:system_architecture) |> List.to_string()
    otp = :erlang.system_info(:otp_release) |> List.to_string()

    IO.puts("=== PaperForge v1.8.0 Benchmark Suite ===")
    IO.puts("Elixir:            #{System.version()}")
    IO.puts("OTP:               #{otp}")
    IO.puts("Schedulers online: #{System.schedulers_online()}")
    IO.puts("OS:                #{os_family}/#{os_name} (#{arch})")
    IO.puts("Shared Cache:      #{Cache.active?()}")
    IO.puts("")
  end

  defp run_scenario(scenario, schedulers) do
    # Warmup
    {pages, bytes} = scenario.fun.(0)

    # Single-process measurements
    single_us =
      for i <- 1..scenario.single_iters do
        {us, _res} = :timer.tc(fn -> scenario.fun.(i) end)
        us
      end

    sorted_us = Enum.sort(single_us)
    median_ms = percentile(sorted_us, 50) / 1_000
    p95_ms = percentile(sorted_us, 95) / 1_000
    mean_ms = Enum.sum(single_us) / length(single_us) / 1_000
    single_dps = Float.round(1_000.0 / max(mean_ms, 0.001), 2)

    # Concurrent measurements across System.schedulers_online()
    {conc_us, _outputs} =
      :timer.tc(fn ->
        1..scenario.concurrent_iters
        |> Task.async_stream(
          fn idx -> scenario.fun.(idx) end,
          max_concurrency: schedulers,
          timeout: :infinity
        )
        |> Enum.map(fn {:ok, val} -> val end)
      end)

    conc_ms = conc_us / 1_000
    conc_dps = Float.round(scenario.concurrent_iters * 1_000.0 / max(conc_ms, 0.001), 2)

    %{
      name: scenario.name,
      pages: pages,
      bytes: bytes,
      median_ms: Float.round(median_ms, 2),
      p95_ms: Float.round(p95_ms, 2),
      mean_ms: Float.round(mean_ms, 2),
      single_dps: single_dps,
      conc_iters: scenario.concurrent_iters,
      conc_ms: Float.round(conc_ms, 2),
      conc_dps: conc_dps
    }
  end

  defp print_summary_table(results, schedulers) do
    header =
      String.pad_trailing("Scenario", 20) <>
        String.pad_leading("Pages", 7) <>
        String.pad_leading("Bytes", 10) <>
        String.pad_leading("Med ms", 10) <>
        String.pad_leading("p95 ms", 10) <>
        String.pad_leading("1-proc/s", 11) <>
        String.pad_leading("#{schedulers}x-conc/s", 12)

    IO.puts(header)
    IO.puts(String.duplicate("-", String.length(header)))

    Enum.each(results, fn r ->
      line =
        String.pad_trailing(r.name, 20) <>
          String.pad_leading(Integer.to_string(r.pages), 7) <>
          String.pad_leading(Integer.to_string(r.bytes), 10) <>
          String.pad_leading(format_float(r.median_ms), 10) <>
          String.pad_leading(format_float(r.p95_ms), 10) <>
          String.pad_leading(format_float(r.single_dps), 11) <>
          String.pad_leading(format_float(r.conc_dps), 12)

      IO.puts(line)
    end)

    IO.puts("")
  end

  defp run_small_invoice do
    {doc, report} =
      PaperForge.new(compress: true)
      |> PaperForge.layout(fn flow ->
        flow
        |> Flow.heading("Invoice #INV-2026-001", level: 1)
        |> Flow.paragraph(
          "Billed to Acme Corp for PaperForge Enterprise subscription covering Q1 2026."
        )
        |> Flow.paragraph("Amount due: $2,400.00 USD. Payment terms: Net 30 days.")
      end)

    pdf = PaperForge.to_binary(doc)
    {report.pages, byte_size(pdf)}
  end

  defp run_table_doc(rows) do
    {doc, report} =
      PaperForge.new(compress: true)
      |> PaperForge.layout(fn flow ->
        Flow.table(
          flow,
          ["Identifier", "Region", "Revenue", "Growth"],
          rows,
          repeat_header: true,
          row_split: :split,
          column_widths: [110, 110, 100, 80]
        )
      end)

    pdf = PaperForge.to_binary(doc)
    {report.pages, byte_size(pdf)}
  end

  defp run_streaming_10k(worker_id) do
    path =
      Path.join(
        System.tmp_dir!(),
        "paperforge_v18_stream_#{worker_id}_#{System.unique_integer([:positive])}.pdf"
      )

    pages =
      Stream.map(1..10_000, fn idx ->
        Page.new(size: :a4, origin: :top_left)
        |> Page.text("Statement Page #{idx}", x: 72, y: 72, size: 12)
      end)

    try do
      {:ok, %{pages: count, bytes: bytes}} =
        PaperForge.PDF.StreamWriter.stream_to_file(pages, path, compress: true)

      {count, bytes}
    after
      File.rm(path)
    end
  end

  defp run_html_invoice do
    {:ok, parsed_flow} = HTML.parse(@invoice_html)

    {doc, report} =
      PaperForge.new(compress: true)
      |> PaperForge.layout(fn _flow -> parsed_flow end)

    pdf = PaperForge.to_binary(doc)
    {report.pages, byte_size(pdf)}
  end

  defp build_table_rows(count) do
    for index <- 1..count do
      ["ROW-#{index}", "Region #{rem(index, 8) + 1}", index * 17, "#{rem(index * 7, 100)}%"]
    end
  end

  defp percentile(sorted, pct) do
    idx = max(ceil(length(sorted) * pct / 100) - 1, 0)
    Enum.at(sorted, idx, 0)
  end

  defp format_float(num), do: :erlang.float_to_binary(num * 1.0, decimals: 2)
end

PaperForge.Benchmarks.V18Suite.run()
