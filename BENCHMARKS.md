# PaperForge Benchmark Suite

PaperForge benchmarks are reproducible workload definitions, not promises for
every machine. Run them with the same Elixir, OTP, scheduler count, hardware,
and `MIX_ENV=prod` when comparing revisions.

## Reproducible Benchee Suite (Standalone)

Anyone can reproduce PaperForge's core render, HTML/CSS, parse, and text
extraction benchmarks in a single command using `Mix.install/2` — with **zero
changes to `mix.exs` or `mix.lock`**:

```bash
elixir benchmarks/benchee_suite.exs
```

### Configuration Environment Variables

| Variable | Default | Description |
| --- | --- | --- |
| `BENCH_TIME` | `3` | Measurement duration per scenario in seconds |
| `BENCH_WARMUP` | `1` | Warmup duration per scenario in seconds |
| `BENCH_SAVE_MD` | *(unset)* | Optional path to write a Markdown summary report (set to `1` for `benchmarks/results/benchee_latest.md`) |

Example quick run with Markdown export:

```bash
BENCH_TIME=1 BENCH_WARMUP=0.5 BENCH_SAVE_MD=1 elixir benchmarks/benchee_suite.exs
```

### Fixed Deterministic Scenarios

| Scenario | Pages | PDF Size | Workload Definition |
| --- | ---: | ---: | --- |
| `small_1p` | 1 | 1.7 KB | 1-page programmatic invoice (`Flow.heading`, `Flow.paragraph`, `Flow.table`) |
| `html_css_invoice` | 1 | 1.9 KB | Modern HTML+CSS invoice with `@page`, flexbox header/totals, CSS grid cards, and styled table (`PaperForge.render_html!/2`) |
| `medium_18p` | 18 | 23.0 KB | 18-page structured multi-page report (500 table rows, `repeat_header: true`) |
| `large_179p` | 179 | 222.3 KB | 179-page high-volume report (5,000 table rows, `repeat_header: true`) |
| `parse_264p` | 264 | 133.2 KB | `PaperForge.open/2` parsing a deterministic 264-page compressed PDF binary |
| `extract_text_264p` | 264 | 133.2 KB | `PaperForge.fetch_text/2` extracting text across all 264 pages |

### Reference Benchee Results

Collected with `BENCH_TIME=1 BENCH_WARMUP=0.5 elixir benchmarks/benchee_suite.exs`:

- **Timestamp (UTC)**: `2026-12-28T09:53:49Z`
- **OS**: macOS 26.5.2 (`aarch64-apple-darwin25.4.0`)
- **CPU**: Apple M4 (`10` cores / schedulers)
- **RAM**: 16.0 GB
- **Runtime**: Elixir `1.20.2` / Erlang/OTP `29` (JIT enabled, shared `PaperForge.Cache` active)

| Scenario | Pages | PDF Size | IPS | Average | Deviation | Median | 99th % |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `small_1p` | 1 | 1.7 KB | 22,964.98 | 0.0435 ms | ±11.41% | 0.0433 ms | 0.0601 ms |
| `html_css_invoice` | 1 | 1.9 KB | 2,272.76 | 0.44 ms | ±6.14% | 0.44 ms | 0.52 ms |
| `medium_18p` | 18 | 23.0 KB | 677.25 | 1.48 ms | ±7.92% | 1.43 ms | 1.76 ms |
| `parse_264p` | 264 | 133.2 KB | 610.35 | 1.64 ms | ±20.44% | 1.57 ms | 3.81 ms |
| `extract_text_264p` | 264 | 133.2 KB | 270.02 | 3.70 ms | ±13.84% | 3.83 ms | 4.07 ms |
| `large_179p` | 179 | 222.3 KB | 38.54 | 25.95 ms | ±12.16% | 27.24 ms | 29.91 ms |

## Official workloads

| ID | Workload | Runner | Purpose |
| --- | --- | --- | --- |
| PF-BENCH-001 | Small report, 25 rows | `render_profiles.exs` | Single-document latency floor |
| PF-BENCH-002 | Medium report, 500 rows | `render_profiles.exs` | Typical multi-page reporting workload |
| PF-BENCH-003 | Large report, 5,000 rows | `render_profiles.exs` | Pagination, table, allocation, and GC pressure |
| PF-BENCH-004 | Concurrent minimal, medium, or large documents | `concurrent_renders.exs` | Throughput and bounded-concurrency behavior |

