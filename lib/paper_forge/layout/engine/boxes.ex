defmodule PaperForge.Layout.Engine.Boxes do
  @moduledoc false

  alias PaperForge.Layout.Engine.Flow
  alias PaperForge.Layout.Engine.Renderer
  alias PaperForge.Layout.Visual
  alias PaperForge.Page
  alias PaperForge.PageContext

  def measure_fragment(blocks, width, document) do
    blocks = Enum.map(blocks, &local_block!(&1, width))
    pages = Flow.paginate(blocks, [size: {width, 1_000_000}, margins: 0], document, [])

    placements =
      case pages do
        [] -> []
        [page] -> page.placements
        _ -> raise ArgumentError, "visual children cannot contain page breaks"
      end

    height = placements |> Enum.map(&(&1.y + &1.height)) |> Enum.max(fn -> 0 end)
    {placements, height}
  end

  def render_fragment(page, placements, x, y, width, document) do
    margins = page.margins
    local = %{page | margins: %{margins | left: x, right: page.width - x - width}}

    shifted =
      Enum.map(placements, fn placement ->
        %{placement | x: placement.x + x, y: placement.y + y}
      end)

    rendered = Renderer.render_placements(local, shifted, %PageContext{}, document)
    %{rendered | margins: margins}
  end

  def place_visual(block, state) do
    if block.content in [:box, :column] and Keyword.get(block.options, :breakable, false) do
      place_breakable_visual(block, state)
    else
      place_unbreakable_visual(block, state)
    end
  end

  defp local_block!(block, width) do
    forbidden = [
      :page_break,
      :section,
      :footnote,
      :endnotes,
      :table_of_contents,
      :reference
    ]

    opts = block.options

    absolute? = Enum.any?([:x, :y], &Keyword.has_key?(opts, &1))

    page_break? =
      Enum.any?([:page_break_before, :page_break_after], &Keyword.get(opts, &1, false))

    if block.type in forbidden or absolute? or page_break? do
      raise ArgumentError,
            "visual children use local flow coordinates; page navigation and absolute x/y are unsupported"
    end

    validate_local_width!(Keyword.get(opts, :width, width), width)

    %{
      block
      | options: Keyword.drop(opts, [:layout_options, :section]),
        children: Enum.map(block.children, &local_block!(&1, width))
    }
  end

  defp validate_local_width!(:content, _width), do: :ok
  defp validate_local_width!(:intrinsic, _width), do: :ok
  defp validate_local_width!(:fill, _width), do: :ok

  defp validate_local_width!({:percent, pct}, _width)
       when is_number(pct) and pct > 0 and pct <= 100,
       do: :ok

  defp validate_local_width!({:calc, pct, offset}, _width)
       when is_number(pct) and is_number(offset),
       do: :ok

  defp validate_local_width!(value, width)
       when is_number(value) and value > 0 and value <= width,
       do: :ok

  defp validate_local_width!(_value, _width),
    do: raise(ArgumentError, "child width exceeds its visual cell")

  defp place_unbreakable_visual(block, state) do
    state = Flow.maybe_page_break_before(block, state)
    plan = Visual.measure(block, Page.content_width(state.page), state.document)

    before =
      Keyword.get(block.options, :space_before, 0) + Keyword.get(block.options, :margin_top, 0)

    after_space =
      Keyword.get(block.options, :space_after, 12) + Keyword.get(block.options, :margin_bottom, 0)

    state
    |> then(&place_measured_visual(block, plan, before, after_space, &1))
    |> then(&Flow.maybe_page_break_after(block, &1))
  end

  defp place_measured_visual(block, plan, before, after_space, state) do
    height = before + plan.height + after_space
    Flow.ensure_fits_empty_page!(block, height, state)
    state = Flow.fit_on_page(block, height, state)

    offset =
      case Keyword.get(block.options, :align, :left) do
        :left -> 0
        :center -> (Page.content_width(state.page) - plan.width) / 2
        :right -> Page.content_width(state.page) - plan.width
      end

    if Keyword.has_key?(block.options, :y),
      do: raise(ArgumentError, "use overlay offsets instead of absolute visual y")

    left = Keyword.get(block.options, :x, Page.content_left(state.page) + offset)

    if left < Page.content_left(state.page) or
         left + plan.width >
           Page.content_left(state.page) + Page.content_width(state.page) + 0.001,
       do: raise(ArgumentError, "visual x exceeds page bounds")

    block = %{
      block
      | options:
          block.options
          |> Keyword.put(:width, plan.width)
          |> Keyword.put_new(:x, Page.content_left(state.page) + offset)
    }

    Flow.add_fragment(%{state | cursor_y: state.cursor_y + before}, %{
      id: block.id,
      type: :visual,
      block: block,
      y: state.cursor_y + before,
      height: height - before,
      plan: plan
    })
  end

  defp place_breakable_visual(block, state) do
    state = Flow.maybe_page_break_before(block, state)
    plan = Visual.measure(block, Page.content_width(state.page), state.document)

    before =
      Keyword.get(block.options, :space_before, 0) + Keyword.get(block.options, :margin_top, 0)

    after_space =
      Keyword.get(block.options, :space_after, 12) + Keyword.get(block.options, :margin_bottom, 0)

    height = before + plan.height + after_space

    if height <= Flow.available_height(state) or block.children == [] do
      state
      |> then(&place_measured_visual(block, plan, before, after_space, &1))
      |> then(&Flow.maybe_page_break_after(block, &1))
    else
      {pad_top, pad_right, pad_bottom, pad_left} = plan.padding_sides
      inner_width = plan.width - pad_left - pad_right

      child_pairs =
        Enum.map(block.children, fn child ->
          {_placements, child_height} = measure_fragment([child], inner_width, state.document)
          {child, child_height}
        end)

      spec = %{
        block: block,
        pad_y: pad_top + pad_bottom,
        gap: Keyword.get(plan.options, :gap, 12),
        before: before,
        after_space: after_space
      }

      place_breakable_slices(child_pairs, spec, true, 1, state)
    end
  end

  defp place_breakable_slices([], _spec, _first?, _part, state), do: state

  defp place_breakable_slices(child_pairs, spec, first?, part, state) do
    slice_before = if first?, do: spec.before, else: 0
    avail = Flow.available_height(state) - slice_before

    case take_breakable_slice(child_pairs, avail, spec.pad_y, spec.gap) do
      {[], [{_first_child, first_height} | _]} ->
        if Flow.current_page_has_content?(state) do
          place_breakable_slices(child_pairs, spec, first?, part, Flow.next_page(state))
        else
          Flow.ensure_fits_empty_page!(
            spec.block,
            slice_before + spec.pad_y + first_height,
            state
          )
        end

      {taken, rest} ->
        last? = rest == []
        slice_after = if last?, do: spec.after_space, else: 0
        slice_block = build_breakable_slice_block(spec.block, taken, part, first?, last?)
        slice_plan = Visual.measure(slice_block, Page.content_width(state.page), state.document)
        state = place_measured_visual(slice_block, slice_plan, slice_before, slice_after, state)

        if last? do
          Flow.maybe_page_break_after(spec.block, state)
        else
          place_breakable_slices(rest, spec, false, part + 1, Flow.next_page(state))
        end
    end
  end

  defp build_breakable_slice_block(block, children, part, first?, last?) do
    options =
      block.options
      |> Keyword.drop([:height, :breakable, :page_break_before])
      |> maybe_zero_before_spacing(first?)
      |> maybe_zero_after_spacing(last?)

    slice_id = if part == 1, do: block.id, else: "#{block.id}-part-#{part}"
    %{block | id: slice_id, children: children, options: options}
  end

  defp maybe_zero_before_spacing(options, true), do: options

  defp maybe_zero_before_spacing(options, false) do
    options
    |> Keyword.put(:space_before, 0)
    |> Keyword.put(:margin_top, 0)
  end

  defp maybe_zero_after_spacing(options, true), do: options

  defp maybe_zero_after_spacing(options, false) do
    options
    |> Keyword.put(:space_after, 0)
    |> Keyword.put(:margin_bottom, 0)
    |> Keyword.put(:page_break_after, false)
  end

  defp take_breakable_slice(child_pairs, avail, pad_y, gap) do
    do_take_breakable_slice(child_pairs, avail - pad_y, gap, 0, [])
  end

  defp do_take_breakable_slice([], _budget, _gap, _used, acc) do
    {Enum.reverse(acc), []}
  end

  defp do_take_breakable_slice([{child, h} | rest] = pairs, budget, gap, used, acc) do
    step = if acc == [], do: h, else: gap + h

    if used + step <= budget + 0.001 do
      do_take_breakable_slice(rest, budget, gap, used + step, [child | acc])
    else
      {Enum.reverse(acc), pairs}
    end
  end
end
