# Security

RageEngine is a memory analysis and reverse engineering tool for software you own or are authorized to test.

## MCP server posture

* Loopback only, bearer token per start, browser origins rejected, read-only default.
* A process is reachable through MCP only after a person approved it in RageEngine, for that process, at the levels they ticked; revocable at once. Nothing is remembered across restarts.
* Opt-in [auto-approval](docs/MCP.md#auto-approval), off by default, removes that click: any client with the token is then granted what it asks on any unprotected process (`script` only with its own second option). It shows in the status bar, your revoke suspends it, and imported settings cannot switch it on.
* `control` (patches, scripts, debugger) runs code inside the target with your account's rights; `script` (Lua) is full access to the PC. Neither is ever preselected in the request window.
* Text sent by a client is not evaluated as Lua (Cheat Engine does that by default for unknown names and several other inputs).
* Tokens are redacted from the audit log (`Bearer ...` and any run of 32+ hex digits).

While the server runs, the current token is in `%LOCALAPPDATA%\RageEngine\mcp-session.json` (read by the bridge, deleted on stop), and *Copy MCP Config* puts it on the clipboard. Treat it like a password. The model protects the MCP channel: it cannot stop a program that already controls your desktop or runs under your account.

The access levels are described in [docs/MCP.md](docs/MCP.md#access-levels).

## Reporting

Open a private security advisory on the repository, or contact the maintainer directly. Please do not file public issues for token-handling or authentication bugs.

## Known gaps

See "Limitations" in `docs/MCP.md`.
