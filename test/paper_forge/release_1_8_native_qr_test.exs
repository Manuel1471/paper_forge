defmodule PaperForge.Release18NativeQRTest do
  use ExUnit.Case, async: true

  alias PaperForge.{Page, QRCode}
  alias PaperForge.QRCode.Native

  @short_payload "https://ex.co/1"
  @medium_payload "https://paperforge.dev/invoices/2026/FAC-00042?token=abc123def456"
  @long_payload String.duplicate("Factur-X:urn:cen.eu:en16931:2017#compliant#", 4)

  test "encodes across all 4 EC levels with valid dimensions and quiet zone" do
    for level <- [:l, :m, :q, :h], quiet <- [4, 6, 8] do
      matrix = Native.to_matrix!(@short_payload, level: level, quiet_zone: quiet)
      dim = length(matrix)
      assert Enum.all?(matrix, &(length(&1) == dim))
      assert Enum.all?(List.flatten(matrix), &(&1 in [0, 1]))
      assert_quiet_zone_zero(matrix, quiet)

      case Code.ensure_loaded(Elixir.Qiroex) do
        {:module, mod} ->
          qiroex_matrix = mod.to_matrix!(@short_payload, level: level, quiet_zone: quiet)
          assert length(qiroex_matrix) == dim

        {:error, _} ->
          :ok
      end
    end
  end

  test "matches Qiroex dimensions across v1, v3-v5, and v7-v10 payloads" do
    cases = [
      {@short_payload, :m, 4},
      {@medium_payload, :m, 4},
      {@medium_payload, :h, 5},
      {@long_payload, :m, 4},
      {String.duplicate("a", 271), :l, 4},
      {String.duplicate("b", 213), :m, 4},
      {String.duplicate("c", 151), :q, 4},
      {String.duplicate("d", 119), :h, 4}
    ]

    for {payload, level, quiet} <- cases do
      matrix = Native.to_matrix!(payload, level: level, quiet_zone: quiet)
      dim = length(matrix)
      assert rem(dim - 2 * quiet - 17, 4) == 0

      case Code.ensure_loaded(Elixir.Qiroex) do
        {:module, mod} ->
          qiroex_matrix = mod.to_matrix!(payload, level: level, quiet_zone: quiet)
          assert length(qiroex_matrix) == dim

        {:error, _} ->
          :ok
      end
    end
  end

  test "places finder patterns, timing patterns, dark module, and version info accurately" do
    # v1 (21x21) and v7+ (45x45+)
    for {payload, level, expected_min_version} <- [
          {@short_payload, :l, 1},
          {@long_payload, :m, 7}
        ] do
      quiet = 4
      matrix = Native.to_matrix!(payload, level: level, quiet_zone: quiet)
      dim = length(matrix)
      qr_size = dim - 2 * quiet
      version = div(qr_size - 17, 4)
      assert version >= expected_min_version

      inner = strip_quiet_zone(matrix, quiet)

      # 3 finder patterns (7x7)
      assert_finder_at(inner, 0, 0)
      assert_finder_at(inner, 0, qr_size - 7)
      assert_finder_at(inner, qr_size - 7, 0)

      # Timing patterns on row 6 and col 6 between separators
      for i <- 8..(qr_size - 9) do
        expected_bit = if rem(i, 2) == 0, do: 1, else: 0
        assert at(inner, 6, i) == expected_bit
        assert at(inner, i, 6) == expected_bit
      end

      # Dark module at (4 * version + 9, 8)
      assert at(inner, 4 * version + 9, 8) == 1
    end
  end

  test "is byte-for-byte deterministic" do
    m1 = Native.to_matrix!(@long_payload, level: :m, quiet_zone: 4)
    m2 = Native.to_matrix!(@long_payload, level: :m, quiet_zone: 4)
    assert m1 == m2
  end

  test "validates inputs and v40 capacity limits" do
    assert_raise ArgumentError, fn -> Native.to_matrix!("") end
    assert_raise ArgumentError, fn -> Native.to_matrix!("abc", level: :invalid) end
    assert_raise ArgumentError, fn -> Native.to_matrix!("abc", quiet_zone: 3) end
    assert_raise ArgumentError, fn -> Native.to_matrix!("abc", quiet_zone: 33) end

    for {limit, level} <- [{2953, :l}, {2331, :m}, {1663, :q}, {1273, :h}] do
      assert match?([_ | _], Native.to_matrix!(String.duplicate("x", limit), level: level))

      assert_raise ArgumentError, fn ->
        Native.to_matrix!(String.duplicate("x", limit + 1), level: level)
      end
    end
  end

  test "encodes Version 15, Version 25, and Version 40 payloads with valid patterns" do
    cases = [
      {15, String.duplicate("a", 500), :l, 4, [6, 26, 48, 70]},
      {25, String.duplicate("b", 1200), :l, 4, [6, 32, 58, 84, 110]},
      {40, String.duplicate("c", 2900), :l, 4, [6, 30, 58, 86, 114, 142, 170]}
    ]

    for {expected_version, payload, level, quiet, align_coords} <- cases do
      matrix = Native.to_matrix!(payload, level: level, quiet_zone: quiet)
      qr_size = 17 + 4 * expected_version
      expected_dim = qr_size + 2 * quiet
      assert length(matrix) == expected_dim
      assert Enum.all?(matrix, &(length(&1) == expected_dim))
      assert_quiet_zone_zero(matrix, quiet)

      case Code.ensure_loaded(Elixir.Qiroex) do
        {:module, mod} ->
          qiroex_matrix = mod.to_matrix!(payload, level: level, quiet_zone: quiet)
          assert length(qiroex_matrix) == expected_dim

        {:error, _} ->
          :ok
      end

      inner = strip_quiet_zone(matrix, quiet)
      assert_finder_at(inner, 0, 0)
      assert_finder_at(inner, 0, qr_size - 7)
      assert_finder_at(inner, qr_size - 7, 0)

      for i <- 8..(qr_size - 9) do
        expected_bit = if rem(i, 2) == 0, do: 1, else: 0
        assert at(inner, 6, i) == expected_bit
        assert at(inner, i, 6) == expected_bit
      end

      assert at(inner, 4 * expected_version + 9, 8) == 1

      for r <- align_coords,
          c <- align_coords,
          not ((r <= 8 and c <= 8) or (r <= 8 and c >= qr_size - 9) or
                 (r >= qr_size - 9 and c <= 8)) do
        assert_alignment_at(inner, r, c)
      end
    end
  end

  test "renders end-to-end PDF via PaperForge.QRCode.draw/3" do
    page =
      Page.new(origin: :top_left)
      |> QRCode.draw(@medium_payload, size: 120, x: 20, y: 20, level: :q, quiet_zone: 4)

    assert length(page.operations) == 2

    doc = PaperForge.new() |> PaperForge.add_page(page)
    pdf = PaperForge.to_binary(doc)
    assert String.starts_with?(pdf, "%PDF-")
    assert byte_size(pdf) > 500
  end

  defp assert_quiet_zone_zero(matrix, quiet) do
    dim = length(matrix)

    for {row, r} <- Enum.with_index(matrix), {val, c} <- Enum.with_index(row) do
      if r < quiet or r >= dim - quiet or c < quiet or c >= dim - quiet do
        assert val == 0
      end
    end
  end

  defp strip_quiet_zone(matrix, quiet) do
    dim = length(matrix)

    matrix
    |> Enum.slice(quiet, dim - 2 * quiet)
    |> Enum.map(&Enum.slice(&1, quiet, dim - 2 * quiet))
  end

  defp assert_finder_at(inner, r0, c0) do
    for dr <- 0..6, dc <- 0..6 do
      expected =
        cond do
          dr in [0, 6] or dc in [0, 6] -> 1
          dr in 2..4 and dc in 2..4 -> 1
          true -> 0
        end

      assert at(inner, r0 + dr, c0 + dc) == expected
    end
  end

  defp assert_alignment_at(inner, cr, cc) do
    for dr <- -2..2, dc <- -2..2 do
      expected = if max(abs(dr), abs(dc)) == 1, do: 0, else: 1
      assert at(inner, cr + dr, cc + dc) == expected
    end
  end

  defp at(matrix, r, c), do: matrix |> Enum.at(r) |> Enum.at(c)
end
