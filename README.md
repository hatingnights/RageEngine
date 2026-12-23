<div align="center">

<img src="https://readme-typing-svg.demolab.com?font=JetBrains+Mono&weight=500&size=28&duration=3500&pause=1200&color=F97316&center=true&vCenter=true&width=700&lines=RageEngine.;Memory+Scanner+%26+Debugger.;Built-in+MCP+for+AI+Assistants." alt="RageEngine: memory scanner and debugger with built-in MCP" />

<p>
  <img src="https://img.shields.io/badge/Platform-Windows%20x64-F97316?style=flat-square&logo=windows&logoColor=white" alt="Windows x64" />
  <img src="https://img.shields.io/badge/Built%20With-Lazarus%204.8%20%7C%20FPC%203.2.2-181818?style=flat-square" alt="Lazarus 4.8, FPC 3.2.2" />
  <img src="https://img.shields.io/badge/MCP-JSON--RPC%202.0-5865F2?style=flat-square" alt="MCP" />
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-GPL--2.0-181818?style=flat-square" alt="GPL-2.0" /></a>
  <a href="https://github.com/hatingnights"><img src="https://img.shields.io/badge/Maintainer-hatingnights-181818?style=flat-square&logo=github" alt="Maintainer: hatingnights" /></a>
</p>

<p>
  <a href="https://github.com/hatingnights/RageEngine/releases"><b>Download</b></a> ·
  <a href="docs/GUIDE.md"><b>User guide</b></a> ·
  <a href="docs/MCP.md"><b>MCP server</b></a> ·
  <a href="#building-from-source"><b>Build</b></a> ·
  <a href="CHANGELOG.md"><b>Changelog</b></a>
</p>

<img src="docs/screenshots/main-window.png" width="640" alt="RageEngine main window with scan results and an address table" />

</div>

<br />

## Overview

