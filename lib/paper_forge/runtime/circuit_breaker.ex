defmodule PaperForge.Runtime.CircuitBreaker do
  @moduledoc """
  Bounded per-resource circuit breaker backed by `:ets`.

  Uses an `:ets` table with `read_concurrency: true` for lock-free checks on
  healthy paths (`0` `GenServer` calls when no circuit state is open), while
  serializing failure recording, state resets, and LRU/expiration pruning
  through the `GenServer`.

  You can optionally add it to your application's supervision tree:

      children = [
        {PaperForge.Runtime.CircuitBreaker, []}
      ]

      Supervisor.start_link(children, strategy: :one_for_one)

  If not supervised explicitly, `PaperForge.Runtime.CircuitBreaker` lazily
  self-starts on first use.
  """

  use GenServer

  alias PaperForge.Error
  alias PaperForge.Telemetry

  @name __MODULE__
  @table :paper_forge_circuit_breaker
  @default_failure_threshold 3
  @default_reset_after_ms 5_000
  @default_max_entries 1_024
  @default_trip_on :all

  @doc """
  Starts the circuit breaker server.

  ## Options

  - `:name` — registered process name. Defaults to `PaperForge.Runtime.CircuitBreaker`.
  """
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(options \\ []) when is_list(options) do
    name = Keyword.get(options, :name, @name)
    GenServer.start_link(__MODULE__, %{}, name: name)
  end

  @doc """
  Executes `function` under the circuit breaker for `key`.

  Returns `{:error, %PaperForge.Error{}}` immediately when the circuit for `key`
  is open.

  ## Options

  - `:failure_threshold` — consecutive failures before opening the circuit. Defaults to `3`.
  - `:reset_after_ms` — milliseconds before an open circuit allows a retry. Defaults to `5_000`.
  - `:max_entries` — maximum tracked resource keys before pruning oldest entries. Defaults to `1_024`.
  - `:trip_on` — `:all` (any `{:error, _}` or exception/throw) or `:runtime`
    (only `{:error, %PaperForge.Error{}}`). Defaults to `:all`.
  """
  @spec protect(term(), (-> {:ok, term()} | {:error, term()}), keyword()) ::
          {:ok, term()} | {:error, term() | Error.t()}
  def protect(key, function, options \\ []) when is_function(function, 0) do
    options = validate_options!(options)
    trip_on = Keyword.fetch!(options, :trip_on)

    ensure_started()

    case allow_from_ets(key, options) do
      :ok ->
        result = execute_protected(key, function, trip_on, options)

        outcome =
          if trip?(result, trip_on),
            do: result,
            else: {:ok, :healthy}

        record_outcome(key, outcome, options)

        result

      {:open, retry_after_ms} ->
        {:error, Error.circuit_open(key, retry_after_ms)}
    end
  end

  @doc """
  Clears all recorded circuit breaker entries and resets the `:ets` table.
  """
  @spec reset() :: :ok
  def reset do
    ensure_started()
    GenServer.call(@name, :reset)
  end

  @impl true
  def init(_) do
    if :ets.whereis(@table) != :undefined do
      :ets.delete(@table)
    end

    :ets.new(@table, [:named_table, :public, :set, read_concurrency: true])
    {:ok, %{}}
  end

  @impl true
  def handle_call(:reset, _from, _state) do
    :ets.delete_all_objects(@table)
    {:reply, :ok, %{}}
  end

  def handle_call({:allow, key, options}, _from, state) do
    now = System.monotonic_time(:millisecond)
    pruned = prune_state(state, now, max_entries(options))
    sync_ets_removals(state, pruned)

    case Map.get(pruned, key) do
      %{failures: failures, opened_until: opened_until}
      when failures > 0 and is_integer(opened_until) and opened_until > now ->
        {:reply, {:open, opened_until - now}, pruned}

      %{opened_until: opened_until} when is_integer(opened_until) ->
        :ets.delete(@table, key)
        {:reply, :ok, Map.delete(pruned, key)}

      _ ->
        {:reply, :ok, pruned}
    end
  end

  def handle_call({:record, key, {:ok, _value}, _options}, _from, state) do
    :ets.delete(@table, key)
    {:reply, :ok, Map.delete(state, key)}
  end

  def handle_call({:record, key, {:error, _reason}, options}, _from, state) do
    threshold = Keyword.get(options, :failure_threshold, @default_failure_threshold)
    reset_after_ms = Keyword.get(options, :reset_after_ms, @default_reset_after_ms)
    maximum = max_entries(options)
    now = System.monotonic_time(:millisecond)

    entry = Map.get(state, key, %{failures: 0, opened_until: nil})
    failures = entry.failures + 1
    just_opened? = is_nil(entry.opened_until) and failures >= threshold

    updated = %{
      failures: failures,
      opened_until:
        if(failures >= threshold,
          do: now + reset_after_ms,
          else: nil
        ),
      expires_at: now + reset_after_ms,
      updated_at: now
    }

    next_state =
      state
      |> prune_state(now, maximum)
      |> put_bounded(key, updated, maximum)

    sync_ets_removals(state, next_state)

    if Map.has_key?(next_state, key) do
      :ets.insert(@table, {key, updated})
    end

    if just_opened? do
      Telemetry.circuit_breaker_open(key, failures, reset_after_ms)
    end

    {:reply, :ok, next_state}
  end

  defp execute_protected(key, function, trip_on, options) do
    function.()
  rescue
    exception ->
      if trip_on == :all do
        GenServer.call(@name, {:record, key, {:error, exception}, options})
      end

      reraise exception, __STACKTRACE__
  catch
    kind, reason ->
      if trip_on == :all do
        GenServer.call(@name, {:record, key, {:error, {kind, reason}}, options})
      end

      :erlang.raise(kind, reason, __STACKTRACE__)
  end

  defp allow_from_ets(key, options) do
    case :ets.lookup(@table, key) do
      [] ->
        :ok

      [{^key, %{failures: failures, opened_until: opened_until, expires_at: expires_at}}] ->
        evaluate_cached_entry(key, failures, opened_until, expires_at, options)
    end
  rescue
    ArgumentError ->
      GenServer.call(@name, {:allow, key, options})
  end

  defp evaluate_cached_entry(key, failures, opened_until, expires_at, options) do
    now = System.monotonic_time(:millisecond)

    cond do
      expires_at <= now or (is_integer(opened_until) and opened_until <= now) ->
        GenServer.call(@name, {:allow, key, options})

      failures > 0 and is_integer(opened_until) and opened_until > now ->
        {:open, opened_until - now}

      true ->
        :ok
    end
  end

  defp record_outcome(key, {:ok, :healthy} = outcome, options) do
    if has_ets_entry?(key) do
      GenServer.call(@name, {:record, key, outcome, options})
    else
      :ok
    end
  end

  defp record_outcome(key, outcome, options) do
    GenServer.call(@name, {:record, key, outcome, options})
  end

  defp has_ets_entry?(key) do
    :ets.lookup(@table, key) != []
  rescue
    ArgumentError -> false
  end

  defp sync_ets_removals(previous_state, next_state)
       when previous_state === next_state do
    :ok
  end

  defp sync_ets_removals(previous_state, next_state) do
    Enum.each(previous_state, fn {existing_key, _entry} ->
      if not Map.has_key?(next_state, existing_key) do
        :ets.delete(@table, existing_key)
      end
    end)
  end

  defp trip?({:error, %PaperForge.Error{}}, :runtime), do: true
  defp trip?({:error, _reason}, :runtime), do: false
  defp trip?({:error, _reason}, :all), do: true
  defp trip?(_result, _mode), do: false

  defp validate_options!(options) when is_list(options) do
    unless Keyword.keyword?(options) do
      raise ArgumentError, "options must be a keyword list, got: #{inspect(options)}"
    end

    [
      max_entries:
        validate_positive_integer!(
          Keyword.get(options, :max_entries, @default_max_entries),
          :max_entries
        ),
      failure_threshold:
        validate_positive_integer!(
          Keyword.get(options, :failure_threshold, @default_failure_threshold),
          :failure_threshold
        ),
      reset_after_ms:
        validate_positive_integer!(
          Keyword.get(options, :reset_after_ms, @default_reset_after_ms),
          :reset_after_ms
        ),
      trip_on: validate_trip_on!(Keyword.get(options, :trip_on, @default_trip_on))
    ]
  end

  defp validate_options!(options) do
    raise ArgumentError, "options must be a keyword list, got: #{inspect(options)}"
  end

  defp validate_positive_integer!(value, _key) when is_integer(value) and value > 0, do: value

  defp validate_positive_integer!(value, key) do
    raise ArgumentError, "#{key} must be a positive integer, got: #{inspect(value)}"
  end

  defp validate_trip_on!(value) when value in [:all, :runtime], do: value

  defp validate_trip_on!(value) do
    raise ArgumentError, "trip_on must be :all or :runtime, got: #{inspect(value)}"
  end

  defp max_entries(options) do
    validate_positive_integer!(
      Keyword.get(options, :max_entries, @default_max_entries),
      :max_entries
    )
  end

  defp prune_state(state, _now, _maximum) when map_size(state) == 0, do: state

  defp prune_state(state, now, maximum) do
    if map_size(state) <= maximum and not has_expired_entry?(state, now) do
      state
    else
      state
      |> Enum.reject(&expired_entry?(&1, now))
      |> Map.new()
      |> trim_to(maximum)
    end
  end

  defp has_expired_entry?(state, now) do
    Enum.any?(state, &expired_entry?(&1, now))
  end

  defp expired_entry?({_key, entry}, now) do
    Map.get(entry, :expires_at, now + 1) <= now
  end

  defp put_bounded(state, key, entry, maximum) do
    state
    |> Map.put(key, entry)
    |> trim_to(maximum)
  end

  defp trim_to(state, maximum) when map_size(state) <= maximum, do: state

  defp trim_to(state, maximum) do
    state
    |> Enum.sort_by(fn {_key, entry} -> Map.get(entry, :updated_at, 0) end, :desc)
    |> Enum.take(maximum)
    |> Map.new()
  end

  defp ensure_started do
    case Process.whereis(@name) do
      nil ->
        case GenServer.start(__MODULE__, %{}, name: @name) do
          {:ok, _pid} -> :ok
          {:error, {:already_started, _pid}} -> :ok
        end

      _pid ->
        :ok
    end
  end
end
