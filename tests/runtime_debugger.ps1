# The code finder ("Find out what writes to this address") from start to Stop, on a program that writes
# the watched value only when told to (tests\target\rage_target.pas, "hit"), once 64 bit and once 32 bit.
# What it guards: after Stop the breakpoint must be gone from the thread that hit it too. When it stayed,
# the next write gave the program a single step exception nobody handled, and a second search on the same
# thread recorded nothing. A value that is written all the time hides this, so this one is not.
param([string]$Exe = "$PSScriptRoot\..\RageEngine\bin\RageEngine-x86_64.exe", [string[]]$Arch = @('x86_64', 'i386'))
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\runtime_common.ps1"
$exePath = (Resolve-Path $Exe).Path

$work = New-TestAppData 'rage-debugger-test' '{"values":{"general.show_dashboard":false}}'
$fpc = 'C:\lazarus\fpc\3.2.2\bin\x86_64-win64\fpc.exe'
$os = @{ x86_64 = 'win64'; i386 = 'win32' }
foreach ($a in $Arch) {
  New-Item -ItemType Directory -Force "$work\$a" | Out-Null
  & $fpc "-P$a" "-T$($os[$a])" -Mobjfpc -Sh -B "-FE$work\$a" "-FU$work\$a" "$PSScriptRoot\target\rage_target.pas" | Out-Null
  if ($LASTEXITCODE -ne 0) { throw "cannot compile the $a target program" }
}

$script = @'
local log = os.getenv('RAGE_DBG_LOG')
local dir = os.getenv('RAGE_DBG_DIR')
local function say(s) local f = io.open(log, 'a') f:write((tostring(s):gsub('[\r\n]+', ' ')) .. '\n') f:close() end
local function pump(ms)
  local start = getTickCount()
  repeat processMessages() checkSynchronize(5) sleep(10) until getTickCount() - start > ms
end

