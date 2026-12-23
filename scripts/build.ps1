# Builds everything RageEngine ships from the sources in this repository into RageEngine\bin, where it
# runs from: the program, the helper DLLs, the C compiler (TCC), the Mono and .NET collectors, the
# tutorials and the MCP stdio bridge (the list is in components.ps1). A copy with SHA-256 sums goes to
# dist\build\<config>\ (never dist\release, which holds release artifacts).
# All lazbuild modes of the program write the same files, so builds are clean (-B) and sequential.
#
# Needs Lazarus 4.x with FPC 3.2.2 and its i386-win32 cross compiler add-on, and Visual Studio 2022 or
# newer with the C++ x86/x64 tools, the Windows SDK and the .NET Framework 4.x SDK and targeting pack.
param(
  [ValidateSet('Release', 'Debug', 'All')][string]$Config = 'Release',
  [string]$Lazarus,
  [switch]$No32Bit    # leave the FPC 32-bit parts out: there is no i386 cross compiler
)
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
$src = "$root\RageEngine"
$bin = "$src\bin"
$obj = "$root\dist\build\obj"
$modes = @{ Release = 'Release 64-Bit'; Debug = 'debug-nomt 64-bit' }
. "$PSScriptRoot\components.ps1"

# ---- tools -------------------------------------------------------------------------------------
if (-not $Lazarus) {
  $Lazarus = 'C:\lazarus'
  if (-not (Test-Path "$Lazarus\lazbuild.exe")) {
    $found = Get-Command lazbuild.exe -ErrorAction SilentlyContinue
    if (-not $found) { throw 'lazbuild.exe not found: pass -Lazarus <folder>' }
    $Lazarus = Split-Path $found.Source
  }
}
$fpcBin = Resolve-Path "$Lazarus\fpc\*\bin\x86_64-win64" -ErrorAction SilentlyContinue | Select-Object -Last 1 -ExpandProperty Path
if (-not $fpcBin) { throw "FPC not found under $Lazarus\fpc" }
if (-not $No32Bit -and -not (Test-Path "$fpcBin\ppc386.exe")) {
  throw "the i386-win32 cross compiler is missing ($fpcBin\ppc386.exe): install the Lazarus cross-i386-win32 add-on, or pass -No32Bit to leave the 32-bit parts out"
}

$vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
if (-not (Test-Path $vswhere)) { throw 'Visual Studio with the C++ tools is required (vswhere.exe not found)' }
$vsNeeds = '-products', '*', '-requires', 'Microsoft.VisualStudio.Component.VC.Tools.x86.x64', '-property', 'installationPath'
$vs = & $vswhere -latest @vsNeeds
if (-not $vs) { $vs = & $vswhere -latest -prerelease @vsNeeds }
if (-not $vs) { throw 'no Visual Studio with the C++ x86/x64 tools was found' }
$csc = "$vs\MSBuild\Current\Bin\Roslyn\csc.exe"
if (-not (Test-Path $csc)) { throw "C# compiler not found: $csc" }
$kits = "${env:ProgramFiles(x86)}\Windows Kits\NETFXSDK"
$netfxSdk = Get-ChildItem $kits -Directory -ErrorAction SilentlyContinue |
  Where-Object { Test-Path "$($_.FullName)\Include\um\metahost.h" } | Sort-Object { [version]$_.Name } | Select-Object -Last 1
if (-not $netfxSdk) { throw ".NET Framework SDK not found under $kits" }
$refRoot = "${env:ProgramFiles(x86)}\Reference Assemblies\Microsoft\Framework\.NETFramework"
$netfxRef = Get-ChildItem $refRoot -Directory -Filter 'v4*' -ErrorAction SilentlyContinue |
  Where-Object { Test-Path "$($_.FullName)\mscorlib.dll" } | Sort-Object { [version]$_.Name.TrimStart('v') } | Select-Object -Last 1
if (-not $netfxRef) { throw ".NET Framework 4.x targeting pack not found under $refRoot" }

# runs a compiler; its output is shown only when it fails
function Invoke-Tool([string]$what, [string]$exe, [string[]]$arguments) {
  $ErrorActionPreference = 'Continue'
  $output = & $exe @arguments 2>&1
  if ($LASTEXITCODE -ne 0) {
    $output | ForEach-Object { "$_" } | Write-Host
    throw "build failed: $what"
  }
}

