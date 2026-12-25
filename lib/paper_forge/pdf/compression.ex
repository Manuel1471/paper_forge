defmodule PaperForge.Compression do
  @moduledoc """
  Compression helpers used by PDF streams.

  PDF content streams commonly use the `/FlateDecode` filter, which
  corresponds to zlib-compatible DEFLATE compression.
  """

  alias PaperForge.PerformanceCache

  @cacheable_input_bytes 256 * 1_024

  @doc """
  Compresses binary or iodata using zlib at the given compression `level` (`0..9`).

  Defaults to level `6` (the standard zlib default).

  ## Example

      compressed =
        PaperForge.Compression.flate(
          "BT /F1 12 Tf ET"
        )
  """
  @spec flate(iodata(), 0..9) :: binary()
  def flate(data, level \\ 6)

  def flate(data, 6) do
    binary = if is_binary(data), do: data, else: IO.iodata_to_binary(data)

    if byte_size(binary) <= @cacheable_input_bytes do
      PerformanceCache.fetch(:flate, binary, fn -> :zlib.compress(binary) end, 512)
    else
      :zlib.compress(binary)
    end
  end

  def flate(data, level) when is_integer(level) and level in 0..9 do
    binary = if is_binary(data), do: data, else: IO.iodata_to_binary(data)

    if byte_size(binary) <= @cacheable_input_bytes do
      PerformanceCache.fetch(
        :flate,
        {level, binary},
        fn -> compress_with_level(binary, level) end,
        512
      )
    else
      compress_with_level(binary, level)
    end
  end

  def flate(_data, level) do
    raise ArgumentError,
          "compression_level must be an integer between 0 and 9, received: #{inspect(level)}"
  end

  @doc """
  Decompresses data previously compressed with `flate/1` or `flate/2`.

  This function is mainly useful for tests and debugging.
  """
  @spec inflate(binary()) :: binary()
  def inflate(data) when is_binary(data) do
    :zlib.uncompress(data)
  rescue
    error in ErlangError ->
      reraise error, __STACKTRACE__
  end

  defp compress_with_level(binary, level) do
    z = :zlib.open()

    try do
      :ok = :zlib.deflateInit(z, level)
      compressed = :zlib.deflate(z, binary, :finish)
      :ok = :zlib.deflateEnd(z)

      case compressed do
        [single] -> single
        chunks -> IO.iodata_to_binary(chunks)
      end
    after
      :zlib.close(z)
    end
  end
end
