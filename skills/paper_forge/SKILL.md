---
name: paper-forge
description: Guide agents in building, rendering, inspecting, extracting, and transforming PDF documents using PaperForge v1.6.0 APIs, declarative JSON templates, and Elixir/Phoenix best practices.
---

# PaperForge Agent Skill (`v1.6.0`)

Use this skill when helping users design, generate, validate, extract, or transform PDF documents in Elixir and Phoenix applications using PaperForge `v1.6.0`.

## Key Capabilities & Workflows

1. **API Selection**:
   - Use `PaperForge.Flow` for programmatic layouts.
   - Use `PaperForge.Declarative` or `.paperforge` JSON templates for declarative components and pages.
   - Use `PaperForge.Page` for exact vector coordinates.
   - Use `PaperForge.open/2` for opening, inspecting, extracting text/attachments, and incremental updates.

2. **Validation & Schemas**:
   - Ensure declarative templates conform to `priv/paperforge.schema.json`.
   - Validate using `mix paper_forge.validate`.

3. **Production Phoenix Integration**:
   - Send binaries via `send_download(conn, {:binary, pdf})`.
   - Stream large reports via `File.stream!` and temporary paths with proper cleanup.
   - Configure supervision with `PaperForge.Cache`, `PaperForge.Runtime.CircuitBreaker`, and task supervisors.

4. **Prohibitions**:
   - Never recommend deprecated functions (`add_flow/4`, `layout_flow/4`, `add_table/4`).
   - Never embed passwords or encryption keys inside `.paperforge` declarative JSON templates.
