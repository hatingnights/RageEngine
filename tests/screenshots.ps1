# Takes a picture of every window a person normally reaches, from a throw-away copy of the built
# application driving a test process. Only windows of the process started here are captured
# (PrintWindow, filtered by PID), never the desktop. The registry keys are restored afterwards.
#   .\tests\screenshots.ps1                       pictures in %TEMP%\rageengine-screens
#   .\tests\screenshots.ps1 -OutDir C:\somewhere  pictures elsewhere
#   .\tests\screenshots.ps1 -Docs                 also refresh docs\screenshots
#   .\tests\screenshots.ps1 -Only main,menus      run some groups only
#   .\tests\screenshots.ps1 -AppArguments NOTDARK the light (system colours) look
# Must run under both Windows PowerShell 5.1 and pwsh.
param([string]$Exe = "$PSScriptRoot\..\RageEngine\bin\RageEngine-x86_64.exe",
      [string]$OutDir = (Join-Path $env:TEMP 'rageengine-screens'),
      [string[]]$Only, [string[]]$AppArguments, [switch]$Docs)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\runtime_common.ps1"

Add-Type @'
using System; using System.Runtime.InteropServices;
public static class ShotWin {
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
  [DllImport("dwmapi.dll")] public static extern int DwmGetWindowAttribute(IntPtr h, int attr, out RECT r, int size);
  [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint flags);
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
}
'@
[void][ShotWin]::SetProcessDPIAware()

$bin = Split-Path (Resolve-Path $Exe).Path
$run = Join-Path $env:TEMP 'rageengine-screens-run'
$appDir = Join-Path $run 'app'; $cmdDir = Join-Path $run 'cmd'; $targetDir = Join-Path $run 'target'
New-Item -ItemType Directory -Force $OutDir | Out-Null
$script:app = $null
$script:problems = @()

function Want([string]$group) { -not $Only -or ($Only -contains $group) }

# ---- the application -------------------------------------------------------------------------
function Lua([string]$code, [double]$seconds = 20) {
  $result = Join-Path $cmdDir 'result.txt'
  Remove-Item $result -ErrorAction SilentlyContinue
  [IO.File]::WriteAllText((Join-Path $cmdDir 'cmd.tmp'), $code, (New-Object Text.UTF8Encoding $false))
  Move-Item -Force (Join-Path $cmdDir 'cmd.tmp') (Join-Path $cmdDir 'cmd.lua')
  if (-not (Wait-Until { Test-Path $result } $seconds)) { throw "no answer from the application for: $code" }
  $text = [IO.File]::ReadAllText($result)
  if ($text -like 'ERR *') { throw "$text  <=  $code" }
  return $text
}
function AppPid { [uint32]$script:app.Process.Id }
function AppWindows {
  foreach ($line in [RageWin]::Windows((AppPid))) {
    $h, $class, $title = $line -split '\|', 3
    [pscustomobject]@{ Handle = [IntPtr][long]$h; Class = $class; Title = $title }
  }
}
function Find-Win([string]$title, [string]$class = '*') { AppWindows | Where-Object { $_.Title -like $title -and $_.Class -like $class } | Select-Object -First 1 }
function Wait-Win([string]$title, [string]$class = '*', [double]$seconds = 10) {
  if (-not (Wait-Until { [bool](Find-Win $title $class) } $seconds)) { throw "window '$title' did not appear: $((AppWindows | ForEach-Object { $_.Class + ' [' + $_.Title + ']' }) -join '; ')" }
  Start-Sleep -Milliseconds 600
  return (Find-Win $title $class).Handle
}
# windows that were not there when $before was taken
function Wait-NewWin($before, [double]$seconds = 10) {
  $known = @($before | ForEach-Object { $_.Handle })
  if (-not (Wait-Until { [bool](AppWindows | Where-Object { $known -notcontains $_.Handle -and $_.Class -notlike '*hint*' }) } $seconds)) { throw 'no new window appeared' }
  Start-Sleep -Milliseconds 900
  return (AppWindows | Where-Object { $known -notcontains $_.Handle -and $_.Class -notlike '*hint*' } | Select-Object -First 1).Handle
}
function Close-Win([IntPtr]$h) {
  [void][RageWin]::PostMessage($h, 0x10, [IntPtr]::Zero, [IntPtr]::Zero)
  Start-Sleep -Milliseconds 500
}
function Close-Others {
  $main = $script:app.Window
  foreach ($w in AppWindows) {
    if ($w.Handle -ne $main) { [void][RageWin]::PostMessage($w.Handle, 0x10, [IntPtr]::Zero, [IntPtr]::Zero) }
  }
  Start-Sleep -Milliseconds 600
}

