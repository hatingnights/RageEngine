# Changelog

## 2.0.1

### Fixed
* **The code finder and hardware breakpoints** (the known issues of 2.0.0): after *Stop*, the breakpoint could stay set in the thread that had hit it. The next write then gave the program a single step exception that nobody handled (the program showed an error or closed), and a new search on that thread recorded nothing. It happened on processors with bus lock detection, where the debug status register reads `$FFFF07F0` when idle instead of `$FFFF0FF0`, and was taken for a hit still waiting to be handled. The check is inherited from Cheat Engine.

### Tests
* `tests/runtime_debugger.ps1` follows *Find out what writes to this address* through two searches and a detach, on a 64 and a 32 bit program; `tests/debugregs_test.pas` covers the register values.

### Known issues
* Attaching the debugger to a 32 bit program now and then leaves it frozen (2 to 3 times in 50 in a test); restart the program. 2.0.0 does the same.
* Seen once, in one full test run, and not again in 160 further rounds: revoking MCP access while a write watch was running left the test program with an error.

## 2.0.0

The first stable release of RageEngine 2.

### Coming from 1.0.0 or a preview

* **Update if you run 1.0.0, preview 1 or preview 2.** The MCP server of 1.0.0 had no authentication; in previews 1 and 2 a program on your PC could crash RageEngine with a malformed request while the server ran.
* **MCP** (since preview 3): API 3.0 with 69 tools. An AI client gets a process only after you approve it, at the levels you tick. The old tool names `get_engine_info`, `get_engine_status`, `get_capabilities`, `get_diagnostics` and `get_session_info` are replaced by `get_status`. Copy the client configuration again: the stdio bridge is now an exe.
* **Look** (since preview 3): one dark theme and a rearranged main window. Colours saved by older versions are ignored once.
* **Settings from 1.0.0** are not carried over: RageEngine now keeps them under `HKCU\Software\RageEngine`, 1.0.0 shared Cheat Engine's key.
* **The fork's own windows** (preview 2): settings, dashboard, command palette and Data Inspector under the `RageEngine` menu, and a status bar.
* **New in this release:** the download now has the components the previews left out, apart from the kernel driver: the C compiler, the Mono and .NET collectors, the 32 bit helper DLLs and the tutorials.

### Added since preview 3
* 32 bit targets: the helper DLLs (speedhack, VEH debugger, `{$luacode}`, allocation hook, window hook) are built for i386 too.
* The C compiler (TCC, from `RageEngine/tcclib`): `{$C}` / `{$CCODE}` blocks, Lua `compile()` and `compileTCCLib()`. With it the speedhack is the one written in C again, as upstream; the speedhack DLL remains for targets it does not cover.
* Mono and .NET data collectors and the .NET interface, and `compileCS()` (`CSCompiler.dll`).
* The tutorials (64 and 32 bit) and the tutorial games, with RageEngine's name; the games keep their progress under RageEngine's registry key.
* `rageengine-mcp-bridge.exe`, a native stdio bridge: *Copy stdio bridge config* uses it, so MCP clients need no Python. The Python script stays in the package.
* `scripts/package.ps1` (portable zip, debug exe, `SHA256SUMS.txt`); `scripts/build.ps1` builds every component from source and leaves the project file as it was.
* A [user guide](docs/GUIDE.md), from the download to a first session on the tutorial.

### Fixed since preview 3
* MCP server: for a 32 bit process `list_modules` listed the program's own module twice.
* The DLLs no longer contain file paths of the machine that built them.

### Known issues
Seen on the tutorial; fixed in 2.0.1.
* After the code finder was used and stopped, a later search in the same session recorded nothing.
* With the debugger still attached after a code finder search, the tutorial closed when a code injection was enabled and triggered.

### Tests
* `tests/runtime_dlls.ps1` runs on a 64 and a 32 bit target and covers the C compiler and both speedhacks; `tests/runtime_components.ps1` covers Mono (with a stand-in runtime), .NET, `compileCS()` and the tutorials; `tests/runtime_mcp.ps1` runs every MCP tool flow on a 32 bit target too.
* `tests/tcc_test.pas` loads and uses the four TCC DLLs; `tests/test_bridge.py` runs against both bridges. CI is set up to run both.

