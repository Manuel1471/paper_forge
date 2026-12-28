defmodule PaperForge.Release17HyphenationTest do
  use ExUnit.Case, async: true

  alias PaperForge.PDF.Inspection

  alias PaperForge.Declarative
  alias PaperForge.Layout.Hyphenation
  alias PaperForge.Layout.KnuthPlass
  alias PaperForge.TextWrapper

  describe "supported_languages/0" do
    test "returns all built-in supported languages" do
      assert Hyphenation.supported_languages() == [:en, :es, :fr, :de, :pt]
    end
  end

  describe "English (:en) hyphenation" do
    test "hyphenates multi-syllable English words accurately" do
      assert Hyphenation.hyphenate("hyphenation") == ["hy", "phen", "a", "tion"]
      assert Hyphenation.break_points("hyphenation") == [2, 6, 7]

      assert Hyphenation.hyphenate("typography") == ["ty", "pog", "ra", "phy"]
      assert Hyphenation.break_points("typography") == [2, 5, 7]

      assert Hyphenation.hyphenate("international") == ["in", "ter", "na", "tion", "al"]
      assert Hyphenation.break_points("international") == [2, 5, 7, 11]

      assert Hyphenation.hyphenate("algorithm") == ["al", "go", "rithm"]
      assert Hyphenation.break_points("algorithm") == [2, 4]

      assert Hyphenation.hyphenate("computer") == ["com", "put", "er"]
      assert Hyphenation.break_points("computer") == [3, 6]

      assert Hyphenation.hyphenate("document") == ["doc", "u", "ment"]
      assert Hyphenation.break_points("document") == [3, 4]

      assert Hyphenation.hyphenate("performance") == ["per", "for", "mance"]
      assert Hyphenation.break_points("performance") == [3, 6]

      assert Hyphenation.hyphenate("generation") == ["gen", "er", "a", "tion"]
      assert Hyphenation.break_points("generation") == [3, 5, 6]
    end

    test "preserves original casing" do
      assert Hyphenation.hyphenate("Typography") == ["Ty", "pog", "ra", "phy"]
      assert Hyphenation.hyphenate("DOCUMENT") == ["DOC", "U", "MENT"]
      assert Hyphenation.hyphenate("InterNational") == ["In", "ter", "Na", "tion", "al"]
    end
  end

  describe "Spanish (:es) hyphenation" do
    test "hyphenates multi-syllable Spanish words accurately" do
      assert Hyphenation.hyphenate("internacional", lang: :es) == [
               "in",
               "ter",
               "na",
               "cio",
               "nal"
             ]

      assert Hyphenation.break_points("internacional", lang: :es) == [2, 5, 7, 10]

      assert Hyphenation.hyphenate("documento", lang: :es) == ["do", "cu", "men", "to"]
      assert Hyphenation.break_points("documento", lang: :es) == [2, 4, 7]

      assert Hyphenation.hyphenate("generación", lang: :es) == ["ge", "ne", "ra", "ción"]
      assert Hyphenation.break_points("generación", lang: :es) == [2, 4, 6]

      assert Hyphenation.hyphenate("comunicación", lang: :es) == ["co", "mu", "ni", "ca", "ción"]
      assert Hyphenation.break_points("comunicación", lang: :es) == [2, 4, 6, 8]

      assert Hyphenation.hyphenate("tipografía", lang: :es) == ["ti", "po", "gra", "fía"]
      assert Hyphenation.break_points("tipografía", lang: :es) == [2, 4, 7]

      assert Hyphenation.hyphenate("estadística", lang: :es) == ["es", "ta", "dís", "ti", "ca"]
      assert Hyphenation.break_points("estadística", lang: :es) == [2, 4, 7, 9]
    end

    test "handles Spanish hiatus with right_min: 1 and preserves diacritic casing" do
      assert Hyphenation.hyphenate("tipografía", lang: :es, right_min: 1) == [
               "ti",
               "po",
               "gra",
               "fí",
               "a"
             ]

      assert Hyphenation.hyphenate("Tipografía", lang: :es) == ["Ti", "po", "gra", "fía"]
      assert Hyphenation.hyphenate("GENERACIÓN", lang: :es) == ["GE", "NE", "RA", "CIÓN"]
    end
  end

  describe "French (:fr) hyphenation" do
    test "hyphenates multi-syllable French words accurately with default left_min: 2, right_min: 3" do
      assert Hyphenation.hyphenate("information", lang: :fr) == ["in", "for", "ma", "tion"]
      assert Hyphenation.break_points("information", lang: :fr) == [2, 5, 7]

      assert Hyphenation.hyphenate("développement", lang: :fr) == [
               "dé",
               "ve",
               "lop",
               "pe",
               "ment"
             ]

      assert Hyphenation.hyphenate("international", lang: :fr) == [
               "in",
               "ter",
               "na",
               "tio",
               "nal"
             ]

      assert Hyphenation.hyphenate("typographie", lang: :fr) == ["ty", "po", "gra", "phie"]
      assert Hyphenation.hyphenate("bibliothèque", lang: :fr) == ["bi", "blio", "thè", "que"]
      assert Hyphenation.hyphenate("document", lang: :fr) == ["do", "cu", "ment"]
      assert Hyphenation.hyphenate("château", lang: :fr) == ["châ", "teau"]
      assert Hyphenation.hyphenate("montagne", lang: :fr) == ["mon", "ta", "gne"]
      assert Hyphenation.hyphenate("français", lang: :fr) == ["fran", "çais"]
    end

    test "preserves French accents, casing, and surrounding punctuation" do
      assert Hyphenation.hyphenate("Développement", lang: :fr) == [
               "Dé",
               "ve",
               "lop",
               "pe",
               "ment"
             ]

      assert Hyphenation.hyphenate("BIBLIOTHÈQUE", lang: :fr) == ["BI", "BLIO", "THÈ", "QUE"]
      assert Hyphenation.hyphenate("(typographie),", lang: :fr) == ["(ty", "po", "gra", "phie),"]
      assert Hyphenation.hyphenate("page", lang: :fr) == ["page"]
      assert Hyphenation.hyphenate("page", lang: :fr, right_min: 2) == ["pa", "ge"]
    end
  end

  describe "German (:de) hyphenation (1996 reform)" do
    test "hyphenates multi-syllable German words accurately" do
      assert Hyphenation.hyphenate("Wörterbuch", lang: :de) == ["Wör", "ter", "buch"]
      assert Hyphenation.break_points("Wörterbuch", lang: :de) == [3, 6]

      assert Hyphenation.hyphenate("Zucker", lang: :de) == ["Zu", "cker"]
      assert Hyphenation.hyphenate("Fenster", lang: :de) == ["Fens", "ter"]
      assert Hyphenation.hyphenate("Entwicklung", lang: :de) == ["Ent", "wick", "lung"]

      assert Hyphenation.hyphenate("Geschwindigkeit", lang: :de) == [
               "Ge",
               "schwin",
               "dig",
               "keit"
             ]

      assert Hyphenation.hyphenate("Dokument", lang: :de) == ["Do", "ku", "ment"]
      assert Hyphenation.hyphenate("Straße", lang: :de) == ["Stra", "ße"]
      assert Hyphenation.hyphenate("Möglichkeit", lang: :de) == ["Mög", "lich", "keit"]
      assert Hyphenation.hyphenate("Verständnis", lang: :de) == ["Ver", "ständ", "nis"]
    end

    test "preserves German umlauts, casing, and surrounding punctuation" do
      assert Hyphenation.hyphenate("WÖRTERBUCH", lang: :de) == ["WÖR", "TER", "BUCH"]

      assert Hyphenation.hyphenate("\"Geschwindigkeit!\"", lang: :de) == [
               "\"Ge",
               "schwin",
               "dig",
               "keit!\""
             ]

      assert Hyphenation.hyphenate("(Fenster).", lang: :de) == ["(Fens", "ter)."]
    end
  end

  describe "Portuguese (:pt) hyphenation" do
    test "hyphenates multi-syllable Portuguese words accurately with default left_min: 2, right_min: 3" do
      assert Hyphenation.hyphenate("informação", lang: :pt) == ["in", "for", "ma", "ção"]
      assert Hyphenation.break_points("informação", lang: :pt) == [2, 5, 7]

      assert Hyphenation.hyphenate("desenvolvimento", lang: :pt) == [
               "de",
               "sen",
               "vol",
               "vi",
               "mento"
             ]

      assert Hyphenation.hyphenate("carro", lang: :pt) == ["carro"]
      assert Hyphenation.hyphenate("pássaro", lang: :pt) == ["pás", "saro"]
      assert Hyphenation.hyphenate("trabalho", lang: :pt) == ["tra", "ba", "lho"]
      assert Hyphenation.hyphenate("documento", lang: :pt) == ["do", "cu", "mento"]
      assert Hyphenation.hyphenate("carroça", lang: :pt) == ["car", "roça"]
      assert Hyphenation.hyphenate("nascer", lang: :pt) == ["nas", "cer"]
      assert Hyphenation.hyphenate("exceção", lang: :pt) == ["ex", "ce", "ção"]
      assert Hyphenation.hyphenate("cresçam", lang: :pt) == ["cres", "çam"]
    end

    test "allows right_min override and preserves Portuguese diacritics, casing, and punctuation" do
      assert Hyphenation.hyphenate("carro", lang: :pt, right_min: 2) == ["car", "ro"]
      assert Hyphenation.hyphenate("pássaro", lang: :pt, right_min: 2) == ["pás", "sa", "ro"]

      assert Hyphenation.hyphenate("desenvolvimento", lang: :pt, right_min: 2) == [
               "de",
               "sen",
               "vol",
               "vi",
               "men",
               "to"
             ]

      assert Hyphenation.hyphenate("documento", lang: :pt, right_min: 2) == [
               "do",
               "cu",
               "men",
               "to"
             ]

      assert Hyphenation.hyphenate("Informação", lang: :pt) == ["In", "for", "ma", "ção"]
      assert Hyphenation.hyphenate("TRABALHO", lang: :pt) == ["TRA", "BA", "LHO"]
      assert Hyphenation.hyphenate("(pássaro).", lang: :pt) == ["(pás", "saro)."]
    end
  end

  describe "Knuth-Plass narrow-column wrapping and declarative integration for :fr, :de, :pt" do
    test "inserts clean discretionary hyphen breaks for :fr, :de, and :pt in narrow columns" do
      cases = [
        {:fr,
         "Le développement international de la typographie et des bibliothèques améliore chaque document."},
        {:de,
         "Die Entwicklung der Geschwindigkeit im Wörterbuch erfordert klare Dokumentstrukturen am Fenster."},
        {:pt,
         "O desenvolvimento internacional da informação no trabalho melhora cada documento brasileiro."}
      ]

      for {lang, text} <- cases do
        opts = [
          width: 95,
          font: :helvetica,
          size: 11,
          line_breaking: :knuth_plass,
          hyphenate: lang
        ]

        kp_lines = KnuthPlass.wrap(text, opts)
        wrapper_lines = TextWrapper.wrap(text, opts)

        assert kp_lines == wrapper_lines
        assert Enum.any?(kp_lines, &String.ends_with?(&1, "-"))
        assert rejoin_hyphenated(kp_lines) == text
      end
    end

    test "compiles and renders a .paperforge declarative template with hyphenate: \"de\"" do
      source = %{
        "version" => "1",
        "document" => %{"compress" => false},
        "blocks" => [
          %{
            "type" => "paragraph",
            "text" =>
              "Die Entwicklung der Geschwindigkeit im Wörterbuch verbessert die typographische Qualität im Dokument.",
            "options" => %{
              "line_breaking" => "knuth_plass",
              "hyphenate" => "de",
              "align" => "justify",
              "size" => 11
            }
          }
        ]
      }

      assert {:ok, compiled} = Declarative.compile(source)
      [paragraph_block] = compiled.flow.blocks
      assert paragraph_block.options[:line_breaking] == :knuth_plass
      assert paragraph_block.options[:hyphenate] == :de

      assert {:ok, document, _report} = Declarative.render(source)
      pdf = PaperForge.to_binary(document)
      assert String.starts_with?(pdf, "%PDF-")
      assert String.ends_with?(pdf, "%%EOF\n")

      [%{text: text}] = Inspection.extract_text(document)
      assert text =~ "Entwicklung"
    end
  end

  describe "left_min, right_min, short words, and punctuation" do
    test "enforces left_min and right_min boundaries" do
      assert Hyphenation.break_points("international", left_min: 4, right_min: 4) == [5, 7]

      assert Hyphenation.hyphenate("international", left_min: 4, right_min: 4) == [
               "inter",
               "na",
               "tional"
             ]

      assert Hyphenation.break_points("hyphenation", left_min: 6, right_min: 6) == []
      assert Hyphenation.hyphenate("hyphenation", left_min: 6, right_min: 6) == ["hyphenation"]
    end

    test "returns single segment for short words and empty strings" do
      for short <- ["", "a", "to", "cat", "the"] do
        assert Hyphenation.break_points(short) == []
        assert Hyphenation.hyphenate(short) == [short]
      end
    end

    test "preserves surrounding punctuation safely" do
      assert Hyphenation.hyphenate("(international),") == ["(in", "ter", "na", "tion", "al),"]
      assert Hyphenation.break_points("(international),") == [3, 6, 8, 12]

      assert Hyphenation.hyphenate("\"tipografía!\"", lang: :es) == [
               "\"ti",
               "po",
               "gra",
               "fía!\""
             ]

      assert Hyphenation.hyphenate("(cat).") == ["(cat)."]
      assert Hyphenation.break_points("(cat).") == []

      assert Hyphenation.hyphenate("---") == ["---"]
      assert Hyphenation.break_points("---") == []
    end
  end

  describe "compile_patterns/1 and custom patterns" do
    test "compiles Liang patterns into offset/priority lookup map" do
      compiled = Hyphenation.compile_patterns([".hy3ph", "4tion.", "1ba", "2b1l"])

      assert compiled[".hyph"] == [{3, 3}]
      assert compiled["tion."] == [{0, 4}]
      assert compiled["ba"] == [{0, 1}]
      assert compiled["bl"] == [{0, 2}, {1, 1}]
    end

    test "merges duplicate keys keeping maximum priority per offset" do
      compiled = Hyphenation.compile_patterns(["1ab", "2a1b", "a3b"])
      assert compiled["ab"] == [{0, 2}, {1, 3}]
    end

    test "applies Liang max-priority even/odd inhibition with custom patterns" do
      # 1b allows break before b, 2ba inhibits it, 3bar re-enables it
      compiled = Hyphenation.compile_patterns(["1b", "2ba", "3bar"])

      assert Hyphenation.hyphenate("foobar", patterns: compiled) == ["foo", "bar"]
      assert Hyphenation.hyphenate("foobaz", patterns: compiled) == ["foobaz"]
      assert Hyphenation.hyphenate("fooboo", patterns: compiled) == ["foo", "boo"]

      # Passing raw pattern list directly works identically
      assert Hyphenation.hyphenate("foobar", patterns: ["1b", "2ba", "3bar"]) == ["foo", "bar"]
    end
  end

  describe "validation and determinism" do
    test "raises ArgumentError for unsupported languages and invalid options" do
      assert_raise ArgumentError, ~r/unsupported language/, fn ->
        Hyphenation.hyphenate("document", lang: :ja)
      end

      assert_raise ArgumentError, ~r/unsupported language/, fn ->
        Hyphenation.break_points("document", lang: "en")
      end

      assert_raise ArgumentError, ~r/unknown option/, fn ->
        Hyphenation.hyphenate("document", bogus: true)
      end

      assert_raise ArgumentError, ~r/left_min/, fn ->
        Hyphenation.hyphenate("document", left_min: 0)
      end

      assert_raise ArgumentError, ~r/right_min/, fn ->
        Hyphenation.hyphenate("document", right_min: -1)
      end

      assert_raise ArgumentError, ~r/:patterns/, fn ->
        Hyphenation.hyphenate("document", patterns: 123)
      end

      assert_raise ArgumentError, ~r/expected pattern/, fn ->
        Hyphenation.compile_patterns([123])
      end
    end

    test "is 100% deterministic across repeated invocations" do
      words = [
        {"international", [lang: :en]},
        {"typography", [lang: :en]},
        {"tipografía", [lang: :es]},
        {"comunicación", [lang: :es]},
        {"développement", [lang: :fr]},
        {"bibliothèque", [lang: :fr]},
        {"Geschwindigkeit", [lang: :de]},
        {"Wörterbuch", [lang: :de]},
        {"desenvolvimento", [lang: :pt]},
        {"informação", [lang: :pt]},
        {"(document).", [lang: :en]}
      ]

      first_run = Enum.map(words, fn {w, opts} -> Hyphenation.hyphenate(w, opts) end)
      second_run = Enum.map(words, fn {w, opts} -> Hyphenation.hyphenate(w, opts) end)

      assert first_run == second_run

      for {{word, _opts}, segments} <- Enum.zip(words, first_run) do
        assert Enum.join(segments) == word
      end
    end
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
