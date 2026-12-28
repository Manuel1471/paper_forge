defmodule PaperForge.DeterministicOutputTest do
  use ExUnit.Case, async: true

  alias PaperForge.PDF.Inspection

  alias PaperForge.Flow
  alias PaperForge.Interoperability
  alias PaperForge.Page

  @standard_size 1_666
  @standard_sha256 "da7dd619834ff2fe596a71abfe58c29f80ced410de3d6ea72fb0678a4e4d9851"

  @truetype_size 11_991
  @truetype_sha256 "402e620dc2cf6a628b4c07e7fad3b1aa6a83bbf7fcfbc20b81a3299223762bf1"

  @multipage_size 1_847
  @multipage_sha256 "8120b3dc190ad3cf37bafd62aa74578854b989e0e28556b54e3e938b7686e0d6"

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
    assert Inspection.page_count(parsed) == expected_pages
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
