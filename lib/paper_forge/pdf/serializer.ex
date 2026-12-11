defmodule PaperForge.Serializer do
  @moduledoc """
  Serializes Elixir values into PDF syntax.

  Supported values include:

  - integers and floats;
  - booleans and `nil`;
  - PDF names;
  - literal strings;
  - hexadecimal strings;
  - arrays;
  - dictionaries;
  - indirect references;
  - PDF streams.
  """

  alias PaperForge.Compression
  alias PaperForge.Reference
  alias PaperForge.Stream

  @doc false
  @spec prepare_stream(Stream.t()) :: {map(), binary()}
  def prepare_stream(%Stream{} = stream) do
    raw_data = Stream.raw_data(stream)
    {encoded_data, filter_names} = apply_filters(raw_data, stream.filters)

    dictionary =
      stream.dictionary
      |> Map.put("Length", byte_size(encoded_data))
      |> put_stream_filters(filter_names)

    {dictionary, encoded_data}
  end

  @type pdf_name :: {:name, binary()}
  @type pdf_hex_string :: {:hex_string, binary()}

  @doc """
  Serializes a supported value as PDF iodata.

  ## Examples

      PaperForge.Serializer.encode(42)
      #=> "42"

      PaperForge.Serializer.encode({:name, "Helvetica"})
      #=> ["/", "Helvetica"]

      PaperForge.Serializer.encode("Hello")
      #=> ["(", "Hello", ")"]
  """
  @spec encode(term()) :: iodata()
  def encode(nil) do
    "null"
  end

  def encode(true) do
    "true"
  end

  def encode(false) do
    "false"
  end

  def encode(value)
      when is_integer(value) do
    Integer.to_string(value)
  end

  def encode(value)
      when is_float(value) do
    encode_float(value)
  end

  def encode({:name, value})
      when is_binary(value) do
    [
      "/",
      escape_name(value)
    ]
  end

  def encode({:hex_string, value})
      when is_binary(value) do
    [
      "<",
      Base.encode16(
        value,
        case: :upper
      ),
      ">"
    ]
  end

  def encode(%Reference{
        object_id: object_id,
        generation: generation
      }) do
    [
      Integer.to_string(object_id),
      " ",
      Integer.to_string(generation),
      " R"
    ]
  end

  def encode(%Stream{} = stream) do
    encode_stream(stream)
  end

  def encode(value)
      when is_binary(value) do
    encode_literal_string(value)
  end

  def encode(value)
      when is_list(value) do
    encode_array(value)
  end

  def encode(value)
      when is_map(value) do
    encode_dictionary(value)
  end

  def encode(value) do
    raise ArgumentError,
          "cannot serialize value as PDF: #{inspect(value)}"
  end

  @doc false
  @spec encode_float(float()) :: binary()
  def encode_float(value) when is_float(value) and value >= -9.0e15 and value <= 9.0e15 do
    int = trunc(value)

    if value == int do
      Integer.to_string(int)
    else
      bin = :erlang.float_to_binary(value, [:compact, decimals: 6])
      strip_dot_zero(bin, byte_size(bin))
    end
  end

  def encode_float(value) when is_float(value) do
    bin = :erlang.float_to_binary(value, [:compact, decimals: 6])
    strip_dot_zero(bin, byte_size(bin))
  end

  defp strip_dot_zero("-0.0", _size), do: "0"

  defp strip_dot_zero(bin, size) when size >= 2 do
    if :binary.at(bin, size - 1) == ?0 and :binary.at(bin, size - 2) == ?. do
      binary_part(bin, 0, size - 2)
    else
      bin
    end
  end

  defp strip_dot_zero(bin, _size), do: bin

  defp encode_literal_string(value) do
    [
      "(",
      escape_literal_string(value),
      ")"
    ]
  end

  defp encode_array(values) do
    encoded_values =
      values
      |> Enum.map(&encode/1)
      |> Enum.intersperse(" ")

    [
      "[",
      encoded_values,
      "]"
    ]
  end

  defp encode_dictionary(dictionary) do
    entries =
      dictionary
      |> Enum.map(fn {key, value} -> {normalize_dictionary_key(key), value} end)
      |> Enum.sort_by(&elem(&1, 0))
      |> Enum.map(fn {normalized_key, value} ->
        [
          "/",
          escape_name(normalized_key),
          " ",
          encode(value)
        ]
      end)
      |> Enum.intersperse("\n")

    [
      "<<\n",
      entries,
      "\n>>"
    ]
  end

  defp encode_stream(%Stream{} = stream) do
    {dictionary, encoded_data} = prepare_stream(stream)

    [
      encode_dictionary(dictionary),
      "\n",
      "stream\n",
      encoded_data,
      "\n",
      "endstream"
    ]
  end

  defp apply_filters(
         data,
         filters
       ) do
    Enum.reduce(
      filters,
      {
        data,
        []
      },
      fn filter,
         {
           current_data,
           applied_filters
         } ->
        apply_filter(
          filter,
          current_data,
          applied_filters
        )
      end
    )
  end

  defp apply_filter(
         :flate,
         data,
         applied_filters
       ) do
    {
      Compression.flate(data),
      applied_filters ++
        [
          {:name, "FlateDecode"}
        ]
    }
  end

  defp apply_filter(
         filter,
         _data,
         _applied_filters
       ) do
    raise ArgumentError,
          "unsupported stream filter: #{inspect(filter)}"
  end

  defp put_stream_filters(
         dictionary,
         []
       ) do
    dictionary
  end

  defp put_stream_filters(
         dictionary,
         [filter]
       ) do
    case Map.has_key?(
           dictionary,
           "Filter"
         ) do
      true ->
        dictionary

      false ->
        Map.put(
          dictionary,
          "Filter",
          filter
        )
    end
  end

  defp put_stream_filters(
         dictionary,
         filters
       ) do
    case Map.has_key?(
           dictionary,
           "Filter"
         ) do
      true ->
        dictionary

      false ->
        Map.put(
          dictionary,
          "Filter",
          filters
        )
    end
  end

  defp normalize_dictionary_key(key)
       when is_binary(key) do
    key
  end

  defp normalize_dictionary_key(key)
       when is_atom(key) do
    Atom.to_string(key)
  end

  defp normalize_dictionary_key(key) do
    raise ArgumentError,
          "PDF dictionary keys must be strings or atoms, received: " <>
            inspect(key)
  end

  defp escape_literal_string(value) do
    if needs_literal_escape?(value) do
      escape_literal_bytes(value, <<>>)
    else
      value
    end
  end

  defp needs_literal_escape?(<<>>), do: false

  defp needs_literal_escape?(<<byte, _rest::binary>>)
       when byte in [?\\, ?(, ?), ?\r, ?\n, ?\t, ?\b, ?\f],
       do: true

  defp needs_literal_escape?(<<_byte, rest::binary>>), do: needs_literal_escape?(rest)

  defp escape_literal_bytes(<<>>, acc), do: acc

  defp escape_literal_bytes(<<?\\, rest::binary>>, acc),
    do: escape_literal_bytes(rest, <<acc::binary, "\\\\">>)

  defp escape_literal_bytes(<<?(, rest::binary>>, acc),
    do: escape_literal_bytes(rest, <<acc::binary, "\\(">>)

  defp escape_literal_bytes(<<?), rest::binary>>, acc),
    do: escape_literal_bytes(rest, <<acc::binary, "\\)">>)

  defp escape_literal_bytes(<<?\r, rest::binary>>, acc),
    do: escape_literal_bytes(rest, <<acc::binary, "\\r">>)

  defp escape_literal_bytes(<<?\n, rest::binary>>, acc),
    do: escape_literal_bytes(rest, <<acc::binary, "\\n">>)

  defp escape_literal_bytes(<<?\t, rest::binary>>, acc),
    do: escape_literal_bytes(rest, <<acc::binary, "\\t">>)

  defp escape_literal_bytes(<<?\b, rest::binary>>, acc),
    do: escape_literal_bytes(rest, <<acc::binary, "\\b">>)

  defp escape_literal_bytes(<<?\f, rest::binary>>, acc),
    do: escape_literal_bytes(rest, <<acc::binary, "\\f">>)

  defp escape_literal_bytes(<<byte, rest::binary>>, acc),
    do: escape_literal_bytes(rest, <<acc::binary, byte>>)

  defp escape_name(value) do
    if regular_name?(value) do
      value
    else
      for <<byte <- value>>, into: <<>>, do: escape_name_byte(byte)
    end
  end

  defp escape_name_byte(byte) do
    if regular_name_byte?(byte) do
      <<byte>>
    else
      <<?#, hex_digit(Bitwise.bsr(byte, 4)), hex_digit(Bitwise.band(byte, 0x0F))>>
    end
  end

  defp regular_name?(<<>>), do: true

  defp regular_name?(<<byte, rest::binary>>) do
    if regular_name_byte?(byte) do
      regular_name?(rest)
    else
      false
    end
  end

  defp hex_digit(nibble) when nibble < 10, do: ?0 + nibble
  defp hex_digit(nibble), do: ?A + nibble - 10

  defp regular_name_byte?(byte) do
    byte >= 33 and
      byte <= 126 and
      byte not in [
        ?#,
        ?%,
        ?(,
        ?),
        ?/,
        ?<,
        ?>,
        ?[,
        ?],
        ?{,
        ?}
      ]
  end
end
