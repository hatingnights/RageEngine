# RageEngine verification: unit tests (FPC + Python) and, unless -SkipRuntime, the live exe test.
param([switch]$SkipRuntime, [switch]$Build)
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
$fpc = 'C:\lazarus\fpc\3.2.2\bin\x86_64-win64\fpc.exe'
$out = Join-Path $env:TEMP 'rageengine-verify'
New-Item -ItemType Directory -Force $out | Out-Null
$failed = @()
if ($Build) {
  & 'C:\lazarus\lazbuild.exe' --lazarusdir=C:\lazarus --bm='Release 64-Bit' "$root\RageEngine\RageEngine.lpi"
  if ($LASTEXITCODE -ne 0) { throw 'build failed' }
}
foreach ($t in 'core_test', 'settings_test', 'pe_test') {
  & $fpc -Mobjfpc -Sh "-Fu$root\RageEngine" "-FE$out" "-FU$out" "$root\tests\$t.pas" | Out-Null
  if ($LASTEXITCODE -ne 0) { $failed += "$t (compile)"; continue }
  if ($t -eq 'pe_test') {
    $bad = Join-Path $out 'short.bin'; [IO.File]::WriteAllBytes($bad, [byte[]](1,2,3))
    & "$out\pe_test.exe" "$env:SystemRoot\System32\notepad.exe" valid | Select-Object -Last 1
    if ($LASTEXITCODE -ne 0) { $failed += 'pe_test valid' }
    & "$out\pe_test.exe" $bad invalid | Select-Object -Last 1
    if ($LASTEXITCODE -ne 0) { $failed += 'pe_test invalid' }
  } else {
    & "$out\$t.exe" | Select-Object -Last 2
    if ($LASTEXITCODE -ne 0) { $failed += $t }
  }
}
& python -I "$root\tests\test_bridge.py"
if ($LASTEXITCODE -ne 0) { $failed += 'bridge' }
if (-not $SkipRuntime) {
  & "$PSScriptRoot\..\tests\runtime_mcp.ps1"
  if ($LASTEXITCODE -ne 0) { $failed += 'runtime' }
  & "$PSScriptRoot\..\tests\runtime_settings.ps1"
  if ($LASTEXITCODE -ne 0) { $failed += 'runtime-settings' }
}
$exe = "$root\RageEngine\bin\RageEngine-x86_64.exe"
if (Test-Path $exe) { "SHA-256 $((Get-FileHash $exe -Algorithm SHA256).Hash)  $exe" }
if ($failed) { Write-Host "FAILED: $($failed -join ', ')"; exit 1 }
Write-Host 'verify: all stages passed'
