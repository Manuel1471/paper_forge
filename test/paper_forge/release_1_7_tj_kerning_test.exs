defmodule PaperForge.Release17TjKerningTest do
  use ExUnit.Case, async: true

  alias PaperForge.Document
  alias PaperForge.Font
  alias PaperForge.FontRegistry
  alias PaperForge.Graphics.Text
  alias PaperForge.Graphics.TextBox
  alias PaperForge.Page
  alias PaperForge.PageCompiler
  alias PaperForge.Reference

  @gid_a 10
  @gid_v 20
  @gid_f 30
  @gid_i 40
  @gid_b 50
  @gid_fi 0x0046

  defp synthetic_font(overrides \\ %{}) do
    base =
      %Font{
        key: :synthetic_ot,
        base_font: "SyntheticOT",
        family: :truetype,
        style: :regular,
        encoding: :identity_h,
        kind: :truetype,
        resource_name: "F1",
        reference: Reference.new(10, 0),
        unicode_to_gid: %{
          ?A => @gid_a,
          ?V => @gid_v,
          ?f => @gid_f,
          ?i => @gid_i,
          ?B => @gid_b,
          ?\s => 60
        },
        unicode_to_cid: %{
          ?A => 1,
          ?V => 2,
          ?f => 3,
          ?i => 4,
          ?B => 5,
          ?\s => 6
        },
        widths: %{
          @gid_a => 600,
          @gid_v => 600,
          @gid_f => 350,
          @gid_i => 280,
          @gid_b => 600,
          @gid_fi => 550,
          60 => 250
        },
        units_per_em: 1000,
        number_of_glyphs: 100,
        cid_font_reference: nil,
        to_unicode_reference: nil,
        used_glyphs: MapSet.new(),
        metrics_id: {:truetype, :synthetic_ot, "synthetic-hash"},
        kerning_pairs: %{
          {@gid_a, @gid_v} => -80,
          {@gid_v, @gid_b} => 50,
          {@gid_fi, @gid_v} => -40
        }
      }
      |> Map.put(:ligatures, %{[@gid_f, @gid_i] => @gid_fi})

    Map.merge(base, overrides)
  end

  defp base_text_options(font, extra \\ []) do
    Keyword.merge(
      [
        x: 72,
        y: 720,
        font: :synthetic_ot,
        font_instance: font,
        resource_name: "F1",
        size: 12
      ],
      extra
    )
  end

  describe "Text.command/2 TJ kerning emission" do
    test "emits TJ operator with positive +80 adjustment for negative -80 FUnit kerning pair" do
      font = synthetic_font()

      cmd =
        "AV"
        |> Text.command(base_text_options(font, kerning: true))
        |> IO.iodata_to_binary()

      assert cmd =~ "[<0001> 80 <0002>] TJ\n"
      refute cmd =~ " Tj\n"
    end

    test "emits negative TJ adjustment for positive kerning and merges unkerned runs" do
      font = synthetic_font()

      cmd =
        "BAVB"
        |> Text.command(base_text_options(font, kerning: true))
        |> IO.iodata_to_binary()

      # B+A -> 0 (merged into <00050001>), A+V -> -80 (+80 in TJ), V+B -> +50 (-50 in TJ)
      assert cmd =~ "[<00050001> 80 <0002> -50 <0005>] TJ\n"
    end

    test "scales kerning FUnits using units_per_em" do
      font = synthetic_font(%{units_per_em: 2048})

      cmd =
        "AV"
        |> Text.command(base_text_options(font, kerning: true))
        |> IO.iodata_to_binary()

      # -round(-80 * 1000 / 2048) = -round(-39.0625) = 39
      assert cmd =~ "[<0001> 39 <0002>] TJ\n"
    end

    test "falls back to standard Tj when no pairs have non-zero kerning" do
      font = synthetic_font()

      cmd =
        "BB"
        |> Text.command(base_text_options(font, kerning: true))
        |> IO.iodata_to_binary()

      assert cmd =~ "<00050005> Tj\n"
      refute cmd =~ " TJ\n"
    end
  end

  describe "Text.command/2 GSUB ligature substitution" do
    test "substitutes ligature GID in emitted hex string when ligatures: true" do
      font = synthetic_font()

      cmd =
        "fi"
        |> Text.command(base_text_options(font, ligatures: true))
        |> IO.iodata_to_binary()

      # @gid_fi = 0x0046
      assert cmd =~ "<0046> Tj\n"
      refute cmd =~ "<00030004>"
    end

    test "uses gid_to_codepoints CID mapping for substituted ligature when available" do
      font = synthetic_font(%{gid_to_codepoints: %{@gid_fi => [{0xFB01, 0x000A}]}})

      cmd =
        "fi"
        |> Text.command(base_text_options(font, ligatures: true))
        |> IO.iodata_to_binary()

      assert cmd =~ "<000A> Tj\n"
    end

    test "combines ligature substitution and post-ligature TJ kerning" do
      font = synthetic_font()

      cmd =
        "fiV"
        |> Text.command(base_text_options(font, ligatures: true, kerning: true))
        |> IO.iodata_to_binary()

      # f + i -> gid_fi (0x0046), then {gid_fi, gid_V} => -40 -> +40 in TJ
      assert cmd =~ "[<0046> 40 <0002>] TJ\n"
    end
  end

  describe "default behavior and validation" do
    test "default (kerning: false, ligatures: false) emits standard Tj unchanged" do
      font = synthetic_font()

      default_av =
        "AV"
        |> Text.command(base_text_options(font))
        |> IO.iodata_to_binary()

      explicit_false_av =
        "AV"
        |> Text.command(base_text_options(font, kerning: false, ligatures: false))
        |> IO.iodata_to_binary()

      assert default_av == explicit_false_av
      assert default_av =~ "<00010002> Tj\n"
      refute default_av =~ " TJ\n"

      default_fi =
        "fi"
        |> Text.command(base_text_options(font))
        |> IO.iodata_to_binary()

      assert default_fi =~ "<00030004> Tj\n"
    end

    test "raises ArgumentError for invalid kerning or ligatures option types" do
      font = synthetic_font()

      assert_raise ArgumentError, ~r/kerning must be a boolean/, fn ->
        Text.command("AV", base_text_options(font, kerning: :yes))
      end

      assert_raise ArgumentError, ~r/ligatures must be a boolean/, fn ->
        Text.command("fi", base_text_options(font, ligatures: "on"))
      end

      assert_raise ArgumentError, ~r/kerning must be a boolean/, fn ->
        TextBox.commands(
          "AV",
          base_text_options(font, width: 200, kerning: :yes)
        )
      end

      assert_raise ArgumentError, ~r/ligatures must be a boolean/, fn ->
        TextBox.commands(
          "fi",
          base_text_options(font, width: 200, ligatures: "on")
        )
      end
    end
  end

  describe "TextBox and PageCompiler forwarding" do
    test "TextBox.commands/2 forwards kerning and ligatures on wrapped and prewrapped paths" do
      font = synthetic_font()

      wrapped =
        TextBox.commands(
          "AV fi",
          base_text_options(font, width: 200, kerning: true, ligatures: true)
        ).commands
        |> IO.iodata_to_binary()

      assert wrapped =~ "[<0001> 80 <000200060046>] TJ\n"

      prewrapped =
        TextBox.commands(
          "AV",
          base_text_options(font, width: 200, prewrapped_lines: ["AV"], kerning: true)
        ).commands
        |> IO.iodata_to_binary()

      assert prewrapped =~ "[<0001> 80 <0002>] TJ\n"
    end

    test "PageCompiler forwards kerning and ligatures for Page.text and Page.text_box" do
      font =
        synthetic_font(%{
          subset: false,
          used_glyphs: MapSet.new([@gid_a, @gid_v, @gid_f, @gid_i, @gid_b, 60])
        })

      base_doc = Document.new()
      {font_registry, _font} = FontRegistry.put(base_doc.font_registry, font)
      document = %{base_doc | font_registry: font_registry}

      page =
        Page.new(size: {300, 300}, origin: :bottom_left)
        |> Page.text("AV", x: 20, y: 200, font: :synthetic_ot, kerning: true)
        |> Page.text("fi", x: 20, y: 180, font: :synthetic_ot, ligatures: true)
        |> Page.text_box(
          "AV",
          x: 20,
          y: 150,
          width: 200,
          font: :synthetic_ot,
          prewrapped_lines: ["AV"],
          kerning: true
        )

      {_doc, content, _resources} = PageCompiler.compile(page, document)

      assert content =~ "[<0001> 80 <0002>] TJ\n"
      assert content =~ "<0046> Tj\n"
    end
  end
end