## Run latency profiles

```bash
MIX_ENV=prod SAMPLES=30 WARMUPS=3 mix run benchmarks/render_profiles.exs
```

Set `PROFILE=small`, `PROFILE=medium`, or `PROFILE=large` to isolate a single
document size. `SAMPLES` must be positive; `WARMUPS` may be zero. The runner reports median, p95, minimum, maximum, pages, bytes,
process-local peak sampling, reductions, garbage collections, reclaimed words,
and cache statistics.

## Run concurrent profiles

```bash
MIX_ENV=prod WORKLOAD=medium JOBS=100 CONCURRENCY=1,2,5,10 \
  mix run benchmarks/concurrent_renders.exs
```

Use `WORKLOAD=minimal`, `medium`, or `large`. The runner reports total elapsed
time, renders per second, job median and p95 latency, job-memory sampling,
BEAM-wide memory sampling, reductions, garbage collections, and failures.

## Comparison rules

- Warm up before collecting samples.
- Prefer medians and p95 over a single average.
- Record runtime versions and scheduler count with each result.
- Treat VM-wide memory as a workload-level signal; use process-local sampling
  when attributing memory to an individual render.
- Require byte-identical output for deterministic benchmark inputs.

## Concurrent Throughput, Subsetting & Streaming Results for 1.7.0

Measured on `Elixir 1.20.2` / `OTP 29` (`10` schedulers, `PaperForge.Cache` enabled with `max_subsets: 256`), comparing `1.7.0` (single-pass `PageCompiler` / `TextBox` / `Graphics.Text` fusion, `O(R + C)` uniform table grid borders, `O(1)` font resolution fast path, pure-Elixir TrueType subsetting + `:subset` cache, and constant-memory `PaperForge.PDF.StreamWriter`) against `1.6.0` and `1.5.1` on the same host:

### Table 0 — Multi-Process Throughput & Streaming (`1.7.0`)

| Document Profile | Output Size | 1 Process | 4 Processes | 8 Processes | 10 Processes (Total) | Pages/s (10 Procs) |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| **Small** (1 page · 25-row table) | **1.8 KB** *(-45.5%)* | **3,103 – 3,271 PDFs/s** *(0.31 ms)* | **12,123 – 13,971 PDFs/s** | **13,672 – 14,781 PDFs/s** | **16,627 – 18,147 PDFs/s** | **~18,147 pages/s** |
| **Unicode Invoice + TrueType** (1 page · `SFNSMono.ttf` subset) | **12.9 KB** *(-82.0%)* | **1,429 PDFs/s** *(0.70 ms)* | **4,552 – 4,658 PDFs/s** | **6,678 – 6,772 PDFs/s** | **7,183 – 7,413 PDFs/s** | **~7,413 pages/s** |
| **Medium** (18 pages · 500-row table) | **21.3 KB** *(-57.3%)* | **121.8 PDFs/s** *(8.2 ms)* | **425.8 PDFs/s** | **558.1 PDFs/s** | **576.0 PDFs/s** | **~10,368 pages/s** |
| **Large** (179 pages · 5,000-row table) | **203.0 KB** *(-58.7%)* | **8.1 PDFs/s** *(124.2 ms)* | **21.0 PDFs/s** | **23.2 PDFs/s** | **28.6 – 30.5 PDFs/s** | **~5,119 – 5,459 pages/s** |
| **`StreamWriter` 10,000 Pages** (`stream_to_file/3`) | **3.39 MB** | **231.5 ms** *(O(1) page RAM)* | — | — | — | **43,193 pages/s** *(single proc)* |

## Concurrent Throughput & Subsetting Results for 1.6.0

Measured on `Elixir 1.20.2` / `OTP 29` (`10` schedulers, `PaperForge.Cache` enabled), comparing `1.6.0` (with pure-Elixir TrueType font subsetting + `:subset` cache, batched/deduplicated table border paths, compile-time 256-entry font width tuples, fast `:compact` float encoding, and single-pass `PageCompiler` / `Line` compilation) against the `1.5.1` baseline on the same host:

