# Contributing

## Build

See [Building from source](README.md#building-from-source) for the tools you need.

* Everything: `powershell -File scripts\build.ps1` (`-Config All` for Release and Debug, `-No32Bit` without the i386 cross compiler).
* The program alone: `lazbuild --lazarusdir=C:\lazarus --bm="Release 64-Bit" RageEngine\RageEngine.lpi` (Lazarus 4.8, FPC 3.2.2).
* A release package: `powershell -File scripts\package.ps1`. The version comes from `RageEngine\rageversion.pas`.

What the build produces besides the program is listed once, in `scripts\components.ps1`: add a new component there so that build, package and tests see it.

## Verify before sending changes

`powershell -File scripts\verify.ps1 -Build`

It does a clean build, runs the FPC and Python tests, then drives the real exe (MCP server, settings, helper DLLs, components). The live tests need Lazarus in `C:\lazarus`, Python 3 and a desktop: close RageEngine first and keep your hands off while they run. They put your clipboard and registry settings back. `-SkipRuntime` leaves the live tests out.

## Rules

* Keep pure logic in units without engine dependencies (as `mcpcore.pas`) so it can be tested with `fpc` alone.
* Do not add MCP tools that touch other processes without a per-process authorization design.
* Colours are written only in `RageEngine\betterControls\ragetheme.pas`; `python tools/check_theme.py` fails otherwise. Use its tokens, and check what you changed with `tests\screenshots.ps1`.
* Icons are monochrome and generated (needs Pillow): after adding or changing a picture in a `.lfm`, give it a glyph in `tools/menu_icons.py` and run `python tools/make_icons.py RageEngine/ragetoolicons.pas`.
* Pictures in `docs/screenshots` must show no other program's windows, no user name and no local path. Look at each one before committing it.
* No anti-cheat evasion, stealth or anti-detection features.
* The project descends from Cheat Engine (GPL-2.0); keep the original license and attributions.
