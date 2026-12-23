# The other components scripts\build.ps1 builds, each used for real:
#   .NET   the data collector and the injected interface on a .NET Framework process, 64 and 32 bit
#   Mono   the collector on a process with a stand-in runtime (tests\target\fake_mono.pas), 64 and 32 bit:
#          it checks the DLL, its pipe and monoscript.lua, not Mono itself
#   C#     compileCS() and running what it built
#   tutorials  started from their menu entries; in the two text ones the second step is solved by scanning
param([string]$Exe = "$PSScriptRoot\..\RageEngine\bin\RageEngine-x86_64.exe", [string[]]$Arch = @('x86_64', 'i386'))
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\runtime_common.ps1"
Add-Type @'
using System; using System.Runtime.InteropServices;
public static class RageText {
  [DllImport("user32.dll", CharSet=CharSet.Unicode, EntryPoint="SendMessageW")] public static extern IntPtr SetText(IntPtr h, uint msg, IntPtr w, string text);
  [DllImport("user32.dll")] public static extern bool IsWindowEnabled(IntPtr h);
}
'@
$exePath = (Resolve-Path $Exe).Path
$bin = Split-Path $exePath

$needed = 'DotNetDataCollector64.exe', 'DotNetDataCollector32.exe', 'autorun\dlls\DotNetInterface.dll',
  'autorun\dlls\MonoDataCollector64.dll', 'autorun\dlls\MonoDataCollector32.dll', 'CSCompiler.dll',
  'Tutorial-x86_64.exe', 'Tutorial-i386.exe', 'gtutorial-x86_64.exe', 'badassets\target.png'
foreach ($f in $needed) { Check "$f is built" (Test-Path "$bin\$f") }
if ($script:RageFails) { Write-Host 'run scripts\build.ps1 first'; exit 1 }

$work = New-TestAppData 'rage-components-test' '{"values":{"general.show_dashboard":false}}'
$fpc = 'C:\lazarus\fpc\3.2.2\bin\x86_64-win64\fpc.exe'
$csc = "$env:SystemRoot\Microsoft.NET\Framework64\v4.0.30319\csc.exe"
$os = @{ x86_64 = 'win64'; i386 = 'win32' }
$platform = @{ x86_64 = 'x64'; i386 = 'x86' }
foreach ($a in $Arch) {
  New-Item -ItemType Directory -Force "$work\$a" | Out-Null
  foreach ($p in 'tick_target', 'fake_mono') {
    & $fpc "-P$a" "-T$($os[$a])" -Mobjfpc -Sh -B "-FE$work\$a" "-FU$work\$a" "$PSScriptRoot\target\$p.pas" | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "cannot compile $p ($a)" }
  }
  & $csc /nologo "/platform:$($platform[$a])" "/out:$work\$a\DotNetTarget.exe" "$PSScriptRoot\target\DotNetTarget.cs"
  if ($LASTEXITCODE -ne 0) { throw "cannot compile DotNetTarget ($a)" }
}

$head = @'
local log = os.getenv('RAGE_C_LOG')
local function say(s) local f = io.open(log, 'a') f:write((tostring(s):gsub('[\r\n]+', ' ')) .. '\n') f:close() end
local function step(delay, fn)
  createTimer(delay, function()
    local ok, err = pcall(fn)
    if not ok then say('error=' .. tostring(err)) end
  end)
end

'@

# a here-string ends without a line break: $head has its own empty line before what follows
$collectors = $head + "`n" + @'
local dotnetPid = tonumber(os.getenv('RAGE_C_DOTNET'))
local monoPid = tonumber(os.getenv('RAGE_C_MONO'))

local function dotnet()
  openProcess(dotnetPid)
  waitForDotNet()
  local collector = getDotNetDataCollector()
  say('dotnet_attached=' .. tostring(collector.Attached))
  local module, class, method, health
  for _, domain in ipairs(collector.enumDomains()) do
    for _, m in ipairs(collector.enumModuleList(domain.DomainHandle)) do
      if extractFileName(m.Name):lower() == 'dotnettarget.exe' then module = m end
    end
  end
  say('dotnet_module=' .. tostring(module ~= nil))
  for _, t in ipairs(collector.enumTypeDefs(module.ModuleHandle)) do
    if t.Name == 'RageTarget.Player' then class = t end
  end
  for _, f in ipairs(collector.getTypeDefData(module.ModuleHandle, class.TypeDefToken).Fields) do
    if f.Name == 'Health' then health = f.Offset end
  end
  for _, m in ipairs(collector.getTypeDefMethods(module.ModuleHandle, class.TypeDefToken)) do
    if m.Name == 'Hit' then method = m end
  end
  say('dotnet_members=' .. tostring(health ~= nil and method ~= nil))
  local objects = collector.enumAllObjectsOfType(module.ModuleHandle, class.TypeDefToken)
  local object = objects and objects[1]
  if type(object) == 'table' then object = object.StartAddress or object.Address end
  say('dotnet_object=' .. tostring(object and readInteger(object + health)))
  reinitializeDotNetSymbolhandler()
  waitForDotNet()
  local symbol = getAddressSafe('RageTarget.Player::Hit')
  say('dotnet_symbol=' .. tostring(symbol ~= nil))
  say('dotnet_interface=' .. tostring(LaunchDotNetInterface()))
  local id = dotnet_getModuleID(extractFileName(module.Name))
  say('dotnet_entry=' .. tostring(id and dotnet_getMethodEntryPoint(id, method.MethodToken) == symbol))
  dotnet_disconnect()
