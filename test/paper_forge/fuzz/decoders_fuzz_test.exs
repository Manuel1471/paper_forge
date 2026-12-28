defmodule PaperForge.Fuzz.DecodersFuzzTest do
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias PaperForge.Fonts.{OpenTypeTables, TrueType}
  alias PaperForge.Images.{JPEG, PNG, VP8, WebP}
  alias PaperForge.Import.{CSS, HTMLParser}
  alias PaperForge.PDF.{Decryption, Filters, Parser}
  alias PaperForge.Security.PKCS12
  alias PaperForge.{Signature, Stream}

  @moduletag :fuzz

  @parser_opts [
    timeout: 500,
    max_file_size: 100_000,
    max_objects: 200,
    max_recursion_depth: 16,
    max_uncompressed_stream_bytes: 32_000
  ]

  describe "image decoders fuzzing" do
    property "VP8.decode/1 never raises on random or mutated keyframe bitstreams" do
      check all(payload <- one_of([binary(max_length: 256), mutated_vp8_gen()]), max_runs: 60) do
        result = VP8.decode(payload)
        assert match?({:ok, %{width: _, height: _}}, result) or match?({:error, _}, result)
      end
    end

    property "VP8 solid encode/decode round-trips across random dimensions and colors" do
      check all(
              w <- integer(1..32),
              h <- integer(1..32),
              r <- integer(0..255),
              g <- integer(0..255),
              b <- integer(0..255),
              max_runs: 50
            ) do
        webp_bin = VP8.encode_vp8_solid(w, h, {r, g, b})
        assert {:ok, decoded} = WebP.parse(webp_bin)
        assert decoded.width == w
        assert decoded.height == h
        assert byte_size(decoded.rgb_data) == w * h * 3
      end
    end

    property "WebP.parse/1 handles mutated VP8, VP8L, and VP8X+ALPH payloads safely" do
      check all(payload <- one_of([binary(max_length: 256), mutated_webp_gen()]), max_runs: 60) do
        result = WebP.parse(payload)
        assert match?({:ok, _}, result) or match?({:error, _}, result)
      end
    end

    property "WebP VP8L uncompressed encode/parse round-trips cleanly" do
      check all(
              w <- integer(1..16),
              h <- integer(1..16),
              has_alpha <- boolean(),
              r <- integer(0..255),
              g <- integer(0..255),
              b <- integer(0..255),
              a <- integer(0..255),
              max_runs: 50
            ) do
        pixel = if has_alpha, do: <<r, g, b, a>>, else: <<r, g, b>>
        pixels = :binary.copy(pixel, w * h)
        webp = WebP.encode_vp8l_uncompressed(w, h, pixels, has_alpha: has_alpha)

        assert {:ok, decoded} = WebP.parse(webp)
        assert decoded.width == w
        assert decoded.height == h
        assert decoded.has_alpha == has_alpha
      end
    end

    property "PNG.parse/1 and JPEG.parse/1 never raise on mutated container payloads" do
      check all(
              png_payload <- one_of([binary(max_length: 256), mutated_png_gen()]),
              jpeg_payload <- one_of([binary(max_length: 256), mutated_jpeg_gen()]),
              max_runs: 60
            ) do
        png_res = PNG.parse(png_payload)
        jpeg_res = JPEG.parse(jpeg_payload)
        assert match?({:ok, _}, png_res) or match?({:error, _}, png_res)
        assert match?({:ok, _}, jpeg_res) or match?({:error, _}, jpeg_res)
      end
    end
  end

  describe "font and OpenType decoders fuzzing" do
    property "TrueType.parse/2 handles random and mutated sfnt/OTTO/ttcf payloads safely" do
      check all(
              payload <- one_of([binary(max_length: 300), mutated_sfnt_gen()]),
              font_index <- integer(0..4),
              max_runs: 60
            ) do
        result = TrueType.parse(payload, font_index: font_index)
        assert match?({:ok, _}, result) or match?({:error, _}, result)
      end
    end

    property "OpenTypeTables.parse_gpos/1 and parse_gsub/1 degrade to maps on fuzzed tables" do
      check all(
              payload <- one_of([binary(max_length: 256), mutated_ot_layout_gen()]),
              max_runs: 60
            ) do
        assert is_map(OpenTypeTables.parse_gpos(payload))
        assert is_map(OpenTypeTables.parse_gsub(payload))
      end
    end
  end

  describe "PKCS12, DER, encryption, and signature fuzzing" do
    property "PKCS12.parse/2 never raises on arbitrary or DER-like malformed payloads" do
      check all(
              payload <- one_of([binary(max_length: 256), mutated_der_tlv_gen()]),
              password <- string(:printable, max_length: 24),
              max_runs: 60
            ) do
        result = PKCS12.parse(payload, password)
        assert match?({:ok, %{}}, result) or match?({:error, _}, result)
      end
    end

    property "PDF.Decryption.authenticate/3 handles malformed encrypt dicts safely" do
      check all(
              v <- integer(-1..7),
              r <- integer(-1..7),
              u <- binary(max_length: 64),
              o <- binary(max_length: 64),
              p <- integer(-1000..1000),
              password <- one_of([constant(nil), string(:printable, max_length: 16)]),
              nonce <- unique_nonce_gen(),
              max_runs: 60
            ) do
        dict = %{
          "Filter" => {:name, "Standard"},
          "V" => v,
          "R" => r,
          "U" => {:hex_string, u},
          "O" => {:hex_string, o},
          "P" => p,
          "StmF" => {:name, nonce}
        }

        result =
          try do
            {:ok, Decryption.authenticate(dict, %{}, password)}
          catch
            {:pdf_error, reason} -> {:error, reason}
          end

        assert match?({:ok, _}, result) or match?({:error, _}, result)
        assert_not_atom(nonce)
      end
    end

    property "Signature.verify/2 handles mutated ByteRange and CMS Contents safely" do
      check all(payload <- mutated_signed_pdf_gen(), max_runs: 50) do
        result = Signature.verify(payload, @parser_opts)
        assert match?({:ok, _}, result) or match?({:error, _}, result)
      end
    end
  end

  describe "PDF parser and stream filters fuzzing" do
    property "Parser.parse/2 handles mutated xref, objstm, trailers, and incremental updates" do
      check all(
              nonce <- unique_nonce_gen(),
              payload <- mutated_pdf_gen(nonce),
              max_runs: 60
            ) do
        result = Parser.parse(payload, @parser_opts)
        assert match?({:ok, _}, result) or match?({:error, _}, result)
        assert_not_atom(nonce)
      end
    end

    property "Filters.decode/2 handles fuzzed streams across all supported filters" do
      filter_gen =
        member_of([
          {:name, "FlateDecode"},
          {:name, "ASCII85Decode"},
          {:name, "ASCIIHexDecode"},
          {:name, "RunLengthDecode"},
          {:name, "LZWDecode"},
          [{:name, "ASCIIHexDecode"}, {:name, "FlateDecode"}]
        ])

      check all(
              filter <- filter_gen,
              data <- binary(max_length: 256),
              predictor <- member_of([nil, 1, 2, 10, 12, 15, 99]),
              columns <- integer(1..16),
              max_runs: 80
            ) do
        params =
          if predictor, do: %{"Predictor" => predictor, "Columns" => columns}, else: nil

        stream = Stream.new(data, dictionary: %{"Filter" => filter, "DecodeParms" => params})
        result = Filters.decode(stream, 8_192)
        assert match?({:ok, _}, result) or match?({:error, _}, result)
      end
    end
  end

  describe "HTMLParser and CSS fuzzing" do
    property "HTMLParser.parse/1 handles fuzzed HTML without raising or interning atoms" do
      check all(
              nonce <- unique_nonce_gen(),
              html <- fuzzed_html_gen(nonce),
              max_runs: 80
            ) do
        result = HTMLParser.parse(html)
        assert match?({:ok, _}, result) or result == {:error, :invalid_html}
        assert_not_atom(nonce)
      end
    end

    property "CSS.parse/2 and declarations/2 handle fuzzed CSS without interning atoms" do
      check all(
              nonce <- unique_nonce_gen(),
              css <- fuzzed_css_gen(nonce),
              strict? <- boolean(),
              max_runs: 80
            ) do
        res_parse = CSS.parse(css, strict: strict?)
        res_decl = CSS.declarations(css, strict?)
        assert match?({:ok, _}, res_parse) or match?({:error, _}, res_parse)
        assert match?({:ok, _}, res_decl) or match?({:error, _}, res_decl)
        assert_not_atom(nonce)
      end
    end
  end

  # --- Helpers & Generators ---

  defp assert_not_atom(str) do
    assert_raise ArgumentError, fn -> String.to_existing_atom(str) end
  end

  defp unique_nonce_gen do
    map(integer(100_000..9_999_999), fn n ->
      "fuzz_nonce_#{n}_#{System.unique_integer([:positive])}"
    end)
  end

  defp mutated_vp8_gen do
    gen all(
          frame_tag <- binary(length: 3),
          width <- integer(0..512),
          height <- integer(0..512),
          body <- binary(max_length: 128)
        ) do
      <<frame_tag::binary, 0x9D, 0x01, 0x2A, width::16-little, height::16-little, body::binary>>
    end
  end

  defp mutated_webp_gen do
    gen all(
          chunk_id <- member_of(["VP8 ", "VP8L", "VP8X", "ALPH"]),
          body <- binary(max_length: 128),
          declared_size <- one_of([constant(byte_size(body)), integer(0..512)])
        ) do
      chunk = <<chunk_id::binary, declared_size::32-little, body::binary>>
      riff_size = 4 + byte_size(chunk)
      <<"RIFF", riff_size::32-little, "WEBP", chunk::binary>>
    end
  end

  defp mutated_png_gen do
    gen all(
          chunk_type <- member_of(["IHDR", "IDAT", "PLTE", "tRNS", "IEND"]),
          data <- binary(max_length: 64),
          crc <- binary(length: 4)
        ) do
      <<137, 80, 78, 71, 13, 10, 26, 10, byte_size(data)::32-big, chunk_type::binary,
        data::binary, crc::binary>>
    end
  end

  defp mutated_jpeg_gen do
    gen all(
          marker <- member_of([0xC0, 0xC2, 0xE0, 0xE1, 0xDA, 0xD9]),
          body <- binary(max_length: 64)
        ) do
      <<0xFF, 0xD8, 0xFF, marker, byte_size(body) + 2::16-big, body::binary>>
    end
  end

  defp mutated_sfnt_gen do
    gen all(
          tag <- member_of([<<0, 1, 0, 0>>, "OTTO", "ttcf"]),
          count <- integer(0..16),
          rest <- binary(max_length: 180)
        ) do
      if tag == "ttcf" do
        <<"ttcf", 0x00010000::32-big, count::32-big, rest::binary>>
      else
        <<tag::binary, count::16-big, 0::16, 0::16, 0::16, rest::binary>>
      end
    end
  end

  defp mutated_ot_layout_gen do
    gen all(
          minor <- member_of([0, 1, 2]),
          script_off <- integer(0..64),
          feature_off <- integer(0..64),
          lookup_off <- integer(0..64),
          rest <- binary(max_length: 128)
        ) do
      <<1::16-big, minor::16-big, script_off::16-big, feature_off::16-big, lookup_off::16-big,
        rest::binary>>
    end
  end

  defp mutated_der_tlv_gen do
    gen all(
          tag <- member_of([0x30, 0x02, 0x04, 0x06, 0xA0, 0x31]),
          len_byte <- member_of([0x00, 0x05, 0x81, 0x82, 0x84, 0xFF]),
          body <- binary(max_length: 128)
        ) do
      <<tag, len_byte, body::binary>>
    end
  end

  defp mutated_signed_pdf_gen do
    gen all(
          br <- list_of(integer(-5..300), length: 4),
          cms <- binary(max_length: 64)
        ) do
      [a, b, c, d] = br
      hex = Base.encode16(cms)

      """
      %PDF-1.7
      1 0 obj
      << /Type /Catalog /Pages 2 0 R /AcroForm << /Fields [4 0 R] /SigFlags 3 >> >>
      endobj
      2 0 obj
      << /Type /Pages /Kids [3 0 R] /Count 1 >>
      endobj
      3 0 obj
      << /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Annots [4 0 R] >>
      endobj
      4 0 obj
      << /Type /Annot /Subtype /Widget /FT /Sig /V 5 0 R >>
      endobj
      5 0 obj
      << /Type /Sig /ByteRange [#{a} #{b} #{c} #{d}] /Contents <#{hex}> >>
      endobj
      trailer
      << /Size 6 /Root 1 0 R >>
      %%EOF
      """
    end
  end

  defp mutated_pdf_gen(nonce) do
    one_of([
      binary(max_length: 256),
      gen all(
            ver <- member_of(["1.4", "1.7", "2.0"]),
            xref_off <- integer(0..2048),
            prev_off <- integer(0..512),
            stream_body <- binary(max_length: 64)
          ) do
        """
        %PDF-#{ver}
        % comment #{nonce}
        1 0 obj
        << /Type /Catalog /Pages 2 0 R /#{nonce} [1 (str\\(x\\)) <4142> << /#{nonce} true >>] >>
        endobj
        2 0 obj
        << /Type /ObjStm /N 1 /First 4 /Length #{byte_size(stream_body)} >>
        stream
        #{stream_body}
        endstream
        endobj
        xref
        0 3
        0000000000 65535 f 
        trailer
        << /Size 3 /Root 1 0 R /Prev #{prev_off} >>
        startxref
        #{xref_off}
        %%EOF
        """
      end
    ])
  end

  defp fuzzed_html_gen(nonce) do
    one_of([
      string(:printable, max_length: 200),
      gen all(
            tag <- member_of(["div", "p", "span", "br", "img", nonce]),
            attr_val <- string(:alphanumeric, max_length: 20),
            body <- string(:printable, max_length: 40),
            close? <- boolean()
          ) do
        closing = if close?, do: "</#{tag}>", else: ""
        "<!-- #{nonce} --><#{tag} data-#{nonce}=\"#{attr_val}\">#{body}&amp;&#65;#{closing}"
      end
    ])
  end

  defp fuzzed_css_gen(nonce) do
    one_of([
      string(:printable, max_length: 200),
      gen all(
            prop <- member_of(["color", "margin", "padding", "display", nonce]),
            val <- member_of(["#fff", "10px", "var(--#{nonce}, red)", "calc(10px + 2em)", nonce]),
            at_rule <- member_of(["", "@media print { ", "@page :first { "])
          ) do
        suffix = if at_rule == "", do: "", else: " }"
        "#{at_rule}.#{nonce} > div:nth-child(2n+1) { #{prop}: #{val} !important; }#{suffix}"
      end
    ])
  end
end