# ---- pictures --------------------------------------------------------------------------------
function Get-Frame([IntPtr]$h) {
  $f = New-Object ShotWin+RECT
  if ([ShotWin]::DwmGetWindowAttribute($h, 9, [ref]$f, 16) -ne 0) { [void][ShotWin]::GetWindowRect($h, [ref]$f) }
  return $f
}
# bitmap of one window without the invisible resize borders, plus its place on screen
function Grab([IntPtr]$h) {
  $w = New-Object ShotWin+RECT; [void][ShotWin]::GetWindowRect($h, [ref]$w)
  $full = New-Object System.Drawing.Bitmap ($w.Right - $w.Left), ($w.Bottom - $w.Top)
  $g = [System.Drawing.Graphics]::FromImage($full); $hdc = $g.GetHdc()
  [void][RageWin]::PrintWindow($h, $hdc, 2); $g.ReleaseHdc($hdc); $g.Dispose()
  $f = Get-Frame $h
  $crop = New-Object System.Drawing.Rectangle ($f.Left - $w.Left), ($f.Top - $w.Top), ($f.Right - $f.Left), ($f.Bottom - $f.Top)
  $crop.Intersect((New-Object System.Drawing.Rectangle 0, 0, $full.Width, $full.Height))
  $bmp = $full.Clone($crop, $full.PixelFormat); $full.Dispose()
  [pscustomobject]@{ Bitmap = $bmp; Left = $f.Left; Top = $f.Top }
}
function Shot([IntPtr]$h, [string]$name) {
  # what lies outside the screen is not drawn: bring the window fully into view
  $r = New-Object ShotWin+RECT; [void][ShotWin]::GetWindowRect($h, [ref]$r)
  $screen = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
  if ($r.Left -lt -8 -or $r.Top -lt 0 -or $r.Right -gt $screen.Width + 8 -or $r.Bottom -gt $screen.Height) {
    [void][ShotWin]::SetWindowPos($h, [IntPtr]::Zero, 40, 40, 0, 0, 0x15)
    Start-Sleep -Milliseconds 700
  }
  $s = Grab $h
  $s.Bitmap.Save((Join-Path $OutDir "$name.png"), [System.Drawing.Imaging.ImageFormat]::Png); $s.Bitmap.Dispose()
  Write-Host "shot $name"
}
# one picture of a window with the popups (menus, drop-down lists) that are open above it
function Shot-With([IntPtr]$base, [IntPtr[]]$popups, [string]$name) {
  $parts = @(Grab $base) + @($popups | ForEach-Object { Grab $_ })
  $left = ($parts | ForEach-Object { $_.Left } | Measure-Object -Minimum).Minimum
  $top = ($parts | ForEach-Object { $_.Top } | Measure-Object -Minimum).Minimum
  $right = ($parts | ForEach-Object { $_.Left + $_.Bitmap.Width } | Measure-Object -Maximum).Maximum
  $bottom = ($parts | ForEach-Object { $_.Top + $_.Bitmap.Height } | Measure-Object -Maximum).Maximum
  $out = New-Object System.Drawing.Bitmap ([int]($right - $left)), ([int]($bottom - $top))
  $g = [System.Drawing.Graphics]::FromImage($out)
  foreach ($p in $parts) { $g.DrawImageUnscaled($p.Bitmap, [int]($p.Left - $left), [int]($p.Top - $top)); $p.Bitmap.Dispose() }
  $g.Dispose()
  $out.Save((Join-Path $OutDir "$name.png"), [System.Drawing.Imaging.ImageFormat]::Png); $out.Dispose()
  Write-Host "shot $name"
}
function Popups { @(AppWindows | Where-Object { $_.Class -eq '#32768' -or $_.Class -eq 'ComboLBox' } | ForEach-Object { $_.Handle }) }
function Escape-Menus {
  for ($i = 0; $i -lt 4 -and (Popups).Count; $i++) { [RageWin]::Key($script:app.Window, 0x1B); Start-Sleep -Milliseconds 250 }
  [RageWin]::Key($script:app.Window, 0x1B); Start-Sleep -Milliseconds 200
}
function Resize-Win([IntPtr]$h, [int]$width, [int]$height) {
  # sizes are those of the visible frame
  $w = New-Object ShotWin+RECT; [void][ShotWin]::GetWindowRect($h, [ref]$w)
  $f = Get-Frame $h
  $extraW = ($w.Right - $w.Left) - ($f.Right - $f.Left); $extraH = ($w.Bottom - $w.Top) - ($f.Bottom - $f.Top)
  [void][ShotWin]::SetWindowPos($h, [IntPtr]::Zero, 60, 40, $width + $extraW, $height + $extraH, 0x14)
  Start-Sleep -Milliseconds 900
}
function Scene([string]$name, [scriptblock]$body) {
  try { & $body }
  catch {
    Write-Warning "$name : $($_.Exception.Message)"
    $script:problems += "$name : $($_.Exception.Message)"
    # what was on screen says why
    try { $n = 0; foreach ($w in AppWindows) { Shot $w.Handle "problem-$name-$n"; $n++ } } catch { }
    try { Escape-Menus; Close-Others } catch { }
  }
  if ($script:app -and $script:app.Process.HasExited) { throw "the application ended during '$name' (exit $($script:app.Process.ExitCode))" }
}

