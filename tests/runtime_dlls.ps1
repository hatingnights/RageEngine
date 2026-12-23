# The helper DLLs and the C compiler built by scripts\build.ps1, exercised on a small process written
# for the purpose (tests\target\tick_target.pas), once 64 bit and once 32 bit: speedhack (the DLL one and
# the one written in C), Lua compile(), {$C}, {$CCODE}, compileTCCLib, {$luacode}, allochook, winhook and
# the VEH debugger. The exe is started with a table whose Lua script does the work and writes a log.
param([string]$Exe = "$PSScriptRoot\..\RageEngine\bin\RageEngine-x86_64.exe", [string[]]$Arch = @('x86_64', 'i386'))
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\runtime_common.ps1"
$exePath = (Resolve-Path $Exe).Path
$bin = Split-Path $exePath

$needed = @('tcc64-64.dll', 'tcc64-32.dll')
foreach ($a in $Arch) { foreach ($dll in 'speedhack', 'vehdebug', 'luaclient', 'allochook', 'winhook') { $needed += "$dll-$a.dll" } }
foreach ($f in $needed) { Check "$f is built" (Test-Path "$bin\$f") }
if ($script:RageFails) { Write-Host 'run scripts\build.ps1 first'; exit 1 }

$work = New-TestAppData 'rage-dll-test' '{"values":{"general.show_dashboard":false}}'
$fpc = 'C:\lazarus\fpc\3.2.2\bin\x86_64-win64\fpc.exe'
$targets = @{ x86_64 = 'win64'; i386 = 'win32' }
foreach ($a in $Arch) {
  New-Item -ItemType Directory -Force "$work\$a" | Out-Null
  & $fpc "-P$a" "-T$($targets[$a])" -Mobjfpc -Sh -B "-FE$work\$a" "-FU$work\$a" "$PSScriptRoot\target\tick_target.pas" | Out-Null
  if ($LASTEXITCODE -ne 0) { throw "cannot compile the $a target program" }
}

# the same script for both: what differs is the registers and the calling convention of the thread procs
$script = @'
local log = os.getenv('RAGE_DLL_LOG')
local pidDll = tonumber(os.getenv('RAGE_DLL_PID'))
local pidC = tonumber(os.getenv('RAGE_DLL_PID2'))
local arch = os.getenv('RAGE_DLL_ARCH')
local wide = arch == 'x86_64'
local function say(s) local f = io.open(log, 'a') f:write((tostring(s):gsub('[\r\n]+', ' ')) .. '\n') f:close() end
local function step(delay, fn)
  createTimer(delay, function()
    local ok, err = pcall(fn)
    if not ok then say('error=' .. tostring(err)) end
  end)
end
local function hasModule(pid, name)
  for _, m in ipairs(enumModules(pid)) do
    if m.Name:lower() == name then return true end
  end
  return false
end
-- runs address(x) in a thread of the target; TCC builds cdecl functions unless told otherwise
local function run(address, x) return executeCodeEx(wide and 0 or 1, 5000, address, x) end
local function threadEnd(body)
  if wide then return 'sub rsp,28\n' .. body .. '\nadd rsp,28\nret' end
  return body .. '\nret 4'
end

local function luacodeAndDebugger()
  local ok, err = autoAssemble([[
alloc(ragemem,4096)
createthread(ragemem)
ragemem:
]] .. threadEnd('{$luacode}\nrage_luacode_ran = true\n{$asm}'))
  say('luacode_assembled=' .. tostring(ok) .. ' ' .. tostring(err))

  step(3000, function()
    say('luacode_ran=' .. tostring(rage_luacode_ran == true))
    debugProcess(2)
    step(4000, function()
      say('veh=' .. tostring(debug_isDebugging()) .. ' ' .. tostring(debug_getCurrentDebuggerInterface()))
      local address = getAddress('kernel32.WriteFile')
      local hits = 0
      debug_setBreakpoint(address, function()
        hits = hits + 1
        debug_continueFromBreakpoint(co_run)
        return 1
      end)
      step(2000, function()
        say('veh_hits=' .. tostring(hits > 3) .. ' ' .. hits)
        debug_removeBreakpoint(address)
        say('done')
      end)
    end)
  end)
end

