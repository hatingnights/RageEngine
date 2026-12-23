# Notice and attribution

RageEngine is a fork of **Cheat Engine** by Eric Heijnen ("Dark Byte"), distributed under the GNU General Public License version 2. RageEngine keeps that license for the derived code. The MCP server and stdio bridge, the MCP Manager, PE Analyzer, Data Inspector, dashboard, settings, workspace and snapshot code, the dark theme changes and the RageEngine branding were written for this fork by Rage Studios.

Kept on purpose, because they refer to the upstream project: the About dialog credit line, the upstream Patreon hint, the upstream forum link in the bundled tutorial, and the supporter/ad dialog (`frmAdConfigUnit`), which talks about upstream. Lua API names such as `getCheatEngineDir` and `CheatEngineIs64bit` keep their names so existing scripts and tables continue to work. Settings are kept under `HKCU\Software\RageEngine`, apart from those of Cheat Engine.

Removed because it only makes sense for upstream: the `versioncheck.lua` autorun script, which queried upstream's update server.

The full GPL-2.0 text is in `LICENSE`.

## Third-party components in the download

These keep their own licenses.

| Component | Files in the package | License |
|---|---|---|
| [Tiny C Compiler](https://bellard.org/tcc/) with Cheat Engine's changes, built from `RageEngine/tcclib` | `tcc64-*.dll`, `tcclib/lib/libtcc1.c` | LGPL 2.1 (`tcclib/COPYING`, shipped with the package) |
| TinyCC Windows headers (from mingw-w64 and TinyCC) | most of `include/` | public domain, as stated in the files |
| `jni.h` from the Android Open Source Project | `include/jni.h` | Apache 2.0 |
| [Lua 5.3](https://www.lua.org/) | `lua53-32.dll`, `lua53-64.dll`, `lua_extra/` | MIT |
| [LuaFileSystem](https://github.com/lunarmodules/luafilesystem) | `clibs32/lfs.dll`, `clibs64/lfs.dll` | MIT |
| [SQLite](https://sqlite.org/) | `win32/sqlite3.dll`, `win64/sqlite3.dll` | public domain |
| [libmikmod](https://mikmod.sourceforge.net/) | `libmikmod32.dll`, `libmikmod64.dll` | LGPL |
| [libipt](https://github.com/intel/libipt), Intel Processor Trace decoder | `libipt-32.dll`, `libipt-64.dll` | BSD 3-Clause |
| Microsoft Debugging Tools for Windows | `dbghelp.dll`, `symsrv.dll` in `win32/` and `win64/` | Microsoft's redistribution terms |
| Translations inherited from Cheat Engine | `languages/` | their authors'; see the files in each folder (the Italian one is LGPL 3) |

The Direct3D hooks, the Java agent DLLs, the Mono and .NET collectors and the other helper DLLs are part of Cheat Engine and fall under its license. Sources of everything RageEngine builds itself are in this repository; some DLLs and data files under `RageEngine/bin` are prebuilt binaries inherited from the upstream tree.
