# Controlled A/B benchmark runner for PaperForge 1.6.0 optimizations.
#
# Runs the 8 reproducible workloads reported in BENCHMARKS.md in an isolated BEAM VM
# and emits a single `JSON_RESULT=...` line with median, mean, p95, min, reductions,
# reclaimed GC words, and deterministic output byte counts.
#
# Usage:
#   MIX_ENV=prod mix run benchmarks/ab_compare.exs -- baseline [git_ref]
#   MIX_ENV=prod mix run benchmarks/ab_compare.exs -- optimized
#
# Or directly with `elixir` after `MIX_ENV=prod mix compile`:
#   elixir benchmarks/ab_compare.exs baseline [git_ref]
#   elixir benchmarks/ab_compare.exs optimized
#
# `git_ref` defaults to `"8862c05"` (the commit immediately prior to the 1.5.1
# runtime, cache, and hot-path optimizations).

default_baseline_ref = "8862c05"

raw_args =
  case System.argv() do
    ["--" | rest] -> rest
    other -> other
  end

{mode, git_ref} =
  case raw_args do
    [] ->
      {"optimized", default_baseline_ref}

    ["optimized"] ->
      {"optimized", default_baseline_ref}

    ["baseline"] ->
      {"baseline", default_baseline_ref}

    ["baseline", ref] when ref != "" ->
      {"baseline", ref}

    other ->
      raise ArgumentError,
            "Invalid arguments #{inspect(other)}. Expected `optimized` or `baseline [git_ref]`."
  end

unless Code.ensure_loaded?(PaperForge) do
  build_dir = System.get_env("MIX_BUILD_PATH") || "_build/prod"
  ebin_paths = Path.wildcard(Path.join([build_dir, "lib", "*", "ebin"]))

  if ebin_paths == [] do
    raise "No compiled BEAM artifacts found in #{build_dir}; run `MIX_ENV=prod mix compile` first."
  end

  Enum.each(ebin_paths, &Code.prepend_path/1)
end

Enum.each(
  [
    :logger,
    :crypto,
    :public_key,
    :xmerl,
    :telemetry,
    :jason,
    :earmark_parser,
    :qiroex,
    :sign_core,
    :soft_signer,
    :paper_forge
  ],
  &Application.ensure_all_started/1
)

optimized_paths = [
  "lib/paper_forge/runtime/telemetry.ex",
  "lib/paper_forge/runtime/guard.ex",
  "lib/paper_forge/runtime/circuit_breaker.ex",
  "lib/paper_forge/authoring/declarative/cache.ex",
  "lib/paper_forge/resources/fonts/implementation/metrics.ex",
  "lib/paper_forge/resources/fonts/implementation/subsetter.ex",
  "lib/paper_forge/resources/fonts/implementation/true_type.ex",
  "lib/paper_forge/resources/font.ex",
  "lib/paper_forge/resources/fonts/implementation/win_ansi.ex",
  "lib/paper_forge/document/document.ex",
  "lib/paper_forge/rendering/page_compiler.ex",
  "lib/paper_forge/rendering/graphics.ex",
  "lib/paper_forge/rendering/graphics/line.ex",
  "lib/paper_forge/rendering/graphics/path.ex",
  "lib/paper_forge/rendering/graphics/rectangle.ex",
  "lib/paper_forge/rendering/graphics/text.ex",
  "lib/paper_forge/layout/engine.ex",
  "lib/paper_forge/layout/text_metrics.ex",
  "lib/paper_forge/layout/text_wrapper.ex",
  "lib/paper_forge/pdf/compression.ex",
  "lib/paper_forge/pdf/serializer.ex",
  "lib/paper_forge/pdf/writer.ex"
]

Code.put_compiler_option(:ignore_module_conflict, true)

try do
  case mode do
    "baseline" ->
      # Load shared_cache.ex first when present in git_ref (e.g. v1.5.1+).
      case System.cmd("git", ["show", "#{git_ref}:lib/paper_forge/runtime/shared_cache.ex"],
             stderr_to_stdout: true
           ) do
        {source, 0} ->
          Code.compile_string(source, "#{git_ref}:lib/paper_forge/runtime/shared_cache.ex")

        _ ->
          :ok
      end

      Enum.each(optimized_paths, fn file ->
        case System.cmd("git", ["show", "#{git_ref}:#{file}"], stderr_to_stdout: true) do
          {source, 0} ->
            Code.compile_string(source, "#{git_ref}:#{file}")

          {error_output, status} ->
            if String.contains?(error_output, "does not exist in") or
                 String.contains?(error_output, "exists on disk, but not in") do
              :ok
            else
              raise "Failed to load #{git_ref}:#{file} (exit #{status}): #{String.trim(error_output)}"
            end
        end
      end)

    "optimized" ->
      {:ok, _, _} =
        Kernel.ParallelCompiler.compile(
          ["lib/paper_forge/runtime/shared_cache.ex" | optimized_paths],
          return_diagnostics: true
        )
  end
after
  Code.put_compiler_option(:ignore_module_conflict, false)
end

