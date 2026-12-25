defmodule PaperForge.Runtime.LiveDashboard do
  @moduledoc """
  Pure-Elixir observability and Phoenix LiveDashboard helpers for PaperForge.

  Provides zero-dependency runtime snapshots, tool-agnostic Telemetry metric
  definitions, and human-readable status reports without requiring Phoenix
  LiveDashboard or Telemetry Metrics at compile time.

  Applications using Phoenix LiveDashboard or Prometheus can map
  `metric_definitions/0` directly into their telemetry reporter metrics list:

      for spec <- PaperForge.Runtime.LiveDashboard.metric_definitions() do
        opts = [description: spec.description] ++ if(spec.unit, do: [unit: spec.unit], else: [])

        case spec.type do
          :summary -> Telemetry.Metrics.summary(spec.event ++ [spec.measurement], opts)
          :counter -> Telemetry.Metrics.counter(spec.event ++ [spec.measurement], opts)
        end
      end
  """

  alias PaperForge.Cache
  alias PaperForge.Telemetry

  @default_version "1.7.0"
  @bytes_per_mb 1_048_576

  @type cache_snapshot :: %{
          active?: boolean(),
          stats: Cache.stats()
        }

  @type beam_snapshot :: %{
          schedulers: pos_integer(),
          memory_bytes: non_neg_integer(),
          processes: non_neg_integer()
        }

  @type snapshot :: %{
          version: String.t(),
          cache: cache_snapshot(),
          telemetry_events: [[atom()]],
          beam: beam_snapshot()
        }

  @type metric_definition :: %{
          type: :summary | :counter,
          name: String.t(),
          event: [atom()],
          measurement: atom(),
          unit: atom() | nil,
          description: String.t()
        }

  @doc """
  Returns a structured real-time operational snapshot of PaperForge and the BEAM.

  Includes the running application version, `PaperForge.Cache` liveness and
  namespace statistics, the list of `PaperForge.Telemetry.events/0`, and live
  BEAM scheduler, memory, and process metrics.
  """
  @spec snapshot() :: snapshot()
  def snapshot do
    %{
      version: app_version(),
      cache: %{
        active?: Cache.active?(),
        stats: Cache.stats()
      },
      telemetry_events: Telemetry.events(),
      beam: %{
        schedulers: System.schedulers_online(),
        memory_bytes: :erlang.memory(:total),
        processes: :erlang.system_info(:process_count)
      }
    }
  end

  @doc """
  Returns tool-agnostic metric specifications covering all PaperForge Telemetry events.

  Each specification map contains `:type` (`:summary` or `:counter`), `:name`,
  `:event` (matching `PaperForge.Telemetry.events/0`), `:measurement`, `:unit`,
  and `:description`.
  """
  @spec metric_definitions() :: [metric_definition()]
  def metric_definitions do
    [
      %{
        type: :counter,
        name: "paperforge.render.start.count",
        event: [:paperforge, :render, :start],
        measurement: :system_time,
        unit: nil,
        description: "Total PDF render operations started."
      },
      %{
        type: :summary,
        name: "paperforge.render.stop.duration",
        event: [:paperforge, :render, :stop],
        measurement: :duration,
        unit: :native,
        description: "PDF render duration in native time units."
      },
      %{
        type: :summary,
        name: "paperforge.render.stop.bytes",
        event: [:paperforge, :render, :stop],
        measurement: :bytes,
        unit: :byte,
        description: "Rendered PDF output size in bytes."
      },
      %{
        type: :summary,
        name: "paperforge.render.stop.memory",
        event: [:paperforge, :render, :stop],
        measurement: :memory,
        unit: :byte,
        description: "BEAM process memory after PDF rendering in bytes."
      },
      %{
        type: :summary,
        name: "paperforge.render.stop.pages",
        event: [:paperforge, :render, :stop],
        measurement: :pages,
        unit: nil,
        description: "Page count reported for completed PDF renders."
      },
      %{
        type: :counter,
        name: "paperforge.render.exception.count",
        event: [:paperforge, :render, :exception],
        measurement: :duration,
        unit: nil,
        description: "Total PDF render operations that raised an exception."
      },
      %{
        type: :summary,
        name: "paperforge.batch.job.duration",
        event: [:paperforge, :batch, :job],
        measurement: :duration,
        unit: :native,
        description: "Individual batch render job duration in native time units."
      },
      %{
        type: :summary,
        name: "paperforge.batch.job.bytes",
        event: [:paperforge, :batch, :job],
        measurement: :bytes,
        unit: :byte,
        description: "Rendered PDF size in bytes for each batch job."
      },
      %{
        type: :summary,
        name: "paperforge.batch.complete.duration",
        event: [:paperforge, :batch, :complete],
        measurement: :duration,
        unit: :native,
        description: "Total duration of a completed concurrent render batch."
      },
      %{
        type: :summary,
        name: "paperforge.batch.complete.jobs",
        event: [:paperforge, :batch, :complete],
        measurement: :jobs,
        unit: nil,
        description: "Number of jobs processed in a completed render batch."
      },
      %{
        type: :counter,
        name: "paperforge.circuit_breaker.open.count",
        event: [:paperforge, :circuit_breaker, :open],
        measurement: :failures,
        unit: nil,
        description: "Total times a PaperForge circuit breaker opened due to repeated failures."
      }
    ]
  end

  @doc """
  Formats `snapshot/0` as a concise multi-line text report suitable for IEx,
  LiveDashboard text widgets, or operational logs.
  """
  @spec format_report() :: String.t()
  def format_report do
    snap = snapshot()
    cache_status = if snap.cache.active?, do: "active", else: "inactive"
    memory_mb = Float.round(snap.beam.memory_bytes / @bytes_per_mb, 2)

    [
      "PaperForge v#{snap.version} Runtime Report",
      "Cache: #{cache_status}",
      format_namespace("  template", snap.cache.stats.template),
      format_namespace("  font", snap.cache.stats.font),
      format_namespace("  subset", snap.cache.stats.subset),
      "BEAM: schedulers=#{snap.beam.schedulers}, processes=#{snap.beam.processes}, memory=#{memory_mb} MB (#{snap.beam.memory_bytes} B)",
      "Telemetry: #{length(snap.telemetry_events)} events registered"
    ]
    |> Enum.join("\n")
  end

  defp app_version do
    case Application.spec(:paper_forge, :vsn) do
      vsn when is_list(vsn) -> List.to_string(vsn)
      vsn when is_binary(vsn) -> vsn
      _ -> @default_version
    end
  end

  defp format_namespace(label, %{size: size, hits: hits, misses: misses}) do
    "#{label}: size=#{size}, hits=#{hits}, misses=#{misses}, hit_rate=#{format_hit_rate(hits, misses)}"
  end

  defp format_hit_rate(hits, misses) when hits + misses == 0, do: "0.0%"

  defp format_hit_rate(hits, misses) do
    rate = Float.round(hits * 100.0 / (hits + misses), 1)
    "#{rate}%"
  end
end