local function compilerAndHooks()
  local symbols, message = compile('int rage_triple(int x) { return x * 3; }')
  say('compile=' .. tostring(symbols and run(symbols.rage_triple, 14)) .. ' ' .. tostring(message))

  local ok, err = autoAssemble([[
[ENABLE]
{$C}
int rage_answer(int x) { return x * 6; }
{$ASM}
registersymbol(rage_answer)
[DISABLE]
unregistersymbol(rage_answer)
]])
  say('cblock=' .. tostring(ok and run(getAddress('rage_answer'), 7)) .. ' ' .. tostring(err))

  local register = wide and 'RCX' or 'ECX'
  ok, err = autoAssemble([[
[ENABLE]
alloc(ragecc,4096)
label(ragecc_result)
registersymbol(ragecc_result)
createthread(ragecc)
ragecc:
]] .. threadEnd('mov ecx,6\n{$CCODE value=' .. register .. '}\nvalue = value * 7;\n{$ASM}\nmov [ragecc_result],ecx') ..
    '\nragecc_result:\ndd 0\n[DISABLE]\nunregistersymbol(ragecc_result)\n')
  say('ccode_assembled=' .. tostring(ok) .. ' ' .. tostring(err))

  step(1500, function()
    say('ccode=' .. tostring(readInteger('ragecc_result') or 'unreadable'))
    local lib, libMessage = compileTCCLib()
    say('tcclib=' .. tostring(lib ~= nil) .. ' ' .. tostring(libMessage))
    for _, name in ipairs({'allochook-' .. arch .. '.dll', 'winhook-' .. arch .. '.dll'}) do
      injectDLL(getCheatEngineDir() .. name)
      say(name:match('^%a+') .. '=' .. tostring(hasModule(pidC, name)))
    end
    luacodeAndDebugger()
  end)
end

step(1500, function()
  openProcess(pidDll)
  say('opened=' .. tostring(getOpenedProcessID() == pidDll))
  say('target64=' .. tostring(targetIs64Bit()))
  -- the C speedhack steps aside when the target is not x86: the DLL takes over
  local real = targetIsX86
  targetIsX86 = function() return false end
  speedhack_setSpeed(4.0)
  targetIsX86 = real
  say('speedhack_dll=' .. tostring(hasModule(pidDll, 'speedhack-' .. arch .. '.dll')))

  step(5000, function()
    openProcess(pidC)
    speedhack_setSpeed(4.0)
    say('speedhack_c=' .. tostring(getAddressSafe('new_gettickcount') ~= nil) .. ' ' ..
      tostring(hasModule(pidC, 'speedhack-' .. arch .. '.dll')))
    step(5000, compilerAndHooks)
  end)
end)
'@

Assert-RageIdle 18337
$registry = Backup-RageRegistry
$app = $null; $first = $null; $second = $null

function Read-Log { if (Test-Path $log) { @(Get-Content $log) } else { @() } }
function Wait-Line([string]$prefix, [int]$seconds = 30) {
  $null = Wait-Until { [bool](Read-Log | Where-Object { $_.StartsWith($prefix) }) } $seconds
  Read-Log | Where-Object { $_.StartsWith($prefix) } | Select-Object -First 1
}
function Read-Tick([string]$file) {
  for ($i = 0; $i -lt 40; $i++) {
    $v = 0L
    try { if ([long]::TryParse((Get-Content $file -Raw -ErrorAction Stop), [ref]$v)) { return $v } } catch { }
    Start-Sleep -Milliseconds 30
  }
  throw 'cannot read the target tick'
}
function Measure-Speed([string]$file) {
  Start-Sleep -Milliseconds 500
  $t0 = Read-Tick $file; $w = [Diagnostics.Stopwatch]::StartNew()
  Start-Sleep -Milliseconds 2000
  ((Read-Tick $file) - $t0) / $w.ElapsedMilliseconds
}
function Check-Line([string]$name, [string]$prefix, [string]$like, [int]$seconds = 30) {
  $line = Wait-Line $prefix $seconds
  Check $name ($line -like $like) $line
}

