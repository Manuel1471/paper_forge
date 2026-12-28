defmodule PaperForge.PDF.Syntax do
  @moduledoc false
  import Bitwise
  alias PaperForge.Reference

  @white [0, 9, 10, 12, 13, 32]
  @delimiters @white ++ [?(, ?), ?<, ?>, ?[, ?], ?/, ?%]

  def fail(reason), do: throw({:pdf_error, reason})

  def skip(<<c, rest::binary>>) when c in @white, do: skip(rest)
  def skip(<<"%", rest::binary>>), do: skip_comment(rest)
  def skip(source), do: source

  defp skip_comment(<<c, rest::binary>>) when c in [10, 13], do: skip(rest)
  defp skip_comment(<<_, rest::binary>>), do: skip_comment(rest)
  defp skip_comment(<<>>), do: <<>>

  def word(source) do
    source = skip(source)
    len = word_len(source, 0)
    {binary_part(source, 0, len), binary_part(source, len, byte_size(source) - len)}
  end

  defp word_len(<<c, rest::binary>>, len) when c not in @delimiters,
    do: word_len(rest, len + 1)

  defp word_len(_, len), do: len

  def delimiter_or_eof?(<<>>), do: true
  def delimiter_or_eof?(<<c, _::binary>>) when c in @delimiters, do: true
  def delimiter_or_eof?(_), do: false

  def consume_obj(source) do
    case skip(source) do
      <<"obj", rest::binary>> ->
        if delimiter_or_eof?(rest), do: rest, else: fail(:invalid_object_header)

      _ ->
        fail(:invalid_object_header)
    end
  end

  def consume_endobj(source, error) do
    case skip(source) do
      <<"endobj", rest::binary>> ->
        if delimiter_or_eof?(rest), do: rest, else: fail(error)

      _ ->
        fail(error)
    end
  end

  def consume_endstream(source, error) do
    case skip(source) do
      <<"endstream", rest::binary>> ->
        if delimiter_or_eof?(rest), do: rest, else: fail(error)

      _ ->
        fail(error)
    end
  end

  def integer(source), do: parse_integer(skip(source))

  defp parse_integer(<<?+, d, rest::binary>>) when d in ?0..?9,
    do: parse_int_digits(rest, d - ?0, 1)

  defp parse_integer(<<?-, d, rest::binary>>) when d in ?0..?9,
    do: parse_int_digits(rest, d - ?0, -1)

  defp parse_integer(<<d, rest::binary>>) when d in ?0..?9,
    do: parse_int_digits(rest, d - ?0, 1)

  defp parse_integer(_), do: fail(:invalid_pdf_integer)

  defp parse_int_digits(<<d, rest::binary>>, acc, sign) when d in ?0..?9,
    do: parse_int_digits(rest, acc * 10 + (d - ?0), sign)

  defp parse_int_digits(<<c, _::binary>>, _acc, _sign) when c not in @delimiters,
    do: fail(:invalid_pdf_integer)

  defp parse_int_digits(rest, acc, 1), do: {acc, rest}
  defp parse_int_digits(rest, acc, -1), do: {-acc, rest}

  def value(source, max_depth \\ 100), do: read(skip(source), 0, max_depth)

  defp read(_, depth, limit) when depth > limit, do: fail({:max_depth_exceeded, limit})

  defp read(<<"<<", rest::binary>>, depth, limit),
    do: dictionary(skip(rest), %{}, depth + 1, limit)

  defp read(<<"[", rest::binary>>, depth, limit), do: array(skip(rest), [], depth + 1, limit)
  defp read(<<"(", rest::binary>>, _, limit), do: literal_fast(rest, 1, [], limit)

  defp read(<<"/", rest::binary>>, _, _) do
    {name, tail} = read_name(rest)
    {{:name, name}, tail}
  end

  defp read(<<"<", rest::binary>>, _, _), do: hex_string(rest, [])

  defp read(<<d, rest::binary>> = source, _, _) when d in ?0..?9,
    do: read_pos_number(rest, d - ?0, source)

  defp read(<<?+, d, rest::binary>> = source, _, _) when d in ?0..?9,
    do: read_pos_number(rest, d - ?0, source)

  defp read(<<?-, d, rest::binary>> = source, _, _) when d in ?0..?9,
    do: read_neg_number(rest, d - ?0, source)

  defp read(<<".", _::binary>> = source, _, _), do: read_float_token(source)
  defp read(<<"+.", _::binary>> = source, _, _), do: read_float_token(source)
  defp read(<<"-.", _::binary>> = source, _, _), do: read_float_token(source)

  defp read(<<"true", rest::binary>> = source, _, _) do
    if delimiter_or_eof?(rest), do: {true, rest}, else: fail_token(source)
  end

  defp read(<<"false", rest::binary>> = source, _, _) do
    if delimiter_or_eof?(rest), do: {false, rest}, else: fail_token(source)
  end

  defp read(<<"null", rest::binary>> = source, _, _) do
    if delimiter_or_eof?(rest), do: {nil, rest}, else: fail_token(source)
  end

  defp read(<<>>, _, _), do: fail(:invalid_pdf_value)
  defp read(source, _, _), do: fail_token(source)

  defp fail_token(source) do
    len = word_len(source, 0)

    if len == 0,
      do: fail(:invalid_pdf_value),
      else: fail({:unsupported_pdf_token, binary_part(source, 0, len)})
  end

  defp read_pos_number(<<d, rest::binary>>, acc, source) when d in ?0..?9,
    do: read_pos_number(rest, acc * 10 + (d - ?0), source)

  defp read_pos_number(<<".", _::binary>>, _acc, source), do: read_float_token(source)

  defp read_pos_number(<<c, _::binary>>, _acc, source) when c not in @delimiters,
    do: fail_token(source)

  defp read_pos_number(rest, n, _source), do: maybe_reference(n, rest, skip(rest))

  defp read_neg_number(<<d, rest::binary>>, acc, source) when d in ?0..?9,
    do: read_neg_number(rest, acc * 10 + (d - ?0), source)

  defp read_neg_number(<<".", _::binary>>, _acc, source), do: read_float_token(source)

  defp read_neg_number(<<c, _::binary>>, _acc, source) when c not in @delimiters,
    do: fail_token(source)

  defp read_neg_number(rest, 0, _source), do: maybe_reference(0, rest, skip(rest))
  defp read_neg_number(rest, acc, _source), do: {-acc, rest}

  defp maybe_reference(n, orig_rest, <<d, rest::binary>>) when d in ?0..?9,
    do: scan_ref_generation(n, orig_rest, rest, d - ?0)

  defp maybe_reference(n, orig_rest, _), do: {n, orig_rest}

  defp scan_ref_generation(n, orig_rest, <<d, rest::binary>>, gen) when d in ?0..?9,
    do: scan_ref_generation(n, orig_rest, rest, gen * 10 + (d - ?0))

  defp scan_ref_generation(n, orig_rest, <<c, _::binary>>, _gen) when c not in @delimiters,
    do: {n, orig_rest}

  defp scan_ref_generation(n, orig_rest, rest, gen) do
    case skip(rest) do
      <<"R", tail::binary>> ->
        if delimiter_or_eof?(tail), do: {reference(n, gen), tail}, else: {n, orig_rest}

      _ ->
        {n, orig_rest}
    end
  end

  defp read_float_token(source) do
    len = word_len(source, 0)
    token = binary_part(source, 0, len)
    rest = binary_part(source, len, byte_size(source) - len)

    case parse_pdf_float(token) do
      {:ok, float} -> {float, rest}
      :error -> fail({:unsupported_pdf_token, token})
    end
  end

  defp parse_pdf_float(token) do
    {sign, unsigned} =
      case token do
        <<"+", rest::binary>> -> {"", rest}
        <<"-", rest::binary>> -> {"-", rest}
        rest -> {"", rest}
      end

    case split_float_parts(unsigned, 0) do
      {:ok, dot_pos} ->
        int_part = binary_part(unsigned, 0, dot_pos)
        frac_part = binary_part(unsigned, dot_pos + 1, byte_size(unsigned) - dot_pos - 1)
        build_float(sign, int_part, frac_part)

      :error ->
        :error
    end
  end

  defp split_float_parts(<<".", rest::binary>>, pos) do
    if all_digits?(rest), do: {:ok, pos}, else: :error
  end

  defp split_float_parts(<<d, rest::binary>>, pos) when d in ?0..?9,
    do: split_float_parts(rest, pos + 1)

  defp split_float_parts(_, _), do: :error

  defp all_digits?(<<d, rest::binary>>) when d in ?0..?9, do: all_digits?(rest)
  defp all_digits?(<<>>), do: true
  defp all_digits?(_), do: false

  defp build_float(_sign, <<>>, <<>>), do: :error

  defp build_float(sign, int_part, frac_part) do
    int_str = if int_part == <<>>, do: "0", else: int_part
    frac_str = if frac_part == <<>>, do: "0", else: frac_part
    {:ok, String.to_float(sign <> int_str <> "." <> frac_str)}
  end

  defp read_name(rest) do
    {len, has_hash?} = name_scan(rest, 0, false)
    raw = binary_part(rest, 0, len)
    tail = binary_part(rest, len, byte_size(rest) - len)
    name = if has_hash?, do: decode_name_escapes(raw, []), else: raw
    {name, tail}
  end

  defp name_scan(<<"#", rest::binary>>, len, _has_hash?),
    do: name_scan(rest, len + 1, true)

  defp name_scan(<<c, rest::binary>>, len, has_hash?) when c not in @delimiters,
    do: name_scan(rest, len + 1, has_hash?)

  defp name_scan(_, len, has_hash?), do: {len, has_hash?}

  defp decode_name_escapes(<<"#", h1, h2, rest::binary>>, acc)
       when (h1 in ?0..?9 or h1 in ?a..?f or h1 in ?A..?F) and
              (h2 in ?0..?9 or h2 in ?a..?f or h2 in ?A..?F) do
    byte = bsl(hex_digit(h1), 4) + hex_digit(h2)
    decode_name_escapes(rest, [<<byte>> | acc])
  end

  defp decode_name_escapes(<<c, rest::binary>>, acc),
    do: decode_name_escapes(rest, [<<c>> | acc])

  defp decode_name_escapes(<<>>, acc),
    do: acc |> Enum.reverse() |> IO.iodata_to_binary()

  defp hex_string(<<">", rest::binary>>, acc),
    do: {{:hex_string, acc |> Enum.reverse() |> :erlang.list_to_binary()}, rest}

  defp hex_string(<<c, rest::binary>>, acc) when c in @white,
    do: hex_string(rest, acc)

  defp hex_string(<<h1, rest::binary>>, acc)
       when h1 in ?0..?9 or h1 in ?a..?f or h1 in ?A..?F do
    hex_string_second(rest, hex_digit(h1), acc)
  end

  defp hex_string(<<>>, _acc), do: fail(:unterminated_pdf_hex_string)

  defp hex_string(rest, _acc) do
    if :binary.match(rest, ">") == :nomatch,
      do: fail(:unterminated_pdf_hex_string),
      else: fail(:invalid_pdf_hex_string)
  end

  defp hex_string_second(<<c, rest::binary>>, h1, acc) when c in @white,
    do: hex_string_second(rest, h1, acc)

  defp hex_string_second(<<">", rest::binary>>, h1, acc) do
    byte = bsl(h1, 4)
    {{:hex_string, [byte | acc] |> Enum.reverse() |> :erlang.list_to_binary()}, rest}
  end

  defp hex_string_second(<<h2, rest::binary>>, h1, acc)
       when h2 in ?0..?9 or h2 in ?a..?f or h2 in ?A..?F do
    byte = bsl(h1, 4) + hex_digit(h2)
    hex_string(rest, [byte | acc])
  end

  defp hex_string_second(<<>>, _h1, _acc), do: fail(:unterminated_pdf_hex_string)

  defp hex_string_second(rest, _h1, _acc) do
    if :binary.match(rest, ">") == :nomatch,
      do: fail(:unterminated_pdf_hex_string),
      else: fail(:invalid_pdf_hex_string)
  end

  defp hex_digit(c) when c in ?0..?9, do: c - ?0
  defp hex_digit(c) when c in ?a..?f, do: c - ?a + 10
  defp hex_digit(c) when c in ?A..?F, do: c - ?A + 10

  defp reference(_, generation) when generation > 65_535,
    do: fail(:invalid_object_generation)

  defp reference(n, generation), do: Reference.new(n, generation)

  defp dictionary(<<">>", rest::binary>>, acc, _, _), do: {acc, rest}

  defp dictionary(<<"/", rest::binary>>, acc, depth, limit) do
    {key, rest} = read_name(rest)
    {value, rest} = read(skip(rest), depth, limit)
    dictionary(skip(rest), Map.put(acc, key, value), depth, limit)
  end

  defp dictionary(_, _, _, _), do: fail(:invalid_pdf_dictionary)

  defp array(<<"]", rest::binary>>, acc, _, _), do: {Enum.reverse(acc), rest}

  defp array(source, acc, depth, limit) do
    {value, rest} = read(source, depth, limit)
    array(skip(rest), [value | acc], depth, limit)
  end

  defp literal_fast(_, depth, _, limit) when depth > limit,
    do: fail({:max_depth_exceeded, limit})

  defp literal_fast(source, depth, acc, limit) do
    len = literal_plain_len(source, 0)

    if len == byte_size(source) do
      fail(:unterminated_pdf_string)
    else
      rest = binary_part(source, len, byte_size(source) - len)
      acc = if len > 0, do: [binary_part(source, 0, len) | acc], else: acc
      literal_special(rest, depth, acc, limit)
    end
  end

  defp literal_plain_len(<<c, rest::binary>>, len) when c not in [?\\, ?(, ?), ?\r],
    do: literal_plain_len(rest, len + 1)

  defp literal_plain_len(_, len), do: len

  defp literal_special(<<"\\\r\n", rest::binary>>, depth, acc, limit),
    do: literal_fast(rest, depth, acc, limit)

  defp literal_special(<<"\\", c, rest::binary>>, depth, acc, limit) when c in [10, 13],
    do: literal_fast(rest, depth, acc, limit)

  defp literal_special(<<"\\", c, rest::binary>>, depth, acc, limit) when c in ?0..?7 do
    {val, rest} = octal(rest, c - ?0, 2)
    literal_fast(rest, depth, [<<band(val, 255)>> | acc], limit)
  end

  defp literal_special(<<"\\", c, rest::binary>>, depth, acc, limit) do
    c = escape_char(c)
    literal_fast(rest, depth, [<<c>> | acc], limit)
  end

  defp literal_special(<<"(", rest::binary>>, depth, acc, limit),
    do: literal_fast(rest, depth + 1, ["(" | acc], limit)

  defp literal_special(<<")", rest::binary>>, 1, [], _), do: {"", rest}
  defp literal_special(<<")", rest::binary>>, 1, [single], _), do: {single, rest}

  defp literal_special(<<")", rest::binary>>, 1, acc, _),
    do: {acc |> Enum.reverse() |> IO.iodata_to_binary(), rest}

  defp literal_special(<<")", rest::binary>>, depth, acc, limit),
    do: literal_fast(rest, depth - 1, [")" | acc], limit)

  defp literal_special(<<"\r\n", rest::binary>>, depth, acc, limit),
    do: literal_fast(rest, depth, ["\n" | acc], limit)

  defp literal_special(<<"\r", rest::binary>>, depth, acc, limit),
    do: literal_fast(rest, depth, ["\n" | acc], limit)

  defp literal_special(<<>>, _, _, _), do: fail(:unterminated_pdf_string)

  defp escape_char(?n), do: 10
  defp escape_char(?r), do: 13
  defp escape_char(?t), do: 9
  defp escape_char(?b), do: 8
  defp escape_char(?f), do: 12
  defp escape_char(c), do: c

  defp octal(<<c, rest::binary>>, acc, n) when c in ?0..?7 and n > 0,
    do: octal(rest, acc * 8 + (c - ?0), n - 1)

  defp octal(rest, acc, _), do: {acc, rest}
end
