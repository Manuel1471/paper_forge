defmodule PaperForge.Release17KnuthPlassTest do
  use ExUnit.Case, async: true

  alias PaperForge.Layout.KnuthPlass
  alias PaperForge.TextMetrics
  alias PaperForge.TextWrapper

  @sample_paragraph "In olden times when wishing still helped one, there lived a king whose daughters were all beautiful, but the youngest was so beautiful that the sun itself, which has seen so much, was astonished whenever it shone in her face."

  describe "Knuth-Plass optimal line breaking" do
    test "produces balanced lines with lower raggedness variance than greedy wrapping" do
      opts = [width: 210, font: :helvetica, size: 11]

      greedy_lines = TextWrapper.wrap(@sample_paragraph, opts)
      kp_lines = KnuthPlass.wrap(@sample_paragraph, opts)

      via_wrapper =
        TextWrapper.wrap(@sample_paragraph, Keyword.put(opts, :line_breaking, :knuth_plass))

      assert kp_lines == via_wrapper
      assert length(kp_lines) >= 4

      # Rejoining words must preserve exact paragraph content
      assert Enum.join(kp_lines, " ") == @sample_paragraph

      # Compare raggedness (sum of squared slack on non-final lines)
      greedy_raggedness = raggedness_score(greedy_lines, opts)
      kp_raggedness = raggedness_score(kp_lines, opts)

      assert kp_raggedness < greedy_raggedness
    end

    test "inserts clean discretionary hyphen breaks for English (:en and true) in narrow columns" do
      text =
        "Internationalization and telecommunication infrastructure require extraordinary architectural documentation."

      opts = [width: 95, font: :helvetica, size: 11, line_breaking: :knuth_plass, hyphenate: :en]
      lines_en = TextWrapper.wrap(text, opts)
      lines_true = TextWrapper.wrap(text, Keyword.put(opts, :hyphenate, true))

      assert lines_en == lines_true
      assert Enum.any?(lines_en, &String.ends_with?(&1, "-"))
      assert rejoin_hyphenated(lines_en) == text
    end

    test "inserts clean discretionary hyphen breaks for Spanish (:es) in narrow columns" do
      text =
        "La internacionalizacion y telecomunicaciones requieren documentacion extraordinaria."

      opts = [width: 95, font: :helvetica, size: 11, line_breaking: :knuth_plass, hyphenate: :es]
      lines_es = TextWrapper.wrap(text, opts)

      assert Enum.any?(lines_es, &String.ends_with?(&1, "-"))
      assert rejoin_hyphenated(lines_es) == text
    end
  end

  describe "edge cases and validation" do
    test "handles empty string and single short line" do
      assert KnuthPlass.wrap("", width: 200, font: :helvetica, size: 12) == [""]

      assert TextWrapper.wrap("",
               width: 200,
               font: :helvetica,
               size: 12,
               line_breaking: :knuth_plass
             ) ==
               [""]

      assert KnuthPlass.wrap("Short line", width: 200, font: :helvetica, size: 12) == [
               "Short line"
             ]
    end

    test "preserves explicit multi-paragraph newline breaks including blank lines" do
      text = "First paragraph with enough words to wrap nicely.\n\nSecond paragraph here."

      lines =
        TextWrapper.wrap(
          text,
          width: 150,
          font: :helvetica,
          size: 11,
          line_breaking: :knuth_plass
        )

      assert "" in lines
      assert List.first(lines) =~ "First"
      assert List.last(lines) =~ "here."
    end

    test "emergency fallback handles unbreakable super-long word without crashing or dropping words" do
      long_word = String.duplicate("Supercalifragilistic", 3)
      text = "Before #{long_word} after"

      lines =
        TextWrapper.wrap(
          text,
          width: 80,
          font: :helvetica,
          size: 12,
          line_breaking: :knuth_plass,
          hyphenate: false
        )

      assert Enum.join(lines, " ") == text
      assert Enum.any?(lines, &(&1 == long_word))
    end

    test "raises ArgumentError on invalid line_breaking mode or invalid options" do
      assert_raise ArgumentError, ~r/unsupported line_breaking mode/, fn ->
        TextWrapper.wrap("Hello world", width: 200, line_breaking: :unknown)
      end

      assert_raise ArgumentError, ~r/unsupported hyphenate option/, fn ->
        KnuthPlass.wrap("Hello world", width: 200, hyphenate: :ja)
      end

      assert_raise ArgumentError, ~r/width must be greater than zero/, fn ->
        KnuthPlass.wrap("Hello world", width: 0)
      end

      assert_raise ArgumentError, ~r/tolerance must be greater than zero/, fn ->
        KnuthPlass.wrap("Hello world", width: 200, tolerance: 0)
      end
    end

    test "is 100% deterministic across repeated invocations" do
      opts = [
        width: 180,
        font: :helvetica,
        size: 11,
        line_breaking: :knuth_plass,
        hyphenate: :en
      ]

      baseline = TextWrapper.wrap(@sample_paragraph, opts)

      for _ <- 1..10 do
        assert TextWrapper.wrap(@sample_paragraph, opts) == baseline
      end
    end
  end

  defp raggedness_score(lines, opts) do
    target_w = Keyword.fetch!(opts, :width)
    non_final = Enum.drop(lines, -1)

    Enum.reduce(non_final, 0.0, fn line, acc ->
      slack = max(0.0, target_w - TextMetrics.line_width(line, opts))
      acc + slack * slack
    end)
  end

  defp rejoin_hyphenated(lines) do
    Enum.reduce(lines, "", fn
      line, "" ->
        line

      line, acc ->
        if String.ends_with?(acc, "-") do
          String.slice(acc, 0, String.length(acc) - 1) <> line
        else
          acc <> " " <> line
        end
    end)
  end
end
