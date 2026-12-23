# Contributing

* Build: `lazbuild --lazarusdir=C:\lazarus --bm="Release 64-Bit" RageEngine\RageEngine.lpi` (Lazarus 4.8, FPC 3.2.2).
* Verify before sending changes: `powershell -File scripts\verify.ps1 -Build`. It does a clean build, runs the FPC and Python unit tests, then drives the real exe. The live tests open windows on your desktop: close RageEngine first and keep your hands off while they run. They put your clipboard and registry settings back.
* Keep pure logic in units without engine dependencies (as `mcpcore.pas`) so it can be tested with `fpc` alone.
* Do not add MCP tools that touch other processes without a per-process authorization design.
* Colours are written only in `RageEngine\betterControls\ragetheme.pas`; `python tools/check_theme.py` fails otherwise. Use its tokens, and check what you changed with `tests\screenshots.ps1`.
* Icons are monochrome and generated (needs Pillow): after adding or changing a picture in a `.lfm`, give it a glyph in `tools/menu_icons.py` and run `python tools/make_icons.py RageEngine/ragetoolicons.pas`.
* The project descends from Cheat Engine (GPL-2.0); keep the original license and attributions.
