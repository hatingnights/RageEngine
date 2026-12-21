<div align="center">

<img src="https://readme-typing-svg.demolab.com?font=JetBrains+Mono&weight=500&size=28&duration=3500&pause=1200&color=F97316&center=true&vCenter=true&width=700&lines=RageEngine.;Memory+Scanner+%26+Debugger.;Built-in+MCP+for+AI+Assistants." />

<p>
  <img src="https://img.shields.io/badge/Platform-Windows%20x64-F97316?style=flat-square&logo=windows&logoColor=white" />
  <img src="https://img.shields.io/badge/Built%20With-Lazarus%204.8%20%7C%20FPC%203.2.2-181818?style=flat-square" />
  <img src="https://img.shields.io/badge/MCP-JSON--RPC%202.0-5865F2?style=flat-square" />
  <a href="https://github.com/hatingnights">
    <img src="https://img.shields.io/badge/Maintainer-hatingnights-181818?style=flat-square&logo=github" />
  </a>
</p>

</div>

<br />

## Overview

**RageEngine** is a Windows x64 memory scanner, debugger, and reverse-engineering suite built with **Lazarus 4.8** and **Free Pascal 3.2.2**, featuring a built-in **MCP (Model Context Protocol)** server so AI assistants can inspect processes, scan memory, patch bytes, and run Lua/Auto-Assembler scripts directly.

<br />


## What is in 2.0

* **MCP server 2.0**: loopback only, per-start bearer token, read-only by default, opt-in permissions with a confirmation prompt, schema-validated tools, redacted audit log. See [docs/MCP.md](docs/MCP.md).
* **MCP Manager**, **Dashboard**, **PE Analyzer**, **Data Inspector**, **Settings** ([docs/SETTINGS.md](docs/SETTINGS.md)), status bar and a command palette (Ctrl+K), all under the `RageEngine` and `MCP` menus.
* Dark client with the Rage Studios accent.
* Based on Cheat Engine (GPL-2.0), see [NOTICE.md](NOTICE.md) and [LICENSE](LICENSE).

Build and test: `scripts\build.ps1 -Config All`, `scripts\verify.ps1`. CI runs the unit tests and a Release build on every push.

## Features

<table>
<tr>
<td width="50%" valign="top">

**01 / Memory Scanner & AoB**

Fast multi-type memory scanning and filtering.

- Exact, changed, unchanged, increased, decreased scans
- `int32`, `int64`, `float`, `double`, `string`, `AoB`
- Pointer scanner & structure dissector

</td>
<td width="50%" valign="top">

**02 / Debugger & Disassembler**

Full x86/x64 debugging and code inspection.

- VEH, Windows, and kernel debugger support
- Auto-Assembler & code injection
- Breakpoints, tracer, and register view

</td>
</tr>
<tr>
<td width="50%" valign="top">

**03 / Built-in MCP Server**

Full AI assistant integration via `MCP` menu.

- `list_processes`, `open_process`, `list_modules`
- `read_memory`, `write_memory`, `scan_memory`, `aob_scan`
- `get_address_list`, `run_lua` (Auto-Assembler & more)

</td>
<td width="50%" valign="top">

**04 / Lazarus 4.8 Ready**

Clean 64-bit Release build via `lazbuild`.

- `AVL_Tree` & `LazFileUtils` updated
- `TCustomVirtualStringTree` support
- Ready-to-run `RageEngine-x86_64.exe` in Releases

</td>
</tr>
</table>

<br />

## Building from Source

Requires **Lazarus 4.8** (with FPC 3.2.2):

```bash
lazbuild --lazarusdir="C:\lazarus" --bm="Release 64-Bit" "RageEngine\RageEngine.lpi"
```

---

<div align="center">

<sub>Maintained by hatingnights · Rage Studios</sub>

</div>