end

local function mono()
  openProcess(monoPid)
  local base = LaunchMonoDataCollector()
  say('mono_runtime=' .. tostring(base ~= nil and base == getAddressSafe('fake_mono.dll')))
  local domains = mono_enumDomains()
  say('mono_domains=' .. tostring(domains and #domains))
  local assemblies = mono_enumAssemblies()
  say('mono_image=' .. tostring(assemblies and assemblies[1] and mono_image_get_name(mono_getImageFromAssembly(assemblies[1]))))
end

local function csharp()
  local path, message = compileCS([[namespace Rage { public static class Probe {
    public static int Answer(string s) { return 42 + s.Length; } } }]], {})
  say('cs_compiled=' .. tostring(path ~= nil and fileExists(path)) .. ' ' .. tostring(message))
  say('cs_run=' .. tostring(path and dotNetExecuteClassMethod(path, 'Rage', 'Probe', 'Answer', 'abc')))
end

step(1500, function()
  for name, part in pairs({ dotnet = dotnet, mono = mono, csharp = csharp }) do
    local ok, err = pcall(part)
    if not ok then say(name .. '_error=' .. tostring(err)) end
  end
  say('done')
end)
'@

# the menu entries start the tutorials; this script then scans the one PowerShell names
$scanner = $head + "`n" + @'
local folder = os.getenv('RAGE_C_FOLDER')
local scan, found
local function waitFor(name, fn)
  local timer = createTimer()
  timer.Interval = 300
  timer.OnTimer = function()
    local f = io.open(folder .. '\\' .. name, 'r')
    if not f then return end
    local text = f:read('*a')
    f:close()
    os.remove(folder .. '\\' .. name)
    local ok, err = pcall(fn, text)
    if not ok then say('error=' .. tostring(err)) end
  end
end
waitFor('step2', function(pid)
  openProcess(tonumber(pid))
  scan = createMemScan()
  scan.firstScan(soExactValue, vtDword, rtRounded, '100', '', 0, 0x7fffffffffffffff, '+W', fsmAligned, '4',
    false, false, false, false)
  scan.waitTillDone()
  found = createFoundList(scan)
  found.initialize()
  say('first=' .. found.Count)
  found.deinitialize()
end)
waitFor('hit', function()
  scan.nextScan(soDecreasedValue, rtRounded, '', '', false, false, false, false, false)
  scan.waitTillDone()
  found.initialize()
  say('next=' .. found.Count)
  if found.Count >= 1 and found.Count <= 8 then
    for i = 0, found.Count - 1 do writeInteger(found.Address[i], 1000) end
    say('written')
  end
end)
say('ready')
'@

Assert-RageIdle 18337
$registry = Backup-RageRegistry
$app = $null
$started = New-Object System.Collections.ArrayList
$began = Get-Date

function Read-Log { if (Test-Path $log) { @(Get-Content $log) } else { @() } }
function Wait-Line([string]$prefix, [int]$seconds = 30) {
  $null = Wait-Until { [bool](Read-Log | Where-Object { $_.StartsWith($prefix) }) } $seconds
  Read-Log | Where-Object { $_.StartsWith($prefix) } | Select-Object -First 1
}
function Check-Line([string]$name, [string]$prefix, [string]$like, [int]$seconds = 30) {
  $line = Wait-Line $prefix $seconds
  Check $name ($line -like $like) $line
}
function Show-State {
  Write-Host '--- log ---'; Read-Log
  if (-not $app -or $app.Process.HasExited) { return }
  foreach ($line in [RageWin]::Windows([uint32]$app.Process.Id)) {
    $handle, $class, $title = $line -split '\|', 3
    Write-Host "window: $class '$title'"
    if ($class -eq '#32770') { Get-Children ([IntPtr][long]$handle) | ForEach-Object { Write-Host "  $([RageWin]::TextOf($_.Handle))" } }
  }
}
function Start-Lua([string]$script, [string]$name) {
  $xml = [System.Security.SecurityElement]::Escape($script)
  Set-Content "$work\$name.CT" "<?xml version=`"1.0`" encoding=`"utf-8`"?>`n<CheatTable><LuaScript>$xml</LuaScript></CheatTable>"
  Start-Rage $exePath $work $work "`"$work\$name.CT`""
}
function Find-Window([int]$processId, [string]$titleLike) {
  foreach ($line in [RageWin]::Windows([uint32]$processId)) {
    $handle, $class, $title = $line -split '\|', 3
    if ($title -like $titleLike) { return [IntPtr][long]$handle }
  }
  return [IntPtr]::Zero
}
function Find-Control([IntPtr]$window, [string]$class, [string]$text) {
  Get-Children $window | Where-Object { $_.Class -eq $class -and ($text -eq '*' -or [RageWin]::TextOf($_.Handle).Replace('&', '') -eq $text) } |
    Select-Object -First 1
}

# the second step of a text tutorial: scan for the health, hit, scan again, write 1000, Next unlocks
function Solve-Step2([string]$label, $tutorial) {
  $first = [IntPtr]::Zero
  $null = Wait-Until { ($script:first = Find-Window $tutorial.Id '*Tutorial*') -ne [IntPtr]::Zero } 15
  $edit = Find-Control $script:first 'Edit' '*'
  $ok = Find-Control $script:first 'Button' 'OK'
  Check "$label`: step 1 has its password field" ($edit -and $ok)
  if (-not ($edit -and $ok)) { return }
  [void][RageText]::SetText($edit.Handle, 0x0C, [IntPtr]::Zero, '090453')
  [void][RageWin]::PostMessage($ok.Handle, 0xF5, [IntPtr]::Zero, [IntPtr]::Zero)
  $script:second = [IntPtr]::Zero
  $null = Wait-Until { ($script:second = Find-Window $tutorial.Id 'Step 2') -ne [IntPtr]::Zero } 10
  $hit = Find-Control $script:second 'Button' 'Hit me'
  $next = Find-Control $script:second 'Button' 'Next'
  Check "$label`: the password opens step 2" ($hit -and $next -and -not [RageText]::IsWindowEnabled($next.Handle))
  if (-not ($hit -and $next)) { return }

  Remove-Item $log -ErrorAction SilentlyContinue
  Set-Content "$work\step2" "$($tutorial.Id)"
  $line = Wait-Line 'first=' 60
  Check "$label`: a first scan finds the health" ($line -match '^first=[1-9]') $line
  [void][RageWin]::PostMessage($hit.Handle, 0xF5, [IntPtr]::Zero, [IntPtr]::Zero)
  Start-Sleep -Milliseconds 700
  Set-Content "$work\hit" 'hit'
  $line = Wait-Line 'next=' 60
  Check "$label`: a second scan narrows it down" ($line -match '^next=[1-8]$') $line
  Check "$label`: writing the value there solves the step" ((Wait-Line 'written' 10) -and
    (Wait-Until { [RageText]::IsWindowEnabled($next.Handle) } 10)) (Read-Log)
}

try {
  New-Item -Path 'HKCU:\Software\RageEngine' -ErrorAction SilentlyContinue | Out-Null
  Set-ItemProperty -Path 'HKCU:\Software\RageEngine' -Name 'LuaScriptAction' -Value 0 -Type DWord
  # no first-run question about the tutorial
  Set-ItemProperty -Path 'HKCU:\Software\RageEngine' -Name 'First Time User' -Value 0 -Type DWord

  # ---- collectors and the C# compiler --------------------------------------------------------------
  foreach ($a in $Arch) {
    Write-Host "-- $a targets"
    $log = Join-Path $work "log-$a.txt"
    $ready = "$work\$a\ready.txt"
    $dotnet = Start-Process "$work\$a\DotNetTarget.exe" -ArgumentList "`"$ready`"" -PassThru -WindowStyle Hidden
    [void]$started.Add($dotnet)
    $mono = Start-Process "$work\$a\tick_target.exe" -ArgumentList "`"$work\$a\tick.txt`" `"$work\$a\fake_mono.dll`"" -PassThru
    [void]$started.Add($mono)
    Check "$a`: the .NET target runs" (Wait-Until { Test-Path $ready } 15)
    $env:RAGE_C_LOG = $log; $env:RAGE_C_DOTNET = "$($dotnet.Id)"; $env:RAGE_C_MONO = "$($mono.Id)"
    $app = Start-Lua $collectors 'collectors'
    Check "$a`: the script ran" ([bool](Wait-Line 'done' 90))
    Check-Line "$a`: .NET data collector attaches" 'dotnet_attached=' 'dotnet_attached=true' 1
    Check-Line "$a`: it lists the module" 'dotnet_module=' 'dotnet_module=true' 1
    Check-Line "$a`: it lists the class's field and method" 'dotnet_members=' 'dotnet_members=true' 1
    Check-Line "$a`: it finds the object in the heap (health 100)" 'dotnet_object=' 'dotnet_object=100' 1
    Check-Line "$a`: .NET symbols resolve a method" 'dotnet_symbol=' 'dotnet_symbol=true' 1
    Check-Line "$a`: the .NET interface is injected and answers" 'dotnet_interface=' 'dotnet_interface=true' 1
    Check-Line "$a`: with the same entry point as the symbol" 'dotnet_entry=' 'dotnet_entry=true' 1
    Check-Line "$a`: Mono collector finds the runtime module" 'mono_runtime=' 'mono_runtime=true' 1
    Check-Line "$a`: it lists the domain" 'mono_domains=' 'mono_domains=1' 1
    Check-Line "$a`: and the assembly's image" 'mono_image=' 'mono_image=RageStandInAssembly' 1
    Check-Line "$a`: compileCS() builds an assembly" 'cs_compiled=' 'cs_compiled=true *' 1
    Check-Line "$a`: and it runs" 'cs_run=' 'cs_run=45' 1
    $errors = @(Read-Log | Where-Object { $_ -match '^\w*error=' })
    Check "$a`: no script error" ($errors.Count -eq 0) ($errors -join ' | ')
    Check "$a`: targets still running" (-not $dotnet.HasExited -and -not $mono.HasExited)
    if ($script:RageFails) { Show-State }
    Stop-Rage $app.Process; $app = $null
    Stop-Rage $dotnet; Stop-Rage $mono
  }

  # ---- tutorials -----------------------------------------------------------------------------------
  Write-Host '-- tutorials'
  $log = Join-Path $work 'log-tutorials.txt'
  $env:RAGE_C_LOG = $log; $env:RAGE_C_FOLDER = $work
  $app = Start-Lua $scanner 'scanner'
  Check 'the scanning script is waiting' ([bool](Wait-Line 'ready' 20))
  $menu = [ordered]@{ 'Tutorial-x86_64' = 'RageEngine Tutorial (x86_64)'; 'Tutorial-i386' = 'RageEngine Tutorial'
    'gtutorial-x86_64' = 'RageEngine Tutorial Games' }
  foreach ($name in $menu.Keys) {
    Invoke-Menu $app.Window 'Help' $menu[$name]
    $script:tutorial = $null
    $null = Wait-Until { ($script:tutorial = Get-Process -Name $name -ErrorAction SilentlyContinue | Where-Object { $_.Path -eq "$bin\$name.exe" } | Select-Object -First 1) } 15
    Check "$name starts from the menu entry '$($menu[$name])'" ([bool]$script:tutorial)
    if (-not $script:tutorial) { continue }
    [void]$started.Add($script:tutorial)
    Check "$name shows its window" (Wait-Until { [RageWin]::Windows([uint32]$script:tutorial.Id).Count -gt 0 } 15)
    if ($name -like 'Tutorial-*') {
      Solve-Step2 $name $script:tutorial
    } else {
      # the first level loads its pictures at once: a missing one raises an error box
      Start-Sleep -Seconds 4
      $boxes = @([RageWin]::Windows([uint32]$script:tutorial.Id) | Where-Object { $_ -like '*|#32770|*' })
      Check "$name runs its first level" (-not $script:tutorial.HasExited -and $boxes.Count -eq 0) ($boxes -join '; ')
    }
    Stop-Rage $script:tutorial
  }
  if ($script:RageFails) { Show-State }
} finally {
  if ($app) { Stop-Rage $app.Process }
  foreach ($p in $started) { Stop-Rage $p }
  # the .NET data collectors the program started from this folder
  Get-Process -Name 'DotNetDataCollector32', 'DotNetDataCollector64' -ErrorAction SilentlyContinue |
    Where-Object { $_.Path -like "$bin\*" -and $_.StartTime -ge $began } | Stop-Process -Force -ErrorAction SilentlyContinue
  Restore-RageRegistry $registry
}
Write-Host $(if ($script:RageFails) { "runtime_components: $script:RageFails FAILED" } else { 'runtime_components: ALL PASS' })
exit $script:RageFails
