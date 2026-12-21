<div align="center">

<img src="https://readme-typing-svg.demolab.com?font=JetBrains+Mono&weight=500&size=28&duration=3500&pause=1200&color=F97316&center=true&vCenter=true&width=700&lines=RageEngine.;Memory+Scanner+%26+Debugger.;Updated+for+Lazarus+4.8." />

<p>
  <img src="https://img.shields.io/badge/Platform-Windows%20x64-F97316?style=flat-square&logo=windows&logoColor=white" />
  <img src="https://img.shields.io/badge/Built%20With-Lazarus%204.8%20%7C%20FPC%203.2.2-181818?style=flat-square" />
  <a href="https://github.com/hatingnights">
    <img src="https://img.shields.io/badge/Maintainer-hatingnights-181818?style=flat-square&logo=github" />
  </a>
</p>

</div>

<br />

## Overview

**RageEngine** is a Windows x64 memory scanner, debugger, and reverse-engineering suite based on the open-source Cheat Engine codebase, updated and patched to compile cleanly on **Lazarus 4.8** and **Free Pascal 3.2.2**.

<br />

## Features

<table>
<tr>
<td width="50%" valign="top">

**01 / Memory Scanner**

Fast multi-type memory scanning and filtering.

- Exact, unknown, and value-between scans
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

**03 / Lua Scripting Engine**

Extensible automation and custom UI tools.

- Embedded Lua 5.3 engine
- Custom forms, hotkeys, and trainers
- Full memory & process API

</td>
<td width="50%" valign="top">

**04 / Lazarus 4.8 Ready**

Patched for modern Free Pascal / Lazarus toolchains.

- `AVL_Tree` migration (`laz_avl_Tree`)
- `LazFileUtils` & `TCustomVirtualStringTree` fixes
- 64-bit Release build via `lazbuild`

</td>
</tr>
</table>

<br />

## Building from Source

Requires **Lazarus 4.8** (with FPC 3.2.2):

```bash
lazbuild --lazarusdir="C:\lazarus" --bm="Release 64-Bit" "Cheat Engine\cheatengine.lpi"
```

---

<div align="center">

<sub>Maintained by hatingnights · Rage Studios</sub>

</div>
