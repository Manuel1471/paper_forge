defmodule PaperForge.Graphics.Path do
  @moduledoc """
  Builds PDF path commands from move, line, cubic curve, and close operations.
  """

  alias PaperForge.Graphics
  alias PaperForge.Serializer

  @type segment ::
          {:move_to, number(), number()}
          | {:line_to, number(), number()}
          | {:curve_to, number(), number(), number(), number(), number(), number()}
          | {:rectangle, number(), number(), number(), number()}
          | :close

  @kappa 0.5522847498

  @type corner_radii :: number() | {number(), number(), number(), number()}

  @spec command([segment()], keyword()) :: iodata()
  def command([{:curve_to, a, b, c, d, e, f}], clip_only: true) do
    [
      "q\n",
      number(a),
      " ",
      number(b),
      " ",
      number(c),
      " ",
      number(d),
      " ",
      number(e),
      " ",
      number(f),
      " cm\n"
    ]
  end

  def command(segments, clip_only: true), do: ["q\n", Enum.map(segments, &segment/1), "W n\n"]

  def command(segments, options) when is_list(segments) and is_list(options) do
    fill? = Keyword.get(options, :fill, false)
    stroke? = Keyword.get(options, :stroke, true)

    [
      "q\n",
      maybe_clip(Keyword.get(options, :clip_path)),
      if(fill?,
        do: [
          Graphics.fill_color(Keyword.get(options, :fill_color, PaperForge.Color.black())),
          "\n"
        ],
        else: []
      ),
      if(stroke?,
        do: [
          Graphics.stroke_color(Keyword.get(options, :stroke_color, PaperForge.Color.black())),
          "\n",
          Serializer.encode(Keyword.get(options, :line_width, 1)),
          " w\n"
        ],
        else: []
      ),
      Enum.map(segments, &segment/1),
      paint_operator(fill?, stroke?, Keyword.get(options, :fill_rule, :nonzero)),
      "\nQ"
    ]
  end

  @doc """
  Builds path segments for a rounded rectangle in top-left coordinates.

  Accepts either a single uniform radius or a `{top_left, top_right, bottom_right, bottom_left}`
  tuple of non-negative radii.
  """
  @spec rounded_rect(number(), number(), number(), number(), corner_radii()) :: [segment()]
  def rounded_rect(x, y, w, h, radius) when is_number(radius) do
    r = min(max(radius, 0), min(w, h) / 2)
    k = r * @kappa

    [
      {:move_to, x + r, y},
      {:line_to, x + w - r, y},
      {:curve_to, x + w - r + k, y, x + w, y + r - k, x + w, y + r},
      {:line_to, x + w, y + h - r},
      {:curve_to, x + w, y + h - r + k, x + w - r + k, y + h, x + w - r, y + h},
      {:line_to, x + r, y + h},
      {:curve_to, x + r - k, y + h, x, y + h - r + k, x, y + h - r},
      {:line_to, x, y + r},
      {:curve_to, x, y + r - k, x + r - k, y, x + r, y},
      :close
    ]
  end

  def rounded_rect(x, y, w, h, {tl, tr, br, bl})
      when is_number(tl) and is_number(tr) and is_number(br) and is_number(bl) do
    {rtl, rtr, rbr, rbl} = clamp_corner_radii(w, h, {tl, tr, br, bl})

    [
      {:move_to, x + rtl, y},
      {:line_to, x + w - rtr, y}
    ]
    |> maybe_corner_tr(x + w, y, rtr)
    |> Kernel.++([{:line_to, x + w, y + h - rbr}])
    |> maybe_corner_br(x + w, y + h, rbr)
    |> Kernel.++([{:line_to, x + rbl, y + h}])
    |> maybe_corner_bl(x, y + h, rbl)
    |> Kernel.++([{:line_to, x, y + rtl}])
    |> maybe_corner_tl(x, y, rtl)
    |> Kernel.++([:close])
  end

  defp clamp_corner_radii(w, h, {tl, tr, br, bl}) do
    tl = max(tl, 0)
    tr = max(tr, 0)
    br = max(br, 0)
    bl = max(bl, 0)

    scale =
      1.0
      |> min_radius_scale(w, tl + tr)
      |> min_radius_scale(w, bl + br)
      |> min_radius_scale(h, tl + bl)
      |> min_radius_scale(h, tr + br)

    {tl * scale, tr * scale, br * scale, bl * scale}
  end

  defp min_radius_scale(scale, limit, sum) when sum > 0 and limit >= 0,
    do: min(scale, limit / sum)

  defp min_radius_scale(scale, _limit, _sum), do: scale

  defp maybe_corner_tr(segs, _rx, _ty, r) when r <= 0, do: segs

  defp maybe_corner_tr(segs, rx, ty, r) do
    k = r * @kappa
    segs ++ [{:curve_to, rx - r + k, ty, rx, ty + r - k, rx, ty + r}]
  end

  defp maybe_corner_br(segs, _rx, _by, r) when r <= 0, do: segs

  defp maybe_corner_br(segs, rx, by, r) do
    k = r * @kappa
    segs ++ [{:curve_to, rx, by - r + k, rx - r + k, by, rx - r, by}]
  end

  defp maybe_corner_bl(segs, _lx, _by, r) when r <= 0, do: segs

  defp maybe_corner_bl(segs, lx, by, r) do
    k = r * @kappa
    segs ++ [{:curve_to, lx + r - k, by, lx, by - r + k, lx, by - r}]
  end

  defp maybe_corner_tl(segs, _lx, _ty, r) when r <= 0, do: segs

  defp maybe_corner_tl(segs, lx, ty, r) do
    k = r * @kappa
    segs ++ [{:curve_to, lx, ty + r - k, lx + r - k, ty, lx + r, ty}]
  end

  defp maybe_clip(nil), do: []

  defp maybe_clip(segments) do
    [Enum.map(segments, &segment/1), "W n\n"]
  end

  defp segment({:move_to, x, y}), do: [number(x), " ", number(y), " m\n"]
  defp segment({:line_to, x, y}), do: [number(x), " ", number(y), " l\n"]

  defp segment({:curve_to, x1, y1, x2, y2, x3, y3}),
    do: [
      number(x1),
      " ",
      number(y1),
      " ",
      number(x2),
      " ",
      number(y2),
      " ",
      number(x3),
      " ",
      number(y3),
      " c\n"
    ]

  defp segment({:rectangle, x, y, width, height}),
    do: [number(x), " ", number(y), " ", number(width), " ", number(height), " re\n"]

  defp segment(:close), do: "h\n"

  defp paint_operator(true, true, :evenodd), do: "B*"
  defp paint_operator(true, false, :evenodd), do: "f*"
  defp paint_operator(true, true, _rule), do: "B"
  defp paint_operator(true, false, _rule), do: "f"
  defp paint_operator(false, true, _rule), do: "S"
  defp paint_operator(false, false, _rule), do: "n"

  defp number(value), do: Serializer.encode(value)
end
