# What RageEngine ships besides the program itself, in one list: build.ps1 builds it, package.ps1 puts
# it in the zip and the live tests check it is there. Paths are relative to RageEngine\bin.
# Dot-source it.

# helper DLLs the program injects into the target: name = project, 64-bit build mode, 32-bit build mode
$RageHelpers = [ordered]@{
  'speedhack' = 'speedhack\speedhack.lpi', '64-bit', '32-bit'
  'vehdebug'  = 'VEHDebug\vehdebug.lpi', 'release 64', 'release 32'
  'luaclient' = 'luaclient\luaclient.lpi', 'Release 64', 'Release 32'
  'allochook' = 'allochook\allochook.lpi', '64', '32'
  'winhook'   = 'winhook\winhook.lpi', 'Release 64', 'Release 32'
}

# The C compiler for {$C}, {$CCODE} and compile(), from RageEngine\tcclib: 64-bit DLLs that generate
# code for the named target. The "linux" ones serve a ceserver target.
$RageTcc = [ordered]@{
  'tcc64-64.dll'       = 'TCC_TARGET_PE', 'TCC_TARGET_X86_64'
  'tcc64-32.dll'       = 'TCC_TARGET_PE', 'TCC_TARGET_I386'
  'tcc64-64-linux.dll' = , 'TCC_TARGET_X86_64'
  'tcc64-32-linux.dll' = , 'TCC_TARGET_I386'
}

# Mono and .NET data collectors (C++ and C#)
$RageCollectors = @(
  'autorun\dlls\MonoDataCollector32.dll'
  'autorun\dlls\MonoDataCollector64.dll'
  'autorun\dlls\DotNetInterface.dll'
  'DotNetDataCollector32.exe'
  'DotNetDataCollector64.exe'
  'CSCompiler.dll'
)

# Tutorials; the game tutorial loads its pictures from badassets\
$RageTutorials = @('Tutorial-x86_64.exe', 'gtutorial-x86_64.exe')
$RageTutorials32 = @('Tutorial-i386.exe')

# stdio bridge for MCP clients
$RageBridge = 'rageengine-mcp-bridge.exe'

# Every built file, the program excluded. The pictures of the game tutorial are copies, listed too.
function Get-RageBuiltFiles([string]$root, [switch]$No32Bit) {
  foreach ($name in $RageHelpers.Keys) {
    "$name-x86_64.dll"
    if (-not $No32Bit) { "$name-i386.dll" }
  }
  $RageTcc.Keys
  $RageCollectors
  $RageTutorials
  if (-not $No32Bit) { $RageTutorials32 }
  Get-ChildItem "$root\RageEngine\Tutorial\graphical\badassets\*.png" | ForEach-Object { "badassets\$($_.Name)" }
  $RageBridge
}
