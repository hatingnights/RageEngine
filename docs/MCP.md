# RageEngine MCP server (API 3.0)

A local [MCP](https://modelcontextprotocol.io/) server inside RageEngine. An AI client can use the scanner, the debugger, the Auto Assembler, the address table and Lua, on one process at a time, after a person approved it in RageEngine.

Use it only on software you own or are authorized to test. There are no stealth, anti-cheat or anti-detection features.

* [Quick start](#quick-start)
* [Connecting a client](#connecting-a-client)
* [Access levels](#access-levels)
* [The access request window](#the-access-request-window)
* [Auto-approval](#auto-approval)
* [Tools](#tools)
* [Protocol and transport](#protocol-and-transport)
* [Troubleshooting](#troubleshooting)
* [Limitations](#limitations)

## Quick start

1. In RageEngine: **MCP > Start MCP Server** (or set *Start the MCP server at launch* in **RageEngine > RageEngine settings... > MCP**).
2. Give your client the server (see [Connecting a client](#connecting-a-client)).
3. Ask the client to work on a program. It calls `request_access`; a window appears in RageEngine; you tick what you allow and press **Allow selected**.
4. To stop it: **MCP > Revoke AI access**, or click the `AI: ...` segment of the status bar. **MCP > Undo AI changes...** puts values, patches, scripts and table entries back.

You can also allow access yourself, without being asked: open the process, then **MCP > Allow AI on this process...**. If you prefer not to be asked at all, see [Auto-approval](#auto-approval).

The **MCP Manager** (**MCP > MCP Manager...**) has the same controls in one window: start, stop and restart the server, copy client configurations, test the connection, workspace permissions, the activity log, the workspace and the list of AI changes.

![MCP Manager, Server page](screenshots/mcp-manager-server.png)

## Connecting a client

While the server runs it writes `%LOCALAPPDATA%\RageEngine\mcp-session.json` (address and current token) and deletes it on stop. There are two ways in.

| | stdio bridge (recommended) | HTTP |
|---|---|---|
| The client starts | `rageengine-mcp-bridge.exe` | nothing; it connects to the running server |
| Token | read from the session file at each request | written in the client's configuration |
| After the server restarts | keeps working | copy the new token |

### Claude Code

With the bridge, once:

```powershell
claude mcp add rage-engine -- "C:\path\to\rageengine-mcp-bridge.exe"
```

Use the path of the folder you extracted RageEngine to.

Over HTTP, with the token of the running server (**MCP > Copy MCP Config (JSON)** shows it):

```powershell
claude mcp add --transport http rage-engine http://127.0.0.1:18337/mcp --header "Authorization: Bearer <token>"
```

The token changes at every server start, so this entry has to be removed (`claude mcp remove rage-engine`) and added again after a restart.

For a single session, without adding anything to your configuration, save the copied JSON to a file and start `claude --mcp-config rage-engine.json`.

`claude mcp list` shows whether the server connects. In Claude Code, `/mcp` shows its tools.

### Other clients, over stdio

**MCP Manager > Copy stdio bridge config** gives:

```json
{ "mcpServers": { "rage-engine": {
  "command": "C:\\path\\to\\rageengine-mcp-bridge.exe",
  "args": ["--url", "http://127.0.0.1:18337/mcp"] } } }
```

It holds no token. If your client keeps its configuration in another format, what matters is: run that command with those arguments as a stdio server.

Options of the bridge:

| Option | Meaning |
|---|---|
| `--url http://127.0.0.1:<port>/mcp` | refuse to talk to a server on any other port (only local addresses are accepted) |
| `--timeout <seconds>` | how long to wait for the server, 120 by default, at most 600 |
| `--session-file <path>` | read the token from another file, for a client that does not pass `LOCALAPPDATA` on |
| `--health` | check the connection and exit |

`RAGEENGINE_MCP_TOKEN`, when set, is used instead of the session file.

`rageengine-mcp-bridge.py`, beside the exe, does the same with Python 3 for those who prefer it (same options). A build of the program without the other components has only the script, and the copied configuration then names `python`.

### Other clients, over HTTP

**MCP > Copy MCP Config (JSON)**, or **Copy HTTP config** in the Manager, gives:

```json
{ "mcpServers": { "rage-engine": {
  "type": "http",
  "url": "http://127.0.0.1:18337/mcp",
  "headers": { "Authorization": "Bearer <token>" } } } }
```

For any client that speaks Streamable HTTP, give it that URL and that header. The clipboard now holds your token: do not paste it anywhere else.

### What has been tried

The protocol tests in `tests/`, both bridges against a test server, a scripted client driving the real program with 64 and 32 bit targets, and Claude Code as a real client over the Python bridge, the native bridge and HTTP. No other MCP client application was tried: the configuration shapes above are what RageEngine copies, and another client may expect different keys.

## Access levels

| Level | How it is given | What it allows |
|---|---|---|
| `read` | always | status, process list, workspace lists, history, Lua documentation search, asking for access |
| `analyze` | request window or Manager checkbox | analysing PE files on disk, inspecting byte buffers, comparing snapshots |
| `write_workspace` | request window or Manager checkbox | bookmarks and snapshots typed by the client |
| `inspect` | request window, one process | reading memory and code, scans, pointer scans, structures, table listing |
| `modify` | request window, one process | writing values, the address table, freezing, saving and loading tables, symbols |
| `control` | request window, one process | patching code, Auto Assembler, debugger, breakpoints, pause, allocations |
| `script` | request window, one process | `execute_lua`, scripts and tables that run Lua or read files |

Rules:

* `inspect` to `script` are granted for one process, identified by process id, creation time and path. The levels are independent: `modify` does not include `inspect`.
* RageEngine itself, other copies of it and the Windows critical processes are never granted.
* The grant ends when you revoke it, the process ends, RageEngine opens another process, or the server stops or restarts. Freezes and pauses made by the client are undone, scans are closed, its breakpoints are removed and a debugger it attached is detached. Written values, patches and enabled scripts stay, listed in the Manager (*AI Access* page) until you undo them.
* Nothing is remembered: after a restart every client starts from `read`.
* A granted client works with RageEngine's rights. If you started RageEngine as administrator, so does the client.

## The access request window

![An AI client asks for access](screenshots/access-request.png)

It shows the name the client gave itself, the reason it gave, the process (name, id and path) and one box per level asked for. The name and the reason are whatever the client says: the process is what you should check.

* `control` and `script` are never preselected.
* **Deny** is the default button. The boxes and **Allow selected** become usable after 1.5 seconds, so a click meant for something else can neither tick a level nor allow it.
* The window stays on top without taking the keyboard focus.
* Closing it is a refusal. After a refusal, new requests are refused for 60 seconds (allowing from the menu ends the pause).
* One request can be pending at a time.

## Auto-approval

Off by default. **RageEngine > RageEngine settings... > MCP**:

* **Auto-approve AI access requests**: requests are granted without the window, every level except `script`. Any AI client that holds the server token can then attach to any process that is not protected (browsers and password managers included) and read or change it without asking you.
* **Also auto-approve script** (only with the first one on): `script` too, which is full access to the PC.

`control` alone already runs code with your account's rights. Leave both off unless you accept that.

Turning either on asks for confirmation. A request that needs `script` while only the first is on gets the other levels; asking for `script` again shows the usual window.

It is the same grant as pressing *Allow*: same identity check, protected processes still refused, one process at a time, everything in the activity log with client `auto`, and RageEngine opens the process (switching away from the one you had open: its enabled table entries are marked off, as when you allow it by hand; it waits while your own scan is running). `get_access_status` reports `auto_approval` (`off`, `on`, `on_with_script`, `suspended`) and `approved_automatically`.

While it is on, the status bar says so (click it to turn it off; the bar is shown even if you hid it) and so does the *AI Access* page of the Manager (*Turn off auto-approval*).

**A revoke by you sticks.** *Revoke AI access*, *Revoke all now* or unticking a workspace permission suspends auto-approval: requests are asked again until you press *Resume auto-approval* on the AI Access page, tick the option again, or restart the server. A client giving back its own access (`release_access`) does not suspend it.

The two options are never switched on by importing a settings file, and *Reset* switches them off.

## What the levels mean

* **`control` runs code inside the target.** A patch or script can make that process do anything your Windows account can do.
* **`script` is full access to the PC**, not limited to the process: Cheat Engine Lua can start programs, read and write files and open other processes (which ends the grant).
* The model protects the MCP channel. A program that can control your desktop could press **Allow** itself (or switch auto-approval on), and a program running under your account could read the session file or edit the settings file.

## Tools

69 tools. Names, parameters and limits are in `tools/list`; every tool is listed whatever the current access, and a call without the needed level returns an error that says how to ask.

| Level | Tools |
|---|---|
| `read` | `get_status`, `list_processes`, `request_access`, `get_access_status`, `release_access`, `get_job`, `cancel_job`, `get_tool_history`, `lua_api_search`, `list_bookmarks`, `list_snapshots`, `get_snapshot_metadata`, `export_analysis` |
| `analyze` | `analyze_pe_file`, `inspect_buffer`, `compare_snapshots` |
| `write_workspace` | `add_bookmark`, `save_snapshot` |
| `inspect` | `get_process_info`, `list_modules`, `list_memory_regions`, `resolve_address`, `read_memory`, `read_values`, `disassemble`, `assemble` (bytes only), `find_symbols`, `snapshot_memory`, `dissect_structure`, `compare_structures`, `scan_start`, `scan_next`, `scan_results`, `scan_close`, `scan_undo`, `aob_scan`, `aob_signature`, `pointer_scan_start`, `pointer_scan_results`, `pointer_scan_rescan`, `pointer_scan_close`, `table_list` |
| `modify` | `write_memory`, `list_changes`, `undo_change`, `table_add`, `table_update`, `table_remove`, `table_save`, `table_load`, `register_symbol` |
| `control` | `aa_check`, `aa_enable`, `aa_disable`, `patch_code`, `aa_generate_injection`, `allocate_memory`, `free_memory`, `pause_process`, `resume_process`, `debugger`, `watch_start`, `watch_results`, `watch_stop`, `debug_break`, `debug_context`, `debug_step`, `debug_continue` |
| `script` | `execute_lua` |

Some calls need more than the level of the tool: an Auto Assembler script (run directly or stored in a table entry) with `{$lua}`, `{$luacode}`, `{$c}`, `LUACALL`, `include`, `loadbinary`, `loadlibrary`, registered or Mono/Java commands or `$name` references, and a `.CT` file with Lua, forms, embedded files or computed addresses all need `script`.

`table_save` and `table_load` take a plain file name, not a path, and work in RageEngine's cheat tables folder.

Also: **resources** `rageengine://status`, `audit`, `modules`, `table`, `memory/{address}{?size}`, `disasm/{address}{?count}`, `docs/lua{?page}`, `docs/auto-assembler`; **prompts** `find_value`, `find_what_writes_and_patch`, `stable_pointer_path`, `analyze_structure`.

### Addresses and values

* Addresses are expressions: `0x7FF6A0001000`, `program.exe+1A2B`, `"my program.exe"+10`, a symbol, `[[program.exe+2F0]+18]+4`. Numbers are hexadecimal.
* Client text is **never evaluated as Lua**. Cheat Engine normally runs unknown names, `$variables`, non-numeric scan values and some table fields as Lua; for everything a client sends, that fallback is switched off and the input is checked first.
* Types: `i8 u8 i16 u16 i32 u32 i64 u64 f32 f64 string_utf8 string_utf16 bytes`; scans also take `all` and `grouped`. 64-bit numbers are returned as strings.

### Long operations

Scans, pointer scans and similar wait up to `wait_ms` (default 10 s, at most 45 s) and then return a `job_id` for `get_job` / `cancel_job`. With a progress token the server streams progress over SSE, and closing the connection (current protocol) or `notifications/cancelled` (older ones) cancels. While a dialog is open in RageEngine, tools that touch the process answer `busy_ui`.

## Protocol and transport

| Property | Value |
|---|---|
| Endpoint | `http://127.0.0.1:<port>/mcp` (default 18337), `POST` only |
| Protocol versions | `2026-07-28` (stateless: `_meta` and `Mcp-*` headers), and `2025-11-25` / `2025-06-18` with `initialize` |
| Sessions | none; state is held in explicit handles (`scan_id`, `watch_id`, `job_id`, `change_id`) |
| Bind | `127.0.0.1` only; no setting exposes it to a network |
| Auth | `Authorization: Bearer <token>`, 256 bits from Windows BCrypt, new at every start |
| Browsers | any `Origin` header is rejected (403); the `Host` header must be the loopback address |
| Limits | request 1 MiB (setting, 413 before the body is read), headers 16 KiB, 10 s to arrive, 100 requests/s (burst 200), 8 tool calls at once, result 60 KiB, 8 running jobs, 4 open scans, 4 pointer scans, 4 watches |

Errors a model can act on come back as tool results with `isError` and `{code, message, hint}` (`no_access`, `tier_required`, `process_exited`, `process_changed`, `invalid_address`, `invalid_argument`, `read_failed`, `conflict`, `busy_ui`, `timeout`, ...). Protocol mistakes are JSON-RPC errors.

Every call, grant, refusal and revocation is in the activity log (Manager, `get_tool_history`), with client name, level, target and a redacted summary. The log lives as long as RageEngine does.

## Troubleshooting

Check the connection from a terminal first, with the server running:

```powershell
.\rageengine-mcp-bridge.exe --health
```

It prints the server's answer and exits with 0, or says what failed.

| What you see | Cause and fix |
|---|---|
| `The RageEngine MCP server is not running` | Start it: **MCP > Start MCP Server**. If it runs, the client may not pass `LOCALAPPDATA` to the bridge: use `--session-file`. |
| `The running RageEngine server is on port N, not the configured one` | The `--url` in the client's configuration has another port. Copy the configuration again, or remove `--url`. |
| `The server refused the token`, or HTTP `401` | With HTTP the token changed at the last start: copy the configuration again. With the bridge, check that `RAGEENGINE_MCP_TOKEN` is not set to an old value. |
| `403` | The request had an `Origin` header (it came from a web page) or a `Host` other than the loopback address. Neither is accepted. |
| The server does not start (the Manager says `Start failed`) | Usually another program, or a second RageEngine, has the port. Set another port in **RageEngine settings > MCP** and copy the configuration again. |
| `no_access` or `tier_required` | The client has to call `request_access`, and you have to approve it. Or use **MCP > Allow AI on this process...**. |
| `busy_ui` | A dialog is open in RageEngine. Close it. |
| `process_exited` or `process_changed` | The program ended or was restarted: the grant is over, ask again. |
| `Access to <name> is never granted` | RageEngine and the Windows critical processes are protected. |
| The request window does not appear | It waits while another RageEngine dialog is open. After a refusal there is a 60 second pause. |
| Access is refused for a process you can see | The process may run as administrator while RageEngine does not. Start RageEngine as administrator if you need that process. |

## Limitations

* One target process at a time.
* `execute_lua` has a time limit (10 s, at most 45) that stops Lua code, not an engine call that blocks.
* `scan_next` with `increased` / `decreased` compares integers as unsigned, like the GUI.
* `before` in `disassemble` is a heuristic on x86.
* The pointer scan is the server's own (up to 7 levels, bounded memory); it does not read or write the GUI scanner's files.
* Kernel mode is not included. The Mono and .NET features have no tools of their own: they are reached through `execute_lua`.
* The audit log, bookmarks, snapshots and change list are in memory only.

## Snapshot format (version 1)

```json
{
  "format": "rageengine-snapshot",
  "format_version": 1,
  "id": 1, "name": "...", "session": "...", "created": "2026-12-21T02:20:34",
  "size": 10, "sha1": "<hex>", "integrity": true, "note": "",
  "hex": "00112233445566778899"
}
```

Import rejects a wrong `format`, an unsupported `format_version`, bad hex, or a `sha1` that does not match the bytes. SHA-1 is an integrity check, not a security boundary. Snapshots hold up to 64 KiB each, max 64, in memory.
