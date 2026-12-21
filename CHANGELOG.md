# Changelog

## 2.0.0-dev (unreleased)

### Added
* `mcpcore.pas`: tool registry with metadata (category, permission, timeout, schemas), permissions, redacting audit log, bookmarks with provenance, versioned snapshots with SHA-1 integrity and diff.
* 15 MCP tools (see `docs/MCP.md`), strict argument validation against each tool's JSON schema.
* MCP Manager window: start/stop/restart, port, permissions, test connection, config export, activity monitor with filter and TSV export, workspace (bookmarks, snapshots import/export, Markdown diff).
* PE Analyzer window and `analyze_pe_file` (static, with bounds-checked parser).
* Rage Studios dark theme unit (`ragetheme.pas`).
* Tests: `tests/core_test.pas`, `tests/test_bridge.py`, live-exe `tests/runtime_mcp.ps1`; `scripts/verify.ps1`.

### Changed
* MCP server: loopback bind, bearer token, no CORS, origin rejection, 1 MiB limit, protocol version negotiation, notifications return 202.
* Python bridge: CLI options, timeouts, structured errors, stderr-only diagnostics, token via environment.

### Removed from the MCP surface
* Process attach, memory read/write, scans and Lua over MCP. Code retained, unreachable, until an authorization model exists.