# runs the script with the environment of the MSVC tools for x64 or x86
$vcEnvironment = @{}
function Invoke-WithVc([string]$arch, [scriptblock]$body) {
  if (-not $vcEnvironment[$arch]) {
    $batch = "$obj\vcvars-$arch.cmd"
    Set-Content -Path $batch -Encoding ascii -Value @(
      # vcvarsall itself looks for vswhere.exe on the PATH
      '@set "PATH=%PATH%;%ProgramFiles(x86)%\Microsoft Visual Studio\Installer"'
      "@call `"$vs\VC\Auxiliary\Build\vcvarsall.bat`" $arch >nul"
      '@if errorlevel 1 exit /b 1'
      '@set')
    $lines = & $batch
    if ($LASTEXITCODE -ne 0) { throw "vcvarsall $arch failed" }
    $vcEnvironment[$arch] = @($lines)
  }
  $saved = @{}
  Get-ChildItem env: | ForEach-Object { $saved[$_.Name] = $_.Value }
  try {
    foreach ($line in $vcEnvironment[$arch]) {
      $at = $line.IndexOf('=')
      if ($at -gt 0) { Set-Item "env:$($line.Substring(0, $at))" $line.Substring($at + 1) }
    }
    & $body
  } finally {
    Get-ChildItem env: | Where-Object { -not $saved.ContainsKey($_.Name) } | ForEach-Object { Remove-Item "env:$($_.Name)" }
    foreach ($name in $saved.Keys) { Set-Item "env:$name" $saved[$name] }
  }
}

function Invoke-Lazbuild([string]$mode, [string]$project) {
  Invoke-Tool "$project ($mode)" "$Lazarus\lazbuild.exe" @('-B', "--lazarusdir=$Lazarus", "--bm=$mode", "$src\$project")
}

# ---- start clean: nothing left from an earlier build can end up in a package ----------------------
$built = @(Get-RageBuiltFiles $root -No32Bit:$No32Bit)
foreach ($f in @(Get-RageBuiltFiles $root)) {
  if (Test-Path "$bin\$f") { Remove-Item -Force "$bin\$f" }
}
Remove-Item -Recurse -Force $obj -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force $obj, "$bin\autorun\dlls", "$bin\badassets" | Out-Null

# ---- helper DLLs ---------------------------------------------------------------------------------
foreach ($name in $RageHelpers.Keys) {
  $project, $mode64, $mode32 = $RageHelpers[$name]
  Write-Host "== $name"
  Invoke-Lazbuild $mode64 $project
  if (-not $No32Bit) { Invoke-Lazbuild $mode32 $project }
}

# ---- TCC ------------------------------------------------------------------------------------------
Write-Host '== TCC'
# tcclib\.gitignore leaves config.h out of the repository: write it, as tcclib's own build does
$version = (Get-Content "$src\tcclib\VERSION" -Raw).Trim()
Set-Content -Path "$src\tcclib\config.h" -Encoding ascii -Value @(
  "#define TCC_VERSION `"$version`""
  '#ifdef TCC_TARGET_X86_64'
  '#define TCC_LIBTCC1 "libtcc1-64.a"'
  '#else'
  '#define TCC_LIBTCC1 "libtcc1-32.a"'
  '#endif')
Invoke-WithVc 'x64' {
  foreach ($dll in $RageTcc.Keys) {
    $name = [IO.Path]::GetFileNameWithoutExtension($dll)
    $defines = $RageTcc[$dll] | ForEach-Object { "/D$_" }
    # /d1trimfile: the paths of the machine that builds stay out of the DLL (__FILE__ in assertions)
    Invoke-Tool $dll 'cl.exe' (@('/nologo', '/O2', '/MT', '/LD', '/W0', '/DLIBTCC_AS_DLL', '/D_WINDOWS', '/D_CRT_SECURE_NO_WARNINGS', "/d1trimfile:$src") +
      $defines + @("/Fo$obj\$name.obj", "/Fe$bin\$dll", "$src\tcclib\libtcc.c", '/link', "/IMPLIB:$obj\$name.lib"))
  }
}

# ---- Mono and .NET collectors ---------------------------------------------------------------------
Write-Host '== Mono and .NET collectors'
foreach ($target in @(@('x64', '64', 'x64'), @('x86', '32', 'x86'))) {
  $arch, $bits, $libdir = $target
  Invoke-WithVc $arch {
    New-Item -ItemType Directory -Force "$obj\mono$bits", "$obj\dotnet$bits" | Out-Null
    $mono = "$src\MonoDataCollector\MonoDataCollector"
    Invoke-Tool "MonoDataCollector$bits.dll" 'cl.exe' @('/nologo', '/O2', '/MT', '/EHa', '/LD', '/W1',
      '/DWIN32', '/DNDEBUG', '/D_WINDOWS', '/D_USRDLL', '/DMONODATACOLLECTOR_EXPORTS', '/D_MBCS', "/I$src\Common",
      "/Fo$obj\mono$bits/", "/Fe$bin\autorun\dlls\MonoDataCollector$bits.dll",
      "$src\Common\Pipe.cpp", "$mono\CMemStream.cpp", "$mono\dllmain.cpp", "$mono\MonoDataCollector.cpp",
      "$mono\PipeServer.cpp", "$mono\stdafx.cpp",
      '/link', "/DEF:$mono\exports.def", '/SUBSYSTEM:WINDOWS', "/IMPLIB:$obj\mono$bits\MonoDataCollector.lib",
      'user32.lib', 'advapi32.lib')
    $dotnet = "$src\DotNetDataCollector\DotNetDataCollector"
    Invoke-Tool "DotNetDataCollector$bits.exe" 'cl.exe' @('/nologo', '/O2', '/MT', '/EHsc', '/W1',
      '/DWIN32', '/DNDEBUG', '/D_WINDOWS', '/DUNICODE', '/D_UNICODE', "/I$src\Common", "/I$($netfxSdk.FullName)\Include\um",
      "/Fo$obj\dotnet$bits/", "/Fe$bin\DotNetDataCollector$bits.exe",
      "$src\Common\Pipe.cpp", "$dotnet\DotNetDataCollector.cpp", "$dotnet\MyICLRDebuggingLibraryProvider.cpp",
      "$dotnet\MyICorDebugDataTarget.cpp", "$dotnet\PipeServer.cpp", "$dotnet\stdafx.cpp",
      '/link', '/SUBSYSTEM:WINDOWS', "/LIBPATH:$($netfxSdk.FullName)\Lib\um\$libdir",
      'shlwapi.lib', 'CorGuids.lib', 'mscoree.lib', 'user32.lib', 'advapi32.lib', 'ole32.lib')
  }
}
$references = 'mscorlib', 'System', 'System.Core', 'Microsoft.CSharp' | ForEach-Object { "/r:$($netfxRef.FullName)\$_.dll" }
$cscOptions = @('/nologo', '/noconfig', '/nostdlib', '/target:library', '/platform:anycpu', '/optimize', '/deterministic') + $references
Invoke-Tool 'DotNetInterface.dll' $csc ($cscOptions + @("/out:$bin\autorun\dlls\DotNetInterface.dll", "$src\DotNetInvasiveDataCollector\PipeServer.cs"))
$compiler = "$src\DotNetCompiler\CSCompiler\CSCompiler"
Invoke-Tool 'CSCompiler.dll' $csc ($cscOptions + @("/out:$bin\CSCompiler.dll", "$compiler\Class1.cs", "$compiler\Properties\AssemblyInfo.cs"))

# ---- tutorials -------------------------------------------------------------------------------------
Write-Host '== tutorials'
Invoke-Lazbuild 'release 64-Bit' 'Tutorial\tutorial.lpi'
if (-not $No32Bit) { Invoke-Lazbuild 'release 32-Bit' 'Tutorial\tutorial.lpi' }
Invoke-Lazbuild 'Release 64' 'Tutorial\graphical\project1.lpi'
Copy-Item "$src\Tutorial\graphical\badassets\*.png" "$bin\badassets" -Force

# ---- MCP stdio bridge --------------------------------------------------------------------------------
Write-Host '== MCP stdio bridge'
New-Item -ItemType Directory -Force "$obj\bridge" | Out-Null
Invoke-Tool $RageBridge "$fpcBin\fpc.exe" @('-Mobjfpc', '-Sh', '-B', '-O3', '-XX', '-CX', '-Xs', "-FE$bin", "-FU$obj\bridge",
  "$src\mcpbridge\rageengine-mcp-bridge.lpr")

$missing = $built | Where-Object { -not (Test-Path "$bin\$_") }
if ($missing) { throw "built, but not where expected: $($missing -join ', ')" }

# ---- the program ------------------------------------------------------------------------------------
$files = @('RageEngine-x86_64.exe') + $built
$project = "$src\RageEngine.lpi"
$todo = if ($Config -eq 'All') { 'Debug', 'Release' } else { @($Config) }
foreach ($c in $todo) {
  Write-Host "== $c ($($modes[$c]))"
  # lazbuild counts builds in the project file: a build must not change a tracked file
  $saved = [IO.File]::ReadAllBytes($project)
  try { Invoke-Lazbuild $modes[$c] 'RageEngine.lpi' }
  finally { [IO.File]::WriteAllBytes($project, $saved) }
  $dest = Join-Path $root "dist\build\$c"
  Remove-Item -Recurse -Force $dest -ErrorAction SilentlyContinue
  New-Item -ItemType Directory -Force $dest | Out-Null
  $sums = foreach ($f in $files) {
    New-Item -ItemType Directory -Force (Split-Path "$dest\$f") | Out-Null
    Copy-Item "$bin\$f" "$dest\$f"
    "$((Get-FileHash "$dest\$f" -Algorithm SHA256).Hash.ToLower())  $f"
  }
  $sums | Set-Content "$dest\SHA256SUMS.txt"
  $sums
}
