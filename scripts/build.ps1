# Builds RageEngine and copies the exe to dist\<config>\ with its SHA-256.
# All lazbuild modes write bin\RageEngine-x86_64.exe, so builds are clean (-B) and run one after another.
param(
  [ValidateSet('Release', 'Debug', 'All')][string]$Config = 'Release',
  [string]$Lazarus = 'C:\lazarus'
)
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
$modes = @{ Release = 'Release 64-Bit'; Debug = 'debug-nomt 64-bit' }
$todo = if ($Config -eq 'All') { 'Debug', 'Release' } else { @($Config) }
foreach ($c in $todo) {
  Write-Host "== $c ($($modes[$c]))"
  & "$Lazarus\lazbuild.exe" -B "--lazarusdir=$Lazarus" "--bm=$($modes[$c])" "$root\RageEngine\RageEngine.lpi" 2>&1 |
    Where-Object { $_ -match ' Error:|Fatal:|Linking|lines compiled' -and $_ -notmatch 'Warning' } | Select-Object -Last 6
  if ($LASTEXITCODE -ne 0) { throw "build failed: $c" }
  $dest = Join-Path $root "dist\$c"
  New-Item -ItemType Directory -Force $dest | Out-Null
  Copy-Item "$root\RageEngine\bin\RageEngine-x86_64.exe" "$dest\RageEngine-x86_64.exe" -Force
  $h = (Get-FileHash "$dest\RageEngine-x86_64.exe" -Algorithm SHA256).Hash.ToLower()
  "$h  RageEngine-x86_64.exe ($c)" | Tee-Object "$dest\SHA256SUMS.txt"
}