try {
  # let the table's script run without asking (the registry is put back afterwards)
  New-Item -Path 'HKCU:\Software\RageEngine' -ErrorAction SilentlyContinue | Out-Null
  Set-ItemProperty -Path 'HKCU:\Software\RageEngine' -Name 'LuaScriptAction' -Value 0 -Type DWord
  $xml = [System.Security.SecurityElement]::Escape($script)
  Set-Content "$work\dlls.CT" "<?xml version=`"1.0`" encoding=`"utf-8`"?>`n<CheatTable><LuaScript>$xml</LuaScript></CheatTable>"

  foreach ($a in $Arch) {
    Write-Host "-- $a target"
    $log = Join-Path $work "log-$a.txt"
    $tick1 = Join-Path $work "tick1-$a.txt"; $tick2 = Join-Path $work "tick2-$a.txt"
    $first = Start-Process "$work\$a\tick_target.exe" -ArgumentList "`"$tick1`"" -PassThru
    $second = Start-Process "$work\$a\tick_target.exe" -ArgumentList "`"$tick2`"" -PassThru
    $env:RAGE_DLL_LOG = $log
    $env:RAGE_DLL_PID = "$($first.Id)"; $env:RAGE_DLL_PID2 = "$($second.Id)"; $env:RAGE_DLL_ARCH = $a
    $app = Start-Rage $exePath $work $work "`"$work\dlls.CT`""

    Check-Line "$a`: target opened" 'opened=' 'opened=true'
    Check-Line "$a`: the target has the expected bitness" 'target64=' "target64=$(if ($a -eq 'x86_64') { 'true' } else { 'false' })"
    Check-Line "$a`: the speedhack DLL is injected" 'speedhack_dll=' 'speedhack_dll=true'
    $ratio = Measure-Speed $tick1
    Check "$a`: DLL speedhack active in the target (4x)" ($ratio -gt 3 -and $ratio -lt 5) ('ratio {0:n2}' -f $ratio)
    Check-Line "$a`: the C speedhack hooks without the DLL" 'speedhack_c=' 'speedhack_c=true false'
    $ratio = Measure-Speed $tick2
    Check "$a`: C speedhack active in the target (4x)" ($ratio -gt 3 -and $ratio -lt 5) ('ratio {0:n2}' -f $ratio)
    Check-Line "$a`: compile() builds C and the code runs" 'compile=' 'compile=42 *'
    Check-Line "$a`: a {`$C} block assembles and its function runs" 'cblock=' 'cblock=42 *'
    Check-Line "$a`: a {`$CCODE} block assembles" 'ccode_assembled=' 'ccode_assembled=true*'
    Check-Line "$a`: and changes the register" 'ccode=' 'ccode=42'
    Check-Line "$a`: compileTCCLib" 'tcclib=' 'tcclib=true*'
    Check-Line "$a`: allochook loads into the target" 'allochook=' 'allochook=true'
    Check-Line "$a`: winhook loads into the target" 'winhook=' 'winhook=true'
    Check-Line "$a`: {`$luacode} script assembled" 'luacode_assembled=' 'luacode_assembled=true*'
    Check-Line "$a`: {`$luacode} block ran Lua from the target" 'luacode_ran=' 'luacode_ran=true'
    Check-Line "$a`: VEH debugger attached" 'veh=' 'veh=true 2'
    Check-Line "$a`: a VEH breakpoint is hit and the target goes on" 'veh_hits=' 'veh_hits=true *'
    $null = Wait-Line 'done' 10
    Check "$a`: targets still running" (-not $first.HasExited -and -not $second.HasExited)
    $errors = @(Read-Log | Where-Object { $_.StartsWith('error=') })
    Check "$a`: no script error" ($errors.Count -eq 0) ($errors -join ' | ')
    if ($script:RageFails) {
      Write-Host '--- log ---'; Read-Log
      # message boxes explain most failures
      foreach ($line in [RageWin]::Windows([uint32]$app.Process.Id)) {
        $handle, $class, $title = $line -split '\|', 3
        Write-Host "window: $class '$title'"
        if ($class -eq '#32770') { Get-Children ([IntPtr][long]$handle) | ForEach-Object { Write-Host "  $([RageWin]::TextOf($_.Handle))" } }
      }
    }
    Stop-Rage $app.Process; $app = $null
    Stop-Rage $first; Stop-Rage $second; $first = $null; $second = $null
  }
} finally {
  if ($app) { Stop-Rage $app.Process }
  if ($first) { Stop-Rage $first }
  if ($second) { Stop-Rage $second }
  Restore-RageRegistry $registry
}
Write-Host $(if ($script:RageFails) { "runtime_dlls: $script:RageFails FAILED" } else { 'runtime_dlls: ALL PASS' })
exit $script:RageFails
