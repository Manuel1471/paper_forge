# Stress-tests Parser, Analyzer, and TextExtractor against a directory of real-world third-party PDFs
alias PaperForge.PDF.{Analyzer, Parser, TextExtractor}

corpus_dir =
  case System.argv() do
    [dir | _] -> dir
    _ -> Path.expand("../fixtures", __DIR__)
  end

pdfs =
  corpus_dir
  |> Path.join("**/*.pdf")
  |> Path.wildcard()
  |> Enum.sort()

if pdfs == [] do
  IO.puts("No PDFs found in #{corpus_dir}")
  System.halt(1)
end

# Warmup modules so atom count baseline is stable
sample = File.read!(hd(pdfs))
_ = Parser.parse(sample)
_ = Analyzer.analyze(sample)

atoms_before = :erlang.system_info(:atom_count)

results =
  Enum.map(pdfs, fn path ->
    bytes = File.read!(path)
    name = Path.basename(path)

    {us, outcome} =
      :timer.tc(fn ->
        case Parser.parse(bytes) do
          {:ok, doc} ->
            {:ok, audit} = Analyzer.analyze(doc)
            pages = TextExtractor.extract(doc)
            {:ok, audit.page_count, length(pages)}

          {:error, reason} ->
            {:expected_error, reason}
        end
      end)

    {name, byte_size(bytes), Float.round(us / 1000, 2), outcome}
  end)

atoms_after = :erlang.system_info(:atom_count)
atom_delta = atoms_after - atoms_before

ok_count = Enum.count(results, fn {_, _, _, out} -> match?({:ok, _, _}, out) end)
err_count = length(results) - ok_count

IO.puts("=== External PDF Corpus Report (#{length(results)} files in #{corpus_dir}) ===")

Enum.each(results, fn {name, size, ms, outcome} ->
  IO.puts(
    "  #{String.pad_trailing(name, 36)} | #{String.pad_leading("#{size}", 8)} B | #{ms} ms | #{inspect(outcome)}"
  )
end)

IO.puts(
  "Summary: #{ok_count} parsed+analyzed+extracted, #{err_count} structured errors, atom_delta=#{atom_delta}"
)

if ok_count == 0 do
  IO.puts("ERROR: Zero corpus PDFs parsed successfully!")
  System.halt(1)
end

# Allow tiny bounded VM jitter (e.g., <= 5), fail on unbounded dynamic atom growth
if atom_delta > 20 do
  IO.puts("ERROR: Dynamic atom leak detected on untrusted PDF corpus (delta=#{atom_delta})")
  System.halt(1)
end
