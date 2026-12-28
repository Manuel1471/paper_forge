defmodule PaperForge.PageCompiler do
  @moduledoc """
  Compiles `PaperForge.Page` drawing operations into PDF page content.

  The compiler owns the transition from high-level page operations to
  low-level PDF commands, including coordinate transforms, font/image
  registration, and page resource collection.
  """

  alias PaperForge.Color
  alias PaperForge.Coordinates
  alias PaperForge.Document
  alias PaperForge.Font
  alias PaperForge.FontRegistry
  alias PaperForge.Fonts.Builtin
  alias PaperForge.Fonts.WinAnsi
  alias PaperForge.Graphics.Circle
  alias PaperForge.Graphics.Image, as: ImageGraphics
  alias PaperForge.Graphics.Line
  alias PaperForge.Graphics.Path
  alias PaperForge.Graphics.Rectangle
  alias PaperForge.Graphics.Text
  alias PaperForge.Graphics.TextBox
  alias PaperForge.Image
  alias PaperForge.Images.JPEG
  alias PaperForge.Images.PNG
  alias PaperForge.Images.WebP
  alias PaperForge.Page
  alias PaperForge.PageResources
  alias PaperForge.Serializer

  @default_color Color.black()
  @default_text_size 12
  @default_text_alignment :left
  @default_text_direction :ltr

  @win_ansi_fonts [
    :helvetica,
    :helvetica_bold,
    :helvetica_oblique,
    :helvetica_bold_oblique,
    :times_roman,
    :times_bold,
    :times_italic,
    :times_bold_italic,
    :courier,
    :courier_bold,
    :courier_oblique,
    :courier_bold_oblique
  ]

  @empty_text_options {
    :missing,
    :missing,
    :missing,
    :missing,
    :missing,
    :missing,
    :missing,
    :missing,
    :missing,
    :missing,
    :missing
  }

  @empty_text_box_options {
    :missing,
    :missing,
    :missing,
    :missing,
    :missing,
    :missing,
    :missing,
    :missing,
    :missing,
    :missing,
    :missing,
    :missing,
    :missing,
    :missing
  }

  @doc """
  Compiles a page into `{document, content, resources}`.

  Fonts and images used by the page are registered in the returned
  document. Content is returned as an uncompressed binary so the caller
  can decide which stream filters to apply.
  """
  @spec compile(Page.t(), Document.t()) ::
          {Document.t(), binary(), PageResources.t()}
  def compile(%Page{} = page, %Document{} = document) do
    {document, content, resources, _annotations, _navigation} =
      compile_for_document(page, document)

    {document, content, resources}
  end

  @doc false
  @spec compile_for_document(Page.t(), Document.t()) ::
          {Document.t(), binary(), PageResources.t(), [Page.operation()], [Page.operation()]}
  def compile_for_document(%Page{} = page, %Document{} = document) do
    fast_ctx = {simple_font_document?(document), %{}, %{}, nil, nil}

    {document, commands, resources, annotations, navigation} =
      compile_ops_loop(
        Enum.reverse(page.operations),
        page,
        document,
        PageResources.new(),
        %{},
        fast_ctx,
        [],
        {[], []}
      )

    {
      document,
      IO.iodata_to_binary(commands),
      resources,
      annotations,
      navigation
    }
  end

  @doc """
  Compiles page content without document-backed resources.

  This is retained for compatibility with `PaperForge.Page.content/1`.
  Image operations are intentionally rejected because image XObjects
  must be registered in a document.
  """
  @spec compile_content(Page.t()) :: binary()
  def compile_content(%Page{} = page) do
    ordered_ops = Enum.reverse(page.operations)

    font_resources =
      Enum.reduce(
        ordered_ops,
        %{},
        fn
          {:text, _text, options}, resources ->
            put_local_font_resource(
              resources,
              Keyword.get(options, :font, :helvetica)
            )

          {:text_box, _text, options}, resources ->
            put_local_font_resource(
              resources,
              Keyword.get(options, :font, :helvetica)
            )

          {:text_lines_fast, _lines, _x, _y, _lh, font_key, _size, _color, _align, _w},
          resources ->
            put_local_font_resource(resources, font_key)

          _operation, resources ->
            resources
        end
      )

    ordered_ops
    |> Enum.map(
      &compile_local_operation(
        page,
        &1,
        font_resources
      )
    )
    |> Enum.intersperse("\n")
    |> IO.iodata_to_binary()
  end

  defp compile_ops_loop(
         [],
         _page,
         document,
         resources,
         _font_cache,
         _fast_ctx,
         rev_cmds,
         {rev_annots, rev_navs}
       ) do
    {
      document,
      Enum.reverse(rev_cmds),
      resources,
      Enum.reverse(rev_annots),
      Enum.reverse(rev_navs)
    }
  end

  defp compile_ops_loop(
         [
           {:text_box, _text,
            [
              {:x, x},
              {:y, y},
              {:width, width},
              {:height, height},
              {:prewrapped_lines, [single_line]},
              {:font, font_key},
              {:size, size},
              {:line_height, line_height},
              {:color, %Color{space: :gray, components: [0]}},
              {:align, align}
            ]} = op
           | rest
         ],
         page,
         document,
         resources,
         font_cache,
         {true, _, _, _, _} = fast_ctx,
         rev_cmds,
         side_acc
       )
       when is_binary(single_line) and font_key in @win_ansi_fonts and
              align in [:left, :justify] do
    if valid_fast_cell_metrics?(x, y, width, height, size, line_height) do
      {document, cmd, resources, font_cache, next_fast_ctx} =
        compile_fast_cell_text(page, document, resources, font_cache, fast_ctx, op)

      compile_ops_loop(
        rest,
        page,
        document,
        resources,
        font_cache,
        next_fast_ctx,
        [cmd | rev_cmds],
        side_acc
      )
    else
      {updated_document, command, updated_resources, updated_font_cache} =
        compile_operation(page, document, resources, font_cache, op)

      compile_ops_loop(
        rest,
        page,
        updated_document,
        updated_resources,
        updated_font_cache,
        fast_ctx,
        [[command, "\n"] | rev_cmds],
        side_acc
      )
    end
  end

  defp compile_ops_loop(
         [{type, _, _} = op | rest],
         page,
         document,
         resources,
         font_cache,
         fast_ctx,
         rev_cmds,
         {rev_annots, rev_navs}
       )
       when type in [:link, :link_to, :note, :highlight, :annotation] do
    compile_ops_loop(
      rest,
      page,
      document,
      resources,
      font_cache,
      fast_ctx,
      ["\n" | rev_cmds],
      {[op | rev_annots], rev_navs}
    )
  end

  defp compile_ops_loop(
         [{type, _, _} = op | rest],
         page,
         document,
         resources,
         font_cache,
         fast_ctx,
         rev_cmds,
         {rev_annots, rev_navs}
       )
       when type in [:destination, :bookmark] do
    compile_ops_loop(
      rest,
      page,
      document,
      resources,
      font_cache,
      fast_ctx,
      ["\n" | rev_cmds],
      {rev_annots, [op | rev_navs]}
    )
  end

  defp compile_ops_loop(
         [op | rest],
         page,
         document,
         resources,
         font_cache,
         fast_ctx,
         rev_cmds,
         side_acc
       ) do
    {updated_document, command, updated_resources, updated_font_cache} =
      compile_operation(page, document, resources, font_cache, op)

    compile_ops_loop(
      rest,
      page,
      updated_document,
      updated_resources,
      updated_font_cache,
      fast_ctx,
      [[command, "\n"] | rev_cmds],
      side_acc
    )
  end

  defp valid_fast_cell_metrics?(x, y, width, height, size, line_height) do
    valid_fast_metrics?(x, y, width, size, line_height) and
      (is_nil(height) or (is_number(height) and height >= line_height))
  end

  defp compile_fast_cell_text(
         page,
         document,
         resources,
         font_cache,
         {true, x_cache, prefix_cache, last_y, last_y_str},
         {:text_box, _text,
          [
            {:x, x},
            {:y, y},
            {:width, _width},
            {:height, _height},
            {:prewrapped_lines, [single_line]},
            {:font, font_key},
            {:size, size},
            {:line_height, _line_height},
            {:color, _color},
            {:align, _align}
          ]}
       ) do
    {document, _font, resource_name, resources, font_cache} =
      resolve_cached_font(document, resources, font_cache, font_key, single_line)

    {prefix, prefix_cache} = fetch_fast_text_prefix(prefix_cache, resource_name, size)
    {x_str, x_cache} = fetch_fast_num(x_cache, x)

    {y_str, next_last_y, next_last_y_str} =
      if y == last_y do
        {last_y_str, last_y, last_y_str}
      else
        encoded_y = encode_fast_num(Coordinates.point_y(page.height, y, page.origin))
        {encoded_y, y, encoded_y}
      end

    cmd =
      if Text.plain_pdf_ascii?(single_line) do
        [prefix, x_str, " ", y_str, " Tm\n(", single_line, ") Tj\nET\nQ\n"]
      else
        encoded_text =
          single_line
          |> WinAnsi.encode!(font_key)
          |> Serializer.encode()

        [prefix, x_str, " ", y_str, " Tm\n", encoded_text, " Tj\nET\nQ\n"]
      end

    {document, cmd, resources, font_cache,
     {true, x_cache, prefix_cache, next_last_y, next_last_y_str}}
  end

  defp fetch_fast_text_prefix(cache, resource_name, size) do
    key = {resource_name, size}

    case cache do
      %{^key => prefix} ->
        {prefix, cache}

      _ ->
        prefix =
          IO.iodata_to_binary([
            "q\n0 g\nBT\n/",
            resource_name,
            " ",
            encode_fast_num(size),
            " Tf\n1 0 0 1 "
          ])

        {prefix, Map.put(cache, key, prefix)}
    end
  end

  defp fetch_fast_num(cache, value) do
    case cache do
      %{^value => encoded} ->
        {encoded, cache}

      _ ->
        encoded = encode_fast_num(value)
        {encoded, Map.put(cache, value, encoded)}
    end
  end

  defp encode_fast_num(value) when is_integer(value), do: Integer.to_string(value)
  defp encode_fast_num(value) when is_float(value), do: Serializer.encode_float(value)

  defp compile_operation(
         page,
         document,
         resources,
         font_cache,
         {:text_box, text,
          [
            {:x, x},
            {:y, y},
            {:width, width},
            {:height, height},
            {:prewrapped_lines, [single_line]},
            {:font, font_key},
            {:size, size},
            {:line_height, line_height},
            {:color, color},
            {:align, align}
          ] = options}
       )
       when is_binary(single_line) and is_atom(font_key) and not is_nil(font_key) do
    if valid_fast_cell_single?(document, {x, y, width, height, size, line_height}, align) do
      {document, font, resource_name, resources, font_cache} =
        resolve_cached_font(document, resources, font_cache, font_key, single_line)

      pdf_y = Coordinates.point_y(page.height, y, page.origin)
      resolved_align = if align == :justify, do: :left, else: align

      command =
        Text.command_direct(
          single_line,
          x,
          pdf_y,
          {font_key, font, resource_name},
          size,
          color,
          {width, resolved_align, :ltr}
        )

      {document, command, resources, font_cache}
    else
      compile_general_text_box(page, document, resources, font_cache, text, options)
    end
  end

  defp compile_operation(
         page,
         document,
         resources,
         font_cache,
         {:text_box, text,
          [
            {:x, x},
            {:y, y},
            {:width, width},
            {:height, height},
            {:prewrapped_lines, lines},
            {:font, font_key},
            {:size, size},
            {:line_height, line_height},
            {:color, color},
            {:align, align}
          ] = options}
       )
       when is_list(lines) and lines != [] and is_atom(font_key) and not is_nil(font_key) do
    if valid_fast_cell_multi?(document, {x, y, width, height, size, line_height}, align, lines) do
      {document, font, resource_name, resources, font_cache} =
        resolve_cached_font(document, resources, font_cache, font_key, text)

      command =
        compile_direct_lines(
          page,
          lines,
          {x, y, line_height, width},
          {font_key, font, resource_name},
          size,
          color,
          align
        )

      {document, command, resources, font_cache}
    else
      compile_general_text_box(page, document, resources, font_cache, text, options)
    end
  end

  defp compile_operation(
         page,
         document,
         resources,
         font_cache,
         {:text_box, text,
          [
            {:x, x},
            {:y, y},
            {:width, width},
            {:font, font},
            {:size, size},
            {:line_height, line_height},
            {:align, align},
            {:color, color},
            {:weight, weight},
            {:style, style},
            {:prewrapped_lines, lines}
          ] = options}
       )
       when is_list(lines) and lines != [] and is_atom(font) and not is_nil(font) do
    if valid_fast_paragraph?(document, {x, y, width, size, line_height}, align, lines) do
      font_key = resolve_builtin_font_variant(font, weight, style)

      {document, font_instance, resource_name, resources, font_cache} =
        resolve_cached_font(document, resources, font_cache, font_key, text)

      command =
        compile_direct_lines(
          page,
          lines,
          {x, y, line_height, width},
          {font_key, font_instance, resource_name},
          size,
          color,
          align
        )

      {document, command, resources, font_cache}
    else
      compile_general_text_box(page, document, resources, font_cache, text, options)
    end
  end

  defp compile_operation(
         page,
         document,
         resources,
         font_cache,
         {:text_lines_fast, lines, x, y, line_height, font_key, size, color, align, box_width}
       ) do
    {document, font, resource_name, resources, font_cache} =
      resolve_cached_font_lines(document, resources, font_cache, font_key, lines)

    command =
      compile_direct_lines(
        page,
        lines,
        {x, y, line_height, box_width},
        {font_key, font, resource_name},
        size,
        color,
        align
      )

    {document, command, resources, font_cache}
  end

  defp compile_operation(page, document, resources, font_cache, {:text_box, text, options}) do
    compile_general_text_box(page, document, resources, font_cache, text, options)
  end

  defp compile_operation(page, document, resources, font_cache, {:clip_start, segments}),
    do: {document, clip_command(page, segments), resources, font_cache}

  defp compile_operation(_page, document, resources, font_cache, :clip_end),
    do: {document, "Q\n", resources, font_cache}

  defp compile_operation(page, document, resources, font_cache, {:text, text, options}) do
    font_key = Document.resolve_text_font_key(document, options, text)

    {document, font, resource_name, resources, font_cache} =
      resolve_cached_font(document, resources, font_cache, font_key, text)

    command =
      compile_text_operation(page, text, options, font_key, font, resource_name)

    {document, command, resources, font_cache}
  end

  defp compile_operation(page, document, resources, font_cache, {:line, options}) do
    command =
      compile_line_operation(
        page,
        options
      )

    {document, command, resources, font_cache}
  end

  defp compile_operation(page, document, resources, font_cache, {:rectangle, options}) do
    command =
      compile_rectangle_operation(
        page,
        options
      )

    {document, command, resources, font_cache}
  end

  defp compile_operation(page, document, resources, font_cache, {:circle, options}) do
    command =
      compile_circle_operation(page, options)

    {document, command, resources, font_cache}
  end

  defp compile_operation(page, document, resources, font_cache, {:path, segments, options}) do
    command = compile_path_operation(page, segments, options)
    {document, command, resources, font_cache}
  end

  defp compile_operation(page, document, resources, font_cache, {:image, source, options}) do
    image_data = read_image_source!(source)

    {document, image} =
      Document.register_image(
        document,
        image_data
      )

    origin =
      Keyword.get(
        options,
        :origin,
        page.origin
      )

    geometry = image_geometry(image, options)
    x = geometry.x
    y = Coordinates.box_y(page.height, geometry.y, geometry.height, origin)

    clip =
      if geometry.clip do
        {clip_x, clip_y, clip_width, clip_height} = geometry.clip

        {
          clip_x,
          Coordinates.box_y(page.height, clip_y, clip_height, origin),
          clip_width,
          clip_height
        }
      end

    command =
      ImageGraphics.command(
        image.resource_name,
        x: x,
        y: y,
        width: geometry.width,
        height: geometry.height,
        clip: clip,
        matrix: image_matrix(image.orientation, x, y, geometry.width, geometry.height)
      )

    resources =
      PageResources.put_image(
        resources,
        image
      )

    {document, command, resources, font_cache}
  end

  defp compile_general_text_box(page, document, resources, font_cache, text, options) do
    font_key = Document.resolve_text_font_key(document, options, text)

    {document, font, resource_name, resources, font_cache} =
      resolve_cached_font(document, resources, font_cache, font_key, text)

    command =
      compile_text_box_operation(page, text, options, font_key, font, resource_name)

    {document, command, resources, font_cache}
  end

  defp valid_fast_cell_single?(document, {x, y, width, height, size, line_height}, align) do
    simple_font_document?(document) and
      valid_fast_metrics?(x, y, width, size, line_height) and
      valid_fast_align?(align) and
      (is_nil(height) or (is_number(height) and height >= line_height))
  end

  defp valid_fast_cell_multi?(document, {x, y, width, height, size, line_height}, align, lines) do
    simple_font_document?(document) and
      valid_fast_metrics?(x, y, width, size, line_height) and
      valid_fast_align?(align) and
      all_binaries?(lines) and
      fits_text_box_height?(lines, height, line_height)
  end

  defp valid_fast_paragraph?(document, {x, y, width, size, line_height}, align, lines) do
    simple_font_document?(document) and
      valid_fast_metrics?(x, y, width, size, line_height) and
      valid_fast_align?(align) and
      all_binaries?(lines)
  end

  defp simple_font_document?(%Document{font_families: families, font_fallbacks: fallbacks}) do
    map_size(families) == 0 and map_size(fallbacks) == 0
  end

  defp valid_fast_metrics?(x, y, width, size, line_height)
       when is_number(x) and is_number(y) and is_number(width) and width > 0 and
              is_number(size) and size > 0 and is_number(line_height) and line_height > 0,
       do: true

  defp valid_fast_metrics?(_x, _y, _width, _size, _line_height), do: false

  defp valid_fast_align?(align) when align in [:left, :center, :right, :justify], do: true
  defp valid_fast_align?(_align), do: false

  defp compile_local_operation(page, {:clip_start, segments}, _fonts),
    do: clip_command(page, segments)

  defp compile_local_operation(_page, :clip_end, _fonts), do: "Q\n"

  defp compile_local_operation(page, {:text, text, options}, font_resources) do
    font_key =
      Keyword.get(options, :font, :helvetica)

    resource_name = Map.fetch!(font_resources, font_key)
    compile_text_operation(page, text, options, font_key, nil, resource_name)
  end

  defp compile_local_operation(page, {:text_box, text, options}, font_resources) do
    font_key =
      Keyword.get(options, :font, :helvetica)

    resource_name = Map.fetch!(font_resources, font_key)
    compile_text_box_operation(page, text, options, font_key, nil, resource_name)
  end

  defp compile_local_operation(
         page,
         {:text_lines_fast, lines, x, y, line_height, font_key, size, color, align, box_width},
         font_resources
       ) do
    resource_name = Map.fetch!(font_resources, font_key)

    compile_direct_lines(
      page,
      lines,
      {x, y, line_height, box_width},
      {font_key, nil, resource_name},
      size,
      color,
      align
    )
  end

  defp compile_local_operation(page, {:line, options}, _font_resources) do
    compile_line_operation(page, options)
  end

  defp compile_local_operation(page, {:rectangle, options}, _font_resources) do
    compile_rectangle_operation(
      page,
      options
    )
  end

  defp compile_local_operation(page, {:circle, options}, _font_resources) do
    compile_circle_operation(page, options)
  end

  defp compile_local_operation(page, {:path, segments, options}, _font_resources) do
    compile_path_operation(page, segments, options)
  end

  defp compile_local_operation(_page, {:image, _source, _options}, _font_resources) do
    raise ArgumentError,
          "Page.content/1 cannot compile images because image XObjects " <>
            "must be registered in a document"
  end

  defp compile_local_operation(_page, {:link, _uri, _options}, _font_resources) do
    []
  end

  defp compile_local_operation(_page, {:link_to, _destination, _options}, _font_resources) do
    []
  end

  defp compile_local_operation(_page, {:destination, _name, _options}, _font_resources) do
    []
  end

  defp compile_local_operation(_page, {:bookmark, _title, _options}, _font_resources) do
    []
  end

  defp compile_local_operation(_page, {type, _contents, _options}, _font_resources)
       when type in [:note, :highlight],
       do: []

  defp compile_local_operation(_page, {:annotation, _type, _options}, _font_resources), do: []

  defp compile_line_operation(page, options) do
    {x1, y1, x2, y2, width, color, origin} =
      extract_line_options(
        options,
        :missing,
        :missing,
        :missing,
        :missing,
        :missing,
        :missing,
        :missing
      )

    if is_number(x1) and is_number(y1) and is_number(x2) and is_number(y2) do
      resolved_origin = if origin == :missing, do: page.origin, else: origin
      {pdf_y1, pdf_y2} = Coordinates.line_y(page.height, y1, y2, resolved_origin)
      resolved_width = if width == :missing, do: 1, else: width
      resolved_color = if color == :missing, do: @default_color, else: color
      Line.command_direct(x1, pdf_y1, x2, pdf_y2, resolved_width, resolved_color)
    else
      resolved_origin = if origin == :missing, do: page.origin, else: origin

      {pdf_y1, pdf_y2} =
        Coordinates.line_y(
          page.height,
          Keyword.fetch!(options, :y1),
          Keyword.fetch!(options, :y2),
          resolved_origin
        )

      options
      |> Keyword.put(:y1, pdf_y1)
      |> Keyword.put(:y2, pdf_y2)
      |> Keyword.delete(:origin)
      |> Line.command()
    end
  end

  defp compile_rectangle_operation(page, options) do
    {y, height, origin} = extract_rect_y_height_origin(options, :missing, :missing, :missing)
    resolved_origin = if origin == :missing, do: page.origin, else: origin
    resolved_height = if height == :missing, do: Keyword.fetch!(options, :height), else: height
    resolved_y = if y == :missing, do: Keyword.fetch!(options, :y), else: y

    pdf_y =
      Coordinates.box_y(
        page.height,
        resolved_y,
        resolved_height,
        resolved_origin
      )

    Rectangle.command([{:y, pdf_y} | options])
  end

  defp compile_circle_operation(page, options) do
    {y, origin} = extract_y_origin(options, :missing, :missing)
    resolved_origin = if origin == :missing, do: page.origin, else: origin
    resolved_y = if y == :missing, do: Keyword.fetch!(options, :y), else: y

    pdf_y =
      Coordinates.point_y(
        page.height,
        resolved_y,
        resolved_origin
      )

    Circle.command([{:y, pdf_y} | options])
  end

  defp clip_command(page, segments) do
    segments =
      Enum.map(segments, fn
        {:move_to, x, y} ->
          {:move_to, x, Coordinates.point_y(page.height, y, page.origin)}

        {:line_to, x, y} ->
          {:line_to, x, Coordinates.point_y(page.height, y, page.origin)}

        {:curve_to, x1, y1, x2, y2, x3, y3} ->
          {:curve_to, x1, Coordinates.point_y(page.height, y1, page.origin), x2,
           Coordinates.point_y(page.height, y2, page.origin), x3,
           Coordinates.point_y(page.height, y3, page.origin)}

        {:rectangle, x, y, w, h} ->
          {:rectangle, x, Coordinates.box_y(page.height, y, h, page.origin), w, h}

        :close ->
          :close
      end)

    Path.command(segments, clip_only: true)
  end

  defp compile_path_operation(page, segments, options) do
    origin = Keyword.get(options, :origin, page.origin)

    transform = fn
      {:move_to, x, y} ->
        {:move_to, x, Coordinates.point_y(page.height, y, origin)}

      {:line_to, x, y} ->
        {:line_to, x, Coordinates.point_y(page.height, y, origin)}

      {:curve_to, x1, y1, x2, y2, x3, y3} ->
        {:curve_to, x1, Coordinates.point_y(page.height, y1, origin), x2,
         Coordinates.point_y(page.height, y2, origin), x3,
         Coordinates.point_y(page.height, y3, origin)}

      {:rectangle, x, y, width, height} ->
        {:rectangle, x, Coordinates.box_y(page.height, y, height, origin), width, height}

      :close ->
        :close
    end

    clip_path =
      case Keyword.get(options, :clip_path) do
        nil -> nil
        path -> Enum.map(path, transform)
      end

    options
    |> Keyword.put(:clip_path, clip_path)
    |> Keyword.delete(:origin)
    |> then(&Path.command(Enum.map(segments, transform), &1))
  end

  defp image_geometry(image, options) do
    box_x = Keyword.fetch!(options, :x)
    box_y = Keyword.fetch!(options, :y)
    {box_width, box_height} = Image.display_size(image, options)

    case Keyword.get(options, :fit, :fill) do
      :fill ->
        %{x: box_x, y: box_y, width: box_width, height: box_height, clip: nil}

      fit when fit in [:contain, :cover] ->
        {natural_width, natural_height} = Image.oriented_dimensions(image)
        scale_fun = if fit == :contain, do: &min/2, else: &max/2
        scale = scale_fun.(box_width / natural_width, box_height / natural_height)
        width = natural_width * scale
        height = natural_height * scale
        {focus_x, focus_y} = image_focus(options)
        x = box_x + (box_width - width) * focus_x
        y = box_y + (box_height - height) * focus_y
        clip = if fit == :cover, do: {box_x, box_y, box_width, box_height}, else: nil
        %{x: x, y: y, width: width, height: height, clip: clip}

      fit ->
        raise ArgumentError,
              "image fit must be :fill, :contain, or :cover, received: #{inspect(fit)}"
    end
  end

  defp image_focus(options) do
    case Keyword.get(options, :focal_point) do
      {x, y} when is_number(x) and x >= 0 and x <= 1 and is_number(y) and y >= 0 and y <= 1 ->
        {x, y}

      nil ->
        {horizontal_focus(Keyword.get(options, :align, :center)),
         vertical_focus(Keyword.get(options, :valign, :middle))}

      focal_point ->
        raise ArgumentError,
              "image focal_point must be a {horizontal, vertical} tuple between 0 and 1, " <>
                "received: #{inspect(focal_point)}"
    end
  end

  defp horizontal_focus(:left), do: 0.0
  defp horizontal_focus(:center), do: 0.5
  defp horizontal_focus(:right), do: 1.0
  defp horizontal_focus(value) when is_number(value) and value >= 0 and value <= 1, do: value
  defp horizontal_focus(_value), do: 0.5

  defp vertical_focus(:top), do: 0.0
  defp vertical_focus(:middle), do: 0.5
  defp vertical_focus(:bottom), do: 1.0
  defp vertical_focus(value) when is_number(value) and value >= 0 and value <= 1, do: value
  defp vertical_focus(_value), do: 0.5

  defp image_matrix(2, x, y, width, height), do: {-width, 0, 0, height, x + width, y}

  defp image_matrix(3, x, y, width, height),
    do: {-width, 0, 0, -height, x + width, y + height}

  defp image_matrix(4, x, y, width, height), do: {width, 0, 0, -height, x, y + height}
  defp image_matrix(5, x, y, width, height), do: {0, height, width, 0, x, y}
  defp image_matrix(6, x, y, width, height), do: {0, height, -width, 0, x + width, y}

  defp image_matrix(7, x, y, width, height),
    do: {0, -height, -width, 0, x + width, y + height}

  defp image_matrix(8, x, y, width, height), do: {0, -height, width, 0, x, y + height}
  defp image_matrix(_orientation, x, y, width, height), do: {width, 0, 0, height, x, y}

  defp put_local_font_resource(resources, font_key) do
    Builtin.fetch!(font_key)

    if Map.has_key?(resources, font_key) do
      resources
    else
      Map.put(
        resources,
        font_key,
        "F#{map_size(resources) + 1}"
      )
    end
  end

  defp compile_text_operation(page, text, options, font_key, font, resource_name) do
    {x, y, origin, size, color, width, alignment, direction, multiline, kerning, ligatures} =
      extract_text_options(options, @empty_text_options)

    resolved_x = resolve_default(x, Page.content_left(page))
    resolved_y = resolve_default(y, default_y(page))
    resolved_origin = resolve_default(origin, page.origin)
    resolved_size = resolve_default(size, @default_text_size)
    resolved_color = resolve_default(color, @default_color)
    resolved_width = resolve_default(width, nil)
    resolved_alignment = resolve_default(alignment, @default_text_alignment)
    resolved_direction = resolve_default(direction, @default_text_direction)
    resolved_multiline = resolve_default(multiline, false)
    resolved_kerning = resolve_default(kerning, false)
    resolved_ligatures = resolve_default(ligatures, false)

    if resolved_kerning == false and resolved_ligatures == false and
         valid_direct_text_options?(
           resolved_x,
           resolved_y,
           resolved_size,
           resolved_width,
           resolved_alignment,
           resolved_direction,
           resolved_multiline
         ) do
      pdf_y = Coordinates.point_y(page.height, resolved_y, resolved_origin)

      Text.command_direct(
        text,
        resolved_x,
        pdf_y,
        {font_key, font, resource_name},
        resolved_size,
        resolved_color,
        {resolved_width, resolved_alignment, resolved_direction}
      )
    else
      fallback_text_command(page, text, options, font_key, font, resource_name)
    end
  end

  defp fallback_text_command(page, text, options, font_key, nil, resource_name) do
    command_options = build_local_text_command_options(options, page, font_key, resource_name)
    Text.command(text, command_options)
  end

  defp fallback_text_command(page, text, options, font_key, font, resource_name) do
    command_options = build_text_command_options(options, page, font_key, font, resource_name)
    Text.command(text, command_options)
  end

  defp valid_direct_text_options?(x, y, size, width, alignment, direction, false)
       when is_number(x) and is_number(y) and is_number(size) and size > 0 do
    valid_direct_text_layout?(width, alignment, direction)
  end

  defp valid_direct_text_options?(_x, _y, _size, _width, _alignment, _direction, _multiline),
    do: false

  defp valid_direct_text_layout?(width, alignment, direction)
       when (is_nil(width) or (is_number(width) and width > 0)) and
              alignment in [:left, :center, :right, :justify] and
              direction in [:ltr, :rtl, :auto],
       do: true

  defp valid_direct_text_layout?(_width, _alignment, _direction), do: false

  defp resolve_default(:missing, default), do: default
  defp resolve_default(value, _default), do: value

  defp extract_text_options([], acc), do: acc

  defp extract_text_options([{key, value} | rest], acc) do
    extract_text_options(rest, put_text_option(key, value, acc))
  end

  defp extract_text_options([_ | rest], acc), do: extract_text_options(rest, acc)

  defp put_text_option(:x, v, {:missing, y, o, s, c, w, a, d, m, k, l}),
    do: {v, y, o, s, c, w, a, d, m, k, l}

  defp put_text_option(:y, v, {x, :missing, o, s, c, w, a, d, m, k, l}),
    do: {x, v, o, s, c, w, a, d, m, k, l}

  defp put_text_option(:origin, v, {x, y, :missing, s, c, w, a, d, m, k, l}),
    do: {x, y, v, s, c, w, a, d, m, k, l}

  defp put_text_option(:size, v, {x, y, o, :missing, c, w, a, d, m, k, l}),
    do: {x, y, o, v, c, w, a, d, m, k, l}

  defp put_text_option(:color, v, {x, y, o, s, :missing, w, a, d, m, k, l}),
    do: {x, y, o, s, v, w, a, d, m, k, l}

  defp put_text_option(key, v, acc), do: put_text_layout_option(key, v, acc)

  defp put_text_layout_option(:width, v, {x, y, o, s, c, :missing, a, d, m, k, l}),
    do: {x, y, o, s, c, v, a, d, m, k, l}

  defp put_text_layout_option(:align, v, {x, y, o, s, c, w, :missing, d, m, k, l}),
    do: {x, y, o, s, c, w, v, d, m, k, l}

  defp put_text_layout_option(:direction, v, {x, y, o, s, c, w, a, :missing, m, k, l}),
    do: {x, y, o, s, c, w, a, v, m, k, l}

  defp put_text_layout_option(:multiline, v, {x, y, o, s, c, w, a, d, :missing, k, l}),
    do: {x, y, o, s, c, w, a, d, v, k, l}

  defp put_text_layout_option(:kerning, v, {x, y, o, s, c, w, a, d, m, :missing, l}),
    do: {x, y, o, s, c, w, a, d, m, v, l}

  defp put_text_layout_option(:ligatures, v, {x, y, o, s, c, w, a, d, m, k, :missing}),
    do: {x, y, o, s, c, w, a, d, m, k, v}

  defp put_text_layout_option(_key, _v, acc), do: acc

  defp compile_text_box_operation(page, text, options, font_key, font, resource_name) do
    {x, y, origin, width, size, line_height, height, color, align, direction, multiline,
     prewrapped_lines, kerning, ligatures} =
      extract_text_box_options(options, @empty_text_box_options)

    resolved_x = resolve_default(x, Page.content_left(page))
    resolved_y = resolve_default(y, default_y(page))
    resolved_origin = resolve_default(origin, page.origin)
    resolved_size = resolve_default(size, @default_text_size)
    resolved_line_height = resolve_default(line_height, resolved_size * 1.2)
    resolved_height = resolve_default(height, nil)
    resolved_color = resolve_default(color, @default_color)
    resolved_align = resolve_default(align, @default_text_alignment)
    resolved_direction = resolve_default(direction, @default_text_direction)
    resolved_multiline = resolve_default(multiline, false)
    resolved_kerning = resolve_default(kerning, false)
    resolved_ligatures = resolve_default(ligatures, false)

    if is_list(prewrapped_lines) and prewrapped_lines != [] and
         valid_direct_text_box_geometry?(
           resolved_x,
           resolved_y,
           width,
           resolved_size,
           resolved_line_height,
           resolved_height,
           prewrapped_lines
         ) and
         valid_direct_text_box_style?(
           resolved_align,
           resolved_direction,
           resolved_multiline,
           resolved_kerning,
           resolved_ligatures
         ) and
         all_binaries?(prewrapped_lines) do
      pdf_y = Coordinates.point_y(page.height, resolved_y, resolved_origin)

      build_direct_lines_command(
        prewrapped_lines,
        resolved_x,
        pdf_y,
        resolved_line_height,
        {font_key, font, resource_name},
        resolved_size,
        resolved_color,
        {width, resolved_align, resolved_direction}
      )
    else
      fallback_text_box_command(
        page,
        text,
        options,
        {resolved_x, resolved_y, resolved_origin},
        {font_key, font, resource_name}
      )
    end
  end

  defp compile_direct_lines(
         page,
         lines,
         {x, y, line_height, box_width},
         font_spec,
         size,
         color,
         align
       ) do
    pdf_y = Coordinates.point_y(page.height, y, page.origin)

    build_direct_lines_command(
      lines,
      x,
      pdf_y,
      line_height,
      font_spec,
      size,
      color,
      {box_width, align, :ltr}
    )
  end

  defp build_direct_lines_command(
         [],
         _x,
         _pdf_y,
         _line_height,
         _font_spec,
         _size,
         _color,
         _layout
       ),
       do: []

  defp build_direct_lines_command(
         [single_line],
         x,
         pdf_y,
         _line_height,
         font_spec,
         size,
         color,
         {width, align, direction}
       ) do
    resolved_align = if align == :justify, do: :left, else: align

    Text.command_direct(
      single_line,
      x,
      pdf_y,
      font_spec,
      size,
      color,
      {width, resolved_align, direction}
    )
  end

  defp build_direct_lines_command(
         lines,
         x,
         pdf_y,
         line_height,
         font_spec,
         size,
         color,
         layout
       ) do
    build_multi_line_commands(
      lines,
      0,
      {x, pdf_y, line_height},
      {font_spec, size, color},
      layout,
      []
    )
  end

  defp build_multi_line_commands(
         [last_line],
         index,
         {x, pdf_y, line_height},
         {font_spec, size, color},
         {width, align, direction},
         acc
       ) do
    resolved_align = if align == :justify, do: :left, else: align
    line_y = pdf_y - index * line_height

    cmd =
      Text.command_direct(
        last_line,
        x,
        line_y,
        font_spec,
        size,
        color,
        {width, resolved_align, direction}
      )

    Enum.reverse([cmd | acc])
  end

  defp build_multi_line_commands(
         [line | rest],
         index,
         {x, pdf_y, line_height} = geometry,
         {font_spec, size, color} = style,
         layout,
         acc
       ) do
    line_y = pdf_y - index * line_height
    cmd = Text.command_direct(line, x, line_y, font_spec, size, color, layout)

    build_multi_line_commands(
      rest,
      index + 1,
      geometry,
      style,
      layout,
      ["\n", cmd | acc]
    )
  end

  defp fallback_text_box_command(
         page,
         text,
         options,
         {x, y, origin},
         {font_key, nil, resource_name}
       ) do
    pdf_y = Coordinates.point_y(page.height, y, origin)

    command_options = [
      {:x, x},
      {:y, pdf_y},
      {:font, font_key},
      {:resource_name, resource_name}
      | options
    ]

    TextBox.commands(text, command_options).commands
  end

  defp fallback_text_box_command(
         page,
         text,
         options,
         {x, y, origin},
         {font_key, font, resource_name}
       ) do
    pdf_y = Coordinates.point_y(page.height, y, origin)

    command_options = [
      {:x, x},
      {:y, pdf_y},
      {:font, font_key},
      {:font_instance, font},
      {:resource_name, resource_name}
      | options
    ]

    TextBox.commands(text, command_options).commands
  end

  defp valid_direct_text_box_geometry?(x, y, width, size, line_height, height, lines)
       when is_number(x) and is_number(y) and is_number(width) and width > 0 and
              is_number(size) and size > 0 and is_number(line_height) and line_height > 0 do
    fits_text_box_height?(lines, height, line_height)
  end

  defp valid_direct_text_box_geometry?(_x, _y, _width, _size, _lh, _height, _lines), do: false

  defp fits_text_box_height?(_lines, nil, _line_height), do: true

  defp fits_text_box_height?([_single], height, line_height)
       when is_number(height) and height > 0,
       do: height >= line_height

  defp fits_text_box_height?(lines, height, line_height)
       when is_number(height) and height > 0,
       do: length(lines) * line_height <= height

  defp fits_text_box_height?(_lines, _height, _line_height), do: false

  defp all_binaries?([]), do: true
  defp all_binaries?([head | rest]) when is_binary(head), do: all_binaries?(rest)
  defp all_binaries?(_other), do: false

  defp valid_direct_text_box_style?(align, direction, false, false, false)
       when align in [:left, :center, :right, :justify] and direction in [:ltr, :rtl, :auto],
       do: true

  defp valid_direct_text_box_style?(_align, _direction, _multiline, _kerning, _ligatures),
    do: false

  defp extract_text_box_options([], acc), do: acc

  defp extract_text_box_options([{key, value} | rest], acc) do
    extract_text_box_options(rest, put_text_box_option(key, value, acc))
  end

  defp extract_text_box_options([_ | rest], acc), do: extract_text_box_options(rest, acc)

  defp put_text_box_option(:x, v, {:missing, y, o, w, s, lh, h, c, a, d, m, pw, k, l}),
    do: {v, y, o, w, s, lh, h, c, a, d, m, pw, k, l}

  defp put_text_box_option(:y, v, {x, :missing, o, w, s, lh, h, c, a, d, m, pw, k, l}),
    do: {x, v, o, w, s, lh, h, c, a, d, m, pw, k, l}

  defp put_text_box_option(:origin, v, {x, y, :missing, w, s, lh, h, c, a, d, m, pw, k, l}),
    do: {x, y, v, w, s, lh, h, c, a, d, m, pw, k, l}

  defp put_text_box_option(:width, v, {x, y, o, :missing, s, lh, h, c, a, d, m, pw, k, l}),
    do: {x, y, o, v, s, lh, h, c, a, d, m, pw, k, l}

  defp put_text_box_option(:size, v, {x, y, o, w, :missing, lh, h, c, a, d, m, pw, k, l}),
    do: {x, y, o, w, v, lh, h, c, a, d, m, pw, k, l}

  defp put_text_box_option(:line_height, v, {x, y, o, w, s, :missing, h, c, a, d, m, pw, k, l}),
    do: {x, y, o, w, s, v, h, c, a, d, m, pw, k, l}

  defp put_text_box_option(key, v, acc), do: put_text_box_style_option(key, v, acc)

  defp put_text_box_style_option(:height, v, {x, y, o, w, s, lh, :missing, c, a, d, m, pw, k, l}),
    do: {x, y, o, w, s, lh, v, c, a, d, m, pw, k, l}

  defp put_text_box_style_option(:color, v, {x, y, o, w, s, lh, h, :missing, a, d, m, pw, k, l}),
    do: {x, y, o, w, s, lh, h, v, a, d, m, pw, k, l}

  defp put_text_box_style_option(:align, v, {x, y, o, w, s, lh, h, c, :missing, d, m, pw, k, l}),
    do: {x, y, o, w, s, lh, h, c, v, d, m, pw, k, l}

  defp put_text_box_style_option(
         :direction,
         v,
         {x, y, o, w, s, lh, h, c, a, :missing, m, pw, k, l}
       ),
       do: {x, y, o, w, s, lh, h, c, a, v, m, pw, k, l}

  defp put_text_box_style_option(
         :multiline,
         v,
         {x, y, o, w, s, lh, h, c, a, d, :missing, pw, k, l}
       ),
       do: {x, y, o, w, s, lh, h, c, a, d, v, pw, k, l}

  defp put_text_box_style_option(
         :prewrapped_lines,
         v,
         {x, y, o, w, s, lh, h, c, a, d, m, :missing, k, l}
       ),
       do: {x, y, o, w, s, lh, h, c, a, d, m, v, k, l}

  defp put_text_box_style_option(
         :kerning,
         v,
         {x, y, o, w, s, lh, h, c, a, d, m, pw, :missing, l}
       ),
       do: {x, y, o, w, s, lh, h, c, a, d, m, pw, v, l}

  defp put_text_box_style_option(
         :ligatures,
         v,
         {x, y, o, w, s, lh, h, c, a, d, m, pw, k, :missing}
       ),
       do: {x, y, o, w, s, lh, h, c, a, d, m, pw, k, v}

  defp put_text_box_style_option(_key, _v, acc), do: acc

  defp build_text_command_options(options, page, font_key, font, resource_name) do
    {x, y, origin} = extract_position_and_origin(options, :missing, :missing, :missing)
    resolved_x = if x == :missing, do: Page.content_left(page), else: x
    resolved_y = if y == :missing, do: default_y(page), else: y
    resolved_origin = if origin == :missing, do: page.origin, else: origin
    pdf_y = Coordinates.point_y(page.height, resolved_y, resolved_origin)

    [
      {:x, resolved_x},
      {:y, pdf_y},
      {:font, font_key},
      {:font_instance, font},
      {:resource_name, resource_name}
      | options
    ]
  end

  defp build_local_text_command_options(options, page, font_key, resource_name) do
    {x, y, origin} = extract_position_and_origin(options, :missing, :missing, :missing)
    resolved_x = if x == :missing, do: Page.content_left(page), else: x
    resolved_y = if y == :missing, do: default_y(page), else: y
    resolved_origin = if origin == :missing, do: page.origin, else: origin
    pdf_y = Coordinates.point_y(page.height, resolved_y, resolved_origin)

    [
      {:x, resolved_x},
      {:y, pdf_y},
      {:font, font_key},
      {:resource_name, resource_name}
      | options
    ]
  end

  defp extract_position_and_origin([], x, y, origin), do: {x, y, origin}

  defp extract_position_and_origin([{:x, v} | rest], :missing, y, origin),
    do: extract_position_and_origin(rest, v, y, origin)

  defp extract_position_and_origin([{:y, v} | rest], x, :missing, origin),
    do: extract_position_and_origin(rest, x, v, origin)

  defp extract_position_and_origin([{:origin, v} | rest], x, y, :missing),
    do: extract_position_and_origin(rest, x, y, v)

  defp extract_position_and_origin([_ | rest], x, y, origin),
    do: extract_position_and_origin(rest, x, y, origin)

  defp extract_line_options([], x1, y1, x2, y2, width, color, origin),
    do: {x1, y1, x2, y2, width, color, origin}

  defp extract_line_options([{:x1, v} | rest], :missing, y1, x2, y2, width, color, origin),
    do: extract_line_options(rest, v, y1, x2, y2, width, color, origin)

  defp extract_line_options([{:y1, v} | rest], x1, :missing, x2, y2, width, color, origin),
    do: extract_line_options(rest, x1, v, x2, y2, width, color, origin)

  defp extract_line_options([{:x2, v} | rest], x1, y1, :missing, y2, width, color, origin),
    do: extract_line_options(rest, x1, y1, v, y2, width, color, origin)

  defp extract_line_options([{:y2, v} | rest], x1, y1, x2, :missing, width, color, origin),
    do: extract_line_options(rest, x1, y1, x2, v, width, color, origin)

  defp extract_line_options([{:width, v} | rest], x1, y1, x2, y2, :missing, color, origin),
    do: extract_line_options(rest, x1, y1, x2, y2, v, color, origin)

  defp extract_line_options([{:color, v} | rest], x1, y1, x2, y2, width, :missing, origin),
    do: extract_line_options(rest, x1, y1, x2, y2, width, v, origin)

  defp extract_line_options([{:origin, v} | rest], x1, y1, x2, y2, width, color, :missing),
    do: extract_line_options(rest, x1, y1, x2, y2, width, color, v)

  defp extract_line_options([_ | rest], x1, y1, x2, y2, width, color, origin),
    do: extract_line_options(rest, x1, y1, x2, y2, width, color, origin)

  defp extract_rect_y_height_origin([], y, height, origin), do: {y, height, origin}

  defp extract_rect_y_height_origin([{:y, v} | rest], :missing, height, origin),
    do: extract_rect_y_height_origin(rest, v, height, origin)

  defp extract_rect_y_height_origin([{:height, v} | rest], y, :missing, origin),
    do: extract_rect_y_height_origin(rest, y, v, origin)

  defp extract_rect_y_height_origin([{:origin, v} | rest], y, height, :missing),
    do: extract_rect_y_height_origin(rest, y, height, v)

  defp extract_rect_y_height_origin([_ | rest], y, height, origin),
    do: extract_rect_y_height_origin(rest, y, height, origin)

  defp extract_y_origin([], y, origin), do: {y, origin}

  defp extract_y_origin([{:y, v} | rest], :missing, origin),
    do: extract_y_origin(rest, v, origin)

  defp extract_y_origin([{:origin, v} | rest], y, :missing),
    do: extract_y_origin(rest, y, v)

  defp extract_y_origin([_ | rest], y, origin),
    do: extract_y_origin(rest, y, origin)

  defp default_y(%Page{origin: :top_left} = page) do
    page.margins.top
  end

  defp default_y(%Page{origin: :bottom_left} = page) do
    page.margins.bottom
  end

  defp resolve_cached_font(document, resources, font_cache, font_key, text) do
    case font_cache do
      %{^font_key => {font, resource_name}} ->
        {document, font, resource_name, resources, font_cache}

      _ ->
        {document, font} = resolve_and_use_font(document, font_key, text)
        resources = PageResources.put_font(resources, font)
        resource_name = font.resource_name

        font_cache =
          if font.kind == :builtin do
            Map.put(font_cache, font_key, {font, resource_name})
          else
            font_cache
          end

        {document, font, resource_name, resources, font_cache}
    end
  end

  defp resolve_cached_font_lines(document, resources, font_cache, font_key, lines) do
    case font_cache do
      %{^font_key => {font, resource_name}} ->
        {document, font, resource_name, resources, font_cache}

      _ ->
        text =
          case lines do
            [single] -> single
            many -> Enum.join(many, "\n")
          end

        resolve_cached_font(document, resources, font_cache, font_key, text)
    end
  end

  defp resolve_builtin_font_variant(:helvetica, :bold, style) when style in [:italic, :oblique],
    do: :helvetica_bold_oblique

  defp resolve_builtin_font_variant(:helvetica, :bold, _style), do: :helvetica_bold

  defp resolve_builtin_font_variant(:helvetica, _weight, style)
       when style in [:italic, :oblique],
       do: :helvetica_oblique

  defp resolve_builtin_font_variant(:times_roman, :bold, style)
       when style in [:italic, :oblique],
       do: :times_bold_italic

  defp resolve_builtin_font_variant(:times_roman, :bold, _style), do: :times_bold

  defp resolve_builtin_font_variant(:times_roman, _weight, style)
       when style in [:italic, :oblique],
       do: :times_italic

  defp resolve_builtin_font_variant(:courier, :bold, style) when style in [:italic, :oblique],
    do: :courier_bold_oblique

  defp resolve_builtin_font_variant(:courier, :bold, _style), do: :courier_bold

  defp resolve_builtin_font_variant(:courier, _weight, style) when style in [:italic, :oblique],
    do: :courier_oblique

  defp resolve_builtin_font_variant(font_key, _weight, _style), do: font_key

  defp resolve_and_use_font(document, font_key, text) do
    case FontRegistry.fetch(document.font_registry, font_key) do
      {:ok, %Font{kind: :builtin} = font} ->
        {document, font}

      _ ->
        {document, _font} = Document.register_font(document, font_key)
        Document.use_font_text(document, font_key, text)
    end
  end

  defp read_image_source!(source) when is_binary(source) do
    cond do
      JPEG.jpeg?(source) ->
        source

      PNG.png?(source) ->
        source

      WebP.webp?(source) ->
        source

      File.regular?(source) ->
        File.read!(source)

      true ->
        raise ArgumentError,
              "image source must be a valid JPEG or PNG (or WebP) binary, or an " <>
                "existing image file path"
    end
  end
end
