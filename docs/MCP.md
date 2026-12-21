# RageEngine MCP server (API 2.0)

Local diagnostic and analysis endpoint. Loopback only, bearer token, read-only by default.

## Transport and security

| Property | Value |
|---|---|
| Endpoint | `http://127.0.0.1:<port>/mcp` (default port 18337), POST JSON-RPC 2.0 |
| Bind | `127.0.0.1` only. No setting exposes it to a network. |
| Auth | `Authorization: Bearer <token>`. 256-bit token from Windows BCrypt, regenerated on every start. |
| Browsers | Any request carrying an `Origin` header is rejected (403). No CORS headers are sent. |
| Body limit | 1 MiB, enforced after the body is received (see Limitations). |
| Protocol versions | `2024-11-05`, `2025-03-26`, `2025-06-18` are echoed back; others negotiate to `2025-06-18`. |
| Streaming | None. POST/response only, no SSE, no server notifications. |

## Permissions

Granted in the MCP Manager window, effective on the next request, revocable with *Revoke all now*.

| Permission | Default | Enables |
|---|---|---|
| `read` | on | engine, session and history queries, list tools |
| `analyze` | off | `analyze_pe_file`, `inspect_buffer`, `compare_snapshots` |
| `write_workspace` | off | `add_bookmark`, `save_snapshot` |

`tools/list` only shows tools the current permission set allows. Calling a hidden tool returns an `isError` result.

Process-level operations (attach, read/write memory, scans, Lua) are **not exposed** in this build. The old implementations remain in `mcpserver.pas` unreachable, pending a per-process authorization model.

## Tools

| Tool | Permission | Notes |
|---|---|---|
| `get_engine_info`, `get_engine_status`, `get_capabilities`, `get_diagnostics` | read | |
| `get_session_info`, `get_tool_history` | read | history is paged and redacted |
| `list_bookmarks`, `list_snapshots`, `get_snapshot_metadata`, `export_analysis` | read | |
| `analyze_pe_file` | analyze | static parse of a file on disk; never executed; rejects `..` and UNC paths; 512 MiB cap |
| `inspect_buffer` | analyze | hex input up to 64 KiB, explicit `little`/`big` endianness |
| `compare_snapshots` | analyze | byte-run diff, `max_runs` 1..200 |
| `add_bookmark`, `save_snapshot` | write_workspace | AI-created bookmarks are always `unverified` |

Every result is returned as `structuredContent` plus the same JSON as a text block. Unknown arguments, wrong types, missing required fields, range and enum violations fail with JSON-RPC `-32602`.

## Provenance

Bookmarks carry `provenance`: `verified`, `unverified`, `stale`, `error` or `manual`. Entries created by an MCP client are `unverified`; entries added in the UI are `manual`. Nothing promotes an entry to `verified` automatically, and this build has no UI to do so yet.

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

Import rejects a wrong `format`, an unsupported `format_version`, bad hex, or a `sha1` that does not match the bytes. SHA-1 is an integrity check against corruption, not a security boundary. Snapshots hold up to 64 KiB each, max 64 per session, in memory only.

## Client configuration

The manager's two *Copy config* buttons generate:

* **HTTP config** (`mcpServers.rage-engine.url` + `headers.Authorization`), for clients with HTTP MCP support.
* **stdio bridge config**, running `rageengine-mcp-bridge.py --url ...` with the token in `RAGEENGINE_MCP_TOKEN`, for stdio-only clients. Needs Python on `PATH`.

These formats were written from the clients' documented shapes and have **not** been tested against each client's current release.

## Limitations

* The 1 MiB limit is checked after the HTTP layer has buffered the body; FPC's `fphttpserver` offers no earlier hook.
* The per-tool timeout is advisory: an over-budget call is annotated in the audit log, not interrupted. Tools are short and synchronous, so there is nothing to cancel and the UI has no abort button.
* State (audit log, bookmarks, snapshots) is in memory and cleared when the server restarts; export before restarting.
