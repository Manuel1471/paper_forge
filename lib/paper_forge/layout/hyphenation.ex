defmodule PaperForge.Layout.Hyphenation do
  @moduledoc """
  Pure-Elixir implementation of Frank Liang's TeX automatic hyphenation algorithm.

  Compiles TeX/Liang hyphenation patterns (such as `".hy3ph"`, `"4tion."`, `"1ba"`,
  `"2b1l"`) into a fast lookup map and finds linguistically valid hyphenation break
  points for words while preserving original casing and surrounding punctuation.

  Built-in pattern sets are provided for English (`:en`), Spanish (`:es`), French (`:fr`),
  German (`:de`), and Portuguese (`:pt`), and custom pattern sets can be compiled with
  `compile_patterns/1`.
  """

  @supported_languages [:en, :es, :fr, :de, :pt]
  @allowed_options [:lang, :patterns, :left_min, :right_min]

  @type language :: :en | :es | :fr | :de | :pt
  @type pattern_entry :: {non_neg_integer(), non_neg_integer()}
  @type compiled_patterns :: %{optional(binary()) => [pattern_entry()]}
  @type option ::
          {:lang, language()}
          | {:patterns, compiled_patterns() | [binary()]}
          | {:left_min, pos_integer()}
          | {:right_min, pos_integer()}

  # Compact English (en-US) TeX/Liang hyphenation patterns.
  # Covers common prefixes, suffixes, double consonants, inseparable blends,
  # and syllable boundaries.
  @en_raw_patterns [
    # Word boundary & prefix patterns
    ".al3go",
    ".an1ti",
    ".ar3chi",
    ".au1to",
    ".com1",
    ".con1",
    ".de1",
    ".dis1",
    ".doc1u",
    ".em1",
    ".en1",
    ".en3cr",
    ".ex1",
    ".gen1",
    ".hy3ph",
    ".im1",
    ".in1",
    ".in1ter1",
    ".mis1",
    ".non1",
    ".o1ver1",
    ".pag1",
    ".par1a",
    ".per1",
    ".pre1",
    ".pro1",
    ".re1",
    ".re2n",
    ".sub1",
    ".su1per1",
    ".trans1",
    ".ty3po",
    ".un1",
    ".un2der1",
    # Double consonant breaks (with word-final inhibitions)
    "b1b",
    "c1c",
    "d1d",
    "f1f",
    "g1g",
    "l1l",
    "m1m",
    "n1n",
    "p1p",
    "r1r",
    "s1s",
    "t1t",
    "z1z",
    "2dd.",
    "2ff.",
    "2gg.",
    "2ll.",
    "2nn.",
    "2pp.",
    "2rr.",
    "2ss.",
    "2tt.",
    "2zz.",
    # Inseparable consonant digraphs and onset clusters
    "2ch",
    "c2h",
    "2sh",
    "s2h",
    "2th",
    "t2h",
    "2ph",
    "p2h",
    "2wh",
    "w2h",
    "2gh",
    "g2h",
    "2ck",
    "c2k",
    "2qu",
    "q2u",
    "2ng",
    "n2g",
    "2bl",
    "2br",
    "2cl",
    "2cr",
    "2dr",
    "2fl",
    "2fr",
    "2gl",
    "2gr",
    "2pl",
    "2pr",
    "2tr",
    "2st",
    "2sp",
    "2sc",
    "2sk",
    "2sm",
    "2sn",
    "2sw",
    "2tw",
    "2wr",
    "2kn",
    "2gn",
    "2ps",
    "2rh",
    # Common suffixes
    "3tion.",
    "3tions.",
    "3tion1al.",
    "3sion.",
    "3sions.",
    "3m2ent.",
    "3m2ents.",
    "1ness.",
    "1less.",
    "1ful.",
    "1a3ble.",
    "1i3ble.",
    "1ing.",
    "1ings.",
    "t2ing.",
    "1i1ty.",
    "1i1ties.",
    "1ous.",
    "1ive.",
    "1i1cal.",
    "1al1ly.",
    "1an2ce.",
    "1en2ce.",
    "1ant.",
    "1ent.",
    "1a1ry.",
    "1o1ry.",
    "1e1ry.",
    "3t2ure.",
    "3s2ure.",
    "3graph.",
    "3graphs.",
    "3phy.",
    "1lo1gy.",
    "3rithm.",
    "3rithms.",
    "3ble.",
    "3ple.",
    "3cle.",
    "3dle.",
    "3fle.",
    "3gle.",
    "3kle.",
    "3tle.",
    "3zle.",
    "1age.",
    "1ure.",
    "1ize.",
    "1ism.",
    "1ist.",
    "1tic.",
    "1tics.",
    # Specific English syllable & morpheme patterns
    "phen1a",
    "a3tion",
    "pog1ra",
    "1ra3phy",
    "go3ri",
    "o3rith",
    "pu2ter.",
    "put3er.",
    "u3ment",
    "for1mance",
    "form2ance",
    "for3ma",
    "er1a3tion",
    "i1na3tion",
    "ca3tion",
    "da3tion",
    "la3tion",
    "ma3tion",
    "na3tion",
    "ra3tion",
    "ta3tion",
    "va3tion",
    "fi3ca",
    "ti1f2i",
    "jus1ti",
    "chi1tec",
    "tec3ture",
    "de1ter",
    "ter1min",
    "min1is",
    "is1tic",
    "cryp3tion",
    "sig1na",
    "na3ture",
    "cer1ti",
    "i1cate",
    "tem3plate",
    "lay1out",
    "ex1am",
    "am3ple",
    "sim3ple",
    "num1ber",
    "sys1tem",
    "struc3ture",
    "lan3guage",
    "dic1tio",
    "ren1der",
    "der1ing",
    "mat1ting",
    "ap3pli",
    "pli1ca",
    "pag1i",
    "i1na",
    "val1i",
    "i1da",
    # General medial consonant pair splits
    "c1t",
    "d1m",
    "f1t",
    "g1m",
    "g1n",
    "l1b",
    "l1c",
    "l1d",
    "l1f",
    "l1g",
    "l1k",
    "l1m",
    "l1n",
    "l1p",
    "l1s",
    "l1t",
    "l1v",
    "m1b",
    "m1f",
    "m1n",
    "m1p",
    "n1c",
    "n1d",
    "n1f",
    "n1k",
    "n1l",
    "n1m",
    "n1p",
    "n1s",
    "n1t",
    "n1v",
    "p1t",
    "r1b",
    "r1c",
    "r1d",
    "r1f",
    "r1g",
    "r1k",
    "r1l",
    "r1m",
    "r1n",
    "r1p",
    "r1s",
    "r1t",
    "r1v",
    "t1m",
    "v1m",
    "x1c",
    "x1p",
    "x1t",
    # Prevent bad splits inside vowel digraphs and silent endings
    "a2e",
    "a2i",
    "a2o",
    "a2u",
    "e2a",
    "e2e",
    "e2i",
    "e2o",
    "e2u",
    "i2e",
    "i2o",
    "o2a",
    "o2e",
    "o2i",
    "o2o",
    "o2u",
    "u2a",
    "u2e",
    "u2i",
    "u2o",
    "2e.",
    "2ed.",
    "2es.",
    "2s.",
    "2d.",
    "2t.",
    "2n.",
    "2r.",
    "2l.",
    "2y."
  ]

  # Spanish (es) TeX/Liang hyphenation patterns based on official RAE / hyph-es rules.
  @es_consonants [
    "b",
    "c",
    "d",
    "f",
    "g",
    "h",
    "j",
    "k",
    "l",
    "m",
    "n",
    "ñ",
    "p",
    "q",
    "r",
    "s",
    "t",
    "v",
    "w",
    "x",
    "y",
    "z"
  ]

  @es_inseparable_clusters [
    {"b", "l"},
    {"b", "r"},
    {"c", "h"},
    {"c", "l"},
    {"c", "r"},
    {"d", "r"},
    {"f", "l"},
    {"f", "r"},
    {"g", "l"},
    {"g", "r"},
    {"l", "l"},
    {"p", "l"},
    {"p", "r"},
    {"r", "r"},
    {"t", "r"}
  ]

  @es_strong_vowels ["a", "e", "o", "á", "é", "ó"]
  @es_accented_weak_vowels ["í", "ú"]

  # 1. Any single consonant opens a new syllable (V-CV)
  # 2. Prevent splitting before a final consonant
  # 3. For any two consonants that are NOT an inseparable cluster,
  #    inhibit break before the first so the split falls between them (VC1-C2V)
  # 4. Inseparable consonant clusters stay together and open a syllable (V-C1C2V)
  # 5. Hiatus: break between two strong vowels
  # 6. Hiatus: break between strong vowel and accented weak vowel (both orders)
  # 7. Diphthongs & orthographic digraphs (never split)
  @es_raw_patterns Enum.map(@es_consonants, &("1" <> &1)) ++
                     Enum.map(@es_consonants, &("2" <> &1 <> ".")) ++
                     for(
                       c1 <- @es_consonants,
                       c2 <- @es_consonants,
                       {c1, c2} not in @es_inseparable_clusters,
                       do: "2" <> c1 <> c2
                     ) ++
                     Enum.map(@es_inseparable_clusters, fn {c1, c2} ->
                       "1" <> c1 <> "2" <> c2
                     end) ++
                     for(
                       v1 <- @es_strong_vowels,
                       v2 <- @es_strong_vowels,
                       do: v1 <> "1" <> v2
                     ) ++
                     for(
                       v1 <- @es_strong_vowels,
                       v2 <- @es_accented_weak_vowels,
                       do: v1 <> "1" <> v2
                     ) ++
                     for(
                       v1 <- @es_accented_weak_vowels,
                       v2 <- @es_strong_vowels,
                       do: v1 <> "1" <> v2
                     ) ++
                     [
                       "a2i",
                       "a2u",
                       "e2i",
                       "e2u",
                       "o2i",
                       "o2u",
                       "i2a",
                       "i2e",
                       "i2o",
                       "i2u",
                       "u2a",
                       "u2e",
                       "u2i",
                       "u2o",
                       "i2á",
                       "i2é",
                       "i2ó",
                       "u2á",
                       "u2é",
                       "u2ó",
                       "á2i",
                       "á2u",
                       "é2i",
                       "é2u",
                       "ó2i",
                       "ó2u",
                       "ü2e",
                       "ü2i",
                       "q2u",
                       "g2ue",
                       "g2ui",
                       "g2ué",
                       "g2uí"
                     ]

  # French (fr) TeX/Liang hyphenation patterns based on hyph-fr rules.
  @fr_consonants [
    "b",
    "c",
    "ç",
    "d",
    "f",
    "g",
    "h",
    "j",
    "k",
    "l",
    "m",
    "n",
    "p",
    "q",
    "r",
    "s",
    "t",
    "v",
    "w",
    "x",
    "z"
  ]

  @fr_inseparable_clusters [
    {"b", "l"},
    {"b", "r"},
    {"c", "h"},
    {"c", "l"},
    {"c", "r"},
    {"d", "r"},
    {"f", "l"},
    {"f", "r"},
    {"g", "l"},
    {"g", "n"},
    {"g", "r"},
    {"p", "h"},
    {"p", "l"},
    {"p", "r"},
    {"t", "h"},
    {"t", "r"},
    {"v", "r"}
  ]

  @fr_raw_patterns Enum.map(@fr_consonants, &("1" <> &1)) ++
                     Enum.map(@fr_consonants, &("2" <> &1 <> ".")) ++
                     for(
                       c1 <- @fr_consonants,
                       c2 <- @fr_consonants,
                       {c1, c2} not in @fr_inseparable_clusters,
                       do: "2" <> c1 <> c2
                     ) ++
                     Enum.map(@fr_inseparable_clusters, fn {c1, c2} ->
                       "1" <> c1 <> "2" <> c2
                     end) ++
                     [
                       # 3-consonant onset clusters
                       "1c2h2l",
                       "1c2h2r",
                       "1p2h2l",
                       "1p2h2r",
                       "1t2h2r",
                       # Orthographic digraphs and x protection
                       "q2u",
                       "g2u",
                       "2x",
                       # French vowel groups (never split)
                       "a2i",
                       "a2î",
                       "a2u",
                       "e2a",
                       "e2au",
                       "e2i",
                       "e2u",
                       "i2a",
                       "i2e",
                       "i2o",
                       "o2e",
                       "o2i",
                       "o2î",
                       "o2u",
                       "o2û",
                       "u2e",
                       "u2i",
                       "2c2h.",
                       "2p2h.",
                       "2t2h.",
                       "2g2n."
                     ]

  # German (de, 1996 Rechtschreibreform) TeX/Liang hyphenation patterns.
  # Keeps ch, ck (Zu-cker), sch, ph, th; splits st (Fens-ter) and double consonants.
  @de_consonants [
    "b",
    "c",
    "d",
    "f",
    "g",
    "h",
    "j",
    "k",
    "l",
    "m",
    "n",
    "p",
    "q",
    "r",
    "s",
    "ß",
    "t",
    "v",
    "w",
    "x",
    "z"
  ]

  @de_inseparable_clusters [
    {"c", "h"},
    {"c", "k"},
    {"p", "h"},
    {"t", "h"}
  ]

  # When ch or ck is followed by another consonant (e.g. Ent-wick-lung,
  # Mög-lich-keit), it closes the preceding syllable rather than starting a new one.
  @de_raw_patterns Enum.map(@de_consonants, &("1" <> &1)) ++
                     Enum.map(@de_consonants, &("2" <> &1 <> ".")) ++
                     for(
                       c1 <- @de_consonants,
                       c2 <- @de_consonants,
                       {c1, c2} not in @de_inseparable_clusters,
                       do: "2" <> c1 <> c2
                     ) ++
                     Enum.map(@de_inseparable_clusters, fn {c1, c2} ->
                       "1" <> c1 <> "2" <> c2
                     end) ++
                     Enum.map(@de_consonants, &("2c2k" <> &1)) ++
                     Enum.map(@de_consonants, &("2c2h" <> &1)) ++
                     [
                       # Inseparable sch trigraph and sch + onset consonant clusters
                       "3s2c2h",
                       "3s2c2h2l",
                       "3s2c2h2m",
                       "3s2c2h2n",
                       "3s2c2h2r",
                       "3s2c2h2w",
                       # Prevent splitting word-initial 3-consonant clusters and common prefixes
                       ".s2t2r",
                       ".s2p2r",
                       ".s2p2l",
                       ".p2f2l",
                       ".p2f2r",
                       ".ver3s2t",
                       # Prevent splitting before word-final digraphs/trigraphs
                       "4c2h.",
                       "4c2k.",
                       "4p2h.",
                       "4t2h.",
                       "4s2c2h.",
                       # Orthographic qu and common German loanword onsets
                       "q2u",
                       "3g2ra",
                       "3b2lio",
                       # German diphthongs and long vowel digraphs (never split)
                       "a2a",
                       "a2i",
                       "a2u",
                       "ä2u",
                       "e2e",
                       "e2i",
                       "e2u",
                       "i2e",
                       "o2i",
                       "o2o",
                       "o2u"
                     ]

  # Portuguese (pt) TeX/Liang hyphenation patterns based on hyph-pt rules.
  # Keeps ch, lh, nh, qu, gu, consonant+l/r; splits rr, ss, sc, sç, xc.
  @pt_consonants [
    "b",
    "c",
    "ç",
    "d",
    "f",
    "g",
    "h",
    "j",
    "k",
    "l",
    "m",
    "n",
    "p",
    "q",
    "r",
    "s",
    "t",
    "v",
    "w",
    "x",
    "y",
    "z"
  ]

  @pt_inseparable_clusters [
    {"b", "l"},
    {"b", "r"},
    {"c", "h"},
    {"c", "l"},
    {"c", "r"},
    {"d", "r"},
    {"f", "l"},
    {"f", "r"},
    {"g", "l"},
    {"g", "r"},
    {"l", "h"},
    {"n", "h"},
    {"p", "l"},
    {"p", "r"},
    {"t", "r"},
    {"v", "r"}
  ]

  @pt_strong_vowels ["a", "e", "o", "á", "é", "ó", "â", "ê", "ô"]
  @pt_accented_weak_vowels ["í", "ú"]

  @pt_raw_patterns Enum.map(@pt_consonants, &("1" <> &1)) ++
                     Enum.map(@pt_consonants, &("2" <> &1 <> ".")) ++
                     for(
                       c1 <- @pt_consonants,
                       c2 <- @pt_consonants,
                       {c1, c2} not in @pt_inseparable_clusters,
                       do: "2" <> c1 <> c2
                     ) ++
                     Enum.map(@pt_inseparable_clusters, fn {c1, c2} ->
                       "1" <> c1 <> "2" <> c2
                     end) ++
                     for(
                       v1 <- @pt_strong_vowels,
                       v2 <- @pt_accented_weak_vowels,
                       do: v1 <> "1" <> v2
                     ) ++
                     for(
                       v1 <- @pt_accented_weak_vowels,
                       v2 <- @pt_strong_vowels,
                       do: v1 <> "1" <> v2
                     ) ++
                     [
                       # Portuguese diphthongs, nasal diphthongs, and qu/gu digraphs
                       "ã2o",
                       "ã2e",
                       "õ2e",
                       "a2i",
                       "a2u",
                       "e2i",
                       "e2u",
                       "o2i",
                       "o2u",
                       "u2i",
                       "i2a",
                       "i2e",
                       "i2o",
                       "u2a",
                       "u2e",
                       "u2o",
                       "á2i",
                       "é2i",
                       "é2u",
                       "ó2i",
                       "â2i",
                       "ê2i",
                       "ô2u",
                       "q2u",
                       "g2ue",
                       "g2ui",
                       "g2ué",
                       "g2uí"
                     ]

  @doc """
  Returns the list of built-in supported hyphenation languages.

  ## Examples

      iex> PaperForge.Layout.Hyphenation.supported_languages()
      [:en, :es, :fr, :de, :pt]
  """
  @spec supported_languages() :: [language()]
  def supported_languages, do: @supported_languages

  @doc """
  Compiles a list of TeX/Liang hyphenation pattern strings into a lookup map.

  Each pattern string (for example `".hy3ph"`, `"4tion."`, `"1ba"`, `"2b1l"`) is
  parsed into its lowercase letter key and a list of `{offset, priority}` tuples
  describing inter-character hyphenation priorities.

  ## Examples

      iex> compiled = PaperForge.Layout.Hyphenation.compile_patterns([".hy3ph", "2b1l"])
      iex> compiled[".hyph"]
      [{3, 3}]
      iex> compiled["bl"]
      [{0, 2}, {1, 1}]
  """
  @spec compile_patterns([binary()]) :: compiled_patterns()
  def compile_patterns(patterns) when is_list(patterns) do
    Enum.reduce(patterns, %{}, fn pattern, acc ->
      unless is_binary(pattern) do
        raise ArgumentError, "expected pattern to be a binary, got: #{inspect(pattern)}"
      end

      {key, entries} = parse_pattern(pattern)

      if key == "" or entries == [] do
        acc
      else
        Map.update(acc, key, entries, &merge_pattern_entries(&1, entries))
      end
    end)
  end

  def compile_patterns(other) do
    raise ArgumentError, "expected patterns to be a list of binaries, got: #{inspect(other)}"
  end

  # Precompile built-in language tables once at compile time.
  @compile_en_fn fn raw ->
    Enum.reduce(raw, %{}, fn pattern, acc ->
      {letters, entries} =
        pattern
        |> String.graphemes()
        |> Enum.reduce({[], []}, fn grapheme, {chars, prios} ->
          case grapheme do
            <<digit>> when digit in ?0..?9 ->
              {chars, [{length(chars), digit - ?0} | prios]}

            char ->
              {[String.downcase(char) | chars], prios}
          end
        end)

      key = letters |> Enum.reverse() |> Enum.join()
      ordered = Enum.reverse(entries)

      if key == "" or ordered == [] do
        acc
      else
        Map.update(acc, key, ordered, fn existing ->
          (existing ++ ordered)
          |> Enum.reduce(%{}, fn {off, p}, m -> Map.update(m, off, p, &max(&1, p)) end)
          |> Enum.sort_by(&elem(&1, 0))
        end)
      end
    end)
  end

  @en_compiled @compile_en_fn.(@en_raw_patterns)
  @es_compiled @compile_en_fn.(@es_raw_patterns)
  @fr_compiled @compile_en_fn.(@fr_raw_patterns)
  @de_compiled @compile_en_fn.(@de_raw_patterns)
  @pt_compiled @compile_en_fn.(@pt_raw_patterns)

  @en_max_len @en_compiled |> Map.keys() |> Enum.map(&String.length/1) |> Enum.max(fn -> 0 end)
  @es_max_len @es_compiled |> Map.keys() |> Enum.map(&String.length/1) |> Enum.max(fn -> 0 end)
  @fr_max_len @fr_compiled |> Map.keys() |> Enum.map(&String.length/1) |> Enum.max(fn -> 0 end)
  @de_max_len @de_compiled |> Map.keys() |> Enum.map(&String.length/1) |> Enum.max(fn -> 0 end)
  @pt_max_len @pt_compiled |> Map.keys() |> Enum.map(&String.length/1) |> Enum.max(fn -> 0 end)

  @doc """
  Computes valid hyphenation break positions (1-based grapheme offsets) for `word`.

  Surrounding punctuation is preserved outside the core word so break indices
  always align with the original `word` binary.

  ## Options

    * `:lang` - built-in language atom (`:en`, `:es`, `:fr`, `:de`, or `:pt`). Defaults to `:en`.
    * `:patterns` - custom compiled pattern map from `compile_patterns/1`, or a
      list of raw pattern strings. Overrides the built-in language patterns.
    * `:left_min` - minimum number of characters before the first break. Defaults to `2`.
    * `:right_min` - minimum number of characters after the last break. Defaults to `3`
      for `:fr` and `:pt`, and `2` for `:en`, `:es`, and `:de`.

  ## Examples

      iex> PaperForge.Layout.Hyphenation.break_points("hyphenation")
      [2, 6, 7]

      iex> PaperForge.Layout.Hyphenation.break_points("documento", lang: :es)
      [2, 4, 7]
  """
  @spec break_points(binary(), [option()]) :: [pos_integer()]
  def break_points(word, options \\ [])

  def break_points(word, options) when is_binary(word) and is_list(options) do
    {patterns, max_len, left_min, right_min} = resolve_options!(options)
    {leading_len, core_graphemes} = extract_core_word(word)
    core_len = length(core_graphemes)

    if core_len < left_min + right_min or map_size(patterns) == 0 do
      []
    else
      priorities = compute_priorities(core_graphemes, patterns, max_len)
      max_pos = core_len - right_min

      for pos <- left_min..max_pos,
          rem(Map.get(priorities, pos + 1, 0), 2) == 1 do
        leading_len + pos
      end
    end
  end

  def break_points(word, options) do
    raise ArgumentError,
          "expected binary word and keyword options, got: #{inspect({word, options})}"
  end

  @doc """
  Splits `word` into hyphenation syllable segments, preserving original casing
  and surrounding punctuation.

  Words whose alphabetic core is shorter than `left_min + right_min` (or that
  have no valid break points) are returned as `[word]`.

  Accepts the same options as `break_points/2`.

  ## Examples

      iex> PaperForge.Layout.Hyphenation.hyphenate("Typography")
      ["Ty", "pog", "ra", "phy"]

      iex> PaperForge.Layout.Hyphenation.hyphenate("internacional", lang: :es)
      ["in", "ter", "na", "cio", "nal"]
  """
  @spec hyphenate(binary(), [option()]) :: [binary()]
  def hyphenate(word, options \\ [])

  def hyphenate(word, options) when is_binary(word) and is_list(options) do
    case break_points(word, options) do
      [] ->
        [word]

      points ->
        word
        |> String.graphemes()
        |> slice_at_points(points, 0, [])
    end
  end

  def hyphenate(word, options) do
    raise ArgumentError,
          "expected binary word and keyword options, got: #{inspect({word, options})}"
  end

  # -- Option validation & pattern resolution ----------------------------------

  defp resolve_options!(options) do
    validate_option_keys!(options)

    lang = Keyword.get(options, :lang, :en)
    validate_lang!(lang)

    {default_left_min, default_right_min} = default_mins(lang)
    left_min = Keyword.get(options, :left_min, default_left_min)
    right_min = Keyword.get(options, :right_min, default_right_min)
    validate_min!(:left_min, left_min)
    validate_min!(:right_min, right_min)

    {patterns, max_len} =
      case Keyword.fetch(options, :patterns) do
        {:ok, custom_list} when is_list(custom_list) ->
          compiled = compile_patterns(custom_list)
          {compiled, max_pattern_length(compiled)}

        {:ok, custom_map} when is_map(custom_map) ->
          {custom_map, max_pattern_length(custom_map)}

        {:ok, invalid} ->
          raise ArgumentError,
                "expected :patterns to be a compiled map or list of binaries, got: #{inspect(invalid)}"

        :error ->
          built_in_patterns(lang)
      end

    {patterns, max_len, left_min, right_min}
  end

  defp validate_option_keys!(options) do
    Enum.each(options, fn
      {key, _value} when key in @allowed_options ->
        :ok

      {key, _value} ->
        raise ArgumentError,
              "unknown option #{inspect(key)}; supported options are #{inspect(@allowed_options)}"

      other ->
        raise ArgumentError, "expected keyword list options, got invalid entry: #{inspect(other)}"
    end)
  end

  defp validate_lang!(lang) when lang in @supported_languages, do: :ok

  defp validate_lang!(lang) do
    raise ArgumentError,
          "unsupported language #{inspect(lang)}; supported languages are #{inspect(@supported_languages)}"
  end

  defp validate_min!(_name, value) when is_integer(value) and value >= 1, do: :ok

  defp validate_min!(name, value) do
    raise ArgumentError,
          "expected #{inspect(name)} to be a positive integer, got: #{inspect(value)}"
  end

  defp default_mins(:fr), do: {2, 3}
  defp default_mins(:pt), do: {2, 3}
  defp default_mins(_lang), do: {2, 2}

  defp built_in_patterns(:en), do: {@en_compiled, @en_max_len}
  defp built_in_patterns(:es), do: {@es_compiled, @es_max_len}
  defp built_in_patterns(:fr), do: {@fr_compiled, @fr_max_len}
  defp built_in_patterns(:de), do: {@de_compiled, @de_max_len}
  defp built_in_patterns(:pt), do: {@pt_compiled, @pt_max_len}

  defp max_pattern_length(patterns) when map_size(patterns) == 0, do: 0

  defp max_pattern_length(patterns) do
    patterns
    |> Map.keys()
    |> Enum.reduce(0, fn key, acc -> max(acc, String.length(key)) end)
  end

  # -- Pattern parsing ---------------------------------------------------------

  defp parse_pattern(pattern) do
    {letters, entries} =
      pattern
      |> String.graphemes()
      |> Enum.reduce({[], []}, fn grapheme, {chars, prios} ->
        case grapheme do
          <<digit>> when digit in ?0..?9 ->
            {chars, [{length(chars), digit - ?0} | prios]}

          char ->
            {[String.downcase(char) | chars], prios}
        end
      end)

    key = letters |> Enum.reverse() |> Enum.join()
    {key, merge_pattern_entries([], Enum.reverse(entries))}
  end

  defp merge_pattern_entries(existing, added) do
    (existing ++ added)
    |> Enum.reduce(%{}, fn {offset, priority}, acc ->
      Map.update(acc, offset, priority, &max(&1, priority))
    end)
    |> Enum.sort_by(&elem(&1, 0))
  end

  # -- Core Liang algorithm ----------------------------------------------------

  defp extract_core_word("") do
    {0, []}
  end

  defp extract_core_word(word) do
    case Regex.run(~r/^([^\p{L}]*)(.*?)([^\p{L}]*)$/us, word) do
      [_full, leading, core, _trailing] ->
        {String.length(leading), String.graphemes(core)}

      nil ->
        {0, []}
    end
  end

  defp compute_priorities(core_graphemes, patterns, max_len) do
    padded = ["." | Enum.map(core_graphemes, &String.downcase/1)] ++ ["."]
    padded_tuple = List.to_tuple(padded)
    padded_len = tuple_size(padded_tuple)

    Enum.reduce(0..(padded_len - 1), %{}, fn start_idx, acc ->
      end_idx = min(padded_len - 1, start_idx + max_len - 1)
      do_scan_substrings(padded_tuple, start_idx, start_idx, end_idx, "", patterns, acc)
    end)
  end

  defp do_scan_substrings(_tuple, _start_idx, idx, end_idx, _sub, _patterns, acc)
       when idx > end_idx do
    acc
  end

  defp do_scan_substrings(tuple, start_idx, idx, end_idx, prev_sub, patterns, acc) do
    sub = prev_sub <> elem(tuple, idx)

    next_acc =
      case Map.fetch(patterns, sub) do
        {:ok, entries} ->
          apply_entries(entries, start_idx, acc)

        :error ->
          acc
      end

    do_scan_substrings(tuple, start_idx, idx + 1, end_idx, sub, patterns, next_acc)
  end

  defp apply_entries(entries, start_idx, acc) do
    Enum.reduce(entries, acc, fn {offset, priority}, prio_acc ->
      gap = start_idx + offset
      Map.update(prio_acc, gap, priority, &max(&1, priority))
    end)
  end

  defp slice_at_points(remaining, [], _offset, acc) do
    Enum.reverse([Enum.join(remaining) | acc])
  end

  defp slice_at_points(remaining, [point | rest], offset, acc) do
    count = point - offset
    {chunk, tail} = Enum.split(remaining, count)
    slice_at_points(tail, rest, point, [Enum.join(chunk) | acc])
  end
end