local function work()
  local f = io.open(dir .. '\\info.json') local info = f:read('*a') f:close()
  openProcess(tonumber(info:match('"pid":(%d+)')))
  local health = info:match('"health":"([^"]+)"')
  local counter = info:match('"counter":"([^"]+)"')

  -- the program takes 7 from health when told to; true when it did and goes on running, else what was seen
  local function write()
    local before = readInteger(health)
    if not before then return 'the program is gone' end
    local c = io.open(dir .. '\\command.txt', 'w') c:write('hit') c:close()
    local start = getTickCount()
    repeat pump(100) until readInteger(health) ~= before or getTickCount() - start > 5000
    local after, ticks = readInteger(health), readInteger(counter)
    -- the debugger may still hold the hit (the code finder is filling its list): give it time to let go
    local from = getTickCount()
    repeat pump(100) until (readInteger(counter) or 0) > (ticks or 0) or getTickCount() - from > 3000
    local now = readInteger(counter)
    if after == before - 7 and (now or 0) > (ticks or 0) then return true end
    local pending = io.open(dir .. '\\command.txt') if pending then pending:close() end
    return string.format('health %s -> %s, counter %s -> %s, command still there %s',
      tostring(before), tostring(after), tostring(ticks), tostring(now), tostring(pending ~= nil))
  end

  local record = getAddressList().createMemoryRecord()
  record.Address = health
  record.Type = vtDword
  record.Description = 'health'

  local function finder()
    for i = getFormCount() - 1, 0, -1 do
      local form = getForm(i)
      if form.ClassName == 'TFoundCodeDialog' and form.Visible then return form end
    end
  end

  -- one search: start, let the program write once, Stop, Close
  local function search(name)
    getAddressList().SelectedRecord = record
    getMainForm().Setbreakpoint1.doClick()
    pump(1500)
    local dialog = finder()
    if not dialog then say(name .. '_hits=no window') return end
    local wrote = write()
    say(name .. '_hits=' .. dialog.FoundCodeList.Items.Count)
    say(name .. '_write=' .. tostring(wrote))
    dialog.btnOK.doClick()   -- Stop
    pump(1500)
    dialog.btnOK.doClick()   -- Close
    pump(3000)               -- the breakpoint is taken off the list
    say(name .. '_left=' .. #(debug_getBreakpointList() or {}))
    say(name .. '_after=' .. tostring(write()))
  end

  debugProcess(1)            -- the Windows debugger: the one that uses the debug registers
  pump(1500)
  say('debugging=' .. tostring(debug_isDebugging()))
  -- a known issue: attaching can leave a 32 bit program frozen; said apart, so it is not taken for another
  local ticks = readInteger(counter)
  pump(500)
  say('running_after_attach=' .. tostring((readInteger(counter) or 0) > (ticks or 0)))
  search('first')
  search('second')
  detachIfPossible()
  pump(1500)
  say('detached_write=' .. tostring(write()))
end

local timer = createTimer(nil, false)
timer.Interval = 1500
timer.OnTimer = function(sender)
  sender.Enabled = false     -- once, although work() lets messages through
  local ok, err = pcall(work)
  if not ok then say('error=' .. tostring(err)) end
  say('done')
end
timer.Enabled = true
'@

Assert-RageIdle 18337
$registry = Backup-RageRegistry
$app = $null; $target = $null

function Read-Log { if (Test-Path $log) { @(Get-Content $log) } else { @() } }
function Check-Line([string]$name, [string]$line) {
  $found = Read-Log | Where-Object { $_.StartsWith($line.Split('=')[0] + '=') } | Select-Object -First 1
  Check $name ($found -eq $line) $found
}

try {
  # let the table's script run without asking (the registry is put back afterwards)
  New-Item -Path 'HKCU:\Software\RageEngine' -ErrorAction SilentlyContinue | Out-Null
  Set-ItemProperty -Path 'HKCU:\Software\RageEngine' -Name 'LuaScriptAction' -Value 0 -Type DWord
  $xml = [System.Security.SecurityElement]::Escape($script)
  Set-Content "$work\debugger.CT" "<?xml version=`"1.0`" encoding=`"utf-8`"?>`n<CheatTable><LuaScript>$xml</LuaScript></CheatTable>"

  foreach ($a in $Arch) {
    Write-Host "-- $a target"
    $log = Join-Path $work "log-$a.txt"
    $folder = "$work\$a\run"
    New-Item -ItemType Directory -Force $folder | Out-Null
    $target = Start-Process "$work\$a\rage_target.exe" -ArgumentList "`"$folder`"" -PassThru
    $null = $target.Handle
    Check "$a`: target started" (Wait-Until { Test-Path "$folder\info.json" } 15)
    $env:RAGE_DBG_LOG = $log; $env:RAGE_DBG_DIR = $folder
    $app = Start-Rage $exePath $work $work "`"$work\debugger.CT`""
    $null = Wait-Until { (Read-Log) -contains 'done' } 90

    Check-Line "$a`: debugger attached" 'debugging=true'
    Check-Line "$a`: the program runs on after attaching (known issue, not always)" 'running_after_attach=true'
    Check-Line "$a`: the code finder records the write" 'first_hits=1'
    Check-Line "$a`: and the program goes on" 'first_write=true'
    Check-Line "$a`: after Stop no breakpoint is listed" 'first_left=0'
    Check-Line "$a`: after Stop the next write does no harm" 'first_after=true'
    Check-Line "$a`: a second search records the write too" 'second_hits=1'
    Check-Line "$a`: and the program goes on" 'second_write=true'
    Check-Line "$a`: after the second Stop the next write does no harm" 'second_after=true'
    Check-Line "$a`: nor after the debugger detaches" 'detached_write=true'
    $errors = @(Read-Log | Where-Object { $_.StartsWith('error=') })
    Check "$a`: no script error" ($errors.Count -eq 0) ($errors -join ' | ')
    if ($script:RageFails) { Write-Host '--- log ---'; Read-Log }

    # detach first: ending a debugger takes the program it debugs with it
    Stop-Rage $app.Process; $app = $null
    Stop-Rage $target; $target = $null
  }
} finally {
  if ($app) { Stop-Rage $app.Process }
  if ($target) { Stop-Rage $target }
  Restore-RageRegistry $registry
}
Write-Host $(if ($script:RageFails) { "runtime_debugger: $script:RageFails FAILED" } else { 'runtime_debugger: ALL PASS' })
exit $script:RageFails
