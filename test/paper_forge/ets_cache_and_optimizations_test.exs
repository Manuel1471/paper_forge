defmodule PaperForge.EtsCacheAndOptimizationsTest do
  use ExUnit.Case, async: false

  alias PaperForge.Cache
  alias PaperForge.Declarative
  alias PaperForge.Declarative.Compiled
  alias PaperForge.FontError
  alias PaperForge.Fonts.WinAnsi
  alias PaperForge.Runtime.CircuitBreaker
  alias PaperForge.Serializer
  alias PaperForge.TextWrapper

  setup do
    stop_cache()
    CircuitBreaker.reset()

    on_exit(fn ->
      stop_cache()
      CircuitBreaker.reset()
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

  test "PaperForge.Cache lifecycle & read_concurrency" do
    refute Cache.active?()

    start_supervised!({Cache, max_templates: 2, max_fonts: 2})
    assert Cache.active?()

    assert :ets.info(:paper_forge_shared_cache, :read_concurrency) == true

    assert_raise ArgumentError, fn ->
      Cache.start_link(max_templates: 0, max_fonts: 2)
    end

    assert_raise ArgumentError, fn ->
      Cache.start_link(max_templates: 2, max_fonts: -1)
    end
  end

  test "PaperForge.Cache shares compiled templates across Task.async workers" do
    start_supervised!({Cache, max_templates: 10, max_fonts: 10})

    template = %{
      version: "1",
      blocks: [%{type: "paragraph", text: "Hello cached template"}]
    }

    data = %{}

    task1 =
      Task.async(fn ->
        Declarative.render(template, data, cache: true)
      end)

    {:ok, _doc1, _report1} = Task.await(task1)

    task2 =
      Task.async(fn ->
        Declarative.render(template, data, cache: true)
      end)

    {:ok, _doc2, _report2} = Task.await(task2)

    stats = Cache.stats()
    assert stats.template == %{hits: 1, misses: 1, size: 1}
  end

  test "PaperForge.Cache shares parsed TrueType fonts across Task.async workers" do
    start_supervised!({Cache, max_templates: 10, max_fonts: 10})

    doc = PaperForge.new()

    task1 =
      Task.async(fn ->
        PaperForge.register_font(doc, :mono, path: "test/fixtures/fonts/SFNSMono.ttf")
      end)

    _updated_doc1 = Task.await(task1)

    task2 =
      Task.async(fn ->
        PaperForge.register_font(doc, :mono, path: "test/fixtures/fonts/SFNSMono.ttf")
      end)

    _updated_doc2 = Task.await(task2)

    stats = Cache.stats()
    assert stats.font == %{hits: 1, misses: 1, size: 1}
  end

  test "Cache namespace capacity eviction" do
    start_supervised!({Cache, max_templates: 2, max_fonts: 2})

    _ = Cache.fetch(:template, "t1", fn -> {:ok, :one} end)
    _ = Cache.fetch(:template, "t2", fn -> {:ok, :two} end)
    _ = Cache.fetch(:template, "t3", fn -> {:ok, :three} end)

    stats = Cache.stats()
    assert stats.template.size <= 2

    assert Cache.fetch(:template, "t2", fn -> :miss end) == {:ok, :two}
    assert Cache.fetch(:template, "t1", fn -> :recomputed end) == :recomputed
  end

  test "CircuitBreaker read_concurrency and supervision" do
    {:ok, _res} = CircuitBreaker.protect(:ok_key, fn -> {:ok, 1} end)
    assert :ets.info(:paper_forge_circuit_breaker, :read_concurrency) == true
    assert :ets.lookup(:paper_forge_circuit_breaker, :ok_key) == []
  end

  test "UTF-8 binary iteration & hot-path correctness" do
    assert WinAnsi.encode!("Hello ASCII", :helvetica) == "Hello ASCII"

    assert WinAnsi.encode!("€ — “Hola”", :helvetica) ==
             <<128, 32, 151, 32, 147, "Hola", 148>>

    assert_raise FontError, fn ->
      WinAnsi.encode!("漢字", :helvetica)
    end

    escaped = Serializer.encode("a\\b(c)d\re\nf\tg\bh\fi")
    assert is_list(escaped)
    assert IO.iodata_to_binary(escaped) == "(a\\\\b\\(c\\)d\\re\\nf\\tg\\bh\\fi)"

    assert Serializer.encode("Hello PaperForge") == ["(", "Hello PaperForge", ")"]
    assert Serializer.encode({:name, "Helvetica"}) == ["/", "Helvetica"]
    assert Serializer.encode({:name, "A B#1"}) == ["/", "A#20B#231"]

    wrapped =
      TextWrapper.wrap("Hello world from PaperForge text wrapping engine", width: 100)

    assert is_list(wrapped)

    unicode_wrapped =
      TextWrapper.wrap("Café résumé naïve test\r\nNewline check", width: 120)

    assert is_list(unicode_wrapped)
  end

  test "Practical guide assertions" do
    phoenix_md = File.read!("PHOENIX.md")
    interop_md = File.read!("INTEROPERABILITY.md")

    assert phoenix_md =~ "send_download"
    assert phoenix_md =~ "PaperForge.Cache"

    assert interop_md =~ "add_watermark"
    assert interop_md =~ "rotate_pages"
    assert interop_md =~ "password:"
  end

  test "PaperForge.Cache coalesces concurrent cold misses via singleflight" do
    start_supervised!({Cache, max_templates: 10, max_fonts: 10})

    counter = :atomics.new(1, [])

    tasks =
      for _ <- 1..8 do
        Task.async(fn ->
          Cache.fetch(:font, :cold_font_key, fn ->
            :atomics.add(counter, 1, 1)
            Process.sleep(40)
            {:parsed, :sfmono}
          end)
        end)
      end

    results = Task.await_many(tasks, 5_000)

    assert Enum.all?(results, &(&1 == {:parsed, :sfmono}))
    assert :atomics.get(counter, 1) == 1
  end

  test "PaperForge.Cache recovers when singleflight leader raises" do
    start_supervised!({Cache, max_templates: 10, max_fonts: 10})

    parent = self()

    leader =
      Task.async(fn ->
        try do
          Cache.fetch(:font, :flaky_font_key, fn ->
            send(parent, :leader_started)
            Process.sleep(20)
            raise "boom"
          end)

          :unexpected_ok
        rescue
          error in RuntimeError -> {:raised, Exception.message(error)}
        end
      end)

    assert_receive :leader_started, 1_000

    waiter =
      Task.async(fn ->
        Cache.fetch(:font, :flaky_font_key, fn -> {:ok, :healthy} end)
      end)

    assert Task.await(leader, 2_000) == {:raised, "boom"}
    assert Task.await(waiter, 2_000) == {:ok, :healthy}
  end

  test "PaperForge.Cache rejects custom :name option" do
    assert_raise ArgumentError, fn ->
      Cache.start_link(name: :custom_cache)
    end
  end

  test "CircuitBreaker exposes public moduledoc" do
    {:docs_v1, _, _, _, %{"en" => moduledoc}, _, _} = Code.fetch_docs(CircuitBreaker)
    assert is_binary(moduledoc)
    assert moduledoc =~ ~r/circuit/i
  end

  test "JSON Schema defines 1.5.1 tableOptions and tableCell properties" do
    schema =
      "priv/paperforge.schema.json"
      |> File.read!()
      |> Jason.decode!()

    table_option_props = get_in(schema, ["$defs", "tableOptions", "properties"])
    table_cell_props = get_in(schema, ["$defs", "tableCell", "properties"])

    assert is_map(table_option_props)
    assert is_map(table_cell_props)

    for key <- ~w(header_font header_size header_line_height padding_x padding_y border_color) do
      assert Map.has_key?(table_option_props, key)
    end

    assert Map.has_key?(table_cell_props, "border_color")
  end

  test "Declarative.compile_cached/3 coalesces concurrent cold compilations via PaperForge.Cache singleflight" do
    start_supervised!({Cache, max_templates: 10, max_fonts: 10})

    template = %{
      "version" => "1",
      "blocks" => [%{"type" => "paragraph", "text" => "Coalesced template"}]
    }

    tasks =
      for _ <- 1..8 do
        Task.async(fn ->
          Declarative.compile_cached(template, %{})
        end)
      end

    results = Task.await_many(tasks, 5_000)

    assert Enum.all?(results, &match?({:ok, %Compiled{}}, &1))

    assert [template_hash] =
             results
             |> Enum.map(fn {:ok, %Compiled{template_hash: hash}} -> hash end)
             |> Enum.uniq()

    assert is_binary(template_hash)

    stats = Cache.stats()
    assert stats.template.misses == 1
    assert stats.template.size == 1
  end

  test "Declarative.compile_cached/3 does not cache invalid template errors under PaperForge.Cache" do
    start_supervised!({Cache, max_templates: 10, max_fonts: 10})

    assert {:error, _errors} =
             Declarative.compile_cached(%{"version" => "1", "unknown_root_field" => true}, %{})

    assert Cache.stats().template.size == 0
  end
end