### Table 0 — Multi-Process Throughput by Document Size & Type (`1.6.0`)

| Document Profile | Size (`1.5.1` → `1.6.0`) | 1 Process | 4 Processes | 8 Processes | 10 Processes (Total) | Pages/s (10 Procs) |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| **Small** (1 page · 25-row table) | 3.3 KB → **1.8 KB** (**-45.5%**) | **2,424.9 PDFs/s** *(4.1x)* | **10,283.3 PDFs/s** | **13,501.7 PDFs/s** | **15,559.4 PDFs/s** *(5.0x)* | **~15,559 pages/s** |
| **Unicode Invoice + TrueType** (1 page · 25 rows + `SFNSMono.ttf` subset) | 71.8 KB → **12.9 KB** (**-82.0%**) | **1,273.8 PDFs/s** *(13.6x)* | **4,217.0 PDFs/s** | **6,315.5 PDFs/s** | **6,408.0 PDFs/s** *(11.8x)* | **~6,408 pages/s** |
| **Medium** (18 pages · 500-row table) | 49.9 KB → **21.3 KB** (**-57.3%**) | **101.6 PDFs/s** *(5.0x)* | **330.2 PDFs/s** | **411.7 PDFs/s** | **432.7 PDFs/s** *(4.3x)* | **~7,789 pages/s** |
| **Large** (179 pages · 5,000-row table) | 491.3 KB → **203.0 KB** (**-58.7%**) | **7.4 PDFs/s** *(135.2 ms vs 768.7 ms)* | **20.5 PDFs/s** | **25.0 PDFs/s** | **30.3 PDFs/s** *(5.2x)* | **~5,429 pages/s** |

Key `1.6.0` wins:
- **TrueType Font Subsetting + `:subset` Cache**: strips unused glyphs and non-PDF tables (`gvar`, `GSUB`, `GPOS`, `STAT`, `fvar`, `DSIG`) in ~0.1–0.2 ms pure Elixir while preserving composite glyphs (accents, Cyrillic, Greek, currency), cutting Unicode PDF size by **82%** (`71.8 KB` → `12.9 KB`) and boosting concurrent throughput **11.8x** (`544` → **`6,408 PDFs/s`**).
- **Batched Table Borders + Hot-Path Rendering**: deduplicating and grouping table border segments into a single `Page.path` per color per page slice, combined with compile-time 256-entry font width tuples and fast float serialization, cuts 5,000-row (179-page) single-process render latency from `768.7 ms` to **`135.2 ms`** (**5.7x faster**) and shrinks PDF size by **58.7%** (`491.3 KB` → `203.0 KB`).

## Controlled A/B optimization results for 1.5.1

These controlled A/B measurements compare **"Before"** — commit `8862c05` (prior to the `1.5.1` runtime, cache, and hot-path optimizations) — against **"1.5.1"** — the optimized `1.5.1` release — in isolated BEAM VMs on the same host (`Elixir 1.20.2`, `OTP 29`, `10` schedulers, `MIX_ENV=prod`), verifying **100% byte-for-byte identical PDF output** across all 8 workloads.

To reproduce both legs locally:

```bash
MIX_ENV=prod mix run benchmarks/ab_compare.exs -- baseline 8862c05
MIX_ENV=prod mix run benchmarks/ab_compare.exs -- optimized
```

### Table 1 — Latency, p95, and Speedup