# ---- preparation -----------------------------------------------------------------------------
Assert-RageIdle 18337
Remove-Item -Recurse -Force $run -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force $appDir, $cmdDir, "$targetDir\bin", "$targetDir\data" | Out-Null
& robocopy.exe $bin $appDir /E /XF *.dbg cedebug.txt /XD __pycache__ /NFL /NDL /NJH /NJS /NP | Out-Null
if ($LASTEXITCODE -ge 8) { throw 'cannot copy the application' }
Copy-Item "$PSScriptRoot\screenshots_driver.lua" "$appDir\autorun\zzz_screenshots.lua"
& 'C:\lazarus\fpc\3.2.2\bin\x86_64-win64\fpc.exe' -Mobjfpc -Sh -B "-FE$targetDir\bin" "-FU$targetDir\bin" "$PSScriptRoot\target\rage_target.pas" | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'rage_target does not compile' }

$oldShotDir = $env:RAGE_SHOT_DIR; $oldTables = $env:RAGEENGINE_TABLES_DIR
$env:RAGE_SHOT_DIR = $cmdDir
$env:RAGEENGINE_TABLES_DIR = Join-Path $run 'tables'
New-Item -ItemType Directory -Force $env:RAGEENGINE_TABLES_DIR | Out-Null
$registry = Backup-RageRegistry
$target = $null
try {
  # start from the window sizes of a first run, so that two runs can be compared
  Remove-Item 'HKCU:\Software\RageEngine\Window Positions 96' -Recurse -Force -ErrorAction SilentlyContinue
  $data = New-TestAppData 'rage-appdata-screens' '{"format":"rageengine-settings","schema_version":2,"values":{"security.confirm_grants":false}}'
  $script:app = Start-Rage (Join-Path $appDir (Split-Path -Leaf $Exe)) $data $null $AppArguments
  $main = $script:app.Window
  Start-Sleep -Seconds 3
  [void][ShotWin]::SetForegroundWindow($main)
  $null = Lua 'return "ready"' 30

  if (Want 'main') {
    Scene 'main-empty' { Shot $main 'main-empty' }
  }

  if (Want 'menus') {
    # menu bar: File Edit Table D3D MCP PE RageEngine ... Help
    $menu = 0
    foreach ($entry in @(@(0, 'menu-file'), @(1, 'menu-edit'), @(2, 'menu-table'), @(4, 'menu-mcp'), @(6, 'menu-rageengine'))) {
      Scene $entry[1] {
        [void][ShotWin]::SetForegroundWindow($main)
        [void][RageWin]::PostMessage($main, 0x112, [IntPtr]0xF100, [IntPtr]::Zero)
        Start-Sleep -Milliseconds 300
        for ($i = 0; $i -lt $entry[0]; $i++) { [RageWin]::Key($main, 0x27); Start-Sleep -Milliseconds 80 }
        [RageWin]::Key($main, 0x28)
        if (-not (Wait-Until { (Popups).Count -gt 0 } 4)) { throw 'the menu did not open' }
        Start-Sleep -Milliseconds 500
        Shot-With $main (Popups) $entry[1]
        Escape-Menus
      }
    }
  }

  if (Want 'dialogs') {
    Scene 'processlist' {
      $before = AppWindows
      $null = Lua 'later(function() MainForm.sbOpenProcess.doClick() end)'
      $w = Wait-NewWin $before
      Shot $w 'processlist'
      Close-Win $w
    }
    Scene 'about' {
      $before = AppWindows
      $null = Lua 'later(function() MainForm.miAbout.doClick() end)'
      $w = Wait-NewWin $before; Shot $w 'about'; Close-Win $w
    }
    Scene 'messagebox' {
      $before = AppWindows
      $null = Lua 'later(function() messageDialog("Delete the selected addresses from the list?", mtConfirmation, mbYes, mbNo, mbCancel) end)'
      $w = Wait-NewWin $before; Shot $w 'messagebox'; Close-Win $w
    }
    Scene 'inputquery' {
      $before = AppWindows
      $null = Lua 'later(function() inputQuery("Change value", "What value to change this to?", "100") end)'
      $w = Wait-NewWin $before; Shot $w 'inputquery'; Close-Win $w
    }
  }

  # ---- a process is open ---------------------------------------------------------------------
  $target = Start-Process "$targetDir\bin\rage_target.exe" -ArgumentList "`"$targetDir\data`"" -PassThru
  $infoFile = "$targetDir\data\info.json"
  if (-not (Wait-Until { Test-Path $infoFile } 10)) { throw 'the test target did not start' }
  Start-Sleep -Milliseconds 500
  $info = Get-Content $infoFile -Raw | ConvertFrom-Json

  $null = Lua "openProcess($($target.Id)) return getOpenedProcessID()"
  Start-Sleep -Seconds 2

  if (Want 'main') {
    Scene 'main-process' { Shot $main 'main-process' }
    Scene 'main-results' {
      $null = Lua 'MainForm.scanvalue.Text = "100" MainForm.btnNewScan.doClick()'
      if (-not (Wait-Until { [int](Lua 'return MainForm.Foundlist3.Items.Count') -gt 0 } 30)) { throw 'the scan found nothing' }
      Start-Sleep -Seconds 1
      Shot $main 'main-results'
    }
  }

  # a table with every kind of row
  $null = Lua @"
local al = getAddressList()
local function add(desc, address, vtype)
  local r = al.createMemoryRecord()
  r.Description = desc
  if address then r.Address = address r.Type = vtype end
  return r
end
local group = add('Player')
group.IsGroupHeader = true
local health = add('Health', '$($info.health)', vtDword); health.Parent = group
local money = add('Money (frozen)', '$($info.money)', vtQword); money.Parent = group; money.Active = true
local speed = add('Speed', '$($info.speed)', vtSingle); speed.Parent = group
local name = add('Name', '$($info.name)', vtString); name.Parent = group; name.String.Size = 16
add('Counter', '$($info.counter)', vtDword)
local script = add('God mode (script)')
script.Type = vtAutoAssembler
script.Script = '[ENABLE]\n[DISABLE]\n'
local broken = add('Unresolved address', 'missing.dll+10', vtDword)
al.SelectedRecord = health
return al.Count
"@
  Start-Sleep -Seconds 1

  if (Want 'main') {
    Scene 'main-table' { Shot $main 'main-table' }
    Scene 'main-700x600' { Resize-Win $main 700 600; Shot $main 'main-700x600' }
    Scene 'main-1000x700' { Resize-Win $main 1000 700; Shot $main 'main-1000x700' }
    Scene 'main-1280x800' { Resize-Win $main 1280 800; Shot $main 'main-1280x800'; Resize-Win $main 750 700 }
    Scene 'main-options' {
      $null = Lua 'MainForm.btnNewScan.doClick() MainForm.VarType.ItemIndex = 5 MainForm.VarType.OnChange(MainForm.VarType)'
      Start-Sleep -Milliseconds 800
      Shot $main 'main-float'
      $null = Lua 'MainForm.ScanType.ItemIndex = 3 MainForm.ScanType.OnChange(MainForm.ScanType) MainForm.cbHexadecimal.Checked = false'
      Start-Sleep -Milliseconds 800
      Shot $main 'main-between'
      $null = Lua 'MainForm.VarType.ItemIndex = 7 MainForm.VarType.OnChange(MainForm.VarType) MainForm.cbCaseSensitive.Checked = true'
      Start-Sleep -Milliseconds 800
      Shot $main 'main-string'
      $null = Lua 'MainForm.VarType.ItemIndex = 3 MainForm.VarType.OnChange(MainForm.VarType)'
    }
    Scene 'main-combo' {
      $combo = [IntPtr][long](Lua 'return MainForm.VarType.Handle')
      [void][RageWin]::SendMessage($combo, 0x14F, [IntPtr]1, [IntPtr]::Zero)
      Start-Sleep -Milliseconds 700
      Shot-With $main (Popups) 'main-combo'
      [void][RageWin]::SendMessage($combo, 0x14F, [IntPtr]0, [IntPtr]::Zero)
    }
  }

  if (Want 'menus') {
    Scene 'popup-table' {
      # right-click in the address table: the context menu of the list under that point
      $f = Get-Frame $main
      $x = $f.Left + 160; $y = $f.Bottom - 150
      $under = Get-Children $main | Where-Object { $x -ge $_.Left -and $x -lt $_.Left + $_.Width -and $y -ge $_.Top -and $y -lt $_.Top + $_.Height } | Sort-Object { $_.Width * $_.Height } | Select-Object -First 1
      [void][RageWin]::PostMessage($under.Handle, 0x7B, $under.Handle, [IntPtr](($y -shl 16) -bor $x))
      if (-not (Wait-Until { (Popups).Count -gt 0 } 4)) { throw 'the menu did not open' }
      Start-Sleep -Milliseconds 500
      Shot-With $main (Popups) 'popup-table'
      Escape-Menus
    }
  }

  if (Want 'memview') {
    Scene 'memview' {
      $null = Lua @"
local mv = getMemoryViewForm()
mv.show()
mv.DisassemblerView.TopAddress = getAddress('ntdll.RtlAllocateHeap')
mv.HexadecimalView.Address = getAddress('$($info.name)')
return mv.ClassName
"@
      $mv = Wait-Win 'Memory Viewer*'
      Resize-Win $mv 900 700
      $null = Lua 'local d = getMemoryViewForm().DisassemblerView d.TopAddress = getAddress("ntdll.RtlAllocateHeap") d.SelectedAddress = getAddress("ntdll.RtlAllocateHeap") + 0x1D'
      Start-Sleep -Seconds 2
      Shot $mv 'memview'
    }
    # the two "what touches this" windows, filled by the program that keeps counting
    function Wait-Entries([IntPtr]$w, [int]$least) {
      $script:list = $null
      $null = Wait-Until { $script:list = Get-Children $w | Where-Object { $_.Class -eq 'SysListView32' } | Select-Object -First 1
        $script:list -and [RageWin]::ListCount($script:list.Handle) -ge $least } 15
      if ($script:list) { [RageWin]::Key($script:list.Handle, 0x24); Start-Sleep -Milliseconds 900 }
    }
    Scene 'find-what-writes' {
      $null = Lua "debugProcess() getAddressList().SelectedRecord = getAddressList().getMemoryRecordByDescription('Counter') return true"
      Start-Sleep -Seconds 2
      $null = Lua "later(function() MainForm.Setbreakpoint1.doClick() end)"
      $w = Wait-Win '*write to*'
      Wait-Entries $w 1
      Shot $w 'find-what-writes'
      Close-Win $w
    }
    Scene 'changed-addresses' {
      $before = AppWindows
      $null = Lua "local mv = getMemoryViewForm() mv.DisassemblerView.SelectedAddress = getAddress('$($info.writer)') later(function() mv.Findoutwhataddressesthisinstructionaccesses1.doClick() end) return true"
      $w = Wait-NewWin $before
      Wait-Entries $w 1
      Shot $w 'changed-addresses'
      Close-Win $w
    }
    Scene 'memview-broken' {
      # stopped on a breakpoint: registers and flags are shown
      $null = Lua "debugProcess() return true"
      Start-Sleep -Seconds 2
      $null = Lua "debug_setBreakpoint(getAddress('$($info.writer)'), 1, bptExecute, bpmDebugRegister) return true"
      Start-Sleep -Seconds 2
      $state = Lua 'return tostring(debug_isBroken()) .. " debugging=" .. tostring(debug_isDebugging()) .. " bps=" .. tostring(#debug_getBreakpointList())'
      if ($state -notlike 'true*') { throw "the breakpoint was not hit ($state; counter $((Get-Content "$targetDir\data\state.json" -Raw)))" }
      Start-Sleep -Seconds 2
      $mv = Wait-Win 'Memory Viewer*'
      Resize-Win $mv 1100 720
      Shot $mv 'memview-broken'
      $null = Lua "debug_removeBreakpoint(getAddress('$($info.writer)')) debug_continueFromBreakpoint(co_run) return true"
      Resize-Win $mv 900 700
      Start-Sleep -Seconds 1
    }
    Scene 'memview-breakpoint' {
      # a breakpoint on code that never runs, shown with another line selected
      $null = Lua "local a = getAddress('$($info.signature)') debug_setBreakpoint(a) local d = getMemoryViewForm().DisassemblerView d.TopAddress = a d.SelectedAddress = a + 10 getMemoryViewForm().repaint() return true"
      Start-Sleep -Seconds 2
      $mv = Wait-Win 'Memory Viewer*'
      Shot $mv 'memview-breakpoint'
      $null = Lua "debug_removeBreakpoint(getAddress('$($info.signature)')) return true"
    }
    Scene 'memview-close' {
      $mv = (Find-Win 'Memory Viewer*').Handle
      if ($mv) { Close-Win $mv }
    }
  }

  if (Want 'editors') {
    Scene 'autoassembler' {
      $before = AppWindows
      $null = Lua @"
later(function()
  createAutoAssemblerForm([[// keeps the health where it is
[ENABLE]
aobscanmodule(INJECT,rage_target.exe,FF 05 ?? ?? ?? ??)
alloc(newmem,`$1000,INJECT)
label(code)
label(return)

