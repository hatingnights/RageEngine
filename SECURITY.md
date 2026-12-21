# Security

RageEngine is a memory analysis and reverse engineering tool for software you own or are authorized to test.

## MCP server posture

* Loopback only, bearer token per start, browser origins rejected, read-only default.
* Permissions are granted by a human in the MCP Manager and can be revoked at once.
* Tokens are redacted from the audit log (`Bearer ...` and any run of 32+ hex digits).
* Process access through MCP is disabled in this build.

Copying a config to the clipboard puts the live token there. Treat it like a password.

## Reporting

Open a private security advisory on the repository, or contact the maintainer directly. Please do not file public issues for token-handling or authentication bugs.

## Known gaps

See "Limitations" in `docs/MCP.md`.
