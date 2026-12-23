# Settings

RageEngine has two settings windows:

* **Edit > Settings** (or the **Settings** button, top right): the settings inherited from Cheat Engine (scanning, debugger, hotkeys, Lua and so on). They are kept in the registry under `HKCU\Software\RageEngine`, apart from those of Cheat Engine.
* **RageEngine > RageEngine settings...** (or **Settings** on the dashboard): the settings of what this fork adds. They are the subject of this page.

The second group is stored at `%APPDATA%\RageEngine\settings.json`, written atomically (temp file, then replace). Only settings that change real behaviour exist. The window has a search field, **Reset category**, **Reset all**, **Import...** and **Export...**.

| Key | Default | Range | Effect |
|---|---|---|---|
| `general.show_dashboard` | false | | Open the dashboard at startup |
| `appearance.show_status_bar` | true | | Process/MCP status bar in the main window |
| `mcp.port` | 18337 | 1024-65535 | Loopback port, used the next time the server starts |
| `mcp.autostart` | false | | Start the MCP server at launch (always read-only) |
| `mcp.auto_approve` | false | | Grant AI access requests without the window, every level but `script` ([details](MCP.md#auto-approval)) |
| `mcp.auto_approve_script` | false | | With the one above: `script` too, full access to this PC |
| `security.confirm_grants` | true | | Ask before the Manager grants analyze or write_workspace |
| `security.max_request_kib` | 1024 | 16-4096 | MCP requests larger than this get HTTP 413 |
| `workspace.max_bookmarks` | 1000 | 10-5000 | In-memory bookmark limit |
| `workspace.max_snapshots` | 64 | 1-256 | In-memory snapshot limit |
| `performance.refresh_ms` | 1000 | 250-5000 | Refresh interval of dashboard, status bar, Manager |
| `logging.audit_entries` | 1000 | 100-5000 | MCP audit log size |

Invalid values are rejected in the dialog (red field, OK blocked). A corrupt file, an unknown key or an out-of-range value never prevents startup: defaults are used and the file is left untouched until you press OK.

## Migration

* v1 (`{"mcp":{"port":..,"autostart":..}}`) and v0 (flat `mcp_port`, `show_dashboard`, ...) files are mapped to the v2 keys on load.
* A file from a newer schema is ignored, not overwritten silently.

Permissions and process grants are never persisted: every start is read-only until a request is approved.

## The two auto-approval settings

They let AI clients in without asking, so they are treated differently: ticking one asks for confirmation, the second is only usable with the first (and goes off with it), **Import** never switches them on (it may switch them off), and **Reset category** / **Reset all** switch them off. A settings file edited by hand is read like any other.