**RageEngine** is a memory scanner, debugger and reverse engineering tool for Windows x64, a GPL-2.0 fork of [Cheat Engine](https://github.com/cheat-engine/cheat-engine). It adds a built-in **MCP (Model Context Protocol)** server, so that an AI assistant can scan, read, patch, debug and script a process **after you approve it in RageEngine**, and it has its own dark look.

It works on 64 bit and 32 bit processes.

<br />

## Features

<table>
<tr>
<td width="50%" valign="top">

**01 / Memory scanner**

- Exact, unknown, changed, unchanged, increased, decreased and between scans
- Bytes to 8 bytes, float, double, text, byte arrays, grouped
- Pointer scanner and structure dissect
- Cheat tables (`.CT`), freezing, hotkeys

</td>
<td width="50%" valign="top">

**02 / Debugger and code**

- Windows and VEH debuggers, breakpoints, tracing
- Disassembler, Auto Assembler, code injection
- C in scripts (`{$C}`, `{$CCODE}`, TCC) and Lua
- Speedhack, Mono and .NET tools

</td>
</tr>
<tr>
<td width="50%" valign="top">

**03 / MCP server**

- 69 tools for memory, code, scans, the address table, the debugger and Lua
- Loopback only, a new token at every start
- You approve one process and the access levels
- Activity log and undo of the changes an AI made

</td>
<td width="50%" valign="top">

**04 / Tutorials included**

- The step by step tutorial, 64 and 32 bit
- The tutorial games
- A [user guide](docs/GUIDE.md) that follows the tutorial from the first scan to code injection

</td>
</tr>
</table>

### What the fork adds, and what comes from Cheat Engine

| Added by RageEngine | Inherited from Cheat Engine |
|---|---|
| MCP server, MCP Manager, stdio bridge | Scanner, pointer scanner, structure dissect |
| Per-process approval, activity log, undo of AI changes | Debuggers, disassembler, Auto Assembler |
| One dark theme and a rearranged main window | Lua, cheat tables, forms |
| PE Analyzer, Data Inspector, dashboard, status bar, command palette (Ctrl+K), a settings window for these | TCC, speedhack, Mono and .NET tools, tutorials |

The scanning and debugging engine is Cheat Engine's work. RageEngine fixes some crashes and errors on top of it (see the [changelog](CHANGELOG.md)) and ships without the kernel driver (see [below](#not-included-and-not-tested)).

<br />

## Screenshots

<table>
<tr>
<td width="50%" valign="top" align="center">
<img src="docs/screenshots/memory-view.png" alt="Memory viewer with disassembly and hex dump" /><br />
<sub>Memory viewer</sub>
</td>
<td width="50%" valign="top" align="center">
<img src="docs/screenshots/access-request.png" alt="Window asking whether an AI client may access a process" /><br />
<sub>An AI client asks for access</sub>
</td>
</tr>
<tr>
<td width="50%" valign="top" align="center">
<img src="docs/screenshots/mcp-manager-server.png" alt="MCP Manager, server page" /><br />
<sub>MCP Manager</sub>
</td>
<td width="50%" valign="top" align="center">
<img src="docs/screenshots/tutorial.png" alt="The bundled tutorial program, step 2" /><br />
<sub>The bundled tutorial</sub>
</td>
</tr>
</table>

<br />

## Download and first run

1. From [Releases](https://github.com/hatingnights/RageEngine/releases), take `RageEngine-<version>-win64-portable.zip` and `SHA256SUMS.txt`.
2. Compare the checksum: `Get-FileHash .\RageEngine-<version>-win64-portable.zip -Algorithm SHA256`
3. Extract the whole folder somewhere you can write to. There is no installer.
4. Run `RageEngine-x86_64.exe`.

On the first start it asks which language to use, then whether you want to try the tutorial.

The binaries are **not code-signed**: Windows SmartScreen may warn, and antivirus products can flag memory tools. RageEngine starts without administrator rights; run it as administrator only if the process you work on runs that way.

New here? The [user guide](docs/GUIDE.md) goes from the download to a first successful session with the bundled tutorial.

<br />

## MCP quick start

1. In RageEngine: **MCP > Start MCP Server**.
2. Give your client the server. With Claude Code:

   ```powershell
   claude mcp add rage-engine -- "C:\path\to\rageengine-mcp-bridge.exe"
   ```

   For other clients, **MCP > MCP Manager... > Copy stdio bridge config** (or **Copy MCP Config (JSON)** for HTTP).
3. Ask the assistant to work on a program. A window appears in RageEngine: tick what you allow and press **Allow selected**.
4. **MCP > Revoke AI access** ends it, **MCP > Undo AI changes...** puts things back.

Access levels, the optional auto-approval (off by default), the tool list and troubleshooting are in [docs/MCP.md](docs/MCP.md).

<br />

## Building from source

On Windows x64 you need:

* **Lazarus 4.8** (FPC 3.2.2) with the **i386-win32 cross compiler** add-on (`lazarus-...-cross-i386-win32-win64.exe`)
* **Visual Studio 2022 or newer** with the C++ x86/x64 tools, the Windows SDK and the .NET Framework 4.x SDK and targeting pack
* for the tests, **Python 3**; for packaging, a **git** checkout

```powershell
scripts\build.ps1                 # everything, Release
scripts\build.ps1 -Config All     # Release and Debug
scripts\verify.ps1 -Build         # clean build and all tests (drives the real exe)
scripts\package.ps1               # portable zip, debug exe and SHA256SUMS.txt in dist\release\<version>
```

The build compiles the program and every component it loads at run time into `RageEngine\bin` (helper DLLs, TCC, Mono and .NET collectors, C# helpers, tutorials, MCP bridge; the list is `scripts\components.ps1`) and copies what it built to `dist\build\Release` with SHA-256 sums. Run the program from `RageEngine\bin`. Without the cross compiler, `-No32Bit` leaves the 32 bit parts out. `-Lazarus <folder>` if Lazarus is not in `C:\lazarus` (the test scripts expect it there).

See [CONTRIBUTING.md](CONTRIBUTING.md) before sending changes.

<br />

## Documentation

| Page | What is in it |
|---|---|
| [User guide](docs/GUIDE.md) | From download to a first session: attach, scan, change, freeze, pointers, Auto Assembler, C, Mono and .NET |
| [MCP server](docs/MCP.md) | Connecting a client, access levels, auto-approval, tools, protocol, troubleshooting |
| [Settings](docs/SETTINGS.md) | The settings of the fork and where they are stored |
| [Changelog](CHANGELOG.md) | What changed in each release |
| [Security](SECURITY.md) | What runs with your rights, MCP posture, how to report |
| [Contributing](CONTRIBUTING.md) | Build, tests, rules |
| [Notice](NOTICE.md) | Attribution and third-party components |

Lua: `celua.txt` in the program folder (**Help > Lua documentation**).

<br />

## Not included and not tested

**Not included**

| Part of Cheat Engine | What is unavailable |
|---|---|
| Kernel driver (`dbk64.sys`) and DBVM | kernel mode reading, writing and debugging |
| 32 bit build of the program, `standalonephase2.dat` | standalone ("Gigantic") and 32 bit exe trainers |
| ceserver (source in `RageEngine/ceserver`) | connecting to a Linux or Android machine needs a server built separately |

**Not tested, or tested only partly**

| Area | State |
|---|---|
| Mono | only against a stand-in runtime that exports the Mono functions, not a real Mono program; **IL2CPP not tested** |
| .NET | .NET Framework 4.x (64 and 32 bit) in the tests, .NET 9 (64 bit) by hand |
| ceserver | not tested; the two `linux` TCC DLLs only compile a test function |
| MCP clients | only Claude Code as a real client |
| Windows | live tests on Windows 10 x64 |
| Display scaling | 150 % only simulated |
| Inherited features outside the tests | Direct3D hooking, Java, Android and emulator menus, translations, the trainer generator |

Known limits: the Windows file, colour and font dialogs stay light, and the binaries are unsigned.

<br />

## Responsible use

RageEngine is for single-player games you own, your own software, software you are authorized to test, and research. It is **not** for online games, for getting an advantage over other people, or for bypassing anti-cheat or licence protection: it has no features to hide itself and none will be added. Changing a program's memory can crash it or damage its data, so save your work first.

<br />

## Licence and credits

GPL-2.0, see [LICENSE](LICENSE). RageEngine is based on **Cheat Engine** by Eric Heijnen ("Dark Byte") and its contributors; the MCP server and the other additions are by Rage Studios. Third-party components keep their own licences, listed in [NOTICE.md](NOTICE.md). RageEngine is not affiliated with or endorsed by the Cheat Engine project.

---

<div align="center">

<sub>Maintained by hatingnights · Rage Studios · GPL-2.0</sub>

</div>
