# Contributing

* Build: `lazbuild --lazarusdir=C:\lazarus --bm="Release 64-Bit" RageEngine\cheatengine.lpi` (Lazarus 4.8, FPC 3.2.2).
* Verify before sending changes: `powershell -File scripts\verify.ps1 -Build`. It builds, runs the FPC and Python unit tests, then drives the real exe.
* Keep pure logic in units without engine dependencies (as `mcpcore.pas`) so it can be tested with `fpc` alone.
* Do not add MCP tools that touch other processes without a per-process authorization design.
* The project descends from Cheat Engine (GPL-2.0); keep the original license and attributions.
