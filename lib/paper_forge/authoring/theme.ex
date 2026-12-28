defmodule PaperForge.Theme do
  @moduledoc """
  Cohesive visual themes for PaperForge documents and layout components.

  Themes bundle color palettes, typography scales, spacing, corner radii,
  table defaults, chart palettes, and page defaults into a single immutable
  struct. Built-in presets can be fetched by atom or string name and
  customized via `new/1` or `extend/2`.
  """

  alias PaperForge.Color

  @presets [:minimal, :corporate, :editorial, :modern, :dark]

  @preset_names %{
    "minimal" => :minimal,
    "corporate" => :corporate,
    "editorial" => :editorial,
    "modern" => :modern,
    "dark" => :dark
  }

  @struct_keys [
    :name,
    :colors,
    :typography,
    :spacing,
    :radii,
    :table,
    :chart_palette,
    :page
  ]

  @string_struct_keys %{
    "name" => :name,
    "colors" => :colors,
    "typography" => :typography,
    "spacing" => :spacing,
    "radii" => :radii,
    "table" => :table,
    "chart_palette" => :chart_palette,
    "page" => :page
  }

  defstruct [
    :name,
    colors: %{},
    typography: %{},
    spacing: %{},
    radii: %{},
    table: [],
    chart_palette: [],
    page: []
  ]

  @type preset_name :: :minimal | :corporate | :editorial | :modern | :dark

  @type t :: %__MODULE__{
          name: atom(),
          colors: map(),
          typography: map(),
          spacing: map(),
          radii: map(),
          table: keyword(),
          chart_palette: [Color.t()],
          page: keyword()
        }

  @doc """
  Returns the list of built-in theme preset names.
  """
  @spec presets() :: [preset_name()]
  def presets, do: @presets

  @doc """
  Fetches a built-in theme preset by atom or string name.

  Uses an explicit allowlist so string inputs never create dynamic atoms.
  """
  @spec get(atom() | binary()) :: {:ok, t()} | {:error, :unknown_theme}
  def get(name) when name in @presets do
    {:ok, build_preset(name)}
  end

  def get(name) when is_binary(name) do
    case Map.fetch(@preset_names, name) do
      {:ok, preset} -> {:ok, build_preset(preset)}
      :error -> {:error, :unknown_theme}
    end
  end

  def get(_other), do: {:error, :unknown_theme}

  @doc """
  Fetches a built-in theme preset, raising `ArgumentError` if unknown.
  """
  @spec get!(atom() | binary()) :: t()
  def get!(name) do
    case get(name) do
      {:ok, theme} -> theme
      {:error, :unknown_theme} -> raise ArgumentError, "unknown theme: #{inspect(name)}"
    end
  end

  @doc """
  Builds a new theme from a keyword list or map, defaulting missing tokens
  from the `:minimal` preset.
  """
  @spec new(keyword() | map()) :: t()
  def new(attrs \\ []) when is_list(attrs) or is_map(attrs) do
    base = build_preset(:minimal)
    overrides = attrs |> normalize_top_level() |> Keyword.put_new(:name, :custom)
    merge_theme(base, overrides)
  end

  @doc """
  Extends an existing theme struct or preset name with deep-merged overrides.
  """
  @spec extend(t() | atom() | binary(), keyword() | map()) :: t()
  def extend(%__MODULE__{} = theme, overrides) when is_list(overrides) or is_map(overrides) do
    merge_theme(theme, normalize_top_level(overrides))
  end

  def extend(name, overrides)
      when (is_atom(name) or is_binary(name)) and (is_list(overrides) or is_map(overrides)) do
    name |> get!() |> extend(overrides)
  end

  @doc """
  Fetches a color token from `theme.colors`, returning `fallback` when absent.
  """
  @spec color(t(), atom(), Color.t()) :: Color.t()
  def color(%__MODULE__{} = theme, key, fallback \\ Color.black()) when is_atom(key) do
    Map.get(theme.colors, key, fallback)
  end

  @doc """
  Returns `PaperForge.Flow.heading/3` options for the given heading `level` (1..6).
  """
  @spec heading_options(t(), 1..6) :: keyword()
  def heading_options(%__MODULE__{} = theme, level \\ 1) when level in 1..6 do
    sizes = Map.get(theme.typography, :heading_sizes, default_heading_sizes())
    size = Map.get(sizes, level, 12)
    raw_lh = Map.get(theme.typography, :heading_line_height, 1.25)

    [
      level: level,
      font: Map.get(theme.typography, :heading_font, :helvetica_bold),
      size: size,
      color: color(theme, :heading, color(theme, :text)),
      line_height: resolve_line_height(size, raw_lh),
      space_before: Map.get(theme.spacing, :heading_before, 14),
      space_after: Map.get(theme.spacing, :heading_after, 6)
    ]
  end

  @doc """
  Returns `PaperForge.Flow.paragraph/3` options derived from the theme.
  """
  @spec paragraph_options(t()) :: keyword()
  def paragraph_options(%__MODULE__{} = theme) do
    size = Map.get(theme.typography, :body_size, 10)
    raw_lh = Map.get(theme.typography, :line_height, 1.45)

    [
      font: Map.get(theme.typography, :body_font, :helvetica),
      size: size,
      color: color(theme, :text),
      line_height: resolve_line_height(size, raw_lh),
      space_after: Map.get(theme.spacing, :paragraph_after, 8)
    ]
  end

  defp resolve_line_height(size, factor) when is_number(factor) and factor < 4 do
    Float.round(size * factor * 1.0, 2)
  end

  defp resolve_line_height(_size, points) when is_number(points), do: points

  @doc """
  Returns `PaperForge.Flow.table/4` options derived from the theme.
  """
  @spec table_options(t()) :: keyword()
  def table_options(%__MODULE__{} = theme) do
    defaults = [
      font: Map.get(theme.typography, :body_font, :helvetica),
      size: max(Map.get(theme.typography, :body_size, 10) - 1, 8),
      color: color(theme, :text),
      header_font: Map.get(theme.typography, :heading_font, :helvetica_bold),
      header_size: max(Map.get(theme.typography, :body_size, 10) - 1, 8),
      header_color: color(theme, :heading, color(theme, :text)),
      header_fill_color: color(theme, :surface_alt, Color.gray(0.93)),
      stripe_fill_color: color(theme, :surface, Color.gray(0.98)),
      stroke_color: color(theme, :border, Color.gray(0.82)),
      padding: Map.get(theme.spacing, :sm, 8)
    ]

    Keyword.merge(defaults, theme.table)
  end

  @doc """
  Returns `PaperForge.Flow.chart/3` options derived from the theme.
  """
  @spec chart_options(t()) :: keyword()
  def chart_options(%__MODULE__{} = theme) do
    [
      colors: theme.chart_palette,
      background_color: color(theme, :surface, Color.white()),
      border_color: color(theme, :border, Color.gray(0.85)),
      border_radius: Map.get(theme.radii, :card, 4),
      grid_color: color(theme, :border, Color.gray(0.88)),
      axis_color: color(theme, :muted, Color.gray(0.55)),
      label_color: color(theme, :muted, Color.gray(0.35)),
      title_font: Map.get(theme.typography, :heading_font, :helvetica_bold),
      subtitle_font: Map.get(theme.typography, :body_font, :helvetica)
    ]
  end

  @doc """
  Returns page options derived from the theme.
  """
  @spec page_options(t()) :: keyword()
  def page_options(%__MODULE__{} = theme) do
    theme.page
  end

  defp merge_theme(%__MODULE__{} = base, overrides) do
    %__MODULE__{
      name: Keyword.get(overrides, :name, base.name),
      colors: deep_merge(base.colors, Keyword.get(overrides, :colors, %{})),
      typography: deep_merge(base.typography, Keyword.get(overrides, :typography, %{})),
      spacing: deep_merge(base.spacing, Keyword.get(overrides, :spacing, %{})),
      radii: deep_merge(base.radii, Keyword.get(overrides, :radii, %{})),
      table: Keyword.merge(base.table, Keyword.get(overrides, :table, [])),
      chart_palette: Keyword.get(overrides, :chart_palette, base.chart_palette),
      page: Keyword.merge(base.page, Keyword.get(overrides, :page, []))
    }
  end

  defp normalize_top_level(attrs) when is_list(attrs), do: Keyword.take(attrs, @struct_keys)

  defp normalize_top_level(attrs) when is_map(attrs) do
    Enum.reduce(attrs, [], fn
      {key, val}, acc when key in @struct_keys ->
        [{key, val} | acc]

      {key, val}, acc when is_binary(key) ->
        case Map.fetch(@string_struct_keys, key) do
          {:ok, atom_key} -> [{atom_key, val} | acc]
          :error -> acc
        end

      _other, acc ->
        acc
    end)
  end

  defp deep_merge(left, right) when is_map(left) and is_map(right) do
    Map.merge(left, right, fn _key, left_val, right_val ->
      if is_map(left_val) and is_map(right_val),
        do: deep_merge(left_val, right_val),
        else: right_val
    end)
  end

  defp deep_merge(left, right) when is_map(left) and is_list(right) do
    deep_merge(left, Map.new(right))
  end

  defp deep_merge(_left, right), do: right

  defp default_heading_sizes do
    %{1 => 24, 2 => 18, 3 => 15, 4 => 13, 5 => 11.5, 6 => 10.5}
  end

  defp build_preset(:minimal) do
    %__MODULE__{
      name: :minimal,
      colors: %{
        primary: Color.rgb255(51, 65, 85),
        secondary: Color.rgb255(100, 116, 139),
        text: Color.rgb255(30, 41, 59),
        muted: Color.rgb255(100, 116, 139),
        heading: Color.rgb255(15, 23, 42),
        surface: Color.rgb255(248, 250, 252),
        surface_alt: Color.rgb255(241, 245, 249),
        background: Color.white(),
        border: Color.rgb255(203, 213, 225),
        info: Color.rgb255(51, 65, 85),
        info_bg: Color.rgb255(241, 245, 249),
        success: Color.rgb255(22, 101, 52),
        success_bg: Color.rgb255(240, 253, 244),
        warning: Color.rgb255(161, 98, 7),
        warning_bg: Color.rgb255(254, 252, 232),
        danger: Color.rgb255(185, 28, 28),
        danger_bg: Color.rgb255(254, 242, 242),
        neutral: Color.rgb255(71, 85, 105),
        neutral_bg: Color.rgb255(248, 250, 252)
      },
      typography: %{
        body_font: :helvetica,
        heading_font: :helvetica_bold,
        mono_font: :courier,
        body_size: 10,
        line_height: 1.45,
        heading_line_height: 1.25,
        heading_sizes: default_heading_sizes()
      },
      spacing: %{
        xs: 4,
        sm: 8,
        md: 12,
        lg: 16,
        xl: 24,
        paragraph_after: 8,
        heading_before: 14,
        heading_after: 6
      },
      radii: %{sm: 2, md: 4, lg: 8, card: 4, badge: 6, pill: 999},
      table: [line_width: 0.5, border_color: Color.rgb255(203, 213, 225)],
      chart_palette: [
        Color.rgb255(51, 65, 85),
        Color.rgb255(100, 116, 139),
        Color.rgb255(148, 163, 184),
        Color.rgb255(71, 85, 105),
        Color.rgb255(30, 41, 59)
      ],
      page: [size: :a4, margins: 48]
    }
  end

  defp build_preset(:corporate) do
    %__MODULE__{
      name: :corporate,
      colors: %{
        primary: Color.rgb255(30, 58, 138),
        secondary: Color.rgb255(67, 56, 202),
        text: Color.rgb255(17, 24, 39),
        muted: Color.rgb255(107, 114, 128),
        heading: Color.rgb255(17, 24, 72),
        surface: Color.rgb255(249, 250, 251),
        surface_alt: Color.rgb255(239, 246, 255),
        background: Color.white(),
        border: Color.rgb255(209, 213, 219),
        info: Color.rgb255(30, 64, 175),
        info_bg: Color.rgb255(239, 246, 255),
        success: Color.rgb255(21, 128, 61),
        success_bg: Color.rgb255(240, 253, 244),
        warning: Color.rgb255(180, 83, 9),
        warning_bg: Color.rgb255(255, 251, 235),
        danger: Color.rgb255(185, 28, 28),
        danger_bg: Color.rgb255(254, 242, 242),
        neutral: Color.rgb255(75, 85, 99),
        neutral_bg: Color.rgb255(243, 244, 246)
      },
      typography: %{
        body_font: :helvetica,
        heading_font: :helvetica_bold,
        mono_font: :courier,
        body_size: 10,
        line_height: 1.45,
        heading_line_height: 1.25,
        heading_sizes: default_heading_sizes()
      },
      spacing: %{
        xs: 4,
        sm: 8,
        md: 12,
        lg: 16,
        xl: 24,
        paragraph_after: 8,
        heading_before: 16,
        heading_after: 6
      },
      radii: %{sm: 2, md: 4, lg: 6, card: 4, badge: 4, pill: 999},
      table: [
        line_width: 0.6,
        header_fill_color: Color.rgb255(30, 58, 138),
        header_color: Color.white(),
        stripe_fill_color: Color.rgb255(248, 250, 252)
      ],
      chart_palette: [
        Color.rgb255(30, 58, 138),
        Color.rgb255(67, 56, 202),
        Color.rgb255(14, 116, 144),
        Color.rgb255(217, 119, 6),
        Color.rgb255(71, 85, 105)
      ],
      page: [size: :letter, margins: 54]
    }
  end

  defp build_preset(:editorial) do
    %__MODULE__{
      name: :editorial,
      colors: %{
        primary: Color.rgb255(127, 29, 29),
        secondary: Color.rgb255(120, 53, 15),
        text: Color.rgb255(41, 37, 36),
        muted: Color.rgb255(120, 113, 108),
        heading: Color.rgb255(28, 25, 23),
        surface: Color.rgb255(250, 248, 245),
        surface_alt: Color.rgb255(245, 240, 232),
        background: Color.rgb255(255, 253, 250),
        border: Color.rgb255(214, 211, 209),
        info: Color.rgb255(68, 64, 60),
        info_bg: Color.rgb255(245, 245, 244),
        success: Color.rgb255(22, 101, 52),
        success_bg: Color.rgb255(240, 253, 244),
        warning: Color.rgb255(161, 98, 7),
        warning_bg: Color.rgb255(254, 252, 232),
        danger: Color.rgb255(153, 27, 27),
        danger_bg: Color.rgb255(254, 242, 242),
        neutral: Color.rgb255(87, 83, 78),
        neutral_bg: Color.rgb255(245, 245, 244)
      },
      typography: %{
        body_font: :times_roman,
        heading_font: :times_bold,
        mono_font: :courier,
        body_size: 11,
        line_height: 1.55,
        heading_line_height: 1.25,
        heading_sizes: %{1 => 26, 2 => 20, 3 => 16, 4 => 13.5, 5 => 12, 6 => 11}
      },
      spacing: %{
        xs: 6,
        sm: 10,
        md: 16,
        lg: 22,
        xl: 32,
        paragraph_after: 10,
        heading_before: 18,
        heading_after: 8
      },
      radii: %{sm: 1, md: 2, lg: 4, card: 2, badge: 3, pill: 999},
      table: [line_width: 0.5, header_fill_color: Color.rgb255(245, 240, 232)],
      chart_palette: [
        Color.rgb255(127, 29, 29),
        Color.rgb255(120, 53, 15),
        Color.rgb255(68, 64, 60),
        Color.rgb255(161, 98, 7),
        Color.rgb255(87, 83, 78)
      ],
      page: [size: :a4, margins: 60]
    }
  end

  defp build_preset(:modern) do
    %__MODULE__{
      name: :modern,
      colors: %{
        primary: Color.rgb255(13, 148, 136),
        secondary: Color.rgb255(16, 185, 129),
        text: Color.rgb255(15, 23, 42),
        muted: Color.rgb255(100, 116, 139),
        heading: Color.rgb255(15, 23, 42),
        surface: Color.rgb255(248, 250, 252),
        surface_alt: Color.rgb255(240, 253, 250),
        background: Color.white(),
        border: Color.rgb255(226, 232, 240),
        info: Color.rgb255(2, 132, 199),
        info_bg: Color.rgb255(240, 249, 255),
        success: Color.rgb255(5, 150, 105),
        success_bg: Color.rgb255(236, 253, 245),
        warning: Color.rgb255(217, 119, 6),
        warning_bg: Color.rgb255(255, 251, 235),
        danger: Color.rgb255(225, 29, 72),
        danger_bg: Color.rgb255(255, 241, 242),
        neutral: Color.rgb255(71, 85, 105),
        neutral_bg: Color.rgb255(241, 245, 249)
      },
      typography: %{
        body_font: :helvetica,
        heading_font: :helvetica_bold,
        mono_font: :courier,
        body_size: 10.5,
        line_height: 1.5,
        heading_line_height: 1.25,
        heading_sizes: default_heading_sizes()
      },
      spacing: %{
        xs: 6,
        sm: 10,
        md: 14,
        lg: 20,
        xl: 28,
        paragraph_after: 10,
        heading_before: 16,
        heading_after: 8
      },
      radii: %{sm: 4, md: 8, lg: 12, card: 8, badge: 8, pill: 999},
      table: [
        line_width: 0.5,
        header_fill_color: Color.rgb255(240, 253, 250),
        header_color: Color.rgb255(15, 23, 42)
      ],
      chart_palette: [
        Color.rgb255(13, 148, 136),
        Color.rgb255(16, 185, 129),
        Color.rgb255(14, 165, 233),
        Color.rgb255(245, 158, 11),
        Color.rgb255(99, 102, 241)
      ],
      page: [size: :a4, margins: 48]
    }
  end

  defp build_preset(:dark) do
    %__MODULE__{
      name: :dark,
      colors: %{
        primary: Color.rgb255(45, 212, 191),
        secondary: Color.rgb255(251, 191, 36),
        text: Color.rgb255(241, 245, 249),
        muted: Color.rgb255(148, 163, 184),
        heading: Color.white(),
        surface: Color.rgb255(30, 41, 59),
        surface_alt: Color.rgb255(51, 65, 85),
        background: Color.rgb255(15, 23, 42),
        border: Color.rgb255(71, 85, 105),
        info: Color.rgb255(56, 189, 248),
        info_bg: Color.rgb255(12, 74, 110),
        success: Color.rgb255(52, 211, 153),
        success_bg: Color.rgb255(6, 78, 59),
        warning: Color.rgb255(251, 191, 36),
        warning_bg: Color.rgb255(120, 53, 15),
        danger: Color.rgb255(248, 113, 113),
        danger_bg: Color.rgb255(127, 29, 29),
        neutral: Color.rgb255(203, 213, 225),
        neutral_bg: Color.rgb255(51, 65, 85)
      },
      typography: %{
        body_font: :helvetica,
        heading_font: :helvetica_bold,
        mono_font: :courier,
        body_size: 10,
        line_height: 1.45,
        heading_line_height: 1.25,
        heading_sizes: default_heading_sizes()
      },
      spacing: %{
        xs: 4,
        sm: 8,
        md: 12,
        lg: 16,
        xl: 24,
        paragraph_after: 8,
        heading_before: 14,
        heading_after: 6
      },
      radii: %{sm: 3, md: 6, lg: 10, card: 6, badge: 6, pill: 999},
      table: [
        line_width: 0.5,
        header_fill_color: Color.rgb255(51, 65, 85),
        header_color: Color.white(),
        body_fill_color: Color.rgb255(15, 23, 42),
        stripe_fill_color: Color.rgb255(30, 41, 59),
        color: Color.rgb255(241, 245, 249)
      ],
      chart_palette: [
        Color.rgb255(45, 212, 191),
        Color.rgb255(251, 191, 36),
        Color.rgb255(56, 189, 248),
        Color.rgb255(167, 139, 250),
        Color.rgb255(248, 113, 113)
      ],
      page: [size: :a4, margins: 48, background_color: Color.rgb255(15, 23, 42)]
    }
  end
end
