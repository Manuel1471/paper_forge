defmodule PaperForge.DeterministicOutputTest do
  use ExUnit.Case, async: true

  alias PaperForge.Flow
  alias PaperForge.Interoperability
  alias PaperForge.Page

  @standard_size 1_731
  @standard_sha256 "4e03c3efda5a00c399311b3711dc90c5277242e287d64fe019cbb84edac17906"

  @truetype_size 70_741
  @truetype_sha256 "1d6c8998af8ded26418a4229a2ad5ec01ef6f43f9538e6e4d5b027c19a1a3ad9"

  @multipage_size 1_771
  @multipage_sha256 "639ce4a0a82a141712052e405fe3c2acce95d71deab1a37d4174c9530ce85ad3"

  test "standard-font wrapped prose and 1.5.1 styled table PDF is byte-for-byte deterministic" do
    assert_deterministic_pdf(&build_standard_flow_pdf/0, @standard_size, @standard_sha256, 1)
  end

  test "embedded TrueType multilingual PDF is byte-for-byte deterministic" do
    assert_deterministic_pdf(&build_truetype_pdf/0, @truetype_size, @truetype_sha256, 1)
  end

  test "multi-page Page drawing and fixed metadata PDF is byte-for-byte deterministic" do
    assert_deterministic_pdf(&build_multipage_pdf/0, @multipage_size, @multipage_sha256, 2)
  end

  defp assert_deterministic_pdf(builder, expected_size, expected_sha256, expected_pages) do
    task_a = Task.async(builder)
    task_b = Task.async(builder)

    pdf_a = Task.await(task_a)
    pdf_b = Task.await(task_b)

    assert pdf_a == pdf_b
    assert byte_size(pdf_a) == expected_size

    digest =
      :crypto.hash(:sha256, pdf_a)
      |> Base.encode16(case: :lower)

    assert digest == expected_sha256

    assert {:ok, parsed} = Interoperability.parse_pdf(pdf_a)
    assert PaperForge.page_count(parsed) == expected_pages
  end

  defp build_standard_flow_pdf do
    PaperForge.new(compress: true)
    |> PaperForge.flow(fn flow ->
      flow
      |> Flow.heading("Golden Report — Section 1")
      |> Flow.paragraph(
        "Price € — “quotes” and escaped a\\b (c) " <>
          String.duplicate("Deterministic wrapped layout prose. ", 6)
      )
      |> Flow.table(
        ["Code", "Status", "Notes"],
        [
          [
            "A-01",
            Flow.cell("Alert", border_color: PaperForge.Color.rgb(0.8, 0.1, 0.1)),
            "Check (€)"
          ],
          ["B-02", "Ready", "Normal (ok)"]
        ],
        header_font: :helvetica_bold,
        header_size: 11,
        header_line_height: 14,
        padding_x: 8,
        padding_y: 4,
        repeat_header: true
      )
    end)
    |> PaperForge.to_binary()
  end

  defp build_truetype_pdf do
    PaperForge.new(compress: true)
    |> PaperForge.register_font(:sfmono, path: "test/fixtures/fonts/SFNSMono.ttf")
    |> PaperForge.add_page(
      [size: :a4, origin: :top_left, margins: 72],
      fn page ->
        page
        |> Page.text("Latin text — Привет — Ω — € © ™", x: 72, y: 96, font: :sfmono, size: 14)
        |> Page.text_box(
          "Multilingual TrueType wrap: Привет мир Ω € © ™ café naïve résumé.",
          x: 72,
          y: 132,
          width: 240,
          font: :sfmono,
          size: 11,
          line_height: 15
        )
      end
    )
    |> PaperForge.to_binary()
  end

  defp build_multipage_pdf do
    PaperForge.new(compress: true)
    |> PaperForge.metadata(
      title: "PaperForge Golden Fixture",
      author: "QA",
      creation_date: ~U[2026-01-01 00:00:00Z],
      modification_date: ~U[2026-01-01 00:00:00Z]
    )
    |> PaperForge.add_page([size: :letter, origin: :top_left, margins: 54], fn page ->
      page
      |> Page.text("Page One Header", x: 54, y: 72, font: :helvetica_bold, size: 16)
      |> Page.table(
        [["Metric", "Value"], ["Latency", "12 ms"], ["Status", "OK"]],
        x: 54,
        y: 110,
        width: 300,
        header: true,
        font: :helvetica,
        size: 10,
        padding: 6
      )
    end)
    |> PaperForge.add_page([size: :letter, origin: :top_left, margins: 54], fn page ->
      Page.text_box(
        page,
        "Page Two body with WinAnsi specials: € • – — ™ and parentheses (1) \\ 2.",
        x: 54,
        y: 72,
        width: 220,
        font: :times_roman,
        size: 12,
        line_height: 16
      )
    end)
    |> PaperForge.to_binary()
  end
end
