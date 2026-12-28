defmodule PaperForge.PerformanceCache do
  @moduledoc false

  use GenServer

  @table :paper_forge_performance_cache
  @stats_table :paper_forge_performance_cache_stats
  @default_limit 512
  @hits_pos 2
  @misses_pos 3

  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts \\ []) do
    name = Keyword.get(opts, :name, __MODULE__)
    GenServer.start_link(__MODULE__, :ok, name: name)
  end

  @spec fetch(atom(), term(), (-> term()), pos_integer()) :: term()
  def fetch(namespace, key, producer, limit \\ @default_limit)
      when is_atom(namespace) and is_function(producer, 0) and is_integer(limit) and limit > 0 do
    pid = self()
    entry_key = {:entry, pid, namespace, key}

    case lookup_entry(entry_key) do
      {:ok, value} ->
        increment_stat(pid, namespace, @hits_pos)
        value

      :miss ->
        ensure_tables()
        value = producer.()
        ensure_monitored(pid)
        increment_stat(pid, namespace, @misses_pos)
        put_entry(pid, namespace, key, value, limit)
        value
    end
  end

  @spec reset() :: :ok
  def reset do
    pid = self()
    delete_pid_entries(pid)
    delete_pid_stats(pid)
    :ok
  end

  @spec stats() :: map()
  def stats do
    if :ets.whereis(@stats_table) != :undefined do
      pid = self()

      @stats_table
      |> :ets.match_object({{pid, :_}, :_, :_})
      |> Map.new(fn {{^pid, namespace}, hits, misses} ->
        {namespace, %{hits: hits, misses: misses}}
      end)
    else
      %{}
    end
  rescue
    ArgumentError -> %{}
  end

  @impl true
  def init(:ok) do
    ensure_tables()
    {:ok, %{}}
  end

  @impl true
  def handle_cast({:monitor, pid}, state) when is_pid(pid) do
    Process.monitor(pid)
    {:noreply, state}
  end

  @impl true
  def handle_info({:DOWN, _ref, :process, pid, _reason}, state) do
    cleanup_pid(pid)
    {:noreply, state}
  end

  defp ensure_tables do
    ensure_table(@table)
    ensure_table(@stats_table)
  end

  defp ensure_table(table) do
    if :ets.whereis(table) == :undefined do
      :ets.new(table, [
        :named_table,
        :public,
        :set,
        {:read_concurrency, true},
        {:write_concurrency, true}
      ])
    end

    :ok
  rescue
    ArgumentError -> :ok
  end

  defp lookup_entry(entry_key) do
    case :ets.lookup(@table, entry_key) do
      [{^entry_key, value}] -> {:ok, value}
      [] -> :miss
    end
  rescue
    ArgumentError -> :miss
  end

  defp lookup_order(order_key) do
    case :ets.lookup(@table, order_key) do
      [{^order_key, {size, order}}] -> {size, order}
      [] -> {0, :queue.new()}
    end
  rescue
    ArgumentError -> {0, :queue.new()}
  end

  defp increment_stat(pid, namespace, pos) do
    :ets.update_counter(@stats_table, {pid, namespace}, {pos, 1}, {{pid, namespace}, 0, 0})
    :ok
  rescue
    ArgumentError -> :ok
  end

  defp put_entry(pid, namespace, key, value, limit) do
    entry_key = {:entry, pid, namespace, key}

    if :ets.member(@table, entry_key) do
      :ets.insert(@table, {entry_key, value})
    else
      order_key = {:order, pid, namespace}
      {size, order} = lookup_order(order_key)
      {next_size, next_order} = enqueue_entry(pid, namespace, key, size, order, limit)
      :ets.insert(@table, [{entry_key, value}, {order_key, {next_size, next_order}}])
    end

    :ok
  rescue
    ArgumentError -> :ok
  end

  defp enqueue_entry(pid, namespace, key, size, order, limit) when size >= limit do
    case :queue.out(order) do
      {{:value, evicted_key}, remaining_order} ->
        :ets.delete(@table, {:entry, pid, namespace, evicted_key})
        {size, :queue.in(key, remaining_order)}

      {:empty, _queue} ->
        {1, :queue.in(key, :queue.new())}
    end
  end

  defp enqueue_entry(_pid, _namespace, key, size, order, _limit) do
    {size + 1, :queue.in(key, order)}
  end

  defp ensure_monitored(pid) do
    if :ets.insert_new(@table, {{:owner, pid}, true}) and Process.whereis(__MODULE__) != nil do
      GenServer.cast(__MODULE__, {:monitor, pid})
    end

    :ok
  rescue
    ArgumentError -> :ok
  end

  defp cleanup_pid(pid) do
    delete_pid_entries(pid)
    delete_pid_stats(pid)

    if :ets.whereis(@table) != :undefined do
      :ets.delete(@table, {:owner, pid})
    end

    :ok
  rescue
    ArgumentError -> :ok
  end

  defp delete_pid_entries(pid) do
    if :ets.whereis(@table) != :undefined do
      :ets.match_delete(@table, {{:entry, pid, :_, :_}, :_})
      :ets.match_delete(@table, {{:order, pid, :_}, :_})
    end

    :ok
  rescue
    ArgumentError -> :ok
  end

  defp delete_pid_stats(pid) do
    if :ets.whereis(@stats_table) != :undefined do
      :ets.match_delete(@stats_table, {{pid, :_}, :_, :_})
    end

    :ok
  rescue
    ArgumentError -> :ok
  end
end
