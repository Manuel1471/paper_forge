defmodule PaperForge.Declarative.Cache do
  @moduledoc false

  alias PaperForge.Cache, as: SharedCache

  @key {__MODULE__, :entries}
  @limit 32

  @spec fetch(binary()) :: {:ok, term()} | :error
  def fetch(key) do
    if SharedCache.active?() do
      SharedCache.get(:template, key)
    else
      case Process.get(@key, []) |> List.keyfind(key, 0) do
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
      entries =
        [{key, value} | Process.get(@key, []) |> List.keydelete(key, 0)] |> Enum.take(@limit)

      Process.put(@key, entries)
      value
    end
  end

  @spec clear() :: :ok
  def clear do
    Process.delete(@key)
    SharedCache.clear(:template)
  end

  @spec hash(term()) :: binary()
  def hash(value) do
    value
    |> :erlang.term_to_binary([:deterministic])
    |> then(&:crypto.hash(:sha256, &1))
    |> Base.encode16(case: :lower)
  end
end
