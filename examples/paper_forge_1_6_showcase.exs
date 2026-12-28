# Renders the PaperForge v1.6.0 executive showcase report from its declarative
# `.paperforge` template and verifies page count and native text extraction.
#
# Usage:
#   mix run examples/paper_forge_1_6_showcase.exs [output_path]

template_path = Path.join(__DIR__, "paper_forge_1_6_showcase.paperforge")
default_output = Path.expand("../output/pdf/paper_forge_1_6_showcase.pdf", __DIR__)
output_path = List.first(System.argv()) || default_output

{:ok, source} = PaperForge.Declarative.load(template_path)
{:ok, document, layout} = PaperForge.Declarative.render(source)

File.mkdir_p!(Path.dirname(output_path))
:ok = PaperForge.write(document, output_path)

reopened = PaperForge.open!(output_path)
pages = PaperForge.PDF.Inspection.page_count(reopened)

extracted =
  reopened
  |> PaperForge.PDF.Inspection.extract_text()
  |> Enum.map_join("\n", & &1.text)

bytes = File.stat!(output_path).size

unless pages == 3 and String.contains?(extracted, "Powering Clean Grids") do
  raise "Unexpected showcase verification output: pages=#{pages}"
end

IO.puts(
  "PaperForge v1.6.0 showcase rendered: #{pages} pages (#{layout.pages} layout), #{bytes} bytes -> #{output_path}"
)
