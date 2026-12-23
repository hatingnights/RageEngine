# Security

RageEngine is a memory analysis and reverse engineering tool for software you own or are authorized to test.

## Supported versions

Fixes go into the newest release. Previews and 1.0.0 are not patched: update. In particular, the MCP server of 1.0.0 had no authentication, and previews 1 and 2 can be crashed by a malformed request from a program on the same PC while their server runs.

## Downloads

Releases carry `SHA256SUMS.txt`; compare before you run anything. The binaries are **not code-signed**, so Windows SmartScreen may warn, and antivirus products can flag memory tools. If you prefer not to trust a binary, [build from source](README.md#building-from-source).

## What the program does with your rights

* RageEngine starts without administrator rights. Run it as administrator only when the process you work on needs it: everything it does, and everything an approved AI client does through it, then has those rights.
* The debugger, speedhack, `{$C}` / `{$luacode}` blocks, the Mono and .NET features and Auto Assembler scripts run code inside the process you opened.
* Cheat tables can contain Lua and Auto Assembler scripts. A table's script runs with your account's rights: open only tables you trust.

## MCP server posture

* Loopback only, a new bearer token at every start, browser origins rejected, read-only by default.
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

See [Limitations](docs/MCP.md#limitations) in `docs/MCP.md`.
