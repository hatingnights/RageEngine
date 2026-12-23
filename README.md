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

**RageEngine** is a Windows x64 memory scanner, debugger, and reverse-engineering suite built with **Lazarus 4.8** and **Free Pascal 3.2.2**, featuring a built-in **MCP (Model Context Protocol)** server: an AI assistant can scan, read, patch, debug and script a process, after you approve it in RageEngine (or after you opt in to auto-approval).

<br />


## What is in 2.0

* **MCP server** (API 3.0): 69 tools for memory, scans, pointer scans, the address table, Auto Assembler, the debugger and Lua. Loopback only, per-start bearer token, read-only until a process is approved (by you, or by opt-in auto-approval), access levels, undo, audit log. See [docs/MCP.md](docs/MCP.md).
* **MCP Manager**, **Dashboard**, **PE Analyzer**, **Data Inspector**, **Settings** ([docs/SETTINGS.md](docs/SETTINGS.md)), status bar and a command palette (Ctrl+K), all under the `RageEngine` and `MCP` menus.
* One dark theme with the Rage Studios accent across the program; the main window and the fork's own windows were redrawn. "Disable DarkMode Support" (or the `NOTDARK` argument) gives the Windows look.
* Based on Cheat Engine (GPL-2.0), see [NOTICE.md](NOTICE.md) and [LICENSE](LICENSE).

Build and test: `scripts\build.ps1 -Config All`, `scripts\verify.ps1`. `tests\screenshots.ps1` takes a picture of every window a person normally reaches. CI runs the unit tests and a Release build on every push.

<p><img src="docs/screenshots/main-window.png" width="560" alt="RageEngine main window" /></p>

### Not included

These parts of Cheat Engine are not shipped. The features that need them say so instead of working:

| Component | What is unavailable |
|---|---|
| TCC C compiler (`tcc*.dll`) | `{$C}` / `{$CCODE}` blocks, Lua `compile()` |
| Mono and .NET collectors | Mono dissector, .NET interface and .NET symbols |
| Kernel driver (`dbk64.sys`) | kernel mode reading, writing and debugging |
| 32-bit helper DLLs (`*-i386.dll`) | speedhack, VEH debugger and `{$luacode}` on 32-bit targets |
| Tutorials | the tutorial menu entries are hidden |
| `standalonephase2.dat`, 32-bit build | standalone ("Gigantic") exe trainers |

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

- VEH and Windows debuggers (the kernel driver is not included)
- Auto-Assembler & code injection
- Breakpoints, tracer, and register view

</td>
</tr>
<tr>
<td width="50%" valign="top">

**03 / Built-in MCP Server**

Loopback-only endpoint, started from the `MCP` menu.

- scan, read, write, patch, debug, script
- you approve each process and level, unless you opt in to auto-approval
- every call is logged; changes can be undone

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

```powershell
scripts\build.ps1
```

It builds the program and the five helper DLLs it loads at run time (speedhack, VEH debugger, `{$luacode}`, allocation hook, window hook) into `RageEngine\bin`, and copies them to `dist\build\Release` with their SHA-256 sums.

---

<div align="center">

<sub>Maintained by hatingnights · Rage Studios</sub>

</div>
