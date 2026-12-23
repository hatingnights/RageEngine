# RageEngine verification: unit tests (FPC + Python) and, unless -SkipRuntime, the live exe tests.
# -Build first does a clean build of the helper DLLs and the Release exe (scripts\build.ps1).
param([switch]$SkipRuntime, [switch]$Build)
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
$fpc = 'C:\lazarus\fpc\3.2.2\bin\x86_64-win64\fpc.exe'
$out = Join-Path $env:TEMP 'rageengine-verify'
New-Item -ItemType Directory -Force $out | Out-Null
$failed = @()
if ($Build) { & "$PSScriptRoot\build.ps1" -Config Release }
foreach ($t in 'core_test', 'settings_test', 'pe_test', 'psresume_test', 'mcphttp_test', 'mcpsafety_test',
    'pointerscan_test', 'treefix_test') {
  & $fpc -Mobjfpc -Sh -B "-Fu$root\RageEngine" "-FE$out" "-FU$out" "$root\tests\$t.pas" | Out-Null
  if ($LASTEXITCODE -ne 0) { $failed += "$t (compile)"; continue }
  if ($t -eq 'pe_test') {
    $bad = Join-Path $out 'short.bin'; [IO.File]::WriteAllBytes($bad, [byte[]](1,2,3))
    & "$out\pe_test.exe" "$env:SystemRoot\System32\notepad.exe" valid | Select-Object -Last 1
    if ($LASTEXITCODE -ne 0) { $failed += 'pe_test valid' }
    & "$out\pe_test.exe" $bad invalid | Select-Object -Last 1
    if ($LASTEXITCODE -ne 0) { $failed += 'pe_test invalid' }
  } else {
    $lines = & "$out\$t.exe"
    if ($LASTEXITCODE -ne 0) { $failed += $t; $lines | Where-Object { $_ -notlike 'ok *' } }
    "$t`: $($lines | Select-Object -Last 1) ($(@($lines -like 'ok *').Count) checks)"
  }
}
# the protocol, access model and jobs against a headless server built from the same units
& $fpc -Mobjfpc -Sh -B "-Fu$root\RageEngine" "-FE$out" "-FU$out" "$root\tests\mcp_test_server.pas" | Out-Null
if ($LASTEXITCODE -ne 0) { $failed += 'mcp_test_server (compile)' }
else {
  $lines = & python -I "$root\tests\test_mcp_protocol.py" "$out\mcp_test_server.exe"
  if ($LASTEXITCODE -ne 0) { $failed += 'mcp protocol'; $lines | Where-Object { $_ -notlike 'ok *' } }
  "mcp protocol: $($lines | Select-Object -Last 1) ($(@($lines -like 'ok *').Count) checks)"
}
& python -I "$root\tests\test_bridge.py"
if ($LASTEXITCODE -ne 0) { $failed += 'bridge' }
# colours are written in one place only
& python -I "$root\tools\check_theme.py" $root
if ($LASTEXITCODE -ne 0) { $failed += 'check_theme' }
if (-not $SkipRuntime) {
  foreach ($t in 'runtime_mcp', 'runtime_settings', 'runtime_dlls') {
    Write-Host "== $t"
    $global:LASTEXITCODE = 0
    try { & "$root\tests\$t.ps1" } catch { Write-Host $_; $global:LASTEXITCODE = 1 }
    if ($LASTEXITCODE -ne 0) { $failed += $t }
  }
}
$exe = "$root\RageEngine\bin\RageEngine-x86_64.exe"
if (Test-Path $exe) { "SHA-256 $((Get-FileHash $exe -Algorithm SHA256).Hash)  $exe" }
if ($failed) { Write-Host "FAILED: $($failed -join ', ')"; exit 1 }
Write-Host 'verify: all stages passed'