defmodule PaperForge.Benchmarks.ABCompare do
  @moduledoc false

  alias PaperForge.{Flow, Interoperability, Page, PerformanceCache, Serializer}

  @spec summarize([map()]) :: map()
  def summarize(samples) do
    times = samples |> Enum.map(& &1.ms) |> Enum.sort()
    reds = samples |> Enum.map(& &1.reductions) |> Enum.sort()
    words = samples |> Enum.map(& &1.reclaimed_words) |> Enum.sort()
    count = length(times)

    median_fn = fn list ->
      if rem(count, 2) == 0 do
        (Enum.at(list, div(count, 2) - 1) + Enum.at(list, div(count, 2))) / 2
      else
        Enum.at(list, div(count, 2))
      end
    end

    p95_idx = max(ceil(count * 0.95) - 1, 0)

    %{
      median_ms: Float.round(median_fn.(times) * 1.0, 2),
      mean_ms: Float.round(Enum.sum(times) / count, 2),
      p95_ms: Float.round(Enum.at(times, p95_idx) * 1.0, 2),
      min_ms: Float.round(hd(times) * 1.0, 2),
      median_reductions: trunc(median_fn.(reds)),
      median_gc_words: trunc(median_fn.(words)),
      bytes: hd(samples).bytes
    }
  end

  @spec measure_runs(non_neg_integer(), pos_integer(), (-> non_neg_integer())) :: map()
  def measure_runs(warmups, count, fun) do
    if warmups > 0 do
      for _ <- 1..warmups, do: fun.()
    end

    for _ <- 1..count do
      PerformanceCache.reset()
      :erlang.garbage_collect()
      {:reductions, r0} = Process.info(self(), :reductions)
      {_, w0, _} = :erlang.statistics(:garbage_collection)
      {us, bytes} = :timer.tc(fun)
      {_, w1, _} = :erlang.statistics(:garbage_collection)
      {:reductions, r1} = Process.info(self(), :reductions)

      %{
        ms: us / 1_000,
        reductions: r1 - r0,
        reclaimed_words: max(w1 - w0, 0),
        bytes: bytes
      }
    end
    |> summarize()
  end

  @spec official_profile(pos_integer()) :: (-> non_neg_integer())
  def official_profile(row_count) do
    rows =
      for index <- 1..row_count do
        [
          "ROW-#{index}",
          "Region #{rem(index, 8) + 1}",
          "$#{index * 17}",
          "#{rem(index * 7, 100)}%"
        ]
      end

    fn ->
      {doc, _report} =
        PaperForge.new(compress: true)
        |> PaperForge.layout(fn flow ->
          flow
          |> Flow.heading("Performance profile")
          |> Flow.paragraph(
            "The same paragraph is intentionally repeated so text metrics can be reused."
          )
          |> Flow.paragraph(
            "The same paragraph is intentionally repeated so text metrics can be reused."
          )
          |> Flow.table(
            ["Identifier", "Region", "Revenue", "Growth"],
            rows,
            repeat_header: true,
            row_split: :split,
            column_widths: [120, 120, 100, 80]
          )
        end)

      byte_size(PaperForge.to_binary(doc))
    end
  end

  @spec wrapped_prose_table(pos_integer()) :: (-> non_neg_integer())
  def wrapped_prose_table(row_count) do
    rows =
      for i <- 1..row_count do
        [
          "INV-#{10_000 + i}",
          "Quarterly regional infrastructure report with wrapped multi-line prose commentary and SLA audit notes for segment #{i}",
          "$#{i * 125}.50",
          "99.#{rem(i, 9)}%"
        ]
      end

    fn ->
      {doc, _} =
        PaperForge.new(compress: true)
        |> PaperForge.layout(fn flow ->
          Flow.table(flow, ["Code", "Detailed Summary", "Amount", "SLA"], rows,
            repeat_header: true,
            size: 9,
            column_widths: [75, 245, 70, 50]
          )
        end)

      byte_size(PaperForge.to_binary(doc))
    end
  end

  @spec truetype_multilingual(binary()) :: (-> non_neg_integer())
  def truetype_multilingual(font_data) do
    sample_text = "Informacion del usuario — ¿listo? — Привет — Ω — € © ™"

    fn ->
      pdf =
        PaperForge.new()
        |> PaperForge.register_font(:sfmono, data: font_data)
        |> PaperForge.add_page(fn page ->
          Enum.reduce(1..1_000, page, fn index, current_page ->
            Page.text(
              current_page,
              "#{index}. #{sample_text}",
              x: 36,
              y: 780 - rem(index, 60) * 12,
              font: :sfmono,
              size: 9
            )
          end)
        end)
        |> PaperForge.to_binary()

      byte_size(pdf)
    end
  end

  @spec ephemeral_workers(map(), binary()) :: (-> non_neg_integer())
  def ephemeral_workers(template, font_data) do
    fn ->
      results =
        1..40
        |> Task.async_stream(
          fn _ ->
            {:ok, doc, _} = PaperForge.Declarative.render(template, %{}, cache: true)

            doc =
              doc
              |> PaperForge.register_font(:mono, data: font_data)
              |> PaperForge.add_page(fn p ->
                Page.text(p, "Verificación concurrente con fuente TrueType embebida",
                  x: 72,
                  y: 72,
                  font: :mono,
                  size: 11
                )
              end)

            byte_size(PaperForge.to_binary(doc))
          end,
          max_concurrency: 8,
          timeout: 60_000
        )
        |> Enum.map(fn {:ok, size} -> size end)

      hd(results)
    end
  end

  @spec concurrent_pdf_parse(binary()) :: (-> non_neg_integer())
  def concurrent_pdf_parse(sample_pdf) do
    fn ->
      1..200
      |> Task.async_stream(
        fn _ ->
          {:ok, doc} = Interoperability.parse_pdf(sample_pdf)
          map_size(doc.objects)
        end,
        max_concurrency: 8,
        timeout: 60_000
      )
      |> Enum.count()

      byte_size(sample_pdf)
    end
  end

  @spec serializer_microbench() :: (-> non_neg_integer())
  def serializer_microbench do
    plain_items = for i <- 1..5_000, do: "Invoice line item description #{i} USD"
    escaped_items = for i <- 1..2_000, do: "Line (#{i}) \\ Value\nNext\tTab"

    dicts =
      for i <- 1..2_000 do
        %{
          "Type" => {:name, "Annot"},
          "Subtype" => {:name, "Widget"},
          "T" => "field_#{i}",
          "F" => 4,
          "Rect" => [72, 100, 240, 124]
        }
      end

    fn ->
      b1 = IO.iodata_length(Enum.map(plain_items, &Serializer.encode/1))
      b2 = IO.iodata_length(Enum.map(escaped_items, &Serializer.encode/1))
      b3 = IO.iodata_length(Enum.map(dicts, &Serializer.encode/1))
      b1 + b2 + b3
    end
  end
