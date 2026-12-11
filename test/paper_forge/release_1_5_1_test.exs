defmodule PaperForge.Release151Test do
  use ExUnit.Case, async: false

  alias PaperForge.Runtime.CircuitBreaker
  alias PaperForge.Runtime.Guard

  setup do
    CircuitBreaker.reset()
    :ok
  end

  test "Guard.run with timeout: :infinity executes in the same process" do
    caller = self()

    result =
      Guard.run(
        :import,
        fn ->
          assert self() == caller
          {:ok, :in_process}
        end,
        timeout: :infinity
      )

    assert result == {:ok, {:ok, :in_process}}
  end

  test "Guard.run with timeout: :infinity catches exceptions and throws as PF8105" do
    assert {:error, %PaperForge.Error{code: "PF8105", category: :runtime, operation: :import}} =
             Guard.run(:import, fn -> raise ArgumentError, "boom" end, timeout: :infinity)

    assert {:error, %PaperForge.Error{code: "PF8105", category: :runtime, operation: :import}} =
             Guard.run(:import, fn -> throw(:halt) end, timeout: :infinity)
  end

  test "Guard.run with timeout: -1 raises ArgumentError" do
    assert_raise ArgumentError, fn ->
      Guard.run(:import, fn -> :ok end, timeout: -1)
    end
  end

  test "Guard.run on timeout returns PF8101 and leaves caller mailbox empty" do
    result =
      Guard.run(
        :import,
        fn ->
          Process.sleep(150)
          :ok
        end,
        timeout: 10
      )

    assert {:error, %PaperForge.Error{code: "PF8101", category: :timeout, operation: :import}} =
             result

    Process.sleep(50)
    assert {:messages, []} == Process.info(self(), :messages)
  end

  test "CircuitBreaker.protect validates options in caller without killing server" do
    pid_before = Process.whereis(CircuitBreaker)
    assert pid_before != nil
    assert Process.alive?(pid_before)

    for invalid_opts <- [
          [max_entries: 0],
          [failure_threshold: 0],
          [reset_after_ms: 0],
          [trip_on: :invalid]
        ] do
      assert_raise ArgumentError, fn ->
        CircuitBreaker.protect(:test_op, fn -> {:ok, :ok} end, invalid_opts)
      end
    end

    pid_after = Process.whereis(CircuitBreaker)
    assert pid_after == pid_before
    assert Process.alive?(pid_after)
  end

  test "CircuitBreaker.protect records exceptions, re-raises first two, and opens circuit on third" do
    opts = [failure_threshold: 2, reset_after_ms: 5_000]

    assert_raise RuntimeError, "kaboom", fn ->
      CircuitBreaker.protect(:flaky_op, fn -> raise "kaboom" end, opts)
    end

    assert_raise RuntimeError, "kaboom", fn ->
      CircuitBreaker.protect(:flaky_op, fn -> raise "kaboom" end, opts)
    end

    assert {:error, %PaperForge.Error{code: "PF8102"}} =
             CircuitBreaker.protect(:flaky_op, fn -> {:ok, :ok} end, opts)
  end

  test "Version and docs consistency check" do
    changelog = File.read!("CHANGELOG.md")
    declarative = File.read!("DECLARATIVE.md")
    readme = File.read!("README.md")
    benchmarks = File.read!("BENCHMARKS.md")

    assert Version.compare(PaperForge.MixProject.project()[:version], "1.5.1") in [:eq, :gt]
    assert changelog =~ "## [1.5.1]"
    assert declarative =~ "header_font"
    assert declarative =~ "header_size"
    assert declarative =~ "header_line_height"
    assert declarative =~ "padding_x"
    assert declarative =~ "padding_y"
    refute readme =~ "blob/release/v1.5.0/"

    assert benchmarks =~ "1.5.1"
    assert benchmarks =~ "703.99 ms"
    assert benchmarks =~ "PaperForge.Cache"

    assert readme =~ ~r/\{:paper_forge, "~> 1\.(?:5|6)"\}/
    assert readme =~ ~r/v1\.(?:5\.1|6\.0)/
    assert readme =~ "PaperForge.Cache"
    refute readme =~ ~s(tag: "v1.4.0")
  end
end
