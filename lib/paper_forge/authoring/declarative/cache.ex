defmodule PaperForge.Declarative.Cache do
  @moduledoc false

  use GenServer

  alias PaperForge.Cache, as: SharedCache

  @table :paper_forge_declarative_fallback_cache
  @limit 32

  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts \\ []) do
    name = Keyword.get(opts, :name, __MODULE__)
    GenServer.start_link(__MODULE__, :ok, name: name)
  end

  @spec fetch(binary()) :: {:ok, term()} | :error
  def fetch(key) do
    if SharedCache.active?() do
      SharedCache.get(:template, key)
    else
      case lookup_entries(self()) |> List.keyfind(key, 0) do
        {^key, value} -> {:ok, value}
        nil -> :error
      end
    end
  end

  @spec fetch_ok(binary(), (-> {:ok, term()} | {:error, term()})) ::
          {:ok, term()} | {:error, term()}
  def fetch_ok(key, producer) when is_function(producer, 0) do
    if SharedCache.active?() do
      SharedCache.fetch_ok(:template, key, producer)
    else
      fetch_ok_local(key, producer)
    end
  end

  defp fetch_ok_local(key, producer) do
    case fetch(key) do
      {:ok, compiled} -> {:ok, compiled}
      :error -> compile_and_put_local(key, producer)
    end
  end

  defp compile_and_put_local(key, producer) do
    case producer.() do
      {:ok, compiled} -> {:ok, put(key, compiled)}
      error -> error
    end
  end

  @spec put(binary(), term()) :: term()
  def put(key, value) do
    if SharedCache.active?() do
      SharedCache.put(:template, key, value)
    else
      put_local(key, value)
    end
  end

  @spec clear() :: :ok
  def clear do
    delete_local(self())
    SharedCache.clear(:template)
  end

  @spec hash(term()) :: binary()
  def hash(value) do
    value
    |> :erlang.term_to_binary([:deterministic])
    |> then(&:crypto.hash(:sha256, &1))
    |> Base.encode16(case: :lower)
  end

  @impl true
  def init(:ok) do
    ensure_table()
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

  defp put_local(key, value) do
    ensure_table()
    pid = self()
    ensure_monitored(pid)

    entries =
      [{key, value} | lookup_entries(pid) |> List.keydelete(key, 0)]
      |> Enum.take(@limit)

    :ets.insert(@table, {pid, entries})
    value
  rescue
    ArgumentError -> value
  end

  defp lookup_entries(pid) do
    if :ets.whereis(@table) != :undefined do
      case :ets.lookup(@table, pid) do
        [{^pid, entries}] -> entries
        [] -> []
      end
    else
      []
    end
  rescue
    ArgumentError -> []
  end

  defp delete_local(pid) do
    if :ets.whereis(@table) != :undefined do
      :ets.delete(@table, pid)
    end

    :ok
  rescue
    ArgumentError -> :ok
  end

  defp cleanup_pid(pid) do
    if :ets.whereis(@table) != :undefined do
      :ets.delete(@table, pid)
      :ets.delete(@table, {:owner, pid})
    end

    :ok
  rescue
    ArgumentError -> :ok
  end

  defp ensure_monitored(pid) do
    if :ets.insert_new(@table, {{:owner, pid}, true}) and Process.whereis(__MODULE__) != nil do
      GenServer.cast(__MODULE__, {:monitor, pid})
    end

    :ok
  rescue
    ArgumentError -> :ok
  end

  defp ensure_table do
    if :ets.whereis(@table) == :undefined do
      :ets.new(@table, [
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
end