end

if mode == "optimized" and Code.ensure_loaded?(PaperForge.Cache) do
  case PaperForge.Cache.start_link(max_templates: 128, max_fonts: 64, max_subsets: 256) do
    {:ok, _pid} -> :ok
    {:error, {:already_started, _pid}} -> :ok
  end
end

root = File.cwd!()
font_data = File.read!("test/fixtures/fonts/SFNSMono.ttf")

{:ok, showcase_template} =
  PaperForge.Declarative.load(
    Path.join(root, "examples/paper_forge_1_4_showcase.paperforge"),
    root: Path.join(root, "examples")
  )

{sample_doc, _} =
  PaperForge.new(compress: true)
  |> PaperForge.layout(fn flow ->
    PaperForge.Flow.table(
      flow,
      ["Col A", "Col B", "Col C"],
      for(i <- 1..150, do: ["Item #{i}", "Value #{i}", "$#{i * 10}"]),
      repeat_header: true
    )
  end)

sample_pdf = PaperForge.to_binary(sample_doc)

results = %{
  mode: mode,
  baseline_ref: if(mode == "baseline", do: git_ref, else: nil),
  runtime: %{
    elixir: System.version(),
    otp: System.otp_release(),
    schedulers: System.schedulers_online()
  },
  benchmarks: %{
    "1_official_small_25_rows" =>
      PaperForge.Benchmarks.ABCompare.measure_runs(
        3,
        15,
        PaperForge.Benchmarks.ABCompare.official_profile(25)
      ),
    "2_official_medium_500_rows" =>
      PaperForge.Benchmarks.ABCompare.measure_runs(
        2,
        10,
        PaperForge.Benchmarks.ABCompare.official_profile(500)
      ),
    "3_official_large_5000_rows" =>
      PaperForge.Benchmarks.ABCompare.measure_runs(
        2,
        7,
        PaperForge.Benchmarks.ABCompare.official_profile(5_000)
      ),
    "4_wrapped_prose_1500_rows" =>
      PaperForge.Benchmarks.ABCompare.measure_runs(
        2,
        8,
        PaperForge.Benchmarks.ABCompare.wrapped_prose_table(1_500)
      ),
    "5_truetype_1000_multilingual_lines" =>
      PaperForge.Benchmarks.ABCompare.measure_runs(
        2,
        10,
        PaperForge.Benchmarks.ABCompare.truetype_multilingual(font_data)
      ),
    "6_ephemeral_40_jobs_declarative_ttf" =>
      PaperForge.Benchmarks.ABCompare.measure_runs(
        2,
        7,
        PaperForge.Benchmarks.ABCompare.ephemeral_workers(showcase_template, font_data)
      ),
    "7_concurrent_200_pdf_parses_c8" =>
      PaperForge.Benchmarks.ABCompare.measure_runs(
        2,
        8,
        PaperForge.Benchmarks.ABCompare.concurrent_pdf_parse(sample_pdf)
      ),
    "8_serializer_9000_objects" =>
      PaperForge.Benchmarks.ABCompare.measure_runs(
        3,
        12,
        PaperForge.Benchmarks.ABCompare.serializer_microbench()
      )
  }
}

IO.puts("JSON_RESULT=" <> Jason.encode!(results))