newmem:
  {`$lua}
  return "nop"
  {`$asm}
code:
  mov eax,[rcx+20]   // current value
  cmp eax,64
  jne return
  db 90 90
  jmp return

INJECT:
  jmp newmem
  nop
return:
registersymbol(INJECT)

[DISABLE]
INJECT:
  db FF 05
unregistersymbol(INJECT)
dealloc(newmem)
]])
end)
"@
      $w = Wait-NewWin $before
      Resize-Win $w 720 640
      Shot $w 'autoassembler'
      Close-Win $w
      if (AppWindows | Where-Object { $_.Handle -ne $main -and $_.Title -notlike 'RageEngine*' }) { $null = Invoke-AppButton (AppPid) 'No' 1 }
    }
    Scene 'luaengine' {
      $before = AppWindows
      $null = Lua @"
later(function()
  local le = getLuaEngine()
  le.mScript.Lines.Text = [[-- read the player's health
local health = readInteger('rage_target.exe+0') or 0
for i = 1, 3 do
  if health > 50 then
    print("healthy: " .. health)   -- a comment
  else
    print('hurt', 0x1F, 3.14, true, nil)
  end
end]]
  le.mOutput.Lines.Text = 'healthy: 100\nhealthy: 100'
  le.show()
end)
"@
      $w = Wait-NewWin $before
      Resize-Win $w 720 560
      Shot $w 'luaengine'
      Close-Win $w
    }
    Scene 'address-add' {
      $before = AppWindows
      $null = Lua 'later(function() MainForm.btnAddAddressManually.doClick() end)'
      $w = Wait-NewWin $before; Shot $w 'address-add'; Close-Win $w
    }
    Scene 'pointerscan' {
      $before = AppWindows
      $null = Lua "getAddressList().SelectedRecord = getAddressList().getMemoryRecordByDescription('Health') later(function() MainForm.Pointerscanforthisaddress1.doClick() end)"
      $w = Wait-NewWin $before; Shot $w 'pointerscan'; Close-Win $w
    }
    Scene 'structures' {
      $before = AppWindows
      $null = Lua @"
later(function()
  local a = getAddress('$($info.units[0])')
  local s = createStructure('PlayerUnit')
  local function element(name, offset, vtype, size)
    local e = s.addElement(); e.Name = name; e.Offset = offset; e.Vartype = vtype
    if size then e.Bytesize = size end
  end
  element('Kind', 0, vtDword); element('Life', 4, vtDword); element('Speed', 8, vtSingle); element('Name', 12, vtString, 16)
  s.addToGlobalStructureList()
  local f = createStructureForm('$($info.units[0])', nil, 'PlayerUnit')
  f.addColumn().AddressText = '$($info.units[1])'
end)
"@
      $w = Wait-NewWin $before; Start-Sleep -Seconds 1
      Resize-Win $w 760 420
      Shot $w 'structures'; Close-Win $w
    }
    Scene 'advanced-options' {
      $before = AppWindows
      $null = Lua 'later(function() MainForm.advancedbutton.doClick() end)'
      $w = Wait-NewWin $before; Shot $w 'advanced-options'; Close-Win $w
    }
    Scene 'comments' {
      $before = AppWindows
      $null = Lua 'later(function() MainForm.CommentButton.doClick() end)'
      $w = Wait-NewWin $before; Shot $w 'comments'; Close-Win $w
    }
  }

  if (Want 'settings') {
    Scene 'settings' {
      $before = AppWindows
      $null = Lua 'later(function() MainForm.SettingsButton.doClick() end)'
      $w = Wait-NewWin $before
      $pages = @{ 'settings-general' = 'GeneralSettings'; 'settings-scan' = 'ScanSettings'; 'settings-debugger' = 'Assembler'; 'settings-lua' = 'tsLua'; 'settings-hotkeys' = 'tsHotkeys'; 'settings-extra' = 'Extra'; 'settings-tools' = 'tsTools' }
      foreach ($page in $pages.GetEnumerator() | Sort-Object Name) {
        $null = Lua "local f = getSettingsForm() f.pcSetting.ActivePage = f.$($page.Value) return true"
        Start-Sleep -Milliseconds 600
        Shot $w $page.Name
      }
      Close-Win $w
    }
  }

  if (Want 'fork') {
    foreach ($item in @(@('ragesettings', 'RageEngine', 'RageEngine settings*', 'RageEngine settings'),
                        @('dashboard', 'RageEngine', 'Dashboard', 'RageEngine | Dashboard'),
                        @('data-inspector', 'RageEngine', 'Data Inspector', '*Data Inspector*'),
                        @('mcp-manager-server', 'MCP', 'MCP Manager*', 'RageEngine | MCP Manager'))) {
      Scene $item[0] {
        Invoke-Menu $main $item[1] $item[2]
        $w = Wait-Win $item[3]
        if ($item[0] -eq 'data-inspector') {
          $null = Lua 'local f = formByClass("TDataInspectorForm") for i = 0, f.ComponentCount - 1 do local c = f.Component[i] if c.ClassName:find("Memo") then c.Lines.Text = "64 00 00 00 9A 99 59 40 52 61 67 65 45 6E 67 69" break end end return true'
          Start-Sleep -Milliseconds 700
        }
        Shot $w $item[0]
        if ($item[0] -ne 'mcp-manager-server') { Close-Win $w }
      }
    }
    Scene 'mcp-manager-pages' {
      Invoke-Menu $main 'MCP' 'Start MCP*'
      if (-not (Wait-Until { Test-PortListening 18337 } 5)) { throw 'the MCP server did not start' }
      $w = Wait-Win 'RageEngine | MCP Manager'
      Start-Sleep -Seconds 2
      Shot $w 'mcp-manager-running'
      $session = Join-Path $data 'local\RageEngine\mcp-session.json'
      if (-not (Wait-Until { Test-Path $session } 5)) { throw 'no session file' }
      $s = Get-Content $session -Raw | ConvertFrom-Json
      $script:server = [pscustomobject]@{ url = $s.url; headers = [pscustomobject]@{ Authorization = "Bearer $($s.token)" } }
      $null = Invoke-Mcp $script:server 'tools/call' @{ name = 'get_status'; arguments = @{} }
      $tree = Get-Children $w | Where-Object { $_.Class -eq 'Window' } | Sort-Object Width | Select-Object -First 1
      $index = 1
      foreach ($page in 'mcp-manager-activity', 'mcp-manager-workspace', 'mcp-manager-access') {
        [RageWin]::Key($tree.Handle, 0x24)
        for ($n = 0; $n -lt $index; $n++) { [RageWin]::Key($tree.Handle, 0x28) }
        Start-Sleep -Milliseconds 900
        Shot $w $page
        $index++
      }
      Close-Win $w
    }
    Scene 'access-person' {
      $before = AppWindows
      Invoke-Menu $main 'MCP' 'Allow AI on this process*'
      $w = Wait-Win 'RageEngine | Allow AI access'
      Shot $w 'access-person'
      Close-Win $w
    }
    Scene 'access-request' {
      $null = Invoke-Mcp $script:server 'tools/call' @{ name = 'request_access'; arguments = @{ pid = $target.Id; levels = @('analyze', 'inspect', 'modify', 'control', 'script'); reason = 'Find the health value and keep it from going down.' } }
      $w = Wait-Win 'RageEngine | AI access request'
      Shot $w 'access-request'
      Start-Sleep -Seconds 2
      $script:ask = $w
      Shot $w 'access-request-ready'
    }
    Scene 'access-granted' {
      if (-not (Invoke-AppButton (AppPid) 'Allow selected' 3)) { throw 'no Allow button' }
      Start-Sleep -Seconds 1
      $null = Invoke-AppButton (AppPid) 'Allow selected' 1
      Start-Sleep -Seconds 2
      Shot $main 'main-ai-granted'
      Invoke-Menu $main 'MCP' 'Revoke AI access'
      Start-Sleep -Milliseconds 700
    }
    Scene 'palette' {
      Invoke-Menu $main 'RageEngine' 'Command palette*'
      $before = @([pscustomobject]@{ Handle = $main })
      $w = Wait-NewWin $before; Shot $w 'palette'; Close-Win $w
    }
    Scene 'pe-analyzer' {
      $before = AppWindows
      $null = Lua 'later(function() for i = 0, MainForm.Menu.Items.Count - 1 do local m = MainForm.Menu.Items[i] if m.Caption == "PE Analyzer" then m.doClick() end end end)'
      $w = Wait-NewWin $before
      Shot $w 'pe-analyzer-empty'
      $open = Get-Children $w | Where-Object { $_.Class -eq 'Button' } | Sort-Object Left | Select-Object -First 1
      [void][RageWin]::PostMessage($open.Handle, 0xF5, [IntPtr]::Zero, [IntPtr]::Zero)
      Start-Sleep -Seconds 2
      $dialog = (AppWindows | Where-Object { $_.Class -eq '#32770' } | Select-Object -First 1).Handle
      if ($dialog) {
        $edit = Get-Children $dialog | Where-Object { $_.Class -eq 'Edit' } | Select-Object -Last 1
        $text = [Runtime.InteropServices.Marshal]::StringToHGlobalUni((Join-Path $env:SystemRoot 'System32\notepad.exe'))
        [void][RageWin]::SendMessage($edit.Handle, 0x0C, [IntPtr]::Zero, $text)
        [Runtime.InteropServices.Marshal]::FreeHGlobal($text)
        [void][RageWin]::PostMessage($dialog, 0x111, [IntPtr]1, [IntPtr]::Zero)
        Start-Sleep -Seconds 2
      }
      Shot $w 'pe-analyzer'
      Close-Win $w
    }
  }

  if (Want 'gallery') {
    Scene 'controls' {
      $before = AppWindows
      $null = Lua (Get-Content "$PSScriptRoot\screenshots_gallery.lua" -Raw)
      $w = Wait-NewWin $before
      Start-Sleep -Seconds 1
      Shot $w 'controls'
      Close-Win $w
    }
  }
}
finally {
  if ($script:app) { Stop-Rage $script:app.Process }
  if ($target) { Stop-Process -Id $target.Id -Force -ErrorAction SilentlyContinue }
  $env:RAGE_SHOT_DIR = $oldShotDir; $env:RAGEENGINE_TABLES_DIR = $oldTables
  Restore-RageRegistry $registry
}

if ($Docs) {
  $map = @{ 'main-table' = 'main-window'; 'dashboard' = 'dashboard'; 'mcp-manager-running' = 'mcp-manager-server'; 'ragesettings' = 'settings' }
  foreach ($k in $map.Keys) { Copy-Item (Join-Path $OutDir "$k.png") (Join-Path $PSScriptRoot "..\docs\screenshots\$($map[$k]).png") -Force }
}
if ($script:problems) { Write-Host "`nscenes with problems:"; $script:problems | ForEach-Object { Write-Host "  $_" } }
Write-Host "pictures in $OutDir"