## 2.0.0-preview.3 (pre-release)

### Changed: the look
* One palette, written in one place (`betterControls/ragetheme.pas`): neutral dark surfaces, a single orange accent, and green, yellow, red and blue only where they mean something. `tools/check_theme.py` (in `verify.ps1` and CI) fails on a colour written anywhere else.
* Main window rearranged: a toolbar with new monochrome icons, the result list beside the scan options, the progress bar only while a scan runs, a flat status bar, no large logo.
* Flat check boxes, radio buttons, fields, lists, headers, tabs and buttons. Unchecked boxes no longer look checked.
* Memory viewer, script editors, structure dissect and the other windows use the same colours; Consolas for addresses and code.
* Message and confirmation boxes are dark too, with the same keys and results as the Windows ones.
* Menu, list and toolbar icons are monochrome; colour is kept for delete, stop, breakpoint and run.
* Start, Stop and Revoke are enabled only when they apply; tidier *Add address* and *Pointer scan* dialogs.
* Colours saved by older versions are ignored once (fonts and every other choice are kept).
* The dashboard no longer opens at startup unless you turn the setting on.

### Added
* MCP server API 3.0: 69 tools (processes, memory, code, scans, pointer scan, structures, address table, typed writes with undo, Auto Assembler, patches, debugger watches and stepping, Lua), resources and prompts.
* Per-process access with levels (`inspect`, `modify`, `control`, `script`), approved by a person in a request window or from the menu; revoke from the menu, status bar, palette or Manager; *Undo AI changes*; *AI Access* page in the Manager.
* Opt-in auto-approval of AI access requests (off by default), with `script` as a separate option; indicator in the status bar and the Manager; a revoke by the person suspends it; imported settings never switch it on.
* MCP protocol 2026-07-28 (stateless), with 2025-11-25 and 2025-06-18; progress over SSE and cancellation.
* The stdio bridge reads the token from a session file, so client configurations survive restarts; parallel requests and cancellation.

### Changed
* The old tool names `get_engine_info`, `get_engine_status`, `get_capabilities`, `get_diagnostics` and `get_session_info` are replaced by `get_status`. `GET /mcp` answers 405. `tools/list` lists every tool whatever the access.

### Fixed
* Random crashes from the shared, unlocked node list of the AVL trees used by the symbol loader and other threads (`ragetreefix.pas`).
* MCP server: Stop and Restart froze the window until another client connected; a failed start was reported as success and blocked every later start; grants survived a restart; closing the application did not stop the server.
* MCP server: a request body longer than its `Content-Length` crashed the program before authentication.
* Starting the server no longer discards the activity log and the snapshots.
* MCP Manager and dashboard lists keep selection and scroll position; the Manager follows the configured port and refresh interval; bookmarks past the first 100 are listed and exported.
* Python bridge: non-ASCII text on Windows, and responses over 1 MiB.
* `analyze_pe_file`: UNC and device paths written with forward slashes are refused; `inspect_buffer` no longer fails on NaN.
* "DPI Aware" option (now read from RageEngine's registry key, and effective when off).
* `main.lua` and `defines.lua` are loaded from the program folder only; starting from another folder no longer shows an error.
* Speedhack, VEH debugger, `{$luacode}`, allocation hook and window hook: their DLLs are now built. The speedhack no longer requires the C compiler.
* Resuming a saved pointer scan read its settings shifted by four bytes.
* Command palette runs the command after closing; a locked settings file no longer prevents startup; trainers no longer open the dashboard or start the server.
* Exe trainer generator uses the RageEngine file names and disables the standalone size, whose second stage is not shipped.
* Missing components (C compiler, Mono/.NET collectors, kernel driver) are reported as not included; tutorial entries are hidden.
* `scripts/build.ps1` writes to `dist/build/`; `scripts/verify.ps1 -Build` builds clean; the live tests only touch their own process and restore clipboard and registry.

## 2.0.0-preview.2 (pre-release)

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
