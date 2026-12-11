# PaperForge v1.6.0 Usage Rules

Welcome to PaperForge v1.6.0. This guide provides practical rules and patterns for Elixir and Phoenix applications.

## 1. Choosing the Right API

- **`PaperForge.Flow`**: Programmatic document layout and composition for fluid, paginated documents.
- **`PaperForge.Declarative`**: JSON/declarative template authoring (`.paperforge` files) for dynamic document generation.
- **`PaperForge.Page`**: Precise low-level vector drawing, coordinates, and custom positioning.
- **`PaperForge.open/2`**: Universal interoperability to inspect, extract, and modify existing PDFs.

## 2. Deprecation Warnings

> [!CAUTION]
> **Never** use deprecated functions in v1.6.0:
> - `PaperForge.add_flow/4` (use `PaperForge.flow/2` and document flows instead)
> - `PaperForge.layout_flow/4`
> - `PaperForge.add_table/4` (use block definitions or declarative tables)

## 3. Phoenix & Oban Production Patterns

### Phoenix Controller PDF Download
```elixir
def download_invoice(conn, %{"id" => id}) do
  pdf = Invoices.generate_pdf(id)
  
  conn
  |> put_resp_content_type("application/pdf")
  |> put_resp_header("content-disposition", "attachment; filename=\"invoice-#{id}.pdf\"")
  |> send_download({:binary, pdf})
end
```

### Chunked Streaming for Large PDFs
For large reports, stream output directly to avoid memory pressure:
```elixir
path = Path.join(System.tmp_dir!(), "report-#{Ecto.UUID.generate()}.pdf")
PaperForge.write(document, path)

conn
|> put_resp_content_type("application/pdf")
|> put_resp_header("content-disposition", "attachment; filename=\"report.pdf\"")
|> send_chunked(200)
|> then(fn conn ->
  File.stream!(path, 65_536)
  |> Enum.reduce_while(conn, fn chunk, c ->
    case chunk(c, chunk) do
      {:ok, updated_conn} -> {:cont, updated_conn}
      {:error, :closed} -> {:halt, c}
    end
  end)
end)
after
  File.rm(path)
end
```

### Supervision Tree Setup
Configure caching, circuit breakers, and task supervisors in your application supervisor:
```elixir
children = [
  {PaperForge.Cache, max_templates: 128, max_fonts: 64},
  {PaperForge.Runtime.CircuitBreaker, []},
  {Task.Supervisor, name: MyApp.TaskSupervisor}
]
```

## 4. v1.6.0 Advanced Capabilities

- **Text & Attachment Extraction**: Use `PaperForge.extract_text/2` and `PaperForge.extract_attachments/1`.
- **Incremental Updates**: Append changes efficiently with `PaperForge.write_incremental/3`.
- **Encryption**: High-security AES-128 and AES-256 encryption via `PaperForge.open/2` and protection options.
- **PDF/A-3b Compliance**: Set `icc_profile: :srgb` and attach files using `Document.attach/4` with appropriate `:relationship`.
- **Mix Tasks**: Validate templates with `mix paper_forge.validate` and render from CLI with `mix paper_forge.render`.

## 5. Security & Limits

- Keep passwords, signing keys, and secrets at write-time only in Elixir code; **never** store credentials inside `.paperforge` templates.
- Always validate declarative templates prior to runtime using `mix paper_forge.validate` and `priv/paperforge.schema.json`.
