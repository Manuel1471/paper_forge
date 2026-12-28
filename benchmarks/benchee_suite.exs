# Standalone reproducible Benchee benchmark suite for PaperForge.
#
# Run directly with zero changes to mix.exs or mix.lock:
#
#   elixir benchmarks/benchee_suite.exs
#
# Environment variables:
#   BENCH_TIME     - Measurement duration per scenario in seconds (default: 3)
#   BENCH_WARMUP   - Warmup duration per scenario in seconds (default: 1)
#   BENCH_SAVE_MD  - Optional path to write a Markdown summary report
#                    (set to "1" to write to benchmarks/results/benchee_latest.md)

Mix.install([
  {:benchee, "~> 1.3"},
  {:paper_forge, path: Path.expand("..", __DIR__)}
])

defmodule PaperForge.Benchmarks.BencheeSuite do
  @moduledoc false

  alias PaperForge.Cache
  alias PaperForge.Flow
  alias PaperForge.Page

  @html_css_invoice """
  <!DOCTYPE html>
  <html>
    <head>
      <style>
        @page {
          size: A4;
          margin: 18mm 16mm;
        }
        body {
          font-family: Helvetica, sans-serif;
          font-size: 10px;
          color: #0f172a;
        }
        .header {
          display: flex;
          justify-content: space-between;
          align-items: flex-start;
          border-bottom: 2px solid #1e3a8a;
          padding-bottom: 10px;
          margin-bottom: 14px;
        }
        .brand {
          font-size: 18px;
          font-weight: bold;
          color: #1e3a8a;
        }
        .meta {
          text-align: right;
          font-size: 9px;
          color: #475569;
        }
        .cards {
          display: grid;
          grid-template-columns: 1fr 1fr 1fr;
          gap: 10px;
          margin-bottom: 14px;
        }
        .card {
          background-color: #f8fafc;
          border: 1px solid #cbd5e1;
          padding: 8px;
        }
        .card-label {
          font-size: 8px;
          color: #64748b;
          text-transform: uppercase;
        }
        .card-value {
          font-size: 12px;
          font-weight: bold;
          color: #0f172a;
          margin-top: 2px;
        }
        table {
          width: 100%;
          border-collapse: collapse;
          margin-top: 8px;
        }
        th {
          background-color: #1e3a8a;
          color: #ffffff;
          text-align: left;
          padding: 6px 8px;
          font-size: 9px;
        }
        td {
          border-bottom: 1px solid #e2e8f0;
          padding: 6px 8px;
          font-size: 9px;
        }
        .totals {
          display: flex;
          justify-content: flex-end;
          margin-top: 14px;
        }
        .totals-box {
          width: 220px;
          background-color: #f1f5f9;
          border: 1px solid #cbd5e1;
          padding: 10px;
        }
      </style>
    </head>
    <body>
      <div class="header">
        <div>
          <div class="brand">PaperForge GmbH</div>
          <div>Pure Elixir/OTP Document Platform — Berlin, DE</div>
        </div>
        <div class="meta">
          <div><strong>INVOICE #INV-2026-0042</strong></div>
          <div>Issued: 2026-12-25</div>
          <div>Due: 2027-01-24 (Net 30)</div>
        </div>
      </div>

      <div class="cards">
        <div class="card">
          <div class="card-label">Billed To</div>
          <div class="card-value">Acme Europe SAS</div>
        </div>
        <div class="card">
          <div class="card-label">Currency</div>
          <div class="card-value">EUR</div>
        </div>
        <div class="card">
          <div class="card-label">Total Due</div>
          <div class="card-value">EUR 4,403.00</div>
        </div>
      </div>

      <table>
        <tr>
          <th>Item</th>
          <th>Qty</th>
          <th>Unit Price</th>
          <th>Subtotal</th>
        </tr>
        <tr>
          <td>PaperForge Enterprise Platform License (Annual)</td>
          <td>1</td>
          <td>EUR 2,400.00</td>
          <td>EUR 2,400.00</td>
        </tr>
        <tr>
          <td>Priority Engineering Support SLA</td>
          <td>1</td>
          <td>EUR 600.00</td>
          <td>EUR 600.00</td>
        </tr>
        <tr>
          <td>Compliance &amp; Architecture Workshop</td>
          <td>2</td>
          <td>EUR 350.00</td>
          <td>EUR 700.00</td>
        </tr>
      </table>

      <div class="totals">
        <div class="totals-box">
          <div>Subtotal: EUR 3,700.00</div>
          <div>VAT (19%): EUR 703.00</div>
          <div><strong>Total Due: EUR 4,403.00</strong></div>
        </div>
      </div>
    </body>
  </html>
  """

  def run do
    ensure_cache_started()

    warmup = parse_duration_env("BENCH_WARMUP", 1.0)
    time = parse_duration_env("BENCH_TIME", 3.0)
    save_md = System.get_env("BENCH_SAVE_MD")

    env = collect_environment()
    print_banner(env, warmup, time)

    medium_rows = build_table_rows(500)
    large_rows = build_table_rows(5_000)
    pdf_264p = build_264p_pdf()
    {:ok, doc_264p} = PaperForge.open(pdf_264p)

    # Pre-flight verification of exact page counts & byte sizes
    {small_pages, small_bytes} = verify_render(fn -> render_small_1p() end)
    {html_pages, html_bytes} = verify_render(fn -> render_html_css_invoice() end)
    {med_pages, med_bytes} = verify_render(fn -> render_table_report(medium_rows) end)
    {large_pages, large_bytes} = verify_render(fn -> render_table_report(large_rows) end)
    parsed_264_pages = PaperForge.PDF.Inspection.page_count(doc_264p)
    {:ok, extracted_264} = PaperForge.fetch_text(doc_264p)

    inventory = [
      {"small_1p", "1-page programmatic invoice", small_pages, small_bytes},
      {"html_css_invoice", "HTML+CSS invoice (flex/grid/table/@page)", html_pages, html_bytes},
      {"medium_18p", "18-page structured report (500 table rows)", med_pages, med_bytes},
      {"large_179p", "179-page high-volume report (5,000 table rows)", large_pages, large_bytes},
      {"parse_264p", "PaperForge.open/2 on 264-page PDF", parsed_264_pages, byte_size(pdf_264p)},
      {"extract_text_264p",
       "PaperForge.fetch_text/2 on 264-page PDF (#{length(extracted_264)} pages)",
       length(extracted_264), byte_size(pdf_264p)}
    ]

    print_inventory(inventory)

    suite =
      Benchee.run(
        %{
          "small_1p" => fn -> render_small_1p() end,
          "html_css_invoice" => fn -> render_html_css_invoice() end,
          "medium_18p" => fn -> render_table_report(medium_rows) end,
          "large_179p" => fn -> render_table_report(large_rows) end,
          "parse_264p" => fn -> {:ok, _doc} = PaperForge.open(pdf_264p) end,
          "extract_text_264p" => fn -> {:ok, _pages} = PaperForge.fetch_text(doc_264p) end
        },
        warmup: warmup,
        time: time,
        memory_time: 0,
        print: [benchmarking: true, configuration: true, fast_warning: false]
      )

    if save_md && save_md != "" && save_md != "0" && save_md != "false" do
      out_path =
        if save_md in ["1", "true"] do
          Path.expand("results/benchee_latest.md", __DIR__)
        else
          Path.expand(save_md)
        end

      write_markdown_report(out_path, env, warmup, time, inventory, suite)
      IO.puts("\nSaved Markdown report to #{out_path}")
    end
  end

  defp render_small_1p do
    {doc, _report} =
      PaperForge.new(compress: true)
      |> PaperForge.metadata(title: "Invoice #INV-2026-001", author: "PaperForge")
      |> PaperForge.layout(fn flow ->
        flow
        |> Flow.heading("Invoice #INV-2026-001", level: 1, size: 18)
        |> Flow.paragraph(
          "Billed to Acme Corp for PaperForge Enterprise subscription covering Q1 2026."
        )
        |> Flow.table(
          ["Description", "Qty", "Unit Price", "Amount"],
          [
            ["PaperForge Enterprise License", "1", "$2,400.00", "$2,400.00"],
            ["Priority Support Plan", "1", "$600.00", "$600.00"],
            ["Onboarding Workshop", "2", "$350.00", "$700.00"]
          ],
          column_widths: [220, 50, 90, 90]
        )
        |> Flow.paragraph("Total Due: $3,700.00 USD. Payment terms: Net 30 days.")
      end)

    PaperForge.to_binary(doc)
  end

  defp render_html_css_invoice do
    @html_css_invoice
    |> PaperForge.render_html!(compress: true)
    |> PaperForge.to_binary()
  end

  defp render_table_report(rows) do
    {doc, _report} =
      PaperForge.new(compress: true)
      |> PaperForge.layout(fn flow ->
        flow
        |> Flow.heading("Quarterly Financial Report", level: 1, size: 16)
        |> Flow.paragraph(
          "Deterministic multi-page table benchmark workload for PaperForge pagination and serialization."
        )
        |> Flow.table(
          ["Identifier", "Region", "Revenue", "Growth"],
          rows,
          repeat_header: true,
          row_split: :split,
          column_widths: [110, 110, 100, 80]
        )
      end)

    PaperForge.to_binary(doc)
  end

  defp build_table_rows(count) do
    for index <- 1..count do
      [
        "ROW-#{index}",
        "Region #{rem(index, 8) + 1}",
        "$#{index * 17}",
        "#{rem(index * 7, 100)}%"
      ]
    end
  end

  defp build_264p_pdf do
    doc =
      Enum.reduce(1..264, PaperForge.new(compress: true), fn idx, acc ->
        PaperForge.add_page(acc, fn page ->
          page
          |> Page.text("PaperForge Benchmark Corpus — Page #{idx} of 264",
            x: 54,
            y: 742,
            size: 14
          )
          |> Page.text(
            "Section #{div(idx - 1, 12) + 1}.#{rem(idx - 1, 12) + 1}: Quarterly Ledger Entry ##{idx * 100}",
            x: 54,
            y: 716,
            size: 10
          )
          |> Page.text(
            "Account: ACME-EU-#{String.pad_leading(Integer.to_string(idx), 4, "0")} | Amount: EUR #{idx * 42}.50 | Status: SETTLED",
            x: 54,
            y: 698,
            size: 10
          )
          |> Page.text(
            "Deterministic payload for PaperForge.open/2 and PaperForge.fetch_text/2 benchmarking.",
            x: 54,
            y: 680,
            size: 9
          )
        end)
      end)

    PaperForge.to_binary(doc)
  end

  defp verify_render(fun) do
    pdf = fun.()
    {:ok, doc} = PaperForge.open(pdf)
    pages = PaperForge.PDF.Inspection.page_count(doc)
    {pages, byte_size(pdf)}
  end

  defp ensure_cache_started do
    case Cache.start_link(max_templates: 256, max_fonts: 64) do
      {:ok, _pid} -> :ok
      {:error, {:already_started, _pid}} -> :ok
    end
  end

  defp parse_duration_env(var, default) do
    case System.get_env(var) do
      nil ->
        default

      "" ->
        default

      raw ->
        case Float.parse(raw) do
          {val, ""} when val >= 0 ->
            val

          _ ->
            raise ArgumentError, "Invalid #{var}=#{inspect(raw)} (expected non-negative number)"
        end
    end
  end

  defp collect_environment do
    {os_family, os_name} = :os.type()
    arch = :erlang.system_info(:system_architecture) |> List.to_string()

    %{
      timestamp: DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601(),
      os: detect_os(os_family, os_name, arch),
      cpu: detect_cpu(os_name),
      cores: System.schedulers_online(),
      ram: detect_ram(os_name),
      elixir: System.version(),
      otp: :erlang.system_info(:otp_release) |> List.to_string(),
      cache_active: Cache.active?()
    }
  end

  defp detect_os(:unix, :darwin, arch) do
    ver = run_cmd("sw_vers", ["-productVersion"]) || "unknown"
    "macOS #{ver} (#{arch})"
  end

  defp detect_os(:unix, :linux, arch) do
    rel = run_cmd("uname", ["-sr"]) || "Linux"
    "#{rel} (#{arch})"
  end

  defp detect_os(family, name, arch), do: "#{family}/#{name} (#{arch})"

  defp detect_cpu(:darwin) do
    run_cmd("sysctl", ["-n", "machdep.cpu.brand_string"]) ||
      run_cmd("sysctl", ["-n", "hw.model"]) ||
      "unknown"
  end

  defp detect_cpu(:linux) do
    case File.read("/proc/cpuinfo") do
      {:ok, content} ->
        content
        |> String.split("\n")
        |> Enum.find_value("unknown", fn line ->
          if String.starts_with?(line, "model name") do
            line |> String.split(":", parts: 2) |> List.last() |> String.trim()
          end
        end)

      _ ->
        "unknown"
    end
  end

  defp detect_cpu(_), do: "unknown"

  defp detect_ram(:darwin) do
    case run_cmd("sysctl", ["-n", "hw.memsize"]) do
      nil ->
        "unknown"

      raw ->
        case Integer.parse(raw) do
          {bytes, ""} -> "#{Float.round(bytes / 1_073_741_824, 1)} GB"
          _ -> "unknown"
        end
    end
  end

  defp detect_ram(:linux) do
    case File.read("/proc/meminfo") do
      {:ok, content} ->
        case Regex.run(~r/MemTotal:\s+(\d+)\s+kB/, content) do
          [_, kb_str] -> "#{Float.round(String.to_integer(kb_str) / 1_048_576, 1)} GB"
          _ -> "unknown"
        end

      _ ->
        "unknown"
    end
  end

  defp detect_ram(_), do: "unknown"

  defp run_cmd(cmd, args) do
    case System.find_executable(cmd) do
      nil ->
        nil

      exe ->
        case System.cmd(exe, args, stderr_to_stdout: true) do
          {out, 0} -> String.trim(out)
          _ -> nil
        end
    end
  end

  defp print_banner(env, warmup, time) do
    IO.puts("======================================================================")
    IO.puts("  PaperForge Reproducible Benchee Benchmark Suite")
    IO.puts("======================================================================")
    IO.puts("  Timestamp (UTC): #{env.timestamp}")
    IO.puts("  OS:              #{env.os}")
    IO.puts("  CPU:             #{env.cpu}")
    IO.puts("  Cores/Sched:     #{env.cores}")
    IO.puts("  RAM:             #{env.ram}")
    IO.puts("  Elixir / OTP:    Elixir #{env.elixir} / OTP #{env.otp}")
    IO.puts("  Shared Cache:    #{env.cache_active}")
    IO.puts("  Config:          warmup=#{warmup}s, time=#{time}s")
    IO.puts("======================================================================\n")
  end

  defp print_inventory(inventory) do
    IO.puts("Verified deterministic scenarios:")

    Enum.each(inventory, fn {name, desc, pages, bytes} ->
      kb = :erlang.float_to_binary(bytes / 1024.0, decimals: 1)
      IO.puts("  - #{String.pad_trailing(name, 20)} #{pages} page(s), #{kb} KB — #{desc}")
    end)

    IO.puts("")
  end

  defp write_markdown_report(path, env, warmup, time, inventory, suite) do
    File.mkdir_p!(Path.dirname(path))

    inv_map =
      Map.new(inventory, fn {name, desc, pages, bytes} -> {name, {desc, pages, bytes}} end)

    rows =
      Enum.map_join(suite.scenarios, "\n", fn s ->
        stats = s.run_time_data.statistics
        {_desc, pages, bytes} = Map.fetch!(inv_map, s.name)
        kb = :erlang.float_to_binary(bytes / 1024.0, decimals: 1)
        ips = :erlang.float_to_binary(stats.ips * 1.0, decimals: 2)
        avg_ms = format_ns_as_ms(stats.average)
        med_ms = format_ns_as_ms(stats.median)
        p99_ms = format_ns_as_ms(Map.get(stats.percentiles, 99, stats.maximum))

        "| `#{s.name}` | #{pages} | #{kb} KB | #{ips} | #{avg_ms} ms | #{med_ms} ms | #{p99_ms} ms |"
      end)

    md = """
    # PaperForge Benchee Benchmark Report

    - **Timestamp (UTC)**: `#{env.timestamp}`
    - **OS**: #{env.os}
    - **CPU**: #{env.cpu}
    - **Cores / Schedulers**: #{env.cores}
    - **RAM**: #{env.ram}
    - **Runtime**: Elixir #{env.elixir} / OTP #{env.otp}
    - **Config**: `BENCH_WARMUP=#{warmup}`, `BENCH_TIME=#{time}`

    | Scenario | Pages | PDF Size | IPS | Average | Median | 99th % |
    | --- | ---: | ---: | ---: | ---: | ---: | ---: |
    #{rows}
    """

    File.write!(path, md)
  end

  defp format_ns_as_ms(ns) when is_number(ns) do
    :erlang.float_to_binary(ns / 1_000_000.0, decimals: 2)
  end
end

PaperForge.Benchmarks.BencheeSuite.run()
