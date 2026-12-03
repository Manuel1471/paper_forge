defmodule PaperForge.Fonts.WinAnsi do
  @moduledoc false

  alias PaperForge.FontError

  @special %{
    8364 => 128,
    8218 => 130,
    402 => 131,
    8222 => 132,
    8230 => 133,
    8224 => 134,
    8225 => 135,
    710 => 136,
    8240 => 137,
    352 => 138,
    8249 => 139,
    338 => 140,
    381 => 142,
    8216 => 145,
    8217 => 146,
    8220 => 147,
    8221 => 148,
    8226 => 149,
    8211 => 150,
    8212 => 151,
    732 => 152,
    8482 => 153,
    353 => 154,
    8250 => 155,
    339 => 156,
    382 => 158,
    376 => 159
  }

  def encode!(text, font_key) when is_binary(text) do
    if ascii_only?(text) do
      text
    else
      encode_utf8(text, font_key, <<>>)
    end
  end

  defp ascii_only?(<<>>), do: true
  defp ascii_only?(<<byte, rest::binary>>) when byte < 128, do: ascii_only?(rest)
  defp ascii_only?(_binary), do: false

  defp encode_utf8(<<>>, _font_key, acc), do: acc

  defp encode_utf8(<<codepoint::utf8, rest::binary>>, font_key, acc)
       when codepoint < 128 or (codepoint >= 160 and codepoint <= 255) do
    encode_utf8(rest, font_key, <<acc::binary, codepoint>>)
  end

  defp encode_utf8(<<codepoint::utf8, rest::binary>>, font_key, acc) do
    case Map.fetch(@special, codepoint) do
      {:ok, byte} -> encode_utf8(rest, font_key, <<acc::binary, byte>>)
      :error -> raise FontError, {:missing_glyph, font_key, codepoint}
    end
  end
end
