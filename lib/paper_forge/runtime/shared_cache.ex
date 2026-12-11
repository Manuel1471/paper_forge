defmodule PaperForge.Cache do
  @moduledoc """
  Optional supervised `:ets` cache for cross-process template and font reuse.

  By default, PaperForge keeps caches process-local so rendering requires no
  global processes. High-throughput applications (such as Phoenix endpoints or
  background job pools) can add `PaperForge.Cache` to their supervision tree to
  share compiled declarative templates and parsed TrueType font tables across
  all BEAM processes with lock-free `:ets` reads (`read_concurrency: true`):

      children = [
        {PaperForge.Cache, max_templates: 256, max_fonts: 64}
      ]

      Supervisor.start_link(children, strategy: :one_for_one)

  `fetch/3` provides non-blocking per-key singleflight (stampede coalescing):
  when multiple concurrent processes miss the same `{namespace, key}` at once,
  only one leader executes `producer.()` outside the `GenServer` while waiting
  processes coalesce without blocking unrelated cache keys. If the leader raises,
  throws, or exits, waiting callers retry and elect a new leader cleanly.
  """

  use GenServer

  @name __MODULE__
  @table :paper_forge_shared_cache
  @counters_key {:__meta__, :counters}
  @default_max_templates 128
  @default_max_fonts 64
  @default_max_subsets 256

  @template_hits_idx 1
  @template_misses_idx 2
  @font_hits_idx 3
  @font_misses_idx 4
  @subset_hits_idx 5
  @subset_misses_idx 6

  @type namespace :: :template | :font | :subset

  @type namespace_stats :: %{
          hits: non_neg_integer(),
          misses: non_neg_integer(),
          size: non_neg_integer()
        }

  @type stats :: %{
          template: namespace_stats(),
          font: namespace_stats(),
          subset: namespace_stats()
        }

  @doc """
  Starts the shared `:ets` cache server.

  ## Options

  - `:max_templates` — maximum cached compiled templates. Defaults to `128`.
  - `:max_fonts` — maximum cached parsed TrueType font entries. Defaults to `64`.
  - `:max_subsets` — maximum cached compressed TrueType font subset entries. Defaults to `256`.
  """
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(options \\ []) do
    config = validate_options!(options)
    GenServer.start_link(__MODULE__, config, name: @name)
  end

  @doc """
  Stops the shared cache server if it is running.
  """
  @spec stop(GenServer.server()) :: :ok
  def stop(server \\ @name) do
    case resolve_server(server) do
      nil ->
        :ok

      target ->
        try do
          GenServer.stop(target)
        catch
          :exit, _reason -> :ok
        end
    end
  end

  @doc """
  Returns `true` when the shared `:ets` cache table is active.
  """
  @spec active?() :: boolean()
  def active? do
    :ets.whereis(@table) != :undefined
  end

  @doc """
  Looks up a cached entry in `namespace` (`:template`, `:font`, or `:subset`) without locking.
  """
  @spec get(namespace(), term()) :: {:ok, term()} | :error
  def get(namespace, key) when namespace in [:template, :font, :subset] do
    if active?() do
      lookup_entry(namespace, key)
    else
      :error
    end
  end

  @doc """
  Inserts `value` under `{namespace, key}` when active, evicting the oldest entry
  in that namespace if its configured capacity is exceeded. Returns `value`.
  """
  @spec put(namespace(), term(), value) :: value when value: var
  def put(namespace, key, value) when namespace in [:template, :font, :subset] do
    if active?() do
      try do
        GenServer.call(@name, {:put, namespace, key, value})
      catch
        :exit, _reason -> value
      end
    else
      value
    end
  end

  @doc """
  Returns the cached value for `{namespace, key}` when active, or computes and
  stores `producer.()` on a miss. Calls `producer.()` directly when inactive.

  Concurrent misses for the same `{namespace, key}` are coalesced with
  non-blocking per-key singleflight: only one leader invokes `producer.()` while
  other callers wait for its result without blocking unrelated keys. If the
  leader raises, throws, or exits, waiting callers retry and elect a new leader.
  """
  @spec fetch(namespace(), term(), (-> value)) :: value when value: var
  def fetch(namespace, key, producer)
      when namespace in [:template, :font, :subset] and is_function(producer, 0) do
    if active?() do
      fetch_active(namespace, key, producer)
    else
      producer.()
    end
  end

  @doc """
  Singleflight cache fetch for `{:ok, value} | {:error, reason}` producers.

  Caches and returns `{:ok, value}` on success while passing `{:error, reason}`
  through to coalesced callers without storing errors in `:ets`.
  """
  @spec fetch_ok(namespace(), term(), (-> {:ok, value} | {:error, reason})) ::
          {:ok, value} | {:error, reason}
        when value: var, reason: var
  def fetch_ok(namespace, key, producer)
      when namespace in [:template, :font, :subset] and is_function(producer, 0) do
    if active?() do
      fetch_ok_active(namespace, key, producer)
    else
      producer.()
    end
  end

  @doc """
  Clears all cached entries and resets hit/miss counters across all namespaces.
  """
  @spec clear() :: :ok
  def clear do
    if active?() do
      try do
        GenServer.call(@name, :clear)
      catch
        :exit, _reason -> :ok
      end
    else
      :ok
    end
  end

  @doc """
  Clears cached entries and resets hit/miss counters for a single `namespace`.
  """
  @spec clear(namespace()) :: :ok
  def clear(namespace) when namespace in [:template, :font, :subset] do
    if active?() do
      try do
        GenServer.call(@name, {:clear, namespace})
      catch
        :exit, _reason -> :ok
      end
    else
      :ok
    end
  end

  @doc """
  Returns hit, miss, and entry count statistics for `:template`, `:font`, and `:subset`.
  """
  @spec stats() :: stats()
  def stats do
    if active?() do
      read_stats()
    else
      empty_stats()
    end
  end

  @impl true
  def init(config) do
    if :ets.whereis(@table) != :undefined do
      :ets.delete(@table)
    end

    :ets.new(@table, [:named_table, :public, :set, read_concurrency: true])
    counters = :atomics.new(6, [])
    :ets.insert(@table, {@counters_key, counters})

    state = %{
      limits: %{
        template: config.max_templates,
        font: config.max_fonts,
        subset: config.max_subsets
      },
      counters: counters,
      buckets: %{
        template: empty_bucket(),
        font: empty_bucket(),
        subset: empty_bucket()
      },
      in_flight: %{},
      monitors: %{}
    }

    {:ok, state}
  end

  @impl true
  def handle_call({:put, namespace, key, value}, _from, state) do
    {:reply, value, store_entry(state, namespace, key, value)}
  end

  def handle_call({:acquire, namespace, key, owner_pid}, from, state) do
    flight_key = {namespace, key}

    case :ets.lookup(@table, flight_key) do
      [{_, value}] ->
        increment_counter(hit_index(namespace))
        {:reply, {:cached, value}, state}

      [] ->
        acquire_miss(flight_key, namespace, owner_pid, from, state)
    end
  end

  def handle_call({:complete, namespace, key, {:ok, value}}, _from, state) do
    next_state = store_entry(state, namespace, key, value)
    {flight, next_in_flight} = Map.pop(next_state.in_flight, {namespace, key})
    next_monitors = release_flight_monitor(flight, next_state.monitors)

    reply_waiters_cached(flight, namespace, value)

    {:reply, value, %{next_state | in_flight: next_in_flight, monitors: next_monitors}}
  end

  def handle_call({:complete, namespace, key, {:error, :failed}}, _from, state) do
    {flight, next_in_flight} = Map.pop(state.in_flight, {namespace, key})
    next_monitors = release_flight_monitor(flight, state.monitors)

    reply_waiters(flight, :retry)

    {:reply, :ok, %{state | in_flight: next_in_flight, monitors: next_monitors}}
  end

  def handle_call({:complete, namespace, key, {:pass_through, result}}, _from, state) do
    {flight, next_in_flight} = Map.pop(state.in_flight, {namespace, key})
    next_monitors = release_flight_monitor(flight, state.monitors)

    reply_waiters(flight, {:pass_through, result})

    {:reply, result, %{state | in_flight: next_in_flight, monitors: next_monitors}}
  end

  def handle_call(:clear, _from, state) do
    :ets.delete_all_objects(@table)
    reset_all_counters(state.counters)
    :ets.insert(@table, {@counters_key, state.counters})

    next_state = %{
      state
      | buckets: %{template: empty_bucket(), font: empty_bucket(), subset: empty_bucket()}
    }

    {:reply, :ok, next_state}
  end

  def handle_call({:clear, namespace}, _from, state) do
    bucket = Map.fetch!(state.buckets, namespace)

    Enum.each(Map.keys(bucket.key_to_seq), fn key ->
      :ets.delete(@table, {namespace, key})
    end)

    :atomics.put(state.counters, hit_index(namespace), 0)
    :atomics.put(state.counters, miss_index(namespace), 0)

    next_state = %{state | buckets: Map.put(state.buckets, namespace, empty_bucket())}
    {:reply, :ok, next_state}
  end

  @impl true
  def handle_info({:DOWN, ref, :process, _pid, _reason}, state) do
    case Map.pop(state.monitors, ref) do
      {nil, next_monitors} ->
        {:noreply, %{state | monitors: next_monitors}}

      {flight_key, next_monitors} ->
        {flight, next_in_flight} = Map.pop(state.in_flight, flight_key)
        reply_waiters(flight, :retry)
        {:noreply, %{state | in_flight: next_in_flight, monitors: next_monitors}}
    end
  end

  defp fetch_active(namespace, key, producer) do
    case lookup_hit_only(namespace, key) do
      {:ok, cached} -> cached
      :error -> acquire_and_fetch(namespace, key, producer)
    end
  end

  defp fetch_ok_active(namespace, key, producer) do
    case lookup_hit_only(namespace, key) do
      {:ok, _cached} = hit -> hit
      :error -> acquire_and_fetch_ok(namespace, key, producer)
    end
  end

  defp acquire_flight(namespace, key) do
    GenServer.call(@name, {:acquire, namespace, key, self()}, :infinity)
  catch
    :exit, _reason -> :fallback
  end

  defp acquire_and_fetch(namespace, key, producer) do
    case acquire_flight(namespace, key) do
      {:cached, value} -> value
      :compute -> run_flight(namespace, key, producer)
      :retry -> fetch(namespace, key, producer)
      :fallback -> producer.()
    end
  end

  defp acquire_and_fetch_ok(namespace, key, producer) do
    case acquire_flight(namespace, key) do
      {:cached, value} -> {:ok, value}
      {:pass_through, result} -> result
      :compute -> run_flight_ok(namespace, key, producer)
      :retry -> fetch_ok(namespace, key, producer)
      :fallback -> producer.()
    end
  end

  defp run_flight(namespace, key, producer) do
    value = producer.()
    complete_flight(namespace, key, {:ok, value})
  rescue
    exception ->
      complete_flight(namespace, key, {:error, :failed})
      reraise exception, __STACKTRACE__
  catch
    kind, reason ->
      complete_flight(namespace, key, {:error, :failed})
      :erlang.raise(kind, reason, __STACKTRACE__)
  end

  defp run_flight_ok(namespace, key, producer) do
    case producer.() do
      {:ok, value} ->
        {:ok, complete_flight(namespace, key, {:ok, value})}

      other ->
        complete_flight(namespace, key, {:pass_through, other})
    end
  rescue
    exception ->
      complete_flight(namespace, key, {:error, :failed})
      reraise exception, __STACKTRACE__
  catch
    kind, reason ->
      complete_flight(namespace, key, {:error, :failed})
      :erlang.raise(kind, reason, __STACKTRACE__)
  end

  defp complete_flight(namespace, key, {:ok, value} = outcome) do
    GenServer.call(@name, {:complete, namespace, key, outcome}, :infinity)
  catch
    :exit, _reason -> value
  end

  defp complete_flight(namespace, key, {:pass_through, result} = outcome) do
    GenServer.call(@name, {:complete, namespace, key, outcome}, :infinity)
  catch
    :exit, _reason -> result
  end

  defp complete_flight(namespace, key, {:error, :failed} = outcome) do
    GenServer.call(@name, {:complete, namespace, key, outcome}, :infinity)
  catch
    :exit, _reason -> :ok
  end

  defp acquire_miss(flight_key, namespace, owner_pid, from, state) do
    case Map.fetch(state.in_flight, flight_key) do
      {:ok, flight} ->
        updated_flight = %{flight | waiters: [from | flight.waiters]}
        {:noreply, %{state | in_flight: Map.put(state.in_flight, flight_key, updated_flight)}}

      :error ->
        ref = Process.monitor(owner_pid)
        flight = %{owner: owner_pid, ref: ref, waiters: []}
        increment_counter(miss_index(namespace))

        next_state = %{
          state
          | in_flight: Map.put(state.in_flight, flight_key, flight),
            monitors: Map.put(state.monitors, ref, flight_key)
        }

        {:reply, :compute, next_state}
    end
  end

  defp release_flight_monitor(nil, monitors), do: monitors

  defp release_flight_monitor(%{ref: ref}, monitors) do
    Process.demonitor(ref, [:flush])
    Map.delete(monitors, ref)
  end

  defp reply_waiters_cached(nil, _namespace, _value), do: :ok
  defp reply_waiters_cached(%{waiters: []}, _namespace, _value), do: :ok

  defp reply_waiters_cached(%{waiters: waiters}, namespace, value) do
    hit_idx = hit_index(namespace)

    waiters
    |> Enum.reverse()
    |> Enum.each(fn waiter ->
      increment_counter(hit_idx)
      GenServer.reply(waiter, {:cached, value})
    end)
  end

  defp reply_waiters(nil, _message), do: :ok
  defp reply_waiters(%{waiters: []}, _message), do: :ok

  defp reply_waiters(%{waiters: waiters}, message) do
    waiters
    |> Enum.reverse()
    |> Enum.each(fn waiter -> GenServer.reply(waiter, message) end)
  end

  defp store_entry(state, namespace, key, value) do
    limit = Map.fetch!(state.limits, namespace)
    bucket = Map.fetch!(state.buckets, namespace)
    updated_bucket = put_in_bucket(bucket, namespace, key, value, limit)
    %{state | buckets: Map.put(state.buckets, namespace, updated_bucket)}
  end

  defp lookup_hit_only(namespace, key) do
    case :ets.lookup(@table, {namespace, key}) do
      [{_, value}] ->
        increment_counter(hit_index(namespace))
        {:ok, value}

      [] ->
        :error
    end
  rescue
    ArgumentError -> :error
  end

  defp lookup_entry(namespace, key) do
    case :ets.lookup(@table, {namespace, key}) do
      [{_, value}] ->
        increment_counter(hit_index(namespace))
        {:ok, value}

      [] ->
        increment_counter(miss_index(namespace))
        :error
    end
  rescue
    ArgumentError -> :error
  end

  defp increment_counter(index) do
    case :ets.lookup(@table, @counters_key) do
      [{_, counters}] ->
        :atomics.add(counters, index, 1)
        :ok

      [] ->
        :ok
    end
  rescue
    ArgumentError -> :ok
  end

  defp read_stats do
    case :ets.lookup(@table, @counters_key) do
      [{_, counters}] ->
        %{
          template: %{
            hits: :atomics.get(counters, @template_hits_idx),
            misses: :atomics.get(counters, @template_misses_idx),
            size: namespace_size(:template)
          },
          font: %{
            hits: :atomics.get(counters, @font_hits_idx),
            misses: :atomics.get(counters, @font_misses_idx),
            size: namespace_size(:font)
          },
          subset: %{
            hits: :atomics.get(counters, @subset_hits_idx),
            misses: :atomics.get(counters, @subset_misses_idx),
            size: namespace_size(:subset)
          }
        }

      [] ->
        empty_stats()
    end
  rescue
    ArgumentError -> empty_stats()
  end

  defp namespace_size(namespace) do
    :ets.select_count(@table, [{{{namespace, :_}, :_}, [], [true]}])
  end

  defp empty_stats do
    %{
      template: %{hits: 0, misses: 0, size: 0},
      font: %{hits: 0, misses: 0, size: 0},
      subset: %{hits: 0, misses: 0, size: 0}
    }
  end

  defp empty_bucket do
    %{next_seq: 1, key_to_seq: %{}, seq_to_key: :gb_trees.empty()}
  end

  defp put_in_bucket(bucket, namespace, key, value, limit) do
    seq = bucket.next_seq

    seq_to_key =
      case Map.fetch(bucket.key_to_seq, key) do
        {:ok, previous_seq} -> :gb_trees.delete(previous_seq, bucket.seq_to_key)
        :error -> bucket.seq_to_key
      end

    key_to_seq = Map.put(bucket.key_to_seq, key, seq)
    seq_to_key = :gb_trees.insert(seq, key, seq_to_key)
    :ets.insert(@table, {{namespace, key}, value})

    evict_if_needed(
      %{next_seq: seq + 1, key_to_seq: key_to_seq, seq_to_key: seq_to_key},
      namespace,
      limit
    )
  end

  defp evict_if_needed(%{key_to_seq: key_to_seq} = bucket, _namespace, limit)
       when map_size(key_to_seq) <= limit do
    bucket
  end

  defp evict_if_needed(bucket, namespace, _limit) do
    {_oldest_seq, oldest_key, seq_to_key} = :gb_trees.take_smallest(bucket.seq_to_key)
    :ets.delete(@table, {namespace, oldest_key})

    %{
      bucket
      | key_to_seq: Map.delete(bucket.key_to_seq, oldest_key),
        seq_to_key: seq_to_key
    }
  end

  defp reset_all_counters(counters) do
    :atomics.put(counters, @template_hits_idx, 0)
    :atomics.put(counters, @template_misses_idx, 0)
    :atomics.put(counters, @font_hits_idx, 0)
    :atomics.put(counters, @font_misses_idx, 0)
    :atomics.put(counters, @subset_hits_idx, 0)
    :atomics.put(counters, @subset_misses_idx, 0)
  end

  defp hit_index(:template), do: @template_hits_idx
  defp hit_index(:font), do: @font_hits_idx
  defp hit_index(:subset), do: @subset_hits_idx

  defp miss_index(:template), do: @template_misses_idx
  defp miss_index(:font), do: @font_misses_idx
  defp miss_index(:subset), do: @subset_misses_idx

  defp resolve_server(server) when is_atom(server) do
    if Process.whereis(server) == nil, do: nil, else: server
  end

  defp resolve_server(pid) when is_pid(pid) do
    if Process.alive?(pid), do: pid, else: nil
  end

  defp resolve_server(server), do: server

  defp validate_options!(options) when is_list(options) do
    if not Keyword.keyword?(options) do
      raise ArgumentError, "options must be a keyword list, got: #{inspect(options)}"
    end

    validate_option_keys!(options)

    %{
      max_templates:
        validate_positive_integer!(
          Keyword.get(options, :max_templates, @default_max_templates),
          :max_templates
        ),
      max_fonts:
        validate_positive_integer!(
          Keyword.get(options, :max_fonts, @default_max_fonts),
          :max_fonts
        ),
      max_subsets:
        validate_positive_integer!(
          Keyword.get(options, :max_subsets, @default_max_subsets),
          :max_subsets
        )
    }
  end

  defp validate_options!(options) do
    raise ArgumentError, "options must be a keyword list, got: #{inspect(options)}"
  end

  defp validate_option_keys!(options) do
    unknown = Keyword.keys(options) -- [:max_templates, :max_fonts, :max_subsets]

    if unknown != [] do
      raise ArgumentError, "unknown PaperForge.Cache options: #{inspect(unknown)}"
    end
  end

  defp validate_positive_integer!(value, _key) when is_integer(value) and value > 0, do: value

  defp validate_positive_integer!(value, key) do
    raise ArgumentError, "#{key} must be a positive integer, got: #{inspect(value)}"
  end
end
