# Changelog

## 2.0.0-preview.2 (unreleased)

### Added
* Settings manager (`ragesettings.pas`, `frmRageSettings.pas`, `docs/SETTINGS.md`): typed settings with ranges, search, reset per category/all, import/export, atomic save, schema migration (v0/v1 files), corrupt-file fallback. Ten settings, each wired to real behaviour.
* Dashboard (engine, process, MCP state, recent activity, quick actions), status bar (process, MCP, version), command palette (Ctrl+K), Data Inspector window, `RageEngine` menu.
* Confirmation prompt before the MCP Manager grants `analyze` or `write_workspace` (setting `security.confirm_grants`).
* LICENSE (GPL-2.0), `scripts/build.ps1` (Release/Debug), GitHub Actions CI (build and tests only, no releases).

### Fixed
* MCP port is read from settings instead of being hard-coded; audit trim no longer leaks the dropped entry.

## 2.0.0-preview.1

### Added
* `mcpcore.pas`: tool registry with metadata (category, permission, timeout, schemas), permissions, redacting audit log, bookmarks with provenance, versioned snapshots with SHA-1 integrity and diff.
* 15 MCP tools (see `docs/MCP.md`), strict argument validation against each tool's JSON schema.
* MCP Manager window: start/stop/restart, port, permissions, test connection, config export, activity monitor with filter and TSV export, workspace (bookmarks, snapshots import/export, Markdown diff).
* PE Analyzer window and `analyze_pe_file` (static, with bounds-checked parser).
* Rage Studios dark theme unit (`ragetheme.pas`).
* Tests: `tests/core_test.pas`, `tests/test_bridge.py`, live-exe `tests/runtime_mcp.ps1`; `scripts/verify.ps1`.

### Changed
* Branding: user-visible "Cheat Engine" strings replaced by RageEngine; project file renamed to `RageEngine.lpi`; new orange logo (`tools/make_logo.py`) used for the exe icon, main window and About dialog; version info set to Rage Studios / 2.0.
* Client is now dark by default (`FORCEDDARKMODE`) with the Rage palette and orange accent; MCP Manager and PE Analyzer use the client's own controls.
* MCP server: loopback bind, bearer token, no CORS, origin rejection, 1 MiB limit, protocol version negotiation, notifications return 202.
* Python bridge: CLI options, timeouts, structured errors, stderr-only diagnostics, token via environment.

### Removed
* `autorun/versioncheck.lua`: it queried upstream's update server.

### Removed from the MCP surface
* Process attach, memory read/write, scans and Lua over MCP. Code retained, unreachable, until an authorization model exists.
