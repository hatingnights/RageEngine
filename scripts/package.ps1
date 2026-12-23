# Packs a release: builds (scripts\build.ps1 -Config All), then writes into dist\release\<version>\ the
# portable zip (and the folder it was made from), the debug exe and SHA256SUMS.txt. The version is the
# one in RageEngine\rageversion.pas. Only the folder of that version is written, and a version that was
# already packed is left alone unless -Force is given.
param(
  [string]$OutDir,      # another folder for the result, instead of dist\release\<version>
  [string]$Lazarus,
  [switch]$NoBuild,     # pack what the last build.ps1 -Config All left in dist\build
  [switch]$Force        # replace a package of this version that is already there
)
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
. "$PSScriptRoot\components.ps1"

if ((Get-Content "$root\RageEngine\rageversion.pas" -Raw) -notmatch "RAGE_VERSION\s*=\s*'([^']+)'") {
  throw 'no RAGE_VERSION in RageEngine\rageversion.pas'
}
$version = $Matches[1]
if (-not $OutDir) { $OutDir = "$root\dist\release\$version" }
$OutDir = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutDir)
$name = "RageEngine-$version-win64-portable"
$dir = "$OutDir\$name"
$zip = "$OutDir\$name.zip"
$mine = $dir, $zip, "$OutDir\RageEngine-x86_64-debug.exe", "$OutDir\SHA256SUMS.txt"
if (-not $Force -and ($mine | Where-Object { Test-Path $_ })) {
  throw "$OutDir already holds a package of $version (use -Force to replace it, or -OutDir)"
}

if (-not $NoBuild) {
  $options = @{ Config = 'All' }
  if ($Lazarus) { $options.Lazarus = $Lazarus }
  & "$PSScriptRoot\build.ps1" @options
}
$release = "$root\dist\build\Release"
$debug = "$root\dist\build\Debug\RageEngine-x86_64.exe"

# ---- what goes in ----------------------------------------------------------------------------------
# target path in the package = source file
$files = [ordered]@{}
$tracked = @(& git -C $root ls-files RageEngine/bin)
if ($LASTEXITCODE -ne 0 -or -not $tracked) { throw 'cannot list the files of RageEngine\bin: package from a git checkout' }
foreach ($f in $tracked) {
  $relative = $f.Substring('RageEngine/bin/'.Length).Replace('/', '\')
  if ($relative -ne 'cedebug.txt') { $files[$relative] = "$root\RageEngine\bin\$relative" }
}
foreach ($f in @('RageEngine-x86_64.exe') + @(Get-RageBuiltFiles $root)) { $files[$f] = "$release\$f" }
# compileTCCLib() compiles this into the target; TCC is LGPL, its licence goes with the DLLs
$files['tcclib\lib\libtcc1.c'] = "$root\RageEngine\tcclib\lib\libtcc1.c"
$files['tcclib\COPYING'] = "$root\RageEngine\tcclib\COPYING"
foreach ($f in 'README.md', 'CHANGELOG.md', 'NOTICE.md', 'LICENSE', 'SECURITY.md', 'CONTRIBUTING.md') {
  $files[$f] = "$root\$f"
}
# the documentation keeps its folder, so the links between the pages work in the package too
# (only what git knows: a note lying in docs\ on the machine that packs stays out)
foreach ($f in @(& git -C $root ls-files docs/*.md docs/screenshots/*.png)) {
  $files[$f.Replace('/', '\')] = "$root\$($f.Replace('/', '\'))"
}
$missing = @($files.Keys | Where-Object { -not (Test-Path -LiteralPath $files[$_]) }) + @($debug | Where-Object { -not (Test-Path $_) })
if ($missing) { throw "not there (run scripts\build.ps1 -Config All): $($missing -join ', ')" }

# ---- write -----------------------------------------------------------------------------------------
foreach ($f in $mine) { if (Test-Path $f) { Remove-Item -Recurse -Force $f } }
New-Item -ItemType Directory -Force $dir | Out-Null
foreach ($f in $files.Keys) {
  $to = Join-Path $dir $f
  New-Item -ItemType Directory -Force (Split-Path $to) | Out-Null
  Copy-Item -LiteralPath $files[$f] $to
}
# entries with forward slashes whatever PowerShell runs this
Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
$archive = [IO.Compression.ZipFile]::Open($zip, 'Create')
try {
  foreach ($f in $files.Keys) {
    [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($archive, (Join-Path $dir $f),
      "$name/$($f.Replace('\', '/'))", [IO.Compression.CompressionLevel]::Optimal)
  }
} finally { $archive.Dispose() }
Copy-Item $debug "$OutDir\RageEngine-x86_64-debug.exe"
$sums = foreach ($f in $zip, "$dir\RageEngine-x86_64.exe", "$OutDir\RageEngine-x86_64-debug.exe") {
  "$((Get-FileHash $f -Algorithm SHA256).Hash.ToLower())  $(Split-Path -Leaf $f)"
}
$sums | Set-Content "$OutDir\SHA256SUMS.txt"
$sums
"$($files.Count) files in $zip"
