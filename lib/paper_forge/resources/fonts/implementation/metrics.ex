defmodule PaperForge.Fonts.Metrics do
  @moduledoc """
  Character-width metrics for standard PDF fonts.

  Widths are stored in units of one thousandth of an em.

  For example, a glyph width of `600` at 12 points occupies:

      600 / 1000 * 12 = 7.2 points
  """

  alias PaperForge.Fonts.Builtin

  @helvetica %{
    32 => 278,
    33 => 278,
    34 => 355,
    35 => 556,
    36 => 556,
    37 => 889,
    38 => 667,
    39 => 191,
    40 => 333,
    41 => 333,
    42 => 389,
    43 => 584,
    44 => 278,
    45 => 333,
    46 => 278,
    47 => 278,
    48 => 556,
    49 => 556,
    50 => 556,
    51 => 556,
    52 => 556,
    53 => 556,
    54 => 556,
    55 => 556,
    56 => 556,
    57 => 556,
    58 => 278,
    59 => 278,
    60 => 584,
    61 => 584,
    62 => 584,
    63 => 556,
    64 => 1015,
    65 => 667,
    66 => 667,
    67 => 722,
    68 => 722,
    69 => 667,
    70 => 611,
    71 => 778,
    72 => 722,
    73 => 278,
    74 => 500,
    75 => 667,
    76 => 556,
    77 => 833,
    78 => 722,
    79 => 778,
    80 => 667,
    81 => 778,
    82 => 722,
    83 => 667,
    84 => 611,
    85 => 722,
    86 => 667,
    87 => 944,
    88 => 667,
    89 => 667,
    90 => 611,
    91 => 278,
    92 => 278,
    93 => 278,
    94 => 469,
    95 => 556,
    96 => 333,
    97 => 556,
    98 => 556,
    99 => 500,
    100 => 556,
    101 => 556,
    102 => 278,
    103 => 556,
    104 => 556,
    105 => 222,
    106 => 222,
    107 => 500,
    108 => 222,
    109 => 833,
    110 => 556,
    111 => 556,
    112 => 556,
    113 => 556,
    114 => 333,
    115 => 500,
    116 => 278,
    117 => 556,
    118 => 500,
    119 => 722,
    120 => 500,
    121 => 500,
    122 => 500,
    123 => 334,
    124 => 260,
    125 => 334,
    126 => 584
  }

  @helvetica_bold %{
    32 => 278,
    33 => 333,
    34 => 474,
    35 => 556,
    36 => 556,
    37 => 889,
    38 => 722,
    39 => 238,
    40 => 333,
    41 => 333,
    42 => 389,
    43 => 584,
    44 => 278,
    45 => 333,
    46 => 278,
    47 => 278,
    48 => 556,
    49 => 556,
    50 => 556,
    51 => 556,
    52 => 556,
    53 => 556,
    54 => 556,
    55 => 556,
    56 => 556,
    57 => 556,
    58 => 333,
    59 => 333,
    60 => 584,
    61 => 584,
    62 => 584,
    63 => 611,
    64 => 975,
    65 => 722,
    66 => 722,
    67 => 722,
    68 => 722,
    69 => 667,
    70 => 611,
    71 => 778,
    72 => 722,
    73 => 278,
    74 => 556,
    75 => 722,
    76 => 611,
    77 => 833,
    78 => 722,
    79 => 778,
    80 => 667,
    81 => 778,
    82 => 722,
    83 => 667,
    84 => 611,
    85 => 722,
    86 => 667,
    87 => 944,
    88 => 667,
    89 => 667,
    90 => 611,
    91 => 333,
    92 => 278,
    93 => 333,
    94 => 584,
    95 => 556,
    96 => 333,
    97 => 556,
    98 => 611,
    99 => 556,
    100 => 611,
    101 => 556,
    102 => 333,
    103 => 611,
    104 => 611,
    105 => 278,
    106 => 278,
    107 => 556,
    108 => 278,
    109 => 889,
    110 => 611,
    111 => 611,
    112 => 611,
    113 => 611,
    114 => 389,
    115 => 556,
    116 => 333,
    117 => 611,
    118 => 556,
    119 => 778,
    120 => 556,
    121 => 556,
    122 => 500,
    123 => 389,
    124 => 280,
    125 => 389,
    126 => 584
  }

  @times %{
    32 => 250,
    33 => 333,
    34 => 408,
    35 => 500,
    36 => 500,
    37 => 833,
    38 => 778,
    39 => 180,
    40 => 333,
    41 => 333,
    42 => 500,
    43 => 564,
    44 => 250,
    45 => 333,
    46 => 250,
    47 => 278,
    48 => 500,
    49 => 500,
    50 => 500,
    51 => 500,
    52 => 500,
    53 => 500,
    54 => 500,
    55 => 500,
    56 => 500,
    57 => 500,
    58 => 278,
    59 => 278,
    60 => 564,
    61 => 564,
    62 => 564,
    63 => 444,
    64 => 921,
    65 => 722,
    66 => 667,
    67 => 667,
    68 => 722,
    69 => 611,
    70 => 556,
    71 => 722,
    72 => 722,
    73 => 333,
    74 => 389,
    75 => 722,
    76 => 611,
    77 => 889,
    78 => 722,
    79 => 722,
    80 => 556,
    81 => 722,
    82 => 667,
    83 => 556,
    84 => 611,
    85 => 722,
    86 => 722,
    87 => 944,
    88 => 722,
    89 => 722,
    90 => 611,
    91 => 333,
    92 => 278,
    93 => 333,
    94 => 469,
    95 => 500,
    96 => 333,
    97 => 444,
    98 => 500,
    99 => 444,
    100 => 500,
    101 => 444,
    102 => 333,
    103 => 500,
    104 => 500,
    105 => 278,
    106 => 278,
    107 => 500,
    108 => 278,
    109 => 778,
    110 => 500,
    111 => 500,
    112 => 500,
    113 => 500,
    114 => 333,
    115 => 389,
    116 => 278,
    117 => 500,
    118 => 500,
    119 => 722,
    120 => 500,
    121 => 500,
    122 => 444,
    123 => 480,
    124 => 200,
    125 => 480,
    126 => 541
  }

  @times_bold %{
    32 => 250,
    33 => 333,
    34 => 555,
    35 => 500,
    36 => 500,
    37 => 1000,
    38 => 833,
    39 => 278,
    40 => 333,
    41 => 333,
    42 => 500,
    43 => 570,
    44 => 250,
    45 => 333,
    46 => 250,
    47 => 278,
    48 => 500,
    49 => 500,
    50 => 500,
    51 => 500,
    52 => 500,
    53 => 500,
    54 => 500,
    55 => 500,
    56 => 500,
    57 => 500,
    58 => 333,
    59 => 333,
    60 => 570,
    61 => 570,
    62 => 570,
    63 => 500,
    64 => 930,
    65 => 722,
    66 => 667,
    67 => 722,
    68 => 722,
    69 => 667,
    70 => 611,
    71 => 778,
    72 => 778,
    73 => 389,
    74 => 500,
    75 => 778,
    76 => 667,
    77 => 944,
    78 => 722,
    79 => 778,
    80 => 611,
    81 => 778,
    82 => 722,
    83 => 556,
    84 => 667,
    85 => 722,
    86 => 722,
    87 => 1000,
    88 => 722,
    89 => 722,
    90 => 667,
    91 => 333,
    92 => 278,
    93 => 333,
    94 => 581,
    95 => 500,
    96 => 333,
    97 => 500,
    98 => 556,
    99 => 444,
    100 => 556,
    101 => 444,
    102 => 333,
    103 => 500,
    104 => 556,
    105 => 278,
    106 => 333,
    107 => 556,
    108 => 278,
    109 => 833,
    110 => 556,
    111 => 500,
    112 => 556,
    113 => 556,
    114 => 444,
    115 => 389,
    116 => 333,
    117 => 556,
    118 => 500,
    119 => 722,
    120 => 500,
    121 => 500,
    122 => 444,
    123 => 394,
    124 => 220,
    125 => 394,
    126 => 520
  }

  @accent_aliases %{
    ?á => ?a,
    ?à => ?a,
    ?â => ?a,
    ?ä => ?a,
    ?ã => ?a,
    ?å => ?a,
    ?Á => ?A,
    ?À => ?A,
    ?Â => ?A,
    ?Ä => ?A,
    ?Ã => ?A,
    ?Å => ?A,
    ?é => ?e,
    ?è => ?e,
    ?ê => ?e,
    ?ë => ?e,
    ?É => ?E,
    ?È => ?E,
    ?Ê => ?E,
    ?Ë => ?E,
    ?í => ?i,
    ?ì => ?i,
    ?î => ?i,
    ?ï => ?i,
    ?Í => ?I,
    ?Ì => ?I,
    ?Î => ?I,
    ?Ï => ?I,
    ?ó => ?o,
    ?ò => ?o,
    ?ô => ?o,
    ?ö => ?o,
    ?õ => ?o,
    ?Ó => ?O,
    ?Ò => ?O,
    ?Ô => ?O,
    ?Ö => ?O,
    ?Õ => ?O,
    ?ú => ?u,
    ?ù => ?u,
    ?û => ?u,
    ?ü => ?u,
    ?Ú => ?U,
    ?Ù => ?U,
    ?Û => ?U,
    ?Ü => ?U,
    ?ñ => ?n,
    ?Ñ => ?N,
    ?ç => ?c,
    ?Ç => ?C
  }

  @helvetica_tuple (
                     tab_width = Map.fetch!(@helvetica, 32) * 4

                     for cp <- 0..255 do
                       normalized = Map.get(@accent_aliases, cp, cp)

                       if normalized == ?\t,
                         do: tab_width,
                         else: Map.get(@helvetica, normalized, 556)
                     end
                     |> List.to_tuple()
                   )

  @helvetica_bold_tuple (
                          tab_width = Map.fetch!(@helvetica_bold, 32) * 4

                          for cp <- 0..255 do
                            normalized = Map.get(@accent_aliases, cp, cp)

                            if normalized == ?\t,
                              do: tab_width,
                              else: Map.get(@helvetica_bold, normalized, 556)
                          end
                          |> List.to_tuple()
                        )

  @times_tuple (
                 tab_width = Map.fetch!(@times, 32) * 4

                 for cp <- 0..255 do
                   normalized = Map.get(@accent_aliases, cp, cp)
                   if normalized == ?\t, do: tab_width, else: Map.get(@times, normalized, 500)
                 end
                 |> List.to_tuple()
               )

  @times_bold_tuple (
                      tab_width = Map.fetch!(@times_bold, 32) * 4

                      for cp <- 0..255 do
                        normalized = Map.get(@accent_aliases, cp, cp)

                        if normalized == ?\t,
                          do: tab_width,
                          else: Map.get(@times_bold, normalized, 500)
                      end
                      |> List.to_tuple()
                    )

  @courier_tuple (for cp <- 0..255 do
                    if cp == ?\t, do: 2400, else: 600
                  end)
                 |> List.to_tuple()

  @symbol_tuple (
                  tab_width = Map.fetch!(@helvetica, 32) * 4

                  for cp <- 0..255 do
                    normalized = Map.get(@accent_aliases, cp, cp)

                    if normalized == ?\t,
                      do: tab_width,
                      else: Map.get(@helvetica, normalized, 600)
                  end
                  |> List.to_tuple()
                )

  @doc false
  @spec width_table(term()) :: {:ok, tuple(), non_neg_integer()} | :error
  def width_table(font_key) when font_key in [:helvetica, :helvetica_oblique],
    do: {:ok, @helvetica_tuple, 556}

  def width_table(font_key) when font_key in [:helvetica_bold, :helvetica_bold_oblique],
    do: {:ok, @helvetica_bold_tuple, 556}

  def width_table(font_key) when font_key in [:times_roman, :times_italic],
    do: {:ok, @times_tuple, 500}

  def width_table(font_key) when font_key in [:times_bold, :times_bold_italic],
    do: {:ok, @times_bold_tuple, 500}

  def width_table(font_key)
      when font_key in [:courier, :courier_bold, :courier_oblique, :courier_bold_oblique],
      do: {:ok, @courier_tuple, 600}

  def width_table(font_key) when font_key in [:symbol, :zapf_dingbats],
    do: {:ok, @symbol_tuple, 600}

  def width_table(_font_key), do: :error

  @doc """
  Returns the width of one codepoint in one-thousandth-em units.
  """
  @spec width(Builtin.font_key(), non_neg_integer()) ::
          non_neg_integer()
  def width(font_key, codepoint)
      when is_integer(codepoint) and codepoint >= 0 do
    case width_table(font_key) do
      {:ok, table, fallback} ->
        if codepoint < 256, do: elem(table, codepoint), else: fallback

      :error ->
        Builtin.fetch!(font_key)
    end
  end
end
