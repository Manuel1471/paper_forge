# PaperForge Contributor Guide (`AGENTS.md`)

Welcome to the `paper_forge` repository. This guide outlines the core architecture, verification commands, and engineering invariants for contributors and AI agents.

## Architecture Map

- `lib/paper_forge/document/`: Core document structures, pages, and global state.
- `lib/paper_forge/layout/`: Flow layout engines, pagination, and multi-column formatting.
- `lib/paper_forge/rendering/`: PDF primitive rendering and visual element positioning.
- `lib/paper_forge/pdf/`: Low-level PDF object serialization, cross-reference tables, and encryption.
- `lib/paper_forge/resources/`: Font loading, image handling, and asset caching.
- `lib/paper_forge/authoring/`: Declarative JSON template parsing, schemas, and component systems.
- `lib/paper_forge/security/`: Digital signatures, permissions, and AES-128/AES-256 encryption.
- `lib/paper_forge/runtime/`: Circuit breakers, caching layers, and supervision components.

## Verification Commands

Always run the following verification suite before submitting changes:
- `mix format --check-formatted`
- `mix compile --warnings-as-errors`
- `mix test`
- `mix test.fuzz`
- `mix credo --strict`
- `mix docs --warnings-as-errors`

## Engineering Invariants

1. **Pure Elixir & OTP**: Zero native dependencies or external binary requirements.
2. **Safe Atom Handling**: Zero dynamic atom creation from untrusted input (validate against allowed option keys and enums).
3. **Deterministic Output**: Byte-for-byte identical PDF generation for identical input states.
4. **Caller-Side Validation**: Rigorous schema validation on all options and declarative inputs.
5. **Zero Credo Warnings**: Strict adherence to code style and static analysis standards.
