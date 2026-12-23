# The helper DLLs built by scripts\build.ps1, exercised on a small process written for the purpose
# (tests\target\tick_target.pas): speedhack, VEH debugger, {$luacode}, allochook and winhook.
# The exe is started with a table whose Lua script does the work and writes a log.
param([string]$Exe = "$PSScriptRoot\..\RageEngine\bin\RageEngine-x86_64.exe")
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\runtime_common.ps1"
$exePath = (Resolve-Path $Exe).Path
$bin = Split-Path $exePath

$missing = @()
foreach ($dll in 'speedhack', 'vehdebug', 'luaclient', 'allochook', 'winhook') {
  if (Test-Path "$bin\$dll-x86_64.dll") { Check "$dll-x86_64.dll is built" $true } else { $missing += $dll }
}
if ($missing) { Check "helper DLLs present (run scripts\build.ps1)" $false "missing: $($missing -join ', ')"; exit 1 }

$work = New-TestAppData 'rage-dll-test' '{"values":{"general.show_dashboard":false}}'
$fpc = 'C:\lazarus\fpc\3.2.2\bin\x86_64-win64\fpc.exe'
& $fpc -Mobjfpc -Sh -B "-FE$work" "-FU$work" "$PSScriptRoot\target\tick_target.pas" | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'cannot compile the target program' }

$script = @'
local log = os.getenv('RAGE_DLL_LOG')
local pid = tonumber(os.getenv('RAGE_DLL_PID'))
local function say(s) local f = io.open(log, 'a') f:write(s .. '\n') f:close() end
local function step(delay, fn)
  createTimer(delay, function()
    local ok, err = pcall(fn)
    if not ok then say('error=' .. tostring(err)) end
  end)
end
local function hasModule(name)
  for _, m in ipairs(enumModules(pid)) do
    if m.Name:lower() == name then return true end
  end
  return false
end

step(1500, function()
  openProcess(pid)
  say('opened=' .. tostring(getOpenedProcessID() == pid))
  speedhack_setSpeed(4.0)
  say('speedhack=set')

  step(4000, function()
    local result, message = compile('int x;')
    say('compile=' .. tostring(result) .. ' ' .. tostring(message):gsub('[\r\n]+', ' '))
    for _, name in ipairs({'allochook-x86_64.dll', 'winhook-x86_64.dll'}) do
      injectDLL(getCheatEngineDir() .. name)
      say(name .. '=' .. tostring(hasModule(name)))
    end
    local ok, err = autoAssemble([[
alloc(ragemem,4096)
createthread(ragemem)
ragemem:
sub rsp,28
{$luacode}
rage_luacode_ran = true
{$asm}
add rsp,28
ret
]])
    say('luacode_assembled=' .. tostring(ok) .. ' ' .. tostring(err):gsub('[\r\n]+', ' '))

    step(3000, function()
      say('luacode_ran=' .. tostring(rage_luacode_ran == true))
      debugProcess(2)

      step(4000, function()
        say('veh=' .. tostring(debug_isDebugging()) .. ' ' .. tostring(debug_getCurrentDebuggerInterface()))
        say('done')
      end)
    end)
  end)
end)
'@

Assert-RageIdle 18337
$registry = Backup-RageRegistry
$app = $null; $target = $null
try {
  # let the table's script run without asking (the registry is put back afterwards)
  New-Item -Path 'HKCU:\Software\RageEngine' -ErrorAction SilentlyContinue | Out-Null
  Set-ItemProperty -Path 'HKCU:\Software\RageEngine' -Name 'LuaScriptAction' -Value 0 -Type DWord

  $tickFile = Join-Path $work 'tick.txt'
  $log = Join-Path $work 'log.txt'
  $target = Start-Process "$work\tick_target.exe" -ArgumentList "`"$tickFile`"" -PassThru
  $xml = [System.Security.SecurityElement]::Escape($script)
  Set-Content "$work\dlls.CT" "<?xml version=`"1.0`" encoding=`"utf-8`"?>`n<CheatTable><LuaScript>$xml</LuaScript></CheatTable>"
  $env:RAGE_DLL_LOG = $log
  $env:RAGE_DLL_PID = "$($target.Id)"
  $app = Start-Rage $exePath $work $work "`"$work\dlls.CT`""

  function Read-Log { if (Test-Path $log) { @(Get-Content $log) } else { @() } }
  function Wait-Line([string]$prefix, [int]$seconds = 30) {
    $null = Wait-Until { [bool](Read-Log | Where-Object { $_.StartsWith($prefix) }) } $seconds
    Read-Log | Where-Object { $_.StartsWith($prefix) } | Select-Object -First 1
  }
  function Read-Tick {
    for ($i = 0; $i -lt 20; $i++) {
      $v = 0L
      try { if ([long]::TryParse((Get-Content $tickFile -Raw -ErrorAction Stop), [ref]$v)) { return $v } } catch { }
      Start-Sleep -Milliseconds 30
    }
    throw 'cannot read the target tick'
  }

  Check 'target opened' ((Wait-Line 'opened=') -eq 'opened=true')
  $set = Wait-Line 'speedhack='
  Start-Sleep -Milliseconds 500
  $t0 = Read-Tick; $w = [Diagnostics.Stopwatch]::StartNew()
  Start-Sleep -Milliseconds 2000
  $ratio = ((Read-Tick) - $t0) / $w.ElapsedMilliseconds
  Check 'speedhack active in the target (4x)' ($set -and $ratio -gt 3 -and $ratio -lt 5) ("ratio {0:n2}" -f $ratio)
  $compile = Wait-Line 'compile='
  Check '{$C} without TCC says the component is not included' ($compile -like '*not included*') $compile
  Check 'allochook loads into the target' ((Wait-Line 'allochook-x86_64.dll=') -like '*=true')
  Check 'winhook loads into the target' ((Wait-Line 'winhook-x86_64.dll=') -like '*=true')
  Check '{$luacode} script assembled' ((Wait-Line 'luacode_assembled=') -like 'luacode_assembled=true*') (Wait-Line 'luacode_assembled=' 1)
  Check '{$luacode} block ran Lua from the target' ((Wait-Line 'luacode_ran=') -eq 'luacode_ran=true')
  Check 'VEH debugger attached' ((Wait-Line 'veh=') -eq 'veh=true 2') (Wait-Line 'veh=' 1)
  $null = Wait-Line 'done' 10
  Check 'target still running' (-not $target.HasExited)
  if ($script:RageFails) {
    Write-Host '--- log ---'; Read-Log
    # message boxes explain most failures
    foreach ($line in [RageWin]::Windows([uint32]$app.Process.Id)) {
      $handle, $class, $title = $line -split '\|', 3
      Write-Host "window: $class '$title'"
      if ($class -eq '#32770') {
        [System.Windows.Automation.AutomationElement]::FromHandle([IntPtr][long]$handle).FindAll('Descendants', [System.Windows.Automation.Condition]::TrueCondition) |
          ForEach-Object { Write-Host "  $($_.Current.Name)" }
      }
    }
  }
} finally {
  if ($app) { Stop-Rage $app.Process }
  if ($target) { Stop-Rage $target }
  Restore-RageRegistry $registry
}
Write-Host $(if ($script:RageFails) { "runtime_dlls: $script:RageFails FAILED" } else { 'runtime_dlls: ALL PASS' })
exit $script:RageFails
