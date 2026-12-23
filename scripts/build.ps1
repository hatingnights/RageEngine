# Builds RageEngine and the 64-bit helper DLLs it loads at run time. They stay in RageEngine\bin, where
# they run from; a copy with SHA-256 sums goes to dist\build\<config>\ (never dist\release, which holds
# published artifacts). All lazbuild modes write the same files, so builds are clean (-B) and sequential.
param(
  [ValidateSet('Release', 'Debug', 'All')][string]$Config = 'Release',
  [string]$Lazarus = 'C:\lazarus'
)
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
$bin = "$root\RageEngine\bin"
$modes = @{ Release = 'Release 64-Bit'; Debug = 'debug-nomt 64-bit' }
# project = build mode: speedhack, VEH debugger, {$luacode} client, allocation hook, message hook
$helpers = [ordered]@{
  'speedhack\speedhack.lpi' = '64-bit'
  'VEHDebug\vehdebug.lpi'   = 'release 64'
  'luaclient\luaclient.lpi' = 'Release 64'
  'allochook\allochook.lpi' = '64'
  'winhook\winhook.lpi'     = 'Release 64'
}

function Invoke-Lazbuild([string]$mode, [string]$project) {
  & "$Lazarus\lazbuild.exe" -B "--lazarusdir=$Lazarus" "--bm=$mode" "$root\RageEngine\$project" 2>&1 |
    Where-Object { $_ -match ' Error:|Fatal:|Linking|lines compiled' -and $_ -notmatch 'Warning' } | Select-Object -Last 6
  if ($LASTEXITCODE -ne 0) { throw "build failed: $project ($mode)" }
}

foreach ($project in $helpers.Keys) {
  Write-Host "== $project ($($helpers[$project]))"
  Invoke-Lazbuild $helpers[$project] $project
}
$files = @('RageEngine-x86_64.exe') + ($helpers.Keys | ForEach-Object { [IO.Path]::GetFileNameWithoutExtension($_) + '-x86_64.dll' })

$todo = if ($Config -eq 'All') { 'Debug', 'Release' } else { @($Config) }
foreach ($c in $todo) {
  Write-Host "== $c ($($modes[$c]))"
  Invoke-Lazbuild $modes[$c] 'RageEngine.lpi'
  $dest = Join-Path $root "dist\build\$c"
  New-Item -ItemType Directory -Force $dest | Out-Null
  $sums = foreach ($f in $files) {
    Copy-Item "$bin\$f" "$dest\$f" -Force
    "$((Get-FileHash "$dest\$f" -Algorithm SHA256).Hash.ToLower())  $f"
  }
  $sums | Set-Content "$dest\SHA256SUMS.txt"
  $sums
}