| Workload | Median (Before) | Median (1.5.1) | Change | Speedup | p95 (Before → 1.5.1) |
| --- | ---: | ---: | ---: | ---: | ---: |
| Official `small` (25 rows, 2 pages) | 2.10 ms | 2.10 ms | 0.0% | 1.00x | 2.37 → 2.31 ms (-2.5%) |
| Official `medium` (500 rows, 18 pages) | 49.06 ms | 45.62 ms | -7.0% | 1.08x | 50.26 → 46.26 ms (-8.0%) |
| Official `large` (5,000 rows, 179 pages) | 804.56 ms | 703.99 ms | -12.5% | 1.14x | 848.72 → 756.57 ms (-10.9%) |
| Wrapped prose table (1,500 multiline rows) | 324.59 ms | 216.00 ms | -33.5% | 1.50x | 348.17 → 267.59 ms (-23.1%) |
| TrueType multilingual (1,000 lines, `SFNSMono.ttf`) | 28.74 ms | 22.39 ms | -22.1% | 1.28x | 29.54 → 26.42 ms (-10.6%) |
| 40 concurrent ephemeral jobs (`c=8`, `.paperforge` + TrueType) | 191.11 ms (209/s) | 137.03 ms (292/s) | -28.3% | 1.39x | 192.15 → 161.30 ms (-16.1%) |
| 200 concurrent PDF parses (`c=8`, `Interoperability.parse_pdf/2`) | 12.38 ms (16.1k/s) | 11.62 ms (17.2k/s) | -6.1% | 1.07x | 13.11 → 12.02 ms (-8.3%) |
| Pure PDF serialization (`Serializer.encode/1`, 9,000 objects) | 14.59 ms | 2.53 ms | -82.7% | 5.77x | 14.99 → 3.62 ms (-75.9%) |

### Table 2 — BEAM Reductions, Reclaimed GC Words, and Byte Determinism

| Workload | Reductions (Before → 1.5.1) | Reclaimed GC Words (Before → 1.5.1) | GC Reduction | Output Bytes (Before / 1.5.1) |
| --- | ---: | ---: | ---: | ---: |
| Official `small` (25 rows) | 317k → 298k (-6.2%) | 365k → 324k | -11.1% | 4,536 / 4,536 |
| Official `medium` (500 rows) | 5.34M → 5.13M (-3.9%) | 6.55M → 6.09M | -7.0% | 62,416 / 62,416 |
| Official `large` (5,000 rows) | 55.38M → 52.08M (-6.0%) | 74.61M → 61.03M | -18.2% (~108 MB) | 616,481 / 616,481 |
| Wrapped prose table (1,500 rows) | 23.85M → 23.85M (0.0%) | 30.41M → 22.93M | -24.6% (~60 MB) | 262,077 / 262,077 |
| TrueType 1,000 multilingual lines | 7.45M → 6.59M (-11.5%) | 3.01M → 2.15M | -28.4% | 77,012 / 77,012 |
| 40 ephemeral jobs (`.paperforge` + TTF) | — | 94.84M → 72.96M | -23.1% (~175 MB) | 84,614 / 84,614 |
| 200 concurrent PDF parses (`c=8`) | — | 5.89M → 5.94M | +0.7% | 15,459 / 15,459 |
| `Serializer.encode/1` (9,000 objects) | 1.84M → 1.04M (-43.2%) | 1.84M → 0.48M | -73.7% | 424,679 / 424,679 |

### Optimization Summary

These improvements were achieved through four concrete architectural refinements:
1. **Zero-copy serialization (`Serializer`)**: Single-pass escaping and iodata folding without intermediate binary allocations (`5.77x` speedup, `-73.7%` GC words).
2. **Linear text measurement (`TextWrapper` & `WinAnsi`)**: `O(N)` em-width accumulation and zero-copy ASCII encoding (`-33.5%` latency on multi-line wrapped prose).
3. **Supervised shared `:ets` cache (`PaperForge.Cache`)**: `read_concurrency: true` sharing compiled `.paperforge` templates and parsed TrueType subset metrics across ephemeral workers (`1.39x` throughput).
4. **Lock-free Runtime guards (`CircuitBreaker` & `Guard`)**: Atomic `:ets` reads and optimized same-process execution for `timeout: :infinity`.

## Reference results for 1.4.4

The following runs make the performance discussion concrete without pretending
that one laptop defines every deployment. They were collected on Apple Silicon
(`Mac16,12`) with `MIX_ENV=prod`, Elixir `1.20.2`, OTP `29`, and `10`
schedulers. Every latency profile used **3 warmups and 30 measured samples**.

| Profile | Content | Pages | Output | Total median | Total p95 | Layout median | Cold serialization median | Peak process memory median |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Small | 25 table rows | 2 | 4.5 KB | 1.90 ms | 2.06 ms | 1.68 ms | 0.19 ms | 1.12 MB |
| Medium | 500 table rows | 18 | 62.3 KB | 39.13 ms | 39.87 ms | 34.55 ms | 3.44 ms | 9.59 MB |
| Large | 5,000 table rows | 179 | 616 KB | 824.77 ms | 832.83 ms | 773.58 ms | 35.54 ms | 97.08 MB |

