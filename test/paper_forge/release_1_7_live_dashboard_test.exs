defmodule PaperForge.Release17LiveDashboardTest do
  use ExUnit.Case, async: false

  alias PaperForge.Cache
  alias PaperForge.Runtime.LiveDashboard
  alias PaperForge.Telemetry

  setup do
    stop_cache()

    on_exit(fn ->
      stop_cache()
    end)

    :ok
  end

  defp stop_cache do
    if Cache.active?() do
      Cache.stop()
    end
  catch
    _, _ -> :ok
  end

  describe "snapshot/0" do
    test "returns structured snapshot when PaperForge.Cache is inactive" do
      refute Cache.active?()

      snap = LiveDashboard.snapshot()

      assert byte_size(snap.version) > 0
      assert snap.cache.active? == false

      assert snap.cache.stats == %{
               template: %{hits: 0, misses: 0, size: 0},
               font: %{hits: 0, misses: 0, size: 0},
               subset: %{hits: 0, misses: 0, size: 0}
             }

      assert snap.telemetry_events == Telemetry.events()

      assert is_integer(snap.beam.schedulers) and snap.beam.schedulers > 0
      assert is_integer(snap.beam.memory_bytes) and snap.beam.memory_bytes > 0
      assert is_integer(snap.beam.processes) and snap.beam.processes > 0
    end

    test "reflects active cache state and live stats when PaperForge.Cache is supervised" do
      start_supervised!({Cache, max_templates: 8, max_fonts: 4, max_subsets: 8})

      assert :compiled_tpl == Cache.fetch(:template, "invoice_v1", fn -> :compiled_tpl end)
      assert :compiled_tpl == Cache.fetch(:template, "invoice_v1", fn -> :unused end)
      assert :parsed_font == Cache.put(:font, "inter_regular", :parsed_font)

      snap = LiveDashboard.snapshot()

      assert snap.cache.active? == true
      assert snap.cache.stats.template == %{hits: 1, misses: 1, size: 1}
      assert snap.cache.stats.font == %{hits: 0, misses: 0, size: 1}
      assert snap.cache.stats.subset == %{hits: 0, misses: 0, size: 0}
      assert snap.telemetry_events == Telemetry.events()
      assert snap.beam.schedulers == System.schedulers_online()
    end
  end

  describe "metric_definitions/0" do
    test "returns valid tool-agnostic metric specs covering all Telemetry events" do
      definitions = LiveDashboard.metric_definitions()
      known_events = MapSet.new(Telemetry.events())

      assert length(definitions) >= length(Telemetry.events())

      for %{
            type: type,
            name: name,
            event: event,
            measurement: measurement,
            unit: unit,
            description: description
          } <- definitions do
        assert type in [:summary, :counter]
        assert byte_size(name) > 0
        assert Enum.all?(event, &is_atom/1)
        assert MapSet.member?(known_events, event)
        assert is_atom(measurement)
        assert is_nil(unit) or is_atom(unit)
        assert byte_size(description) > 0
      end

      names = Enum.map(definitions, & &1.name)
      assert length(names) == length(Enum.uniq(names))

      covered_events = definitions |> Enum.map(& &1.event) |> MapSet.new()
      assert MapSet.equal?(covered_events, known_events)

      assert Enum.any?(definitions, &(&1.name == "paperforge.render.stop.duration"))
      assert Enum.any?(definitions, &(&1.name == "paperforge.render.stop.bytes"))
      assert Enum.any?(definitions, &(&1.name == "paperforge.render.stop.pages"))
      assert Enum.any?(definitions, &(&1.name == "paperforge.circuit_breaker.open.count"))
    end
  end

  describe "format_report/0" do
    test "formats inactive cache and BEAM stats as a multi-line text report" do
      report = LiveDashboard.format_report()

      assert byte_size(report) > 0
      assert report =~ "PaperForge v"
      assert report =~ "Cache: inactive"
      assert report =~ "template: size=0, hits=0, misses=0, hit_rate=0.0%"
      assert report =~ "font: size=0, hits=0, misses=0, hit_rate=0.0%"
      assert report =~ "subset: size=0, hits=0, misses=0, hit_rate=0.0%"
      assert report =~ "BEAM: schedulers="
      assert report =~ "processes="
      assert report =~ "memory="
      assert report =~ "Telemetry: #{length(Telemetry.events())} events registered"
    end

    test "formats active cache stats and hit rate when supervised" do
      start_supervised!({Cache, max_templates: 8, max_fonts: 4, max_subsets: 8})

      Cache.fetch(:template, "report_tpl", fn -> :ok end)
      Cache.fetch(:template, "report_tpl", fn -> :unused end)
      Cache.fetch(:template, "report_tpl", fn -> :unused end)

      report = LiveDashboard.format_report()

      assert report =~ "Cache: active"
      assert report =~ "template: size=1, hits=2, misses=1, hit_rate=66.7%"
      assert report =~ "BEAM: schedulers="
    end
  end
end
