defmodule PaperForge.Runtime.CSSCache do
  @moduledoc """
  Supervised `:ets` table owner for the CSS parser cache (`:paper_forge_css_cache`).

  Started automatically by the `:paper_forge` OTP application so that parsed CSS
  stylesheets are owned by a long-lived supervised process rather than an
  ephemeral caller process.
  """

  use GenServer

  @table :paper_forge_css_cache

  @doc """
  Starts the supervised CSS cache owner process.
  """
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts \\ []) do
    name = Keyword.get(opts, :name, __MODULE__)
    GenServer.start_link(__MODULE__, :ok, name: name)
  end

  @doc """
  Returns the `:ets` table name managed by this process (`:paper_forge_css_cache`).
  """
  @spec table() :: atom()
  def table, do: @table

  @doc """
  Clears all cached CSS entries from `:paper_forge_css_cache`.
  """
  @spec clear() :: :ok
  def clear do
    if :ets.whereis(@table) != :undefined do
      :ets.delete_all_objects(@table)
    end

    :ok
  rescue
    ArgumentError -> :ok
  end

  @impl true
  def init(:ok) do
    ensure_table()
    {:ok, %{table: @table}}
  end

  defp ensure_table do
    if :ets.whereis(@table) == :undefined do
      :ets.new(@table, [
        :named_table,
        :public,
        :set,
        {:read_concurrency, true}
      ])
    end

    :ok
  rescue
    ArgumentError -> :ok
  end
end
