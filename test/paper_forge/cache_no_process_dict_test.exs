defmodule PaperForge.CacheNoProcessDictTest do
  use ExUnit.Case, async: true

  alias PaperForge.Declarative.Cache, as: DeclarativeCache
  alias PaperForge.PerformanceCache

  setup do
    PerformanceCache.reset()
    DeclarativeCache.clear()
    :ok
  end

  test "zero Process.put, Process.get, or Process.delete calls remain in lib/" do
    offenders =
      Path.wildcard("lib/**/*.ex")
      |> Enum.flat_map(fn path ->
        path
        |> File.read!()
        |> String.split("\n")
        |> Enum.with_index(1)
        |> Enum.filter(fn {line, _line_no} ->
          Regex.match?(~r/\bProcess\.(put|get|delete)\b/, line)
        end)
        |> Enum.map(fn {line, line_no} -> "#{path}:#{line_no}: #{String.trim(line)}" end)
      end)

    assert offenders == []
  end

  test "PerformanceCache isolates concurrent processes and tracks stats accurately via ETS" do
    assert :ets.whereis(:paper_forge_performance_cache) != :undefined
    assert :ets.whereis(:paper_forge_performance_cache_stats) != :undefined

    tasks =
      for worker_id <- 1..16 do
        Task.async(fn ->
          PerformanceCache.reset()

          first =
            PerformanceCache.fetch(:worker_ns, :shared_key, fn -> {:computed, worker_id} end)

          second = PerformanceCache.fetch(:worker_ns, :shared_key, fn -> :unexpected_miss end)
          stats = PerformanceCache.stats()

          PerformanceCache.reset()
          after_reset = PerformanceCache.stats()

          {worker_id, first, second, stats, after_reset}
        end)
      end

    results = Task.await_many(tasks, 5_000)

    for {worker_id, first, second, stats, after_reset} <- results do
      assert first == {:computed, worker_id}
      assert second == {:computed, worker_id}
      assert stats == %{worker_ns: %{hits: 1, misses: 1}}
      assert after_reset == %{}
    end
  end

  test "PerformanceCache cleans up ETS entries when ephemeral processes exit" do
    parent = self()

    {pid, ref} =
      spawn_monitor(fn ->
        assert PerformanceCache.fetch(:ephemeral, :k1, fn -> :v1 end) == :v1
        assert PerformanceCache.stats().ephemeral == %{hits: 0, misses: 1}
        send(parent, :populated)
      end)

    assert_receive :populated, 1_000
    assert_receive {:DOWN, ^ref, :process, ^pid, :normal}, 1_000

    # Allow the supervised owner GenServer to process the :monitor cast and resulting :DOWN message.
    :sys.get_state(PaperForge.PerformanceCache)
    :sys.get_state(PaperForge.PerformanceCache)

    assert :ets.match_object(:paper_forge_performance_cache, {{:entry, pid, :_, :_}, :_}) == []
    assert :ets.match_object(:paper_forge_performance_cache, {{:order, pid, :_}, :_}) == []
    assert :ets.match_object(:paper_forge_performance_cache_stats, {{pid, :_}, :_, :_}) == []
  end

  test "Declarative.Cache fallback isolates concurrent processes, enforces limit, and supports clear/0" do
    assert :ets.whereis(:paper_forge_declarative_fallback_cache) != :undefined

    tasks =
      for worker_id <- 1..12 do
        Task.async(fn ->
          DeclarativeCache.clear()

          assert DeclarativeCache.fetch("missing") == :error

          assert DeclarativeCache.fetch_ok("k", fn -> {:ok, {:compiled, worker_id}} end) ==
                   {:ok, {:compiled, worker_id}}

          assert DeclarativeCache.fetch("k") == {:ok, {:compiled, worker_id}}

          assert DeclarativeCache.fetch_ok("err", fn -> {:error, :bad} end) == {:error, :bad}
          assert DeclarativeCache.fetch("err") == :error

          for i <- 1..35 do
            DeclarativeCache.put("item_#{i}", i)
          end

          # Limit is 32, so oldest entries (1..3) are evicted while newest (35) is retained.
          assert DeclarativeCache.fetch("item_35") == {:ok, 35}
          assert DeclarativeCache.fetch("item_1") == :error

          DeclarativeCache.clear()
          assert DeclarativeCache.fetch("item_35") == :error
          :ok
        end)
      end

    assert Enum.all?(Task.await_many(tasks, 5_000), &(&1 == :ok))
  end

  test "Declarative.Cache cleans up fallback ETS entries when ephemeral processes exit" do
    parent = self()

    {pid, ref} =
      spawn_monitor(fn ->
        DeclarativeCache.put("ephemeral_key", :compiled_value)
        assert DeclarativeCache.fetch("ephemeral_key") == {:ok, :compiled_value}
        send(parent, :populated)
      end)

    assert_receive :populated, 1_000
    assert_receive {:DOWN, ^ref, :process, ^pid, :normal}, 1_000

    :sys.get_state(PaperForge.Declarative.Cache)
    :sys.get_state(PaperForge.Declarative.Cache)

    assert :ets.lookup(:paper_forge_declarative_fallback_cache, pid) == []
  end
end
