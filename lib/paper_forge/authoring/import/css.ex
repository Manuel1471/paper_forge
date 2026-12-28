defmodule PaperForge.Import.CSS do
  @moduledoc """
  Validated CSS engine used by the HTML importer.

  Supports full CSS selectors (element, `.class`, `#id`, compound, attribute
  selectors, combinators ` `, `>`, `+`, `~`, pseudo-classes `:first-child`,
  `:last-child`, `:only-child`, `:nth-child()`, `:empty`, `:not()`,
  pseudo-elements `::before` / `::after`, `:root`, comma-separated lists),
  `!important` cascade layers, CSS specificity ordering, `@media` print/all
  unwrapping, `@page` rules with margin boxes (`@top-left`, etc.), `@font-face`,
  CSS custom properties (`--var`) with `var(--name, fallback)` resolution,
  `calc()`, modern Flexbox and Grid declarations, gradients, shadows, per-side
  padding and borders, colors (`#RGB`, `#RRGGBB`, `rgb()`, `rgba()`, `hsl()`,
  `hsla()`, and named colors), and page-break controls without dynamic atom
  creation.
  """

  alias PaperForge.Color
  alias PaperForge.Import.CSS.Cascade
  alias PaperForge.Import.CSS.Colors
  alias PaperForge.Import.CSS.Layout
  alias PaperForge.Import.CSS.PageRules
  alias PaperForge.Import.CSS.Properties
  alias PaperForge.Import.CSS.Values

  @css_cache_table :paper_forge_css_cache
  @css_cache_max_entries 256

  @doc false
  @spec non_visual_web_properties() :: [binary()]
  defdelegate non_visual_web_properties(), to: Properties

  @doc "Parses a CSS stylesheet binary into structured rule entries."
  @spec parse(binary(), keyword()) :: {:ok, list()} | {:error, term()}
  defdelegate parse(source, options \\ []), to: Cascade

  @doc false
  @spec parse_and_index_cached(binary(), keyword()) ::
          {:ok, map(), keyword()} | {:error, term()}
  def parse_and_index_cached(css, options \\ []) when is_binary(css) do
    strict? = Keyword.get(options, :strict, true)
    px_ratio = Values.extract_px_ratio(options)
    table = ensure_css_cache_table()
    key = {:erlang.phash2({css, strict?, px_ratio}), byte_size(css)}
    css_hash = :crypto.hash(:sha256, css)

    case lookup_css_cache(table, key, css_hash, strict?, px_ratio) do
      {:hit, indexed, page_opts} ->
        {:ok, indexed, page_opts}

      :miss ->
        parse_and_cache(table, key, css_hash, css, strict?, px_ratio, options)
    end
  end

  defp lookup_css_cache(table, key, css_hash, strict?, px_ratio) do
    case :ets.lookup(table, key) do
      [{^key, ^css_hash, ^strict?, ^px_ratio, indexed, page_opts}] -> {:hit, indexed, page_opts}
      _ -> :miss
    end
  rescue
    ArgumentError -> :miss
  end

  defp parse_and_cache(table, key, css_hash, css, strict?, px_ratio, options) do
    case parse(css, options) do
      {:ok, rules} ->
        indexed = index_rules(rules)
        page_opts = page_options(rules, css_px_ratio: px_ratio)
        maybe_insert_css_cache(table, {key, css_hash, strict?, px_ratio, indexed, page_opts})
        {:ok, indexed, page_opts}

      error ->
        error
    end
  end

  defp maybe_insert_css_cache(table, entry) do
    if :ets.info(table, :size) >= @css_cache_max_entries do
      :ets.delete_all_objects(table)
    end

    :ets.insert(table, entry)
    :ok
  rescue
    ArgumentError -> :ok
  end

  defp ensure_css_cache_table do
    case :ets.whereis(@css_cache_table) do
      :undefined -> create_css_cache_table()
      _ref -> @css_cache_table
    end
  end

  defp create_css_cache_table do
    :ets.new(@css_cache_table, [
      :named_table,
      :public,
      :set,
      {:read_concurrency, true}
    ])
  rescue
    ArgumentError -> @css_cache_table
  end

  @doc "Parses an inline CSS declaration list into a normalized property map."
  @spec declarations(binary(), boolean()) :: {:ok, map()} | {:error, term()}
  defdelegate declarations(source, strict? \\ true), to: Cascade

  @doc "Extracts custom properties (`--*`) defined on `:root` rules."
  @spec root_variables(list()) :: map()
  defdelegate root_variables(rules), to: Cascade

  @doc """
  Extracts `PaperForge` page options (`:size`, `:orientation`, `:margins`,
  optional `:page_margins_boxes`, optional `:page_variants`, and optional
  `:font_faces`) from `@page` and `@font-face` rules.
  """
  @spec page_options(list(), keyword()) :: keyword()
  defdelegate page_options(rules, options \\ []), to: PageRules

  @doc false
  @spec index_rules(list()) :: map()
  defdelegate index_rules(rules), to: Cascade

  @doc "Computes cascaded styles for an HTML node from parsed or indexed rules."
  @spec styles_for(map(), list() | map(), map()) :: map()
  defdelegate styles_for(node, rules_or_index, inherited \\ %{}), to: Cascade

  @doc """
  Resolves styles for a `::before` or `::after` pseudo-element on `node`.

  Returns the resolved styles map (with quotes stripped from `"content"`)
  when at least one matching pseudo-element rule exists, or `nil` otherwise.
  """
  @spec pseudo_styles_for(map(), :before | :after, list() | map(), map()) :: map() | nil
  defdelegate pseudo_styles_for(node, pseudo, rules_or_index, inherited \\ %{}), to: Cascade

  @doc false
  @spec parse_counter_ops(binary() | nil, integer()) :: [{binary(), integer()}]
  defdelegate parse_counter_ops(value, default_num), to: Values

  @doc false
  @spec contains_counter_expr?(binary()) :: boolean()
  defdelegate contains_counter_expr?(value), to: Values

  @doc false
  @spec resolve_content(binary() | nil, map()) :: binary()
  defdelegate resolve_content(value, counters \\ %{}), to: Values

  @doc "Converts resolved CSS styles into `PaperForge` flow element options."
  @spec to_options(map(), keyword()) :: keyword()
  defdelegate to_options(styles, options \\ []), to: Properties

  @doc false
  @spec inline_options(map(), keyword()) :: keyword()
  defdelegate inline_options(styles, options \\ []), to: Properties

  @doc false
  @spec vertical_margins(map(), keyword()) :: {float() | nil, float() | nil}
  defdelegate vertical_margins(styles, options \\ []), to: Properties

  @doc "Converts resolved CSS styles into `PaperForge.Flow.box/2` container options."
  @spec to_box_options(map(), keyword()) :: keyword()
  defdelegate to_box_options(styles, options \\ []), to: Properties

  @doc "Parses `grid-template-columns` into `{column_count, column_widths | nil}`."
  @spec parse_grid_columns(binary() | nil, keyword()) :: {pos_integer(), list() | nil}
  defdelegate parse_grid_columns(value, options \\ []), to: Layout

  @doc "Parses a child's width or flex specification for parent row `column_widths`."
  @spec child_column_width(map(), keyword()) :: term()
  defdelegate child_column_width(styles, options \\ []), to: Layout

  @doc false
  @spec parse_table_col_width(binary() | nil, keyword()) :: {:percent, float()} | float() | nil
  defdelegate parse_table_col_width(value, options \\ []), to: Layout

  @doc "Returns `true` when styles contain visual box properties."
  @spec has_box_styling?(map()) :: boolean()
  defdelegate has_box_styling?(styles), to: Properties

  @doc """
  Parses a CSS color string (`#RGB`, `#RRGGBB`, `rgb()`, `rgba()`, `hsl()`,
  `hsla()`, or named color).
  """
  @spec parse_color(binary() | nil) :: Color.t() | nil
  defdelegate parse_color(value), to: Colors

  @doc """
  Parses a CSS length string (`px`, `pt`, `in`, `cm`, `mm`, `em`, `rem`,
  `calc(...)`, or `0`).

  The optional second argument may be a numeric `base_font_size` (default `10.0`)
  or a keyword list with `:base_font_size` and `:css_px_ratio` (default `0.75`
  for exact W3C 96 DPI `px -> pt` conversion; pass `1.0` for 1:1 scaling).
  """
  @spec parse_length(binary() | nil, number() | keyword()) :: float() | nil
  defdelegate parse_length(value, opts_or_base \\ 10.0), to: Values

  @doc "Parses a CSS border shorthand such as `1px solid #e2e8f0`."
  @spec parse_border_shorthand(binary() | nil, keyword()) :: map()
  defdelegate parse_border_shorthand(value, options \\ []), to: Properties

  @doc false
  @spec selector_styles(list() | map(), [binary()]) :: map()
  defdelegate selector_styles(rules_or_index, selectors), to: Cascade

  @doc false
  @spec table_options(map(), map(), map(), map(), keyword()) :: keyword()
  defdelegate table_options(table, header, cell, stripe, options \\ []), to: Properties
end
