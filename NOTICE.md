# Notice and attribution

RageEngine is a fork of **Cheat Engine** by Eric Heijnen ("Dark Byte"), distributed under the GNU General Public License version 2. RageEngine keeps that license for the derived code. The MCP server, MCP Manager, PE Analyzer, workspace/snapshot code and the RageEngine branding were written for this fork by Rage Studios.

Kept on purpose, because they refer to the upstream project: the About dialog credit line, the upstream Patreon hint, the upstream forum link in the bundled tutorial, and the supporter/ad dialog (`frmAdConfigUnit`), which talks about upstream. Lua API names such as `getCheatEngineDir` and `CheatEngineIs64bit` keep their names so existing scripts and tables continue to work, and the registry location `HKCU\Software\Cheat Engine` is unchanged so existing settings carry over.

Removed because it only makes sense for upstream: the `versioncheck.lua` autorun script, which queried upstream's update server.

This repository does not yet contain a copy of the GPL-2.0 license text at its root. Add the upstream `LICENSE` file before any public release.