The p95 numbers show low variation on this host: `2.06 ms`, `39.87 ms`, and
`832.83 ms` respectively. These are same-revision reference measurements, not
a claimed speedup over another PaperForge version or a guarantee for every
machine.

What these results mean in plain language:

- Small documents finish in roughly two milliseconds after the runtime is warm.
- A 500-row report completed in about 39 milliseconds in this reference run.
- The 5,000-row workload paginated a 179-page report in about 825 milliseconds
  while keeping the output near 616 KB. It is the profile to use when
  evaluating large-table changes.
- Cache counters are included in every profile so a slowdown can be traced to
  text measurement, compression, or font-subset work instead of guessed at.

## Reference concurrency results for 1.4.4

Concurrency answers a different question: how many independent documents can a
BEAM application render under bounded load? These runs used the same runtime
and host as the latency table. Each row is one scaling run rather than a
30-sample latency distribution.

### Minimal one-page documents, 1,000 jobs

| Workers | Elapsed | Throughput | Job median | Job p95 | Failures |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | 47.51 ms | 21,047.31 PDFs/s | 0.03 ms | 0.03 ms | 0 |
| 2 | 19.27 ms | 51,886.06 PDFs/s | 0.03 ms | 0.03 ms | 0 |
| 5 | 18.41 ms | 54,321.26 PDFs/s | 0.03 ms | 0.04 ms | 0 |
| 10 | 18.32 ms | 54,570.26 PDFs/s | 0.03 ms | 0.04 ms | 0 |

This is an infrastructure micro-benchmark for the bounded worker path, not a
claim that a complex invoice renders at 54,000 PDFs per second.

### Medium reports, 500 rows and 18 pages, 100 jobs

| Workers | Elapsed | Throughput | Job median | Job p95 | Peak BEAM memory | Failures |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | 4.08 s | 24.52 PDFs/s | 40.38 ms | 41.41 ms | 95.14 MB | 0 |
| 2 | 2.22 s | 45.11 PDFs/s | 44.19 ms | 45.31 ms | 119.21 MB | 0 |
| 5 | 1.11 s | 89.93 PDFs/s | 55.10 ms | 59.10 ms | 183.63 MB | 0 |
| 10 | 814.30 ms | 122.80 PDFs/s | 79.78 ms | 88.69 ms | 247.13 MB | 0 |

### Large reports, 5,000 rows and 179 pages, 20 jobs

| Workers | Elapsed | Throughput | Job median | Job p95 | Peak BEAM memory | Failures |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | 16.85 s | 1.19 PDFs/s | 835.63 ms | 848.21 ms | 305.94 MB | 0 |
| 2 | 9.44 s | 2.12 PDFs/s | 942.10 ms | 952.13 ms | 503.57 MB | 0 |
| 5 | 5.17 s | 3.87 PDFs/s | 1.27 s | 1.33 s | 1.04 GB | 0 |
| 10 | 4.01 s | 4.99 PDFs/s | 1.98 s | 2.04 s | 1.84 GB | 0 |

For the large workload, `2` workers are the practical memory-throughput
starting point on this reference machine. `5` workers can be appropriate only
when the deployment has at least about 1 GB of BEAM memory available for this
workload plus the application itself. Ten workers maximize throughput here but
also materially increase per-job latency and memory pressure.

## Release quality checks

For the `1.5.1` release, the repository passed:

| Check | Result |
| --- | --- |
| `mix format --check-formatted` | Passed |
| `mix compile --warnings-as-errors` | Passed |
| `mix test` | 477 tests and properties passed (8 properties, 469 tests) |
| `mix credo --strict` | Passed (0 issues) |
| `mix docs --warnings-as-errors` | Passed |
| `mix hex.build` | Passed |

The test suite covers deterministic output, validation and diagnostics,
declarative templates, fonts, images, PDF interoperability, security, and
performance-cache regression cases. It verifies correctness; benchmark runners
measure speed and memory under explicit workloads.

## Planned workload expansion

Image-heavy, embedded-font, and AES-256 benchmark profiles will be added only
with dedicated reproducible runners and documented resource fixtures.
